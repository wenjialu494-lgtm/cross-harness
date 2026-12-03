# {{TASK_ID}} {{TASK_TITLE}} 测试用例表

> REQ 阶段由撰写需求理解的同一 spec/requirements worker 完成初版。仅从 `00-需求原文片段.md` 与 `01-需求理解.md` 推导，禁止读取实现、现有测试选择器或补丁后反推。
>
> DESIGN 阶段只允许填写「执行落点」列。预期结果列已冻结，禁止因设计或实现改动；后续执行只记录结果，不修改验收口径。
>
> 覆盖粒度 1:N：需求每一行/字段至少 1 条用例；复杂规则按场景拆分，例如某字段 = 默认值/改值/清空/只读/越界共 5 条。遇到“不限范围”“需限制在系统选择”等含糊口径，先走 `clarify` 并回写 `01-需求理解.md`，确认前不得冻结用例；跨族对账发现预期含糊也判 P1。
>
> 执行落点仅允许：自动 Playwright / 自动 gstack（或项目既有真实浏览器 runner） / 项目对应的后端自动测试 runner（如 JUnit / pytest / vitest）。无法自动化时标 `ESCALATED`；标记时需满足升级条件并留失败证据，未取得并记录用户裁决前不得 CLOSE。
>
> 验证 worker 输入仅为本用例表 + `acceptance-runbook.md`，不看设计与实现代码；实际与冻结预期不一致时记录 FAIL 或 `ESCALATED`，不得自行解释。
>
> 新档案使用 `acceptance_flow_version: 2`；旧值 `2026-10-23` 是 `2` 的别名。完整语义见 `references/acceptance-flow.md`。

## 1. 验收用例

| 用例ID | 前置条件 | 操作步骤 | 预期结果（冻结） | 执行落点（页面/接口 + 自动 runner） | 证据要求 |
|---|---|---|---|---|---|
| TC-{{NNN}} | {{PRECONDITION}} | {{STEPS}} | {{EXPECTED}} | {{EXECUTION_TARGET}} | {{EVIDENCE}} |

## 2. 执行记录

开发完成后，由独立的验证 worker（新 dispatch，不复用写需求/用例/设计的会话）按本表和验收运行手册逐条执行。测试账号只写别名/脱敏说明，造数与重置命令写在运行手册，不向用户索要人工代测。

证据目录写 `evidence.json`（`runner`、`script`、`command`、`exit_code`、`artifacts[]`），所有 artifact 必须真实存在。旧 Markdown 证据可读但 G4 记 WARN。证据目录默认 gitignore；截图、trace、网络日志必须脱敏，禁止凭据、Cookie、Token、个人敏感信息。

执行记录 append-only。同一用例按文件顺序的最后一条为当前结果；旧轮次只作历史。当前 `PASS`/有原因的 `OBSOLETE` 可关闭；当前 `FAIL` 必须挂 Bug 并在关闭前取得用户延期/接受风险裁决；当前 `ESCALATED` 关闭前必须有用户裁决。同一用例连续 3 轮不过即升级用户。

| 用例ID | 执行轮次 | 结果 | 证据位置 | Bug ID | 用户裁决 / 备注（FAIL 关闭、ESCALATED 关闭、OBSOLETE 必填） |
|---|---|---|---|---|---|
| TC-{{NNN}} | {{TEST_OR_REGRESSION}} | PASS / FAIL / ESCALATED / OBSOLETE | {{EVIDENCE_PATH_OR_COMMAND_OUTPUT}} | {{BUG_ID_OR_NONE}} | {{USER_DECISION_OR_OBSOLETE_REASON}} |
