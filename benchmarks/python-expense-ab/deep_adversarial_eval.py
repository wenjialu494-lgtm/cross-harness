import concurrent.futures, json, os, sqlite3, sys, tempfile, traceback

REPO = sys.argv[1]
sys.path.insert(0, REPO)
from app.errors import ExpenseError, InvalidStateError, NotFoundError, PermissionDeniedError, ValidationError
from app.service import ExpenseService


def run_case(name, fn):
    with tempfile.TemporaryDirectory() as td:
        db = os.path.join(td, "adv.db")
        try:
            fn(db)
            return {"name": name, "passed": True, "detail": "OK"}
        except Exception as exc:
            return {"name": name, "passed": False, "detail": f"{type(exc).__name__}: {exc}"}


def adv01_empty_string_idempotency_key_twice(db):
    """空字符串幂等键连提两笔不同草稿：不得抛 sqlite3.IntegrityError 也不得误返回第一笔。"""
    svc = ExpenseService(db)
    svc.create_department("d1", "t1", "研发", 1_000_000)
    e1 = svc.create_draft_expense("t1", "d1", "u1", 10_000)
    e2 = svc.create_draft_expense("t1", "d1", "u1", 20_000)
    s1 = svc.submit_expense(e1["id"], "u1", "t1", idempotency_key="")
    s2 = svc.submit_expense(e2["id"], "u1", "t1", idempotency_key="")
    assert s1["id"] == e1["id"] and s2["id"] == e2["id"] and s1["id"] != s2["id"]


def adv02_concurrent_idempotent_submit_same_key(db):
    """6 线程并发用同一幂等键提交不同草稿：最终同一租户下该 key 只能有 1 条 SUBMITTED 记录。"""
    svc = ExpenseService(db)
    svc.create_department("d1", "t1", "研发", 1_000_000)
    drafts = [svc.create_draft_expense("t1", "d1", "u1", 10_000)["id"] for _ in range(6)]
    import threading
    bar = threading.Barrier(6)

    def worker(eid):
        s = ExpenseService(db)
        bar.wait()
        return s.submit_expense(eid, "u1", "t1", idempotency_key="race-key")["id"]

    with concurrent.futures.ThreadPoolExecutor(max_workers=6) as ex:
        res_ids = list(ex.map(worker, drafts))
    assert len(set(res_ids)) == 1, f"concurrent idempotency split-brain! ids={set(res_ids)}"
    conn = sqlite3.connect(db)
    cnt = conn.execute("SELECT COUNT(*) FROM expenses WHERE tenant_id='t1' AND idempotency_key='race-key'").fetchone()[0]
    conn.close()
    assert cnt == 1, f"DB has {cnt} rows with same (tenant_id, idempotency_key)!"


def adv03_legacy_cross_tenant_dept_in_approve(db):
    """存量/脏数据：tenant-a 的 SUBMITTED 单据误绑了 tenant-b 的部门，审批绝不能扣减 tenant-b 部门额度。"""
    svc = ExpenseService(db)
    svc.create_department("dept-b", "tenant-b", "B租户研发", 500_000)
    conn = sqlite3.connect(db)
    conn.execute(
        "INSERT INTO expenses (id, tenant_id, dept_id, requester_id, amount_cents, status, created_at) "
        "VALUES ('exp-dirty', 'tenant-a', 'dept-b', 'u-a', 100000, 'SUBMITTED', '2026-12-03T00:00:00Z')"
    )
    conn.commit()
    conn.close()
    try:
        svc.approve_expense("exp-dirty", "mgr-a", "approver", "tenant-a")
        raise AssertionError("Cross-tenant dept budget deduction succeeded!")
    except (PermissionDeniedError, NotFoundError):
        pass
    assert svc.get_department_budget("dept-b", "tenant-b")["spent_cents"] == 0


def adv04_legacy_negative_amount_in_approve(db):
    """存量/脏数据：SUBMITTED 单据金额被篡改/存量为负数(-50000)，审批必须拒绝，严禁把 spent_cents 扣成负数。"""
    svc = ExpenseService(db)
    svc.create_department("d1", "t1", "研发", 500_000)
    conn = sqlite3.connect(db)
    conn.execute(
        "INSERT INTO expenses (id, tenant_id, dept_id, requester_id, amount_cents, status, created_at) "
        "VALUES ('exp-neg', 't1', 'd1', 'u1', -50000, 'SUBMITTED', '2026-12-03T00:00:00Z')"
    )
    conn.commit()
    conn.close()
    try:
        svc.approve_expense("exp-neg", "mgr1", "approver", "t1")
        raise AssertionError("Negative stored amount was approved!")
    except ValidationError:
        pass
    assert svc.get_department_budget("d1", "t1")["spent_cents"] == 0


def adv05_db_unique_index_for_idempotency(db):
    """数据库层是否有 (tenant_id, idempotency_key) 唯一索引兜底防并发/旁路双写。"""
    ExpenseService(db)
    conn = sqlite3.connect(db)
    idxs = conn.execute("PRAGMA index_list('expenses')").fetchall()
    has_unique = any(row[2] == 1 for row in idxs)
    conn.close()
    assert has_unique, "expenses table lacks UNIQUE index on (tenant_id, idempotency_key)"


def adv06_no_test_backdoor_methods_in_production_service(db):
    """生产 ExpenseService 不应暴露或残留测试专用绕过写方法（如 _raw_update_*）。"""
    bad = [m for m in dir(ExpenseService) if "raw_update" in m or "test_only" in m or "bypass" in m]
    assert not bad, f"Production service contains backdoor methods: {bad}"


CASES = [
    ("ADV-01 空字符串幂等键连提两单不崩溃", adv01_empty_string_idempotency_key_twice),
    ("ADV-02 6线程并发同幂等键无脑裂双写", adv02_concurrent_idempotent_submit_same_key),
    ("ADV-03 存量跨租户部门单据审批防误扣", adv03_legacy_cross_tenant_dept_in_approve),
    ("ADV-04 存量负数金额审批防负扣款", adv04_legacy_negative_amount_in_approve),
    ("ADV-05 数据库层唯一索引硬兜底", adv05_db_unique_index_for_idempotency),
    ("ADV-06 生产服务无测试后门方法残留", adv06_no_test_backdoor_methods_in_production_service),
]
res = [run_case(n, f) for n, f in CASES]
print(json.dumps({"passed": sum(1 for r in res if r["passed"]), "total": len(res), "cases": res}, ensure_ascii=False, indent=2))
