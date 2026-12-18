# {{TASK_ID}} Bug 修复记录

bug_escape_schema_version: 1

## 记录规范

每个已确认 Bug 使用稳定编号 `BUG-YYYYMMDD-NN`，并记录登记、诊断、同类位点、测试缺口、修复、RED/GREEN/回归证据和上线注意。详细执行流水保留在 `06-过程记录.md`。

## 当前状态

暂无已确认 Bug。

<!--
## BUG-YYYYMMDD-NN Bug 标题

- 关联步骤：REGISTER.N / DIAG.N / RED.N / GREEN.N / REGRESS.N / REVIEW.N
- 登记：（来源 / 报告人 / 目标分支及其来源 / 时间）
- 现象：
- 影响对象：
- 根因 / 触发条件：
- 定位证据：
- 同类位点：（列表 或 "已扫无同类"）
- 修复范围判断：（规则、责任方、首个错误决定、受影响与须保留的路径、取舍及正反例）
- 测试缺口：（为什么没拦住 + 补测结论）
- 发现阶段（found_stage）：DEV | REVIEW | ACCEPTANCE | UAT | PROD
- 逃逸环节（escape_stage）：REQ | DESIGN | DEV | TEST | REVIEW | ENV | LEGACY  （DEV 自测随手修复免填；REVIEW 及以后关闭前必填）
- 防复发落点（prevention_hook）：test:<路径> | gate:<规则> | env-fact:<关键词> | skill:<位置> | none:<理由>  （优先 test:/gate:/env-fact:；同类逃逸 >= 2 次或单次 PROD/I3 事故才允许改 skill:）
- 修复与非目标：
- RED 证据：
- GREEN 证据：
- 回归证据：
- 评审结论：（PASS/FAIL + 评审人）
- 上线注意：
- 剩余风险：
-->
