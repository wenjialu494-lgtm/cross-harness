# {{TASK_ID}} {{TASK_TITLE}} 变更报告

## 1. 概要

- 任务：{{TASK_ID}} {{TASK_TITLE}}
- 所属需求：{{REQUIREMENT_ID}}
- 完成日期：{{DATE}}
- Commit 范围：{{COMMIT_RANGE}}

## 2. SQL 变更

> 若存在 `ddl/` 或 `.sql` 文件，必须在本节列出，并通过 project-dashboard MCP（`update_task_deliverables`）登记到任务的 `deliverables` 与 `deliverable_files(type: sql)`。本节条目必须与 CLOSE 阶段经 MCP 登记的条目一致。若无 SQL 变更，删除本表，替换为「无 SQL 变更」。

| 文件 | 变更摘要 |
|---|---|
| {{SQL_FILE}} | {{SUMMARY}} |

## 3. 后端改动

| 文件 | Diff 摘要 |
|---|---|
| {{BACKEND_FILE}} | {{SUMMARY}} |

## 4. 前端改动

| 文件 | Diff 摘要 |
|---|---|
| {{FRONTEND_FILE}} | {{SUMMARY}} |

## 5. 测试与验证

| 类型 | 命令 / 方法 | 结果 |
|---|---|---|
| {{TYPE}} | {{COMMAND}} | {{RESULT}} |

## 6. Commit 记录

| Commit | 日期 | 摘要 |
|---|---|---|
| {{HASH}} | {{DATE}} | {{MESSAGE}} |

## 7. 遗留事项

| 事项 | 负责人 | 状态 |
|---|---|---|
| {{ITEM}} | {{OWNER}} | {{STATUS}} |
