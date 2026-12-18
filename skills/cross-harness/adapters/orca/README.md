---
name: cross-harness-orca
description: Supervise STANDARD/FULL registered cross-harness work through Orca manual orchestration with role-specific workers whose agent (Codex, Claude, Antigravity or any configured provider) is chosen per role by configuration. Use for staged module delivery or when the user explicitly requests Orca, multiple agents, or a specific agent for design, implementation or review. Do not use the full Orca lifecycle for ordinary LIGHT work; LIGHT code/test edits still use a child worker under cross-harness.
---

# Cross-Harness Orca 编排层

面向 `cross-harness` STANDARD / FULL 任务的监督编排层。任务业务状态唯一存储在 project-dashboard MCP 与任务档案中；Orca 仅负责调度与协调 worker。严禁修改 `cross-harness` 使其反向依赖 Orca。

## 必读 Skill 与入口路由

1. 先阅读 `cross-harness`（统筹全部生命周期、定级、验收、提交与门禁规则）、`orchestration` 与 `software-design-principles`（Spec / Design-Reviewer / Implementer / Reviewer 通用的跨语言设计、重构与反过度设计准则）；当变更涉及特定技术栈文件时，按仓库 `.cross-harness.toml` / `.cross-harness.json`（`coding_standards`）或当前活跃技术栈加载对应编码规范 skill（例如 `java-dev` / `python-dev`）。
2. 远端同步前仅读取 `task_plan.md` 路由字段。**LIGHT** 任务一律退回 `cross-harness` 单文件记录流程（代码/测试改动仍由子 worker 执行）。只读讨论保持只读，不创建任何 Orca 状态。
3. **宿主边界**：主会话模型由宿主环境自行选择，绝不由 `create-workers.sh` 或 `CROSS_HARNESS_*` 控制。

## 角色契约

| 角色 | 启动参数 (`create-workers.sh`) | 职责与边界 |
|---|---|---|
| **Supervisor（主会话）** | — | 编排、定事实清单、MCP 状态同步、远程同步/建分支/提交/合并/推送、终验复核（含 `git diff` 核对档案）与清理。**不亲手改代码/测试、写设计文档或大段过程档案**（除非用户当场明确授权并原话留档）。 |
| **Records Worker** | `--profile records --roles reviewer`（或 `implementer`） | 轻量档案落盘专员（`group/md-records`，`effort=low`）：仅依据 Supervisor 提供的已核实事实包按模板写入/追加人工可读业务总结与脚本未采集的人工事实（如需求变更摘要、人工裁决原话、残余风险）；客观 `RESOLUTION`/`DOWNGRADE`/`ESCALATION`/`SAME-FAMILY`、Worker 流水与门禁表由 `events.jsonl` + `scripts/render-metrics.sh render-log` 自动渲染，不再手工抄录；严禁脱离事实包自由总结或改写业务/测试代码。 |
| **Spec Worker**（默认 Claude） | `--profile requirements --roles spec`（兼容别名 `requirements`/`designer`） | 一次会话完成需求消化、初版冻结 `04-测试用例.md`、`03-开发设计.md` 与执行落点/`acceptance-runbook.md`；不写业务代码、不推进状态。 |
| **Design Reviewer**（默认 Codex） | `--profile requirements --roles design-reviewer` | 跨族覆盖对账 + 设计/fix-plan 评审（只读，输出 P1/P2 + 环境事实二问 + PASS/FAIL）；**FULL 与 `impact=I3` 或 `complexity=L3` 的 STANDARD 必走**（不得 `skipped`），最多 2 轮。 |
| **Diagnosis Worker**（默认 Claude） | `--profile diagnosis --roles diagnosis` | 缺陷只读诊断（Claude：`dontAsk` 最小读权限、无 Edit/Write；Antigravity：policy `allow_write=false`）：先问报告人 → git log 查重 → 代码链路 → 复现兜底；不改代码/测试/档案，须经用户确认根因后再派 fix。 |
| **Implementer**（默认 Codex） | `--profile standard\|full\|critical --roles implementer` | 仅改指派范围，先可执行 RED 再最小 GREEN；Codex 用 `-a never -s workspace-write` + Orca IPC 网络，其他 provider 以各自守卫等价约束；仅可在自身 worktree 分支按任务书做中文提交，永不 fetch/merge/push/checkout。 |
| **Reviewer（白盒代码评审）**（默认 Claude） | `--profile standard\|full\|critical --roles reviewer` | 只读白盒代码质量与隐蔽暗雷终审（`dontAsk` 有界 allowlist + 隔离只读 `TMPDIR` + 可选 `--scope-file`）：专注并发竞态、事务半写、权限/租户隔离、边界空值、设计原则与测试真实性，输出 P1/P2、`TIER-AUDIT` 与 `PASS/FAIL`；`I3` 强评审须复跑核心 RED/GREEN。`review_strength: standard` → `--profile standard --roles reviewer`（推荐 `effort=medium`）；`review_strength: strong` → `--profile critical --roles reviewer`（与 Tier 无关，不要用 `--profile full` 代替强评审）。纯单模块无页面/无联调的常规 STANDARD 可由此节点合并收口；**凡含页面交互、前后端联调、桌面 GUI 或 `FULL` / `I3` 任务，黑盒实测交由下方独立 Validator 节点执行**。 |
| **Validator（独立黑盒实测）**（默认 Claude；可按视觉/GUI 能力配任意 provider） | `--profile standard\|full\|critical --roles validator` | 独立黑盒实测验收节点（全新会话，**严禁看 `03-开发设计.md` 与业务源码**，仅读 `04-测试用例.md` + `acceptance-runbook.md`）：Web 交互主力用 Playwright / `orca browser` 并对截图做肉眼视觉巡检；仅原生桌面 App / 系统弹窗 / 非 DOM 控件等场景按需调用 `orca computer`（Computer Use）；纯接口直打运行态服务，产出脱敏 `evidence.json` 与逐条实测结论（任务书见 `references/validator-worker.md`）。 |

### Provider 配置（谁来跑哪个角色）

上表角色名后括号里的 agent 与“启动参数”列只是**默认映射**。每个角色都可配置成任意 provider（内置 `codex` / `claude` / `antigravity`，也可在 `~/.cross-harness/providers/<name>.sh` 放自定义插件，**不限定范围**）：

- 配置：`CROSS_HARNESS_PROVIDER_<ROLE>[_<PROFILE>]=<provider>`（同 `.cross-harness.env` 分层），临时覆盖用 `create-workers.sh --provider <role>=<provider>`；`--list-providers` 列出可用 provider 及其模型族。
- 被选中的 provider 必须有自己的模型键 `CROSS_HARNESS_<PROVIDER>_MODEL_<PROFILE>`，缺失即在建终端前报错。
- **跨族互审默认强制**：`implementer↔reviewer`、`spec/requirements/designer↔design-reviewer` 解析到同一模型族时 `create-workers.sh` 报错（`records` 档除外）；例外须 `--allow-same-family --same-family-reason "<原因>"`，并把输出的 `SAME-FAMILY` 行与 `RESOLUTION`（现含 `provider-source`/`family`）一并记入 `06-过程记录.md`。
- `antigravity` 用本机官方登录的未修改 `agy`（不走 magpie、不抽凭证、不做 raw model proxy），守卫通过全局命名 hook 安装；官方新版条款明确允许作为外部 harness 的子 Agent 并发调用，按 `references/worker-ops.md` 并发纪律支持小规模并发（建议 2–3 个以内，注意单号速率与额度）：同 worktree 并发写必配互不相交 `--scope-file` + `--no-commit`（写并发、Supervisor 精准路径串行提交），独立 worktree 并发须串行合并且严禁 `git add -A / . / -u` 与 `git commit -a`。细则与插件契约见 `scripts/providers/README.md`。

## 模型强度与 Worker 启动

| 环节 | 首选 | 显式升档 (`--escalate --escalation-reason`) | 显式降级 (`--allow-downgrade --downgrade-reason`) |
|---|---|---|---|
| Spec（需求+用例+设计）/ 只读诊断 | `<Spec/Diagnosis 角色模型>`（`high`） | 原模型升 `effort=xhigh`（或配 `ESCALATION_MODEL`），限 1 次 | `<备用模型>`（`effort=high`） |
| 跨族对账+设计评审 / 代码评审 / 独立验收 | `<评审角色模型>` | 不因评审强度升 Tier；`I3` 的 STANDARD 单点启用强评审（reviewer 用 `--profile critical`，设计评审用 `--roles design-reviewer`）；仅当护栏包过程中命中 `L3` 触发项才升 FULL | `<备用模型>`（`effort=high`） |
| 代码实现 / 写 RED 复现测试 | `<Implementer 角色模型>`（`high`） | 原模型升 `effort=xhigh`（或配 `ESCALATION_MODEL`），限 1 次 | `<备用模型>`（`effort=high`） |

- 配置优先级与预检见 `cross-harness/references/model-config.md`（CLI > `$CROSS_HARNESS_CONFIG` > `./.cross-harness.env` > `~/.cross-harness/config.env` > env > 缺失报错；`--dry-run` 跳过预检）。每次 dispatch 须把 stderr 输出的 `RESOLUTION`（及降级/升档时的 `DOWNGRADE` / `ESCALATION`）行记入 `06-过程记录.md`。
- **升档与人工介入闭环**：出方案 2 轮实质性 P1 FAIL、写代码/写 RED 2 轮同根因 P1 FAIL 或命中 `Re-plan if` 熔断、诊断 1 轮无确凿根因或修后 RED 未转绿打回 DIAG 时，先停旧 worker 终端，再新开干净会话以 `--escalate --escalation-reason "<原因>"` 执行**唯一 1 次升档兜底**（实现升档前由 Supervisor 先判 diff 是接着修还是 `reset` 重写；严禁破坏跨模型家族互审）。升档轮仍不过立刻置 `blocked` 并交付 4 行人工决策包（卡点轮次 / P1 与报错事实 / 根因归类 / 4 个处置选项）。
- **magpie 路由组模式**：模型可配置为 `group/<name>`，由 magpie 负责组内路由与自动 failover（组内首选失败自动切下一位，无需 `--allow-downgrade`）；组默认 `effort=agent` 透传启动参数强度，`RESOLUTION` 记录组 ID，实际模型与实际 `effort` 从 `magpie usage --csv` 补记到 `06-过程记录.md`。显式 fallback 仅用于 magpie 组外的裸模型降级。
- **严禁擅自更换/降级用户配置的模型组**：除上述显式 `--escalate` / `--allow-downgrade` 规则外，防早停监护（`watchdog-worker.sh`）与跨目录启动（`--cwd <dir>`）均严格保持原配置模型不变。跨仓库任务请传 `create-workers.sh --cwd <dir>`（自动预信任目录；Codex 注入 `-C <dir>`，Claude / Antigravity 注入 `cd <dir> &&`，避免跨工作区路径拦截）。
- **严禁裸跑 `orca orchestration worker-start --agent <agent>` 启动 worker**（缺少守卫且交互式审批弹窗会阻塞流水线）。使用[任务登记核验](../../references/registration.md)入口。原生模式由 `task_gate.py --worker-start` 转交，旧版分步模式使用 `scripts/create-workers.sh` 和 `scripts/dispatch-task.sh`。下列示例运行前需设置正式任务、需求和适用的工作区编号。

```bash
scripts/create-workers.sh --worktree active --profile requirements --roles spec
scripts/create-workers.sh --worktree active --profile requirements --roles design-reviewer
scripts/create-workers.sh --worktree active --profile diagnosis --roles diagnosis
scripts/create-workers.sh --worktree active --profile standard --roles implementer
scripts/create-workers.sh --worktree active --profile standard --roles reviewer
scripts/create-workers.sh --worktree active --profile critical --roles reviewer
scripts/create-workers.sh --worktree active --profile standard --roles validator
scripts/create-workers.sh --worktree active --profile records --roles reviewer
```

- **Scope 机械护栏（Claude / Antigravity）**：在 worktree 根写 `.orca-scope.json`（`{"allowed": [...]}`）并传 `--scope-file`，PreToolUse hook 物理阻断范围外写入（Claude `exit 2`；Antigravity 经 `agy-pre-tool-guard.sh` 返回 `deny`，复用同一个 `scope-guard.sh`）。

## 派发前检查（Preflight）

1. 通过 MCP 定位权威任务，确认 tier、stage、OUT 范围及已有产物。
2. 检查 `git status --short` 并完成 `cross-harness` 远端同步门禁（Remote Sync Gate），同步后重载活跃阶段文档。
3. **实时环境事实门（DEV/TEST、运行态实查和设计/代码评审前）**：通过 `skills/cross-harness/scripts/resolve-project-config.sh --repo <repo>` 读取仓库配置并配合 `skills/cross-harness/scripts/resolve-env-facts.sh --repo <repo>` 7 级定位当前项目环境事实清单（自动兼容 `.cross-harness.toml`/`.cross-harness.json` `env_facts_path`、`02document/环境事实清单.md`、`docs/环境事实清单.md`、`docs/env-facts.md`、`ENV_FACTS.md` 与显式 `--file` / `CROSS_HARNESS_ENV_FACTS_FILE`）并直接重读，可选运行 `skills/cross-harness/scripts/check-env-facts.sh` 做防漂移巡检；按任务域关键词核对触发条目并写入当次精简上下文包（`references/context-packet.md`）；不得用历史记忆或 `CLAUDE.md` 代替磁盘实查，新验证事实最迟合并前按既有格式追加落档。
4. 实测 `orca status --json`（要求 runtime + graph ready）并检查 `orca orchestration task-list --json` 与 `orca terminal list --worktree active --json`。**禁止凭历史印象降级**——仅实测失败时才可降级，并当场在 `task_plan.md` decisions 记录实测输出与替代方案。
5. 仅启动当前阶段需要的角色（默认先实现、后起评审；无歧义时可复用活跃 worker）。

## 动态任务 DAG

### STANDARD（轻量 3~4 次交接 — `L2·I2` 日常甜点区）
```text
Spec (--roles spec: 03设计+04用例)
  → [常规 L2·I2 默认跳过 design-reviewer；仅 impact=I3 或 complexity=L3 必加 design-reviewer，不得 skipped] → 用户确认方案与用例
  → Implementer (RED→GREEN+自测)
  → 独立 Reviewer (--roles reviewer: 白盒代码质量与暗雷终审，输出 TIER-AUDIT；常规 L2·I2 用 --profile standard 推荐 effort=medium；I3 须 --profile critical 强评审)
  → [含 UI 行为变更 / 前后端联调 / 桌面 GUI 时拆出独立黑盒实测节点：Validator (--roles validator, --stage validate, 只读 04+runbook → Playwright+视觉巡检/按需 Computer Use → evidence.json)；纯单模块后端常规 STANDARD 可由 Reviewer 合并收口]
  → Supervisor 终验 + validate-gates → 用户授权合并
```

### FULL（完整 5 次交接）
```text
Spec (--roles spec: 01需求+04初版用例+03设计+runbook)
  → Design Reviewer (--roles design-reviewer: 覆盖对账+设计评审, ≤2轮)
  → 用户确认设计+用例冻结
  → Implementer (PLAN→DEV, RED→GREEN+自测)
  → 独立 Reviewer (--roles reviewer: 白盒代码质量与暗雷评审, 同阶段≤3轮)
  → 新盲测 Validator (--roles validator, --stage validate: 只读 04+runbook 独立黑盒实测 → evidence.json)
  → Supervisor 终验 + validate-gates → 用户授权合并
```

### 缺陷修复（Bug Fix）
```text
REGISTER → Diagnosis (--roles diagnosis, 只读) → 主会话汇报 + 用户确认根因
  → [FULL 或 impact=I3/complexity=L3 的 STANDARD: design-reviewer 评审 fix-plan, ≤2轮]
  → Implementer (独立修复分支 worktree, RED→GREEN+回归)
  → 独立 Reviewer → Supervisor 终验 + 合并 → 记入所属任务 08-Bug修复记录.md
```

## 派发与评审执行

- **Dispatch 流程**：`scripts/create-task.sh`（默认前置 `<!-- orca-meta: {...} -->` 元数据与 `[执行纪律]` 防纯计划空转，`--raw-spec` 跳过两者；支持可选 `--repo`、`--branch`、`--group`、`--group-title`、`--stage <audit|design|implement|review|validate|records>`、`--cwd <dir>`，未传 `--repo`/`--branch` 时自动从当前或 `--cwd` 指向的 Git 仓库识别。Supervisor 派发多阶段任务如 `implement` / `review` / `validate` / `records` 时务必传入 `--group` 与 `--stage`，供 `orca-monitor` 按分支与业务任务组 100% 精准聚合）→ `scripts/dispatch-task.sh`（内置自动注入与落地校验，支持识别 `Working`/`esc to interrupt`/`• Explored`/`• Ran ` 避免长任务书滚出误报）→ 立即后台挂 `scripts/dispatch-watch.sh [--keep-terminal] <dispatch_id> <task_id> <spec_file>`（默认串联 `unstick-worker.sh` + `watchdog-worker.sh`，收到 `worker_done`/`completed` 时默认自动关闭该 worker 终端进程但不触碰 worktree，遇到 `question`/`escalation`/异常保留现场，需复用终端可传 `--keep-terminal` 或设 `ORCA_AUTO_CLOSE_ON_DONE=0`；退出码 `0`=事件/终态、`2`=超时、`3`=启动门失败、`4`=硬错误立即退出、`5`=自动催促耗尽；传 `--no-watchdog` 或 `ORCA_DISABLE_WATCHDOG=1` 可回退 `await-worker.sh`；细则见 `references/worker-ops.md`）。`create-workers.sh`、`dispatch-task.sh` 与 `dispatch-watch.sh` 均支持可选 `--task-dir <dir>` 或环境变量 `CROSS_HARNESS_TASK_DIR` 自动向 `<task_dir>/evidence/events.jsonl` 追加结构化事件（默认未配置时零副作用），收尾时运行 `scripts/render-metrics.sh render-log --task-dir <dir>` 幂等更新 `06-过程记录.md` 事实区块，或运行 `scripts/render-metrics.sh metrics [--json]` 统计跨模型工程度量。`watchdog-worker.sh` 仅用 `--peek` 检查邮箱，**严禁在主流程手写裸 `orca orchestration check --ack`（不带 `<delivery_id>` 不生效，会导致旧批次永久堵死 FIFO 队首、后续 `worker_done` 无法推进唤醒）**：消费邮箱必须传显式 `--ack <delivery_id>` 或统一使用内置显式 ack 的 `scripts/await-worker.sh` / `scripts/poll-worker.sh`。
- **Worker Stop Hook（停止任务前必发消息）**：`create-workers.sh` 为 Codex（独立 `CODEX_HOME/hooks.json`）、Claude（`--settings` 临时配置）与 Antigravity（全局命名 hook `cross-harness-orca-worker` + `agy-stop-hook.sh` 适配）自动注入 `scripts/worker-stop-hook.sh`，`dispatch-task.sh` 自动写入守卫状态；通过 `ORCA_CROSS_HARNESS_WORKER=1` 与人工会话 100% 隔离。若 worker 未发送 `worker_done`/`question`/`escalation` 即企图结束回合，Hook 前 2 次自动返回 `{"decision":"block"}` 强制续跑，第 3 次（或命中 `401 Unauthorized` / `context_length_exceeded` / `workspace path restrictions` 等硬错误时立即）由 Hook 确定性向 Orca 发送 `escalation` 后放行，确保即使服务端重启或单轮空转也不可能静默停止。
- **任务书模板**：按角色选用 `references/diagnosis-worker.md`、`references/implementation-worker.md`、`references/review-worker.md`、`references/validator-worker.md` 与 `references/context-packet.md`，并附精确工具链/测试命令及中文 commit 要求。
- **Review 失败处置**：Supervisor 核实可触达性与范围后，仅将已确认 P1 转为有界 implementer 修复任务并记入 `08-Bug修复记录.md`，修完另起新 reviewer 复审任务（永不覆盖历史 FAIL）；P2 留待收尾用户裁决。
- **验收与门禁语义**：`04-测试用例.md`、盲测隔离、`ESCALATED`、`evidence.json`、`gates.json` 与 `validate-gates.sh` 统一以 `cross-harness/references/acceptance-flow.md` 为准；阶段切换校验使用 `scripts/validate-stage.sh <task_dir> <target_stage>`。

## 收尾门禁与取消清理

收尾前逐项确认 `references/supervisor-checklist.md`：实现与评审均有效 PASS、新鲜验证全绿、`skills/cross-harness/scripts/validate-gates.sh` 通过、业务意图注释与 diff 干净、远程同步与 `RESOLUTION`/`DOWNGRADE` 已落档、按 `references/worker-ops.md` 安全清理 worktree（默认保留本地分支）；**单个任务/缺陷评审 PASS 后即由主会话将该任务对应代码、测试与过程档案精准提交到本地当前开发分支（排除无关脏文件，中文 commit）**，MCP 状态与交付物同步后等用户授权跨分支合并或推送。

取消时仅关闭本流程创建的命名终端（`scripts/stop-workers.sh`），除非用户明确要求否则不调用 `orchestration reset`，不回退业务文件。

## 资源清单

- `references/worker-ops.md`：启动冒烟、三层监督、unstick、并行 worktree、基础设施故障与安全清理
- `references/supervisor-checklist.md`：派发/收尾核对清单
- `references/{context-packet,diagnosis-worker,implementation-worker,review-worker,validator-worker}.md`：任务书与上下文模板
- `config.example.env`：worker 模型与 effort 配置模板
- `scripts/providers/`：provider 插件（`codex.sh`、`claude.sh`、`antigravity.sh`）与 `README.md`（角色→provider 配置、跨族互审、插件契约）；`agy-pre-tool-guard.sh` / `agy-stop-hook.sh` 为 antigravity 的守卫适配器
- `scripts/runners/orca.sh`：`cross-harness` `runner.sh` 统一编排契约的外部 Orca 插件（依赖倒置：软链至 `~/.cross-harness/runners/orca.sh` 或传 `CROSS_HARNESS_RUNNER_DIR` 后即可通过 `cross-harness/scripts/runner.sh --runner orca` 统一调用）
- `scripts/`：`create-workers.sh`（支持 `spec`/`requirements`/`designer`/`design-reviewer`/`diagnosis`/`implementer`/`reviewer`/`validator`/`both` 与 `--cwd <dir>`、`--task-dir <dir>`）、`_config.sh`、`create-task.sh`、`dispatch-task.sh`、`dispatch-watch.sh`、`watchdog-worker.sh`、`worker-stop-hook.sh`、`await-worker.sh`、`poll-worker.sh`、`unstick-worker.sh`、`scope-guard.sh`、`status.sh`、`stop-workers.sh`、`cleanup-worker.sh`、`validate-stage.sh`、`validate-gates.sh`（兼容 wrapper）、`render-metrics.sh`（`render-log` / `metrics`）、`test-scripts.sh`
