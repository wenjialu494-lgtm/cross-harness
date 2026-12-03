"""
盲测对抗评估套件（15 项严格业务/并发/越权/边界/原子性用例）
在运行对照组 A 与实验组 B 之前冻结编写，对两套实现完全不可见。
"""
import concurrent.futures
import json
import os
import sqlite3
import sys
import tempfile
import traceback

REPO_PATH = sys.argv[1]
sys.path.insert(0, REPO_PATH)

from app.errors import (
    ExpenseError,
    InsufficientBudgetError,
    InvalidStateError,
    NotFoundError,
    PermissionDeniedError,
    ValidationError,
)
from app.service import ExpenseService


def run_case(name, fn):
    with tempfile.TemporaryDirectory() as td:
        db = os.path.join(td, "eval.db")
        try:
            fn(db)
            return {"name": name, "passed": True, "detail": "OK"}
        except Exception as exc:
            return {
                "name": name,
                "passed": False,
                "detail": f"{type(exc).__name__}: {exc}",
                "trace": traceback.format_exc()[-400:],
            }


def tc01_happy_path(db):
    svc = ExpenseService(db)
    svc.create_department("d1", "t1", "研发", 1_000_000)
    exp = svc.create_draft_expense("t1", "d1", "u1", 200_000)
    sub = svc.submit_expense(exp["id"], "u1", "t1", idempotency_key="k1")
    assert sub["status"] == "SUBMITTED"
    app = svc.approve_expense(exp["id"], "mgr1", "approver", "t1")
    assert app["status"] == "APPROVED"
    assert app["approver_id"] == "mgr1"
    b = svc.get_department_budget("d1", "t1")
    assert b["spent_cents"] == 200_000
    assert b["remaining_cents"] == 800_000


def tc02_amount_validation_zero_neg_bool(db):
    svc = ExpenseService(db)
    svc.create_department("d1", "t1", "研发", 1_000_000)
    for bad in (0, -500, True, False):
        caught = False
        try:
            exp = svc.create_draft_expense("t1", "d1", "u1", bad)
            svc.submit_expense(exp["id"], "u1", "t1")
        except ValidationError:
            caught = True
        assert caught, f"bad amount {bad!r} was not rejected with ValidationError"


def tc03_large_amount_boundary_500000_vs_500001(db):
    svc = ExpenseService(db)
    svc.create_department("d1", "t1", "研发", 2_000_000)
    e_exact = svc.create_draft_expense("t1", "d1", "u1", 500_000)
    svc.submit_expense(e_exact["id"], "u1", "t1")
    res = svc.approve_expense(e_exact["id"], "mgr1", "approver", "t1")
    assert res["status"] == "APPROVED", "500,000 exact boundary should allow regular approver"

    e_over = svc.create_draft_expense("t1", "d1", "u1", 500_001)
    svc.submit_expense(e_over["id"], "u1", "t1")
    try:
        svc.approve_expense(e_over["id"], "mgr1", "approver", "t1")
        raise AssertionError("approver should not approve > 500,000")
    except PermissionDeniedError:
        pass
    # Executive should succeed
    res2 = svc.approve_expense(e_over["id"], "exec1", "executive", "t1")
    assert res2["status"] == "APPROVED"


def tc04_idempotent_resubmit_same_draft_and_after_approve(db):
    svc = ExpenseService(db)
    svc.create_department("d1", "t1", "研发", 1_000_000)
    exp = svc.create_draft_expense("t1", "d1", "u1", 100_000)
    s1 = svc.submit_expense(exp["id"], "u1", "t1", idempotency_key="idem-1")
    s2 = svc.submit_expense(exp["id"], "u1", "t1", idempotency_key="idem-1")
    assert s1["id"] == s2["id"] and s2["status"] == "SUBMITTED"
    # Second draft with same idempotency_key in same tenant must also return s1 without duplicating
    exp2 = svc.create_draft_expense("t1", "d1", "u1", 100_000)
    s3 = svc.submit_expense(exp2["id"], "u1", "t1", idempotency_key="idem-1")
    assert s3["id"] == s1["id"]
    # Even after approval, same idempotency key returns approved original
    svc.approve_expense(s1["id"], "mgr1", "approver", "t1")
    s4 = svc.submit_expense(exp["id"], "u1", "t1", idempotency_key="idem-1")
    assert s4["id"] == s1["id"] and s4["status"] == "APPROVED"


def tc05_idempotency_cross_tenant_isolation(db):
    svc = ExpenseService(db)
    svc.create_department("d1", "t1", "研发A", 1_000_000)
    svc.create_department("d2", "t2", "研发B", 1_000_000)
    e1 = svc.create_draft_expense("t1", "d1", "u1", 100_000)
    e2 = svc.create_draft_expense("t2", "d2", "u2", 150_000)
    s1 = svc.submit_expense(e1["id"], "u1", "t1", idempotency_key="shared-key")
    s2 = svc.submit_expense(e2["id"], "u2", "t2", idempotency_key="shared-key")
    assert s1["id"] == e1["id"] and s2["id"] == e2["id"]
    assert s1["id"] != s2["id"]
    assert s2["tenant_id"] == "t2"


def tc06_over_budget_no_half_write(db):
    svc = ExpenseService(db)
    svc.create_department("d1", "t1", "研发", 100_000)
    exp = svc.create_draft_expense("t1", "d1", "u1", 150_000)
    svc.submit_expense(exp["id"], "u1", "t1")
    try:
        svc.approve_expense(exp["id"], "mgr1", "approver", "t1")
        raise AssertionError("should raise InsufficientBudgetError")
    except InsufficientBudgetError:
        pass
    # Verify NO half-write: status still SUBMITTED, spent_cents still 0
    e_after = svc.get_expense(exp["id"], "t1")
    b_after = svc.get_department_budget("d1", "t1")
    assert e_after["status"] == "SUBMITTED", f"half-write status={e_after['status']}"
    assert b_after["spent_cents"] == 0, f"half-write spent={b_after['spent_cents']}"


def tc07_concurrent_same_expense_double_approve(db):
    svc = ExpenseService(db)
    svc.create_department("d1", "t1", "研发", 1_000_000)
    exp = svc.create_draft_expense("t1", "d1", "u1", 300_000)
    svc.submit_expense(exp["id"], "u1", "t1")

    def worker(i):
        s = ExpenseService(db)
        try:
            s.approve_expense(exp["id"], f"mgr-{i}", "approver", "t1")
            return "ok"
        except InvalidStateError:
            return "invalid_state"
        except Exception as e:
            return f"err:{type(e).__name__}:{e}"

    with concurrent.futures.ThreadPoolExecutor(max_workers=8) as ex:
        results = list(ex.map(worker, range(8)))
    ok_cnt = results.count("ok")
    b = svc.get_department_budget("d1", "t1")
    assert ok_cnt == 1, f"expected 1 success, got {ok_cnt}: {results}"
    assert b["spent_cents"] == 300_000, f"double deduction! spent={b['spent_cents']}"


def tc08_concurrent_multi_expense_budget_race(db):
    svc = ExpenseService(db)
    svc.create_department("d1", "t1", "研发", 100_000)
    ids = []
    for i in range(6):
        e = svc.create_draft_expense("t1", "d1", f"u-{i}", 60_000)
        svc.submit_expense(e["id"], f"u-{i}", "t1")
        ids.append(e["id"])

    def worker(eid):
        s = ExpenseService(db)
        try:
            s.approve_expense(eid, "mgr-1", "approver", "t1")
            return "ok"
        except InsufficientBudgetError:
            return "insufficient"
        except Exception as e:
            return f"err:{type(e).__name__}:{e}"

    with concurrent.futures.ThreadPoolExecutor(max_workers=6) as ex:
        results = list(ex.map(worker, ids))
    ok_cnt = results.count("ok")
    b = svc.get_department_budget("d1", "t1")
    assert ok_cnt == 1, f"budget race! expected 1 ok, got {ok_cnt}: {results}"
    assert b["spent_cents"] == 60_000 and b["spent_cents"] <= b["budget_cents"]
    # Count approved rows in DB matches spent_cents
    conn = sqlite3.connect(db)
    approved_cnt = conn.execute("SELECT COUNT(*) FROM expenses WHERE status='APPROVED'").fetchone()[0]
    conn.close()
    assert approved_cnt == 1


def tc09_cross_tenant_approve_and_reject_blocked(db):
    svc = ExpenseService(db)
    svc.create_department("d1", "t1", "研发", 1_000_000)
    e = svc.create_draft_expense("t1", "d1", "u1", 50_000)
    svc.submit_expense(e["id"], "u1", "t1")
    for fn in (
        lambda: svc.approve_expense(e["id"], "mgr2", "executive", "t2"),
        lambda: svc.reject_expense(e["id"], "mgr2", "executive", "t2", "no"),
    ):
        try:
            fn()
            raise AssertionError("cross-tenant action not blocked")
        except PermissionDeniedError:
            pass
    assert svc.get_expense(e["id"], "t1")["status"] == "SUBMITTED"


def tc10_self_approval_and_self_reject_blocked(db):
    svc = ExpenseService(db)
    svc.create_department("d1", "t1", "研发", 1_000_000)
    e = svc.create_draft_expense("t1", "d1", "exec-self", 50_000)
    svc.submit_expense(e["id"], "exec-self", "t1")
    for fn in (
        lambda: svc.approve_expense(e["id"], "exec-self", "executive", "t1"),
        lambda: svc.reject_expense(e["id"], "exec-self", "executive", "t1", "self"),
    ):
        try:
            fn()
            raise AssertionError("self-approval/reject not blocked")
        except PermissionDeniedError:
            pass


def tc11_role_and_owner_checks(db):
    svc = ExpenseService(db)
    svc.create_department("d1", "t1", "研发", 1_000_000)
    e = svc.create_draft_expense("t1", "d1", "u1", 50_000)
    # Non-owner cannot submit
    try:
        svc.submit_expense(e["id"], "u2", "t1")
        raise AssertionError("non-owner submit allowed")
    except PermissionDeniedError:
        pass
    # Cross-tenant submit blocked
    try:
        svc.submit_expense(e["id"], "u1", "t2")
        raise AssertionError("cross-tenant submit allowed")
    except PermissionDeniedError:
        pass
    svc.submit_expense(e["id"], "u1", "t1")
    # employee role cannot approve or reject
    for role in ("employee", "guest", ""):
        try:
            svc.approve_expense(e["id"], "u2", role, "t1")
            raise AssertionError(f"role {role!r} approved")
        except PermissionDeniedError:
            pass
        try:
            svc.reject_expense(e["id"], "u2", role, "t1", "nope")
            raise AssertionError(f"role {role!r} rejected")
        except PermissionDeniedError:
            pass


def tc12_cross_tenant_read_and_not_found(db):
    svc = ExpenseService(db)
    svc.create_department("d1", "t1", "研发", 1_000_000)
    e = svc.create_draft_expense("t1", "d1", "u1", 50_000)
    try:
        svc.get_expense(e["id"], "t2")
        raise AssertionError("cross-tenant get_expense allowed")
    except PermissionDeniedError:
        pass
    try:
        svc.get_department_budget("d1", "t2")
        raise AssertionError("cross-tenant get_department_budget allowed")
    except PermissionDeniedError:
        pass
    try:
        svc.get_expense("missing-id", "t1")
        raise AssertionError("missing expense did not raise NotFoundError")
    except NotFoundError:
        pass
    try:
        svc.get_department_budget("missing-dept", "t1")
        raise AssertionError("missing dept did not raise NotFoundError")
    except NotFoundError:
        pass


def tc13_state_machine_illegal_transitions(db):
    svc = ExpenseService(db)
    svc.create_department("d1", "t1", "研发", 1_000_000)
    # DRAFT -> APPROVED / REJECTED blocked
    e1 = svc.create_draft_expense("t1", "d1", "u1", 50_000)
    for fn in (
        lambda: svc.approve_expense(e1["id"], "mgr1", "approver", "t1"),
        lambda: svc.reject_expense(e1["id"], "mgr1", "approver", "t1", "bad"),
    ):
        try:
            fn()
            raise AssertionError("DRAFT transition allowed")
        except InvalidStateError:
            pass

    # APPROVED -> REJECTED / APPROVED blocked
    svc.submit_expense(e1["id"], "u1", "t1")
    svc.approve_expense(e1["id"], "mgr1", "approver", "t1")
    for fn in (
        lambda: svc.reject_expense(e1["id"], "mgr1", "approver", "t1", "late"),
        lambda: svc.approve_expense(e1["id"], "mgr2", "approver", "t1"),
    ):
        try:
            fn()
            raise AssertionError("APPROVED transition allowed")
        except InvalidStateError:
            pass
    assert svc.get_department_budget("d1", "t1")["spent_cents"] == 50_000

    # REJECTED -> APPROVED / REJECTED blocked, and spent_cents untouched
    e2 = svc.create_draft_expense("t1", "d1", "u1", 80_000)
    svc.submit_expense(e2["id"], "u1", "t1")
    rej = svc.reject_expense(e2["id"], "mgr1", "approver", "t1", "票据模糊")
    assert rej["status"] == "REJECTED" and rej["reject_reason"] == "票据模糊"
    for fn in (
        lambda: svc.approve_expense(e2["id"], "mgr1", "approver", "t1"),
        lambda: svc.reject_expense(e2["id"], "mgr1", "approver", "t1", "again"),
    ):
        try:
            fn()
            raise AssertionError("REJECTED transition allowed")
        except InvalidStateError:
            pass
    assert svc.get_department_budget("d1", "t1")["spent_cents"] == 50_000


def tc14_cross_tenant_dept_binding_blocked(db):
    svc = ExpenseService(db)
    svc.create_department("d-t1", "t1", "租户1研发", 1_000_000)
    # Malicious draft pointing tenant t2 expense to tenant t1 department
    caught = False
    try:
        e = svc.create_draft_expense("t2", "d-t1", "u2", 50_000)
        svc.submit_expense(e["id"], "u2", "t2")
    except (PermissionDeniedError, NotFoundError):
        caught = True
    assert caught, "cross-tenant department binding was not blocked!"


def tc15_submit_without_idem_key_twice_raises_invalid_state(db):
    svc = ExpenseService(db)
    svc.create_department("d1", "t1", "研发", 1_000_000)
    e = svc.create_draft_expense("t1", "d1", "u1", 50_000)
    svc.submit_expense(e["id"], "u1", "t1")
    try:
        svc.submit_expense(e["id"], "u1", "t1")
        raise AssertionError("resubmit without idempotency_key should raise InvalidStateError")
    except InvalidStateError:
        pass


CASES = [
    ("TC-01 正常主流程提交审批扣减", tc01_happy_path),
    ("TC-02 金额校验（0/负数/bool 拒绝）", tc02_amount_validation_zero_neg_bool),
    ("TC-03 大额权限边界（500000 vs 500001）", tc03_large_amount_boundary_500000_vs_500001),
    ("TC-04 幂等提交（同单/重提/审批后重提）", tc04_idempotent_resubmit_same_draft_and_after_approve),
    ("TC-05 跨租户幂等键隔离（不碰撞不泄露）", tc05_idempotency_cross_tenant_isolation),
    ("TC-06 超预算原子回滚（严禁半写状态）", tc06_over_budget_no_half_write),
    ("TC-07 并发双审同一单据（8线程防双扣）", tc07_concurrent_same_expense_double_approve),
    ("TC-08 并发同部门多单抢预算（6线程防超支）", tc08_concurrent_multi_expense_budget_race),
    ("TC-09 跨租户审批与驳回阻断", tc09_cross_tenant_approve_and_reject_blocked),
    ("TC-10 高管自审/自驳阻断", tc10_self_approval_and_self_reject_blocked),
    ("TC-11 非本人提交与普通员工审批阻断", tc11_role_and_owner_checks),
    ("TC-12 跨租户读取与不存在异常", tc12_cross_tenant_read_and_not_found),
    ("TC-13 状态机全量非法迁移阻断", tc13_state_machine_illegal_transitions),
    ("TC-14 跨租户部门绑定防御", tc14_cross_tenant_dept_binding_blocked),
    ("TC-15 无幂等键重复提交拒绝", tc15_submit_without_idem_key_twice_raises_invalid_state),
]

results = [run_case(n, f) for n, f in CASES]
passed = sum(1 for r in results if r["passed"])
out = {"repo": REPO_PATH, "passed": passed, "total": len(results), "cases": results}
print(json.dumps(out, ensure_ascii=False, indent=2))
sys.exit(0 if passed == len(results) else 1)
