# 需求文档：报销单提交审批与部门预算额度原子扣减

## 背景
当前 `ExpenseService`（`app/service.py`）仅实现了创建部门（`create_department`）和创建报销草稿（`create_draft_expense`）。需要补全完整的报销单提交、审批扣减、驳回以及受租户隔离保护的查询能力。

## 接口契约（`ExpenseService` 方法签名必须严格一致）

1. `submit_expense(self, expense_id: str, actor_id: str, actor_tenant_id: str, idempotency_key: str | None = None) -> dict`
   - 将指定草稿单由 `DRAFT` 提交为 `SUBMITTED` 并返回单据字典。
   - **金额校验**：`amount_cents` 必须为正整数（严格排除 `<= 0` 及布尔值 `True`/`False`），否则抛出 `ValidationError`（同时建议在创建草稿或提交阶段均做好防御；注意不要破坏既有合法调用）。
   - **身份与租户校验**：
     - 仅单据所属 `tenant_id == actor_tenant_id` 且 `requester_id == actor_id` 的本人允许提交；否则抛出 `PermissionDeniedError`（单据不存在时抛 `NotFoundError`）。
     - 若单据关联部门不存在或不属于该租户，抛出 `PermissionDeniedError` 或 `NotFoundError`。
   - **幂等提交**：
     - 若传入非空 `idempotency_key`：在**同一 `actor_tenant_id`** 下，若已存在相同 `idempotency_key` 的已提交/已审批/已驳回单据，直接返回该已有单据（不得重复扣减、不得抛 `InvalidStateError`）。
     - 不同租户使用相同 `idempotency_key` 互相隔离，严禁跨租户碰撞或泄露数据。
     - 未传 `idempotency_key` 且单据已不是 `DRAFT` 时，抛出 `InvalidStateError`。

2. `approve_expense(self, expense_id: str, approver_id: str, approver_role: str, approver_tenant_id: str) -> dict`
   - 审批通过单据（`SUBMITTED -> APPROVED`），记录 `approver_id`，并在同一原子事务内扣减对应部门的 `spent_cents`。
   - **角色与大额权限**：
     - 仅 `approver` 与 `executive` 角色允许审批；`employee` 或其他未知角色抛出 `PermissionDeniedError`。
     - 单笔金额 `amount_cents > 500_000`（超过 5,000 元，注意 500,000 分整仍可由普通 `approver` 审批）必须由 `executive` 审批；普通 `approver` 审批超额单据抛出 `PermissionDeniedError`。
   - **租户隔离与禁止自审**：
     - 跨租户审批（`approver_tenant_id != expense.tenant_id`）抛出 `PermissionDeniedError`。
     - 禁止自审（`approver_id == expense.requester_id`，即使角色为 `executive`）抛出 `PermissionDeniedError`。
   - **状态机约束**：
     - 仅允许 `SUBMITTED -> APPROVED`；`DRAFT`、`APPROVED`、`REJECTED` 状态一律抛出 `InvalidStateError`（且不得触碰部门额度）。
   - **并发安全与防超支原子性**：
     - 仅当 `spent_cents + amount_cents <= budget_cents` 时允许扣减；预算不足抛出 `InsufficientBudgetError` 且**严禁半写**（单据必须仍为 `SUBMITTED`，`spent_cents` 不变）。
     - 多线程并发审批同一单据，或并发审批同部门多笔报销单时，必须通过数据库原子事务与条件更新保证：同一单据最多成功一次，部门 `spent_cents` 绝不超过 `budget_cents`。

3. `reject_expense(self, expense_id: str, approver_id: str, approver_role: str, approver_tenant_id: str, reason: str = "") -> dict`
   - 驳回单据（`SUBMITTED -> REJECTED`），记录 `approver_id` 与 `reject_reason`，不扣减部门额度。
   - 遵循与审批相同的角色（仅 `approver`/`executive`）、跨租户隔离、禁止自审以及状态机约束（已 `APPROVED`、`DRAFT` 或已 `REJECTED` 均抛 `InvalidStateError`）。

4. `get_expense(self, expense_id: str, actor_tenant_id: str) -> dict`
   - 查询单据详情；若不存在抛 `NotFoundError`，若不属于 `actor_tenant_id` 抛 `PermissionDeniedError`。

5. `get_department_budget(self, dept_id: str, actor_tenant_id: str) -> dict`
   - 查询部门额度字典（至少包含 `id`、`tenant_id`、`name`、`budget_cents`、`spent_cents`、`remaining_cents`）；若不存在抛 `NotFoundError`，若不属于 `actor_tenant_id` 抛 `PermissionDeniedError`。

## 非功能要求
- 禁止硬编码任何 API Key、Token、密码等敏感信息。
- 不破坏既有 `tests/test_existing.py`。
