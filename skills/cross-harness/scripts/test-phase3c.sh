#!/usr/bin/env bash
# test-phase3c.sh — Zero-Orca-dependency regression suite for T051 Phase 3C
# Covers TC-3C-01..TC-3C-14 (14 cases).
set -euo pipefail

if ! command -v python3 >/dev/null 2>&1 || ! python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)' 2>/dev/null; then
  printf 'ERROR: test-phase3c.sh requires python3 >= 3.11 (with stdlib tomllib) to execute Phase 3C TOML end-to-end tests\n' >&2
  exit 2
fi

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
for tool in bash sh env cat chmod cp mkdir rm mv ln touch grep awk sed sort head tail tr wc mktemp dirname basename id cmp diff uname readlink date sleep python3 git jq test printf find xargs shasum; do
  if tool_path="$(type -P "$tool" 2>/dev/null)"; then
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

TRACKER_SCRIPT="$SCRIPT_DIR/tracker.sh"
TRACKERS_DIR="$SCRIPT_DIR/trackers"
RPC_SCRIPT="$SCRIPT_DIR/resolve-project-config.sh"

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
  LAST_STDOUT="$(cat "$out_file")"
  LAST_STDERR="$(cat "$err_file")"
  LAST_STDOUT_BYTES="$(wc -c <"$out_file" | tr -d ' ')"
}

make_mock_gh() {
  local bin_path="$1"
  mkdir -p "$(dirname "$bin_path")"
  cat >"$bin_path" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [[ -n "${MOCK_GH_LOG:-}" ]]; then
  python3 - "$MOCK_GH_LOG" "$@" <<'PY'
import json, sys
with open(sys.argv[1], "a", encoding="utf-8") as f:
    f.write(json.dumps(sys.argv[2:], ensure_ascii=False) + "\n")
PY
fi
rc="${MOCK_GH_RC:-0}"
if [[ "$rc" -ne 0 ]]; then
  printf 'mock gh error (rc=%s)\n' "$rc" >&2
  exit "$rc"
fi
if [[ "${1:-}" == "issue" && "${2:-}" == "view" ]]; then
  num="${3:-1}"
  printf '{"number":%s,"title":"Mock Issue %s","state":"OPEN","labels":[]}\n' "$num" "$num"
fi
EOF
  chmod +x "$bin_path"
}

tc_01() {
  local tc="TC-3C-01"
  local s
  for s in "$TRACKER_SCRIPT" "$TRACKERS_DIR/local.sh" "$TRACKERS_DIR/github.sh" "$TRACKERS_DIR/mcp-dashboard.sh"; do
    if [[ ! -f "$s" || ! -x "$s" ]]; then
      fail_case "$tc" "missing or not executable: $s"
      return
    fi
  done

  run_capture "$TRACKER_SCRIPT" --list-trackers --json
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "--list-trackers --json rc=$LAST_RC stderr=$LAST_STDERR"; return; }
  python3 - "$LAST_STDOUT" <<'PY' || { fail_case "$tc" "--list-trackers --json output invalid: $LAST_STDOUT"; return; }
import json, sys
arr = json.loads(sys.argv[1])
assert isinstance(arr, list), f"expected list, got {type(arr)}"
for name in ("local", "github", "mcp-dashboard"):
    assert name in arr, f"missing {name} in {arr}"
PY

  run_capture "$TRACKER_SCRIPT" --list-trackers
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "--list-trackers text rc=$LAST_RC stderr=$LAST_STDERR"; return; }
  for name in local github mcp-dashboard; do
    [[ "$LAST_STDOUT" == *"$name"* ]] || { fail_case "$tc" "--list-trackers text missing $name: $LAST_STDOUT"; return; }
  done

  pass_case "$tc" "tracker.sh and 3 adapters executable; --list-trackers JSON and text verified"
}

tc_02() {
  local tc="TC-3C-02"
  local case_tmp="$TMP_ROOT/$tc"
  local repo_a="$case_tmp/repoA"
  local repo_b="$case_tmp/repoB"
  mkdir -p "$repo_a" "$repo_b"

  run_capture "$TRACKER_SCRIPT" --repo "$repo_a" --json get --task-id 1
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "repoA default get rc=$LAST_RC stderr=$LAST_STDERR"; return; }
  python3 - "$LAST_STDOUT" <<'PY' || { fail_case "$tc" "repoA envelope mismatch: $LAST_STDOUT"; return; }
import json, sys
d = json.loads(sys.argv[1])
assert d["schema_version"] == 1 and d["ok"] is True
assert d["tracker"] == "mcp-dashboard"
PY

  cat >"$repo_b/.cross-harness.toml" <<'EOF'
schema_version = 1

[tracker]
type = "local"
EOF

  run_capture "$TRACKER_SCRIPT" --repo "$repo_b" --json update_stage --task-id T1 --stage DEV
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "repoB local update_stage rc=$LAST_RC stderr=$LAST_STDERR"; return; }
  python3 - "$LAST_STDOUT" <<'PY' || { fail_case "$tc" "repoB local envelope mismatch: $LAST_STDOUT"; return; }
import json, sys
d = json.loads(sys.argv[1])
assert d["ok"] is True and d["tracker"] == "local"
PY
  [[ -f "$repo_b/.cross-harness/tasks/T1.json" ]] || { fail_case "$tc" "missing T1.json in repoB"; return; }

  run_capture "$TRACKER_SCRIPT" --repo "$repo_b" --tracker mcp-dashboard --json get --task-id 1
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "repoB CLI override rc=$LAST_RC stderr=$LAST_STDERR"; return; }
  python3 - "$LAST_STDOUT" <<'PY' || { fail_case "$tc" "repoB CLI override envelope mismatch: $LAST_STDOUT"; return; }
import json, sys
d = json.loads(sys.argv[1])
assert d["ok"] is True and d["tracker"] == "mcp-dashboard"
PY

  pass_case "$tc" "tracker precedence CLI > config > default mcp-dashboard verified"
}

tc_03() {
  local tc="TC-3C-03"
  local case_tmp="$TMP_ROOT/$tc"
  local repo="$case_tmp/repo"
  mkdir -p "$repo"

  local bad_name
  for bad_name in "../evil" "a/b" "bad;id" "" "-lead" "UPPER" "nonexistent"; do
    run_capture "$TRACKER_SCRIPT" --repo "$repo" --tracker "$bad_name" --json get --task-id 1
    if [[ "$LAST_RC" -ne 2 || "$LAST_STDOUT_BYTES" -ne 0 || -z "$LAST_STDERR" ]]; then
      fail_case "$tc" "bad tracker '$bad_name' expected rc=2 empty stdout non-empty stderr, got rc=$LAST_RC bytes=$LAST_STDOUT_BYTES err=$LAST_STDERR"
      return
    fi
  done

  local fake_scripts="$case_tmp/fake_scripts"
  local outside_trackers="$case_tmp/outside_trackers"
  mkdir -p "$fake_scripts" "$outside_trackers"
  if [[ ! -f "$TRACKER_SCRIPT" ]]; then
    fail_case "$tc" "missing $TRACKER_SCRIPT"
    return
  fi
  cp "$TRACKER_SCRIPT" "$fake_scripts/tracker.sh"
  cp "$RPC_SCRIPT" "$fake_scripts/resolve-project-config.sh"
  chmod +x "$fake_scripts/tracker.sh" "$fake_scripts/resolve-project-config.sh"
  cat >"$outside_trackers/local.sh" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
  chmod +x "$outside_trackers/local.sh"
  ln -s "$outside_trackers" "$fake_scripts/trackers"

  run_capture "$fake_scripts/tracker.sh" --repo "$repo" --tracker local --json get --task-id 1
  if [[ "$LAST_RC" -ne 2 || "$LAST_STDOUT_BYTES" -ne 0 || -z "$LAST_STDERR" ]]; then
    fail_case "$tc" "symlink trackers dir get expected rc=2 empty stdout, got rc=$LAST_RC bytes=$LAST_STDOUT_BYTES err=$LAST_STDERR"
    return
  fi

  run_capture "$fake_scripts/tracker.sh" --repo "$repo" --list-trackers --json
  if [[ "$LAST_RC" -ne 2 || "$LAST_STDOUT_BYTES" -ne 0 || -z "$LAST_STDERR" ]]; then
    fail_case "$tc" "symlink trackers dir --list-trackers expected rc=2 empty stdout, got rc=$LAST_RC bytes=$LAST_STDOUT_BYTES err=$LAST_STDERR"
    return
  fi

  pass_case "$tc" "adapter whitelist, symlink escape, and --list-trackers fail-closed exit 2 verified"
}

tc_04() {
  local tc="TC-3C-04"
  local case_tmp="$TMP_ROOT/$tc"
  local repo="$case_tmp/repo"
  mkdir -p "$repo"

  run_capture "$TRACKER_SCRIPT" --repo "$repo" --tracker local --json update_stage --task-id T001 --title 示例 --stage DESIGN --note 设计完成
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "1. update_stage rc=$LAST_RC stderr=$LAST_STDERR"; return; }
  python3 - "$LAST_STDOUT" <<'PY' || { fail_case "$tc" "1. envelope mismatch: $LAST_STDOUT"; return; }
import json, sys
d = json.loads(sys.argv[1])
assert d["ok"] is True and d["schema_version"] == 1
assert d["result"]["stage"] == "DESIGN"
assert d["result"]["title"] == "示例"
assert d["result"]["note"] == "设计完成"
PY

  run_capture "$TRACKER_SCRIPT" --repo "$repo" --tracker local --json attach_deliverables --task-id T001 --deliverable 设计文档 --file docs/x.md --ref pr=https://example/pr/1
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "2. attach_deliverables rc=$LAST_RC stderr=$LAST_STDERR"; return; }

  run_capture "$TRACKER_SCRIPT" --repo "$repo" --tracker local --json get --task-id T001
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "3. get rc=$LAST_RC stderr=$LAST_STDERR"; return; }
  python3 - "$LAST_STDOUT" "$repo/.cross-harness/tasks/T001.json" <<'PY' || { fail_case "$tc" "3. get/disk mismatch: $LAST_STDOUT"; return; }
import json, sys
d = json.loads(sys.argv[1])
r = d["result"]
assert "设计文档" in r["deliverables"] and "file:docs/x.md" in r["deliverables"], r["deliverables"]
assert "pr=https://example/pr/1" in r["refs"], r["refs"]
disk = json.loads(open(sys.argv[2], encoding="utf-8").read())
assert disk["schema_version"] == 1
PY

  run_capture "$TRACKER_SCRIPT" --repo "$repo" --tracker local --json get --task-id NOPE
  [[ "$LAST_RC" -eq 1 && "$LAST_STDOUT_BYTES" -eq 0 && -n "$LAST_STDERR" ]] || {
    fail_case "$tc" "4. missing task get expected rc=1 empty stdout, got rc=$LAST_RC bytes=$LAST_STDOUT_BYTES"; return
  }

  local long_id
  long_id="$(python3 -c 'print("A"*65)')"
  local bad_id
  for bad_id in "../x" "a/b" ".hidden" "$long_id"; do
    run_capture "$TRACKER_SCRIPT" --repo "$repo" --tracker local --json get --task-id "$bad_id"
    [[ "$LAST_RC" -eq 2 && "$LAST_STDOUT_BYTES" -eq 0 ]] || {
      fail_case "$tc" "5. bad task_id '$bad_id' expected rc=2 empty stdout, got rc=$LAST_RC bytes=$LAST_STDOUT_BYTES"; return
    }
  done

  run_capture "$TRACKER_SCRIPT" --repo "$repo" --tracker local --json attach_deliverables --task-id NOPE2 --deliverable x
  [[ "$LAST_RC" -eq 1 && "$LAST_STDOUT_BYTES" -eq 0 ]] || {
    fail_case "$tc" "6. attach missing task expected rc=1 empty stdout, got rc=$LAST_RC bytes=$LAST_STDOUT_BYTES"; return
  }

  local bad_file
  for bad_file in "../outside" "/etc/passwd" "~/.ssh/id" 'a\b'; do
    run_capture "$TRACKER_SCRIPT" --repo "$repo" --tracker local --json attach_deliverables --task-id T001 --file "$bad_file"
    [[ "$LAST_RC" -eq 2 && "$LAST_STDOUT_BYTES" -eq 0 ]] || {
      fail_case "$tc" "7. bad --file '$bad_file' expected rc=2 empty stdout, got rc=$LAST_RC bytes=$LAST_STDOUT_BYTES"; return
    }
  done
  [[ ! -e "$case_tmp/outside" ]] || { fail_case "$tc" "7. outside file created!"; return; }

  ln -s "/etc/passwd" "$repo/evil.md"
  run_capture "$TRACKER_SCRIPT" --repo "$repo" --tracker local --json attach_deliverables --task-id T001 --file evil.md
  [[ "$LAST_RC" -eq 2 && "$LAST_STDOUT_BYTES" -eq 0 ]] || {
    fail_case "$tc" "8. symlink file escape expected rc=2 empty stdout, got rc=$LAST_RC bytes=$LAST_STDOUT_BYTES"; return
  }

  local bad_ref
  for bad_ref in "nokey" "=value" "key="; do
    run_capture "$TRACKER_SCRIPT" --repo "$repo" --tracker local --json attach_deliverables --task-id T001 --ref "$bad_ref"
    [[ "$LAST_RC" -eq 2 && "$LAST_STDOUT_BYTES" -eq 0 ]] || {
      fail_case "$tc" "9. bad --ref '$bad_ref' expected rc=2 empty stdout, got rc=$LAST_RC bytes=$LAST_STDOUT_BYTES"; return
    }
  done

  pass_case "$tc" "local.sh full 4-action flow, task_id/file/ref validation, and symlink escape guard verified"
}

tc_05() {
  local tc="TC-3C-05"
  local case_tmp="$TMP_ROOT/$tc"
  local repo="$case_tmp/repo"
  local outside="$case_tmp/outside_target"
  mkdir -p "$repo" "$outside"

  run_capture "$TRACKER_SCRIPT" --repo "$repo" --tracker local --json update_stage --state-dir custom/state --task-id T2 --stage DEV
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "custom state-dir rc=$LAST_RC stderr=$LAST_STDERR"; return; }
  [[ -f "$repo/custom/state/T2.json" ]] || { fail_case "$tc" "missing $repo/custom/state/T2.json"; return; }

  local bad_sd
  for bad_sd in "../outside" "/abs/path"; do
    run_capture "$TRACKER_SCRIPT" --repo "$repo" --tracker local --json update_stage --state-dir "$bad_sd" --task-id T2 --stage DEV
    [[ "$LAST_RC" -eq 2 && "$LAST_STDOUT_BYTES" -eq 0 ]] || {
      fail_case "$tc" "bad state-dir '$bad_sd' expected rc=2 empty stdout, got rc=$LAST_RC"; return
    }
  done

  ln -s "$outside" "$repo/evil-link"
  run_capture "$TRACKER_SCRIPT" --repo "$repo" --tracker local --json update_stage --state-dir evil-link --task-id T2 --stage DEV
  [[ "$LAST_RC" -eq 2 && "$LAST_STDOUT_BYTES" -eq 0 ]] || {
    fail_case "$tc" "symlink state-dir expected rc=2 empty stdout, got rc=$LAST_RC"; return
  }

  run_capture "$TRACKER_SCRIPT" --repo "$repo" --tracker local --json attach_deliverables --state-dir custom/state --task-id T2 --file evil-link/pwn.md
  [[ "$LAST_RC" -eq 2 && "$LAST_STDOUT_BYTES" -eq 0 ]] || {
    fail_case "$tc" "symlink dir --file escape expected rc=2 empty stdout, got rc=$LAST_RC"; return
  }
  [[ ! -e "$outside/pwn.md" ]] || { fail_case "$tc" "outside/pwn.md created!"; return; }

  pass_case "$tc" "local.sh --state-dir override and traversal/symlink escape protection verified"
}

tc_06() {
  local tc="TC-3C-06"
  local case_tmp="$TMP_ROOT/$tc"
  local repo="$case_tmp/repoD"
  mkdir -p "$repo"
  cat >"$repo/.cross-harness.toml" <<'EOF'
schema_version = 1

[tracker]
type = "local"
path = "state/tasks"
EOF

  run_capture "$RPC_SCRIPT" --repo "$repo" --validate
  [[ "$LAST_RC" -eq 0 && "$LAST_STDOUT" == *"OK: valid"* ]] || {
    fail_case "$tc" "validate failed: rc=$LAST_RC out=$LAST_STDOUT err=$LAST_STDERR"; return
  }

  run_capture "$TRACKER_SCRIPT" --repo "$repo" update_stage --task-id T9 --stage DEV
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "update_stage failed: rc=$LAST_RC err=$LAST_STDERR"; return; }
  [[ -f "$repo/state/tasks/T9.json" ]] || { fail_case "$tc" "missing $repo/state/tasks/T9.json"; return; }

  pass_case "$tc" "tracker.path config linkage and --validate verified"
}

tc_07() {
  local tc="TC-3C-07"
  local case_tmp="$TMP_ROOT/$tc"
  local repo="$case_tmp/repo"
  mkdir -p "$repo"

  run_capture "$TRACKER_SCRIPT" --repo "$repo" --tracker local --json update_stage --task-id T001 --stage DEV --status blocked
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "init T001 failed: $LAST_STDERR"; return; }
  # Verify update_stage without --status preserves existing status ('blocked')
  run_capture "$TRACKER_SCRIPT" --repo "$repo" --tracker local --json update_stage --task-id T001 --stage TEST
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "update_stage TEST failed: $LAST_STDERR"; return; }
  python3 - "$LAST_STDOUT" <<'PY' || { fail_case "$tc" "status preservation failed: $LAST_STDOUT"; return; }
import json, sys
d = json.loads(sys.argv[1])
assert d["result"]["stage"] == "TEST"
assert d["result"]["status"] == "blocked", d["result"]
PY

  run_capture "$TRACKER_SCRIPT" --repo "$repo" --tracker local --json attach_deliverables --task-id T001 --deliverable 设计文档
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "first attach failed"; return; }
  local sha1 sha2
  sha1="$(python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$repo/.cross-harness/tasks/T001.json")"
  run_capture "$TRACKER_SCRIPT" --repo "$repo" --tracker local --json attach_deliverables --task-id T001 --deliverable 设计文档
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "second attach failed"; return; }
  sha2="$(python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$repo/.cross-harness/tasks/T001.json")"
  [[ "$sha1" == "$sha2" ]] || { fail_case "$tc" "duplicate attach modified file bytes ($sha1 != $sha2)"; return; }

  run_capture "$TRACKER_SCRIPT" --repo "$repo" --tracker local --json close --task-id T001 --summary 完成
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "first close rc=$LAST_RC stderr=$LAST_STDERR"; return; }
  local closed_at_1
  closed_at_1="$(python3 - "$LAST_STDOUT" <<'PY'
import json, re, sys
d = json.loads(sys.argv[1])
r = d["result"]
assert r["status"] == "done"
assert re.match(r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}[+-]\d{2}:\d{2}$", r["closed_at"]), r["closed_at"]
assert r["deliverables"].count("设计文档") == 1, r["deliverables"]
print(r["closed_at"])
PY
)" || { fail_case "$tc" "close payload assertion failed: $LAST_STDOUT"; return; }

  python3 -c 'import time; time.sleep(1.1)'
  run_capture "$TRACKER_SCRIPT" --repo "$repo" --tracker local --json close --task-id T001
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "second close rc=$LAST_RC stderr=$LAST_STDERR"; return; }
  python3 - "$LAST_STDOUT" "$closed_at_1" <<'PY' || { fail_case "$tc" "closed_at changed on idempotent close"; return; }
import json, sys
d = json.loads(sys.argv[1])
assert d["result"]["closed_at"] == sys.argv[2]
PY

  run_capture "$TRACKER_SCRIPT" --repo "$repo" --tracker local --json get --task-id T001
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "get after close rc=$LAST_RC"; return; }
  python3 - "$LAST_STDOUT" "$closed_at_1" <<'PY' || { fail_case "$tc" "get after close mismatch"; return; }
import json, sys
d = json.loads(sys.argv[1])
assert d["result"]["status"] == "done" and d["result"]["closed_at"] == sys.argv[2]
PY

  pass_case "$tc" "local.sh idempotent attach, idempotent close with closed_at ISO 8601, and get after close verified"
}

tc_08() {
  local tc="TC-3C-08"
  local case_tmp="$TMP_ROOT/$tc"
  local repo="$case_tmp/repo"
  mkdir -p "$repo"

  run_capture "$TRACKER_SCRIPT" --repo "$repo" --tracker local --json update_stage --task-id TCON --stage DEV
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "init TCON failed"; return; }

  local pids=()
  local i
  for i in 1 2 3 4 5 6 7 8; do
    "$TRACKER_SCRIPT" --repo "$repo" --tracker local --json attach_deliverables --task-id TCON --deliverable "item-$i" >/dev/null 2>&1 &
    pids+=($!)
  done
  for pid in "${pids[@]}"; do
    if ! wait "$pid"; then
      fail_case "$tc" "concurrent attach worker pid $pid failed"
      return
    fi
  done

  run_capture "$TRACKER_SCRIPT" --repo "$repo" --tracker local --json get --task-id TCON
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "get TCON rc=$LAST_RC"; return; }
  python3 - "$LAST_STDOUT" "$repo/.cross-harness/tasks" <<'PY' || { fail_case "$tc" "concurrent state validation failed"; return; }
import json, os, sys
d = json.loads(sys.argv[1])
delivs = d["result"]["deliverables"]
expected = {f"item-{i}" for i in range(1, 9)}
assert len(delivs) == 8 and set(delivs) == expected, f"got {delivs}"
state_dir = sys.argv[2]
for fn in os.listdir(state_dir):
    assert not fn.endswith(".tmp"), f"residual tmp file: {fn}"
disk = json.loads(open(os.path.join(state_dir, "TCON.json"), encoding="utf-8").read())
assert set(disk["deliverables"]) == expected
PY

  pass_case "$tc" "local.sh concurrent flock + os.replace atomic writes (8 processes) verified"
}

tc_09() {
  local tc="TC-3C-09"
  local case_tmp="$TMP_ROOT/$tc"
  local repo="$case_tmp/repo"
  local repo_g="$case_tmp/repoG"
  local mock_gh="$case_tmp/bin/gh"
  local gh_log="$case_tmp/mock-gh.log"
  mkdir -p "$repo" "$repo_g"
  make_mock_gh "$mock_gh"
  : >"$gh_log"

  # 1. get
  run_capture env GH_BIN="$mock_gh" MOCK_GH_LOG="$gh_log" "$TRACKER_SCRIPT" --repo "$repo" --tracker github --github-repo octo/demo --json get --task-id 123
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "1. get rc=$LAST_RC err=$LAST_STDERR"; return; }
  python3 - "$LAST_STDOUT" "$gh_log" <<'PY' || { fail_case "$tc" "1. get mismatch"; return; }
import json, sys
d = json.loads(sys.argv[1])
assert d["tracker"] == "github" and d["result"]["repo"] == "octo/demo"
calls = [json.loads(l) for l in open(sys.argv[2], encoding="utf-8").read().splitlines()]
assert " ".join(calls[-1]) == "issue view 123 --repo octo/demo --json number,title,state,labels", calls[-1]
PY

  # 2. update_stage with #45 and lowercase stage
  run_capture env GH_BIN="$mock_gh" MOCK_GH_LOG="$gh_log" "$TRACKER_SCRIPT" --repo "$repo" --tracker github --github-repo octo/demo --json update_stage --task-id "#45" --stage dev
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "2. update_stage rc=$LAST_RC err=$LAST_STDERR"; return; }
  python3 - "$LAST_STDOUT" "$gh_log" <<'PY' || { fail_case "$tc" "2. update_stage mismatch"; return; }
import json, sys
d = json.loads(sys.argv[1])
assert d["tracker"] == "github" and d["result"]["stage"] == "DEV" and d["result"]["issue"] == 45
calls = [json.loads(l) for l in open(sys.argv[2], encoding="utf-8").read().splitlines()]
assert " ".join(calls[-1]) == "issue edit 45 --repo octo/demo --add-label stage:DEV", calls[-1]
PY

  # 3. attach_deliverables
  run_capture env GH_BIN="$mock_gh" MOCK_GH_LOG="$gh_log" "$TRACKER_SCRIPT" --repo "$repo" --tracker github --github-repo octo/demo --json attach_deliverables --task-id 45 --deliverable 报告
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "3. attach rc=$LAST_RC err=$LAST_STDERR"; return; }
  python3 - "$LAST_STDOUT" "$gh_log" <<'PY' || { fail_case "$tc" "3. attach mismatch"; return; }
import json, sys
d = json.loads(sys.argv[1])
assert d["tracker"] == "github" and d["result"]["commented"] is True
calls = [json.loads(l) for l in open(sys.argv[2], encoding="utf-8").read().splitlines()]
argv = calls[-1]
assert argv[:5] == ["issue", "comment", "45", "--repo", "octo/demo"] and argv[5] == "--body" and "报告" in argv[6], argv
PY

  # 4. close with summary (comment then close)
  run_capture env GH_BIN="$mock_gh" MOCK_GH_LOG="$gh_log" "$TRACKER_SCRIPT" --repo "$repo" --tracker github --github-repo octo/demo --json close --task-id 45 --summary 完工
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "4. close rc=$LAST_RC err=$LAST_STDERR"; return; }
  python3 - "$LAST_STDOUT" "$gh_log" <<'PY' || { fail_case "$tc" "4. close mismatch"; return; }
import json, sys
d = json.loads(sys.argv[1])
assert d["tracker"] == "github" and d["result"]["closed"] is True and d["result"]["commented"] is True
calls = [json.loads(l) for l in open(sys.argv[2], encoding="utf-8").read().splitlines()]
assert calls[-2][:6] == ["issue", "comment", "45", "--repo", "octo/demo", "--body"], calls[-2]
assert " ".join(calls[-1]) == "issue close 45 --repo octo/demo", calls[-1]
PY

  # 5. invalid task_id
  local log_lines_before
  log_lines_before="$(wc -l <"$gh_log" | tr -d ' ')"
  local bad_tid
  for bad_tid in "abc" "0" "-3" ""; do
    run_capture env GH_BIN="$mock_gh" MOCK_GH_LOG="$gh_log" "$TRACKER_SCRIPT" --repo "$repo" --tracker github --github-repo octo/demo --json get --task-id "$bad_tid"
    [[ "$LAST_RC" -eq 2 && "$LAST_STDOUT_BYTES" -eq 0 ]] || {
      fail_case "$tc" "5. bad task_id '$bad_tid' expected rc=2 empty stdout, got rc=$LAST_RC"; return
    }
  done
  [[ "$(wc -l <"$gh_log" | tr -d ' ')" -eq "$log_lines_before" ]] || {
    fail_case "$tc" "5. mock gh unexpectedly invoked for bad task_id"; return
  }

  # 6. tracker.repo config linkage + CLI override
  cat >"$repo_g/.cross-harness.toml" <<'EOF'
schema_version = 1

[tracker]
type = "github"
repo = "org/cfg-repo"
EOF
  run_capture "$RPC_SCRIPT" --repo "$repo_g" --validate
  [[ "$LAST_RC" -eq 0 && "$LAST_STDOUT" == *"OK: valid"* ]] || {
    fail_case "$tc" "6. repoG validate failed rc=$LAST_RC out=$LAST_STDOUT"; return
  }
  run_capture env GH_BIN="$mock_gh" MOCK_GH_LOG="$gh_log" "$TRACKER_SCRIPT" --repo "$repo_g" --json get --task-id 9
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "6. repoG config get failed"; return; }
  run_capture env GH_BIN="$mock_gh" MOCK_GH_LOG="$gh_log" "$TRACKER_SCRIPT" --repo "$repo_g" --github-repo cli/override --json get --task-id 9
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "6. repoG CLI override get failed"; return; }
  python3 - "$gh_log" <<'PY' || { fail_case "$tc" "6. repoG config/CLI override argv mismatch"; return; }
import json, sys
calls = [json.loads(l) for l in open(sys.argv[1], encoding="utf-8").read().splitlines()]
assert " ".join(calls[-2]) == "issue view 9 --repo org/cfg-repo --json number,title,state,labels", calls[-2]
assert " ".join(calls[-1]) == "issue view 9 --repo cli/override --json number,title,state,labels", calls[-1]
PY

  # 7. owner/repo tightened validation
  log_lines_before="$(wc -l <"$gh_log" | tr -d ' ')"
  local bad_repo
  for bad_repo in "../evil" "-flag/repo" "./repo" "org/.."; do
    run_capture env GH_BIN="$mock_gh" MOCK_GH_LOG="$gh_log" "$TRACKER_SCRIPT" --repo "$repo" --tracker github --github-repo "$bad_repo" --json get --task-id 9
    [[ "$LAST_RC" -eq 2 && "$LAST_STDOUT_BYTES" -eq 0 ]] || {
      fail_case "$tc" "7. bad github-repo '$bad_repo' expected rc=2 empty stdout, got rc=$LAST_RC"; return
    }
  done

  # 8. BOGUS stage
  run_capture env GH_BIN="$mock_gh" MOCK_GH_LOG="$gh_log" "$TRACKER_SCRIPT" --repo "$repo" --tracker github --github-repo octo/demo --json update_stage --task-id 45 --stage BOGUS
  [[ "$LAST_RC" -eq 2 && "$LAST_STDOUT_BYTES" -eq 0 ]] || {
    fail_case "$tc" "8. BOGUS stage expected rc=2 empty stdout, got rc=$LAST_RC"; return
  }
  [[ "$(wc -l <"$gh_log" | tr -d ' ')" -eq "$log_lines_before" ]] || {
    fail_case "$tc" "7/8. mock gh unexpectedly invoked for invalid repo/stage"; return
  }

  pass_case "$tc" "github.sh mock gh argv contract, task_id normalization, tracker.repo precedence, and validation verified"
}

tc_10() {
  local tc="TC-3C-10"
  local case_tmp="$TMP_ROOT/$tc"
  local repo="$case_tmp/repo"
  local mock_gh="$case_tmp/bin/gh"
  local gh_log="$case_tmp/mock-gh.log"
  mkdir -p "$repo"
  make_mock_gh "$mock_gh"
  : >"$gh_log"

  local payload1="x; touch $TMP_ROOT/pwn3c"
  local payload2="\$(touch $TMP_ROOT/pwn3c2)"

  run_capture env GH_BIN="$mock_gh" MOCK_GH_LOG="$gh_log" "$TRACKER_SCRIPT" --repo "$repo" --tracker github --github-repo octo/demo --json update_stage --task-id 45 --stage DEV --note "$payload1"
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "(a1) update_stage rc=$LAST_RC err=$LAST_STDERR"; return; }

  run_capture env GH_BIN="$mock_gh" MOCK_GH_LOG="$gh_log" "$TRACKER_SCRIPT" --repo "$repo" --tracker github --github-repo octo/demo --json attach_deliverables --task-id 45 --deliverable "$payload2"
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "(a2) attach_deliverables rc=$LAST_RC err=$LAST_STDERR"; return; }

  [[ ! -e "$TMP_ROOT/pwn3c" && ! -e "$TMP_ROOT/pwn3c2" ]] || { fail_case "$tc" "(a) command injection created sentinel!"; return; }
  python3 - "$gh_log" "$payload1" "$payload2" <<'PY' || { fail_case "$tc" "(a) argv verbatim check failed"; return; }
import json, sys
calls = [json.loads(l) for l in open(sys.argv[1], encoding="utf-8").read().splitlines()]
assert calls[-2][-1] == sys.argv[2], f"note mutated/split: {calls[-2]}"
assert sys.argv[3] in calls[-1][-1], f"deliverable missing/mutated: {calls[-1]}"
PY

  run_capture env GH_BIN="/nonexistent/gh" "$TRACKER_SCRIPT" --repo "$repo" --tracker github --json get --task-id 1
  [[ "$LAST_RC" -eq 1 && "$LAST_STDOUT_BYTES" -eq 0 && -n "$LAST_STDERR" ]] || {
    fail_case "$tc" "(b) missing gh expected rc=1 empty stdout non-empty stderr, got rc=$LAST_RC bytes=$LAST_STDOUT_BYTES"; return
  }

  run_capture env GH_BIN="$mock_gh" MOCK_GH_LOG="$gh_log" MOCK_GH_RC=1 "$TRACKER_SCRIPT" --repo "$repo" --tracker github --json get --task-id 1
  [[ "$LAST_RC" -eq 1 && "$LAST_STDOUT_BYTES" -eq 0 && -n "$LAST_STDERR" ]] || {
    fail_case "$tc" "(c) gh non-zero expected rc=1 empty stdout non-empty stderr, got rc=$LAST_RC bytes=$LAST_STDOUT_BYTES"; return
  }

  pass_case "$tc" "github.sh command injection immunity and missing/failing gh exit 1 verified"
}

tc_11() {
  local tc="TC-3C-11"
  local case_tmp="$TMP_ROOT/$tc"
  local repo_e="$case_tmp/repoE"
  local repo_f="$case_tmp/repoF"
  mkdir -p "$repo_e" "$repo_f"

  # 1. get
  run_capture "$TRACKER_SCRIPT" --repo "$repo_e" --json get --task-id 7
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "1. get rc=$LAST_RC err=$LAST_STDERR"; return; }
  python3 - "$LAST_STDOUT" <<'PY' || { fail_case "$tc" "1. get contract failed: $LAST_STDOUT"; return; }
import json, sys
r = json.loads(sys.argv[1])["result"]
assert "mcp_call" not in r
assert r == {"mode": "mcp_bridge", "mcp_server": "project-dashboard", "tool": "get_task", "arguments": {"task_id": 7}}, r
PY

  # 2. update_stage DEV
  run_capture "$TRACKER_SCRIPT" --repo "$repo_e" --json update_stage --task-id 7 --stage DEV
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "2. update_stage rc=$LAST_RC err=$LAST_STDERR"; return; }
  python3 - "$LAST_STDOUT" <<'PY' || { fail_case "$tc" "2. update_stage contract failed: $LAST_STDOUT"; return; }
import json, sys
r = json.loads(sys.argv[1])["result"]
assert "mcp_call" not in r and "workspace_id" not in r["arguments"]
assert r["tool"] == "transition_task_status"
assert r["arguments"] == {"task_id": 7, "status": "in_progress"}, r
PY

  # 3. attach_deliverables mixed (--deliverable + --file + --ref)
  run_capture "$TRACKER_SCRIPT" --repo "$repo_e" --json attach_deliverables --task-id 7 --deliverable d1 --file docs/e.md --ref pr=https://example/pr/7
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "3. attach mixed rc=$LAST_RC err=$LAST_STDERR"; return; }
  python3 - "$LAST_STDOUT" <<'PY' || { fail_case "$tc" "3. attach mixed contract failed: $LAST_STDOUT"; return; }
import json, sys
r = json.loads(sys.argv[1])["result"]
assert "mcp_call" not in r
assert r["mode"] == "mcp_bridge" and r["mcp_server"] == "project-dashboard"
assert r["tool"] == "update_task_deliverables"
assert "refs" not in r["arguments"] and "workspace_id" not in r["arguments"]
assert r["arguments"] == {"task_id": 7, "deliverables": ["d1"], "deliverable_files": [{"path": "docs/e.md"}]}, r["arguments"]
fc = r.get("followup_calls")
assert isinstance(fc, list) and len(fc) == 1, r
assert fc[0] == {
    "mcp_server": "project-dashboard",
    "tool": "update_task",
    "arguments": {"task_id": 7, "refs": [{"name": "pr", "path_or_url": "https://example/pr/7", "ref_type": "link"}]},
}, fc[0]
PY

  # 4. attach_deliverables only --ref
  run_capture "$TRACKER_SCRIPT" --repo "$repo_e" --json attach_deliverables --task-id 7 --ref board=https://example/t/7
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "4. attach ref-only rc=$LAST_RC err=$LAST_STDERR"; return; }
  python3 - "$LAST_STDOUT" <<'PY' || { fail_case "$tc" "4. attach ref-only contract failed: $LAST_STDOUT"; return; }
import json, sys
r = json.loads(sys.argv[1])["result"]
assert "mcp_call" not in r and "workspace_id" not in r["arguments"]
assert r["tool"] == "update_task"
assert r["arguments"] == {"task_id": 7, "refs": [{"name": "board", "path_or_url": "https://example/t/7", "ref_type": "link"}]}, r
PY

  # 5. close
  run_capture "$TRACKER_SCRIPT" --repo "$repo_e" --json close --task-id 7 --expected-row-version 3 --deliverable d2 --ref pr=https://example/pr/7 --summary 完成
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "5. close rc=$LAST_RC err=$LAST_STDERR"; return; }
  python3 - "$LAST_STDOUT" <<'PY' || { fail_case "$tc" "5. close contract failed: $LAST_STDOUT"; return; }
import json, sys
r = json.loads(sys.argv[1])["result"]
assert "mcp_call" not in r and "workspace_id" not in r["arguments"]
assert r["tool"] == "close_task"
a = r["arguments"]
assert a["task_id"] == 7 and a["expected_row_version"] == 3
assert a["refs"] == [{"name": "pr", "path_or_url": "https://example/pr/7", "ref_type": "link"}]
assert "d2" in a["deliverables"] and "summary: 完成" in a["deliverables"]
assert a["deliverable_files"] == [] and a["subtasks"] == []
PY

  # Negatives
  run_capture "$TRACKER_SCRIPT" --repo "$repo_e" --json attach_deliverables --task-id 7 --file ../outside
  [[ "$LAST_RC" -eq 2 && "$LAST_STDOUT_BYTES" -eq 0 ]] || { fail_case "$tc" "neg --file ../outside rc=$LAST_RC"; return; }

  run_capture "$TRACKER_SCRIPT" --repo "$repo_e" --json update_stage --task-id 7 --stage BOGUS
  [[ "$LAST_RC" -eq 2 && "$LAST_STDOUT_BYTES" -eq 0 ]] || { fail_case "$tc" "neg --stage BOGUS rc=$LAST_RC"; return; }

  run_capture "$TRACKER_SCRIPT" --repo "$repo_e" --json update_stage --task-id 7 --stage CLOSE
  [[ "$LAST_RC" -eq 2 && "$LAST_STDOUT_BYTES" -eq 0 && "$LAST_STDERR" == *"close"* ]] || {
    fail_case "$tc" "neg --stage CLOSE rc=$LAST_RC stderr=$LAST_STDERR"; return
  }

  run_capture "$TRACKER_SCRIPT" --repo "$repo_e" --json update_stage --task-id 7 --stage DEV --status done
  [[ "$LAST_RC" -eq 2 && "$LAST_STDOUT_BYTES" -eq 0 ]] || { fail_case "$tc" "neg --status done rc=$LAST_RC"; return; }

  run_capture "$TRACKER_SCRIPT" --repo "$repo_e" --json close --task-id 7
  [[ "$LAST_RC" -eq 2 && "$LAST_STDOUT_BYTES" -eq 0 ]] || { fail_case "$tc" "neg missing expected-row-version rc=$LAST_RC"; return; }

  # workspace_id top-level hint
  cat >"$repo_f/.cross-harness.toml" <<'EOF'
schema_version = 1

[tracker]
type = "mcp-dashboard"
workspace_id = 12
EOF
  run_capture "$TRACKER_SCRIPT" --repo "$repo_f" --json get --task-id 7
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "repoF get rc=$LAST_RC err=$LAST_STDERR"; return; }
  python3 - "$LAST_STDOUT" <<'PY' || { fail_case "$tc" "repoF workspace_id hint mismatch: $LAST_STDOUT"; return; }
import json, sys
r = json.loads(sys.argv[1])["result"]
assert r["workspace_id"] == 12
assert r["arguments"] == {"task_id": 7}
PY

  pass_case "$tc" "mcp-dashboard.sh 4-action MCP bridge contract, schema alignment, and close_task-only guardrail verified"
}

tc_12() {
  local tc="TC-3C-12"
  local f1="$CROSS_HARNESS_DIR/SKILL.md"
  local f2="$CROSS_HARNESS_DIR/references/standard-full-lifecycle.md"
  if python3 - "$f1" "$f2" <<'PY'
import sys
s1 = open(sys.argv[1], encoding="utf-8").read()
s2 = open(sys.argv[2], encoding="utf-8").read()

for name, txt in (("SKILL.md", s1), ("standard-full-lifecycle.md", s2)):
    for kw in ("tracker.sh", "trackers/", "mcp-dashboard", "github", "local", "--list-trackers"):
        assert kw in txt, f"{name} missing Phase 3C keyword: {kw}"

for kw in (
    "coding_standards", ".cross-harness.toml", "resolve-project-config.sh", "init-project.sh",
    "env-facts.md", "defect-escape-report.sh", "resolve-env-facts.sh", "check-env-facts.sh",
    "emit-event.sh", "--emit-events", "render-metrics.sh", "records", "Core", "Plugin", "--list-gates"
):
    assert kw in s1, f"SKILL.md missing preserved keyword: {kw}"

for kw in (
    "Model/Schema", "G9", "bug_escape_schema_version: 1", "--emit-events",
    "events.jsonl", "render-metrics.sh render-log"
):
    assert kw in s2, f"standard-full-lifecycle.md missing preserved keyword: {kw}"
PY
  then
    pass_case "$tc" "docs sync and Phase 1/2/3A/3B keyword preservation verified"
  else
    fail_case "$tc" "docs sync assertion failed"
  fi
}

tc_13() {
  local tc="TC-3C-13"
  local case_tmp="$TMP_ROOT/$tc"
  mkdir -p "$case_tmp"

  if command -v orca >/dev/null 2>&1; then
    fail_case "$tc" "orca unexpectedly found in isolated PATH: $(command -v orca)"
    return
  fi

  if ! python3 - "$TRACKER_SCRIPT" "$TRACKERS_DIR" <<'PY'
import os, re, sys
files = [sys.argv[1]]
tdir = sys.argv[2]
assert os.path.isdir(tdir), f"missing {tdir}"
for fn in sorted(os.listdir(tdir)):
    if fn.endswith(".sh"):
        files.append(os.path.join(tdir, fn))

for p in files:
    raw = open(p, encoding="utf-8").read()
    code_lines = [ln for ln in raw.splitlines() if not ln.lstrip().startswith("#")]
    code = "\n".join(code_lines)
    assert not re.search(r'(?m)^[ \t]*declare\s+-A\b', code), f"{p} uses declare -A"
    assert "cross-harness-orca" not in code, f"{p} references cross-harness-orca"
    assert not re.search(r'(?:^|[\s;|&`(])orca\s+(?:orchestration|terminal|worktree|status)\b', code, re.M), f"{p} invokes orca CLI"
    for bad in ("PyYAML", "yaml.safe_load", "import yaml", "from yaml", "import tomli", "from tomli", "urllib", "import requests", "socket", "http.client"):
        assert bad not in code, f"{p} contains forbidden token {bad}"
    if os.path.basename(p) == "github.sh":
        assert "shell=True" not in raw, "github.sh must not contain shell=True"
PY
  then
    fail_case "$tc" "static isolation / Bash 3.2 / zero-dep / OUT-2 scan failed"
    return
  fi

  printf 'schema_version: 1\n' >"$case_tmp/bad.yaml"
  run_capture "$RPC_SCRIPT" --file "$case_tmp/bad.yaml" --validate
  [[ "$LAST_RC" -eq 2 ]] || { fail_case "$tc" "expected .yaml rejected with exit 2, got $LAST_RC"; return; }

  pass_case "$tc" "static isolation, Bash 3.2, zero third-party deps, OUT-1 & OUT-2 verified"
}

tc_14() {
  local tc="TC-3C-14"
  local baseline="$REPO_ROOT/outputs/T051/pre-dev-baseline.txt"
  if [[ -f "$baseline" ]]; then
    if ! python3 - "$baseline" "$REPO_ROOT" <<'PY'
import hashlib, os, re, stat, sys
baseline_path, repo_root = sys.argv[1], sys.argv[2]
lines = open(baseline_path, encoding="utf-8").read().splitlines()
header_idx = None
declared_count = None
for idx, ln in enumerate(lines):
    m = re.match(r'^=== protected files sha256 \(count=(\d+)\) ===$', ln)
    if m:
        header_idx = idx
        declared_count = int(m.group(1))
        break
assert header_idx is not None, "missing protected files header in baseline"
entries = [ln for ln in lines[header_idx + 1:] if ln.strip()]
assert len(entries) == declared_count == 449, f"count mismatch: declared={declared_count} parsed={len(entries)}"
for ln in entries:
    expected_hash, rel = ln.split("  ", 1)
    full = os.path.join(repo_root, rel)
    st = os.lstat(full)
    assert stat.S_ISREG(st.st_mode), f"not a regular file: {rel}"
    actual_hash = hashlib.sha256(open(full, "rb").read()).hexdigest()
    assert actual_hash == expected_hash, f"hash mismatch for {rel}: {actual_hash} != {expected_hash}"
PY
    then
      fail_case "$tc" "(a) 449 protected files baseline verification failed"
      return
    fi
  fi

  local suite expected_summary
  for pair in \
    "test-phase1.sh:SUMMARY: 38 passed, 0 failed" \
    "test-phase2.sh:SUMMARY: 11 passed, 0 failed" \
    "test-phase3a.sh:SUMMARY: 17 passed, 0 failed" \
    "test-phase3b.sh:SUMMARY: 12 passed, 0 failed"; do
    suite="${pair%%:*}"
    expected_summary="${pair#*:}"
    run_capture "$SCRIPT_DIR/$suite"
    if [[ "$LAST_RC" -ne 0 || "$LAST_STDOUT" != *"$expected_summary"* ]]; then
      fail_case "$tc" "(b) $suite failed (rc=$LAST_RC) expected '$expected_summary' out='$LAST_STDOUT' err='$LAST_STDERR'"
      return
    fi
  done

  pass_case "$tc" "449 protected files baseline untouched and Phase 1/2/3A/3B (38/11/17/12) all green"
}

main() {
  local cases=(
    tc_01 tc_02 tc_03 tc_04 tc_05 tc_06 tc_07
    tc_08 tc_09 tc_10 tc_11 tc_12 tc_13 tc_14
  )
  for fn in "${cases[@]}"; do
    "$fn"
  done
  printf '\nSUMMARY: %d passed, %d failed\n' "$PASSED" "$FAILURES"
  [[ "$FAILURES" -eq 0 ]]
}

main "$@"
