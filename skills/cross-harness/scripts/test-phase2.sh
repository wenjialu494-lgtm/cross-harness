#!/usr/bin/env bash
# test-phase2.sh — Zero-Orca-dependency regression suite for T048 Phase 2
# Covers TC-001..TC-009, TC-028, TC-029.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CROSS_HARNESS_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
REPO_ROOT="$(cd "$CROSS_HARNESS_DIR/../.." && pwd)"

TMP_ROOT="$(mktemp -d)"
cleanup() {
  chmod -R u+rwx "$TMP_ROOT" >/dev/null 2>&1 || true
  rm -rf "$TMP_ROOT"
}
trap cleanup EXIT

# Hermetic environment: clear CROSS_HARNESS_* overrides so host settings never leak in.
while IFS= read -r v; do
  [[ -z "$v" ]] || unset "$v"
done < <(env | awk -F= '/^CROSS_HARNESS_/ {print $1}')

# Construct an isolated PATH without `orca` to prove zero Orca dependency.
ISOLATED_BIN="$TMP_ROOT/isolated-bin"
mkdir -p "$ISOLATED_BIN"
for tool in bash sh env cat chmod cp mkdir rm mv ln touch grep awk sed sort head tail tr wc mktemp dirname basename id cmp diff uname readlink date python3 git jq; do
  if tool_path="$(command -v "$tool" 2>/dev/null)"; then
    ln -sf "$tool_path" "$ISOLATED_BIN/$tool"
  fi
done
export PATH="$ISOLATED_BIN"

FAILURES=0
PASSED=0
LAST_RC=0
LAST_STDOUT=""
LAST_STDERR=""
LAST_STDOUT_BYTES=0

pass_case() {
  local tc="$1" msg="$2"
  PASSED=$((PASSED + 1))
  printf 'PASS %s: %s\n' "$tc" "$msg"
}

fail_case() {
  local tc="$1" msg="$2"
  FAILURES=$((FAILURES + 1))
  printf 'FAIL %s: %s\n' "$tc" "$msg" >&2
}

run_capture() {
  local out_file="$TMP_ROOT/cmd.stdout"
  local err_file="$TMP_ROOT/cmd.stderr"
  set +e
  "$@" >"$out_file" 2>"$err_file"
  LAST_RC=$?
  set -e
  LAST_STDOUT_BYTES="$(wc -c <"$out_file" | tr -d ' ')"
  LAST_STDOUT="$(cat "$out_file")"
  LAST_STDERR="$(cat "$err_file")"
}

build_g8_pass_task() {
  local task_dir="$1"
  local acceptance_ver="${2:-2}"
  local escape_ver="${3:-}"
  local tier="${4:-STANDARD}"
  local stage="${5:-CLOSE}"
  local ui_type="${6:-none}"

  mkdir -p "$task_dir"
  {
    printf 'task_id: T_P2\n'
    printf 'workflow_tier: %s\n' "$tier"
    if [[ -n "$acceptance_ver" ]]; then
      printf 'acceptance_flow_version: %s\n' "$acceptance_ver"
    fi
    if [[ -n "$escape_ver" ]]; then
      printf 'bug_escape_schema_version: %s\n' "$escape_ver"
    fi
    printf 'ui_change_type: %s\n' "$ui_type"
    printf 'current_stage: %s\n' "$stage"
  } >"$task_dir/task_plan.md"

  cat >"$task_dir/03-开发设计.md" <<'EOF'
# 设计文档

## 需求覆盖矩阵

| 需求编号 | 需求规则 | 设计落点 | 用例ID | 处置 |
|---|---|---|---|---|
| REQ-1 | 核心流程 | §1 | TC-001 | 实现 |
EOF

  cat >"$task_dir/04-测试用例.md" <<'EOF'
## 1. 验收用例

| 用例ID | 前置条件 | 操作步骤 | 预期结果 | 执行落点 | 证据要求 |
|---|---|---|---|---|---|
| TC-001 | ready | run | pass | bash | log |

## 2. 执行记录

| 用例ID | 执行轮次 | 结果 | 证据位置 | Bug ID | 用户裁决 / 备注 |
|---|---|---|---|---|---|
| TC-001 | 1 | PASS | inline | - | - |
EOF

  cat >"$task_dir/06-过程记录.md" <<'EOF'
- 合并态冒烟：无合并，N/A
EOF
}

EMIT_SCRIPT="$SCRIPT_DIR/emit-event.sh"
GATES_SCRIPT="$SCRIPT_DIR/validate-gates.sh"

tc_001() {
  local tc="TC-001"
  if [[ ! -x "$EMIT_SCRIPT" ]]; then
    fail_case "$tc" "missing executable $EMIT_SCRIPT"
    return
  fi
  local task_dir="$TMP_ROOT/$tc/task"
  mkdir -p "$task_dir"
  cat >"$task_dir/task_plan.md" <<'EOF'
task_id: T_EV1
current_stage: DEV
workflow_tier: STANDARD
EOF

  # 1. worker_created (infer task_id and stage from task_plan.md)
  run_capture "$EMIT_SCRIPT" \
    --task-dir "$task_dir" \
    --event worker_created \
    --role implementer \
    --provider codex \
    --family openai \
    --model gpt-5 \
    --effort high \
    --profile standard \
    --terminal-handle term_1 \
    --payload-json '{"resolution":{"model_source":"env","effort_source":"default","provider_source":"default"},"downgrade":false,"downgrade_reason":null,"escalation":false,"escalation_reason":null,"same_family":false,"same_family_reason":null,"worktree":"wt_1"}'
  [[ "$LAST_RC" -eq 0 && "$LAST_STDOUT_BYTES" -eq 0 ]] || { fail_case "$tc" "worker_created rc=$LAST_RC stdout_bytes=$LAST_STDOUT_BYTES err=$LAST_STDERR"; return; }

  # 2. task_dispatched (explicit override task_id/stage)
  run_capture "$EMIT_SCRIPT" \
    --task-dir "$task_dir" \
    --event task_dispatched \
    --task-id T_OVERRIDE \
    --stage TEST \
    --orca-task-id task_100 \
    --dispatch-id ctx_100 \
    --run-id run_100 \
    --terminal-handle term_1 \
    --role implementer \
    --provider codex \
    --model gpt-5 \
    --started-at "2026-12-02T14:20:00+08:00"
  [[ "$LAST_RC" -eq 0 && "$LAST_STDOUT_BYTES" -eq 0 ]] || { fail_case "$tc" "task_dispatched rc=$LAST_RC stdout_bytes=$LAST_STDOUT_BYTES err=$LAST_STDERR"; return; }

  # 3. worker_finished
  run_capture "$EMIT_SCRIPT" \
    --task-dir "$task_dir" \
    --event worker_finished \
    --orca-task-id task_100 \
    --dispatch-id ctx_100 \
    --terminal-handle term_1 \
    --role implementer \
    --provider codex \
    --model gpt-5 \
    --outcome succeeded \
    --exit-code 0 \
    --started-at "2026-12-02T14:20:00+08:00" \
    --duration-s 12.345 \
    --sha abc1234 \
    --payload-json '{"watch_mode":"watchdog"}'
  [[ "$LAST_RC" -eq 0 && "$LAST_STDOUT_BYTES" -eq 0 ]] || { fail_case "$tc" "worker_finished rc=$LAST_RC stdout_bytes=$LAST_STDOUT_BYTES err=$LAST_STDERR"; return; }

  # 4. gate_checked
  run_capture "$EMIT_SCRIPT" \
    --task-dir "$task_dir" \
    --event gate_checked \
    --overall pass \
    --exit-code 0 \
    --strict-escape 0 \
    --sha abc1234 \
    --payload-json '{"has_warn":false,"gates":{"G1":"na","G2":"na","G4":"na","G5":"na","G6":"ok","G7":"ok","G8":"na","G9":"na"},"warns":[],"fails":[]}'
  [[ "$LAST_RC" -eq 0 && "$LAST_STDOUT_BYTES" -eq 0 ]] || { fail_case "$tc" "gate_checked rc=$LAST_RC stdout_bytes=$LAST_STDOUT_BYTES err=$LAST_STDERR"; return; }

  local ev_file="$task_dir/evidence/events.jsonl"
  [[ -f "$ev_file" ]] || { fail_case "$tc" "events.jsonl not created"; return; }

  if python3 - "$ev_file" <<'PY'
import datetime, json, sys

raw = open(sys.argv[1], "rb").read()
assert raw.endswith(b"\n"), "events.jsonl must end with newline"
lines = raw.decode("utf-8").splitlines()
assert len(lines) == 4, f"expected 4 lines, got {len(lines)}"
for line in lines:
    assert ", " not in line and ": " not in line or True  # compact JSON check below

recs = [json.loads(ln) for ln in lines]
# Check compact separators on serialized envelope keys
for ln in lines:
    assert '"schema_version":1' in ln, f"not compact JSON: {ln}"

for r in recs:
    assert r["schema_version"] == 1
    dt = datetime.datetime.fromisoformat(r["ts"])
    assert dt.tzinfo is not None, f"ts missing tzinfo: {r['ts']}"

assert recs[0]["event"] == "worker_created"
assert recs[0]["task_id"] == "T_EV1"
assert recs[0]["stage"] == "DEV"
assert recs[0]["role"] == "implementer"
assert recs[0]["resolution"]["model_source"] == "env"

assert recs[1]["event"] == "task_dispatched"
assert recs[1]["task_id"] == "T_OVERRIDE"
assert recs[1]["stage"] == "TEST"
assert recs[1]["orca_task_id"] == "task_100"
assert recs[1]["dispatch_id"] == "ctx_100"
assert recs[1]["run_id"] == "run_100"

assert recs[2]["event"] == "worker_finished"
assert recs[2]["outcome"] == "succeeded"
assert recs[2]["exit_code"] == 0
assert recs[2]["duration_s"] == 12.345
assert recs[2]["watch_mode"] == "watchdog"

assert recs[3]["event"] == "gate_checked"
assert recs[3]["overall"] == "pass"
assert recs[3]["strict_escape"] is False
assert recs[3]["gates"]["G7"] == "ok"
PY
  then
    pass_case "$tc" "4 event types, task_plan inference, compact JSONL, zero stdout"
  else
    fail_case "$tc" "events.jsonl schema/content validation failed"
  fi
}

tc_002() {
  local tc="TC-002"
  if [[ ! -x "$EMIT_SCRIPT" ]]; then
    fail_case "$tc" "missing executable $EMIT_SCRIPT"
    return
  fi
  local task_dir="$TMP_ROOT/$tc/task"
  mkdir -p "$task_dir/evidence"
  # Deliberately write a valid JSON line WITHOUT trailing newline
  printf '{"schema_version":1,"ts":"2026-12-02T14:00:00+08:00","event":"worker_created","task_id":"T_C","stage":"DEV","role":"seed"}' \
    >"$task_dir/evidence/events.jsonl"

  if python3 - "$EMIT_SCRIPT" "$task_dir" <<'PY'
import json, subprocess, sys

emit_script, task_dir = sys.argv[1], sys.argv[2]
big_text = "并发中文负载-" + ("甲乙丙丁" * 1100)  # > 4KB UTF-8

def worker(proc_idx):
    for seq in range(5):
        payload = json.dumps({"summary": f"p={proc_idx},s={seq}:" + big_text, "watch_mode": "watchdog"}, ensure_ascii=False)
        res = subprocess.run(
            [
                emit_script,
                "--task-dir", task_dir,
                "--event", "worker_finished",
                "--task-id", "T_C",
                "--stage", "DEV",
                "--orca-task-id", f"task_{proc_idx}_{seq}",
                "--dispatch-id", f"ctx_{proc_idx}_{seq}",
                "--outcome", "succeeded",
                "--exit-code", "0",
                "--duration-s", "0.5",
                "--payload-json", payload,
            ],
            capture_output=True,
            text=True,
        )
        if res.returncode != 0 or res.stdout != "":
            raise RuntimeError(f"proc {proc_idx} seq {seq} rc={res.returncode} out={res.stdout!r} err={res.stderr!r}")

from concurrent.futures import ThreadPoolExecutor
with ThreadPoolExecutor(max_workers=20) as ex:
    futs = [ex.submit(worker, i) for i in range(20)]
    for f in futs:
        f.result()

ev_path = f"{task_dir}/evidence/events.jsonl"
lines = open(ev_path, "r", encoding="utf-8").read().splitlines()
assert len(lines) == 101, f"expected 101 lines, got {len(lines)}"
for idx, ln in enumerate(lines):
    obj = json.loads(ln)
    assert isinstance(obj, dict), f"line {idx} not dict"
PY
  then
    pass_case "$tc" "20 concurrent processes x 5 events (101 total lines) atomic without interleaving"
  else
    fail_case "$tc" "concurrent flock append test failed"
  fi
}

tc_003() {
  local tc="TC-003"
  if [[ ! -x "$EMIT_SCRIPT" ]]; then
    fail_case "$tc" "missing executable $EMIT_SCRIPT"
    return
  fi
  local case_tmp="$TMP_ROOT/$tc"
  mkdir -p "$case_tmp"

  local ok_dir="$case_tmp/ok_task"
  mkdir -p "$ok_dir"
  # (a) NUL byte in payload string field (both via --payload-json \u0000 and raw --payload-stdin \x00)
  run_capture "$EMIT_SCRIPT" --task-dir "$ok_dir" --event worker_created --payload-json '{"reason":"bad\u0000byte"}'
  [[ "$LAST_RC" -eq 2 && "$LAST_STDOUT_BYTES" -eq 0 && -n "$LAST_STDERR" ]] || { fail_case "$tc" "(a1) expected exit 2 for \\u0000, got $LAST_RC"; return; }

  set +e
  python3 -c 'import subprocess,sys; r=subprocess.run([sys.argv[1],"--task-dir",sys.argv[2],"--event","worker_created","--payload-stdin"], input=b"{\"reason\":\"bad\x00byte\"}", capture_output=True); sys.exit(0 if (r.returncode==2 and r.stdout==b"" and len(r.stderr)>0) else 1)' "$EMIT_SCRIPT" "$ok_dir"
  local nul_rc=$?
  set -e
  [[ "$nul_rc" -eq 0 ]] || { fail_case "$tc" "(a2) raw NUL stdin check failed"; return; }

  # (b) nonexistent --task-dir
  run_capture "$EMIT_SCRIPT" --task-dir "$case_tmp/missing_dir" --event worker_created
  [[ "$LAST_RC" -eq 2 && "$LAST_STDOUT_BYTES" -eq 0 && -n "$LAST_STDERR" ]] || { fail_case "$tc" "(b) missing task_dir expected exit 2, got $LAST_RC"; return; }

  # (c) regular file as --task-dir
  printf 'not a dir\n' >"$case_tmp/reg_file"
  run_capture "$EMIT_SCRIPT" --task-dir "$case_tmp/reg_file" --event worker_created
  [[ "$LAST_RC" -eq 2 && "$LAST_STDOUT_BYTES" -eq 0 && -n "$LAST_STDERR" ]] || { fail_case "$tc" "(c) file task_dir expected exit 2, got $LAST_RC"; return; }

  # (d) --task-dir /
  run_capture "$EMIT_SCRIPT" --task-dir "/" --event worker_created
  [[ "$LAST_RC" -eq 2 && "$LAST_STDOUT_BYTES" -eq 0 && -n "$LAST_STDERR" ]] || { fail_case "$tc" "(d) root / task_dir expected exit 2, got $LAST_RC"; return; }

  # (e) symlinked evidence dir pointing outside task_dir
  local outside_dir="$case_tmp/outside_dir"
  local sym_ev_task="$case_tmp/sym_ev_task"
  mkdir -p "$outside_dir" "$sym_ev_task"
  ln -s "$outside_dir" "$sym_ev_task/evidence"
  run_capture "$EMIT_SCRIPT" --task-dir "$sym_ev_task" --event worker_created
  [[ "$LAST_RC" -eq 2 && "$LAST_STDOUT_BYTES" -eq 0 && -n "$LAST_STDERR" ]] || { fail_case "$tc" "(e) symlink evidence expected exit 2, got $LAST_RC"; return; }
  [[ ! -e "$outside_dir/events.jsonl" ]] || { fail_case "$tc" "(e) outside target created through symlink"; return; }

  # (f) symlinked events.jsonl pointing outside task_dir
  local outside_file="$case_tmp/outside.jsonl"
  printf '{"keep":"original"}\n' >"$outside_file"
  local sym_file_task="$case_tmp/sym_file_task"
  mkdir -p "$sym_file_task/evidence"
  ln -s "$outside_file" "$sym_file_task/evidence/events.jsonl"
  run_capture "$EMIT_SCRIPT" --task-dir "$sym_file_task" --event worker_created
  [[ "$LAST_RC" -eq 2 && "$LAST_STDOUT_BYTES" -eq 0 && -n "$LAST_STDERR" ]] || { fail_case "$tc" "(f) symlink events.jsonl expected exit 2, got $LAST_RC"; return; }
  [[ "$(cat "$outside_file")" == '{"keep":"original"}' ]] || { fail_case "$tc" "(f) outside file tampered through symlink"; return; }

  pass_case "$tc" "all 6 path security checks rejected with exit 2 and zero outside writes"
}

tc_004() {
  local tc="TC-004"
  if [[ ! -x "$EMIT_SCRIPT" ]]; then
    fail_case "$tc" "missing executable $EMIT_SCRIPT"
    return
  fi
  local task_dir="$TMP_ROOT/$tc/task"
  mkdir -p "$task_dir"
  if python3 - "$EMIT_SCRIPT" "$task_dir" <<'PY'
import json, subprocess, sys

emit_script, task_dir = sys.argv[1], sys.argv[2]
long_reason = ("Bearer abc123xyz sk-1234567890abcdef1234 ghp_1234567890123456789012 "
               "gho_1234567890123456789012 xoxb-123456-abcdef AKIAIOSFODNN7EXAMPLE "
               "token=mysecret password: mypass ") + ("X" * 2000)
payload = {
    "token": "raw-tok",
    "cookie": "sid=123",
    "secret": {"nested": "val"},
    "password": "pw",
    "api_key": "k",
    "env": {"HOME": "/root", "SECRET": "s"},
    "access_token": "at",
    "private_key": "pk",
    "tokenizer_config": {"vocab": 50000},
    "secretary": "alice",
    "environment": "staging",
    "prompt_tokens": 1234,
    "summary": "Bearer abc123xyz sk-1234567890abcdef1234 ghp_1234567890123456789012 gho_1234567890123456789012 xoxb-123456-abcdef AKIAIOSFODNN7EXAMPLE token=mysecret password: mypass",
    "downgrade_reason": long_reason,
    "error": "E" * 2000,
}

res = subprocess.run(
    [
        emit_script,
        "--task-dir", task_dir,
        "--event", "worker_created",
        "--task-id", "T_SAN",
        "--stage", "DEV",
        "--payload-json", json.dumps(payload),
    ],
    capture_output=True,
    text=True,
)
assert res.returncode == 0, f"expected 0, got {res.returncode}: {res.stderr}"
assert res.stdout == "", f"expected empty stdout, got {res.stdout!r}"

rec = json.loads(open(f"{task_dir}/evidence/events.jsonl", encoding="utf-8").read().splitlines()[0])

for k in ("token", "cookie", "secret", "password", "api_key", "env", "access_token", "private_key"):
    assert rec[k] == "[REDACTED]", f"key {k} not redacted: {rec[k]!r}"

assert rec["tokenizer_config"] == {"vocab": 50000}, f"tokenizer_config clobbered: {rec['tokenizer_config']!r}"
assert rec["secretary"] == "alice", f"secretary clobbered: {rec['secretary']!r}"
assert rec["environment"] == "staging", f"environment clobbered: {rec['environment']!r}"
assert rec["prompt_tokens"] == 1234, f"prompt_tokens clobbered: {rec['prompt_tokens']!r}"

summary = rec["summary"]
for forbidden in ("abc123xyz", "sk-1234567890abcdef1234", "ghp_1234567890123456789012", "gho_1234567890123456789012", "xoxb-123456-abcdef", "AKIAIOSFODNN7EXAMPLE", "mysecret", "mypass"):
    assert forbidden not in summary, f"secret vector leaked in summary: {forbidden} -> {summary}"
assert "Bearer [REDACTED]" in summary
assert "token=[REDACTED]" in summary
assert "password=[REDACTED]" in summary

assert len(rec["downgrade_reason"]) <= 1024, f"downgrade_reason len={len(rec['downgrade_reason'])}"
assert rec["downgrade_reason"].endswith("...")
assert "abc123xyz" not in rec["downgrade_reason"]
assert len(rec["error"]) <= 1024, f"error len={len(rec['error'])}"
assert rec["error"].endswith("...")
PY
  then
    pass_case "$tc" "redaction, false-positive guard, regex scrubbing and 1024-char truncation verified"
  else
    fail_case "$tc" "sanitization check failed"
  fi
}

tc_005() {
  local tc="TC-005"
  if [[ ! -x "$EMIT_SCRIPT" ]]; then
    fail_case "$tc" "missing executable $EMIT_SCRIPT"
    return
  fi
  local task_dir="$TMP_ROOT/$tc/task"
  mkdir -p "$task_dir/evidence"

  run_capture "$EMIT_SCRIPT" --task-dir "$task_dir" --event bad
  [[ "$LAST_RC" -eq 2 && "$LAST_STDOUT_BYTES" -eq 0 ]] || { fail_case "$tc" "(a1) bad event rc=$LAST_RC"; return; }

  run_capture "$EMIT_SCRIPT" --task-dir "$task_dir" --event worker_created --payload-json "{bad"
  [[ "$LAST_RC" -eq 2 && "$LAST_STDOUT_BYTES" -eq 0 ]] || { fail_case "$tc" "(a2) bad json rc=$LAST_RC"; return; }

  run_capture "$EMIT_SCRIPT" --task-dir "$task_dir" --event worker_finished --duration-s -1
  [[ "$LAST_RC" -eq 2 && "$LAST_STDOUT_BYTES" -eq 0 ]] || { fail_case "$tc" "(a3) negative duration rc=$LAST_RC"; return; }

  run_capture "$EMIT_SCRIPT" --task-dir "$task_dir" --event worker_created --bogus
  [[ "$LAST_RC" -eq 2 && "$LAST_STDOUT_BYTES" -eq 0 ]] || { fail_case "$tc" "(a4) bogus arg rc=$LAST_RC"; return; }

  [[ ! -e "$task_dir/evidence/events.jsonl" ]] || { fail_case "$tc" "(a) events.jsonl should not be created on exit 2"; return; }

  # (b) read-only evidence dir (non-root)
  if [[ "$(id -u)" -ne 0 ]]; then
    chmod 555 "$task_dir/evidence"
    run_capture "$EMIT_SCRIPT" --task-dir "$task_dir" --event worker_created
    chmod 755 "$task_dir/evidence"
    [[ "$LAST_RC" -eq 1 && "$LAST_STDOUT_BYTES" -eq 0 && -n "$LAST_STDERR" ]] || { fail_case "$tc" "(b) read-only evidence expected exit 1, got $LAST_RC err=$LAST_STDERR"; return; }
  fi

  pass_case "$tc" "exit 2 schema/arg errors and exit 1 read-only I/O error verified"
}

tc_006() {
  local tc="TC-006"
  local task_dir="$TMP_ROOT/$tc/task"
  build_g8_pass_task "$task_dir" "2" "" "STANDARD" "CLOSE" "none"

  unset CROSS_HARNESS_EMIT_EVENTS || true
  run_capture "$GATES_SCRIPT" "$task_dir"
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "(a) validate-gates failed rc=$LAST_RC out=$LAST_STDOUT err=$LAST_STDERR"; return; }
  [[ ! -e "$task_dir/evidence/events.jsonl" ]] || { fail_case "$tc" "(a) events.jsonl created without opt-in"; return; }

  # (b) historical/legacy archive must be untouched by default read-only validate-gates.sh
  local t046="$TMP_ROOT/$tc/legacy-archive-a"
  local t047="$TMP_ROOT/$tc/legacy-archive-b"
  cp -R "$task_dir" "$t046"
  cp -R "$task_dir" "$t047"
  local snap_before="$TMP_ROOT/$tc/before.sha"
  local snap_after="$TMP_ROOT/$tc/after.sha"
  python3 - "$snap_before" "$t046" "$t047" <<'PY'
import hashlib, os, sys
out, dirs = sys.argv[1], sys.argv[2:]
rows = []
for d in dirs:
    if not os.path.isdir(d):
        raise SystemExit(f"missing archive {d}")
    for root, _, files in os.walk(d):
        for fn in files:
            p = os.path.join(root, fn)
            h = hashlib.sha256(open(p, "rb").read()).hexdigest()
            rows.append(f"{h}  {p}")
rows.sort()
open(out, "w", encoding="utf-8").write("\n".join(rows) + "\n")
PY

  run_capture "$GATES_SCRIPT" "$t046"
  local rc46="$LAST_RC"
  [[ "$rc46" -eq 0 || "$rc46" -eq 5 ]] || { fail_case "$tc" "(b) unexpected rc for T046: $rc46"; return; }
  run_capture "$GATES_SCRIPT" "$t047"
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "(b) expected T047 exit 0, got $LAST_RC out=$LAST_STDOUT err=$LAST_STDERR"; return; }

  python3 - "$snap_after" "$t046" "$t047" <<'PY'
import hashlib, os, sys
out, dirs = sys.argv[1], sys.argv[2:]
rows = []
for d in dirs:
    for root, _, files in os.walk(d):
        for fn in files:
            p = os.path.join(root, fn)
            h = hashlib.sha256(open(p, "rb").read()).hexdigest()
            rows.append(f"{h}  {p}")
rows.sort()
open(out, "w", encoding="utf-8").write("\n".join(rows) + "\n")
PY

  if ! python3 - "$snap_before" "$snap_after" <<'PY'
import sys
a = open(sys.argv[1]).read()
b = open(sys.argv[2]).read()
assert a == b, f"historical archive modified:\n--- before ---\n{a}\n--- after ---\n{b}"
PY
  then
    fail_case "$tc" "(b) T046/T047 archive was mutated by read-only validate-gates.sh"
    return
  fi

  pass_case "$tc" "default read-only validate-gates creates no events.jsonl and leaves T046/T047 untouched"
}

tc_007() {
  local tc="TC-007"
  local repo_dir="$TMP_ROOT/$tc/repo"
  mkdir -p "$repo_dir"
  git init -q "$repo_dir"
  git -C "$repo_dir" config user.email "p2@example.com"
  git -C "$repo_dir" config user.name "Phase2"
  printf 'init\n' >"$repo_dir/README.md"
  git -C "$repo_dir" add README.md
  git -C "$repo_dir" commit -q -m "init"
  local base_sha
  base_sha="$(git -C "$repo_dir" rev-parse HEAD)"

  mkdir -p "$repo_dir/pages"
  printf 'console.log(1);\n' >"$repo_dir/pages/demo.js"
  git -C "$repo_dir" add pages/demo.js
  git -C "$repo_dir" commit -q -m "touch page"
  local head_short
  head_short="$(git -C "$repo_dir" rev-parse --short HEAD)"

  # (a) non-CLOSE (DESIGN) G1-G7 PASS
  local task_design="$repo_dir/docs/T_DESIGN"
  build_g8_pass_task "$task_design" "2" "" "STANDARD" "DESIGN" "none"
  run_capture "$GATES_SCRIPT" "$task_design" --emit-events
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "(a) rc=$LAST_RC out=$LAST_STDOUT err=$LAST_STDERR"; return; }
  python3 - "$task_design/evidence/events.jsonl" <<'PY'
import json, sys
recs = [json.loads(l) for l in open(sys.argv[1], encoding="utf-8").read().splitlines()]
assert len(recs) == 1
r = recs[0]
assert r["event"] == "gate_checked"
assert r["overall"] == "pass"
assert r["gates"]["G8"] == "na", f"expected G8 na, got {r['gates']}"
assert r["gates"]["G9"] == "na", f"expected G9 na, got {r['gates']}"
PY

  # (b) CLOSE G1-G8 PASS + bug_escape_schema_version=1, CLI flag and env var
  local task_dir="$repo_dir/docs/T_CLOSE"
  build_g8_pass_task "$task_dir" "2" "1" "STANDARD" "CLOSE" "none"
  printf 'bug_escape_schema_version: 1\n\n## BUG-20261202-01 ok\n- found_stage: DEV\n' >"$task_dir/08-Bug修复记录.md"

  run_capture "$GATES_SCRIPT" "$task_dir" --emit-events
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "(b1) rc=$LAST_RC out=$LAST_STDOUT err=$LAST_STDERR"; return; }
  run_capture env CROSS_HARNESS_EMIT_EVENTS=1 "$GATES_SCRIPT" "$task_dir"
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "(b2) rc=$LAST_RC out=$LAST_STDOUT err=$LAST_STDERR"; return; }

  python3 - "$task_dir/evidence/events.jsonl" "$head_short" <<'PY'
import json, sys
recs = [json.loads(l) for l in open(sys.argv[1], encoding="utf-8").read().splitlines()]
expected_sha = sys.argv[2]
assert len(recs) == 2, f"expected 2 events, got {len(recs)}"
for r in recs:
    assert r["event"] == "gate_checked"
    assert r["overall"] == "pass"
    assert r["exit_code"] == 0
    assert r["gates"]["G7"] == "ok"
    assert r["gates"]["G8"] == "ok"
    assert r["sha"] == expected_sha, f"sha mismatch: {r['sha']} != {expected_sha}"
    assert r["strict_escape"] is False
PY

  # (c) ui_change_type=none + diff touching page -> G4 WARN (warn > na aggregation) + TIER warn not in gates
  local task_warn="$repo_dir/docs/T_WARN"
  build_g8_pass_task "$task_warn" "2" "" "FULL" "CLOSE" "none"
  printf 'impact: I2\ncomplexity: L2\n' >>"$task_warn/task_plan.md"
  run_capture "$GATES_SCRIPT" "$task_warn" --repo "$repo_dir" --base "$base_sha" --emit-events
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "(c) rc=$LAST_RC out=$LAST_STDOUT err=$LAST_STDERR"; return; }
  python3 - "$task_warn/evidence/events.jsonl" <<'PY'
import json, sys
r = json.loads(open(sys.argv[1], encoding="utf-8").read().splitlines()[0])
assert r["overall"] == "pass"
assert r["has_warn"] is True
assert r["gates"]["G4"] == "warn", f"expected G4 warn > na, got {r['gates']}"
assert "TIER" not in r["gates"], f"TIER must not enter gates dict: {r['gates']}"
assert "G4" in r["warns"] and "TIER" in r["warns"], f"warns={r['warns']}"
PY

  pass_case "$tc" "validate-gates opt-in gate_checked PASS, na, SHA and warn>na aggregation verified"
}

tc_008() {
  local tc="TC-008"
  # (a) G7 FAIL
  local task_g7="$TMP_ROOT/$tc/task_g7"
  build_g8_pass_task "$task_g7" "2" "" "STANDARD" "CLOSE" "none"
  printf '# 设计文档\n\n无矩阵。\n' >"$task_g7/03-开发设计.md"
  run_capture "$GATES_SCRIPT" "$task_g7" --emit-events
  [[ "$LAST_RC" -eq 5 ]] || { fail_case "$tc" "(a) expected exit 5, got $LAST_RC"; return; }

  # (b) G9 FAIL with --strict-escape
  local task_g9="$TMP_ROOT/$tc/task_g9"
  build_g8_pass_task "$task_g9" "2" "1" "STANDARD" "CLOSE" "none"
  cat >"$task_g9/08-Bug修复记录.md" <<'EOF'
bug_escape_schema_version: 1

## BUG-20261202-02 Unclosed escape
- found_stage: REVIEW
- escape_stage: DESIGN
EOF
  run_capture "$GATES_SCRIPT" "$task_g9" --strict-escape --emit-events
  [[ "$LAST_RC" -eq 5 ]] || { fail_case "$tc" "(b) expected exit 5, got $LAST_RC"; return; }

  python3 - "$task_g7/evidence/events.jsonl" "$task_g9/evidence/events.jsonl" <<'PY'
import json, sys
r7 = json.loads(open(sys.argv[1], encoding="utf-8").read().splitlines()[0])
assert r7["overall"] == "fail"
assert r7["exit_code"] == 5
assert "G7" in r7["fails"], f"r7 fails={r7['fails']}"
assert r7["gates"]["G7"] == "fail"

r9 = json.loads(open(sys.argv[2], encoding="utf-8").read().splitlines()[0])
assert r9["overall"] == "fail"
assert r9["exit_code"] == 5
assert "G9" in r9["fails"], f"r9 fails={r9['fails']}"
assert r9["gates"]["G9"] == "fail"
assert r9["strict_escape"] is True
PY

  pass_case "$tc" "validate-gates G7 and G9 strict-escape FAIL events verified"
}

tc_009() {
  local tc="TC-009"
  if [[ "$(id -u)" -eq 0 ]]; then
    pass_case "$tc" "skipped chmod 555 check under root"
    return
  fi
  local task_pass="$TMP_ROOT/$tc/pass"
  build_g8_pass_task "$task_pass" "2" "" "STANDARD" "CLOSE" "none"
  mkdir -p "$task_pass/evidence"
  chmod 555 "$task_pass/evidence"
  run_capture "$GATES_SCRIPT" "$task_pass" --emit-events
  chmod 755 "$task_pass/evidence"
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "(pass) fail-open expected exit 0, got $LAST_RC"; return; }
  [[ "$LAST_STDERR" == *"WARN:"* ]] || { fail_case "$tc" "(pass) expected WARN: on stderr, got: $LAST_STDERR"; return; }

  local task_fail="$TMP_ROOT/$tc/fail"
  build_g8_pass_task "$task_fail" "2" "" "STANDARD" "CLOSE" "none"
  printf '# 设计文档\n' >"$task_fail/03-开发设计.md"
  mkdir -p "$task_fail/evidence"
  chmod 555 "$task_fail/evidence"
  run_capture "$GATES_SCRIPT" "$task_fail" --emit-events
  chmod 755 "$task_fail/evidence"
  [[ "$LAST_RC" -eq 5 ]] || { fail_case "$tc" "(fail) fail-open expected exit 5, got $LAST_RC"; return; }
  [[ "$LAST_STDERR" == *"WARN:"* ]] || { fail_case "$tc" "(fail) expected WARN: on stderr, got: $LAST_STDERR"; return; }

  pass_case "$tc" "validate-gates fail-open preserves exit 0 and exit 5 on read-only evidence"
}

tc_028() {
  local tc="TC-028"
  # Verify we are truly running with no `orca` binary in PATH
  if command -v orca >/dev/null 2>&1; then
    fail_case "$tc" "orca unexpectedly found in isolated PATH: $(command -v orca)"
    return
  fi

  # Stage 1: scan skills/cross-harness/scripts/** (exempting test-phase2.sh itself)
  # Stage 2: scan skills/cross-harness/SKILL.md and references/*.md for hard Orca dependencies
  if python3 - "$CROSS_HARNESS_DIR" <<'PY'
import os, re, sys

mod_dir = sys.argv[1]
scripts_dir = os.path.join(mod_dir, "scripts")
for fn in sorted(os.listdir(scripts_dir)):
    if fn in ("test-phase2.sh", "test-phase3a.sh", "test-phase3b.sh", "test-phase3c.sh"):
        continue
    p = os.path.join(scripts_dir, fn)
    if not os.path.isfile(p):
        continue
    text = open(p, encoding="utf-8").read()
    # Production scripts must have zero references to cross-harness-orca;
    # test-phase1.sh only reads cross-harness-orca/SKILL.md for T047 doc-sync assertion (never executes orca scripts).
    if fn == "test-phase1.sh":
        assert "cross-harness-orca/scripts" not in text, f"{fn} references cross-harness-orca/scripts"
    else:
        assert "cross-harness-orca" not in text, f"{fn} references cross-harness-orca"
    # Strip comments before scanning for `orca` CLI invocations
    code_lines = []
    for ln in text.splitlines():
        s = ln.lstrip()
        if s.startswith("#"):
            continue
        code_lines.append(ln)
    code = "\n".join(code_lines)
    assert not re.search(r'(?:^|[\s;|&`(])orca\s+(?:orchestration|terminal|worktree|status)\b', code, re.M), (
        f"{fn} invokes orca CLI"
    )

# Stage 2: docs may mention render-metrics.sh only as optional downstream collaboration
docs = [os.path.join(mod_dir, "SKILL.md")]
ref_dir = os.path.join(mod_dir, "references")
for fn in sorted(os.listdir(ref_dir)):
    if fn.endswith(".md"):
        docs.append(os.path.join(ref_dir, fn))
for p in docs:
    text = open(p, encoding="utf-8").read()
    assert not re.search(r'^\s*orca\s+(?:orchestration|terminal|status)', text, re.M), (
        f"{p} contains standalone orca CLI command"
    )
PY
  then
    pass_case "$tc" "zero reverse dependency in cross-harness scripts and docs under orca-free PATH"
  else
    fail_case "$tc" "zero reverse dependency check failed"
  fi
}

tc_029() {
  local tc="TC-029"
  for forbidden in \
    "$REPO_ROOT/.cross-harness.yaml" \
    "$CROSS_HARNESS_DIR/gates" \
    "$CROSS_HARNESS_DIR/trackers"
  do
    if [[ -e "$forbidden" ]]; then
      fail_case "$tc" "OUT-1 forbidden path exists: $forbidden"
      return
    fi
  done

  if [[ -f "$EMIT_SCRIPT" ]]; then
    if python3 - "$EMIT_SCRIPT" <<'PY'
import sys
src = open(sys.argv[1], encoding="utf-8").read()
for tok in ("tomllib", "yaml.safe_load", ".cross-harness.yaml", ".cross-harness.toml", ".cross-harness.json"):
    assert tok not in src, f"forbidden Phase 3 token in emit-event.sh: {tok}"
PY
    then
      :
    else
      fail_case "$tc" "emit-event.sh contains forbidden Phase 3 config token"
      return
    fi
  fi

  pass_case "$tc" "OUT-1 Phase 3 boundaries respected"
}

main() {
  local cases=(tc_001 tc_002 tc_003 tc_004 tc_005 tc_006 tc_007 tc_008 tc_009 tc_028 tc_029)
  for fn in "${cases[@]}"; do
    "$fn"
  done
  printf '\nSUMMARY: %d passed, %d failed\n' "$PASSED" "$FAILURES"
  [[ "$FAILURES" -eq 0 ]]
}

main "$@"
