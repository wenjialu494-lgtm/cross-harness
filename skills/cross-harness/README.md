# cross-harness

个人项目开发生命周期编排 skill，完整规则以 `SKILL.md` 为准。

## 用法

```text
/cross-harness R001
/cross-harness T003
/cross-harness path/to/requirement.docx
```

## 流程层级

| 层级 | 场景 | 归档与控制 |
|---|---|---|
| **LIGHT** | 仅 `L1 ∧ I1`（文案、样式、同质机械多处替换，或不写库/不改鉴权/不改被后端信任值的局部小功能，且 `solution_clarity: clear`） | 单文件 `task_record.md`（含 3–5 条验收要点与验证命令）；对话确认简要方案后派子 worker（新增行为走 RED→GREEN），主会话定向复核 |
| **STANDARD** | `I2` / `L2`、任何 mapper/`.sql`/服务端模板数据绑定改动、非 `L3` 的 `I3`（配 I3 护栏包）或仅 `L-a` 的 `L3`（配 Design-Reviewer 设计评审 + `strong` 评审） | 轻量 4~5 件套（`task_plan`、`03-开发设计`含需求/边界/步骤、`04-测试用例`、`06-过程记录`含变更总结、按需 `08`）；常规由用户确认设计+用例后直接实现，独立 Reviewer 专审白盒代码质量与暗雷，含 UI 交互/联调/桌面 GUI 时另起独立 Validator 黑盒实测 |
| **FULL** | 复杂度高且影响面大（`L3 ∧ I3`） | 完整 12 文件 + `ddl/`；强制 Design-Reviewer 跨族设计评审、独立 Reviewer 代码评审与新 Validator 盲测验收 |
| **ESCALATE** | 执行中任一 `I/L` 题答案翻转或命中未声明 tripwire（`BLOCKED-RETIER`） | 立即停下重出定级卡，按优先级链升级到 STANDARD（含 I3 护栏包）或 FULL |

## 参考文档

- `SKILL.md` — 路由、分层与硬红线清单（入口）
- `references/tiering-guide.md` — I3 护栏包细则、金额/谓词判别式、正反例库、tripwire 与批量/重定级模板
- `references/standard-full-lifecycle.md` — STANDARD/FULL 阶段门禁与归档规范
- `references/bug-fix-lifecycle.md` — 缺陷修复全流程与 Bug 条目格式
- `references/acceptance-flow.md` — 验收版本 2、`ESCALATED`、`evidence.json` 与 `gates.json`
- `references/model-config.md` — worker 模型配置优先级与预检规则
- `references/testing-strategy.md` — 跨技术栈测试底座（Playwright / JUnit / pytest / vitest）
- `templates/` — `light-record.md`、`task_plan.md`、`design.md`、`test-cases.md`、`acceptance-runbook.md`、`plan.md`、`changelog.md`、`bug-log.md`、`index.md`
