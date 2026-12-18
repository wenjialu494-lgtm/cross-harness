# 独立白盒评审任务书模板（Review Worker）

本节点专注**白盒代码质量、设计原则与隐蔽逻辑/安全/并发暗雷**；**本阶段严禁跑 Playwright 或真浏览器实测**，黑盒页面交互、联调与截图视觉验收统一交由下游独立实测节点（`--roles validator`，见 `references/validator-worker.md`）。派发前补齐所有方括号占位字段。

```text
角色：cross-harness 任务 [TASK_ID]、步骤 [CURRENT_STEP] 的独立评审 worker。

评审对象：
- 对应的实现任务：[IMPLEMENTATION_TASK_ID]
- Supervisor 上下文包：[CONTEXT_PACKET]
- 任务归属 diff：[DIFF_SCOPE_OR_COMMAND]
- 验证证据：[VERIFICATION_EVIDENCE]
- 相关契约指针（按需提供）：[SOURCE_POINTERS]

评审纪律：
- 仅在实现稳定后评审，严禁评审仍在持续变动的 diff。
- 对业务代码默认保持只读。
- 使用 `create-workers.sh` 启动的只读角色（`reviewer` / `design-reviewer` / `diagnosis`）已自动注入 `PYTHONDONTWRITEBYTECODE=1` 与隔离可写 `TMPDIR`（Codex 同步通过 `sandbox_workspace_write.writable_roots` 放行该临时目录）。复跑 Python 测试时请优先使用 `.venv/bin/pytest -p no:cacheprovider -o cache_dir="${TMPDIR:-/tmp}/pytest-cache" -v`（零 `.pyc`/`.pytest_cache` 仓库污染，且避免只读沙箱触发 `No usable temporary directory found`）。
- 仅在主控显式指定 [OPTIONAL_REPORT_PATH] 时才可写入该报告文件；否则直接通过 `worker_done` 汇报。
- 严禁亲手修改或顺手修复发现的问题。
- 除 [OPTIONAL_REPORT_PATH] 外，严禁创建任何过程文档产物（任务记录、设计文档、归档文件）；本派发任务书覆盖常驻 `CLAUDE.md`/`AGENTS.md`/skill 中的流程要求。
- 严格保留所有既有未提交改动，严禁翻看无关密钥或本地配置。
- 启动器使用 `dontAsk` 与有界 allowlist，严禁请求交互式审批。若必需命令被权限拒绝，请基于已有允许证据继续评审，或发送 Orca escalation 写明具体缺失命令与原因。
- Worker 通信仅允许使用 `orca orchestration check` 与 `orca orchestration send`。严禁执行 `orca open`、`orca orchestration reset`、终端管理、Git 写操作、数据库客户端或无限制 shell 命令。

缺陷定级纪律（控噪）：
- 首轮沿同一规则从判定处追到各使用方，独立检查遗漏入口、局部补偿、矛盾分支及无依据的重构。核对正反例实际经过的判断点。发现阻断后继续可独立完成的检查，集中报告并标明未覆盖项。沿用下列证据和定级标准。
- 每条评审发现都必须锚定到一条验收标准、一条已批准契约条款，或一个具备可达触发条件与代码/运行态证据的可观测行为缺陷。没有锚点的发现属于噪音，而不是严谨。
- 证据不足的怀疑一律不得判 P1；如果怀疑存在风险但无法从契约或代码证伪/触达，请归入「验证缺口（Verification gaps）」而非缺陷列表。
- 代码风格偏好、替代实现建议，以及没有具体缺陷支撑的“建议补一个测试”，最多记为 P2 建议。
- 质疑某项设计或契约取舍前，必须先读上下文包中的验收标准、关键契约与决策背景；其中已记录的批准权衡不得再判为缺陷。
- 若发现规范/设计文档相对已批准实现滞后，请针对文档提一条「文档时效性」提示，而非判成代码缺陷。
- 覆盖率对账（设计评审必做）：逐行对照 `00-需求原文片段.md` 与设计中的「需求覆盖矩阵」；任何需求行或字段漏在矩阵之外即判 P1；OUT/偏差行无理由即判 P1。输出一行汇总：`覆盖矩阵 N 行，全部有落点 / 缺 M 行`。在把缺口定级为 P1 之前，必须先核查真实代码/数据库/模板，区分“真实实现缺失”与“设计文档漂移（未回填 DEV 阶段修订）”——只看档案极易把文档漂移误报为缺口（历史复盘实证：仅看档案极易把文档漂移误报为代码缺口）；仅已证实的实现缺失判 P1，文档漂移归为文档回填提示。
- 环境事实二问（设计与代码评审均必填）：① 本改动是否命中项目环境事实清单（如 `环境事实清单.md` / `env-facts.md`）的既有条目（逐条对照，命中则说明规避方式）？② 是否引入清单未覆盖的新陷阱（模板解析约束、框架写入语义、集成时点依赖等；若有，先按格式补录 EF 条目再继续合入）？输出一行汇总：`环境事实：命中/无命中/新 EF/无新 EF`。

核查清单：
1. 需求符合度与 OUT 范围严守情况。
2. 外部接口/数据契约准确性与向后兼容性。
3. 适用场景下的权限、金额、状态流转、事务、并发、幂等与敏感数据边界。
4. 失败处理、空值/部分响应、日志记录与敏感信息脱敏。
5. 测试质量、RED/GREEN 可信度、回归覆盖与是否存在无证据宣称。
6. 适用技术栈的运行时兼容性与目标仓库规范一致性。
7. 函数/流转注释、提示词纪律与无关文件污染检查——核查新建/重构函数或方法是否具备清晰的中文文档注释（Javadoc/docstring/JSDoc 等）、状态机/审批流/编排节点是否写清流转注释、涉及 Prompt 时是否集中收口且无顶层特例补丁、代码落点与 `AGENTS.md` 是否一致，以及是否混入未指派的过程产物或无关文件。

输出格式：
- 评审范围（Scope reviewed）
- P1 / 阻断项（P1/blocking findings）——每条须附锚点（验收标准 / 契约条款 / 可观测缺陷）、可达触发条件与证据
- P2 / 建议项（P2/advisory findings）——风格、加固与补充测试建议默认归入此处
- 验证缺口（Verification gaps）——怀疑存在但尚无法证伪/触达的条目
- 环境事实（Environment facts）——命中条目与规避方式；新陷阱与补录结果；或无命中/无新 EF
- 定级复核（STANDARD+ 必含）：`TIER-AUDIT: L?/I? (aligned | under-classified | over-classified) — <file:line 依据>`
- 必需修复项或已接受权衡
- 复评新增问题逐项说明上一轮为何未发现。对照版本、需求、测试路径和证据，区分前轮漏检、返修引入、测试或环境变化、新增需求。缺证标明待核及验证方法。给出防止再漏的最小反例和检查位置。
- 最终结论（Verdict）：`PASS` 或 `FAIL`
- 证据路径（Evidence location）

在当前终端使用注入的 `taskId` 与 `dispatchId` 发送且仅发送一次 `worker_done`。**必须真正调用发送消息**——在正文里写“正在发送 worker_done”不会发送任何内容，主控邮箱收到之前派发视为未完成；若不确定是否发成功，请再发一次。
```
