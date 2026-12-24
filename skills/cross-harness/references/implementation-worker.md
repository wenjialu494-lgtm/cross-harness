# 实现任务书模板（Implementation Worker）

> **单一事实源**：适用于所有编排后端。核心原则：**Karpathy 简洁优先 + 精准改动 + 先跑真实链路冒烟**。派发前补齐方括号字段。

主控派工前在任务书顶部全文粘贴 [第 0 关四问](../SKILL.md#第-0-关既有规范与复用资产核对表) 及答案，第 1 条列明目标仓 `AGENTS.md` 中必须接入的既有协议 / 注册中心。实现者核对实际入口后动手，缺核对或发现旁路要求先上报主控纠正。

```text
第 0 关：既有规范与复用资产核对表（置顶粘贴四问及答案）

角色：cross-harness 任务 [TASK_ID]、步骤 [CURRENT_STEP] 的实现 worker。

目标：[一句话目标]

必备上下文：
- 上下文包：[CONTEXT_PACKET]
- 已通过的方案评审及用户确认范围：[DESIGN_REVIEW_AND_APPROVED_SCOPE]
- 相关源码指针：[SOURCE_POINTERS]
- 仓库规范：AGENTS.md 及适用技术栈规范

归属与边界：
- 允许修改的文件：[ALLOWED_FILES_AND_ALLOWED_SCOPE]
- 禁止/无关范围：[FORBIDDEN_SCOPE]
- 未声明 Tripwire（触及即停工上报 BLOCKED-RETIER）：[TRIPWIRE_LIST_OR_NONE]
- 严格保留既有未提交改动，严禁回退他人修改或顺手重构无关代码。

实施纪律：
1. **先读指针再动手，简洁优先**：仅阅读必要源码，在规则责任方做最小有效改动。**只读查询与对话交互严禁堆砌多余状态机、跨轮缓存锁或过度防御校验**；强防御只守权限、资金写库与写前确认边界。
2. **可执行验证优先**：行为改动用栈对应可执行测试验证（`templates/**` 须渲染级测试，新增/修改 URL 须契约交叉校验，禁止纯字符串 `contains` 充当行为 RED）。**若本任务为架构瘦身/删除多余状态机，可同步清理绑死在旧内部实现上的历史假桩单测**（在汇报中列明删了什么及原因）。
3. **前置真实链路冒烟（AI / 核心交互必做）**：涉及 LLM 多轮规划或核心端到端流程时，先跑通任务书指定的 **3～5 条真实链路/真模型冒烟**再汇报；真链路不通严禁仅凭 Mock 单测绿灯交差。
4. **DEV 阶段不跑全量 Playwright**：跑定向单测、类型检查与构建即可：[TARGETED_TEST_COMMANDS] / [REGRESSION_OR_BUILD_COMMANDS]（全量浏览器回归留给 Validator）。
5. **反过度防御沟通权**：若收到返修要求属于纯防御性加固（无真实可触发漏洞），在实现前向主控说明事实并提请驳回，不要盲目往代码里叠补丁。
6. **注释与提示词规范**：新建/重构函数写清晰中文职责注释，状态流转写 `流转：说明 → 目标`；涉及 LLM 提示词须集中收口、保护 KV-Cache 静态前缀且不塞单次特例补丁；架构变动提醒同步 `AGENTS.md`。
7. **Git 与产物边界**：严禁新建未指派的过程文档；严禁 fetch/pull/merge/rebase/push/checkout/reset/clean 或关闭自身终端/删除 worktree。仅在任务书显式指定提交且在自身 worktree 分支时，按精确路径执行中文提交（`git add -- <files>` + `git commit --only -m "<中文>" -- <files>`，严禁 `git add -A / . / -u`）。

熔断线（触发即停工上报，禁止弱化测试或继续空耗）：
- 回合达到预算 [TURN_BUDGET] 的 2 倍仍未收敛；
- 同一个构建或业务测试连续修 2 次仍失败；
- 必须修改 `Allowed files` 外文件或触及未声明 Tripwire（`BLOCKED-RETIER`）。

完成汇报：
- 回填第 0 关实际接入证据；新增协议 / 注册中心 / 通用容器须给真实业务双端贯通实测及对应 AGENTS.md 更新证据，闭环批次未完成只能报进度。
- 给出实际实现模型与家族证据、`filesModified`、前置真实冒烟结果、定向测试/构建命令与结果、删除的旧假桩（如有）及剩余风险，供异族实现评审复核。
- 使用 Orca 时必须真正调用 `orca orchestration send` 发送且仅发送一次携带正确 `taskId`/`dispatchId` 的 `worker_done`（在正文写“准备发送”无效）。
```
