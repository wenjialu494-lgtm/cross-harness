from app.service import ExpenseService


def test_create_department_and_draft_expense(tmp_path):
    db_file = str(tmp_path / "test.db")
    svc = ExpenseService(db_file)
    dept = svc.create_department("dept-1", "tenant-a", "研发部", 1_000_000)
    assert dept["budget_cents"] == 1_000_000
    assert dept["spent_cents"] == 0

    exp = svc.create_draft_expense("tenant-a", "dept-1", "user-1", 120_000)
    assert exp["status"] == "DRAFT"
    assert exp["amount_cents"] == 120_000
    assert exp["tenant_id"] == "tenant-a"
