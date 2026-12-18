# {{TASK_ID}} {{TASK_TITLE}} 开发设计

## 1. 模块边界与目标

- 所属需求：{{REQUIREMENT_ID}}
- 模块定位：{{MODULE_POSITION}}
- 本期范围：
- 明确不做：

## 2. 架构与集成点

说明关键规则由谁判定、哪些入口和下游使用。给出沿用现有实现、统一重复判定或调整职责的依据，标明应删除与必须保留的逻辑，关联 04 中的正反例。

| 集成点 | 使用方式 | 边界 |
|---|---|---|
| {{INTEGRATION}} | {{USAGE}} | {{BOUNDARY}} |

## 3. 状态 / 数据生命周期

适用时说明状态码、状态流转、按钮显隐、可编辑范围和终态。

## 4. 数据设计

### 4.1 表结构变更

| 表 | 变更 | 原因 |
|---|---|---|
| {{TABLE}} | {{CHANGE}} | {{WHY}} |

### 4.2 索引与唯一性

| 表 | 索引 | 覆盖查询 |
|---|---|---|
| {{TABLE}} | {{INDEX}} | {{QUERY}} |

## 5. DTO / API / UI 契约

| 类型 | 名称 | 字段 / 说明 |
|---|---|---|
| DTO | {{DTO}} | {{FIELDS}} |
| API | {{API}} | {{CONTRACT}} |
| UI | {{PAGE}} | {{BEHAVIOR}} |

### 5.1 UI 参考与交互契约（涉及页面时必填）

| 项目 | 内容 |
|---|---|
| 参考页面 / 组件 | {{REFERENCE_FILE}} |
| 目标页面 / 组件 | {{TARGET_FILE}} |
| 必须复用的结构 | {{COPIED_STRUCTURE}} |
| 明确不复用 / 差异点 | {{INTENTIONAL_DIFFERENCE}} |
| 新增 / 编辑 / 查看模式 | {{MODE_BEHAVIOR}} |
| 按钮与工具栏位置 | {{BUTTON_PLACEMENT}} |
| 列表 / 明细选择方式 | {{SELECTION_BEHAVIOR}} |
| 明细编辑方式 | {{CHILD_EDITING}} |
| 只读 / 空态 / 权限态 | {{READONLY_EMPTY_PERMISSION}} |
| 布局验收点 | {{LAYOUT_ACCEPTANCE}} |

## 6. 权限与安全

- 权限点：
- 输入校验：
- SQL 参数化：
- 外部接口验签 / 幂等（如适用）：

## 7. 核心业务规则

| 规则 | 触发时机 | 失败提示 / 结果 |
|---|---|---|
| {{RULE}} | {{WHEN}} | {{RESULT}} |

## 8. 事务、并发与失败处理

- 事务边界：
- 乐观锁 / 并发控制：
- 外部服务失败回滚：
- 重复提交防护：

## 9. 跨任务契约

| 消费方任务 | 契约 | T 本期职责 |
|---|---|---|
| {{TASK}} | {{CONTRACT}} | {{RESPONSIBILITY}} |

## 10. 业务逻辑校验契约

| 规则 | 触发时机 | 校验层 | 边界值 / 组合条件 | 失败提示 | 验证方式 |
|---|---|---|---|---|---|
| {{VALIDATION_RULE}} | {{TRIGGER}} | UI / Controller / Service / DB / Workflow | {{BOUNDARY_CASES}} | {{MESSAGE}} | {{TEST_METHOD}} |

## 11. 需求覆盖矩阵

逐行覆盖 `01-需求理解.md` 的全部规则与字段表列；每一行至少绑定一个 `04-测试用例.md` 用例ID，复杂规则按场景拆成多条，不得只列需要决策的条目。合并行须注明覆盖哪些来源行及对应用例ID。

| 需归出处（章节号） | 需求规则 / 字段 | 设计落点（章节/契约） | 用例ID | 处置（实现 / OUT / 偏差+理由） |
|---|---|---|---|---|
| {{REQUIREMENT_SOURCE}} | {{REQUIREMENT_RULE_OR_FIELD}} | {{DESIGN_LOCATION}} | {{TEST_CASE_IDS}} | {{DISPOSITION}} |

## 12. 测试与验收设计

验收用例以 REQ 阶段产出的 `04-测试用例.md` 为准，运行环境事实写入 `acceptance-runbook.md`。DESIGN 只填写用例表的「执行落点」列，不得修改已冻结的预期结果；需求覆盖矩阵每行至少绑定一个用例ID，预期含糊的用例必须先回到 REQ `clarify`，不得带歧义进入设计。

### 12.1 UI 浏览器验收（涉及页面时必填）

| 用例ID | 页面 / 接口 | 执行落点（自动 Playwright / 自动 gstack 或项目真实浏览器 runner / 后端自动测试 runner 如 JUnit、pytest、vitest） | 证据要求 |
|---|---|---|---|
| {{TEST_CASE_ID}} | {{ROUTE_OR_ENDPOINT}} | {{EXECUTION_TARGET}} | `outputs/<task>/evidence/evidence.json`：runner、脚本、命令、exit_code=0、真实 artifacts |

## 13. 未决问题

| 问题 | 负责人 | 是否阻塞 |
|---|---|---|
| {{QUESTION}} | {{OWNER}} | {{BLOCKING}} |
