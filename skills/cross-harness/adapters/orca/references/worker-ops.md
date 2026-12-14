# Orca Worker 运维操作手册

本手册记录启动、监控、解卡与清理 Orca worker 的标准操作流程。执行派发或排查卡住的终端时查阅。

## 启动器冒烟测试（修改启动脚本/参数后必跑）

每当修改 `create-workers.sh` 中的启动参数、沙箱配置或模型接入逻辑后：
1. 创建一个 `implementer` 并派发一个极简冒烟任务（在 `outputs/` 下写 1 个文件，然后发送 `worker_done`）。
2. 必须同时满足 4 项条件：全程无交互审批弹窗；文件准确落盘在工作区；收到匹配 `taskId`/`dispatchId` 的 `worker_done`；任务自动完结。完成后清理冒烟产物。

## 启动门禁与解卡（Startup Gate & Unsticking）

- 每次 `worker-start` 后都运行 `scripts/unstick-worker.sh <dispatch_id> <spec_file>`（由 `dispatch-watch.sh` 自动串联）。它会自动关闭已知的 Codex 提示/hooks 信任/摘要页面（`k`/`t`/`esc`），在终端停留在空闲提示符时注入任务书，仅当确认出现 `Working` 运行指示器后才返回 `0`。
- **跨仓库执行（`--cwd <dir>`）**：当任务目标位于其他仓库或目录时，传 `create-workers.sh --cwd <dir>`。脚本会在所用 provider 配置中自动预信任 `<dir>`，并注入 `-C <dir>`（Codex）或 `cd <dir> && `（Claude、Antigravity），让 worker 原生运行在 `<dir>` 内，既避免触发 `workspace path restrictions`，也绝不篡改已配置的模型。
- **确定性任务元数据（`create-task.sh`）**：支持可选 `--repo <name>`、`--branch <name>`、`--group <key>`、`--group-title <text>`、`--stage <audit|design|implement|review|records>` 与 `--cwd <dir>`（未传 `repo`/`branch` 时自动从目标仓库探测）。常规模式下（`--raw-spec` 会跳过），`create-task.sh` 会在 `[执行纪律]` 之前前置单行 `<!-- orca-meta: {...} -->` 头（已存在则幂等跳过；设置 `--group` 时 `groupTitle` 默认取 `--display-name` 或 `--title`）。Supervisor 在多阶段派发（`implement` / `review` / `records` 等）时务必传入 `--group` 与 `--stage`，让 `orca-monitor` 按分支与业务任务组 100% 精准聚合，不靠启发式猜测。
- **交互审批弹窗**：若出现 Codex 的 `"Would you like to make the following edits?"`、Claude 审批提示或 Antigravity 审批卡片，一律视为启动参数或 allowlist 配置错误，严禁反复人工点确认。只允许临时放行一次，或停掉终端修正启动参数后重建（Codex 用 `codex -a never -s workspace-write`；Claude 用有界 `--claude-allowed-tools`，严禁 `bypassPermissions`）。
- **上下文包预置工具链命令与只读复验临时目录**：在任务书中直接写明精确的工具链与测试命令模板（如 JDK/Maven、`.venv/bin/python -m pytest`、`pnpm test`），避免 worker 把回合耗在摸索环境上。`create-workers.sh` 为只读角色（`reviewer` / `design-reviewer` / `diagnosis`）自动预创建 `${guard_dir}/tmp-${guard_id}` 并注入 `PYTHONDONTWRITEBYTECODE=1` + `TMPDIR`（Codex 同时注入 `sandbox_workspace_write.writable_roots`），防止只读评审跑 `pytest` 时遇到 macOS Seatbelt 拦截 `/tmp` 报 `No usable temporary directory found` 或在仓库遗留 `.pyc`/`.pytest_cache`。若脱离 `create-workers.sh` 独立跑 `codex exec` 复验 Python 测试，请使用 `-s workspace-write -c 'sandbox_workspace_write.writable_roots=["/tmp/<dir>"]'` 并显式传 `PYTHONDONTWRITEBYTECODE=1 TMPDIR=/tmp/<dir> .venv/bin/pytest -p no:cacheprovider -o cache_dir=/tmp/<dir>/cache`。

## 三层监督机制

0. **CLI 原生双层 Stop Hook（`scripts/worker-stop-hook.sh`，“停止任务前必发消息”）**：
   - 由 `create-workers.sh` 自动装配（Codex 使用独立 `CODEX_HOME/hooks.json`；Claude 使用临时 `--settings` JSON，绝不碰 `~/.claude/settings.json` 或 `~/.codex/hooks.json`；Antigravity 使用全局命名 hook `cross-harness-orca-worker`，受 `ORCA_CROSS_HARNESS_WORKER=1` 隔离），并由 `dispatch-task.sh` 在 `${ORCA_WORKER_GUARD_DIR:-/tmp/orca-worker-guard}` 下写入单 worker 守卫状态 JSON。
   - **与人工会话 100% 隔离**：首先检查 `ORCA_CROSS_HARNESS_WORKER=1`；人工/非 worker 会话立即输出 `{}` 并返回 `0`。
   - **只读核验 Orca 状态**：仅通过 `orca orchestration check [--run <runId>] --all --json`、`inbox` 与 `task-list` 只读查询（绝不执行 `--ack` 或裸 `check`）。若已检测到 `worker_done`/`escalation`/`question` 或任务进入终态，则自动清理守卫文件并返回 `0`（`{}`）。
   - **自动拦停 + 确定性升级**：前 2 次过早停止（`ORCA_STOP_HOOK_MAX_NUDGES=2`）自动返回 `{"decision":"block","reason":...}` 迫使 CLI 立刻续跑；到达上限（或命中 `401 Unauthorized`、`context_length_exceeded`、`maximum context length`、`workspace path restrictions` 等硬错误时立即触发）由 Hook 确定性向 Orca 发送携带 `taskId` 与末条消息摘录的 `escalation`，标记 `escalated: true` 后返回 `0`（`{}`）。即便遇到服务端重启或工具调用丢失，也不会出现静默停止。
1. **事件驱动完成 + 防早停监护（主链路）**：派发后必须在同一回合立即后台挂起 `scripts/dispatch-watch.sh [--no-watchdog] [--keep-terminal] <dispatch_id> <task_id> [spec_file]`（退出码：`0` = 收到事件/任务终态，`2` = 超时，`3` = 启动门失败，`4` = 硬错误立即退出，`5` = 自动催促耗尽）。
   - 默认 `dispatch-watch.sh` 串联 `unstick-worker.sh` → `scripts/watchdog-worker.sh --dispatch <dispatch_id> --task <task_id>`（传 `--no-watchdog` 或设 `ORCA_DISABLE_WATCHDOG=1` 可回退到 `await-worker.sh`）。
   - **收到 `worker_done` 自动关闭终端（默认开启，与 worktree 清理彻底解耦）**：当 `watchdog-worker.sh` 观测到 `worker_done` 或 `task_status=completed` 时，默认自动调用 `orca terminal close --terminal <handle>` 关闭该 worker 终端进程（stderr 记录 `WATCHDOG_TERMINAL_CLOSED`，**绝不触碰 worktree、分支或报告**），避免面板残留僵尸终端与上下文污染；收到 `question` / `escalation` / 超时 / 硬错误 / 催促耗尽 / `task_status=failed|cancelled` 时绝不关闭以保留排查现场；需要复用同一终端时传 `--keep-terminal` 或设 `ORCA_AUTO_CLOSE_ON_DONE=0`。
   - **Watchdog 不变量**：**零模型切换**（只对既有 worker 终端操作，绝不更换或降级已配置模型）与**零邮箱副作用**（仅用 `orca orchestration check --peek --types worker_done,escalation,question --json` + `task-list` 检查，绝不跑裸 `check` 或 `--ack`）。
   - **Watchdog 退出行为**：检测到活跃运行指示（`Working`、`esc to interrupt`、`Hatching`、`Sprouting`、`Thinking`、`Sautéed`、`• Explored`、`• Ran `）时持续重置空闲计时；遇到 `401 Unauthorized`、`502 Bad Gateway`、`503 Service Unavailable`、`context_length_exceeded`、`maximum context length` 或 `workspace path restrictions` 立即返回 `4`（`WATCHDOG_HARD_ERROR`）；其余情况在空闲提示符持续 `--idle-grace-sec`（默认 20s）且未发 `worker_done` 时，通过 `orca terminal send --enter` 最多发送 `--max-nudges`（默认 3 次）递进中文催促，耗尽仍无响应则返回 `5`（`WATCHDOG_EXHAUSTED`）。
   - **单终端单 `--wait`**：严禁对同一终端并发挂两个 `--wait` 监听器；并行多个 worker 时，只保留一个不带 `--match-taskid` 的监听器，每收到一条消息后再重新挂起。
   - 消费排队批次消息时，一律调用 `scripts/await-worker.sh`（反复立即超时则换 `scripts/poll-worker.sh`）或显式传入 `check --ack <delivery_id>`；严禁手写裸 `orca orchestration check --ack`（`check` 返回 FIFO 批次数组且忽略 `--task`）。
2. **卡死巡检（兜底）**：按需设低频巡检（约每 9 分钟），非阻塞执行 `orca orchestration check` + `orca terminal read`，按屏幕状态分类处置：
   - **静默但正在干活**（spinner/进度活跃）：沉默不等于失败；向用户汇报已耗时与当前状态并继续等待，绝不自动取消或重复派发。
   - **停在空闲提示符且未发 `worker_done`**：先检查屏幕与 worktree（不要假设已提交），回收已有证据并由 Supervisor 独立复跑验证再推进（或通过 `orca terminal send --text ... --enter` 注入续跑提示；注意 `orchestration send` 无法唤醒处于空闲提示符的 CLI）。流水线结束后记得删除巡检定时任务。
3. **断连自愈**：监听器的任何超时或断连退出都视为一次唤醒而非失败；先核验 `orca status --json` 状态再重新挂起监听。

每次状态变化后用一句话向用户同步进展。

## 并行派发（同 worktree 并发写 & 独立 worktree 并发）

派发前先按 [Worker 派发模式](../../../SKILL.md#worker-派发模式) 核对本机设置与用户当次指令。串行模式下逐个运行 worker。

并发派发分两种模式，均要求并行子任务的 `Allowed files` 写范围**严格不相交**：

1. **同 worktree 并发写（写并发、提交串行）**：适用于文件范围零重叠、且不会互相污染构建目录的并发任务（如 `implementer` + `records`，或改动不同模块的 2–3 个 worker）：
   - **强制各自配互不相交的 `--scope-file`**（`.orca-scope.json` 物理拦截范围外写入，不得省略）；
   - **强制加 `--no-commit`**（worker 只改文件、不跑 `git add`/`git commit`，彻底消除 `.git/index.lock` 与分支 `HEAD` 竞态）；
   - 每个子任务 `worker_done` 并验证通过后，由 **Supervisor 串行按精准路径提交**：`git add -- <file1> <file2>` 后执行 `git commit --only -m "<中文>" -- <file1> <file2>`，绝不碰并行中其他 worker 的未提交改动。
2. **独立 worktree 并发**：适用于文件范围有潜在重叠、改动 `pom.xml`/`package.json` 或需要隔离构建产物的并发任务：
   - 每个并行 worker 使用独立 Orca worktree 与分支，强制各自配 `--scope-file` 与独立评审；
   - worker 若在自身分支提交，**严禁 `git add -A` / `git add .` / `git add --all` / `git add -u` 与 `git commit -a`**，只允许 `git add -- <explicit_files>` + `git commit --only`（Antigravity 守卫 `agy-pre-tool-guard.sh` 已机械拦截广撒网 add/commit 并对 `git add` 路径校验 scope）；
   - Supervisor 按远端同步门禁依次串行合并到用户选定的 `<目标分支>`；`impact=I3`（或 `L3`）并行改动合并后须补一次合并态终审（见 `cross-harness/references/tiering-guide.md`）。
3. **共享运行态资源约束**：涉及同一测试库写数据、或抢同一本地服务端口（Playwright / 后端联调）的测试步骤仍须串行执行，避免测试数据与端口互相污染。

## 基础设施故障处置

遇到 API 5xx、网络中断、启动失败或工具崩溃时，统一通过 `ask`/`escalation` 上报，并将精确报错输出记入 `06-过程记录.md`。此类故障既不算实现失败，也不算代码评审缺陷。严禁私自设定“试了 N 次就悄悄放弃”的静默上限，必须显式升级上报。

## 收尾清理（worktree 须在验证并合并后执行）

**关闭终端进程 ≠ 清理 worktree**：`watchdog-worker.sh` 收到 `worker_done` 后可自动关闭该 worker 终端进程，但 **worktree 清理绝不能作为收到 `worker_done` 后的自动反射动作**，必须按顺序完成：
1. 在 worktree 仍存在时，先回收报告、diff 与全部验证证据。
2. 确认验证已通过，且所有代码提交均已合并进用户选定的 `<目标分支>`（仅已验证的纯报告任务才可传 `--allow-no-code`）。
3. 将需归档的报告与证据复制到正式任务档案目录，且不覆盖内容不同的既有文件。
4. 若终端此前传了 `--keep-terminal` 仍未关闭，先关闭对应的命名 agent 终端（`scripts/stop-workers.sh`），再运行：
   ```bash
   scripts/cleanup-worker.sh --worktree <path> --merged-into <目标分支> --reports-dest <archive-dir> [--allow-no-code]
   ```
5. 默认保留本地 worker 分支。若 `cleanup-worker.sh` 拒绝清理（存在脏追踪文件、未合并提交、`outputs/` 之外的未追踪/忽略文件、报告同名冲突，或用户要求保留现场），立即保留该 worktree 并记录准确保留原因——严禁手工强删。
