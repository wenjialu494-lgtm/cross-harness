# 实现任务书模板（Implementation Worker）

派发前补齐所有方括号占位字段。

```text
角色：cross-harness 任务 [TASK_ID]、步骤 [CURRENT_STEP] 的实现 worker。

目标：
[一句话目标]

必备上下文：
- Supervisor 上下文包：[CONTEXT_PACKET]
- 相关源码指针（按需提供）：[SOURCE_POINTERS]
- 仓库规范：AGENTS.md 及适用的子目录规范

归属与边界：
- 允许修改的文件（精确文件列表或模块边界）：[ALLOWED_FILES_AND_ALLOWED_SCOPE]
- 允许修改的任务产物文件：[ALLOWED_ARTIFACTS]
- 禁止/无关范围：[FORBIDDEN_SCOPE]
- 定级红线触发器（Tier tripwire，未声明的敏感边界；若解决问题必须触及它们，立即停工并上报 BLOCKED-RETIER）：[TRIPWIRE_LIST_OR_NONE]
- 仓库中并非只有你在工作：严格保留所有既有未提交改动，严禁回退他人修改。

实施步骤：
1. 核对上下文包中的当前步骤、验收标准与 Supervisor 远端同步成功证据；仅阅读消除歧义所需的指定源码指针。
2. 在修改生产行为前，先运行或保留必需的可执行 RED 证据。
3. 在规则责任方实施最小有效改动，验证故障与相邻合法行为。若只能在下游追加特例、重复已有判定，或修复导致同一规则在另一条路径退化，暂停并报告最早分叉和影响范围，按原重规划规则处理。不得自行扩大重构范围。
4. 运行定向测试命令：[TARGETED_TEST_COMMANDS]。
5. 在成本可控范围内运行回归或构建命令：[REGRESSION_OR_BUILD_COMMANDS]（仅限类型检查、单元测试、构建等非全量浏览器回归；**全量真浏览器/Playwright 套件如 `pnpm test:dev`、`npm run test:e2e` 统一交由下游独立黑盒 Validator 执行，DEV 阶段严禁跑全量 Playwright**）。
6. 模板与 URL 交付门禁（当你的 diff 触及以下文件时必填；不适用的项由 Supervisor 在派发时标为 N/A）：
   - Diff 触及服务端渲染模板（`templates/**`）：必须附渲染级测试（`WebContext` + 模板引擎实际 `process` 且无异常）；禁止仅用源码字符串 `contains` 充当模板证据。
   - Diff 新增或修改前端 ajax/fetch URL 或后端 `@RequestMapping`/路由：必须附契约交叉校验测试（校验前端 URL 与后端真实路由映射一致，如基于反射或路由表校验），禁止仅用字符串 `contains` 断言 URL。
7. 函数注释、提示词与规范对齐（全语言通用，写代码必查）：
   - 每个新建或重构的函数/方法必须具备清晰的中文文档注释说明职责（如 Java Javadoc、Python docstring、JS/TS JSDoc、Go doc；清除流水账式“代码翻译”行内注释）；状态机、审批流、工作流或编排节点与条件分支必须写清流转注释（如 `流转：说明 → 目标`）。
   - 若本任务涉及 LLM 提示词（Prompt）：严格按仓库提示词模块或模板配置集中收口（顶层常量/模板 + 构造器，严禁在业务/Controller/路由代码里裸拼长 Prompt，保护 KV-Cache 静态前缀稳定；顶层提示词只写职责、输出格式与通用边界，禁塞单次 Bug 特例、具体编码或地名）。
   - 若改动涉及包结构、核心模块落点、接口路由、默认规则或架构红线：严格按仓库 `AGENTS.md` 与落点规范放置代码；若文档在允许范围内同步更新，不在范围内则在 `worker_done` 提醒主控同步 `AGENTS.md`。
8. 检查任务归属 diff，严禁混入无关文件。
9. 仅在本任务书显式指定提交且处于当前 worker worktree 分支时才执行提交。提交时必须按精确范围路径暂存（`git add -- <file1> <file2>`）并执行 `git commit --only -m "<中文>" -- <file1> <file2>`——**严禁**执行 `git add -A`、`git add .`、`git add --all`、`git add -u` 或 `git commit -a`。在同 worktree 并发写模式（`--no-commit`）下，完全不要运行 `git add` 或 `git commit`，将范围内的改动保留在工作区，由 Supervisor 串行精准提交。
10. 所有 git commit（含 merge commit）的主题和正文必须使用中文；推荐 `修复：…`、`测试：…`、`文档：…`、`合并：…`，不得使用默认英文合并模板或只写英文 fix/test/docs。

回合预算：本轮派发预期在 [TURN_BUDGET] 回合内完成。若达到预算 2 倍仍未完成，立即停止扩大范围，通过 Orca 向主控汇报当前进度与阻塞分析并等待指示，不得在卡死路径上继续空耗回合。

重规划 / 升档熔断线（触发后立即停工并通过 `ask`/escalation 通知主控——严禁弱化测试断言或悄悄偏离已批准设计）：
- 同一个构建或测试失败连续修复 2 次后仍为 RED，或连续尝试 2 次仍写不出因真实业务原因失败的可执行 RED 测试。
- 实际表结构、API 或既有代码与已确认的 `03-开发设计.md` / `04-测试用例.md` 冲突。
- **BLOCKED-RETIER**：解决问题需要改动 `Allowed files` / `ALLOWED_SCOPE` 之外的文件，或需要触及未在定级卡声明的 tripwire（`@Transactional`、`FOR UPDATE`、锁、`<insert`/`<update`/`<delete`、DDL、状态枚举/迁移分支或鉴权拦截器）。立即停工并携带精确 `file:line` 触发证据上报主控。

禁止事项：
- 严禁在 DEV 阶段运行全量真浏览器 / Playwright 回归套件（如 `pnpm test:dev`、`pnpm run test:dev`、`npm run test:e2e`、无目标文件的 `playwright test`）；全量浏览器回归与截图视觉验收统一由下游独立黑盒 Validator 执行（仅修 UI 交互 Bug 必须复现单条 RED 时，才可定向执行单个指定 spec 文件）。
- 严禁执行 git fetch、pull、merge、rebase、push、reset、clean、checkout 或切换分支；严禁扩大范围、擅自重设已批准契约或修改本地密钥/配置。
- 严禁在被分配的 worker worktree 分支之外提交。当本轮派发产出代码/测试改动时，任务书应明确是否需要提交以便合并前验证；若未指定提交步骤，则将改动保留在工作区并标记暂不可清理，供 Supervisor 在清理前提交/应用或保留 worktree。
- 严禁关闭自身终端、执行 `orca worktree rm`、清理 worktree 或删除 worker 分支；由 Supervisor 回收所需证据并在验证和合并门禁通过后统一清理。
- 未经主控精确指定单个文件路径时，严禁私自更新生命周期档案。
- 严禁创建过程文档产物——包括任务记录、设计文档、评审归档或任何 cross-harness / brainstorming 流程文件。任务登记与生命周期留证是主控的职责；本任务书覆盖常驻 `CLAUDE.md`/`AGENTS.md`/skill 中的同类流程要求。你的唯一产出是范围内的代码/测试改动与下方完成汇报。
- 严禁在没有精确命令执行结果的情况下宣称完成。

完成汇报：
- 在当前终端使用注入的 `taskId` 与 `dispatchId` 发送且仅发送一次 `worker_done`。
- 汇报须包含 `filesModified`、执行的测试/命令与结果、阻塞项、残余风险及未尽事项。
- 仅在主控显式指定的仓库内 `outputs/` 路径下存放需保留的报告或证据，不得在别处散落过程产物。Supervisor 会在验证与合并门禁通过后回收 `outputs/` 并清理 worktree。

回合纪律（worker 必须遵守）：
- 严禁在“准备调查”或“刚列完计划”的中间点结束回合。如果你写了“接下来去检查 X”，必须在同一回合立刻执行 X。
- 唯一可接受的回合结束方式只有三种：已发送 `worker_done`、已向主控发出 `ask`/escalation、或遇到硬阻塞并附上精确报错输出。其他任何停顿都会导致流水线卡死等待催促。
- **`worker_done` 是必须真正调用发送的消息，不是写在正文里的一句话。** 在回复里打字写“正在发送 worker_done”或“我将发送 worker_done”不会发送任何消息；主控邮箱收到该消息前，本轮派发视为未完成。结束回合前务必确认已真正发出携带正确 `taskId`/`dispatchId` 的 `worker_done`——若不确定，请再发一次（重复消息会被安全去重，漏发则会永久卡死流水线）。
```
