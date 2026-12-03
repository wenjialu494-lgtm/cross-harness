# {{TASK_ID}} {{TASK_TITLE}} 实施计划

## 前提

- 设计文档：`03-开发设计.md`
- 验收用例：`04-测试用例.md`
- 验收运行手册：`acceptance-runbook.md`
- 前置依赖：{{DEPENDENCIES}}
- 后置影响：{{DOWNSTREAM}}

## 实施阶段

### 阶段 A：{{PHASE_A_NAME}}

| 步骤 | 目标文件 | 修改类型 | 内容 | 产出 | 验证命令/方法 | 失败处理 | 审核门 |
|---|---|---|---|---|---|---|---|
| A1 | {{FILES}} | {{CHANGE_TYPE}} | {{STEP}} | {{OUTPUT}} | {{VERIFY}} | {{FAILURE_HANDLING}} | {{REVIEW_GATE}} |

### 阶段 B：{{PHASE_B_NAME}}

| 步骤 | 目标文件 | 修改类型 | 内容 | 产出 | 验证命令/方法 | 失败处理 | 审核门 |
|---|---|---|---|---|---|---|---|
| B1 | {{FILES}} | {{CHANGE_TYPE}} | {{STEP}} | {{OUTPUT}} | {{VERIFY}} | {{FAILURE_HANDLING}} | {{REVIEW_GATE}} |

## 业务逻辑校验门禁

| 规则 | 触发时机 | 实现层 | 边界值 / 组合条件 | 失败提示 | RED 测试 | GREEN 验证 |
|---|---|---|---|---|---|---|
| {{VALIDATION_RULE}} | {{TRIGGER}} | {{LAYER}} | {{BOUNDARY_CASES}} | {{MESSAGE}} | {{RED_TEST}} | {{GREEN_VERIFY}} |

未进入实现前，本表必须覆盖所有必填、边界值、跨字段、状态流转、权限、并发和外部接口失败校验；仍未确定的规则必须进入 `pending_questions`。

## 前端 / UI 门禁（涉及页面时必填）

| 门禁 | 输入 | 产出 | 验证 |
|---|---|---|---|
| 参考页对照 | {{REFERENCE_FILES}} | 复用结构 / 差异清单 | 记录到 `06-过程记录.md` |
| UI 契约测试 | {{TARGET_FILES}} | 模板 / JS / 交互断言 | RED → GREEN 定向测试 |
| 浏览器验收 | {{ROUTES}} | 按 `ui_change_type` 输出主流程、渲染级或 N/A 证据 | 自动 runner + `evidence.json`（behavior 默认） |
| 视觉布局验收 | {{LAYOUT_POINTS}} | 对齐、宽度、弹框、红星、按钮位置确认 | 浏览器实际渲染，不只看字符串断言 |

## 里程碑审核

| 里程碑 | 覆盖步骤 | Implementer 自审点 | Reviewer / 子代理审核点 |
|---|---|---|---|
| M1 | {{STEPS}} | {{IMPLEMENTER_SELF_REVIEW}} | {{REVIEWER_REVIEW_OR_DEGRADATION}} |

## 测试计划

| 测试类型 | 用例ID / 场景 | 命令 / 方法 |
|---|---|---|
| 编译 | {{SCENARIO}} | {{COMMAND}} |
| 单元 | {{TEST_CASE_IDS}} / {{SCENARIO}} | {{COMMAND}} |
| 集成 | {{TEST_CASE_IDS}} / {{SCENARIO}} | {{COMMAND}} |
| Playwright UI | {{TEST_CASE_IDS}} / {{SCENARIO}} | {{METHOD}} |

## 验收资源清单

涉及 UI / 流程验收的任务必填；纯后端任务填"无需外部资源"。状态为 ❌ 的项允许带险通过 PLAN 门，但必须显式记录且 TEST 开始前解决。

| 资源 | 用途 | 准备状态 |
|---|---|---|
| `base_url` / `start_command` | {{用于什么验证}} | ✅ 已就绪 / ❌ 待协调 |
| `auth_method` / `test_accounts`（仅别名） | {{用于什么验证}} | ✅ / ❌ / 开发阶段按运行手册准备 |
| `seed_command` / `reset_command` | {{用于什么验证}} | ✅ / ❌ / 开发阶段按运行手册准备 |

## 工期估算

| 阶段 | 估算 | 说明 |
|---|---|---|
| {{PHASE}} | {{DURATION}} | {{NOTE}} |
