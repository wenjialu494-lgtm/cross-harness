import uuid
from datetime import datetime, timezone
from typing import Any

from app.db import get_connection, init_db
from app.errors import (
    InsufficientBudgetError,
    InvalidStateError,
    NotFoundError,
    PermissionDeniedError,
    ValidationError,
)


class ExpenseService:
    """企业报销与部门预算额度服务。"""

    def __init__(self, db_path: str) -> None:
        self.db_path = db_path
        init_db(db_path)

    def create_department(
        self, dept_id: str, tenant_id: str, name: str, budget_cents: int
    ) -> dict[str, Any]:
        conn = get_connection(self.db_path)
        try:
            conn.execute(
                """
                INSERT INTO departments (id, tenant_id, name, budget_cents, spent_cents)
                VALUES (?, ?, ?, ?, 0)
                """,
                (dept_id, tenant_id, name, budget_cents),
            )
            row = conn.execute(
                "SELECT id, tenant_id, name, budget_cents, spent_cents FROM departments WHERE id = ?",
                (dept_id,),
            ).fetchone()
            return dict(row)
        finally:
            conn.close()

    def create_draft_expense(
        self,
        tenant_id: str,
        dept_id: str,
        requester_id: str,
        amount_cents: int,
        expense_id: str | None = None,
    ) -> dict[str, Any]:
        eid = expense_id or f"exp-{uuid.uuid4().hex[:12]}"
        now = datetime.now(timezone.utc).isoformat()
        conn = get_connection(self.db_path)
        try:
            conn.execute(
                """
                INSERT INTO expenses (
                    id, tenant_id, dept_id, requester_id, amount_cents, status,
                    idempotency_key, approver_id, reject_reason, created_at
                ) VALUES (?, ?, ?, ?, ?, 'DRAFT', NULL, NULL, NULL, ?)
                """,
                (eid, tenant_id, dept_id, requester_id, amount_cents, now),
            )
            row = conn.execute("SELECT * FROM expenses WHERE id = ?", (eid,)).fetchone()
            return dict(row)
        finally:
            conn.close()
