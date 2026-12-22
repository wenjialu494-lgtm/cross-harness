# 需求、任务与派工

## 先登记再开工

主控先定位仓库对应的正式工作区，按需求、已有任务标题和范围查重。默认看板用 project-dashboard 的 `list_requirements`、`list_tasks`。查不到旧任务时检查工作区、权限和历史编号，避免另建同名副本。新需求通过 `create_requirement` 登记，同一需求下每个独立验收成果用 `create_task(requirement_id=…)` 关联。记录回传 ID，并重新读取核对。跨仓交付在任务范围中列清各端责任。

例如一条“查询回复与进度一致”的需求，可以拆为“服务端区分未执行、失败与空结果”“页面按真实进度显示”“双通道联合验收”。前两项可以独立设计和验证，最后一项依赖前两项。一个任务派多个执行角色时复用同一正式任务号。每个任务按风险单独定级，逐项绑定原意、正反例和实际展示证据。

看板任务正文示例，验收标准、依赖各占一行。无依赖也要明确写出。以此格式补充缺字段的旧任务时保留已有记录。
```text
范围：查询结果与错误展示
验收标准：同一请求返回空列表和执行失败分别显示；不向单任务用户暴露目标序号。
依赖：101,102
```
依赖使用同工作区任务的实际 ID，直接依赖只允许已完成项。外部准备和等待事项写在任务范围与状态中，不依赖计划中的任务；无依赖写“依赖：无”。看板任务与父需求均须允许开工。完成、冻结、被阻塞、未知状态和缺证时停止。已有文档或桥接命令不能代替真实状态。不要直接在项目之间沿用上一个任务的环境变量。

## 父任务与原生子任务

- 单条需求可拆为多个独立任务。单个主任务内若含多段可独立验收的逻辑链，在同一父任务下用 `create_subtask` / `update_subtask` 管理 2～4 个原生子任务，逐项标清编号、归属仓、逻辑范围与 TC 子集，避免平铺为零散主任务。
- 派工仍经 `task_gate.py --task-id <父任务ID>` 核验，任务书注明当前负责的子任务编号。全部子任务完结且端到端验收通过后，再用 `close_task` 关闭父任务。

## 回读与派发

以下数字仅为示例。默认看板请在受信环境提供 `PROJECT_DASHBOARD_MCP_BASE_URL`、`PROJECT_DASHBOARD_MCP_TOKEN`，脚本使用与看板 MCP 相同的只读 API，并回读工作区、父需求、任务与依赖。先读取 `/api/workspaces` 确认工作区存在，再读取 `/api/requirements/<id>`、`/api/tasks/<id>` 与依赖任务，桥接指令本身不算核验。可改用 `CROSS_HARNESS_DASHBOARD_SOURCE=claude` 明确选择本机 `~/.claude.json` 中已配置的 project-dashboard 连接。勿将配置、密钥或凭据写入仓库、命令参数或任务书。脚本不会调用模型。

```bash
# 在项目目录内，变量只对本次调用生效
gate="$HOME/.agents/skills/cross-harness/scripts/task_gate.py"
CROSS_HARNESS_WORKSPACE_ID=7 CROSS_HARNESS_REQUIREMENT_ID=10 \
  python3 "$gate" --repo "$PWD" --task-id 103

# 有效登记、范围授权、角色解析、额度和上游评审均满足后才可派工
CROSS_HARNESS_WORKSPACE_ID=7 CROSS_HARNESS_REQUIREMENT_ID=10 \
  python3 "$gate" --repo "$PWD" --task-id 103 --worker-start \
  --item "$item" --run "$run" --agent "$agent" --model "$model" \
  --worktree "$selector" --spec-file "$spec"
```

- `--worker-start` 后均为 Orca 原生参数。命令回执中的 Orca 事项、执行任务和 Dispatch 编号另行关联。核验信息写 stderr，启动结果写 stdout；失败返回 2，不启动代理。原生 Orca 命令不加载此脚本，主控不得绕行。给已开会话追加工程任务也先单独回读。查询、帮助、角色解析与 dry-run 不等于派发。
- `scripts/runner.sh dispatch`、Orca 的 `create-workers.sh` 和 `dispatch-task.sh` 在真实运行前核验。旧版派工的 `--task` 是 Orca 执行任务，`--task-id` 是正式看板记录；也可用 `CROSS_HARNESS_TASK_ID`。项目配置以 `--repo`、创建终端时的 `--cwd` 或当前目录为准。不要单独执行底层 provider。
- 显式选择 local 的项目在已登记的任务 JSON 中提供 `task_id`、`title`、`status`、`requirement_id`、`acceptance`、`dependencies`（数组）。GitHub 项目用 Issue 数字编号，正文另加“需求：R1”，依赖填同仓 Issue 编号。两者都核对指定的需求标识。默认看板还读取父需求和工作区。看板故障时禁止自动换源。
- 核验只查任务存在、需求归属、可用状态、验收字段及直接依赖。语义仍由主控负责。汇报按“需求 → 任务 → 用例 → 证据”展示，漏项需登记并安排，延期保留理由。测试固化了用户禁止的表现时，即使全部通过也需记录不一致并复核。
