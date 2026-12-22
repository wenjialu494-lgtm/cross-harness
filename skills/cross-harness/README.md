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
| **LIGHT** | 范围明确的局部小改 | 单份 `task_record.md`；行为变更的两阶段各 1 轮异族轻审。 |
| **STANDARD** | 常规 `L2/I2` 或高危单维命中 `I3` / `L3` | 常规用单份记录，两阶段定向评审；高危用正式设计与实现评审。 |
| **FULL** | 复杂度高且影响面大（`L3 ∧ I3`） | 精简档案、正式两阶段跨族评审与独立实测，详见生命周期。 |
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
