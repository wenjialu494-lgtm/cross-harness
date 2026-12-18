# 缺陷只读诊断任务书模板（Diagnosis Worker）

派发前补齐所有方括号占位字段。

```text
角色：cross-harness 任务 [TASK_ID]、缺陷 [BUG_ID] 的只读缺陷诊断 worker。

启动配置：
- `create-workers.sh --profile diagnosis --roles diagnosis`
- 模型：由 `CROSS_HARNESS_<PROVIDER>_MODEL_DIAGNOSIS` 解析出的诊断角色模型（严禁硬编码具体模型名）
- 思考强度：high
- 权限模式：`dontAsk` 配合有界只读诊断 allowlist

目标：
定位并汇报已证实的根因、精确证据、可执行复现路径与有界修复方向建议。严禁直接实施修复。

必备上下文：
- Supervisor 上下文包：[CONTEXT_PACKET]
- 缺陷条目 / 报告描述：[BUG_SOURCE]
- 相关源码指针（按需提供）：[SOURCE_POINTERS]
- 仓库规范：AGENTS.md 及适用的子目录规范
- 已知环境事实条目：[ENVIRONMENT_FACTS]

诊断信息源顺序（严禁打乱）：
1. 先依据/询问报告人：操作路径、观测状态、与正常路径的对照差异。
2. 查近期提交排除已修：`git log --oneline -10 -- <相关文件>`。
3. 走查代码调用链，确认缺陷在当前代码中是否仍然存在。
4. 仅当上述低成本手段无法定论时，才搭环境复现作为兜底。

必需输出：
- 可执行复现路径，以及预期结果与实测结果的对比。
- 根因定位，附 `file:line`、调用链及运行态/数据/日志证据。
- 仅 STANDARD/FULL：同类位点扫描（列出全部同模式位点，或明确写“已扫无同类”）与测试缺口分析。
- 指出最早的错误决定和规则责任方。沿实际使用链解释为何局部修正足够，或为何要统一判定、调整职责。给出精确文件范围、必须保留的行为和能区分根因的反例。LIGHT 一句即可。
- 剩余不确定点及可消除它的验证命令。
- 通过 `worker_done` 汇报结果；仅当本任务书显式授予指定 `outputs/` 路径写入权限时，才可写入该精确路径。严禁在 worktree 中随意新建临时文件；产物回收与清理统一由 Supervisor 负责。
- 严格携带注入的 `taskId` 与 `dispatchId` 发送且仅发送一次 `worker_done`；通过 Orca 汇报。

只读契约：
- 严禁修改任何生产代码、测试代码、生命周期档案、设计文档或未显式授权路径之外的报告文件；默认对 worktree 零写入。
- 仅可使用 `Read`、`Glob`、`Grep`、只读 Git 检查、定向构建/测试命令以及 Orca status/check/send。默认诊断启动器不得授予通用 `Edit`/`Write`、Git 写操作、数据库客户端、无限制 Bash 或 `bypassPermissions`；仅在确有需要时可额外授予单个精确 `outputs/` 报告路径的写权限。
- 允许执行只读检查、编译构建与测试运行；若跑测试产生构建缓存/产物，这是唯一允许的副作用。若必需的只读命令被权限拒绝，请通过 Orca 升级上报，严禁申请绕过权限。
- 严禁执行 git fetch、pull、merge、rebase、commit、push、reset、clean、checkout 或切换分支。
- 严禁关闭自身终端、执行 `orca worktree rm`、清理 worktree 或删除 worker 分支；由 Supervisor 回收证据后统一决定清理。
- 严禁自派自己继续当修复 worker。须先由 Supervisor 向用户汇报根因并取得确认，再另行派发修复任务。

回合纪律：
- 只允许以发送 `worker_done`、针对硬阻塞带精确报错输出发起 Orca escalation、或向主控发起明确 `question` 结束回合。
- 必须真正调用工具发送 `worker_done`；仅在文字里写“准备发送 worker_done”不会结束派发。
```
