#!/usr/bin/env bash
# Regression tests for cross-harness-orca helper scripts. Run directly: scripts/test-scripts.sh
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# Ambient model settings can leak in from the host's Claude/Codex settings.
# Each case must provide its own CROSS_HARNESS_* and ORCA_* values explicitly.
while IFS= read -r ambient_var; do
  [[ -z "$ambient_var" ]] || unset "$ambient_var"
done < <(env | awk -F= '/^(CROSS_HARNESS_|ORCA_SCOPE_FILE=|ORCA_WORKER_NO_COMMIT=|ORCA_CROSS_HARNESS_WORKER=|ORCA_AGY_POLICY_FILE=|ORCA_WORKER_GUARD_ID=|ORCA_AUTO_CLOSE_ON_DONE=)/ {print $1}')

export HOME="$TMP/home"
export CROSS_HARNESS_CONFIG_REPO_ROOT="$TMP/config-root"
export ORCA_WORKER_GUARD_DIR="$TMP/worker-guard"
mkdir -p "$HOME" "$CROSS_HARNESS_CONFIG_REPO_ROOT" "$ORCA_WORKER_GUARD_DIR"

# All real entrypoints use the same local registration fixtures in this offline suite.
export CROSS_HARNESS_REQUIREMENT_ID=R1 CROSS_HARNESS_TASK_ID=T1
mkdir -p "$TMP/board/.cross-harness/tasks"
echo '{"schema_version":1,"tracker":{"type":"local"}}' >"$TMP/board/.cross-harness.json"
for key in T1 T_CW T_DT; do
  printf '{"task_id":"%s","status":"in_progress","title":"orca","requirement_id":"R1","dependencies":[],"acceptance":"verify dispatch"}' "$key" >"$TMP/board/.cross-harness/tasks/$key.json"
done
cd "$TMP/board"

FAILURES=0
LAST_OUTPUT=""

fail() {
  echo "FAIL: $*" >&2
  FAILURES=$((FAILURES + 1))
}

assert_contains() {
  local haystack="$1" needle="$2" label="$3"
  if [[ "$haystack" != *"$needle"* ]]; then
    fail "$label (missing: $needle)"
  fi
}

assert_not_contains() {
  local haystack="$1" needle="$2" label="$3"
  if [[ "$haystack" == *"$needle"* ]]; then
    fail "$label (unexpected: $needle)"
  fi
}

test_hermetic_model_environment() {
  if env | grep -Eq '^CROSS_HARNESS_[A-Z][A-Z0-9]*_(MODEL|FALLBACK_MODEL|ESCALATION_MODEL|EFFORT|ESCALATION_EFFORT)_|^CROSS_HARNESS_(PROVIDER|FAMILY)_'; then
    fail "ambient CROSS_HARNESS_* model settings leaked into the hermetic test environment"
  fi
}

run_expect_status() {
  local expected="$1"
  shift
  local rc
  set +e
  LAST_OUTPUT="$("$@" 2>&1)"
  rc=$?
  set -e
  if [[ "$rc" -ne "$expected" ]]; then
    fail "expected exit $expected, got $rc: $*"
  fi
}

write_g8_task() {
  local task_dir="$1"
  local version="${2:-2}"
  mkdir -p "$task_dir"
  cat >"$task_dir/task_plan.md" <<EOF
workflow_tier: STANDARD
acceptance_flow_version: $version
current_stage: CLOSE
EOF
}

write_g8_cases() {
  local task_dir="$1"
  cat >"$task_dir/04-测试用例.md" <<'EOF'
## 1. 验收用例

| 用例ID | 前置条件 | 操作步骤 | 预期结果 | 执行落点 | 证据要求 |
|---|---|---|---|---|---|
| TC-001 | ready | open | visible | Playwright | screenshot |

## 2. 执行记录

| 用例ID | 执行轮次 | 结果 | 证据位置 | Bug ID | 用户裁决 / 备注 |
|---|---|---|---|---|---|
EOF
}

append_g8_result() {
  local task_dir="$1"
  local case_id="$2"
  local round="$3"
  local result="$4"
  local bug="${5:--}"
  local note="${6:--}"
  printf '| %s | %s | %s | artifacts/%s-%s.log | %s | %s |\n' \
    "$case_id" "$round" "$result" "$case_id" "$round" "$bug" "$note" \
    >>"$task_dir/04-测试用例.md"
}

write_evidence_manifest() {
  local evidence_dir="$1"
  local runner="$2"
  local script="$3"
  local command="$4"
  local exit_code="$5"
  local artifact="$6"
  cat >"$evidence_dir/evidence.json" <<EOF
{
  "runner": "$runner",
  "script": "$script",
  "command": "$command",
  "exit_code": $exit_code,
  "artifacts": ["$artifact"]
}
EOF
}

mkdir -p "$TMP/bin"
cat >"$TMP/bin/orca" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail

if [[ "${1:-}" == "orchestration" && "${2:-}" == "check" ]]; then
  printf 'check %s\n' "$*" >>"${MOCK_ORCA_LOG:-/dev/null}"
  if [[ "${3:-}" == "--wait" ]]; then
    printf '%s\n' "${MOCK_CHECK_JSON:-}"
    exit 0
  fi
  if [[ "${3:-}" == "--ack" ]]; then
    exit 0
  fi
  if [[ " $* " == *" --peek "* ]]; then
    if [[ -n "${MOCK_TERMINAL_SEND_MARKER:-}" && -f "${MOCK_TERMINAL_SEND_MARKER}" && -n "${MOCK_PEEK_AFTER_MARKER_JSON:-}" ]]; then
      printf '%s\n' "${MOCK_PEEK_AFTER_MARKER_JSON}"
    elif [[ -n "${MOCK_PEEK_JSON:-}" ]]; then
      printf '%s\n' "${MOCK_PEEK_JSON}"
    elif [[ -n "${MOCK_CHECK_JSON:-}" ]]; then
      printf '%s\n' "${MOCK_CHECK_JSON}"
    else
      printf '%s\n' '{"ok":true,"result":{"messages":[]}}'
    fi
    exit 0
  fi
  if [[ " $* " == *" --all "* ]]; then
    if [[ -n "${MOCK_CHECK_ALL_JSON:-}" ]]; then
      printf '%s\n' "${MOCK_CHECK_ALL_JSON}"
    else
      printf '%s\n' '{"ok":true,"result":{"messages":[]}}'
    fi
    exit 0
  fi
fi

if [[ "${1:-}" == "orchestration" && "${2:-}" == "inbox" ]]; then
  printf 'inbox %s\n' "$*" >>"${MOCK_ORCA_LOG:-/dev/null}"
  if [[ -n "${MOCK_INBOX_JSON:-}" ]]; then
    printf '%s\n' "${MOCK_INBOX_JSON}"
  else
    printf '%s\n' '{"ok":true,"result":{"messages":[]}}'
  fi
  exit 0
fi

if [[ "${1:-}" == "orchestration" && "${2:-}" == "send" ]]; then
  printf 'send %s\n' "$*" >>"${MOCK_ORCA_LOG:-/dev/null}"
  printf '%s\n' '{"ok":true}'
  exit 0
fi

if [[ "${1:-}" == "orchestration" && "${2:-}" == "dispatch" ]]; then
  printf 'dispatch %s\n' "$*" >>"${MOCK_ORCA_LOG:-/dev/null}"
  if [[ -n "${MOCK_DISPATCH_JSON:-}" ]]; then
    printf '%s\n' "${MOCK_DISPATCH_JSON}"
  fi
  exit 0
fi

if [[ "${1:-}" == "orchestration" && "${2:-}" == "task-list" ]]; then
  if [[ -n "${MOCK_TASK_LIST_JSON:-}" ]]; then
    printf '%s\n' "${MOCK_TASK_LIST_JSON}"
  else
    printf '%s\n' '{"ok":true,"result":{"tasks":[]}}'
  fi
  exit "${MOCK_TASK_LIST_EXIT:-0}"
fi

if [[ "${1:-}" == "orchestration" && "${2:-}" == "task-create" ]]; then
  printf 'task-create %s\n' "$*" >>"${MOCK_ORCA_LOG:-/dev/null}"
  printf '{"ok":true,"result":{"task":{"id":"task_created"}}}\n'
  exit 0
fi

if [[ "${1:-}" == "terminal" && "${2:-}" == "send" ]]; then
  printf 'terminal %s\n' "$*" >>"${MOCK_ORCA_LOG:-/dev/null}"
  [[ -n "${MOCK_TERMINAL_SEND_MARKER:-}" ]] && touch "${MOCK_TERMINAL_SEND_MARKER}"
  printf '{"ok":true}\n'
  exit 0
fi

if [[ "${1:-}" == "terminal" && "${2:-}" == "close" ]]; then
  printf 'terminal %s\n' "$*" >>"${MOCK_ORCA_LOG:-/dev/null}"
  printf '{"ok":true,"closed":true}\n'
  exit 0
fi

if [[ "${1:-}" == "orchestration" && "${2:-}" == "worker-show" ]]; then
  printf '%s\n' '{"result":{"worker":{"agent_terminal_handle":"term_test"}}}'
  exit 0
fi

if [[ "${1:-}" == "orchestration" && "${2:-}" == "worker-read" ]]; then
  printf '%s\n' "${MOCK_WORKER_OUTPUT:-Working}"
  exit 0
fi

if [[ "${1:-}" == "terminal" && "${2:-}" == "read" ]]; then
  printf '%s\n' "${MOCK_TERMINAL_READ:-}"
  exit 0
fi

if [[ "${1:-}" == "terminal" && "${2:-}" == "create" ]]; then
  printf 'terminal %s\n' "$*" >>"${MOCK_ORCA_LOG:-/dev/null}"
  if [[ -n "${MOCK_TERMINAL_CREATE_JSON:-}" ]]; then
    printf '%s\n' "${MOCK_TERMINAL_CREATE_JSON}"
  else
    printf '%s\n' '{"ok":true,"result":{"terminal":{"handle":"term_mock_1","worktreeId":"wt_mock_1","title":"mock"}}}'
  fi
  exit 0
fi

if [[ "${1:-}" == "terminal" && "${2:-}" == "wait" ]]; then
  printf 'terminal %s\n' "$*" >>"${MOCK_ORCA_LOG:-/dev/null}"
  if [[ -n "${MOCK_TERMINAL_SEND_MARKER:-}" && -f "${MOCK_TERMINAL_SEND_MARKER}" && -n "${MOCK_TERMINAL_WAIT_AFTER_SEND_JSON:-}" ]]; then
    printf '%s\n' "${MOCK_TERMINAL_WAIT_AFTER_SEND_JSON}"
  elif [[ -n "${MOCK_TERMINAL_WAIT_JSON:-}" ]]; then
    printf '%s\n' "${MOCK_TERMINAL_WAIT_JSON}"
  else
    printf '%s\n' '{"ok":true,"result":{"wait":{"satisfied":true}}}'
  fi
  exit 0
fi

if [[ "${1:-}" == "worktree" && "${2:-}" == "rm" ]]; then
  command_args="$*"
  shift 2
  selector=""
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --worktree) selector="${2:-}"; shift 2 ;;
      *) shift ;;
    esac
  done
  printf '%s\n' "$command_args" >>"${MOCK_ORCA_LOG:-/dev/null}"
  if [[ "${MOCK_ORCA_DELETE_WORKTREE:-0}" == "1" ]]; then
    worktree_path="${selector#path:}"
    branch_name="$(git -C "$worktree_path" symbolic-ref --quiet --short HEAD || true)"
    git -C "${MOCK_ORCA_REPO:?}" worktree remove --force "$worktree_path"
    if [[ -n "$branch_name" ]]; then
      git -C "$MOCK_ORCA_REPO" branch -D "$branch_name" >/dev/null
    fi
  fi
  printf '%s\n' '{"ok":true,"result":{"removed":true}}'
  exit "${MOCK_ORCA_RM_EXIT:-0}"
fi

exit 0
MOCK
chmod +x "$TMP/bin/orca"

cat >"$TMP/bin/codex" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
if [[ "${1:-}" == "debug" && "${2:-}" == "models" ]]; then
  cat <<'JSON'
{"models":[{"slug":"test-codex-model"},{"slug":"file-codex-model"},{"slug":"repo-codex-model"},{"slug":"home-codex-model"},{"slug":"env-codex-model"},{"slug":"cli-codex-model"},{"slug":"primary-codex-model"},{"slug":"fallback-codex-model"}]}
JSON
  exit 0
fi
exit 1
MOCK
chmod +x "$TMP/bin/codex"

cat >"$TMP/bin/claude" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
model=""
while [[ $# -gt 0 ]]; do
  if [[ "$1" == "--model" ]]; then model="${2:-}"; shift 2; continue; fi
  shift
done
case "$model" in
  test-claude-model|file-claude-model|repo-claude-model|home-claude-model|env-claude-model|cli-claude-model|primary-claude-model|fallback-claude-model)
    exit 0
    ;;
  *)
    echo "unrecognized model: $model" >&2
    exit 1
    ;;
esac
MOCK
chmod +x "$TMP/bin/claude"
export PATH="$TMP/bin:$PATH"

test_await_worker_exact_match() {
  local json='{"ok":true,"result":{"messages":[{"type":"worker_done","subject":"wrong-ten","body":"","payload":"{\"taskId\":\"task_10\"}"},{"type":"worker_done","subject":"right-one","body":"","payload":"{\"taskId\":\"task_1\"}"}],"deliveryId":"batch-1"}}'

  run_expect_status 0 env MOCK_CHECK_JSON="$json" PATH="$TMP/bin:$PATH" \
    "$ROOT/await-worker.sh" --timeout-ms 1 --match-taskid task_1
  assert_contains "$LAST_OUTPUT" "SUBJECT: right-one" "await-worker selects exact taskId"
  assert_not_contains "$LAST_OUTPUT" "SUBJECT: wrong-ten" "await-worker rejects taskId prefix"

  run_expect_status 2 env MOCK_CHECK_JSON="$json" PATH="$TMP/bin:$PATH" \
    "$ROOT/await-worker.sh" --timeout-ms 1 --match-taskid task_2
}

test_startup_gate_exit_codes() {
  run_expect_status 2 env MOCK_WORKER_OUTPUT="Ask Codex to do anything" PATH="$TMP/bin:$PATH" \
    "$ROOT/unstick-worker.sh" dispatch-test
  assert_contains "$LAST_OUTPUT" "no spec file" "unstick-worker rejects idle without spec"

  run_expect_status 0 env MOCK_WORKER_OUTPUT="Working" PATH="$TMP/bin:$PATH" \
    "$ROOT/unstick-worker.sh" dispatch-test
  assert_contains "$LAST_OUTPUT" "STATE: working" "unstick-worker accepts confirmed Working state"
}

test_dispatch_watch_propagates_startup_failure() {
  local watch_dir="$TMP/watch"
  mkdir -p "$watch_dir"
  cp "$ROOT/dispatch-watch.sh" "$watch_dir/dispatch-watch.sh"
  cat >"$watch_dir/unstick-worker.sh" <<'MOCK'
#!/usr/bin/env bash
exit 2
MOCK
  chmod +x "$watch_dir/unstick-worker.sh"

  run_expect_status 3 env PATH="$TMP/bin:$PATH" \
    "$watch_dir/dispatch-watch.sh" dispatch-test task_1 spec.txt
  assert_contains "$LAST_OUTPUT" "startup gate failed" "dispatch-watch does not swallow startup failure"
}

new_cleanup_repo() {
  local repo="$1"
  mkdir -p "$repo"
  git init -q "$repo"
  git -C "$repo" config user.email "cleanup-test@example.com"
  git -C "$repo" config user.name "Cleanup Test"
  printf 'base\n' >"$repo/base.txt"
  git -C "$repo" add base.txt
  git -C "$repo" commit -q -m "base"
  git -C "$repo" branch -M main
}

new_cleanup_worktree() {
  local repo="$1"
  local worktree="$2"
  git -C "$repo" worktree add -q -b worker "$worktree" main
}

test_cleanup_worker_merged_harvests_outputs_and_preserves_branch() {
  local root="$TMP/cleanup-merged"
  local repo="$root/repo"
  local worktree="$root/worker"
  local destination="$root/archive"
  local log="$root/orca.log"
  local head_sha

  new_cleanup_repo "$repo"
  new_cleanup_worktree "$repo" "$worktree"
  head_sha="$(git -C "$worktree" rev-parse HEAD)"
  mkdir -p "$worktree/outputs/evidence" "$destination/evidence"
  printf 'same report\n' >"$worktree/outputs/evidence/report.txt"
  printf 'same report\n' >"$destination/evidence/report.txt"
  printf 'fresh evidence\n' >"$worktree/outputs/evidence/fresh.txt"

  run_expect_status 1 env PATH="$TMP/bin:$PATH" MOCK_ORCA_LOG="$log" \
    "$ROOT/cleanup-worker.sh" --worktree "$worktree" --merged-into main
  assert_contains "$LAST_OUTPUT" "pass --reports-dest before cleanup" \
    "cleanup requires reports to be harvested before deleting outputs"
  [[ -d "$worktree" ]] || fail "worktree was removed before its reports were harvested"

  run_expect_status 0 env PATH="$TMP/bin:$PATH" \
    MOCK_ORCA_LOG="$log" MOCK_ORCA_REPO="$repo" MOCK_ORCA_DELETE_WORKTREE=1 \
    "$ROOT/cleanup-worker.sh" --worktree "$worktree" --merged-into main \
    --reports-dest "$destination"

  assert_contains "$LAST_OUTPUT" "SKIP identical report: evidence/report.txt" \
    "cleanup does not overwrite an identical report"
  assert_contains "$LAST_OUTPUT" "COPIED report: evidence/fresh.txt" \
    "cleanup copies new output files"
  assert_contains "$LAST_OUTPUT" "DELETE: worker worktree removed" \
    "cleanup reports the deletion reason"
  [[ "$(cat "$destination/evidence/report.txt")" == "same report" ]] ||
    fail "cleanup overwrote an existing report"
  [[ "$(cat "$destination/evidence/fresh.txt")" == "fresh evidence" ]] ||
    fail "cleanup did not copy fresh evidence"
  [[ ! -e "$worktree" ]] || fail "merged clean worktree was not removed"
  [[ "$(git -C "$repo" rev-parse refs/heads/worker)" == "$head_sha" ]] ||
    fail "cleanup did not preserve the worker branch"
  assert_contains "$(cat "$log")" "cleanup-merged/worker" \
    "cleanup calls orca worktree rm"
  assert_contains "$(cat "$log")" "--force" \
    "cleanup force-removes a worktree after harvesting untracked outputs"
}

test_cleanup_worker_keeps_differing_report_collision() {
  local root="$TMP/cleanup-collision"
  local repo="$root/repo"
  local worktree="$root/worker"
  local destination="$root/archive"
  local log="$root/orca.log"

  new_cleanup_repo "$repo"
  new_cleanup_worktree "$repo" "$worktree"
  mkdir -p "$worktree/outputs" "$destination"
  printf 'new report\n' >"$worktree/outputs/report.txt"
  printf 'existing report\n' >"$destination/report.txt"

  run_expect_status 1 env PATH="$TMP/bin:$PATH" MOCK_ORCA_LOG="$log" \
    "$ROOT/cleanup-worker.sh" --worktree "$worktree" --merged-into main \
    --reports-dest "$destination"

  assert_contains "$LAST_OUTPUT" "report collision at report.txt; existing file differs" \
    "cleanup blocks a differing report collision"
  [[ "$(cat "$destination/report.txt")" == "existing report" ]] ||
    fail "cleanup overwrote a differing report"
  [[ -d "$worktree" ]] || fail "worktree was removed after a report collision"
  [[ ! -e "$log" ]] || fail "report collision reached orca worktree rm"
}

test_cleanup_worker_keeps_dirty_worktree() {
  local root="$TMP/cleanup-dirty"
  local repo="$root/repo"
  local worktree="$root/worker"
  local log="$root/orca.log"

  new_cleanup_repo "$repo"
  new_cleanup_worktree "$repo" "$worktree"
  printf 'dirty\n' >>"$worktree/base.txt"

  run_expect_status 1 env PATH="$TMP/bin:$PATH" MOCK_ORCA_LOG="$log" \
    "$ROOT/cleanup-worker.sh" --worktree "$worktree" --merged-into main

  assert_contains "$LAST_OUTPUT" "tracked worktree files have unstaged changes" \
    "dirty worktree reports the tracked-file reason"
  [[ -d "$worktree" ]] || fail "dirty worktree was removed"
  [[ ! -e "$log" ]] || fail "dirty worktree reached orca worktree rm"
}

test_cleanup_worker_keeps_unmerged_commits() {
  local root="$TMP/cleanup-unmerged"
  local repo="$root/repo"
  local worktree="$root/worker"
  local destination="$root/archive"
  local log="$root/orca.log"

  new_cleanup_repo "$repo"
  new_cleanup_worktree "$repo" "$worktree"
  printf 'worker change\n' >>"$worktree/base.txt"
  git -C "$worktree" add base.txt
  git -C "$worktree" commit -q -m "unmerged worker change"
  mkdir -p "$worktree/outputs"
  printf 'diagnosis\n' >"$worktree/outputs/report.txt"

  run_expect_status 1 env PATH="$TMP/bin:$PATH" MOCK_ORCA_LOG="$log" \
    "$ROOT/cleanup-worker.sh" --worktree "$worktree" --merged-into main \
    --reports-dest "$destination"

  assert_contains "$LAST_OUTPUT" "is not merged into main" \
    "unmerged worker commit reports the merge reason"
  [[ -d "$worktree" ]] || fail "worktree with unmerged commits was removed"
  [[ ! -e "$log" ]] || fail "unmerged worktree reached orca worktree rm"

  run_expect_status 1 env PATH="$TMP/bin:$PATH" MOCK_ORCA_LOG="$log" \
    "$ROOT/cleanup-worker.sh" --worktree "$worktree" --merged-into main \
    --reports-dest "$destination" --allow-no-code
  assert_contains "$LAST_OUTPUT" "--allow-no-code does not bypass unmerged commits" \
    "allow-no-code does not bypass unmerged commits"
}

test_cleanup_worker_rejects_self_as_merged_target() {
  local root="$TMP/cleanup-self-target"
  local repo="$root/repo"
  local worktree="$root/worker"
  local log="$root/orca.log"

  new_cleanup_repo "$repo"
  new_cleanup_worktree "$repo" "$worktree"

  run_expect_status 1 env PATH="$TMP/bin:$PATH" MOCK_ORCA_LOG="$log" \
    "$ROOT/cleanup-worker.sh" --worktree "$worktree" --merged-into HEAD
  assert_contains "$LAST_OUTPUT" "--merged-into must name a target ref" \
    "cleanup rejects HEAD as the merged target"

  run_expect_status 1 env PATH="$TMP/bin:$PATH" MOCK_ORCA_LOG="$log" \
    "$ROOT/cleanup-worker.sh" --worktree "$worktree" --merged-into worker
  assert_contains "$LAST_OUTPUT" "must not be the worker's current branch" \
    "cleanup rejects the worker branch as its own merged target"

  [[ -d "$worktree" ]] || fail "self-target check removed the worktree"
  [[ ! -e "$log" ]] || fail "self-target check reached orca worktree rm"
}

test_cleanup_worker_keeps_untracked_files_outside_outputs() {
  local root="$TMP/cleanup-untracked"
  local repo="$root/repo"
  local worktree="$root/worker"
  local destination="$root/archive"
  local log="$root/orca.log"

  new_cleanup_repo "$repo"
  new_cleanup_worktree "$repo" "$worktree"
  printf 'do not delete\n' >"$worktree/scratch.txt"
  mkdir -p "$worktree/outputs"
  printf 'report\n' >"$worktree/outputs/report.txt"

  run_expect_status 1 env PATH="$TMP/bin:$PATH" MOCK_ORCA_LOG="$log" \
    "$ROOT/cleanup-worker.sh" --worktree "$worktree" --merged-into main \
    --reports-dest "$destination"

  assert_contains "$LAST_OUTPUT" "untracked file is outside outputs/: scratch.txt" \
    "cleanup blocks untracked files outside outputs"
  [[ -d "$worktree" ]] || fail "worktree with non-output untracked files was removed"
  [[ ! -e "$log" ]] || fail "worktree with non-output untracked files reached orca worktree rm"
}

test_cleanup_worker_keeps_ignored_files_outside_outputs() {
  local root="$TMP/cleanup-ignored"
  local repo="$root/repo"
  local worktree="$root/worker"
  local destination="$root/archive"
  local log="$root/orca.log"

  new_cleanup_repo "$repo"
  printf 'scratch.env\n' >"$repo/.gitignore"
  git -C "$repo" add .gitignore
  git -C "$repo" commit -q -m "ignore scratch data"
  new_cleanup_worktree "$repo" "$worktree"
  printf 'secret\n' >"$worktree/scratch.env"

  run_expect_status 1 env PATH="$TMP/bin:$PATH" MOCK_ORCA_LOG="$log" \
    "$ROOT/cleanup-worker.sh" --worktree "$worktree" --merged-into main \
    --reports-dest "$destination"

  assert_contains "$LAST_OUTPUT" "ignored file is outside outputs/: scratch.env" \
    "cleanup blocks ignored files outside outputs"
  [[ -d "$worktree" ]] || fail "worktree with ignored non-output files was removed"
  [[ ! -e "$log" ]] || fail "worktree with ignored non-output files reached orca worktree rm"
}

test_cleanup_worker_allows_report_only_diagnosis() {
  local root="$TMP/cleanup-no-code"
  local repo="$root/repo"
  local worktree="$root/worker"
  local destination="$root/archive"
  local log="$root/orca.log"
  local head_sha

  new_cleanup_repo "$repo"
  new_cleanup_worktree "$repo" "$worktree"
  head_sha="$(git -C "$worktree" rev-parse HEAD)"
  mkdir -p "$worktree/outputs"
  printf 'root cause\n' >"$worktree/outputs/diagnosis.md"

  run_expect_status 0 env PATH="$TMP/bin:$PATH" \
    MOCK_ORCA_LOG="$log" MOCK_ORCA_REPO="$repo" MOCK_ORCA_DELETE_WORKTREE=1 \
    "$ROOT/cleanup-worker.sh" --worktree "$worktree" --merged-into main \
    --reports-dest "$destination" --allow-no-code

  assert_contains "$LAST_OUTPUT" "mode=no-code" \
    "cleanup records the explicit no-code mode"
  [[ "$(cat "$destination/diagnosis.md")" == "root cause" ]] ||
    fail "report-only diagnosis output was not harvested"
  [[ ! -e "$worktree" ]] || fail "report-only diagnosis worktree was not removed"
  [[ "$(git -C "$repo" rev-parse refs/heads/worker)" == "$head_sha" ]] ||
    fail "report-only diagnosis cleanup did not preserve the worker branch"
}

test_cleanup_worker_restores_branch_after_orca_failure() {
  local root="$TMP/cleanup-rm-failure"
  local repo="$root/repo"
  local worktree="$root/worker"
  local destination="$root/archive"
  local log="$root/orca.log"
  local head_sha

  new_cleanup_repo "$repo"
  new_cleanup_worktree "$repo" "$worktree"
  head_sha="$(git -C "$worktree" rev-parse HEAD)"
  mkdir -p "$worktree/outputs"
  printf 'diagnosis\n' >"$worktree/outputs/report.txt"

  run_expect_status 1 env PATH="$TMP/bin:$PATH" \
    MOCK_ORCA_LOG="$log" MOCK_ORCA_REPO="$repo" MOCK_ORCA_DELETE_WORKTREE=1 \
    MOCK_ORCA_RM_EXIT=1 \
    "$ROOT/cleanup-worker.sh" --worktree "$worktree" --merged-into main \
    --reports-dest "$destination" --allow-no-code

  assert_contains "$LAST_OUTPUT" "orca worktree rm failed" \
    "cleanup propagates an orca worktree rm failure"
  [[ ! -e "$worktree" ]] || fail "test mock did not simulate partial worktree removal"
  [[ "$(git -C "$repo" rev-parse refs/heads/worker)" == "$head_sha" ]] ||
    fail "cleanup did not restore the branch after orca failure"
}

test_validate_stage_model_pair() {
  local task_dir="$TMP/task-stage"
  local config="$TMP/stage-model.env"
  mkdir -p "$task_dir"
  cat >"$task_dir/task_plan.md" <<'EOF'
workspace_id: ws-test
task_id: T1
current_stage: REVIEW
current_step: REVIEW.1
steps:
  REVIEW.1: { status: completed, artifacts: [], verification: null, notes: [] }
EOF
  cat >"$task_dir/06-过程记录.md" <<'EOF'
- 第1轮 | 设计评审 | 评审人 Codex/test-reviewer-model | 作者 Claude/test-author-model | PASS | accepted
EOF

  run_expect_status 0 env CROSS_HARNESS_CONFIG_REPO_ROOT="$CROSS_HARNESS_CONFIG_REPO_ROOT" \
    CROSS_HARNESS_CODEX_MODEL_REQUIREMENTS=test-reviewer-model \
    CROSS_HARNESS_CLAUDE_MODEL_REQUIREMENTS=test-author-model \
    "$ROOT/validate-stage.sh" "$task_dir" PLAN

  cat >"$config" <<'EOF'
CROSS_HARNESS_CODEX_MODEL_REQUIREMENTS=test-reviewer-model
CROSS_HARNESS_CLAUDE_MODEL_REQUIREMENTS=test-author-model
EOF
  run_expect_status 0 env CROSS_HARNESS_CONFIG="$config" \
    CROSS_HARNESS_CODEX_MODEL_REQUIREMENTS=same-test-model \
    CROSS_HARNESS_CLAUDE_MODEL_REQUIREMENTS=same-test-model \
    "$ROOT/validate-stage.sh" "$task_dir" PLAN

  cat >"$task_dir/06-过程记录.md" <<'EOF'
- 第1轮 | 设计评审 | Codex | PASS
EOF
  run_expect_status 2 env CROSS_HARNESS_CONFIG_REPO_ROOT="$CROSS_HARNESS_CONFIG_REPO_ROOT" \
    CROSS_HARNESS_CODEX_MODEL_REQUIREMENTS=test-reviewer-model \
    CROSS_HARNESS_CLAUDE_MODEL_REQUIREMENTS=test-author-model \
    "$ROOT/validate-stage.sh" "$task_dir" PLAN
  assert_contains "$LAST_OUTPUT" "match configuration" "validate-stage rejects legacy reviewer labels"

  cat >"$task_dir/06-过程记录.md" <<'EOF'
- 第1轮 | 设计评审 | 评审人 Codex/same-test-model | 作者 Claude/same-test-model | PASS | accepted
EOF
  run_expect_status 2 env CROSS_HARNESS_CONFIG_REPO_ROOT="$CROSS_HARNESS_CONFIG_REPO_ROOT" \
    CROSS_HARNESS_CODEX_MODEL_REQUIREMENTS=same-test-model \
    CROSS_HARNESS_CLAUDE_MODEL_REQUIREMENTS=same-test-model \
    "$ROOT/validate-stage.sh" "$task_dir" PLAN
  assert_contains "$LAST_OUTPUT" "same model" "validate-stage rejects same-family/same-model review"

  run_expect_status 2 env CROSS_HARNESS_CONFIG_REPO_ROOT="$CROSS_HARNESS_CONFIG_REPO_ROOT" \
    "$ROOT/validate-stage.sh" "$task_dir" PLAN
  assert_contains "$LAST_OUTPUT" "missing requirements models" "validate-stage reports missing model configuration"
}

test_validate_stage_design_review_follows_providers() {
  local task_dir="$TMP/task-stage-provider"
  mkdir -p "$task_dir"
  cat >"$task_dir/task_plan.md" <<'EOF'
workspace_id: ws-test
task_id: T2
current_stage: REVIEW
current_step: REVIEW.1
steps:
  REVIEW.1: { status: completed, artifacts: [], verification: null, notes: [] }
EOF

  # spec moved to antigravity: the PASS line must name the configured author provider and model
  cat >"$task_dir/06-过程记录.md" <<'EOF'
- 第1轮 | 设计评审 | 评审人 Codex/rev-model | 作者 Antigravity/gemini-4-neon-xhigh | PASS | accepted
EOF
  run_expect_status 0 env CROSS_HARNESS_CONFIG_REPO_ROOT="$CROSS_HARNESS_CONFIG_REPO_ROOT" \
    CROSS_HARNESS_PROVIDER_SPEC=antigravity \
    CROSS_HARNESS_CODEX_MODEL_REQUIREMENTS=rev-model \
    CROSS_HARNESS_ANTIGRAVITY_MODEL_REQUIREMENTS=gemini-4-neon-xhigh \
    "$ROOT/validate-stage.sh" "$task_dir" PLAN

  # the record still says Claude author although spec is configured on antigravity -> rejected
  cat >"$task_dir/06-过程记录.md" <<'EOF'
- 第1轮 | 设计评审 | 评审人 Codex/rev-model | 作者 Claude/gemini-4-neon-xhigh | PASS | accepted
EOF
  run_expect_status 2 env CROSS_HARNESS_CONFIG_REPO_ROOT="$CROSS_HARNESS_CONFIG_REPO_ROOT" \
    CROSS_HARNESS_PROVIDER_SPEC=antigravity \
    CROSS_HARNESS_CODEX_MODEL_REQUIREMENTS=rev-model \
    CROSS_HARNESS_ANTIGRAVITY_MODEL_REQUIREMENTS=gemini-4-neon-xhigh \
    "$ROOT/validate-stage.sh" "$task_dir" PLAN
  assert_contains "$LAST_OUTPUT" "does not match the configured spec provider 'antigravity'" "gate rejects a record naming the wrong author provider"

  # design-reviewer moved to antigravity as well
  cat >"$task_dir/06-过程记录.md" <<'EOF'
- 第1轮 | 设计评审 | 评审人 Antigravity/gemini-4-neon-xhigh | 作者 Claude/author-model | PASS | accepted
EOF
  run_expect_status 0 env CROSS_HARNESS_CONFIG_REPO_ROOT="$CROSS_HARNESS_CONFIG_REPO_ROOT" \
    CROSS_HARNESS_PROVIDER_DESIGN_REVIEWER=antigravity \
    CROSS_HARNESS_ANTIGRAVITY_MODEL_REQUIREMENTS=gemini-4-neon-xhigh \
    CROSS_HARNESS_CLAUDE_MODEL_REQUIREMENTS=author-model \
    "$ROOT/validate-stage.sh" "$task_dir" PLAN

  # a model that is not the configured one for that provider is still rejected
  run_expect_status 2 env CROSS_HARNESS_CONFIG_REPO_ROOT="$CROSS_HARNESS_CONFIG_REPO_ROOT" \
    CROSS_HARNESS_PROVIDER_DESIGN_REVIEWER=antigravity \
    CROSS_HARNESS_ANTIGRAVITY_MODEL_REQUIREMENTS=some-other-model \
    CROSS_HARNESS_CLAUDE_MODEL_REQUIREMENTS=author-model \
    "$ROOT/validate-stage.sh" "$task_dir" PLAN
  assert_contains "$LAST_OUTPUT" "recorded Antigravity reviewer" "gate names the provider in model mismatch errors"

  # missing key error names the keys of the configured providers
  run_expect_status 2 env CROSS_HARNESS_CONFIG_REPO_ROOT="$CROSS_HARNESS_CONFIG_REPO_ROOT" \
    CROSS_HARNESS_PROVIDER_SPEC=antigravity CROSS_HARNESS_CODEX_MODEL_REQUIREMENTS=rev-model \
    "$ROOT/validate-stage.sh" "$task_dir" PLAN
  assert_contains "$LAST_OUTPUT" "CROSS_HARNESS_ANTIGRAVITY_MODEL_REQUIREMENTS" "missing-model hint follows the configured provider"
}

test_validate_gates_g7() {
  local task_dir="$TMP/task-gates"
  mkdir -p "$task_dir"
  cat >"$task_dir/task_plan.md" <<'EOF'
current_stage: DESIGN
EOF
  cat >"$task_dir/03-开发设计.md" <<'EOF'
# Design without a coverage matrix
EOF

  run_expect_status 5 "$ROOT/validate-gates.sh" "$task_dir"
  assert_contains "$LAST_OUTPUT" "FAIL G7" "validate-gates blocks a design without a coverage matrix"
}

test_validate_stage_plan_path() {
  local task_dir="$TMP/task-stage-plan"
  mkdir -p "$task_dir"
  cat >"$task_dir/task_plan.md" <<'EOF'
current_stage: PLAN
current_step: PLAN.1
steps:
  PLAN.1: { status: completed, artifacts: [], verification: null, notes: [] }
EOF
  cat >"$task_dir/03-开发设计.md" <<'EOF'
# Design
EOF

  run_expect_status 2 "$ROOT/validate-stage.sh" "$task_dir" DEV
  assert_contains "$LAST_OUTPUT" "05-实施计划.md" "validate-stage requires the numbered plan artifact"

  cat >"$task_dir/05-实施计划.md" <<'EOF'
# Plan
EOF
  cat >"$task_dir/06-过程记录.md" <<'EOF'
- 第1轮 | 设计评审 | 评审人 Codex/test-reviewer-model | 作者 Claude/test-author-model | PASS
EOF
  run_expect_status 0 env CROSS_HARNESS_CODEX_MODEL_REQUIREMENTS=test-reviewer-model \
    CROSS_HARNESS_CLAUDE_MODEL_REQUIREMENTS=test-author-model "$ROOT/validate-stage.sh" "$task_dir" DEV
}

test_validate_gates_g4_requires_browser_artifacts() {
  local task_dir="$TMP/task-gates-g4"
  mkdir -p "$task_dir/outputs/T1/evidence"
  cat >"$task_dir/task_plan.md" <<'EOF'
current_stage: TEST
artifacts:
  - static/js/user-page.js
EOF
  cat >"$task_dir/06-过程记录.md" <<'EOF'
- Playwright 浏览器冒烟通过，已截图，页面显示正常。
EOF

  run_expect_status 5 "$ROOT/validate-gates.sh" "$task_dir"
  assert_contains "$LAST_OUTPUT" "FAIL G4" "validate-gates rejects prose-only G4 evidence"

  cat >"$task_dir/06-过程记录.md" <<'EOF'
- Runner: Playwright
- 脚本路径: tests/e2e/user-page.spec.ts
- 截图: artifacts/user-page.png
EOF

  run_expect_status 5 "$ROOT/validate-gates.sh" "$task_dir"
  assert_contains "$LAST_OUTPUT" "运行命令" "validate-gates requires a browser run command"

  cat >"$task_dir/06-过程记录.md" <<'EOF'
- Runner: Playwright
- 脚本路径: tests/e2e/user-page.spec.ts
- 运行命令: npx playwright test tests/e2e/user-page.spec.ts
EOF

  run_expect_status 5 "$ROOT/validate-gates.sh" "$task_dir"
  assert_contains "$LAST_OUTPUT" "截图/trace" "validate-gates requires a screenshot or trace reference"

  cat >"$task_dir/06-过程记录.md" <<'EOF'
- Runner: Playwright
- 运行命令: npx playwright test
- 截图: artifacts/user-page.png
EOF

  run_expect_status 5 "$ROOT/validate-gates.sh" "$task_dir"
  assert_contains "$LAST_OUTPUT" "脚本/命令路径" "validate-gates requires a browser script or command path"

  cat >"$task_dir/06-过程记录.md" <<'EOF'
- Runner: Playwright
- 脚本路径: tests/e2e/user-page.spec.ts
- 运行命令: npx playwright test tests/e2e/user-page.spec.ts
- 截图: outputs/T1/evidence/user-page.png
EOF

  touch "$task_dir/outputs/T1/evidence/user-page.png"
  run_expect_status 0 "$ROOT/validate-gates.sh" "$task_dir"
  assert_contains "$LAST_OUTPUT" "WARN G4" "validate-gates accepts legacy Playwright evidence with a warning"

  cat >"$task_dir/06-过程记录.md" <<'EOF'
- Runner: Playwright
- 脚本路径: tests/e2e/user-page.spec.ts
- 运行命令: npx playwright test tests/e2e/user-page.spec.ts
- Trace: outputs/T1/evidence/user-page-trace.zip
EOF

  touch "$task_dir/outputs/T1/evidence/user-page-trace.zip"
  run_expect_status 0 "$ROOT/validate-gates.sh" "$task_dir"
  assert_contains "$LAST_OUTPUT" "WARN G4" "validate-gates accepts a legacy Playwright trace with a warning"

  cat >"$task_dir/06-过程记录.md" <<'EOF'
- Runner: gstack
- 脚本/命令路径: smoke/acceptance.sh
- 运行命令: gstack run smoke/acceptance.sh
- 截图: outputs/T1/evidence/gstack-acceptance.png
EOF

  touch "$task_dir/outputs/T1/evidence/gstack-acceptance.png"
  run_expect_status 0 "$ROOT/validate-gates.sh" "$task_dir" --repo "$task_dir"
  assert_contains "$LAST_OUTPUT" "WARN G4" "validate-gates accepts legacy gstack browser evidence with a warning"

  cat >"$task_dir/06-过程记录.md" <<'EOF'
- 脚本路径: tests/e2e/user-page.spec.ts
- 运行命令: npx playwright test tests/e2e/user-page.spec.ts
- 截图: outputs/T1/evidence/user-page.png
EOF

  run_expect_status 5 "$ROOT/validate-gates.sh" "$task_dir" --repo "$task_dir"
  assert_contains "$LAST_OUTPUT" "runner 名称" "validate-gates requires an explicit browser runner name"

  cat >"$task_dir/06-过程记录.md" <<'EOF'
- Runner: Playwright
- 脚本路径: tests/e2e/user-page.spec.ts
- 运行命令: npx playwright test tests/e2e/user-page.spec.ts
- 截图: outputs/T1/evidence/missing.png
EOF

  run_expect_status 5 "$ROOT/validate-gates.sh" "$task_dir" --repo "$task_dir"
  assert_contains "$LAST_OUTPUT" "证据文件不存在" "validate-gates verifies screenshot and trace files exist"
}

test_validate_gates_g4_manifest_and_ui_change_type() {
  local task_dir="$TMP/task-gates-g4-manifest"
  local evidence_dir="$task_dir/outputs/T1/evidence"
  mkdir -p "$evidence_dir" "$task_dir/tests/e2e" "$task_dir/static/js"
  touch "$task_dir/tests/e2e/behavior.spec.ts" "$task_dir/tests/e2e/render.sh"
  touch "$evidence_dir/behavior.png" "$evidence_dir/rendered.html"
  cat >"$task_dir/task_plan.md" <<'EOF'
task_id: T1
current_stage: TEST
artifacts:
  - static/js/user-page.js
EOF
  write_evidence_manifest "$evidence_dir" "Playwright" "tests/e2e/behavior.spec.ts" \
    "npx playwright test tests/e2e/behavior.spec.ts" 0 "behavior.png"

  run_expect_status 0 "$ROOT/validate-gates.sh" "$task_dir"
  assert_contains "$LAST_OUTPUT" "OK G4" "validate-gates treats an undeclared UI change as behavior"

  cat >>"$task_dir/task_plan.md" <<'EOF'
ui_change_type: behavior
EOF
  run_expect_status 0 "$ROOT/validate-gates.sh" "$task_dir"
  assert_contains "$LAST_OUTPUT" "OK G4" "validate-gates accepts a complete behavior manifest"

  cat >"$task_dir/task_plan.md" <<'EOF'
task_id: T1
current_stage: TEST
ui_change_type: presentation
artifacts:
  - static/js/user-page.js
EOF
  write_evidence_manifest "$evidence_dir" "template-render" "tests/e2e/render.sh" \
    "bash tests/e2e/render.sh" 0 "rendered.html"
  run_expect_status 5 "$ROOT/validate-gates.sh" "$task_dir"
  assert_contains "$LAST_OUTPUT" "presentation 必须在档案说明" \
    "validate-gates requires a presentation rationale"
  cat >"$task_dir/06-过程记录.md" <<'EOF'
- ui_change_type=presentation：仅静态样式与局部展示，无交互行为变化。
EOF
  run_expect_status 0 "$ROOT/validate-gates.sh" "$task_dir"
  assert_contains "$LAST_OUTPUT" "OK G4" "validate-gates accepts rendering-level evidence for presentation"

  cat >"$task_dir/task_plan.md" <<'EOF'
task_id: T1
current_stage: TEST
ui_change_type: none
artifacts:
  - static/js/copy-only.js
EOF
  run_expect_status 0 "$ROOT/validate-gates.sh" "$task_dir"
  assert_contains "$LAST_OUTPUT" "OK G4" "validate-gates does not require page evidence for none"

  cat >"$task_dir/task_plan.md" <<'EOF'
task_id: T1
current_stage: TEST
ui_change_type: behavior
artifacts:
  - static/js/user-page.js
EOF
  write_evidence_manifest "$evidence_dir" "Playwright" "tests/e2e/missing.spec.ts" \
    "npx playwright test tests/e2e/missing.spec.ts" 0 "behavior.png"
  run_expect_status 5 "$ROOT/validate-gates.sh" "$task_dir"
  assert_contains "$LAST_OUTPUT" "脚本文件不存在" "validate-gates fails when a manifest script is missing"

  write_evidence_manifest "$evidence_dir" "Playwright" "tests/e2e/behavior.spec.ts" \
    "npx playwright test tests/e2e/behavior.spec.ts" 1 "behavior.png"
  run_expect_status 5 "$ROOT/validate-gates.sh" "$task_dir"
  assert_contains "$LAST_OUTPUT" "exit_code" "validate-gates fails on a non-zero manifest exit code"

  write_evidence_manifest "$evidence_dir" "Playwright" "tests/e2e/behavior.spec.ts" \
    "npx playwright test tests/e2e/behavior.spec.ts" 0 "missing.png"
  run_expect_status 5 "$ROOT/validate-gates.sh" "$task_dir"
  assert_contains "$LAST_OUTPUT" "artifact 文件不存在" "validate-gates fails when a manifest artifact is missing"

  rm -rf "$evidence_dir"
  cat >"$task_dir/06-过程记录.md" <<'EOF'
- Runner: Playwright
- 脚本路径: tests/e2e/behavior.spec.ts
- 运行命令: npx playwright test tests/e2e/behavior.spec.ts
- 截图: outputs/T1/evidence/legacy.png
EOF
  mkdir -p "$evidence_dir"
  touch "$evidence_dir/legacy.png"
  run_expect_status 0 "$ROOT/validate-gates.sh" "$task_dir"
  assert_contains "$LAST_OUTPUT" "WARN G4" "legacy Markdown evidence is readable with a warning"

  cat >"$task_dir/task_plan.md" <<'EOF'
task_id: T1
current_stage: TEST
ui_change_type: none
artifacts:
  - static/js/user-page.js
EOF
  cat >"$task_dir/static/js/user-page.js" <<'EOF'
document.querySelector("#save").addEventListener("click", saveUser);
EOF
  run_expect_status 0 "$ROOT/validate-gates.sh" "$task_dir"
  assert_contains "$LAST_OUTPUT" "WARN G4" "validate-gates warns when a none declaration conflicts with behavior hints"

  cat >"$task_dir/task_plan.md" <<'EOF'
task_id: T1
current_stage: TEST
ui_change_type: presentation
artifacts:
  - static/js/user-page.js
EOF
  rm -f "$task_dir/06-过程记录.md"
  cat >"$task_dir/06-过程记录.md" <<'EOF'
- ui_change_type=presentation：仅静态样式调整，无交互行为变化。
EOF
  touch "$evidence_dir/rendered.html"
  write_evidence_manifest "$evidence_dir" "template-render" "tests/e2e/render.sh" \
    "bash tests/e2e/render.sh" 0 "rendered.html"
  run_expect_status 0 "$ROOT/validate-gates.sh" "$task_dir"
  assert_contains "$LAST_OUTPUT" "OK G4" "validate-gates accepts presentation evidence"
  assert_contains "$LAST_OUTPUT" "WARN G4" "validate-gates warns when presentation conflicts with behavior code"
}

test_validate_gates_g8_close_acceptance_evidence() {
  local task_dir="$TMP/task-gates-g8"
  write_g8_task "$task_dir" "2"

  run_expect_status 5 "$ROOT/validate-gates.sh" "$task_dir"
  assert_contains "$LAST_OUTPUT" "FAIL G8" "validate-gates requires a test case table before close"

  write_g8_cases "$task_dir"

  run_expect_status 5 "$ROOT/validate-gates.sh" "$task_dir"
  assert_contains "$LAST_OUTPUT" "FAIL G8" "validate-gates requires a result for every case"

  append_g8_result "$task_dir" TC-001 1 FAIL
  append_g8_result "$task_dir" TC-001 2 PASS
  run_expect_status 0 "$ROOT/validate-gates.sh" "$task_dir"
  assert_contains "$LAST_OUTPUT" "OK G8" "FAIL followed by the latest PASS closes"

  append_g8_result "$task_dir" TC-001 3 FAIL
  run_expect_status 5 "$ROOT/validate-gates.sh" "$task_dir"
  assert_contains "$LAST_OUTPUT" "FAIL 用例必须挂 Bug ID" "validate-gates requires FAIL cases to link Bugs"

  append_g8_result "$task_dir" TC-001 4 FAIL BUG-20261023-01
  run_expect_status 5 "$ROOT/validate-gates.sh" "$task_dir"
  assert_contains "$LAST_OUTPUT" "用户延期/接受风险裁决" "FAIL with a Bug still needs an explicit user risk decision"

  append_g8_result "$task_dir" TC-001 5 FAIL BUG-20261023-01 "用户裁决: 接受风险并延期处理"
  run_expect_status 0 "$ROOT/validate-gates.sh" "$task_dir"
  assert_contains "$LAST_OUTPUT" "OK G8" "FAIL with a Bug and explicit user deferral closes"

  cat >"$task_dir/04-测试用例.md" <<'EOF'
## 1. 验收用例

| 用例ID | 前置条件 | 操作步骤 | 预期结果 | 执行落点 | 证据要求 |
|---|---|---|---|---|---|
| TC-003 | external | approve | approved | JUnit | output |

## 2. 执行记录

| 用例ID | 执行轮次 | 结果 | 证据位置 | Bug ID | 用户裁决 / 备注 |
|---|---|---|---|---|---|
EOF
  append_g8_result "$task_dir" TC-003 1 ESCALATED
  run_expect_status 5 "$ROOT/validate-gates.sh" "$task_dir"
  assert_contains "$LAST_OUTPUT" "ESCALATED 用例必须有用户裁决记录" "validate-gates requires a close-time decision for escalated cases"

  cat >"$task_dir/06-过程记录.md" <<'EOF'
- TC-003 | 用户裁决: 接受风险并延期处理
EOF
  run_expect_status 0 "$ROOT/validate-gates.sh" "$task_dir"
  assert_contains "$LAST_OUTPUT" "OK G8" "validate-gates reads a case-specific decision from the process record"

  append_g8_result "$task_dir" TC-003 2 ESCALATED - "用户裁决: 接受风险"
  run_expect_status 0 "$ROOT/validate-gates.sh" "$task_dir"
  assert_contains "$LAST_OUTPUT" "OK G8" "ESCALATED with a recorded user decision closes"

  write_g8_task "$task_dir" "2026-10-23"
  write_g8_cases "$task_dir"
  append_g8_result "$task_dir" TC-001 1 PASS
  run_expect_status 0 "$ROOT/validate-gates.sh" "$task_dir"
  assert_contains "$LAST_OUTPUT" "OK G8" "the legacy date is accepted as version 2"

  local escalate_mark_dir="$TMP/task-gates-g8-escalate-mark"
  write_g8_task "$escalate_mark_dir" "2"
  write_g8_cases "$escalate_mark_dir"
  append_g8_result "$escalate_mark_dir" TC-001 1 ESCALATED
  cat >"$escalate_mark_dir/task_plan.md" <<'EOF'
workflow_tier: STANDARD
acceptance_flow_version: 2
current_stage: TEST
EOF
  run_expect_status 0 "$ROOT/validate-gates.sh" "$escalate_mark_dir"
  assert_contains "$LAST_OUTPUT" "N/A（仅在 CLOSE 前执行）" \
    "marking ESCALATED does not require a user decision before CLOSE"

  local light_dir="$TMP/task-gates-g8-light"
  mkdir -p "$light_dir"
  cat >"$light_dir/task_plan.md" <<'EOF'
workflow_tier: LIGHT
current_stage: CLOSE
EOF
  run_expect_status 0 "$ROOT/validate-gates.sh" "$light_dir"
  assert_contains "$LAST_OUTPUT" "OK G8" "validate-gates skips the case table for LIGHT"

  local legacy_dir="$TMP/task-gates-g8-legacy"
  mkdir -p "$legacy_dir"
  cat >"$legacy_dir/task_plan.md" <<'EOF'
workflow_tier: STANDARD
current_stage: CLOSE
EOF
  cat >"$legacy_dir/03-测试用例.md" <<'EOF'
# legacy case table without G8 result columns
EOF
  run_expect_status 0 "$ROOT/validate-gates.sh" "$legacy_dir"
  assert_contains "$LAST_OUTPUT" "存量档案按登记时版本" "validate-gates does not retrofit G8 onto legacy archives"
}

test_create_workers_profiles() {
  run_expect_status 0 "$ROOT/create-workers.sh" --help
  assert_contains "$LAST_OUTPUT" "configured fallback model" "create-workers documents configured fallback models"
  assert_contains "$LAST_OUTPUT" "effort must be high" "create-workers documents the mandatory high fallback effort"

  run_expect_status 0 env CROSS_HARNESS_CODEX_MODEL_REQUIREMENTS=test-codex-model \
    CROSS_HARNESS_CLAUDE_MODEL_REQUIREMENTS=test-claude-model \
    "$ROOT/create-workers.sh" --profile requirements --roles designer --dry-run
  assert_contains "$LAST_OUTPUT" '"claudeTitle": "Claude - Design Worker"' "designer role is explicit"
  assert_contains "$LAST_OUTPUT" '"codexModel": null' "designer does not require Codex model"
  assert_contains "$LAST_OUTPUT" '"codexCommand": null' "designer does not report a Codex command"
  assert_contains "$LAST_OUTPUT" "source=env" "resolution marks environment model selection"

  run_expect_status 0 env CROSS_HARNESS_CLAUDE_MODEL_DIAGNOSIS=test-claude-model \
    "$ROOT/create-workers.sh" --profile diagnosis --roles diagnosis --dry-run
  assert_contains "$LAST_OUTPUT" '"claudeRole": "diagnosis"' "diagnosis creates a Claude role"
  assert_contains "$LAST_OUTPUT" '"claudeTitle": "Claude - Bug Diagnosis Worker"' "diagnosis title is explicit"
  assert_contains "$LAST_OUTPUT" '"claudeModel": "test-claude-model"' "diagnosis reads the Claude role model"
  assert_contains "$LAST_OUTPUT" '"claudeEffort": "high"' "diagnosis effort is high"
  assert_contains "$LAST_OUTPUT" '"codexRole": null' "diagnosis does not create a Codex role"
  assert_contains "$LAST_OUTPUT" '"codexCommand": null' "diagnosis does not generate a Codex command"
  assert_contains "$LAST_OUTPUT" "RESOLUTION role=claude:diagnosis model=test-claude-model effort=high" \
    "diagnosis reports the Claude model resolution"
  assert_contains "$LAST_OUTPUT" "claude --model test-claude-model --effort high --permission-mode dontAsk --allowedTools" \
    "diagnosis startup command carries the resolved model and read-only launch flags"
  assert_contains "$LAST_OUTPUT" "--permission-mode dontAsk" "diagnosis uses fail-closed Claude permissions"
  assert_contains "$LAST_OUTPUT" "Bash(git log:*)" "diagnosis can inspect git history"
  assert_contains "$LAST_OUTPUT" "Bash(orca orchestration send:*)" "diagnosis can report through Orca"
  assert_not_contains "$LAST_OUTPUT" "Edit" "diagnosis cannot edit files"
  assert_not_contains "$LAST_OUTPUT" "Write" "diagnosis cannot write files"
  assert_not_contains "$LAST_OUTPUT" "bypassPermissions" "diagnosis does not bypass permissions"
  assert_not_contains "$LAST_OUTPUT" "Bash(*)" "diagnosis does not allow unrestricted Bash"
  assert_not_contains "$LAST_OUTPUT" "Bash(git add:*)" "diagnosis cannot stage git changes"
  assert_not_contains "$LAST_OUTPUT" "Bash(git commit:*)" "diagnosis cannot commit git changes"
  assert_not_contains "$LAST_OUTPUT" "Bash(mysql:*)" "diagnosis cannot write through mysql"
  assert_not_contains "$LAST_OUTPUT" "Bash(psql:*)" "diagnosis cannot write through psql"

  run_expect_status 0 env CROSS_HARNESS_CODEX_MODEL_FULL=test-codex-model \
    "$ROOT/create-workers.sh" --profile full --roles implementer --dry-run
  assert_contains "$LAST_OUTPUT" '"codexEffort": "high"' "full implementation effort is high"

  run_expect_status 0 env CROSS_HARNESS_CODEX_MODEL_CRITICAL=test-codex-model \
    "$ROOT/create-workers.sh" --profile critical --roles implementer --dry-run
  assert_contains "$LAST_OUTPUT" '"codexEffort": "high"' "critical Codex effort is high"

  run_expect_status 0 env CROSS_HARNESS_CLAUDE_MODEL_CRITICAL=test-claude-model \
    "$ROOT/create-workers.sh" --profile critical --roles reviewer --dry-run
  assert_contains "$LAST_OUTPUT" '"claudeEffort": "xhigh"' "critical Claude effort remains xhigh"

  run_expect_status 0 env CROSS_HARNESS_CODEX_MODEL_RECORDS=test-codex-model \
    "$ROOT/create-workers.sh" --profile records --roles implementer --dry-run
  assert_contains "$LAST_OUTPUT" '"codexEffort": "low"' "records effort remains low"

  run_expect_status 2 env CROSS_HARNESS_CLAUDE_MODEL_DIAGNOSIS= \
    "$ROOT/create-workers.sh" --profile diagnosis --roles diagnosis --dry-run
  assert_contains "$LAST_OUTPUT" "no Claude model resolved" "missing required diagnosis mapping fails early"

  run_expect_status 2 env CROSS_HARNESS_CLAUDE_MODEL_LIST_CMD="printf 'test-claude-model\n'" \
    "$ROOT/create-workers.sh" --profile diagnosis --roles diagnosis \
    --claude-model unrecognized-model
  assert_contains "$LAST_OUTPUT" "模型 unrecognized-model 未被 agent 识别" \
    "diagnosis Claude preflight rejects unrecognized models"
}

test_model_config_precedence() {
  local repo_root="$TMP/model-config-repo"
  local home_root="$TMP/model-config-home"
  local explicit="$TMP/model-config-explicit.env"
  local template="$ROOT/../config.example.env"
  mkdir -p "$repo_root" "$home_root/.cross-harness"

  cat >"$repo_root/.cross-harness.env" <<'EOF'
CROSS_HARNESS_CODEX_MODEL_REQUIREMENTS=repo-codex-model
EOF
  cat >"$home_root/.cross-harness/config.env" <<'EOF'
CROSS_HARNESS_CODEX_MODEL_REQUIREMENTS=home-codex-model
CROSS_HARNESS_CLAUDE_MODEL_REQUIREMENTS=home-claude-model
EOF
  cat >"$explicit" <<'EOF'
CROSS_HARNESS_CODEX_MODEL_REQUIREMENTS=file-codex-model
CROSS_HARNESS_CLAUDE_MODEL_REQUIREMENTS=file-claude-model
EOF

  run_expect_status 0 env -i PATH="$PATH" HOME="$home_root" \
    CROSS_HARNESS_CONFIG_REPO_ROOT="$repo_root" CROSS_HARNESS_CONFIG="$explicit" \
    "$ROOT/create-workers.sh" --profile requirements --roles both --dry-run
  assert_contains "$LAST_OUTPUT" "file-codex-model" "explicit config path wins over repo and home config"
  assert_contains "$LAST_OUTPUT" "file-claude-model" "explicit config path resolves both role models"
  assert_contains "$LAST_OUTPUT" "source=config:$explicit" "resolution names the explicit config source"

  run_expect_status 0 env -i PATH="$PATH" HOME="$home_root" \
    CROSS_HARNESS_CONFIG_REPO_ROOT="$repo_root" CROSS_HARNESS_CONFIG= \
    "$ROOT/create-workers.sh" --profile requirements --roles both --dry-run
  assert_contains "$LAST_OUTPUT" "repo-codex-model" "repo config wins when no explicit config is set"
  assert_contains "$LAST_OUTPUT" "home-claude-model" "repo config only overrides the keys it defines"
  assert_contains "$LAST_OUTPUT" "source=config:$repo_root/.cross-harness.env" \
    "resolution names the repo source for the overridden key"
  assert_contains "$LAST_OUTPUT" "source=config:$home_root/.cross-harness/config.env" \
    "resolution names the home source for keys inherited from home"

  rm -f "$repo_root/.cross-harness.env"
  run_expect_status 0 env -i PATH="$PATH" HOME="$home_root" \
    CROSS_HARNESS_CONFIG_REPO_ROOT="$repo_root" CROSS_HARNESS_CONFIG= \
    "$ROOT/create-workers.sh" --profile requirements --roles both --dry-run
  assert_contains "$LAST_OUTPUT" "home-codex-model" "home config is the last file source"

  run_expect_status 0 env -i PATH="$PATH" HOME="$home_root" \
    CROSS_HARNESS_CONFIG_REPO_ROOT="$repo_root" CROSS_HARNESS_CONFIG="$explicit" \
    CROSS_HARNESS_CODEX_MODEL_REQUIREMENTS=env-codex-model \
    CROSS_HARNESS_CLAUDE_MODEL_REQUIREMENTS=env-claude-model \
    "$ROOT/create-workers.sh" --profile requirements --roles both --dry-run
  assert_contains "$LAST_OUTPUT" "file-codex-model" "config file overrides environment"
  assert_not_contains "$LAST_OUTPUT" "env-codex-model" "ambient model does not override a higher-precedence config key"

  run_expect_status 0 env -i PATH="$PATH" HOME="$home_root" \
    CROSS_HARNESS_CONFIG_REPO_ROOT="$repo_root" CROSS_HARNESS_CONFIG="$explicit" \
    CROSS_HARNESS_CODEX_MODEL_REQUIREMENTS=env-codex-model \
    CROSS_HARNESS_CLAUDE_MODEL_REQUIREMENTS=env-claude-model \
    "$ROOT/create-workers.sh" --profile requirements --roles both --dry-run \
    --codex-model cli-codex-model --claude-model cli-claude-model
  assert_contains "$LAST_OUTPUT" "cli-codex-model" "CLI model overrides environment and file"
  assert_contains "$LAST_OUTPUT" "cli-claude-model" "CLI model overrides both role mappings"
  assert_contains "$LAST_OUTPUT" "source=CLI" "resolution marks CLI model selection"

  cat >"$explicit" <<'EOF'
CROSS_HARNESS_CODEX_MODEL_REQUIREMENTS=file-codex-model
EOF
  cat >"$repo_root/.cross-harness.env" <<'EOF'
CROSS_HARNESS_CLAUDE_MODEL_REQUIREMENTS=repo-claude-model
EOF
  run_expect_status 0 env -i PATH="$PATH" HOME="$home_root" \
    CROSS_HARNESS_CONFIG_REPO_ROOT="$repo_root" CROSS_HARNESS_CONFIG="$explicit" \
    "$ROOT/create-workers.sh" --profile requirements --roles both --dry-run
  assert_contains "$LAST_OUTPUT" "file-codex-model" "explicit config overrides the same repo key"
  assert_contains "$LAST_OUTPUT" "repo-claude-model" "lower-precedence files remain active for keys absent from explicit config"
  assert_contains "$LAST_OUTPUT" "source=config:$explicit" "resolution names the explicit config source"
  assert_contains "$LAST_OUTPUT" "source=config:$repo_root/.cross-harness.env" \
    "resolution keeps the repo source for inherited keys"

  cat >"$TMP/unsupported-config.env" <<'EOF'
CROSS_HARNESS_MAIN_MODEL=host-only-model
EOF
  run_expect_status 2 env -i PATH="$PATH" HOME="$home_root" \
    CROSS_HARNESS_CONFIG_REPO_ROOT="$repo_root" CROSS_HARNESS_CONFIG="$TMP/unsupported-config.env" \
    "$ROOT/create-workers.sh" --profile requirements --roles both --dry-run
  assert_contains "$LAST_OUTPUT" "unsupported config key" "configuration loader rejects non-whitelisted keys"

  run_expect_status 2 env -i PATH="$PATH" HOME="$home_root" \
    CROSS_HARNESS_CONFIG_REPO_ROOT="$repo_root" \
    CROSS_HARNESS_CONFIG="$TMP/missing-config.env" \
    "$ROOT/create-workers.sh" --profile requirements --roles both --dry-run
  assert_contains "$LAST_OUTPUT" "CROSS_HARNESS_CONFIG points to a missing file" "explicit missing config fails closed"

  run_expect_status 0 env -i PATH="$PATH" HOME="$home_root" CROSS_HARNESS_CONFIG="$template" \
    "$ROOT/create-workers.sh" --profile requirements --roles both --dry-run \
    --codex-model cli-codex-model --claude-model cli-claude-model
  assert_contains "$LAST_OUTPUT" "cli-codex-model" "config.example.env is a valid loadable template"
}

test_validate_gates_implementation_ownership() {
  local task_dir="$TMP/task-gates-owner"
  mkdir -p "$task_dir"
  cat >"$task_dir/task_plan.md" <<'EOF'
current_stage: DESIGN
EOF
  cat >"$task_dir/03-开发设计.md" <<'EOF'
# Design without a coverage matrix
EOF

  run_expect_status 5 "$ROOT/../../../scripts/validate-gates.sh" "$task_dir"
  assert_contains "$LAST_OUTPUT" "FAIL G7" "cross-harness owns the gate implementation"
  run_expect_status 5 "$ROOT/validate-gates.sh" "$task_dir"
  assert_contains "$LAST_OUTPUT" "FAIL G7" "the Orca gate path remains a compatible wrapper"
}

test_model_fallback_is_explicit() {
  local config="$TMP/model-fallback.env"
  cat >"$config" <<'EOF'
CROSS_HARNESS_CODEX_MODEL_REQUIREMENTS=primary-codex-model
CROSS_HARNESS_CODEX_FALLBACK_MODEL_REQUIREMENTS=fallback-codex-model
CROSS_HARNESS_CODEX_EFFORT_REQUIREMENTS=high
CROSS_HARNESS_CLAUDE_MODEL_REQUIREMENTS=primary-claude-model
CROSS_HARNESS_CLAUDE_FALLBACK_MODEL_REQUIREMENTS=fallback-claude-model
CROSS_HARNESS_CLAUDE_EFFORT_REQUIREMENTS=high
EOF
  run_expect_status 0 env -i PATH="$PATH" HOME="$HOME" CROSS_HARNESS_CONFIG="$config" \
    "$ROOT/create-workers.sh" --profile requirements --roles both --dry-run
  assert_contains "$LAST_OUTPUT" "primary-codex-model" "fallback does not trigger without explicit opt-in"

  run_expect_status 2 env -i PATH="$PATH" HOME="$HOME" CROSS_HARNESS_CONFIG="$config" \
    "$ROOT/create-workers.sh" --profile requirements --roles both --dry-run \
    --allow-downgrade
  assert_contains "$LAST_OUTPUT" "--allow-downgrade requires --downgrade-reason" "explicit downgrade requires a reason"

  run_expect_status 0 env -i PATH="$PATH" HOME="$HOME" CROSS_HARNESS_CONFIG="$config" \
    "$ROOT/create-workers.sh" --profile requirements --roles both --dry-run \
    --allow-downgrade --downgrade-reason "额度不足"
  assert_contains "$LAST_OUTPUT" "fallback-codex-model" "explicit opt-in selects configured Codex fallback"
  assert_contains "$LAST_OUTPUT" "fallback:config:$config" "resolution marks fallback source"
  assert_contains "$LAST_OUTPUT" "DOWNGRADE role=codex:implementer reason=额度不足" "downgrade reason is printed"
  assert_contains "$LAST_OUTPUT" '"codexEffort": "high"' "Codex fallback uses high effort"

  cat >"$config" <<'EOF'
CROSS_HARNESS_CODEX_MODEL_REQUIREMENTS=primary-codex-model
CROSS_HARNESS_CODEX_FALLBACK_MODEL_REQUIREMENTS=fallback-codex-model
CROSS_HARNESS_CODEX_EFFORT_REQUIREMENTS=low
CROSS_HARNESS_CLAUDE_MODEL_REQUIREMENTS=primary-claude-model
CROSS_HARNESS_CLAUDE_FALLBACK_MODEL_REQUIREMENTS=fallback-claude-model
CROSS_HARNESS_CLAUDE_EFFORT_REQUIREMENTS=high
EOF
  run_expect_status 2 env -i PATH="$PATH" HOME="$HOME" CROSS_HARNESS_CONFIG="$config" \
    "$ROOT/create-workers.sh" --profile requirements --roles both --dry-run \
    --allow-downgrade --downgrade-reason "额度不足"
  assert_contains "$LAST_OUTPUT" "fallback run requires effort=high" "fallback fails closed on low effort"

  cat >"$config" <<'EOF'
CROSS_HARNESS_CODEX_FALLBACK_MODEL_REQUIREMENTS=fallback-codex-model
CROSS_HARNESS_CODEX_EFFORT_REQUIREMENTS=high
CROSS_HARNESS_CLAUDE_FALLBACK_MODEL_REQUIREMENTS=fallback-claude-model
CROSS_HARNESS_CLAUDE_EFFORT_REQUIREMENTS=high
EOF
  run_expect_status 2 env -i PATH="$PATH" HOME="$HOME" CROSS_HARNESS_REQUIREMENT_ID=R1 CROSS_HARNESS_TASK_ID=T1 CROSS_HARNESS_CONFIG="$config" \
    "$ROOT/create-workers.sh" --profile requirements --roles both --dry-run
  assert_contains "$LAST_OUTPUT" "no Codex model resolved" "fallback does not replace a missing primary without opt-in"
}

test_model_preflight_failure() {
  run_expect_status 2 env -i PATH="$PATH" HOME="$HOME" CROSS_HARNESS_REQUIREMENT_ID=R1 CROSS_HARNESS_TASK_ID=T1 \
    CROSS_HARNESS_CODEX_MODEL_LIST_CMD="codex debug models" \
    "$ROOT/create-workers.sh" --profile requirements --roles implementer \
    --codex-model unrecognized-model
  assert_contains "$LAST_OUTPUT" "模型 unrecognized-model 未被 agent 识别,请检查配置或先在 agent 侧注册" "preflight rejects unregistered Codex models"

  run_expect_status 2 env -i PATH="$PATH" HOME="$HOME" CROSS_HARNESS_REQUIREMENT_ID=R1 CROSS_HARNESS_TASK_ID=T1 \
    CROSS_HARNESS_CLAUDE_MODEL_LIST_CMD="printf 'test-claude-model\n'" \
    "$ROOT/create-workers.sh" --profile requirements --roles designer \
    --claude-model unrecognized-model
  assert_contains "$LAST_OUTPUT" "模型 unrecognized-model 未被 agent 识别,请检查配置或先在 agent 侧注册" "preflight rejects unregistered Claude models"
}

test_dry_run_skips_preflight() {
  local marker="$TMP/preflight-called"
  local preflight="$TMP/hanging-preflight.sh"
  cat >"$preflight" <<'MOCK'
#!/usr/bin/env bash
touch "${MOCK_PREFLIGHT_MARKER:?}"
sleep 5
MOCK
  chmod +x "$preflight"

  run_expect_status 0 env -i PATH="$PATH" HOME="$HOME" \
    CROSS_HARNESS_CODEX_MODEL_LIST_CMD="$preflight" \
    CROSS_HARNESS_CLAUDE_MODEL_LIST_CMD="$preflight" \
    CROSS_HARNESS_PREFLIGHT_TIMEOUT=1 \
    MOCK_PREFLIGHT_MARKER="$marker" \
    "$ROOT/create-workers.sh" --profile standard --roles both --dry-run --print-resolution \
    --codex-model test-codex-model --claude-model test-claude-model
  if [[ -e "$marker" ]]; then
    fail "dry-run invoked the configured model preflight"
  fi
}

test_preflight_timeout_is_bounded() {
  run_expect_status 1 env -i PATH="/usr/bin:/bin" HOME="$HOME" CROSS_HARNESS_REQUIREMENT_ID=R1 CROSS_HARNESS_TASK_ID=T1 \
    CROSS_HARNESS_CODEX_MODEL_LIST_CMD="sleep 5" \
    CROSS_HARNESS_PREFLIGHT_TIMEOUT=1 \
    "$ROOT/create-workers.sh" --profile requirements --roles implementer \
    --codex-model test-codex-model
  assert_contains "$LAST_OUTPUT" "无法校验模型 test-codex-model" "preflight timeout reports unable-to-verify"
  assert_contains "$LAST_OUTPUT" "orca is not on PATH" "preflight timeout does not hang before launcher validation"
}

test_skip_preflight_flag() {
  local marker="$TMP/preflight-skipped-marker"
  local preflight="$TMP/should-not-run-preflight.sh"
  cat >"$preflight" <<'MOCK'
#!/usr/bin/env bash
touch "${MOCK_PREFLIGHT_MARKER:?}"
exit 1
MOCK
  chmod +x "$preflight"

  run_expect_status 1 env -i PATH="/usr/bin:/bin" HOME="$HOME" CROSS_HARNESS_REQUIREMENT_ID=R1 CROSS_HARNESS_TASK_ID=T1 \
    CROSS_HARNESS_CODEX_MODEL_LIST_CMD="$preflight" \
    MOCK_PREFLIGHT_MARKER="$marker" \
    "$ROOT/create-workers.sh" --profile requirements --roles implementer \
    --codex-model test-codex-model --skip-preflight
  assert_contains "$LAST_OUTPUT" "model preflight explicitly skipped" "skip-preflight reports the explicit skip"
  if [[ -e "$marker" ]]; then
    fail "--skip-preflight still invoked the configured preflight command"
  fi
}

test_requirements_and_design_reviewer_roles() {
  run_expect_status 0 env CROSS_HARNESS_CLAUDE_MODEL_REQUIREMENTS=test-claude-model \
    "$ROOT/create-workers.sh" --profile requirements --roles requirements --dry-run
  assert_contains "$LAST_OUTPUT" '"claudeRole": "requirements"' "requirements role uses Claude"
  assert_contains "$LAST_OUTPUT" '"claudeTitle": "Claude - Requirements Worker"' "requirements title is explicit"
  assert_contains "$LAST_OUTPUT" '"codexRole": null' "requirements role does not create Codex"
  assert_contains "$LAST_OUTPUT" '"codexModel": null' "requirements role does not require Codex model"
  assert_contains "$LAST_OUTPUT" '"codexCommand": null' "requirements role does not generate a Codex command"
  assert_contains "$LAST_OUTPUT" "Bash(pytest:*)" "Claude worker allowlist supports Python pytest"
  assert_contains "$LAST_OUTPUT" "Bash(pnpm test:*)" "Claude worker allowlist supports frontend pnpm test"

  run_expect_status 0 env CROSS_HARNESS_CODEX_MODEL_REQUIREMENTS=test-codex-model \
    "$ROOT/create-workers.sh" --profile requirements --roles design-reviewer --dry-run
  assert_contains "$LAST_OUTPUT" '"codexRole": "design-reviewer"' "design-reviewer role uses Codex"
  assert_contains "$LAST_OUTPUT" '"codexTitle": "Codex - Design Review Worker"' "design-reviewer title is explicit"
  assert_contains "$LAST_OUTPUT" '"claudeRole": null' "design-reviewer does not create Claude"
  assert_contains "$LAST_OUTPUT" '"claudeModel": null' "design-reviewer does not require Claude model"
  assert_contains "$LAST_OUTPUT" '"claudeCommand": null' "design-reviewer does not generate a Claude command"
}

test_validate_stage_transitions_and_inline_plan() {
  local task_dir="$TMP/task-stage-transitions"
  mkdir -p "$task_dir"
  cat >"$task_dir/task_plan.md" <<'EOF'
current_stage: INIT # initial stage
current_step: INIT.1
steps:
  INIT.1: { status: completed, artifacts: [], verification: null, notes: [] }
EOF
  printf '# snippet\n' >"$task_dir/00-需求原文片段.md"

  run_expect_status 0 "$ROOT/validate-stage.sh" "$task_dir" REQ
  assert_contains "$LAST_OUTPUT" "INIT -> REQ allowed" "INIT -> REQ does not deadlock on 01-需求理解.md"

  cat >"$task_dir/task_plan.md" <<'EOF'
current_stage: REQ
current_step: REQ.1
steps:
  REQ.1: { status: completed, artifacts: [], verification: null, notes: [] }
EOF
  printf '# boundary\n' >"$task_dir/02-边界与范围约束.md"
  run_expect_status 2 "$ROOT/validate-stage.sh" "$task_dir" DESIGN
  assert_contains "$LAST_OUTPUT" "01-需求理解.md" "REQ -> DESIGN requires 01-需求理解.md"

  printf '# understanding\n' >"$task_dir/01-需求理解.md"
  run_expect_status 0 "$ROOT/validate-stage.sh" "$task_dir" DESIGN
  assert_contains "$LAST_OUTPUT" "REQ -> DESIGN allowed" "REQ -> DESIGN honors status-sync relief without requiring REQ.2..REQ.5"

  cat >"$task_dir/task_plan.md" <<'EOF'
current_stage: PLAN
current_step: PLAN.1
steps:
  PLAN.1: { status: completed, artifacts: [], verification: null, notes: [] }
EOF
  cat >"$task_dir/03-开发设计.md" <<'EOF'
# Design
## 实施步骤
1. step one
EOF
  cat >"$task_dir/06-过程记录.md" <<'EOF'
- 第1轮 | 设计评审 | 评审人 Codex/test-reviewer-model | 作者 Claude/test-author-model | PASS
EOF
  run_expect_status 0 env CROSS_HARNESS_CODEX_MODEL_REQUIREMENTS=test-reviewer-model \
    CROSS_HARNESS_CLAUDE_MODEL_REQUIREMENTS=test-author-model "$ROOT/validate-stage.sh" "$task_dir" DEV
  assert_contains "$LAST_OUTPUT" "PLAN -> DEV allowed" "PLAN -> DEV resolves 03-开发设计.md under task_dir"
}

test_validate_gates_spaces_comments_multistack_and_escalated() {
  local task_dir="$TMP/task with spaces"
  local evidence_dir="$task_dir/outputs/T9/evidence"
  mkdir -p "$evidence_dir" "$task_dir/tests/e2e" "$task_dir/components"
  touch "$task_dir/tests/e2e/page.spec.ts" "$evidence_dir/page.png"
  cat >"$task_dir/task_plan.md" <<'EOF'
task_id: T9 # inline comment
workflow_tier: STANDARD # tier comment
acceptance_flow_version: 2 # v2
ui_change_type: behavior # optional
current_stage: CLOSE # closing
artifacts:
  - components/SmartFillChat.vue
  - app/routers/smart_match.py
EOF
  cat >"$task_dir/06-过程记录.md" <<'EOF'
- 无合并，N/A
- 契约测试：前端 URL 与后端 router 映射核对通过
EOF
  write_evidence_manifest "$evidence_dir" "Playwright" "tests/e2e/page.spec.ts" \
    "npx playwright test tests/e2e/page.spec.ts" 0 "page.png"
  write_g8_cases "$task_dir"
  append_g8_result "$task_dir" TC-001 1 ESCALATED - "环境限制 | 用户裁决：线下验证通过，同意放行"

  run_expect_status 0 "$ROOT/validate-gates.sh" "$task_dir"
  assert_contains "$LAST_OUTPUT" "OK G4" "validate-gates handles spaces, inline YAML comments, and Vue pages"
  assert_not_contains "$LAST_OUTPUT" "未知 ui_change_type" "inline comment is stripped from ui_change_type"
  assert_contains "$LAST_OUTPUT" "OK G2" "validate-gates detects Vue + Python router URL contract pair"
  assert_contains "$LAST_OUTPUT" "OK G8" "G8 preserves pipes in notes and accepts explicit user release decision on ESCALATED"
}

test_spec_role_and_standard_light_stage_and_gates_json() {
  # 1. --roles spec creates Claude Spec Worker
  run_expect_status 0 env CROSS_HARNESS_CLAUDE_MODEL_REQUIREMENTS=test-claude-model \
    "$ROOT/create-workers.sh" --profile requirements --roles spec --dry-run
  assert_contains "$LAST_OUTPUT" '"claudeRole": "spec"' "spec role uses Claude"
  assert_contains "$LAST_OUTPUT" '"claudeTitle": "Claude - Spec Worker"' "spec title is explicit"
  assert_contains "$LAST_OUTPUT" '"codexRole": null' "spec role does not create Codex"

  # 2. STANDARD keeps lean archive layout and requires design review
  local std_dir="$TMP/task-standard-light"
  mkdir -p "$std_dir/evidence"
  cat >"$std_dir/task_plan.md" <<'EOF'
task_id: T20
workflow_tier: STANDARD
current_stage: INIT
current_step: INIT.1
steps:
  INIT.1: { status: completed, artifacts: [], verification: null, notes: [] }
EOF
  run_expect_status 0 "$ROOT/validate-stage.sh" "$std_dir" REQ
  assert_contains "$LAST_OUTPUT" "INIT -> REQ allowed" "STANDARD does not force separate 00-需求原文片段.md"

  cat >"$std_dir/task_plan.md" <<'EOF'
task_id: T20
workflow_tier: STANDARD
current_stage: REQ
current_step: REQ.1
steps:
  REQ.1: { status: completed, artifacts: [], verification: null, notes: [] }
EOF
  run_expect_status 0 "$ROOT/validate-stage.sh" "$std_dir" DESIGN
  assert_contains "$LAST_OUTPUT" "REQ -> DESIGN allowed" "STANDARD does not force separate 01/02 files"

  cat >"$std_dir/task_plan.md" <<'EOF'
task_id: T20
workflow_tier: STANDARD
current_stage: REVIEW
current_step: REVIEW.1
steps:
  REVIEW.1: { status: completed, artifacts: [], verification: null, notes: [] }
EOF
  cat >"$std_dir/evidence/gates.json" <<'EOF'
{
  "design_review": {
    "status": "skipped",
    "user_confirmed": true
  }
}
EOF
  run_expect_status 2 "$ROOT/validate-stage.sh" "$std_dir" PLAN
  assert_contains "$LAST_OUTPUT" "skipped is not allowed" "STANDARD requires design review even with user confirmation"

  # FULL cannot skip design review via gates.json
  sed -i.bak 's/workflow_tier: STANDARD/workflow_tier: FULL/' "$std_dir/task_plan.md"
  run_expect_status 2 "$ROOT/validate-stage.sh" "$std_dir" PLAN
  assert_contains "$LAST_OUTPUT" "skipped is not allowed" "FULL blocks skipped design review in gates.json"

  # FULL passes design review via structured gates.json with valid cross-family models
  cat >"$std_dir/evidence/gates.json" <<'EOF'
{
  "design_review": {
    "status": "pass",
    "reviewer_model": "test-reviewer-model",
    "author_model": "test-author-model"
  }
}
EOF
  run_expect_status 0 env CROSS_HARNESS_CONFIG_REPO_ROOT="$CROSS_HARNESS_CONFIG_REPO_ROOT" \
    CROSS_HARNESS_CODEX_MODEL_REQUIREMENTS=test-reviewer-model \
    CROSS_HARNESS_CLAUDE_MODEL_REQUIREMENTS=test-author-model \
    "$ROOT/validate-stage.sh" "$std_dir" PLAN
  assert_contains "$LAST_OUTPUT" "REVIEW -> PLAN allowed" "FULL accepts structured gates.json design_review PASS"

  # 3. validate-gates.sh structured gates.json for G1, G5, G6
  local g_dir="$TMP/task-gates-json"
  mkdir -p "$g_dir/evidence"
  cat >"$g_dir/task_plan.md" <<'EOF'
task_id: T21
workflow_tier: STANDARD
ui_change_type: none
current_stage: TEST
artifacts:
  - templates/order.html
  - ddl/001_init.sql
EOF
  cat >"$g_dir/evidence/gates.json" <<'EOF'
{
  "template_render": { "status": "pass", "command": "mvn test -Dtest=OrderRenderTest", "exit_code": 0 },
  "ddl_crud_smoke": { "status": "pass", "command": "pytest tests/test_ddl_crud.py", "exit_code": 0 },
  "merged_smoke": { "status": "na" }
}
EOF
  run_expect_status 0 "$ROOT/validate-gates.sh" "$g_dir"
  assert_contains "$LAST_OUTPUT" "OK G1" "G1 passes via gates.json.template_render"
  assert_contains "$LAST_OUTPUT" "OK G5" "G5 passes via gates.json.ddl_crud_smoke"
  assert_contains "$LAST_OUTPUT" "OK G6" "G6 accepts gates.json.merged_smoke=na when no merge"

  cat >"$g_dir/evidence/gates.json" <<'EOF'
{
  "template_render": { "status": "pass", "command": "mvn test", "exit_code": 1 },
  "ddl_crud_smoke": { "status": "pass", "command": "pytest", "exit_code": 0 },
  "merged_smoke": { "status": "na" }
}
EOF
  run_expect_status 5 "$ROOT/validate-gates.sh" "$g_dir"
  assert_contains "$LAST_OUTPUT" "FAIL G1" "G1 fails when gates.json.template_render exit_code is non-zero"
}

test_model_escalation_is_explicit() {
  local config="$TMP/escalation.env"
  cat >"$config" <<'EOF'
CROSS_HARNESS_CLAUDE_MODEL_REQUIREMENTS=primary-claude-model
CROSS_HARNESS_CLAUDE_EFFORT_REQUIREMENTS=high
CROSS_HARNESS_CLAUDE_ESCALATION_EFFORT_REQUIREMENTS=xhigh
CROSS_HARNESS_CODEX_MODEL_REQUIREMENTS=primary-codex-model
CROSS_HARNESS_CODEX_EFFORT_REQUIREMENTS=high
CROSS_HARNESS_CODEX_MODEL_STANDARD=primary-codex-model
CROSS_HARNESS_CODEX_ESCALATION_MODEL_STANDARD=escalation-codex-model
CROSS_HARNESS_CODEX_EFFORT_STANDARD=high
CROSS_HARNESS_CODEX_ESCALATION_EFFORT_STANDARD=xhigh
CROSS_HARNESS_CLAUDE_MODEL_STANDARD=primary-claude-model
CROSS_HARNESS_CLAUDE_EFFORT_STANDARD=high
EOF

  # 1. Normal run does not apply escalation keys automatically
  run_expect_status 0 env -i PATH="$PATH" HOME="$HOME" CROSS_HARNESS_CONFIG="$config" \
    "$ROOT/create-workers.sh" --profile requirements --roles spec --dry-run
  assert_contains "$LAST_OUTPUT" '"claudeModel": "primary-claude-model"' "normal run keeps primary model"
  assert_contains "$LAST_OUTPUT" '"claudeEffort": "high"' "normal run keeps primary effort"
  assert_not_contains "$LAST_OUTPUT" "ESCALATION role=" "normal run does not emit ESCALATION"

  # 2. Effort-only escalation keeps primary model and upgrades effort to xhigh
  run_expect_status 0 env -i PATH="$PATH" HOME="$HOME" CROSS_HARNESS_CONFIG="$config" \
    "$ROOT/create-workers.sh" --profile requirements --roles spec --dry-run \
    --escalate --escalation-reason "两轮设计评审未通过"
  assert_contains "$LAST_OUTPUT" '"claudeModel": "primary-claude-model"' "effort-only escalation keeps primary model"
  assert_contains "$LAST_OUTPUT" '"claudeEffort": "xhigh"' "effort-only escalation upgrades effort to xhigh"
  assert_contains "$LAST_OUTPUT" "--effort xhigh" "Claude launch command carries escalated effort"
  assert_contains "$LAST_OUTPUT" "effort-source=escalation:config:$config" "resolution marks escalated effort source"
  assert_contains "$LAST_OUTPUT" "ESCALATION role=claude:spec reason=两轮设计评审未通过" "escalation audit line is emitted"

  # 3. Model + effort escalation on Codex implementer
  run_expect_status 0 env -i PATH="$PATH" HOME="$HOME" CROSS_HARNESS_CONFIG="$config" \
    "$ROOT/create-workers.sh" --profile standard --roles implementer --dry-run \
    --escalate --escalation-reason "两轮代码评审同根因P1未过"
  assert_contains "$LAST_OUTPUT" '"codexModel": "escalation-codex-model"' "model escalation selects configured Codex escalation model"
  assert_contains "$LAST_OUTPUT" '"codexEffort": "xhigh"' "model+effort escalation selects configured Codex escalation effort"
  assert_contains "$LAST_OUTPUT" "source=escalation:config:$config" "resolution marks escalated model source"
  assert_contains "$LAST_OUTPUT" "effort-source=escalation:config:$config" "resolution marks escalated Codex effort source"
  assert_contains "$LAST_OUTPUT" "ESCALATION role=codex:implementer reason=两轮代码评审同根因P1未过" "Codex escalation audit line is emitted"

  # 4. --escalate requires --escalation-reason
  run_expect_status 2 env -i PATH="$PATH" HOME="$HOME" CROSS_HARNESS_CONFIG="$config" \
    "$ROOT/create-workers.sh" --profile requirements --roles spec --dry-run --escalate
  assert_contains "$LAST_OUTPUT" "--escalate requires --escalation-reason" "escalation requires a reason"

  # 5. --escalate and --allow-downgrade are mutually exclusive
  run_expect_status 2 env -i PATH="$PATH" HOME="$HOME" CROSS_HARNESS_CONFIG="$config" \
    "$ROOT/create-workers.sh" --profile requirements --roles spec --dry-run \
    --escalate --escalation-reason "r" --allow-downgrade --downgrade-reason "d"
  assert_contains "$LAST_OUTPUT" "mutually exclusive" "escalation and downgrade are mutually exclusive"

  # 6. Fail closed when active role has neither escalation model nor escalation effort configured
  run_expect_status 2 env -i PATH="$PATH" HOME="$HOME" CROSS_HARNESS_CONFIG="$config" \
    "$ROOT/create-workers.sh" --profile standard --roles reviewer --dry-run \
    --escalate --escalation-reason "无配置角色测试"
  assert_contains "$LAST_OUTPUT" "neither CROSS_HARNESS_CLAUDE_ESCALATION_MODEL_STANDARD nor CROSS_HARNESS_CLAUDE_ESCALATION_EFFORT_STANDARD is configured" \
    "escalation fails closed when target role has no escalation key"

  # 7. validate-stage accepts configured escalation model in design review records (06 & gates.json)
  local task_dir="$TMP/task-stage-escalation"
  mkdir -p "$task_dir/evidence"
  cat >"$task_dir/task_plan.md" <<'EOF'
workspace_id: ws-test
task_id: T-ESC
workflow_tier: FULL
current_stage: REVIEW
current_step: REVIEW.1
steps:
  REVIEW.1: { status: completed, artifacts: [], verification: null, notes: [] }
EOF
  cat >"$task_dir/06-过程记录.md" <<'EOF'
- 第3轮 | 设计评审 | 评审人 Codex/primary-codex-model | 作者 Claude/escalation-claude-model | PASS | 升档通过
EOF
  run_expect_status 0 env CROSS_HARNESS_CONFIG_REPO_ROOT="$CROSS_HARNESS_CONFIG_REPO_ROOT" \
    CROSS_HARNESS_CODEX_MODEL_REQUIREMENTS=primary-codex-model \
    CROSS_HARNESS_CLAUDE_MODEL_REQUIREMENTS=primary-claude-model \
    CROSS_HARNESS_CLAUDE_ESCALATION_MODEL_REQUIREMENTS=escalation-claude-model \
    "$ROOT/validate-stage.sh" "$task_dir" PLAN
  assert_contains "$LAST_OUTPUT" "REVIEW -> PLAN allowed" "validate-stage accepts escalated Claude author in 06-过程记录.md"

  cat >"$task_dir/evidence/gates.json" <<'EOF'
{
  "design_review": {
    "status": "pass",
    "reviewer_model": "primary-codex-model",
    "author_model": "escalation-claude-model"
  }
}
EOF
  run_expect_status 0 env CROSS_HARNESS_CONFIG_REPO_ROOT="$CROSS_HARNESS_CONFIG_REPO_ROOT" \
    CROSS_HARNESS_CODEX_MODEL_REQUIREMENTS=primary-codex-model \
    CROSS_HARNESS_CLAUDE_MODEL_REQUIREMENTS=primary-claude-model \
    CROSS_HARNESS_CLAUDE_ESCALATION_MODEL_REQUIREMENTS=escalation-claude-model \
    "$ROOT/validate-stage.sh" "$task_dir" PLAN
  assert_contains "$LAST_OUTPUT" "REVIEW -> PLAN allowed" "validate-stage accepts escalated Claude author in gates.json"
}

test_bugfix_scope_guard_cleanup_unstick_dispatch() {
  # Bug 1a: scope-guard must block NotebookEdit (notebook_path) outside allowed scope
  local sg_dir="$TMP/scope-guard-test"
  mkdir -p "$sg_dir/allowed" "$sg_dir/forbidden"
  cat >"$sg_dir/.orca-scope.json" <<'EOF'
{"allowed": ["allowed/"]}
EOF
  run_expect_status 2 bash -c 'cd "$1" && printf "%s" "$2" | "$3"' _ \
    "$sg_dir" '{"tool_name":"NotebookEdit","tool_input":{"notebook_path":"forbidden/a.ipynb"}}' "$ROOT/scope-guard.sh"
  assert_contains "$LAST_OUTPUT" "SCOPE GUARD" "scope-guard blocks NotebookEdit outside allowed scope"

  # Bug 1b: scope-guard must block relative path traversal and symlink escapes
  run_expect_status 2 bash -c 'cd "$1" && printf "%s" "$2" | "$3"' _ \
    "$sg_dir" '{"tool_name":"Edit","tool_input":{"file_path":"allowed/../forbidden/x.py"}}' "$ROOT/scope-guard.sh"
  assert_contains "$LAST_OUTPUT" "SCOPE GUARD" "scope-guard normalizes relative traversal paths"

  printf 'secret\n' >"$sg_dir/forbidden/x.py"
  ln -s "$sg_dir/forbidden/x.py" "$sg_dir/allowed/link.py"
  run_expect_status 2 bash -c 'cd "$1" && printf "%s" "$2" | "$3"' _ \
    "$sg_dir" '{"tool_name":"Edit","tool_input":{"file_path":"allowed/link.py"}}' "$ROOT/scope-guard.sh"
  assert_contains "$LAST_OUTPUT" "SCOPE GUARD" "scope-guard blocks relative symlink escaping into forbidden dir"

  run_expect_status 2 env ORCA_SCOPE_FILE="$sg_dir/missing-scope.json" \
    bash -c 'printf "%s" "$1" | "$2"' _ \
    '{"tool_name":"Edit","tool_input":{"file_path":"allowed/ok.py"}}' "$ROOT/scope-guard.sh"
  assert_contains "$LAST_OUTPUT" "ORCA_SCOPE_FILE 不存在" "explicit missing ORCA_SCOPE_FILE fails closed"

  # Bug 1c: create-workers --scope-file wires ORCA_SCOPE_FILE into generated hook settings
  run_expect_status 0 env CROSS_HARNESS_CLAUDE_MODEL_STANDARD=test-claude-model \
    "$ROOT/create-workers.sh" --profile standard --roles reviewer --scope-file "$sg_dir/.orca-scope.json" --dry-run
  assert_contains "$(cat "$sg_dir/.orca-hooks-settings.json")" "ORCA_SCOPE_FILE=" \
    "create-workers wires ORCA_SCOPE_FILE into generated PreToolUse hook"

  # Bug 2: cleanup-worker allows .orca-scope.json and .orca-hooks-settings.json without blocking
  local cl_root="$TMP/cleanup-scope-files"
  local cl_repo="$cl_root/repo"
  local cl_wt="$cl_root/worker"
  local cl_log="$cl_root/orca.log"
  new_cleanup_repo "$cl_repo"
  new_cleanup_worktree "$cl_repo" "$cl_wt"
  printf '{"allowed":["src/"]}\n' >"$cl_wt/.orca-scope.json"
  printf '{"hooks":{}}\n' >"$cl_wt/.orca-hooks-settings.json"
  run_expect_status 0 env PATH="$TMP/bin:$PATH" \
    MOCK_ORCA_LOG="$cl_log" MOCK_ORCA_REPO="$cl_repo" MOCK_ORCA_DELETE_WORKTREE=1 \
    "$ROOT/cleanup-worker.sh" --worktree "$cl_wt" --merged-into main
  assert_contains "$LAST_OUTPUT" "DELETE: worker worktree removed" \
    "cleanup-worker allows internal .orca-scope.json and .orca-hooks-settings.json"
  assert_contains "$(cat "$cl_log")" "--force" \
    "cleanup-worker passes --force when internal orca scope files are present"

  # Bug 3: unstick-worker fixes missing leading '*' on *"t trust"* and validates missing spec file
  assert_contains "$(cat "$ROOT/unstick-worker.sh")" '*"t trust"*' \
    "unstick-worker glob matches 't trust' anywhere in output"
  run_expect_status 2 env MOCK_WORKER_OUTPUT="Ask Codex to do anything" PATH="$TMP/bin:$PATH" \
    "$ROOT/unstick-worker.sh" dispatch-test "$TMP/does-not-exist-spec.md"
  assert_contains "$LAST_OUTPUT" "spec file not found" \
    "unstick-worker rejects nonexistent spec file cleanly"

  # Bug 4: cross-harness-orca/SKILL.md must not document invalid 'dispatch-task.sh --inject'
  assert_not_contains "$(cat "$ROOT/../README.md")" "dispatch-task.sh --inject" \
    "SKILL.md does not instruct passing unsupported --inject to dispatch-task.sh"

  # Bug 5: dispatch-task.sh exact task_id match (must not match task_1 against task_10)
  run_expect_status 3 env MOCK_TERMINAL_READ="Your task ID is: task_10" PATH="$TMP/bin:$PATH" \
    "$ROOT/dispatch-task.sh" --task task_1 --terminal term_1 --verify-timeout-ms 1000
  assert_contains "$LAST_OUTPUT" "NOT observed" \
    "dispatch-task does not falsely match task_1 against task_10"

  run_expect_status 0 env MOCK_TERMINAL_READ="Your task ID is: task_1" PATH="$TMP/bin:$PATH" \
    "$ROOT/dispatch-task.sh" --task task_1 --terminal term_1 --verify-timeout-ms 1000
  assert_contains "$LAST_OUTPUT" "DISPATCH_VERIFIED" \
    "dispatch-task verifies exact task_1 match"

  # Bug 6: the Claude provider writes ~/.claude.json atomically via os.replace
  assert_contains "$(cat "$ROOT/providers/claude.sh")" "os.replace(" \
    "create-workers writes ~/.claude.json atomically"
}

test_await_worker_ack_and_braces_and_stop_workers() {
  # Bug A: await-worker must ack unmatched FIFO batch deliveryId even under set -e
  local ack_log="$TMP/await-ack.log"
  local mismatch_json='{"ok":true,"result":{"messages":[{"type":"worker_done","subject":"other","body":"","payload":"{\"taskId\":\"task_10\"}"}],"deliveryId":"batch-99"}}'
  run_expect_status 2 env MOCK_CHECK_JSON="$mismatch_json" MOCK_ORCA_LOG="$ack_log" PATH="$TMP/bin:$PATH" \
    "$ROOT/await-worker.sh" --timeout-ms 1 --match-taskid task_2
  assert_contains "$(cat "$ack_log" 2>/dev/null || true)" "--ack batch-99" \
    "await-worker explicitly acks unmatched deliveryId instead of dying early on set -e"

  # Bug B: await-worker must parse JSON payloads whose body contains unbalanced braces
  local brace_json='{"ok":true,"result":{"messages":[{"type":"worker_done","subject":"done","body":"parse error: unexpected { in Foo.java","payload":"{\"taskId\":\"task_1\"}"}],"deliveryId":"batch-100"}}'
  run_expect_status 0 env MOCK_CHECK_JSON="$brace_json" PATH="$TMP/bin:$PATH" \
    "$ROOT/await-worker.sh" --timeout-ms 1 --match-taskid task_1
  assert_contains "$LAST_OUTPUT" "unexpected { in Foo.java" \
    "await-worker handles unbalanced braces inside JSON string values"

  # Bug C: stop-workers supports closing a single worker (--implementer / --reviewer / --terminal)
  local stop_log="$TMP/stop-workers.log"
  run_expect_status 0 env MOCK_ORCA_LOG="$stop_log" PATH="$TMP/bin:$PATH" \
    "$ROOT/stop-workers.sh" --implementer term_impl
  assert_contains "$(cat "$stop_log" 2>/dev/null || true)" "--terminal term_impl" \
    "stop-workers allows closing only --implementer"

  : >"$stop_log"
  run_expect_status 0 env MOCK_ORCA_LOG="$stop_log" PATH="$TMP/bin:$PATH" \
    "$ROOT/stop-workers.sh" --terminal term_spec --terminal term_diag
  assert_contains "$(cat "$stop_log" 2>/dev/null || true)" "--terminal term_spec" \
    "stop-workers closes first --terminal handle"
  assert_contains "$(cat "$stop_log" 2>/dev/null || true)" "--terminal term_diag" \
    "stop-workers closes repeated --terminal handle"

  run_expect_status 2 env PATH="$TMP/bin:$PATH" "$ROOT/stop-workers.sh"
}

test_create_workers_handles_agent_prefixed_blocked_reasons() {
  local script="$ROOT/providers/codex.sh"
  local content
  content="$(cat "$script")"

  assert_contains "$content" "codex-update-prompt|agent-update-prompt" \
    "create-workers dismisses both legacy codex- and Orca 1.4 agent-update prompts"
  assert_contains "$content" "codex-trust-workspace|agent-trust-workspace" \
    "create-workers recognizes both workspace-trust prompt prefixes"
  assert_contains "$content" "codex-hooks-review-prompt|agent-hooks-review-prompt" \
    "create-workers recognizes both hooks-review prompt prefixes"
}

test_tiering_guardrails_and_backward_compatibility() {
  # 1. STANDARD + impact=I3 with design_review.status=skipped is REJECTED by validate-stage.sh
  local i3_dir="$TMP/task-tier-i3"
  mkdir -p "$i3_dir/evidence"
  cat >"$i3_dir/task_plan.md" <<'EOF'
task_id: T38-I3
workflow_tier: STANDARD
impact: I3
complexity: L1
current_stage: REVIEW
current_step: REVIEW.1
steps:
  REVIEW.1: { status: completed, artifacts: [], verification: null, notes: [] }
EOF
  cat >"$i3_dir/evidence/gates.json" <<'EOF'
{
  "design_review": {
    "status": "skipped",
    "user_confirmed": true
  }
}
EOF
  run_expect_status 2 "$ROOT/validate-stage.sh" "$i3_dir" PLAN
  assert_contains "$LAST_OUTPUT" "skipped is not allowed" "STANDARD + impact=I3 rejects design_review.status=skipped"

  # Also verify 06-过程记录.md loose grep fallback is disabled for impact=I3
  rm -f "$i3_dir/evidence/gates.json"
  cat >"$i3_dir/06-过程记录.md" <<'EOF'
- 用户确认跳过设计评审
EOF
  run_expect_status 2 env CROSS_HARNESS_CONFIG_REPO_ROOT="$CROSS_HARNESS_CONFIG_REPO_ROOT" \
    CROSS_HARNESS_CODEX_MODEL_REQUIREMENTS=test-reviewer-model \
    CROSS_HARNESS_CLAUDE_MODEL_REQUIREMENTS=test-author-model \
    "$ROOT/validate-stage.sh" "$i3_dir" PLAN

  # 2. STANDARD + impact=I3 with design_review.status=pass PASSES validate-stage.sh
  cat >"$i3_dir/evidence/gates.json" <<'EOF'
{
  "design_review": {
    "status": "pass",
    "reviewer_model": "test-reviewer-model",
    "author_model": "test-author-model"
  }
}
EOF
  run_expect_status 0 env CROSS_HARNESS_CONFIG_REPO_ROOT="$CROSS_HARNESS_CONFIG_REPO_ROOT" \
    CROSS_HARNESS_CODEX_MODEL_REQUIREMENTS=test-reviewer-model \
    CROSS_HARNESS_CLAUDE_MODEL_REQUIREMENTS=test-author-model \
    "$ROOT/validate-stage.sh" "$i3_dir" PLAN
  assert_contains "$LAST_OUTPUT" "REVIEW -> PLAN allowed" "STANDARD + impact=I3 passes with design_review.status=pass"

  # 3. STANDARD + complexity=L3 with design_review.status=skipped is REJECTED by validate-stage.sh
  local l3_dir="$TMP/task-tier-l3"
  mkdir -p "$l3_dir/evidence"
  cat >"$l3_dir/task_plan.md" <<'EOF'
task_id: T38-L3
workflow_tier: STANDARD
impact: I2
complexity: L3
current_stage: REVIEW
current_step: REVIEW.1
steps:
  REVIEW.1: { status: completed, artifacts: [], verification: null, notes: [] }
EOF
  cat >"$l3_dir/evidence/gates.json" <<'EOF'
{
  "design_review": {
    "status": "skipped",
    "user_confirmed": true
  }
}
EOF
  run_expect_status 2 "$ROOT/validate-stage.sh" "$l3_dir" PLAN
  assert_contains "$LAST_OUTPUT" "skipped is not allowed" "STANDARD + complexity=L3 rejects design_review.status=skipped"

  # 4. Active legacy STANDARD archive without tier metadata still requires review
  local legacy_std_dir="$TMP/task-tier-legacy-std"
  mkdir -p "$legacy_std_dir/evidence"
  cat >"$legacy_std_dir/task_plan.md" <<'EOF'
task_id: T38-LEGACY
workflow_tier: STANDARD
current_stage: REVIEW
current_step: REVIEW.1
steps:
  REVIEW.1: { status: completed, artifacts: [], verification: null, notes: [] }
EOF
  cat >"$legacy_std_dir/evidence/gates.json" <<'EOF'
{
  "design_review": {
    "status": "skipped",
    "user_confirmed": true
  }
}
EOF
  run_expect_status 2 "$ROOT/validate-stage.sh" "$legacy_std_dir" PLAN
  assert_contains "$LAST_OUTPUT" "skipped is not allowed" "Active legacy STANDARD blocks skipped design review"

  rm -f "$legacy_std_dir/evidence/gates.json"
  cat >"$legacy_std_dir/06-过程记录.md" <<'EOF'
- 用户确认跳过设计评审
EOF
  run_expect_status 2 "$ROOT/validate-stage.sh" "$legacy_std_dir" PLAN
  assert_contains "$LAST_OUTPUT" "requires a current design-review PASS" "Legacy confirmation alone cannot approve an active transition"

  # 5. validate-gates.sh emits WARN (exits 0) when workflow_tier=FULL with impact=I2 + complexity=L2
  local full_warn_dir="$TMP/task-gates-full-warn"
  mkdir -p "$full_warn_dir/evidence"
  cat >"$full_warn_dir/task_plan.md" <<'EOF'
task_id: T38-FULL-WARN
workflow_tier: FULL
impact: I2
complexity: L2
current_stage: TEST
EOF
  cat >"$full_warn_dir/evidence/gates.json" <<'EOF'
{
  "merged_smoke": { "status": "na" }
}
EOF
  run_expect_status 0 "$ROOT/validate-gates.sh" "$full_warn_dir"
  assert_contains "$LAST_OUTPUT" "[WARN]" "validate-gates emits WARN when FULL has impact=I2 + complexity=L2"
  assert_contains "$LAST_OUTPUT" "PASS(with WARN:" "validate-gates remains non-blocking (exit 0) for FULL over-classification WARN"

  # 6. validate-gates.sh emits WARN (exits 0) when workflow_tier=LIGHT touches Mapper.xml or .sql
  local light_sql_dir="$TMP/task-gates-light-sql"
  mkdir -p "$light_sql_dir/evidence"
  cat >"$light_sql_dir/task_plan.md" <<'EOF'
task_id: T38-LIGHT-SQL
workflow_tier: LIGHT
current_stage: TEST
artifacts:
  - src/main/resources/mapper/UserMapper.xml
EOF
  cat >"$light_sql_dir/evidence/gates.json" <<'EOF'
{
  "merged_smoke": { "status": "na" }
}
EOF
  run_expect_status 0 "$ROOT/validate-gates.sh" "$light_sql_dir"
  assert_contains "$LAST_OUTPUT" "[WARN]" "validate-gates emits WARN when LIGHT touches Mapper.xml"
  assert_contains "$LAST_OUTPUT" "PASS(with WARN:" "validate-gates remains non-blocking (exit 0) for LIGHT SQL/mapper WARN"

  # 7. validate-gates.sh stays silent when FULL matches I3+L3 or when impact/complexity keys are absent
  local full_ok_dir="$TMP/task-gates-full-ok"
  mkdir -p "$full_ok_dir/evidence"
  cat >"$full_ok_dir/task_plan.md" <<'EOF'
task_id: T38-FULL-OK
workflow_tier: FULL
impact: I3
complexity: L3
current_stage: TEST
EOF
  cat >"$full_ok_dir/evidence/gates.json" <<'EOF'
{
  "merged_smoke": { "status": "na" }
}
EOF
  run_expect_status 0 "$ROOT/validate-gates.sh" "$full_ok_dir"
  assert_not_contains "$LAST_OUTPUT" "[WARN]" "validate-gates stays silent when FULL has I3+L3"

  local full_legacy_dir="$TMP/task-gates-full-legacy"
  mkdir -p "$full_legacy_dir/evidence"
  cat >"$full_legacy_dir/task_plan.md" <<'EOF'
task_id: T38-FULL-LEGACY
workflow_tier: FULL
current_stage: TEST
EOF
  cat >"$full_legacy_dir/evidence/gates.json" <<'EOF'
{
  "merged_smoke": { "status": "na" }
}
EOF
  run_expect_status 0 "$ROOT/validate-gates.sh" "$full_legacy_dir"
  assert_not_contains "$LAST_OUTPUT" "[WARN]" "validate-gates stays silent when impact/complexity keys are absent"
}

test_watchdog_nudge_then_done_without_ack() {
  local wd_log="$TMP/watchdog-nudge.log"
  local marker="$TMP/watchdog-sent.marker"
  local done_json='{"ok":true,"result":{"messages":[{"type":"worker_done","subject":"done","body":"all good","payload":"{\"taskId\":\"task_wd_1\"}"}],"deliveryId":"batch-wd-1"}}'
  : >"$wd_log"
  rm -f "$marker"

  run_expect_status 0 env \
    PATH="$TMP/bin:$PATH" \
    MOCK_ORCA_LOG="$wd_log" \
    MOCK_TERMINAL_SEND_MARKER="$marker" \
    MOCK_PEEK_JSON='{"ok":true,"result":{"messages":[]}}' \
    MOCK_PEEK_AFTER_MARKER_JSON="$done_json" \
    MOCK_TERMINAL_READ=$'I will inspect the files now.\n❯ Ask Codex to do anything' \
    "$ROOT/watchdog-worker.sh" \
    --dispatch dispatch_wd_1 --task task_wd_1 \
    --max-nudges 3 --idle-grace-sec 0.2 --poll-sec 0.1 --timeout-ms 5000
  assert_contains "$LAST_OUTPUT" "WATCHDOG_AUTO_NUDGE: count=1/3 task=task_wd_1" \
    "watchdog sends auto-nudge on premature idle"
  assert_contains "$LAST_OUTPUT" "WATCHDOG_EVENT: worker_done task=task_wd_1" \
    "watchdog exits 0 when peek observes matching worker_done"
  local log_text
  log_text="$(cat "$wd_log")"
  assert_contains "$log_text" "terminal send --terminal term_test" \
    "watchdog nudges resolved worker terminal"
  assert_contains "$log_text" "--peek" \
    "watchdog uses non-destructive --peek check"
  assert_not_contains "$log_text" "--ack" \
    "watchdog NEVER calls --ack on Orca mailbox"
}

test_watchdog_exhausted_after_max_nudges() {
  local wd_log="$TMP/watchdog-exhaust.log"
  : >"$wd_log"

  run_expect_status 5 env \
    PATH="$TMP/bin:$PATH" \
    MOCK_ORCA_LOG="$wd_log" \
    MOCK_PEEK_JSON='{"ok":true,"result":{"messages":[]}}' \
    MOCK_TERMINAL_READ=$'Worked for 4s\n❯' \
    "$ROOT/watchdog-worker.sh" \
    --dispatch dispatch_wd_2 --task task_wd_2 \
    --max-nudges 2 --idle-grace-sec 0.1 --poll-sec 0.1 --timeout-ms 5000
  assert_contains "$LAST_OUTPUT" "WATCHDOG_EXHAUSTED: nudges=2 task=task_wd_2" \
    "watchdog exits 5 when max-nudges is exhausted"
  assert_contains "$LAST_OUTPUT" "WATCHDOG_AUTO_NUDGE: count=1/2" \
    "watchdog emits first nudge"
  assert_contains "$LAST_OUTPUT" "WATCHDOG_AUTO_NUDGE: count=2/2" \
    "watchdog emits second nudge"
}

test_watchdog_hard_error_immediate_bailout() {
  local err_log="$TMP/watchdog-harderr.log"
  : >"$err_log"

  run_expect_status 4 env \
    PATH="$TMP/bin:$PATH" \
    MOCK_ORCA_LOG="$err_log" \
    MOCK_PEEK_JSON='{"ok":true,"result":{"messages":[]}}' \
    MOCK_TERMINAL_READ=$'Blocked by workspace path restrictions outside cwd\n❯' \
    "$ROOT/watchdog-worker.sh" \
    --dispatch dispatch_wd_3 --task task_wd_3 \
    --max-nudges 3 --idle-grace-sec 0.1 --poll-sec 0.1 --timeout-ms 5000
  assert_contains "$LAST_OUTPUT" "WATCHDOG_HARD_ERROR:" \
    "watchdog exits 4 immediately on workspace path restrictions"
  assert_not_contains "$(cat "$err_log")" "terminal send" \
    "watchdog does not waste nudges on workspace path restrictions"

  : >"$err_log"
  run_expect_status 4 env \
    PATH="$TMP/bin:$PATH" \
    MOCK_ORCA_LOG="$err_log" \
    MOCK_PEEK_JSON='{"ok":true,"result":{"messages":[]}}' \
    MOCK_TERMINAL_READ="API returned 401 Unauthorized from upstream" \
    "$ROOT/watchdog-worker.sh" \
    --dispatch dispatch_wd_4 --task task_wd_4 \
    --max-nudges 3 --idle-grace-sec 0.1 --poll-sec 0.1 --timeout-ms 5000
  assert_contains "$LAST_OUTPUT" "WATCHDOG_HARD_ERROR:" \
    "watchdog exits 4 immediately on 401 Unauthorized"
  assert_not_contains "$(cat "$err_log")" "terminal send" \
    "watchdog does not waste nudges on 401 Unauthorized"
}

test_dispatch_watch_wiring_and_no_watchdog_fallback() {
  local dw_dir="$TMP/dw-wire"
  mkdir -p "$dw_dir"
  cp "$ROOT/dispatch-watch.sh" "$dw_dir/dispatch-watch.sh"
  cat >"$dw_dir/unstick-worker.sh" <<'MOCK'
#!/usr/bin/env bash
exit 0
MOCK
  cat >"$dw_dir/watchdog-worker.sh" <<'MOCK'
#!/usr/bin/env bash
echo "CALLED_WATCHDOG $*"
exit 5
MOCK
  cat >"$dw_dir/await-worker.sh" <<'MOCK'
#!/usr/bin/env bash
echo "CALLED_AWAIT $*"
exit 0
MOCK
  chmod +x "$dw_dir/unstick-worker.sh" "$dw_dir/watchdog-worker.sh" "$dw_dir/await-worker.sh"

  run_expect_status 5 "$dw_dir/dispatch-watch.sh" dispatch_1 task_1
  assert_contains "$LAST_OUTPUT" "CALLED_WATCHDOG --dispatch dispatch_1 --task task_1" \
    "dispatch-watch delegates to watchdog-worker by default and preserves exit 5"

  run_expect_status 0 "$dw_dir/dispatch-watch.sh" --no-watchdog dispatch_1 task_1
  assert_contains "$LAST_OUTPUT" "CALLED_AWAIT --timeout-ms 900000 --match-taskid task_1" \
    "dispatch-watch --no-watchdog falls back to await-worker"

  run_expect_status 5 "$dw_dir/dispatch-watch.sh" --keep-terminal dispatch_1 task_1
  assert_contains "$LAST_OUTPUT" "CALLED_WATCHDOG --dispatch dispatch_1 --task task_1 --keep-terminal" \
    "dispatch-watch forwards --keep-terminal to watchdog-worker"
}

test_watchdog_auto_close_on_worker_done_and_opt_out() {
  local ac_log="$TMP/watchdog-autoclose.log"

  # 1. Default worker_done auto-closes terminal
  : >"$ac_log"
  run_expect_status 0 env \
    PATH="$TMP/bin:$PATH" \
    MOCK_ORCA_LOG="$ac_log" \
    MOCK_PEEK_JSON='{"ok":true,"result":{"messages":[{"type":"worker_done","subject":"done","body":"ok","payload":"{\"taskId\":\"task_ac_1\"}"}]}}' \
    "$ROOT/watchdog-worker.sh" --dispatch dispatch_ac_1 --task task_ac_1 --poll-sec 0.1 --timeout-ms 3000
  assert_contains "$LAST_OUTPUT" "WATCHDOG_TERMINAL_CLOSED: terminal=term_test task=task_ac_1" \
    "watchdog logs terminal closure on worker_done by default"
  assert_contains "$(cat "$ac_log")" "terminal close --terminal term_test --json" \
    "watchdog invokes orca terminal close on worker_done by default"

  # 2. Default task_status=completed auto-closes terminal
  : >"$ac_log"
  run_expect_status 0 env \
    PATH="$TMP/bin:$PATH" \
    MOCK_ORCA_LOG="$ac_log" \
    MOCK_PEEK_JSON='{"ok":true,"result":{"messages":[]}}' \
    MOCK_TASK_LIST_JSON='{"ok":true,"result":{"tasks":[{"id":"task_ac_2","status":"completed"}]}}' \
    "$ROOT/watchdog-worker.sh" --dispatch dispatch_ac_2 --task task_ac_2 --poll-sec 0.1 --timeout-ms 3000
  assert_contains "$(cat "$ac_log")" "terminal close --terminal term_test --json" \
    "watchdog auto-closes terminal on task_status=completed"

  # 3. --keep-terminal prevents auto-close on worker_done
  : >"$ac_log"
  run_expect_status 0 env \
    PATH="$TMP/bin:$PATH" \
    MOCK_ORCA_LOG="$ac_log" \
    MOCK_PEEK_JSON='{"ok":true,"result":{"messages":[{"type":"worker_done","subject":"done","body":"ok","payload":"{\"taskId\":\"task_ac_3\"}"}]}}' \
    "$ROOT/watchdog-worker.sh" --dispatch dispatch_ac_3 --task task_ac_3 --keep-terminal --poll-sec 0.1 --timeout-ms 3000
  assert_not_contains "$(cat "$ac_log")" "terminal close" \
    "--keep-terminal skips terminal close on worker_done"

  # 4. ORCA_AUTO_CLOSE_ON_DONE=0 prevents auto-close on worker_done
  : >"$ac_log"
  run_expect_status 0 env \
    PATH="$TMP/bin:$PATH" \
    MOCK_ORCA_LOG="$ac_log" \
    ORCA_AUTO_CLOSE_ON_DONE=0 \
    MOCK_PEEK_JSON='{"ok":true,"result":{"messages":[{"type":"worker_done","subject":"done","body":"ok","payload":"{\"taskId\":\"task_ac_4\"}"}]}}' \
    "$ROOT/watchdog-worker.sh" --dispatch dispatch_ac_4 --task task_ac_4 --poll-sec 0.1 --timeout-ms 3000
  assert_not_contains "$(cat "$ac_log")" "terminal close" \
    "ORCA_AUTO_CLOSE_ON_DONE=0 skips terminal close on worker_done"

  # 5. question, escalation, and task_status=failed MUST NOT close terminal
  : >"$ac_log"
  run_expect_status 0 env \
    PATH="$TMP/bin:$PATH" \
    MOCK_ORCA_LOG="$ac_log" \
    MOCK_PEEK_JSON='{"ok":true,"result":{"messages":[{"type":"question","subject":"q","body":"need input","payload":"{\"taskId\":\"task_ac_5\"}"}]}}' \
    "$ROOT/watchdog-worker.sh" --dispatch dispatch_ac_5 --task task_ac_5 --poll-sec 0.1 --timeout-ms 3000
  assert_not_contains "$(cat "$ac_log")" "terminal close" \
    "watchdog keeps terminal open on question"

  : >"$ac_log"
  run_expect_status 0 env \
    PATH="$TMP/bin:$PATH" \
    MOCK_ORCA_LOG="$ac_log" \
    MOCK_PEEK_JSON='{"ok":true,"result":{"messages":[{"type":"escalation","subject":"esc","body":"blocked","payload":"{\"taskId\":\"task_ac_6\"}"}]}}' \
    "$ROOT/watchdog-worker.sh" --dispatch dispatch_ac_6 --task task_ac_6 --poll-sec 0.1 --timeout-ms 3000
  assert_not_contains "$(cat "$ac_log")" "terminal close" \
    "watchdog keeps terminal open on escalation"

  : >"$ac_log"
  run_expect_status 0 env \
    PATH="$TMP/bin:$PATH" \
    MOCK_ORCA_LOG="$ac_log" \
    MOCK_PEEK_JSON='{"ok":true,"result":{"messages":[]}}' \
    MOCK_TASK_LIST_JSON='{"ok":true,"result":{"tasks":[{"id":"task_ac_7","status":"failed"}]}}' \
    "$ROOT/watchdog-worker.sh" --dispatch dispatch_ac_7 --task task_ac_7 --poll-sec 0.1 --timeout-ms 3000
  assert_not_contains "$(cat "$ac_log")" "terminal close" \
    "watchdog keeps terminal open on task_status=failed"
}

test_dispatch_task_verifies_active_markers_and_create_task_discipline() {
  run_expect_status 0 env \
    MOCK_TERMINAL_READ=$'• Explored 3 files\n• Working (2s • esc to interrupt)' \
    PATH="$TMP/bin:$PATH" \
    "$ROOT/dispatch-task.sh" --task task_1 --terminal term_1 --verify-timeout-ms 1000
  assert_contains "$LAST_OUTPUT" "DISPATCH_VERIFIED" \
    "dispatch-task verifies landing when active execution markers appear after long spec scroll"

  local spec_file="$TMP/create-task-spec.md"
  local ct_log="$TMP/create-task.log"
  printf 'Implement widget X\n' >"$spec_file"
  : >"$ct_log"
  run_expect_status 0 env MOCK_ORCA_LOG="$ct_log" PATH="$TMP/bin:$PATH" \
    "$ROOT/create-task.sh" --title "Widget X" --spec-file "$spec_file"
  assert_contains "$(cat "$ct_log")" "[执行纪律]" \
    "create-task prepends anti-plan-only execution discipline rule"

  : >"$ct_log"
  run_expect_status 0 env MOCK_ORCA_LOG="$ct_log" PATH="$TMP/bin:$PATH" \
    "$ROOT/create-task.sh" --title "Widget X Raw" --spec-file "$spec_file" --raw-spec
  assert_not_contains "$(cat "$ct_log")" "[执行纪律]" \
    "create-task --raw-spec skips prepending execution discipline rule"
}

test_create_workers_cwd_preserves_model() {
  run_expect_status 0 env \
    CROSS_HARNESS_CODEX_MODEL_STANDARD=configured-codex-model \
    CROSS_HARNESS_CLAUDE_MODEL_STANDARD=configured-claude-model \
    "$ROOT/create-workers.sh" --profile standard --roles both --cwd /tmp/target-repo --dry-run
  assert_contains "$LAST_OUTPUT" '"cwd": "/tmp/target-repo"' \
    "create-workers --cwd records cwd in JSON output"
  assert_contains "$LAST_OUTPUT" "-C /tmp/target-repo" \
    "create-workers --cwd injects -C into Codex command"
  assert_contains "$LAST_OUTPUT" "--model configured-codex-model" \
    "create-workers --cwd preserves exact configured Codex model"
  assert_contains "$LAST_OUTPUT" "cd /tmp/target-repo && " \
    "create-workers --cwd prefixes Claude command with cd"
  assert_contains "$LAST_OUTPUT" "--model configured-claude-model" \
    "create-workers --cwd preserves exact configured Claude model"
}

test_worker_stop_hook_and_wiring() {
  local hook="$ROOT/worker-stop-hook.sh"
  local guard_dir="$TMP/stop-hook-guard"
  local log_file="$TMP/stop-hook-orca.log"
  mkdir -p "$guard_dir"

  # 1. Manual session guard (ORCA_CROSS_HARNESS_WORKER unset): returns {} exit 0 without calling orca
  : >"$log_file"
  run_expect_status 0 env -u ORCA_CROSS_HARNESS_WORKER ORCA_WORKER_GUARD_DIR="$guard_dir" \
    MOCK_ORCA_LOG="$log_file" PATH="$TMP/bin:$PATH" \
    bash -c 'printf "%s" "$1" | "$2"' _ '{"hook_event_name":"Stop","last_assistant_message":"done"}' "$hook"
  assert_contains "$LAST_OUTPUT" "{}" "manual session returns empty JSON object"
  assert_not_contains "$(cat "$log_file")" "check" "manual session does not call orca check"
  assert_not_contains "$(cat "$log_file")" "send" "manual session does not call orca send"

  # 2. Proper completion (check --all contains worker_done for taskId): returns {}, cleans guard file, never calls --ack or send
  local done_guard="$guard_dir/wk_done.json"
  printf '{"taskId":"task_done_1","terminal":"term_done","runId":"run_done","nudges":0,"escalated":false}\n' >"$done_guard"
  : >"$log_file"
  run_expect_status 0 env ORCA_CROSS_HARNESS_WORKER=1 ORCA_WORKER_GUARD_ID=wk_done ORCA_WORKER_GUARD_DIR="$guard_dir" \
    MOCK_ORCA_LOG="$log_file" \
    MOCK_CHECK_ALL_JSON='{"ok":true,"result":{"messages":[{"type":"worker_done","payload":{"taskId":"task_done_1","outcome":"succeeded"}}]}}' \
    PATH="$TMP/bin:$PATH" \
    bash -c 'printf "%s" "$1" | "$2"' _ '{"hook_event_name":"Stop","last_assistant_message":"sent worker_done"}' "$hook"
  assert_contains "$LAST_OUTPUT" "{}" "completed task allows stop with {}"
  if [[ -e "$done_guard" ]]; then
    fail "completed task removes guard file"
  fi
  assert_contains "$(cat "$log_file")" "check --run run_done --all" "completed check uses read-only --all"
  assert_not_contains "$(cat "$log_file")" "--ack" "stop hook never calls --ack"
  assert_not_contains "$(cat "$log_file")" "send " "completed task does not send escalation"

  # 3. Premature stop #1 & #2 (nudges < 2, no worker_done): blocks stop with continuation prompt, increments nudges, no escalation
  local nudge_guard="$guard_dir/wk_nudge.json"
  printf '{"taskId":"task_nudge_1","terminal":"term_nudge","runId":"run_nudge","nudges":0,"escalated":false}\n' >"$nudge_guard"
  : >"$log_file"
  run_expect_status 0 env ORCA_CROSS_HARNESS_WORKER=1 ORCA_WORKER_GUARD_ID=wk_nudge ORCA_WORKER_GUARD_DIR="$guard_dir" \
    MOCK_ORCA_LOG="$log_file" PATH="$TMP/bin:$PATH" \
    bash -c 'printf "%s" "$1" | "$2"' _ '{"hook_event_name":"Stop","last_assistant_message":"I will check next"}' "$hook"
  assert_contains "$LAST_OUTPUT" '"decision": "block"' "premature stop #1 blocks stop"
  assert_contains "$LAST_OUTPUT" "taskId=task_nudge_1" "premature stop #1 prompt includes taskId"
  assert_contains "$(cat "$nudge_guard")" '"nudges": 1' "premature stop #1 increments nudges to 1"
  assert_not_contains "$(cat "$log_file")" "send " "premature stop #1 does not escalate yet"

  run_expect_status 0 env ORCA_CROSS_HARNESS_WORKER=1 ORCA_WORKER_GUARD_ID=wk_nudge ORCA_WORKER_GUARD_DIR="$guard_dir" \
    MOCK_ORCA_LOG="$log_file" PATH="$TMP/bin:$PATH" \
    bash -c 'printf "%s" "$1" | "$2"' _ '{"hook_event_name":"Stop","last_assistant_message":"still thinking"}' "$hook"
  assert_contains "$LAST_OUTPUT" '"decision": "block"' "premature stop #2 blocks stop"
  assert_contains "$(cat "$nudge_guard")" '"nudges": 2' "premature stop #2 increments nudges to 2"
  assert_not_contains "$(cat "$log_file")" "send " "premature stop #2 does not escalate yet"

  # 4. Premature stop #3 (nudges == 2, still no worker_done): sends escalation with taskId and snippet, marks escalated=true, returns {}
  run_expect_status 0 env ORCA_CROSS_HARNESS_WORKER=1 ORCA_WORKER_GUARD_ID=wk_nudge ORCA_WORKER_GUARD_DIR="$guard_dir" \
    MOCK_ORCA_LOG="$log_file" PATH="$TMP/bin:$PATH" \
    bash -c 'printf "%s" "$1" | "$2"' _ '{"hook_event_name":"Stop","last_assistant_message":"final silent stop snippet"}' "$hook"
  assert_contains "$LAST_OUTPUT" "{}" "premature stop #3 allows stop after escalating"
  assert_contains "$(cat "$log_file")" "send " "premature stop #3 calls orca orchestration send"
  assert_contains "$(cat "$log_file")" "--type escalation" "premature stop #3 sends escalation"
  assert_contains "$(cat "$log_file")" "task_nudge_1" "premature stop #3 escalation includes taskId"
  assert_contains "$(cat "$log_file")" "final silent stop snippet" "premature stop #3 escalation includes last message snippet"
  assert_contains "$(cat "$nudge_guard")" '"escalated": true' "premature stop #3 marks guard escalated=true"

  # 5. Hard error (401 Unauthorized in last_assistant_message): skips blocking, immediately sends escalation on first stop
  local err_guard="$guard_dir/wk_err.json"
  printf '{"taskId":"task_err_1","terminal":"term_err","runId":"run_err","nudges":0,"escalated":false}\n' >"$err_guard"
  : >"$log_file"
  run_expect_status 0 env ORCA_CROSS_HARNESS_WORKER=1 ORCA_WORKER_GUARD_ID=wk_err ORCA_WORKER_GUARD_DIR="$guard_dir" \
    MOCK_ORCA_LOG="$log_file" PATH="$TMP/bin:$PATH" \
    bash -c 'printf "%s" "$1" | "$2"' _ '{"hook_event_name":"Stop","last_assistant_message":"Error: 401 Unauthorized from upstream"}' "$hook"
  assert_contains "$LAST_OUTPUT" "{}" "hard error allows stop immediately with {}"
  assert_not_contains "$LAST_OUTPUT" '"block"' "hard error skips auto-continue block"
  assert_contains "$(cat "$log_file")" "--type escalation" "hard error sends escalation immediately"
  assert_contains "$(cat "$log_file")" "task_err_1" "hard error escalation includes taskId"
  assert_contains "$(cat "$err_guard")" '"escalated": true' "hard error marks guard escalated=true"

  # 6. create-workers.sh --dry-run wiring + reviewer allowlist + dispatch-task.sh guard file creation
  run_expect_status 0 env \
    CROSS_HARNESS_CODEX_MODEL_STANDARD=configured-codex-model \
    CROSS_HARNESS_CLAUDE_MODEL_STANDARD=configured-claude-model \
    ORCA_WORKER_GUARD_DIR="$guard_dir" \
    "$ROOT/create-workers.sh" --profile standard --roles both --dry-run
  assert_contains "$LAST_OUTPUT" "ORCA_CROSS_HARNESS_WORKER=1" "create-workers wires ORCA_CROSS_HARNESS_WORKER=1"
  assert_contains "$LAST_OUTPUT" "ORCA_WORKER_PROVIDER=claude" "create-workers wires ORCA_WORKER_PROVIDER=claude"
  assert_contains "$LAST_OUTPUT" "ORCA_WORKER_PROVIDER=codex" "create-workers wires ORCA_WORKER_PROVIDER=codex"
  assert_contains "$LAST_OUTPUT" "CODEX_HOME=" "create-workers wires isolated CODEX_HOME for Codex"
  assert_contains "$LAST_OUTPUT" "--settings " "create-workers wires --settings for Claude"
  assert_contains "$LAST_OUTPUT" "Bash(bash -n:*)" "create-workers reviewer allowlist includes Bash(bash -n:*)"
  assert_contains "$LAST_OUTPUT" "Bash(./test-scripts.sh*)" "create-workers reviewer allowlist includes Bash(./test-scripts.sh*)"
  assert_contains "$LAST_OUTPUT" "Bash(git -C:*)" "create-workers reviewer allowlist includes Bash(git -C:*)"
  assert_contains "$LAST_OUTPUT" "--model configured-codex-model" "create-workers preserves Codex model"
  assert_contains "$LAST_OUTPUT" "--model configured-claude-model" "create-workers preserves Claude model"

  # dispatch-task writes guard state JSON using by-terminal mapping and dispatch runId
  mkdir -p "$guard_dir/by-terminal"
  printf 'wk_mapped_1\n' >"$guard_dir/by-terminal/term_disp_1"
  run_expect_status 0 env \
    ORCA_WORKER_GUARD_DIR="$guard_dir" \
    MOCK_TERMINAL_READ="Your task ID is: task_disp_1" \
    MOCK_DISPATCH_JSON='{"ok":true,"result":{"runId":"run_disp_99"}}' \
    PATH="$TMP/bin:$PATH" \
    "$ROOT/dispatch-task.sh" --task task_disp_1 --terminal term_disp_1 --verify-timeout-ms 1000
  assert_contains "$(cat "$guard_dir/wk_mapped_1.json")" '"taskId": "task_disp_1"' "dispatch-task writes guard file by mapped guard_id"
  assert_contains "$(cat "$guard_dir/wk_mapped_1.json")" '"runId": "run_disp_99"' "dispatch-task records runId in guard file"
  assert_contains "$(cat "$guard_dir/term_disp_1.json")" '"taskId": "task_disp_1"' "dispatch-task writes fallback guard file by terminal"
}

test_create_workers_codex_shared_home_and_hooks_review_trust() {
  local guard_dir="$TMP/codex-shared-guard"
  local log_file="$TMP/codex-hooks-review.log"
  local send_marker="$TMP/codex-hooks-review.sent"
  local wt_dir="$TMP/wt-hooks-review"
  mkdir -p "$guard_dir" "$wt_dir"

  # 1. --dry-run uses shared CODEX_HOME while keeping unique ORCA_WORKER_GUARD_ID
  run_expect_status 0 env \
    CROSS_HARNESS_CODEX_MODEL_STANDARD=test-codex-model \
    ORCA_WORKER_GUARD_DIR="$guard_dir" \
    "$ROOT/create-workers.sh" --profile standard --roles implementer --dry-run
  assert_contains "$LAST_OUTPUT" "CODEX_HOME=$guard_dir/codex-home-shared" \
    "create-workers wires shared CODEX_HOME directory"
  assert_contains "$LAST_OUTPUT" "ORCA_WORKER_GUARD_ID=wk_" \
    "create-workers keeps unique ORCA_WORKER_GUARD_ID"

  # 2. Empty blockedReason + Codex 0.172.0 'Hooks need review' screen sends '2' + Enter and succeeds
  : >"$log_file"
  rm -f "$send_marker"
  run_expect_status 0 env \
    PATH="$TMP/bin:$PATH" \
    CROSS_HARNESS_CODEX_MODEL_STANDARD=test-codex-model \
    ORCA_WORKER_GUARD_DIR="$guard_dir" \
    MOCK_ORCA_LOG="$log_file" \
    MOCK_TERMINAL_SEND_MARKER="$send_marker" \
    MOCK_TERMINAL_WAIT_JSON='{"ok":true,"result":{"wait":{"satisfied":false,"blockedReason":""}}}' \
    MOCK_TERMINAL_WAIT_AFTER_SEND_JSON='{"ok":true,"result":{"wait":{"satisfied":true,"blockedReason":null}}}' \
    MOCK_TERMINAL_READ=$'Hooks need review\n1. Skip for now\n2. Trust all and continue\nenter confirm · esc skip' \
    "$ROOT/create-workers.sh" --profile standard --roles implementer --worktree "path:$wt_dir" --skip-preflight
  local hooks_fallback_log
  hooks_fallback_log="$(cat "$log_file")"
  assert_contains "$LAST_OUTPUT" '"ok": true' "create-workers succeeds after trusting Codex 0.172.0 hooks screen"
  assert_contains "$hooks_fallback_log" $'terminal terminal send --terminal term_mock_1 --text 2 --json\nterminal terminal send --terminal term_mock_1 --enter --json' \
    "create-workers sends two-step 2 then enter for Codex 0.172.0 Hooks need review"
  assert_not_contains "$hooks_fallback_log" "--text 2 --enter" \
    "create-workers never sends combined --text 2 --enter on Hooks need review fallback"
  assert_not_contains "$hooks_fallback_log" "--text t" \
    "create-workers does not send legacy t on Codex 0.172.0 Hooks need review"

  # 3. agent-hooks-review-prompt with 'Trust all and continue' also sends two-step '2' then Enter immediately on round 1
  : >"$log_file"
  rm -f "$send_marker"
  local hooks_json="$guard_dir/codex-home-shared/hooks.json"
  local before_stat
  before_stat="$(python3 -c 'import os,sys; print(f"{s.st_ino}:{s.st_mtime_ns}" if os.path.exists(sys.argv[1]) and (s:=os.stat(sys.argv[1])) else "missing")' "$hooks_json")"
  run_expect_status 0 env \
    PATH="$TMP/bin:$PATH" \
    CROSS_HARNESS_CODEX_MODEL_STANDARD=test-codex-model \
    ORCA_WORKER_GUARD_DIR="$guard_dir" \
    MOCK_ORCA_LOG="$log_file" \
    MOCK_TERMINAL_SEND_MARKER="$send_marker" \
    MOCK_TERMINAL_WAIT_JSON='{"ok":true,"result":{"wait":{"satisfied":false,"blockedReason":"agent-hooks-review-prompt"}}}' \
    MOCK_TERMINAL_WAIT_AFTER_SEND_JSON='{"ok":true,"result":{"wait":{"satisfied":true,"blockedReason":null}}}' \
    MOCK_TERMINAL_READ=$'Hooks need review\n2. Trust all and continue\nenter confirm' \
    "$ROOT/create-workers.sh" --profile standard --roles implementer --worktree "path:$wt_dir" --skip-preflight
  local after_stat
  after_stat="$(python3 -c 'import os,sys; print(f"{s.st_ino}:{s.st_mtime_ns}" if os.path.exists(sys.argv[1]) and (s:=os.stat(sys.argv[1])) else "missing")' "$hooks_json")"
  if [[ "$before_stat" == "missing" || "$before_stat" != "$after_stat" ]]; then
    fail "prepare_codex_guard_home rewrote byte-identical hooks.json ($before_stat -> $after_stat)"
  fi
  local hooks_prompt_log
  hooks_prompt_log="$(cat "$log_file")"
  assert_contains "$hooks_prompt_log" $'terminal terminal send --terminal term_mock_1 --text 2 --json\nterminal terminal send --terminal term_mock_1 --enter --json' \
    "create-workers sends two-step 2 then enter immediately on round 1 for agent-hooks-review-prompt"
  assert_not_contains "$hooks_prompt_log" "--text 2 --enter" \
    "create-workers never sends combined --text 2 --enter on agent-hooks-review-prompt"
  assert_not_contains "$hooks_prompt_log" "--text t" \
    "create-workers skips legacy t on round 1 when screen shows Trust all and continue"

  # 4. agent-update-prompt and Update available fallback send two-step '2' then Enter (never combined --text 2 --enter)
  : >"$log_file"
  rm -f "$send_marker"
  run_expect_status 0 env \
    PATH="$TMP/bin:$PATH" \
    CROSS_HARNESS_CODEX_MODEL_STANDARD=test-codex-model \
    ORCA_WORKER_GUARD_DIR="$guard_dir" \
    MOCK_ORCA_LOG="$log_file" \
    MOCK_TERMINAL_SEND_MARKER="$send_marker" \
    MOCK_TERMINAL_WAIT_JSON='{"ok":true,"result":{"wait":{"satisfied":false,"blockedReason":"agent-update-prompt"}}}' \
    MOCK_TERMINAL_WAIT_AFTER_SEND_JSON='{"ok":true,"result":{"wait":{"satisfied":true,"blockedReason":null}}}' \
    "$ROOT/create-workers.sh" --profile standard --roles implementer --worktree "path:$wt_dir" --skip-preflight
  local update_prompt_log
  update_prompt_log="$(cat "$log_file")"
  assert_contains "$update_prompt_log" $'terminal terminal send --terminal term_mock_1 --text 2 --json\nterminal terminal send --terminal term_mock_1 --enter --json' \
    "create-workers sends two-step 2 then enter for agent-update-prompt"
  assert_not_contains "$update_prompt_log" "--text 2 --enter" \
    "create-workers never sends combined --text 2 --enter on agent-update-prompt"

  : >"$log_file"
  rm -f "$send_marker"
  run_expect_status 0 env \
    PATH="$TMP/bin:$PATH" \
    CROSS_HARNESS_CODEX_MODEL_STANDARD=test-codex-model \
    ORCA_WORKER_GUARD_DIR="$guard_dir" \
    MOCK_ORCA_LOG="$log_file" \
    MOCK_TERMINAL_SEND_MARKER="$send_marker" \
    MOCK_TERMINAL_WAIT_JSON='{"ok":true,"result":{"wait":{"satisfied":false,"blockedReason":""}}}' \
    MOCK_TERMINAL_WAIT_AFTER_SEND_JSON='{"ok":true,"result":{"wait":{"satisfied":true,"blockedReason":null}}}' \
    MOCK_TERMINAL_READ=$'Update available!\n1. Update now\n2. Skip' \
    "$ROOT/create-workers.sh" --profile standard --roles implementer --worktree "path:$wt_dir" --skip-preflight
  local update_fallback_log
  update_fallback_log="$(cat "$log_file")"
  assert_contains "$update_fallback_log" $'terminal terminal send --terminal term_mock_1 --text 2 --json\nterminal terminal send --terminal term_mock_1 --enter --json' \
    "create-workers sends two-step 2 then enter for Update available screen fallback"
  assert_not_contains "$update_fallback_log" "--text 2 --enter" \
    "create-workers never sends combined --text 2 --enter on Update available fallback"
}

test_create_task_metadata_and_idempotency() {
  local spec_file="$TMP/meta-spec.md"
  local ct_log="$TMP/meta-create-task.log"
  printf 'Implement deterministic metadata\n' >"$spec_file"

  : >"$ct_log"
  run_expect_status 0 env MOCK_ORCA_LOG="$ct_log" PATH="$TMP/bin:$PATH" \
    "$ROOT/create-task.sh" \
    --title "Review occupancy detail" \
    --spec-file "$spec_file" \
    --repo sample-service \
    --branch feature/demo \
    --group BUG-01 \
    --group-title "占用明细" \
    --stage review
  local explicit_log
  explicit_log="$(cat "$ct_log")"
  assert_contains "$explicit_log" "[执行纪律]" \
    "create-task with metadata still prepends execution discipline"
  if ! python3 - "$explicit_log" <<'PY'
import json, re, sys
text = sys.argv[1]
m = re.search(r'--spec <!-- orca-meta: (\{[^\n]+\}) -->$', text, re.MULTILINE)
assert m, f"missing orca-meta line in:\n{text}"
meta = json.loads(m.group(1))
expected = {
    "repo": "sample-service",
    "branch": "feature/demo",
    "group": "BUG-01",
    "groupTitle": "占用明细",
    "stage": "review",
}
assert meta == expected, f"expected {expected}, got {meta}"
assert '"groupTitle":"占用明细"' in m.group(1), f"expected unescaped compact UTF-8 JSON: {m.group(1)}"
meta_pos = text.index("<!-- orca-meta:")
disc_pos = text.index("[执行纪律]")
body_pos = text.index("Implement deterministic metadata")
assert meta_pos < disc_pos < body_pos, "expected order: orca-meta -> discipline -> body"
PY
  then
    fail "create-task explicit metadata JSON, UTF-8 compactness, and header ordering"
  fi

  local temp_repo="$TMP/auto-detect-repo"
  mkdir -p "$temp_repo"
  git -C "$temp_repo" init -q
  git -C "$temp_repo" checkout -q -b feat/auto-meta
  : >"$ct_log"
  run_expect_status 0 bash -c '
    cd "$1"
    MOCK_ORCA_LOG="$2" PATH="$3:$PATH" "$4/create-task.sh" \
      --title "Auto detect task" \
      --display-name "自动识别标题" \
      --group T038 \
      --stage implement \
      --spec-file "$5"
  ' _ "$temp_repo" "$ct_log" "$TMP/bin" "$ROOT" "$spec_file"
  local autodetect_log
  autodetect_log="$(cat "$ct_log")"
  if ! python3 - "$autodetect_log" <<'PY'
import json, re, sys
text = sys.argv[1]
m = re.search(r'--spec <!-- orca-meta: (\{[^\n]+\}) -->$', text, re.MULTILINE)
assert m, f"missing orca-meta in:\n{text}"
meta = json.loads(m.group(1))
expected = {
    "repo": "auto-detect-repo",
    "branch": "feat/auto-meta",
    "group": "T038",
    "groupTitle": "自动识别标题",
    "stage": "implement",
}
assert meta == expected, f"expected {expected}, got {meta}"
PY
  then
    fail "create-task auto-detects repo and branch in temp git repo and defaults groupTitle to display-name"
  fi

  local other_repo="$TMP/other-target-repo"
  mkdir -p "$other_repo"
  git -C "$other_repo" init -q
  git -C "$other_repo" checkout -q -b fix/cross-cwd
  : >"$ct_log"
  run_expect_status 0 bash -c '
    cd "$1"
    MOCK_ORCA_LOG="$2" PATH="$3:$PATH" "$4/create-task.sh" \
      --title "Cross repo task" \
      --cwd "$5" \
      --group BUG-02 \
      --stage design \
      --spec-file "$6"
  ' _ "$temp_repo" "$ct_log" "$TMP/bin" "$ROOT" "$other_repo" "$spec_file"
  local cwd_log
  cwd_log="$(cat "$ct_log")"
  if ! python3 - "$cwd_log" <<'PY'
import json, re, sys
text = sys.argv[1]
m = re.search(r'--spec <!-- orca-meta: (\{[^\n]+\}) -->$', text, re.MULTILINE)
assert m, f"missing orca-meta in:\n{text}"
meta = json.loads(m.group(1))
expected = {
    "repo": "other-target-repo",
    "branch": "fix/cross-cwd",
    "group": "BUG-02",
    "groupTitle": "Cross repo task",
    "stage": "design",
}
assert meta == expected, f"expected {expected}, got {meta}"
PY
  then
    fail "create-task --cwd auto-detects target repo and branch instead of caller cwd"
  fi

  local non_git_dir="$TMP/non-git-dir"
  mkdir -p "$non_git_dir"
  : >"$ct_log"
  run_expect_status 0 env MOCK_ORCA_LOG="$ct_log" PATH="$TMP/bin:$PATH" \
    "$ROOT/create-task.sh" \
    --title "Non git task" \
    --cwd "$non_git_dir" \
    --spec-file "$spec_file"
  assert_not_contains "$(cat "$ct_log")" "<!-- orca-meta:" \
    "create-task omits orca-meta when no metadata fields are non-empty"

  : >"$ct_log"
  run_expect_status 0 env MOCK_ORCA_LOG="$ct_log" PATH="$TMP/bin:$PATH" \
    "$ROOT/create-task.sh" \
    --title "Raw spec task" \
    --spec-file "$spec_file" \
    --repo sample-service \
    --branch feature/demo \
    --group BUG-01 \
    --stage review \
    --raw-spec
  local raw_log
  raw_log="$(cat "$ct_log")"
  assert_not_contains "$raw_log" "<!-- orca-meta:" \
    "create-task --raw-spec omits orca-meta header"
  assert_not_contains "$raw_log" "[执行纪律]" \
    "create-task --raw-spec omits execution discipline"

  local existing_meta_spec="$TMP/existing-meta-spec.md"
  cat >"$existing_meta_spec" <<'EOF'
<!-- orca-meta: {"repo":"custom","group":"KEEP"} -->
Spec already has metadata
EOF
  : >"$ct_log"
  run_expect_status 0 env MOCK_ORCA_LOG="$ct_log" PATH="$TMP/bin:$PATH" \
    "$ROOT/create-task.sh" \
    --title "Idempotent task" \
    --spec-file "$existing_meta_spec" \
    --repo sample-service \
    --branch feature/demo \
    --group NEW-GROUP \
    --stage review
  local idem_log
  idem_log="$(cat "$ct_log")"
  if ! python3 - "$idem_log" <<'PY'
import sys
text = sys.argv[1]
assert text.count("<!-- orca-meta:") == 1, f"expected 1 orca-meta header, got {text.count('<!-- orca-meta:')}"
assert '"repo":"custom"' in text and '"group":"KEEP"' in text, "existing orca-meta must be preserved"
assert '"group":"NEW-GROUP"' not in text, "must not inject second orca-meta header"
PY
  then
    fail "create-task does not duplicate existing orca-meta header"
  fi
}

test_antigravity_tui_markers() {
  # Real screens captured from an agy worker in an Orca terminal (busy: braille spinner line; idle: empty ">" prompt).
  local busy=$'  send 发送 worker_done，body 写三步各自的一行结果。\n\n⣟  Running command...'
  local idle=$'  已完成 git log。\n\n────────────────────────────────────────────────────────────\n>\n'

  # startup gate: a busy agy worker counts as started (no "Working" / "esc to interrupt" on its TUI)
  run_expect_status 0 env MOCK_WORKER_OUTPUT="$busy" PATH="$TMP/bin:$PATH" \
    "$ROOT/unstick-worker.sh" dispatch-test
  assert_contains "$LAST_OUTPUT" "STATE: working" "unstick-worker recognises the agy busy spinner"

  # startup gate: an idle agy prompt after a failed injection gets the spec injected once
  local spec="$TMP/agy-unstick-spec.md" log="$TMP/agy-unstick.log"
  printf 'do the task\n' >"$spec"
  : >"$log"
  run_expect_status 2 env MOCK_WORKER_OUTPUT="$idle" MOCK_ORCA_LOG="$log" PATH="$TMP/bin:$PATH" \
    "$ROOT/unstick-worker.sh" dispatch-test "$spec"
  assert_contains "$LAST_OUTPUT" "STATE: spec injected" "unstick-worker injects the spec into an idle agy prompt"
  assert_contains "$(cat "$log")" "terminal send --terminal term_test" "spec is typed into the agy terminal"

  # dispatch-task: landing is verified from the spinner even when the task id scrolled out
  run_expect_status 0 env MOCK_TERMINAL_READ="$busy" PATH="$TMP/bin:$PATH" \
    "$ROOT/dispatch-task.sh" --task task_not_visible --terminal term_1 --verify-timeout-ms 1000
  assert_contains "$LAST_OUTPUT" "DISPATCH_VERIFIED" "dispatch-task treats the agy spinner as an active marker"

  # watchdog: busy agy worker is never nudged; idle prompt without worker_done is
  local wd_log="$TMP/agy-watchdog-busy.log"
  : >"$wd_log"
  run_expect_status 2 env PATH="$TMP/bin:$PATH" MOCK_ORCA_LOG="$wd_log" \
    MOCK_PEEK_JSON='{"ok":true,"result":{"messages":[]}}' MOCK_TERMINAL_READ="$busy" \
    "$ROOT/watchdog-worker.sh" --dispatch dispatch_agy_1 --task task_agy_w1 \
    --max-nudges 3 --idle-grace-sec 0.2 --poll-sec 0.1 --timeout-ms 1500
  assert_not_contains "$LAST_OUTPUT" "WATCHDOG_AUTO_NUDGE" "busy agy worker is not nudged"

  local marker="$TMP/agy-wd.marker" done_json
  done_json='{"ok":true,"result":{"messages":[{"type":"worker_done","subject":"done","body":"ok","payload":"{\"taskId\":\"task_agy_w2\"}"}],"deliveryId":"batch-agy-1"}}'
  rm -f "$marker"
  run_expect_status 0 env PATH="$TMP/bin:$PATH" MOCK_ORCA_LOG="$wd_log" MOCK_TERMINAL_SEND_MARKER="$marker" \
    MOCK_PEEK_JSON='{"ok":true,"result":{"messages":[]}}' MOCK_PEEK_AFTER_MARKER_JSON="$done_json" \
    MOCK_TERMINAL_READ="$idle" \
    "$ROOT/watchdog-worker.sh" --dispatch dispatch_agy_2 --task task_agy_w2 \
    --max-nudges 3 --idle-grace-sec 0.2 --poll-sec 0.1 --timeout-ms 5000
  assert_contains "$LAST_OUTPUT" "WATCHDOG_AUTO_NUDGE: count=1/3 task=task_agy_w2" "idle agy prompt without worker_done is nudged"
}

test_worker_provider_configuration() {
  local cfgbase="CROSS_HARNESS_CODEX_MODEL_STANDARD=c-std CROSS_HARNESS_CLAUDE_MODEL_STANDARD=l-std CROSS_HARNESS_ANTIGRAVITY_MODEL_STANDARD=gemini-4-hydrogen-high"
  local guard_dir="$TMP/provider-guard"
  mkdir -p "$guard_dir"

  # 1. defaults are unchanged and --list-providers discovers the built-ins
  run_expect_status 0 env ORCA_WORKER_GUARD_DIR="$guard_dir" "$ROOT/create-workers.sh" --list-providers
  assert_contains "$LAST_OUTPUT" "codex	family=openai" "list-providers reports codex family"
  assert_contains "$LAST_OUTPUT" "claude	family=anthropic" "list-providers reports claude family"
  assert_contains "$LAST_OUTPUT" "antigravity	family=google" "list-providers reports antigravity family"

  # 2. config can move the implementer role onto antigravity
  run_expect_status 0 env $cfgbase CROSS_HARNESS_PROVIDER_IMPLEMENTER=antigravity ORCA_WORKER_GUARD_DIR="$guard_dir" \
    "$ROOT/create-workers.sh" --profile standard --roles implementer --dry-run
  assert_contains "$LAST_OUTPUT" '"provider": "antigravity"' "implementer role runs on antigravity"
  assert_contains "$LAST_OUTPUT" '"title": "Antigravity - Implementation Worker"' "antigravity worker title follows role"
  assert_contains "$LAST_OUTPUT" "RESOLUTION role=antigravity:implementer model=gemini-4-hydrogen-high" "resolution names provider:role"
  assert_contains "$LAST_OUTPUT" "provider-source=env" "resolution records where the provider came from"
  assert_contains "$LAST_OUTPUT" "ORCA_WORKER_PROVIDER=antigravity" "antigravity worker carries provider marker"
  assert_contains "$LAST_OUTPUT" "agy --model gemini-4-hydrogen-high --settings " "antigravity launch command"
  assert_not_contains "$LAST_OUTPUT" "--effort" "model id that encodes effort does not get --effort"
  assert_contains "$LAST_OUTPUT" '"codexRole": null' "legacy codex view is empty when codex is not used"

  # 3. effort is passed for ids without baked-in effort, and a mismatch warns
  run_expect_status 0 env $cfgbase CROSS_HARNESS_ANTIGRAVITY_MODEL_STANDARD=gemini-plain-model \
    ORCA_WORKER_GUARD_DIR="$guard_dir" \
    "$ROOT/create-workers.sh" --profile standard --roles implementer --provider implementer=antigravity --dry-run
  assert_contains "$LAST_OUTPUT" "agy --model gemini-plain-model --effort high" "effort passed when model id has none"
  run_expect_status 0 env $cfgbase CROSS_HARNESS_ANTIGRAVITY_MODEL_STANDARD=gemini-pro-orchestrator-neon \
    ORCA_WORKER_GUARD_DIR="$guard_dir" \
    "$ROOT/create-workers.sh" --profile standard --roles implementer --provider implementer=antigravity --dry-run
  assert_contains "$LAST_OUTPUT" "agy --model gemini-pro-orchestrator-neon --settings" "orchestrator ids never get --effort"
  run_expect_status 0 env $cfgbase CROSS_HARNESS_ANTIGRAVITY_MODEL_STANDARD=gemini-4-hydrogen-low \
    ORCA_WORKER_GUARD_DIR="$guard_dir" \
    "$ROOT/create-workers.sh" --profile standard --roles implementer --provider implementer=antigravity --dry-run
  assert_not_contains "$LAST_OUTPUT" "already encodes effort" "a profile-default effort never contradicts the model id"
  run_expect_status 0 env $cfgbase CROSS_HARNESS_ANTIGRAVITY_MODEL_STANDARD=gemini-4-hydrogen-low CROSS_HARNESS_ANTIGRAVITY_EFFORT_STANDARD=high \
    ORCA_WORKER_GUARD_DIR="$guard_dir" \
    "$ROOT/create-workers.sh" --profile standard --roles implementer --provider implementer=antigravity --dry-run
  assert_contains "$LAST_OUTPUT" "already encodes effort=low" "explicit effort that contradicts the model id is surfaced"

  # 4. role+profile config beats role config; CLI beats config
  run_expect_status 0 env $cfgbase CROSS_HARNESS_PROVIDER_IMPLEMENTER=claude CROSS_HARNESS_PROVIDER_IMPLEMENTER_STANDARD=antigravity \
    ORCA_WORKER_GUARD_DIR="$guard_dir" \
    "$ROOT/create-workers.sh" --profile standard --roles implementer --dry-run
  assert_contains "$LAST_OUTPUT" '"provider": "antigravity"' "role_profile key wins over role key"
  run_expect_status 0 env $cfgbase CROSS_HARNESS_PROVIDER_IMPLEMENTER=antigravity ORCA_WORKER_GUARD_DIR="$guard_dir" \
    "$ROOT/create-workers.sh" --profile standard --roles implementer --provider implementer=codex --dry-run
  assert_contains "$LAST_OUTPUT" '"provider": "codex"' "--provider overrides config"
  assert_contains "$LAST_OUTPUT" "provider-source=CLI" "resolution marks the CLI as provider source"

  # 5. cross-family review guard
  run_expect_status 2 env $cfgbase CROSS_HARNESS_PROVIDER_IMPLEMENTER=claude ORCA_WORKER_GUARD_DIR="$guard_dir" \
    "$ROOT/create-workers.sh" --profile standard --roles both --dry-run
  assert_contains "$LAST_OUTPUT" "same model family 'anthropic'" "same-family implementer/reviewer is an error"
  run_expect_status 2 env $cfgbase CROSS_HARNESS_PROVIDER_IMPLEMENTER=claude ORCA_WORKER_GUARD_DIR="$guard_dir" \
    "$ROOT/create-workers.sh" --profile standard --roles implementer --dry-run
  assert_contains "$LAST_OUTPUT" "same model family" "guard also checks the peer role that is not launched now"
  run_expect_status 2 env $cfgbase CROSS_HARNESS_PROVIDER_IMPLEMENTER=claude ORCA_WORKER_GUARD_DIR="$guard_dir" \
    "$ROOT/create-workers.sh" --profile standard --roles both --dry-run --allow-same-family
  assert_contains "$LAST_OUTPUT" "--allow-same-family requires --same-family-reason" "exception needs a recorded reason"
  run_expect_status 0 env $cfgbase CROSS_HARNESS_PROVIDER_IMPLEMENTER=claude ORCA_WORKER_GUARD_DIR="$guard_dir" \
    "$ROOT/create-workers.sh" --profile standard --roles both --dry-run --allow-same-family --same-family-reason "无Codex额度"
  assert_contains "$LAST_OUTPUT" "SAME-FAMILY implementer=claude reviewer=claude family=anthropic reason=无Codex额度" "allowed exception is printed for the audit log"
  run_expect_status 0 env $cfgbase CROSS_HARNESS_CLAUDE_MODEL_RECORDS=l-rec CROSS_HARNESS_PROVIDER_IMPLEMENTER=claude CROSS_HARNESS_PROVIDER_REVIEWER=claude ORCA_WORKER_GUARD_DIR="$guard_dir" \
    "$ROOT/create-workers.sh" --profile records --roles both --dry-run
  assert_not_contains "$LAST_OUTPUT" "same model family" "records profile is not a cross-review pair"

  # spec on antigravity + design-reviewer on claude, launched alone: the unconfigured alias roles must not shadow spec
  run_expect_status 0 env $cfgbase CROSS_HARNESS_CLAUDE_MODEL_REQUIREMENTS=l-req CROSS_HARNESS_ANTIGRAVITY_MODEL_REQUIREMENTS=gemini-4-hydrogen-high \
    CROSS_HARNESS_PROVIDER_SPEC=antigravity CROSS_HARNESS_PROVIDER_DESIGN_REVIEWER=claude ORCA_WORKER_GUARD_DIR="$guard_dir" \
    "$ROOT/create-workers.sh" --profile requirements --roles design-reviewer --dry-run
  assert_not_contains "$LAST_OUTPUT" "same model family" "alias roles do not shadow a configured spec provider"
  assert_contains "$LAST_OUTPUT" "RESOLUTION role=claude:design-reviewer" "design-reviewer runs on claude"
  # legacy alias roles follow spec's provider when they have no setting of their own
  run_expect_status 0 env $cfgbase CROSS_HARNESS_ANTIGRAVITY_MODEL_REQUIREMENTS=gemini-4-hydrogen-high CROSS_HARNESS_PROVIDER_SPEC=antigravity \
    ORCA_WORKER_GUARD_DIR="$guard_dir" \
    "$ROOT/create-workers.sh" --profile requirements --roles designer --dry-run
  assert_contains "$LAST_OUTPUT" "RESOLUTION role=antigravity:designer" "designer alias follows the spec provider"
  # an alias that IS explicitly configured still participates
  run_expect_status 2 env $cfgbase CROSS_HARNESS_CLAUDE_MODEL_REQUIREMENTS=l-req CROSS_HARNESS_PROVIDER_SPEC=antigravity \
    CROSS_HARNESS_PROVIDER_REQUIREMENTS=claude CROSS_HARNESS_PROVIDER_DESIGN_REVIEWER=claude ORCA_WORKER_GUARD_DIR="$guard_dir" \
    "$ROOT/create-workers.sh" --profile requirements --roles design-reviewer --dry-run
  assert_contains "$LAST_OUTPUT" "requirements (claude) and design-reviewer (claude)" "explicitly configured alias is still checked"

  # antigravity family follows the model id (agy also serves Claude models)
  run_expect_status 2 env $cfgbase CROSS_HARNESS_PROVIDER_IMPLEMENTER=antigravity CROSS_HARNESS_ANTIGRAVITY_MODEL_STANDARD=claude-opus-5-5-high \
    ORCA_WORKER_GUARD_DIR="$guard_dir" "$ROOT/create-workers.sh" --profile standard --roles both --dry-run
  assert_contains "$LAST_OUTPUT" "same model family 'anthropic'" "antigravity serving a Claude model counts as Anthropic"
  run_expect_status 0 env $cfgbase CROSS_HARNESS_PROVIDER_IMPLEMENTER=antigravity CROSS_HARNESS_ANTIGRAVITY_MODEL_STANDARD=claude-opus-5-5-high \
    CROSS_HARNESS_FAMILY_ANTIGRAVITY=google ORCA_WORKER_GUARD_DIR="$guard_dir" \
    "$ROOT/create-workers.sh" --profile standard --roles both --dry-run
  assert_contains "$LAST_OUTPUT" "family=google" "CROSS_HARNESS_FAMILY_<PROVIDER> overrides the plugin family"
  run_expect_status 0 env $cfgbase CROSS_HARNESS_PROVIDER_IMPLEMENTER=antigravity ORCA_WORKER_GUARD_DIR="$guard_dir" \
    "$ROOT/create-workers.sh" --profile standard --roles both --dry-run
  assert_not_contains "$LAST_OUTPUT" "same model family" "antigravity implementer + claude reviewer is cross-family"

  # 6. validation: unknown provider, missing model, unsupported config keys
  run_expect_status 2 env $cfgbase ORCA_WORKER_GUARD_DIR="$guard_dir" \
    "$ROOT/create-workers.sh" --profile standard --roles implementer --provider implementer=nope --dry-run
  assert_contains "$LAST_OUTPUT" "unknown provider 'nope'" "unknown provider is rejected"
  run_expect_status 2 env CROSS_HARNESS_CODEX_MODEL_STANDARD=c-std CROSS_HARNESS_CLAUDE_MODEL_STANDARD=l-std ORCA_WORKER_GUARD_DIR="$guard_dir" \
    "$ROOT/create-workers.sh" --profile standard --roles implementer --provider implementer=antigravity --dry-run
  assert_contains "$LAST_OUTPUT" "no Antigravity model resolved" "provider without model mapping fails early"
  assert_contains "$LAST_OUTPUT" "CROSS_HARNESS_ANTIGRAVITY_MODEL_STANDARD" "error names the exact config key to fill"
  printf 'CROSS_HARNESS_PROVIDER_BOGUS=claude\n' >"$TMP/bad-provider-key.env"
  run_expect_status 2 env CROSS_HARNESS_CONFIG="$TMP/bad-provider-key.env" "$ROOT/create-workers.sh" --profile standard --roles both --dry-run
  assert_contains "$LAST_OUTPUT" "unsupported config key" "only real roles are accepted as provider keys"
  printf 'CROSS_HARNESS_PROVIDER_IMPLEMENTER=antigravity\nCROSS_HARNESS_ANTIGRAVITY_MODEL_STANDARD=gemini-4-hydrogen-high\nCROSS_HARNESS_FAMILY_ANTIGRAVITY=google\n' >"$TMP/good-provider-key.env"
  run_expect_status 0 env CROSS_HARNESS_CONFIG="$TMP/good-provider-key.env" CROSS_HARNESS_CLAUDE_MODEL_STANDARD=l-std ORCA_WORKER_GUARD_DIR="$guard_dir" \
    "$ROOT/create-workers.sh" --profile standard --roles implementer --dry-run
  assert_contains "$LAST_OUTPUT" "provider-source=config:$TMP/good-provider-key.env" "provider key is read from a config file"

  # 7. Claude can be configured as implementer with a commit-capable but push-less toolset
  run_expect_status 0 env $cfgbase CROSS_HARNESS_PROVIDER_IMPLEMENTER=claude CROSS_HARNESS_PROVIDER_REVIEWER=codex ORCA_WORKER_GUARD_DIR="$guard_dir" \
    "$ROOT/create-workers.sh" --profile standard --roles both --dry-run
  assert_contains "$LAST_OUTPUT" "Bash(git commit:*)" "claude implementer may commit locally"
  assert_not_contains "$LAST_OUTPUT" "Bash(git push" "claude implementer can never push"
  assert_contains "$LAST_OUTPUT" '"title": "Claude - Implementation Worker"' "claude implementer title"
  assert_contains "$LAST_OUTPUT" '"title": "Codex - Review Worker"' "codex reviewer title"

  # 8. open-ended: a user plugin dropped into CROSS_HARNESS_PROVIDER_DIR works without touching the skill
  local plugin_dir="$TMP/user-providers"
  mkdir -p "$plugin_dir"
  cat >"$plugin_dir/echoer.sh" <<'PLUGIN'
provider_echoer_display() { printf 'Echoer'; }
provider_echoer_family() { printf 'echo-family'; }
provider_echoer_build_command() { printf 'echoer --role %s --model %s --effort %s' "$1" "$2" "$3"; }
PLUGIN
  run_expect_status 0 env CROSS_HARNESS_PROVIDER_DIR="$plugin_dir" CROSS_HARNESS_ECHOER_MODEL_STANDARD=e-1 \
    CROSS_HARNESS_CLAUDE_MODEL_STANDARD=l-std ORCA_WORKER_GUARD_DIR="$guard_dir" \
    "$ROOT/create-workers.sh" --profile standard --roles implementer --provider implementer=echoer --dry-run
  assert_contains "$LAST_OUTPUT" '"command": "echoer --role implementer --model e-1 --effort high"' "plugin builds the launch command"
  assert_contains "$LAST_OUTPUT" '"family": "echo-family"' "plugin declares its own family"
  assert_contains "$LAST_OUTPUT" '"title": "Echoer - Implementation Worker"' "plugin display name feeds the title"
  run_expect_status 0 env CROSS_HARNESS_PROVIDER_DIR="$plugin_dir" ORCA_WORKER_GUARD_DIR="$guard_dir" \
    "$ROOT/create-workers.sh" --list-providers
  assert_contains "$LAST_OUTPUT" "echoer	family=echo-family" "list-providers discovers user plugins"
  printf 'provider_broken_display() { printf Broken; }\n' >"$plugin_dir/broken.sh"
  run_expect_status 2 env CROSS_HARNESS_PROVIDER_DIR="$plugin_dir" CROSS_HARNESS_BROKEN_MODEL_STANDARD=b-1 ORCA_WORKER_GUARD_DIR="$guard_dir" \
    "$ROOT/create-workers.sh" --profile standard --roles implementer --provider implementer=broken --dry-run
  assert_contains "$LAST_OUTPUT" "does not define provider_broken_family" "plugins must implement the required hooks"
}

test_antigravity_provider_guards() {
  local guard_dir="$TMP/agy-guard"
  local hooks_file="$TMP/agy-hooks/hooks.json"
  local log_file="$TMP/agy-orca.log"
  local wt_dir="$TMP/wt-agy"
  mkdir -p "$guard_dir" "$wt_dir" "$(dirname "$hooks_file")"
  printf '{"orca-status":{"Stop":[{"type":"command","command":"keep-me"}]}}\n' >"$hooks_file"

  # 1. a real (mock-orca) launch writes policy + settings and installs the global guard hook without clobbering others
  : >"$log_file"
  run_expect_status 0 env PATH="$TMP/bin:$PATH" CROSS_HARNESS_AGY_HOOKS_FILE="$hooks_file" \
    CROSS_HARNESS_ANTIGRAVITY_MODEL_STANDARD=gemini-4-hydrogen-high CROSS_HARNESS_PROVIDER_IMPLEMENTER=antigravity \
    ORCA_WORKER_GUARD_DIR="$guard_dir" MOCK_ORCA_LOG="$log_file" \
    MOCK_TERMINAL_WAIT_JSON='{"ok":true,"result":{"wait":{"satisfied":true,"blockedReason":null}}}' \
    "$ROOT/create-workers.sh" --profile standard --roles implementer --worktree "path:$wt_dir" --skip-preflight
  assert_contains "$LAST_OUTPUT" '"ok": true' "antigravity worker launches through the orca flow"
  assert_contains "$LAST_OUTPUT" '"provider": "antigravity"' "launch result names the provider"
  local policy settings
  policy="$(ls "$guard_dir"/agy-policy-*_implementer.json | head -n 1)"
  settings="$(ls "$guard_dir"/agy-settings-*_implementer.json | head -n 1)"
  assert_contains "$(cat "$policy")" '"git commit"' "implementer policy allows local commits"
  assert_contains "$(cat "$policy")" '"git push"' "policy denies push"
  assert_contains "$(cat "$settings")" 'command(orca orchestration send)' "settings allow reporting through orca"
  assert_contains "$(cat "$settings")" 'command(git push)' "settings deny push natively too"
  assert_contains "$(cat "$hooks_file")" "keep-me" "installing the guard preserves foreign hooks"
  assert_contains "$(cat "$hooks_file")" "cross-harness-orca-worker" "guard hook entry installed"
  assert_contains "$(cat "$hooks_file")" "agy-stop-hook.sh" "stop adapter wired"
  assert_contains "$(cat "$hooks_file")" "agy-pre-tool-guard.sh" "pre-tool adapter wired"
  local hooks_before hooks_after
  hooks_before="$(python3 -c 'import os,sys; s=os.stat(sys.argv[1]); print(s.st_ino, s.st_mtime_ns)' "$hooks_file")"
  run_expect_status 0 env PATH="$TMP/bin:$PATH" CROSS_HARNESS_AGY_HOOKS_FILE="$hooks_file" \
    CROSS_HARNESS_ANTIGRAVITY_MODEL_STANDARD=gemini-4-hydrogen-high CROSS_HARNESS_PROVIDER_IMPLEMENTER=antigravity \
    ORCA_WORKER_GUARD_DIR="$guard_dir" MOCK_ORCA_LOG="$log_file" \
    MOCK_TERMINAL_WAIT_JSON='{"ok":true,"result":{"wait":{"satisfied":true,"blockedReason":null}}}' \
    "$ROOT/create-workers.sh" --profile standard --roles implementer --worktree "path:$wt_dir" --skip-preflight
  hooks_after="$(python3 -c 'import os,sys; s=os.stat(sys.argv[1]); print(s.st_ino, s.st_mtime_ns)' "$hooks_file")"
  [[ "$hooks_before" == "$hooks_after" ]] || fail "guard hook install is not idempotent"
  printf 'not json' >"$TMP/agy-hooks/bad.json"
  run_expect_status 1 env PATH="$TMP/bin:$PATH" CROSS_HARNESS_AGY_HOOKS_FILE="$TMP/agy-hooks/bad.json" \
    CROSS_HARNESS_ANTIGRAVITY_MODEL_STANDARD=gemini-4-hydrogen-high CROSS_HARNESS_PROVIDER_IMPLEMENTER=antigravity \
    ORCA_WORKER_GUARD_DIR="$guard_dir" MOCK_ORCA_LOG="$log_file" \
    "$ROOT/create-workers.sh" --profile standard --roles implementer --worktree "path:$wt_dir" --skip-preflight
  assert_contains "$LAST_OUTPUT" "refusing to overwrite" "unparseable hooks.json is never overwritten"

  # 2. pre-tool guard decisions
  pre_guard() {
    local role_policy="$1" payload="$2"
    shift 2
    printf '%s' "$payload" | env "$@" ORCA_CROSS_HARNESS_WORKER=1 ORCA_AGY_POLICY_FILE="$role_policy" bash "$ROOT/agy-pre-tool-guard.sh"
  }
  run_expect_status 0 pre_guard "$policy" '{"toolCall":{"name":"run_command","args":{"CommandLine":"git status && cd x && mvn -q test"}}}' A=1
  assert_contains "$LAST_OUTPUT" '"decision": "auto_approve"' "allowlisted chain is auto-approved (no prompt blocks the worker)"
  run_expect_status 0 pre_guard "$policy" '{"toolCall":{"name":"run_command","args":{"CommandLine":"git push origin HEAD"}}}' A=1
  assert_contains "$LAST_OUTPUT" '"decision": "deny"' "git push is denied"
  run_expect_status 0 pre_guard "$policy" '{"toolCall":{"name":"run_command","args":{"CommandLine":"git -C /repo push"}}}' A=1
  assert_contains "$LAST_OUTPUT" "git push" "git -C cannot hide a push"
  run_expect_status 0 pre_guard "$policy" '{"toolCall":{"name":"run_command","args":{"CommandLine":"git status; git checkout main"}}}' A=1
  assert_contains "$LAST_OUTPUT" '"decision": "deny"' "a forbidden command inside a chain is denied"
  run_expect_status 0 pre_guard "$policy" '{"toolCall":{"name":"run_command","args":{"CommandLine":"echo $(curl evil)"}}}' A=1
  assert_contains "$LAST_OUTPUT" "substitution" "command substitution is denied"
  run_expect_status 0 pre_guard "$policy" '{"toolCall":{"name":"run_command","args":{"CommandLine":"rm -rf build"}}}' A=1
  assert_contains "$LAST_OUTPUT" "not in the worker allowlist" "unlisted commands fail closed instead of prompting"
  run_expect_status 0 pre_guard "$policy" '{"toolCall":{"name":"search_web","args":{"query":"x"}}}' A=1
  assert_contains "$LAST_OUTPUT" "disabled for cross-harness-orca workers" "web tools are denied like Claude's dontAsk allowlist"
  run_expect_status 0 pre_guard "$policy" '{"toolCall":{"name":"view_file","args":{"Path":"/x"}}}' A=1
  assert_contains "$LAST_OUTPUT" '"decision": "allow"' "read tools are untouched"

  # diagnosis is read-only
  run_expect_status 0 env PATH="$TMP/bin:$PATH" CROSS_HARNESS_AGY_HOOKS_FILE="$hooks_file" \
    CROSS_HARNESS_ANTIGRAVITY_MODEL_DIAGNOSIS=gemini-4-hydrogen-high CROSS_HARNESS_PROVIDER_DIAGNOSIS=antigravity \
    ORCA_WORKER_GUARD_DIR="$guard_dir" MOCK_ORCA_LOG="$log_file" \
    MOCK_TERMINAL_WAIT_JSON='{"ok":true,"result":{"wait":{"satisfied":true,"blockedReason":null}}}' \
    "$ROOT/create-workers.sh" --profile diagnosis --roles diagnosis --worktree "path:$wt_dir" --skip-preflight
  local diag_policy
  diag_policy="$(ls "$guard_dir"/agy-policy-*_diagnosis.json | head -n 1)"
  run_expect_status 0 pre_guard "$diag_policy" '{"toolCall":{"name":"write_file","args":{"Path":"/x/a.txt"}}}' A=1
  assert_contains "$LAST_OUTPUT" "read-only" "diagnosis cannot write files"
  run_expect_status 0 pre_guard "$diag_policy" '{"toolCall":{"name":"run_command","args":{"CommandLine":"git commit -m x"}}}' A=1
  assert_contains "$LAST_OUTPUT" '"decision": "deny"' "diagnosis cannot commit"
  assert_not_contains "$(cat "$diag_policy")" '"git add"' "diagnosis policy has no staging"

  # scope file is shared with the Claude guard
  mkdir -p "$wt_dir/allowed"
  printf '{"allowed":["allowed/"]}\n' >"$wt_dir/.orca-scope.json"
  run_expect_status 0 pre_guard "$policy" "{\"toolCall\":{\"name\":\"write_file\",\"args\":{\"Path\":\"$wt_dir/allowed/a.txt\"}}}" ORCA_SCOPE_FILE="$wt_dir/.orca-scope.json"
  assert_contains "$LAST_OUTPUT" '"decision": "auto_approve"' "in-scope write is auto-approved (an approval prompt would hang an unattended worker)"
  run_expect_status 0 pre_guard "$policy" "{\"toolCall\":{\"name\":\"replace_file_content\",\"args\":{\"TargetFile\":\"$wt_dir/other.txt\"}}}" ORCA_SCOPE_FILE="$wt_dir/.orca-scope.json"
  assert_contains "$LAST_OUTPUT" "SCOPE GUARD" "out-of-scope write is denied via scope-guard.sh"

  # writes stay in the workspace and out of .git/
  run_expect_status 0 pre_guard "$policy" "{\"workspacePaths\":[\"$wt_dir\"],\"toolCall\":{\"name\":\"write_file\",\"args\":{\"Path\":\"$TMP/elsewhere.txt\"}}}" A=1
  assert_contains "$LAST_OUTPUT" "outside the workspace" "write outside the workspace is denied"
  run_expect_status 0 pre_guard "$policy" "{\"workspacePaths\":[\"$wt_dir\"],\"toolCall\":{\"name\":\"write_file\",\"args\":{\"Path\":\"$wt_dir/.git/config\"}}}" A=1
  assert_contains "$LAST_OUTPUT" ".git/" "write inside .git is denied"
  run_expect_status 0 pre_guard "$policy" "{\"workspacePaths\":[\"$wt_dir\"],\"toolCall\":{\"name\":\"write_file\",\"args\":{\"Path\":\"$wt_dir/src/new.txt\"}}}" A=1
  assert_contains "$LAST_OUTPUT" '"decision": "auto_approve"' "workspace write passes and is approved"
  run_expect_status 0 pre_guard "$policy" "{\"workspacePaths\":[\"$wt_dir\"],\"artifactDirectoryPath\":\"$TMP/agy-artifacts\",\"toolCall\":{\"name\":\"write_file\",\"args\":{\"Path\":\"$TMP/agy-artifacts/plan.md\"}}}" A=1
  assert_contains "$LAST_OUTPUT" '"decision": "auto_approve"' "agy's own artifact dir stays writable"

  # broad git add / git commit -a are denied; explicit scoped git add passes; --no-commit blocks both
  run_expect_status 0 pre_guard "$policy" '{"toolCall":{"name":"run_command","args":{"CommandLine":"git add -A"}}}' A=1
  assert_contains "$LAST_OUTPUT" '"decision": "deny"' "git add -A is denied"
  run_expect_status 0 pre_guard "$policy" '{"toolCall":{"name":"run_command","args":{"CommandLine":"git add ."}}}' A=1
  assert_contains "$LAST_OUTPUT" '"decision": "deny"' "git add . is denied"
  run_expect_status 0 pre_guard "$policy" '{"toolCall":{"name":"run_command","args":{"CommandLine":"git -C /repo add -u"}}}' A=1
  assert_contains "$LAST_OUTPUT" '"decision": "deny"' "git -C ... add -u is denied"
  run_expect_status 0 pre_guard "$policy" '{"toolCall":{"name":"run_command","args":{"CommandLine":"git add"}}}' A=1
  assert_contains "$LAST_OUTPUT" '"decision": "deny"' "git add without explicit paths is denied"
  run_expect_status 0 pre_guard "$policy" '{"toolCall":{"name":"run_command","args":{"CommandLine":"git commit -am \"msg\""}}}' A=1
  assert_contains "$LAST_OUTPUT" '"decision": "deny"' "git commit -am is denied"
  run_expect_status 0 pre_guard "$policy" '{"toolCall":{"name":"run_command","args":{"CommandLine":"git commit --all -m \"msg\""}}}' A=1
  assert_contains "$LAST_OUTPUT" '"decision": "deny"' "git commit --all is denied"
  run_expect_status 0 pre_guard "$policy" '{"toolCall":{"name":"run_command","args":{"CommandLine":"git commit -m \"-a is just text\""}}}' A=1
  assert_contains "$LAST_OUTPUT" '"decision": "auto_approve"' "commit message containing -a does not false-positive"
  run_expect_status 0 pre_guard "$policy" "{\"toolCall\":{\"name\":\"run_command\",\"args\":{\"CommandLine\":\"git add -- $wt_dir/allowed/a.txt\"}}}" ORCA_SCOPE_FILE="$wt_dir/.orca-scope.json"
  assert_contains "$LAST_OUTPUT" '"decision": "auto_approve"' "explicit in-scope git add is approved"
  run_expect_status 0 pre_guard "$policy" "{\"toolCall\":{\"name\":\"run_command\",\"args\":{\"CommandLine\":\"git add -- $wt_dir/other.txt\"}}}" ORCA_SCOPE_FILE="$wt_dir/.orca-scope.json"
  assert_contains "$LAST_OUTPUT" "SCOPE GUARD" "out-of-scope git add path is denied via scope-guard.sh"
  run_expect_status 0 pre_guard "$policy" "{\"toolCall\":{\"name\":\"run_command\",\"args\":{\"CommandLine\":\"git add -- $wt_dir/allowed/a.txt\"}}}" ORCA_WORKER_NO_COMMIT=1
  assert_contains "$LAST_OUTPUT" "ORCA_WORKER_NO_COMMIT=1" "--no-commit blocks git add in same-worktree concurrent mode"
  run_expect_status 0 pre_guard "$policy" '{"toolCall":{"name":"run_command","args":{"CommandLine":"git commit -m \"中文\""}}}' ORCA_WORKER_NO_COMMIT=1
  assert_contains "$LAST_OUTPUT" "ORCA_WORKER_NO_COMMIT=1" "--no-commit blocks git commit in same-worktree concurrent mode"
  run_expect_status 0 env CROSS_HARNESS_ANTIGRAVITY_MODEL_STANDARD=gemini-4-hydrogen-high CROSS_HARNESS_CLAUDE_MODEL_STANDARD=l-std \
    CROSS_HARNESS_PROVIDER_IMPLEMENTER=antigravity ORCA_WORKER_GUARD_DIR="$guard_dir" \
    "$ROOT/create-workers.sh" --profile standard --roles implementer --no-commit --dry-run
  assert_contains "$LAST_OUTPUT" "ORCA_WORKER_NO_COMMIT=1" "create-workers --no-commit wires ORCA_WORKER_NO_COMMIT=1 for antigravity"
  run_expect_status 0 env CROSS_HARNESS_CLAUDE_MODEL_STANDARD=l-std CROSS_HARNESS_CODEX_MODEL_STANDARD=c-std \
    CROSS_HARNESS_PROVIDER_IMPLEMENTER=claude CROSS_HARNESS_PROVIDER_REVIEWER=codex ORCA_WORKER_GUARD_DIR="$guard_dir" \
    "$ROOT/create-workers.sh" --profile standard --roles implementer --no-commit --dry-run
  assert_not_contains "$LAST_OUTPUT" "Bash(git add:*)" "create-workers --no-commit strips git add from Claude implementer"
  assert_not_contains "$LAST_OUTPUT" "Bash(git commit:*)" "create-workers --no-commit strips git commit from Claude implementer"

  # human agy sessions are never affected
  run_expect_status 0 env -u ORCA_CROSS_HARNESS_WORKER bash -c 'printf "%s" "$1" | bash "$2"' _ \
    '{"toolCall":{"name":"run_command","args":{"CommandLine":"git push"}}}' "$ROOT/agy-pre-tool-guard.sh"
  assert_contains "$LAST_OUTPUT" '"decision":"allow"' "non-worker session passes through the pre-tool guard"
  run_expect_status 0 env -u ORCA_CROSS_HARNESS_WORKER bash -c 'printf "%s" "$1" | bash "$2"' _ \
    '{"fullyIdle":true}' "$ROOT/agy-stop-hook.sh"
  assert_contains "$LAST_OUTPUT" '"decision":""' "non-worker session may stop"

  # 3. stop adapter: nudge (continue) -> escalate+allow, hard error from the transcript escalates immediately
  local stop_guard="$TMP/agy-stop-guard"
  local transcript="$TMP/agy-transcript.jsonl"
  mkdir -p "$stop_guard"
  printf '%s\n' '{"step_index":1,"type":"PLANNER_RESPONSE","content":"I will check next"}' >"$transcript"
  printf '{"taskId":"task_agy_1","terminal":"term_agy","runId":"run_agy","nudges":0,"escalated":false}\n' >"$stop_guard/wk_agy.json"
  : >"$log_file"
  local payload
  payload="{\"fullyIdle\":true,\"terminationReason\":\"NO_TOOL_CALL\",\"transcriptPath\":\"$transcript\"}"
  stop_hook() {
    printf '%s' "$1" | env ORCA_CROSS_HARNESS_WORKER=1 ORCA_WORKER_GUARD_ID=wk_agy ORCA_WORKER_GUARD_DIR="$stop_guard" \
      MOCK_ORCA_LOG="$log_file" PATH="$TMP/bin:$PATH" bash "$ROOT/agy-stop-hook.sh"
  }
  run_expect_status 0 stop_hook "$payload"
  assert_contains "$LAST_OUTPUT" '"decision": "continue"' "silent stop is turned back into continue"
  assert_contains "$LAST_OUTPUT" "taskId=task_agy_1" "continue reason carries the task id"
  assert_contains "$(cat "$stop_guard/wk_agy.json")" '"nudges": 1' "nudge is counted in the shared guard state"
  run_expect_status 0 stop_hook '{"fullyIdle":false}'
  assert_contains "$LAST_OUTPUT" '"decision":""' "background tasks still running: never nudge"
  run_expect_status 0 stop_hook "$payload"
  run_expect_status 0 stop_hook "$payload"
  assert_contains "$LAST_OUTPUT" '"decision":""' "after max nudges the stop is allowed"
  assert_contains "$(cat "$log_file")" "send" "exhausted nudges escalate through orca"
  printf '{"taskId":"task_agy_2","terminal":"term_agy","runId":"run_agy","nudges":0,"escalated":false}\n' >"$stop_guard/wk_agy.json"
  : >"$log_file"
  printf '%s\n' '{"step_index":2,"type":"PLANNER_RESPONSE","content":"fatal: 401 Unauthorized from upstream"}' >>"$transcript"
  run_expect_status 0 stop_hook "$payload"
  assert_contains "$LAST_OUTPUT" '"decision":""' "hard error found in the transcript is not nudged"
  assert_contains "$(cat "$log_file")" "task_agy_2" "hard error escalates the right task immediately"
}


test_create_task_v2_metadata_and_rawspec() {
  local spec_file="$TMP/v2-spec.md"
  local ct_log="$TMP/v2-create-task.log"
  printf 'Implement deterministic metadata\n' >"$spec_file"

  # TC-033: raw-spec preserves original bytes and ignores all v2 args
  local raw_original="$TMP/raw-original.md"
  cat >"$raw_original" <<'SPEC'
<!-- orca-meta: {"repo":"custom","group":"KEEP"} -->
[执行纪律] 第一行
Implement with raw spec
SPEC
  : >"$ct_log"
  run_expect_status 0 env MOCK_ORCA_LOG="$ct_log" PATH="$TMP/bin:$PATH" \
    "$ROOT/create-task.sh" \
    --title "Raw v2 task" \
    --spec-file "$raw_original" \
    --project-key p1 --project-title P1 \
    --main-task-key M1 --main-task-title M1 \
    --child-task-key C1 --child-task-title C1 \
    --kind implement --tier STANDARD --stages audit,implement \
    --raw-spec
  local raw_log
  raw_log="$(cat "$ct_log")"
  assert_contains "$raw_log" "--spec <!-- orca-meta: {\"repo\":\"custom\",\"group\":\"KEEP\"} -->" \
    "TC-033 raw-spec preserves existing orca-meta exactly"
  assert_not_contains "$raw_log" "projectKey" \
    "TC-033 raw-spec does not inject v2 projectKey"
  assert_not_contains "$raw_log" "[执行纪律] 第一轮回复" \
    "TC-033 raw-spec does not prepend a second discipline"

  # Regression: byte-exact raw-spec including trailing newlines.
  # Extract the exact spec payload logged after --spec and before --json, then compare byte-for-byte.
  local logged_spec_hex
  logged_spec_hex="$(printf '%s' "$raw_log" | python3 -c 'import sys, re, binascii; log=sys.stdin.buffer.read(); m=re.search(rb"--spec (.*?) --json", log, re.S); sys.stdout.buffer.write(binascii.b2a_hex(m.group(1) if m else b""))')"
  local logged_spec_file="$TMP/logged-spec.bin"
  printf '%s' "$logged_spec_hex" | python3 -c 'import sys, binascii; sys.stdout.buffer.write(binascii.a2b_hex(sys.stdin.read().strip()))' >"$logged_spec_file"
  if ! cmp -s "$raw_original" "$logged_spec_file"; then
    fail "TC-033 raw-spec bytes differ from original (sha256 original=$(sha256sum <"$raw_original" | cut -d' ' -f1) logged=$(sha256sum <"$logged_spec_file" | cut -d' ' -f1))"
  fi

  # Regression: byte-exact raw-spec for multi-trailing-newline and no-trailing-newline payloads.
  local raw_multi="$TMP/raw-multi-nl.md"
  printf 'line one\nline two\n\n\n' >"$raw_multi"
  : >"$ct_log"
  run_expect_status 0 env MOCK_ORCA_LOG="$ct_log" PATH="$TMP/bin:$PATH" \
    "$ROOT/create-task.sh" \
    --title "Raw multi-newline task" \
    --spec-file "$raw_multi" \
    --raw-spec
  local raw_multi_log raw_multi_hex raw_multi_file
  raw_multi_log="$(cat "$ct_log")"
  raw_multi_hex="$(printf '%s' "$raw_multi_log" | python3 -c 'import sys, re, binascii; log=sys.stdin.buffer.read(); m=re.search(rb"--spec (.*?) --json", log, re.S); sys.stdout.buffer.write(binascii.b2a_hex(m.group(1) if m else b""))')"
  raw_multi_file="$TMP/logged-multi-spec.bin"
  printf '%s' "$raw_multi_hex" | python3 -c 'import sys, binascii; sys.stdout.buffer.write(binascii.a2b_hex(sys.stdin.read().strip()))' >"$raw_multi_file"
  if ! cmp -s "$raw_multi" "$raw_multi_file"; then
    fail "TC-033 raw-spec multi-trailing-newline bytes differ from original"
  fi

  local raw_nonl="$TMP/raw-no-nl.md"
  printf 'single line no newline' >"$raw_nonl"
  : >"$ct_log"
  run_expect_status 0 env MOCK_ORCA_LOG="$ct_log" PATH="$TMP/bin:$PATH" \
    "$ROOT/create-task.sh" \
    --title "Raw no-newline task" \
    --spec-file "$raw_nonl" \
    --raw-spec
  local raw_nonl_log raw_nonl_hex raw_nonl_file
  raw_nonl_log="$(cat "$ct_log")"
  raw_nonl_hex="$(printf '%s' "$raw_nonl_log" | python3 -c 'import sys, re, binascii; log=sys.stdin.buffer.read(); m=re.search(rb"--spec (.*?) --json", log, re.S); sys.stdout.buffer.write(binascii.b2a_hex(m.group(1) if m else b""))')"
  raw_nonl_file="$TMP/logged-nonl-spec.bin"
  printf '%s' "$raw_nonl_hex" | python3 -c 'import sys, binascii; sys.stdout.buffer.write(binascii.a2b_hex(sys.stdin.read().strip()))' >"$raw_nonl_file"
  if ! cmp -s "$raw_nonl" "$raw_nonl_file"; then
    fail "TC-033 raw-spec no-newline bytes differ from original"
  fi

  # TC-034: existing orca-meta is idempotent, new v2 args are ignored
  local existing_meta_spec="$TMP/existing-v2-meta.md"
  cat >"$existing_meta_spec" <<'SPEC'
<!-- orca-meta: {"repo":"custom","group":"KEEP"} -->
Spec already has metadata
SPEC
  : >"$ct_log"
  run_expect_status 0 env MOCK_ORCA_LOG="$ct_log" PATH="$TMP/bin:$PATH" \
    "$ROOT/create-task.sh" \
    --title "Idempotent v2 task" \
    --spec-file "$existing_meta_spec" \
    --project-key p1 --project-title P1 \
    --main-task-key M1 --main-task-title M1 \
    --child-task-key C1 --child-task-title C1 \
    --kind implement --tier STANDARD --stages audit,implement \
    --repo sample-service --branch feature/demo --group NEW-GROUP --stage review
  local idem_log
  idem_log="$(cat "$ct_log")"
  assert_contains "$idem_log" '"repo":"custom"' \
    "TC-034 existing orca-meta repo preserved"
  assert_contains "$idem_log" '"group":"KEEP"' \
    "TC-034 existing orca-meta group preserved"
  assert_not_contains "$idem_log" '"projectKey"' \
    "TC-034 existing header does not gain a second v2 header"
  if ! python3 - "$idem_log" <<'PY'
import sys
text = sys.argv[1]
assert text.count("<!-- orca-meta:") == 1, f"expected 1 orca-meta header, got {text.count('<!-- orca-meta:')}"
PY
  then
    fail "TC-034 create-task does not duplicate existing orca-meta header"
  fi

  # TC-035: full v2 metadata, stages deduplication, illegal stage fail-fast
  : >"$ct_log"
  run_expect_status 0 env MOCK_ORCA_LOG="$ct_log" PATH="$TMP/bin:$PATH" \
    "$ROOT/create-task.sh" \
    --title "Full v2 task" \
    --spec-file "$spec_file" \
    --repo agent-skills --branch main --group T046 --stage implement \
    --project-key claude-tools --project-title "Claude 配置与工具" \
    --dashboard-workspace-id 1 --dashboard-task-id 150 \
    --main-task-key "orca-monitor-v3-3" --main-task-title "像素办公室 V3.3 项目任务层级导航" \
    --child-task-key 150 --child-task-title "像素办公室 V3.3 任务层级导航设计" \
    --kind design --tier STANDARD --stages audit,implement,implement,review
  local v2_log
  v2_log="$(cat "$ct_log")"
  if ! python3 - "$v2_log" <<'PY'
import json, re, sys
text = sys.argv[1]
m = re.search(r'--spec <!-- orca-meta: (\{[^\n]+\}) -->$', text, re.MULTILINE)
assert m, f"missing orca-meta in:\n{text}"
meta = json.loads(m.group(1))
assert meta.get("schemaVersion") == 2, f"expected schemaVersion=2, got {meta.get('schemaVersion')}"
assert meta.get("projectKey") == "claude-tools"
assert meta.get("projectTitle") == "Claude 配置与工具"
assert meta.get("dashboardWorkspaceId") == 1
assert meta.get("dashboardTaskId") == 150
assert meta.get("mainTaskKey") == "orca-monitor-v3-3"
assert meta.get("mainTaskTitle") == "像素办公室 V3.3 项目任务层级导航"
assert meta.get("childTaskKey") == "150"
assert meta.get("childTaskTitle") == "像素办公室 V3.3 任务层级导航设计"
assert meta.get("kind") == "design"
assert meta.get("tier") == "STANDARD"
assert meta.get("stages") == ["audit", "implement", "review"], f"stages dedup failed: {meta.get('stages')}"
assert meta.get("repo") == "agent-skills"
assert meta.get("branch") == "main"
assert meta.get("group") == "T046"
assert meta.get("stage") == "implement"
PY
  then
    fail "TC-035 full v2 metadata JSON exactness"
  fi

  # TC-035: illegal stage fail-fast
  local illegal_output illegal_orca_log="$TMP/v2-illegal-orca.log"
  : >"$illegal_orca_log"
  set +e
  illegal_output="$(env MOCK_ORCA_LOG="$illegal_orca_log" PATH="$TMP/bin:$PATH" "$ROOT/create-task.sh" \
    --title "Illegal stage task" \
    --spec-file "$spec_file" \
    --project-key claude-tools --project-title P \
    --main-task-key M --main-task-title M \
    --child-task-key C --child-task-title C \
    --kind implement --tier STANDARD --stages audit,bad-stage 2>&1)"
  local illegal_rc=$?
  set -e
  if [[ "$illegal_rc" -ne 2 ]]; then
    fail "TC-035 illegal stage expected exit 2, got $illegal_rc"
  fi
  assert_contains "$illegal_output" "bad-stage" \
    "TC-035 illegal stage reports the bad stage"
  local invocation_count
  invocation_count="$(grep -c "task-create" "$illegal_orca_log" 2>/dev/null || true)"
  if [[ "${invocation_count:-0}" -ne 0 ]]; then
    fail "TC-035 illegal stage must not invoke task-create, got $invocation_count"
  fi

  # Regression: dashboardWorkspaceId=0 and empty stages fail fast; uppercase stages normalize.
  : >"$illegal_orca_log"
  run_expect_status 2 env MOCK_ORCA_LOG="$illegal_orca_log" PATH="$TMP/bin:$PATH" \
    "$ROOT/create-task.sh" --title "Zero ws id" --spec-file "$spec_file" --dashboard-workspace-id 0
  run_expect_status 2 env MOCK_ORCA_LOG="$illegal_orca_log" PATH="$TMP/bin:$PATH" \
    "$ROOT/create-task.sh" --title "Empty stages" --spec-file "$spec_file" --stages " , , "
  : >"$ct_log"
  run_expect_status 0 env MOCK_ORCA_LOG="$ct_log" PATH="$TMP/bin:$PATH" \
    "$ROOT/create-task.sh" --title "Uppercase stages" --spec-file "$spec_file" --stages "AUDIT,IMPLEMENT,REVIEW"
  assert_contains "$(cat "$ct_log")" '"stages":["audit","implement","review"]' \
    "uppercase stages normalized to lowercase canonical keys"
}

test_cross_harness_phase1() {
  local phase1_runner="$ROOT/../../../scripts/test-phase1.sh"
  [[ -x "$phase1_runner" ]] || fail "missing executable $phase1_runner"
  run_expect_status 0 "$phase1_runner"
  assert_contains "$LAST_OUTPUT" "SUMMARY: 38 passed, 0 failed" "test-phase1.sh passed all 38 cases"
}

test_cross_harness_phase2() {
  local phase2_runner="$ROOT/../../../scripts/test-phase2.sh"
  [[ -x "$phase2_runner" ]] || fail "missing executable $phase2_runner"
  run_expect_status 0 "$phase2_runner"
  assert_contains "$LAST_OUTPUT" "SUMMARY: 11 passed, 0 failed" "test-phase2.sh passed all 11 cases"
}

test_cross_harness_phase3a() {
  local phase3a_runner="$ROOT/../../../scripts/test-phase3a.sh"
  [[ -x "$phase3a_runner" ]] || fail "missing executable $phase3a_runner"
  run_expect_status 0 "$phase3a_runner"
  assert_contains "$LAST_OUTPUT" "SUMMARY: 17 passed, 0 failed" "test-phase3a.sh passed all 17 cases"
}

test_cross_harness_phase3b() {
  local phase3b_runner="$ROOT/../../../scripts/test-phase3b.sh"
  [[ -x "$phase3b_runner" ]] || fail "missing executable $phase3b_runner"
  run_expect_status 0 "$phase3b_runner"
  assert_contains "$LAST_OUTPUT" "SUMMARY: 12 passed, 0 failed" "test-phase3b.sh passed all 12 cases"
}

test_cross_harness_phase3c() {
  local phase3c_runner="$ROOT/../../../scripts/test-phase3c.sh"
  [[ -x "$phase3c_runner" ]] || fail "missing executable $phase3c_runner"
  run_expect_status 0 "$phase3c_runner"
  assert_contains "$LAST_OUTPUT" "SUMMARY: 14 passed, 0 failed" "test-phase3c.sh passed all 14 cases"
}

test_phase2_create_workers_events() {
  local case_root="$TMP/p2-cw"
  local guard_dir="$case_root/guard"
  mkdir -p "$case_root" "$guard_dir"
  local cfg="CROSS_HARNESS_CODEX_MODEL_STANDARD=primary-codex-model CROSS_HARNESS_CLAUDE_MODEL_STANDARD=primary-claude-model CROSS_HARNESS_CODEX_FALLBACK_MODEL_STANDARD=fallback-codex-model CROSS_HARNESS_CLAUDE_FALLBACK_MODEL_STANDARD=fallback-claude-model CROSS_HARNESS_CODEX_ESCALATION_MODEL_STANDARD=primary-codex-model CROSS_HARNESS_CLAUDE_ESCALATION_MODEL_STANDARD=primary-claude-model CROSS_HARNESS_CODEX_ESCALATION_EFFORT_STANDARD=xhigh CROSS_HARNESS_CLAUDE_ESCALATION_EFFORT_STANDARD=max"

  # TC-010: without --task-dir / CROSS_HARNESS_TASK_DIR -> zero events.jsonl
  run_expect_status 0 env $cfg ORCA_WORKER_GUARD_DIR="$guard_dir" PATH="$TMP/bin:$PATH" \
    "$ROOT/create-workers.sh" --profile standard --roles both --skip-preflight
  [[ ! -e "$case_root/evidence/events.jsonl" ]] || fail "TC-010 create-workers created events.jsonl without opt-in"

  # TC-011: --dry-run with --task-dir -> zero events.jsonl
  local dry_task="$case_root/dry-task"
  mkdir -p "$dry_task"
  run_expect_status 0 env $cfg ORCA_WORKER_GUARD_DIR="$guard_dir" PATH="$TMP/bin:$PATH" \
    "$ROOT/create-workers.sh" --profile standard --roles both --task-dir "$dry_task" --dry-run
  assert_contains "$LAST_OUTPUT" '"profile": "standard"' "TC-011 dry-run outputs preview JSON"
  [[ ! -e "$dry_task/evidence/events.jsonl" ]] || fail "TC-011 dry-run must not create events.jsonl"

  # TC-012: --task-dir + CROSS_HARNESS_TASK_DIR emit worker_created, stdout remains valid JSON
  local cw_task="$case_root/cw-task"
  mkdir -p "$cw_task"
  printf 'task_id: T_CW_FALLBACK\ncurrent_stage: REVIEW\n' >"$cw_task/task_plan.md"
  env $cfg ORCA_WORKER_GUARD_DIR="$guard_dir" PATH="$TMP/bin:$PATH" \
    "$ROOT/create-workers.sh" --profile standard --roles both --task-dir "$cw_task" --task-id T_CW --stage DEV --skip-preflight \
    >"$case_root/cw1.stdout" 2>"$case_root/cw1.stderr" || fail "TC-012a create-workers exited non-zero"
  python3 - "$case_root/cw1.stdout" <<'PY' || fail "TC-012a stdout is not valid JSON"
import json, sys
d = json.loads(open(sys.argv[1], encoding="utf-8").read())
assert d["ok"] is True and len(d["workers"]) == 2
PY

  env $cfg CROSS_HARNESS_TASK_DIR="$cw_task" ORCA_WORKER_GUARD_DIR="$guard_dir" PATH="$TMP/bin:$PATH" \
    "$ROOT/create-workers.sh" --profile standard --roles reviewer --skip-preflight \
    >"$case_root/cw2.stdout" 2>"$case_root/cw2.stderr" || fail "TC-012b create-workers exited non-zero"
  python3 - "$case_root/cw2.stdout" "$cw_task/evidence/events.jsonl" <<'PY' || fail "TC-012b events validation failed"
import json, sys
d = json.loads(open(sys.argv[1], encoding="utf-8").read())
assert d["ok"] is True
lines = open(sys.argv[2], encoding="utf-8").read().splitlines()
assert len(lines) == 3, f"expected 3 worker_created events, got {len(lines)}"
recs = [json.loads(l) for l in lines]
assert recs[0]["event"] == "worker_created" and recs[0]["task_id"] == "T_CW" and recs[0]["stage"] == "DEV"
assert recs[0]["role"] == "implementer" and recs[0]["provider"] == "codex" and recs[0]["family"] == "openai"
assert recs[1]["role"] == "reviewer" and recs[1]["provider"] == "claude" and recs[1]["family"] == "anthropic"
assert recs[2]["task_id"] == "T_CW_FALLBACK" and recs[2]["stage"] == "REVIEW" and recs[2]["role"] == "reviewer"
for r in recs:
    assert "command" not in r and "env" not in r
    res = r["resolution"]
    assert set(res.keys()) == {"model_source", "effort_source", "provider_source"}
    assert r["terminal_handle"] == "term_mock_1"
    assert r["worktree"] == "wt_mock_1"
PY

  # TC-013(a): downgrade, escalation, same_family
  local exc_task="$case_root/exc-task"
  mkdir -p "$exc_task"
  run_expect_status 0 env $cfg ORCA_WORKER_GUARD_DIR="$guard_dir" PATH="$TMP/bin:$PATH" \
    "$ROOT/create-workers.sh" --profile standard --roles implementer --task-dir "$exc_task" --allow-downgrade --downgrade-reason "quota" --skip-preflight
  run_expect_status 0 env $cfg ORCA_WORKER_GUARD_DIR="$guard_dir" PATH="$TMP/bin:$PATH" \
    "$ROOT/create-workers.sh" --profile standard --roles implementer --task-dir "$exc_task" --escalate --escalation-reason "r2-p1" --skip-preflight
  run_expect_status 0 env $cfg CROSS_HARNESS_PROVIDER_IMPLEMENTER=claude ORCA_WORKER_GUARD_DIR="$guard_dir" PATH="$TMP/bin:$PATH" \
    "$ROOT/create-workers.sh" --profile standard --roles both --task-dir "$exc_task" --allow-same-family --same-family-reason "fallback" --skip-preflight

  python3 - "$exc_task/evidence/events.jsonl" <<'PY' || fail "TC-013a exception flags validation failed"
import json, sys
recs = [json.loads(l) for l in open(sys.argv[1], encoding="utf-8").read().splitlines()]
assert len(recs) == 4
assert recs[0]["downgrade"] is True and recs[0]["downgrade_reason"] == "quota"
assert recs[1]["escalation"] is True and recs[1]["escalation_reason"] == "r2-p1"
assert recs[2]["same_family"] is True and recs[2]["same_family_reason"] == "fallback"
assert recs[3]["same_family"] is True and recs[3]["same_family_reason"] == "fallback"
PY

  # TC-013(b): read-only evidence fail-open
  if [[ "$(id -u)" -ne 0 ]]; then
    local ro_task="$case_root/ro-task"
    mkdir -p "$ro_task/evidence"
    chmod 555 "$ro_task/evidence"
    run_expect_status 0 env $cfg ORCA_WORKER_GUARD_DIR="$guard_dir" PATH="$TMP/bin:$PATH" \
      "$ROOT/create-workers.sh" --profile standard --roles implementer --task-dir "$ro_task" --skip-preflight
    chmod 755 "$ro_task/evidence"
    assert_contains "$LAST_OUTPUT" "WARN:" "TC-013b read-only evidence warns and stays exit 0"
  fi
}

test_phase2_dispatch_task_events() {
  local case_root="$TMP/p2-dt"
  local guard_dir="$case_root/guard"
  local task_dir="$case_root/task"
  mkdir -p "$guard_dir/by-terminal" "$task_dir"
  printf 'wk_1\n' >"$guard_dir/by-terminal/term_1"
  printf '{"guardId":"wk_1","terminal":"term_1","provider":"codex","role":"implementer","model":"m1"}\n' >"$guard_dir/wk_1.meta"

  # TC-014(a): no --task-dir -> zero events.jsonl
  run_expect_status 0 env ORCA_WORKER_GUARD_DIR="$guard_dir" PATH="$TMP/bin:$PATH" \
    MOCK_DISPATCH_JSON='{"ok":true,"result":{"dispatch":{"id":"ctx_disp_0"},"runId":"run_disp_0"}}' \
    MOCK_TERMINAL_READ='task_0 Working' \
    "$ROOT/dispatch-task.sh" --task task_0 --terminal term_1 --verify-timeout-ms 1000
  [[ ! -e "$task_dir/evidence/events.jsonl" ]] || fail "TC-014a created events.jsonl without --task-dir"

  # TC-014(b) & (c): custom mock orca wrapper simulates stop-hook updating wk_1.json nudges=1 during terminal read
  local dt_bin="$case_root/bin"
  mkdir -p "$dt_bin"
  cat >"$dt_bin/orca" <<MOCK
#!/usr/bin/env bash
set -euo pipefail
if [[ "\${1:-}" == "terminal" && "\${2:-}" == "wait" ]]; then
  if [[ "\${MOCK_DT_WAIT_EXIT:-0}" -ne 0 ]]; then
    exit "\${MOCK_DT_WAIT_EXIT}"
  fi
  printf '%s\n' '{"ok":true,"result":{"wait":{"satisfied":true}}}'
  exit 0
fi
if [[ "\${1:-}" == "terminal" && "\${2:-}" == "read" ]]; then
  if [[ "\${MOCK_DT_SIMULATE_NUDGE:-0}" == "1" && -f "\${ORCA_WORKER_GUARD_DIR}/wk_1.json" ]]; then
    python3 -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); d["nudges"]=1; d["escalated"]=False; json.dump(d,open(p,"w"))' "\${ORCA_WORKER_GUARD_DIR}/wk_1.json"
  fi
  printf '%s\n' "\${MOCK_TERMINAL_READ:-}"
  exit 0
fi
exec "$TMP/bin/orca" "\$@"
MOCK
  python3 -c '__import__("os").chmod("'"$dt_bin/orca"'", 0o755)'

  rm -f "$guard_dir/wk_1.json" "$guard_dir/term_1.json"
  run_expect_status 0 env ORCA_WORKER_GUARD_DIR="$guard_dir" PATH="$dt_bin:$TMP/bin:$PATH" \
    MOCK_DISPATCH_JSON='{"ok":true,"result":{"dispatch":{"id":"ctx_disp_1"},"runId":"run_disp_1"}}' \
    MOCK_TERMINAL_READ='Working on task_1' \
    MOCK_DT_SIMULATE_NUDGE=1 \
    "$ROOT/dispatch-task.sh" --task task_1 --terminal term_1 --task-dir "$task_dir" --stage DEV --task-id T_DT --verify-timeout-ms 1000

  python3 - "$LAST_OUTPUT" "$guard_dir/wk_1.json" "$task_dir/evidence/events.jsonl" <<'PY' || fail "TC-014bc validation failed"
import json, sys
out, guard_path, ev_path = sys.argv[1:4]
# stdout contains valid JSON from dispatch (before DISPATCH_VERIFIED on stderr)
json_line = [l for l in out.splitlines() if l.strip().startswith("{")][0]
d = json.loads(json_line)
assert d["result"]["dispatch"]["id"] == "ctx_disp_1"

g = json.load(open(guard_path, encoding="utf-8"))
assert g["dispatchId"] == "ctx_disp_1", f"missing dispatchId: {g}"
assert g.get("startedAt"), f"missing startedAt: {g}"
assert g["nudges"] == 1, f"nudges clobbered! expected 1, got {g['nudges']}"
assert g["escalated"] is False

recs = [json.loads(l) for l in open(ev_path, encoding="utf-8").read().splitlines()]
assert len(recs) == 1
r = recs[0]
assert r["event"] == "task_dispatched"
assert r["task_id"] == "T_DT" and r["stage"] == "DEV"
assert r["orca_task_id"] == "task_1" and r["dispatch_id"] == "ctx_disp_1" and r["run_id"] == "run_disp_1"
assert r["terminal_handle"] == "term_1"
assert r["role"] == "implementer" and r["provider"] == "codex" and r["model"] == "m1"
assert r["started_at"]
PY

  # TC-015(a): terminal wait fails -> exit 2, no event written
  local fail_task="$case_root/fail-task"
  mkdir -p "$fail_task"
  run_expect_status 2 env ORCA_WORKER_GUARD_DIR="$guard_dir" PATH="$dt_bin:$TMP/bin:$PATH" \
    MOCK_DT_WAIT_EXIT=1 \
    "$ROOT/dispatch-task.sh" --task task_fail_1 --terminal term_1 --task-dir "$fail_task" --verify-timeout-ms 100
  [[ ! -e "$fail_task/evidence/events.jsonl" ]] || fail "TC-015a wrote event on wait timeout"

  # TC-015(b): verify read fails -> exit 3, no event written
  run_expect_status 3 env ORCA_WORKER_GUARD_DIR="$guard_dir" PATH="$dt_bin:$TMP/bin:$PATH" \
    MOCK_DISPATCH_JSON='{"ok":true,"result":{"dispatch":{"id":"ctx_f2"},"runId":"run_f2"}}' \
    MOCK_TERMINAL_READ='completely blank screen' \
    "$ROOT/dispatch-task.sh" --task task_fail_2 --terminal term_1 --task-dir "$fail_task" --verify-timeout-ms 100
  [[ ! -e "$fail_task/evidence/events.jsonl" ]] || fail "TC-015b wrote event on verify failure"

  # TC-015(c): read-only evidence -> fail-open exit 0 + WARN
  if [[ "$(id -u)" -ne 0 ]]; then
    local ro_task="$case_root/ro-task"
    mkdir -p "$ro_task/evidence"
    chmod 555 "$ro_task/evidence"
    run_expect_status 0 env ORCA_WORKER_GUARD_DIR="$guard_dir" PATH="$dt_bin:$TMP/bin:$PATH" \
      MOCK_DISPATCH_JSON='{"ok":true,"result":{"dispatch":{"id":"ctx_ro"},"runId":"run_ro"}}' \
      MOCK_TERMINAL_READ='task_ro Working' \
      "$ROOT/dispatch-task.sh" --task task_ro --terminal term_1 --task-dir "$ro_task" --verify-timeout-ms 1000
    chmod 755 "$ro_task/evidence"
    assert_contains "$LAST_OUTPUT" "WARN:" "TC-015c read-only evidence warns and keeps exit 0"
  fi
}

test_phase2_dispatch_watch_and_outcome() {
  local case_root="$TMP/p2-dw"
  mkdir -p "$case_root"

  # TC-016: legacy isolated dir without CROSS_HARNESS_TASK_DIR
  local leg_dir="$case_root/legacy"
  mkdir -p "$leg_dir"
  cp "$ROOT/dispatch-watch.sh" "$leg_dir/dispatch-watch.sh"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$leg_dir/unstick-worker.sh"
  printf '#!/usr/bin/env bash\necho "WATCHDOG_EXHAUSTED: task=$4"\nexit 5\n' >"$leg_dir/watchdog-worker.sh"
  printf '#!/usr/bin/env bash\necho "TYPE: worker_done"\nexit 0\n' >"$leg_dir/await-worker.sh"
  python3 -c 'import os; [os.chmod(p, 0o755) for p in ["'"$leg_dir/dispatch-watch.sh"'","'"$leg_dir/unstick-worker.sh"'","'"$leg_dir/watchdog-worker.sh"'","'"$leg_dir/await-worker.sh"'"]]'

  run_expect_status 5 env PATH="$TMP/bin:$PATH" "$leg_dir/dispatch-watch.sh" dispatch_1 task_1
  assert_contains "$LAST_OUTPUT" "WATCHDOG_EXHAUSTED" "TC-016 preserves watchdog exit 5 and stdout"
  run_expect_status 0 env PATH="$TMP/bin:$PATH" "$leg_dir/dispatch-watch.sh" --no-watchdog dispatch_1 task_1
  assert_contains "$LAST_OUTPUT" "TYPE: worker_done" "TC-016 preserves await-worker exit 0 and stdout"
  [[ ! -e "$leg_dir/evidence/events.jsonl" ]] || fail "TC-016 created events.jsonl without opt-in"

  # TC-017: 11 paths using REAL watchdog-worker.sh + await-worker.sh and targeted mocks
  local tc17_dir="$case_root/tc17"
  local tc17_task="$tc17_dir/task"
  local tc17_bin="$tc17_dir/bin"
  local tc17_scripts="$tc17_dir/scripts"
  mkdir -p "$tc17_task" "$tc17_bin" "$tc17_scripts"
  # Copy dispatch-watch + real watchdog-worker + real await-worker; link emit-event at ../../cross-harness/scripts/emit-event.sh
  mkdir -p "$tc17_dir/scripts" "$tc17_dir/adapters/orca/scripts"
  ln -sf "$ROOT/../../../scripts/emit-event.sh" "$tc17_dir/scripts/emit-event.sh"
  cp "$ROOT/dispatch-watch.sh" "$tc17_dir/adapters/orca/scripts/dispatch-watch.sh"
  cp "$ROOT/watchdog-worker.sh" "$tc17_dir/adapters/orca/scripts/watchdog-worker.sh"
  cp "$ROOT/await-worker.sh" "$tc17_dir/adapters/orca/scripts/await-worker.sh"
  printf '#!/usr/bin/env bash\nexit "${MOCK_UNSTICK_RC:-0}"\n' >"$tc17_dir/adapters/orca/scripts/unstick-worker.sh"
  python3 -c 'import os; [os.chmod(p, 0o755) for p in ["'"$tc17_dir/adapters/orca/scripts/dispatch-watch.sh"'","'"$tc17_dir/adapters/orca/scripts/watchdog-worker.sh"'","'"$tc17_dir/adapters/orca/scripts/await-worker.sh"'","'"$tc17_dir/adapters/orca/scripts/unstick-worker.sh"'"]]'

  cat >"$tc17_bin/orca" <<MOCK
#!/usr/bin/env bash
set -euo pipefail
if [[ "\${1:-}" == "orchestration" && "\${2:-}" == "worker-show" ]]; then
  if [[ -n "\${MOCK_WS_JSON:-}" ]]; then
    printf '%s\n' "\${MOCK_WS_JSON}"
  else
    printf '%s\n' '{"result":{"worker":{"agent_terminal_handle":"term_17"}}}'
  fi
  exit 0
fi
exec "$TMP/bin/orca" "\$@"
MOCK
  python3 -c '__import__("os").chmod("'"$tc17_bin/orca"'", 0o755)'

  local dw="$tc17_dir/adapters/orca/scripts/dispatch-watch.sh"

  # (1) real watchdog worker_done without outcome -> succeeded
  run_expect_status 0 env PATH="$tc17_bin:$TMP/bin:$PATH" \
    MOCK_PEEK_JSON='{"ok":true,"result":{"messages":[{"type":"worker_done","subject":"s1","body":"b1","payload":"{\"taskId\":\"t_1\"}"}]}}' \
    "$dw" --task-dir "$tc17_task" d_1 t_1
  assert_contains "$LAST_OUTPUT" "OUTCOME: succeeded" "TC-017(1) prints OUTCOME: succeeded"

  # (2) real watchdog worker_done with payload.outcome="failed" -> failed
  run_expect_status 0 env PATH="$tc17_bin:$TMP/bin:$PATH" \
    MOCK_PEEK_JSON='{"ok":true,"result":{"messages":[{"type":"worker_done","subject":"s2","body":"b2","payload":"{\"taskId\":\"t_2\",\"outcome\":\"failed\"}"}]}}' \
    "$dw" --task-dir "$tc17_task" d_2 t_2
  assert_contains "$LAST_OUTPUT" "OUTCOME: failed" "TC-017(2) prints OUTCOME: failed"

  # (3) real await-worker (--no-watchdog) worker_done with payload.outcome="failed" -> failed
  run_expect_status 0 env PATH="$tc17_bin:$TMP/bin:$PATH" \
    MOCK_CHECK_JSON='{"ok":true,"result":{"messages":[{"type":"worker_done","subject":"s3","body":"b3","payload":"{\"taskId\":\"t_3\",\"outcome\":\"failed\"}"}]}}' \
    "$dw" --no-watchdog --task-dir "$tc17_task" d_3 t_3
  assert_contains "$LAST_OUTPUT" "OUTCOME: failed" "TC-017(3) await-worker prints OUTCOME: failed"

  # (4) escalation
  run_expect_status 0 env PATH="$tc17_bin:$TMP/bin:$PATH" \
    MOCK_PEEK_JSON='{"ok":true,"result":{"messages":[{"type":"escalation","subject":"esc","body":"blocked","payload":"{\"taskId\":\"t_4\"}"}]}}' \
    "$dw" --task-dir "$tc17_task" d_4 t_4
  assert_contains "$LAST_OUTPUT" "TYPE: escalation" "TC-017(4) escalation"

  # (5) question
  run_expect_status 0 env PATH="$tc17_bin:$TMP/bin:$PATH" \
    MOCK_PEEK_JSON='{"ok":true,"result":{"messages":[{"type":"question","subject":"q","body":"?","payload":"{\"taskId\":\"t_5\"}"}]}}' \
    "$dw" --task-dir "$tc17_task" d_5 t_5
  assert_contains "$LAST_OUTPUT" "TYPE: question" "TC-017(5) question"

  # (6a) task_status=failed -> failed; (6b) task_status=completed -> succeeded
  run_expect_status 0 env PATH="$tc17_bin:$TMP/bin:$PATH" \
    MOCK_PEEK_JSON='{"ok":true,"result":{"messages":[]}}' \
    MOCK_TASK_LIST_JSON='{"ok":true,"result":{"tasks":[{"id":"t_6a","status":"failed"}]}}' \
    "$dw" --task-dir "$tc17_task" d_6a t_6a
  assert_contains "$LAST_OUTPUT" "OUTCOME: failed" "TC-017(6a) task_status=failed prints OUTCOME: failed"

  run_expect_status 0 env PATH="$tc17_bin:$TMP/bin:$PATH" \
    MOCK_PEEK_JSON='{"ok":true,"result":{"messages":[]}}' \
    MOCK_TASK_LIST_JSON='{"ok":true,"result":{"tasks":[{"id":"t_6b","status":"completed"}]}}' \
    "$dw" --task-dir "$tc17_task" d_6b t_6b
  assert_contains "$LAST_OUTPUT" "OUTCOME: succeeded" "TC-017(6b) task_status=completed prints OUTCOME: succeeded"

  # (8) unstick failed -> exit 3, startup_failed
  run_expect_status 3 env PATH="$tc17_bin:$TMP/bin:$PATH" MOCK_UNSTICK_RC=2 \
    "$dw" --task-dir "$tc17_task" d_8 t_8

  # (9) real watchdog exit 3 (cannot resolve terminal handle) -> exit 3, hard_error (NOT startup_failed)
  run_expect_status 3 env PATH="$tc17_bin:$TMP/bin:$PATH" \
    MOCK_WS_JSON='{"result":{}}' \
    "$dw" --task-dir "$tc17_task" d_9 t_9

  # (7) timeout (exit 2), (10) hard_error (exit 4), (11) nudges_exhausted (exit 5) via stubbed watcher
  local stub_dir="$case_root/tc17-stub/adapters/orca/scripts"
  mkdir -p "$case_root/tc17-stub/scripts" "$stub_dir"
  ln -sf "$ROOT/../../../scripts/emit-event.sh" "$case_root/tc17-stub/scripts/emit-event.sh"
  cp "$ROOT/dispatch-watch.sh" "$stub_dir/dispatch-watch.sh"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$stub_dir/unstick-worker.sh"
  printf '#!/usr/bin/env bash\necho "WATCHDOG_STUB terminal=term_stub"\nexit "${MOCK_WD_RC}"\n' >"$stub_dir/watchdog-worker.sh"
  python3 -c 'import os; [os.chmod(p, 0o755) for p in ["'"$stub_dir/dispatch-watch.sh"'","'"$stub_dir/unstick-worker.sh"'","'"$stub_dir/watchdog-worker.sh"'"]]'

  run_expect_status 2 env PATH="$tc17_bin:$TMP/bin:$PATH" MOCK_WD_RC=2 "$stub_dir/dispatch-watch.sh" --task-dir "$tc17_task" d_7 t_7
  run_expect_status 4 env PATH="$tc17_bin:$TMP/bin:$PATH" MOCK_WD_RC=4 "$stub_dir/dispatch-watch.sh" --task-dir "$tc17_task" d_10 t_10
  run_expect_status 5 env PATH="$tc17_bin:$TMP/bin:$PATH" MOCK_WD_RC=5 "$stub_dir/dispatch-watch.sh" --task-dir "$tc17_task" d_11 t_11

  python3 - "$tc17_task/evidence/events.jsonl" <<'PY' || fail "TC-017 outcome matrix mismatch"
import json, sys
recs = [json.loads(l) for l in open(sys.argv[1], encoding="utf-8").read().splitlines()]
by_d = {r["dispatch_id"]: r for r in recs}
expected = {
    "d_1": ("succeeded", 0),
    "d_2": ("failed", 0),
    "d_3": ("failed", 0),
    "d_4": ("escalated", 0),
    "d_5": ("question", 0),
    "d_6a": ("failed", 0),
    "d_6b": ("succeeded", 0),
    "d_8": ("startup_failed", 3),
    "d_9": ("hard_error", 3),
    "d_7": ("timeout", 2),
    "d_10": ("hard_error", 4),
    "d_11": ("nudges_exhausted", 5),
}
for did, (exp_out, exp_rc) in expected.items():
    r = by_d.get(did)
    assert r is not None, f"missing event for {did}"
    assert r["outcome"] == exp_out, f"{did}: expected outcome={exp_out}, got {r['outcome']}"
    assert r["exit_code"] == exp_rc, f"{did}: expected rc={exp_rc}, got {r['exit_code']}"
PY

  # TC-018: backfill priority, git sha, watch_mode, missing terminal= in success output, read-only fail-open, missing flag value exit 2
  local repo18="$case_root/repo18"
  mkdir -p "$repo18/docs/T18"
  git init -q "$repo18"
  git -C "$repo18" config user.email "t18@example.com"
  git -C "$repo18" config user.name "T18"
  printf 'x\n' >"$repo18/f.txt"
  git -C "$repo18" add f.txt
  git -C "$repo18" commit -q -m "init"
  local sha18
  sha18="$(git -C "$repo18" rev-parse --short HEAD)"
  local t18="$repo18/docs/T18"
  mkdir -p "$t18/evidence"
  cat >"$t18/evidence/events.jsonl" <<'EOF'
{"schema_version":1,"ts":"2026-12-02T10:00:00+08:00","event":"worker_created","task_id":"T_18","stage":"DEV","role":"implementer","provider":"codex","family":"openai","model":"m-disp","terminal_handle":"term_18"}
{"schema_version":1,"ts":"2026-12-02T10:01:00+08:00","event":"task_dispatched","task_id":"T_18","stage":"DEV","orca_task_id":"task_18","dispatch_id":"ctx_18","terminal_handle":"term_18","role":"implementer","provider":"codex","model":"m-disp","started_at":"2026-12-02T10:01:00+08:00"}
EOF

  # (a) backfill from task_dispatched/worker_created + git sha + watchdog
  run_expect_status 0 env PATH="$tc17_bin:$TMP/bin:$PATH" \
    MOCK_PEEK_JSON='{"ok":true,"result":{"messages":[{"type":"worker_done","subject":"ok","body":"done","payload":"{\"taskId\":\"task_18\"}"}]}}' \
    "$dw" --task-dir "$t18" ctx_18 task_18
  # (b) CLI override
  run_expect_status 0 env PATH="$tc17_bin:$TMP/bin:$PATH" \
    MOCK_PEEK_JSON='{"ok":true,"result":{"messages":[{"type":"worker_done","subject":"ok","body":"done","payload":"{\"taskId\":\"task_18\"}"}]}}' \
    "$dw" --task-dir "$t18" --role reviewer --model override-m ctx_18 task_18
  # (c) --no-watchdog -> watch_mode=await
  run_expect_status 0 env PATH="$tc17_bin:$TMP/bin:$PATH" \
    MOCK_CHECK_JSON='{"ok":true,"result":{"messages":[{"type":"worker_done","subject":"ok","body":"done","payload":"{\"taskId\":\"task_18\"}"}]}}' \
    "$dw" --no-watchdog --task-dir "$t18" ctx_18 task_18

  python3 - "$t18/evidence/events.jsonl" "$sha18" <<'PY' || fail "TC-018abc validation failed"
import json, sys
recs = [json.loads(l) for l in open(sys.argv[1], encoding="utf-8").read().splitlines()]
sha = sys.argv[2]
wf = [r for r in recs if r["event"] == "worker_finished"]
assert len(wf) == 3
assert wf[0]["role"] == "implementer" and wf[0]["provider"] == "codex" and wf[0]["model"] == "m-disp"
assert wf[0]["terminal_handle"] == "term_18" and wf[0]["sha"] == sha and wf[0]["watch_mode"] == "watchdog"
assert wf[0]["duration_s"] >= 0
assert wf[1]["role"] == "reviewer" and wf[1]["model"] == "override-m"
assert wf[2]["watch_mode"] == "await"
PY

  # (d) read-only evidence fail-open
  if [[ "$(id -u)" -ne 0 ]]; then
    local ro18="$case_root/ro18"
    mkdir -p "$ro18/evidence"
    chmod 555 "$ro18/evidence"
    run_expect_status 0 env PATH="$tc17_bin:$TMP/bin:$PATH" \
      MOCK_PEEK_JSON='{"ok":true,"result":{"messages":[{"type":"worker_done","subject":"ok","body":"done","payload":"{\"taskId\":\"t_ro\"}"}]}}' \
      "$dw" --task-dir "$ro18" d_ro t_ro
    chmod 755 "$ro18/evidence"
    assert_contains "$LAST_OUTPUT" "WARN:" "TC-018(d) fail-open warns on read-only evidence"
  fi

  # (e) no task_dispatched: test --terminal & guard_dir fallback when stdout has no terminal=
  local gd18="$case_root/gd18"
  mkdir -p "$gd18/by-terminal"
  printf 'wk_e\n' >"$gd18/by-terminal/term_guard_e"
  printf '{"guardId":"wk_e","terminal":"term_guard_e","provider":"claude","role":"reviewer","model":"m-guard"}\n' >"$gd18/wk_e.meta"
  printf '{"taskId":"task_ge","terminal":"term_guard_e","dispatchId":"ctx_ge","startedAt":"2026-12-02T11:00:00+08:00"}\n' >"$gd18/wk_e.json"
  local t18e="$case_root/t18e"
  mkdir -p "$t18e"
  run_expect_status 0 env ORCA_WORKER_GUARD_DIR="$gd18" PATH="$tc17_bin:$TMP/bin:$PATH" \
    MOCK_PEEK_JSON='{"ok":true,"result":{"messages":[{"type":"worker_done","subject":"ok","body":"done","payload":"{\"taskId\":\"task_cli_e\"}"}]}}' \
    "$dw" --task-dir "$t18e" --terminal term_cli_e ctx_cli_e task_cli_e
  run_expect_status 0 env ORCA_WORKER_GUARD_DIR="$gd18" PATH="$tc17_bin:$TMP/bin:$PATH" \
    MOCK_PEEK_JSON='{"ok":true,"result":{"messages":[{"type":"worker_done","subject":"ok","body":"done","payload":"{\"taskId\":\"task_ge\"}"}]}}' \
    "$dw" --task-dir "$t18e" ctx_ge task_ge
  python3 - "$t18e/evidence/events.jsonl" <<'PY' || fail "TC-018(e) terminal fallback failed"
import json, sys
wf = [json.loads(l) for l in open(sys.argv[1], encoding="utf-8").read().splitlines()]
assert wf[0]["terminal_handle"] == "term_cli_e"
assert wf[1]["terminal_handle"] == "term_guard_e"
assert wf[1]["role"] == "reviewer" and wf[1]["provider"] == "claude" and wf[1]["model"] == "m-guard"
PY

  # (f) missing value for --task-dir -> exit 2
  run_expect_status 2 env PATH="$tc17_bin:$TMP/bin:$PATH" "$dw" --task-dir
}

test_phase2_render_log() {
  local case_root="$TMP/p2-rl"
  local task_dir="$case_root/task"
  mkdir -p "$task_dir/evidence"
  cat >"$task_dir/06-过程记录.md" <<'EOF'
# 06-过程记录

## 任务基本信息
- 任务编号：T048

## 变更摘要
保留人工正文。
EOF
  cat >"$task_dir/evidence/events.jsonl" <<'EOF'
{"schema_version":1,"ts":"2026-12-02T10:00:00+08:00","event":"worker_created","task_id":"T048","stage":"DEV","role":"implementer","provider":"codex","family":"openai","model":"gpt-5","effort":"high","profile":"standard","resolution":{"model_source":"env","effort_source":"default","provider_source":"default"},"downgrade":true,"downgrade_reason":"quota","escalation":true,"escalation_reason":"r2-p1","same_family":true,"same_family_reason":"fallback","terminal_handle":"t1","worktree":"w1"}
{"schema_version":1,"ts":"2026-12-02T10:05:00+08:00","event":"worker_finished","task_id":"T048","stage":"DEV","orca_task_id":"task_1","dispatch_id":"d_1","terminal_handle":"t1","role":"implementer","provider":"codex","model":"gpt-5","outcome":"succeeded","exit_code":0,"duration_s":12.5,"sha":"abc1234","watch_mode":"watchdog"}
{"schema_version":1,"ts":"2026-12-02T10:06:00+08:00","event":"gate_checked","task_id":"T048","stage":"CLOSE","overall":"pass","exit_code":0,"has_warn":false,"strict_escape":false,"gates":{"G1":"na","G2":"na","G4":"na","G5":"na","G6":"ok","G7":"ok","G8":"ok","G9":"ok"},"warns":[],"fails":[],"sha":"abc1234"}
EOF

  # TC-019: render-log appends section & markers, preserves human body
  run_expect_status 0 "$ROOT/render-metrics.sh" render-log --task-dir "$task_dir"
  local rec_text
  rec_text="$(cat "$task_dir/06-过程记录.md")"
  assert_contains "$rec_text" "## 任务基本信息" "TC-019 preserves human section 1"
  assert_contains "$rec_text" "保留人工正文。" "TC-019 preserves human section 2"
  assert_contains "$rec_text" "<!-- cross-harness:auto-events:start -->" "TC-019 adds start marker"
  assert_contains "$rec_text" "<!-- cross-harness:auto-events:end -->" "TC-019 adds end marker"
  assert_contains "$rec_text" "DOWNGRADE role=codex:implementer reason=quota" "TC-019 renders DOWNGRADE"
  assert_contains "$rec_text" "ESCALATION role=codex:implementer reason=r2-p1" "TC-019 renders ESCALATION"
  assert_contains "$rec_text" "SAME-FAMILY role=codex:implementer family=openai reason=fallback" "TC-019 renders SAME-FAMILY"
  assert_contains "$rec_text" "| 2026-12-02T10:05:00+08:00 | DEV | implementer | codex | gpt-5 | succeeded | 12.500 | abc1234 |" "TC-019 renders worker row"
  assert_contains "$rec_text" "**PASS**" "TC-019 renders gate_checked"

  # TC-020: idempotency + preserve post-end human notes + update on new event
  printf '\n## 人工尾注\n结尾保留。\n' >>"$task_dir/06-过程记录.md"
  run_expect_status 0 "$ROOT/render-metrics.sh" render-log --task-dir "$task_dir"
  local sha1 sha2
  sha1="$(python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$task_dir/06-过程记录.md")"
  run_expect_status 0 "$ROOT/render-metrics.sh" render-log --task-dir "$task_dir"
  sha2="$(python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$task_dir/06-过程记录.md")"
  [[ "$sha1" == "$sha2" ]] || fail "TC-020a render-log is not idempotent ($sha1 != $sha2)"

  printf '{"schema_version":1,"ts":"2026-12-02T10:10:00+08:00","event":"worker_finished","task_id":"T048","stage":"TEST","orca_task_id":"task_2","dispatch_id":"d_2","role":"reviewer","provider":"claude","model":"c-1","outcome":"succeeded","exit_code":0,"duration_s":8.0,"sha":"def5678","watch_mode":"watchdog"}\n' \
    >>"$task_dir/evidence/events.jsonl"
  run_expect_status 0 "$ROOT/render-metrics.sh" render-log --task-dir "$task_dir"
  rec_text="$(cat "$task_dir/06-过程记录.md")"
  assert_contains "$rec_text" "保留人工正文。" "TC-020b preserves prefix"
  assert_contains "$rec_text" "结尾保留。" "TC-020b preserves suffix"
  assert_contains "$rec_text" "| reviewer | claude | c-1 |" "TC-020b includes new worker_finished row"

  # TC-021(a): --dry-run and --stdout do not modify disk
  local pre_sha
  pre_sha="$(python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$task_dir/06-过程记录.md")"
  run_expect_status 0 "$ROOT/render-metrics.sh" render-log --task-dir "$task_dir" --dry-run
  run_expect_status 0 "$ROOT/render-metrics.sh" render-log --task-dir "$task_dir" --stdout
  local post_sha
  post_sha="$(python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$task_dir/06-过程记录.md")"
  [[ "$pre_sha" == "$post_sha" ]] || fail "TC-021a --dry-run/--stdout modified disk"

  # TC-021(b): missing 06-过程记录.md initialized cleanly
  local init_task="$case_root/init-task"
  mkdir -p "$init_task"
  run_expect_status 0 "$ROOT/render-metrics.sh" render-log --task-dir "$init_task"
  [[ -f "$init_task/06-过程记录.md" ]] || fail "TC-021b missing 06-过程记录.md not initialized"
  assert_contains "$(cat "$init_task/06-过程记录.md")" "暂无自动采集事件" "TC-021d empty state rendered"

  # TC-021(c): damaged markers -> exit 2 without touching file
  local bad_task="$case_root/bad-task"
  mkdir -p "$bad_task"
  printf 'keep me\n<!-- cross-harness:auto-events:start -->\nbroken\n' >"$bad_task/06-过程记录.md"
  run_expect_status 2 "$ROOT/render-metrics.sh" render-log --task-dir "$bad_task"
  assert_contains "$(cat "$bad_task/06-过程记录.md")" "broken" "TC-021c damaged file untouched"

  # TC-021(e): pipe and newline escaping in table cells
  local esc_task="$case_root/esc-task"
  mkdir -p "$esc_task/evidence"
  printf '{"schema_version":1,"ts":"2026-12-02T11:00:00+08:00","event":"worker_finished","stage":"DEV","role":"imp|a","provider":"codex","model":"m|1\\nx","outcome":"succeeded","exit_code":0,"duration_s":1.0,"sha":"a|b"}\n' \
    >"$esc_task/evidence/events.jsonl"
  run_expect_status 0 "$ROOT/render-metrics.sh" render-log --task-dir "$esc_task"
  local esc_md
  esc_md="$(cat "$esc_task/06-过程记录.md")"
  assert_contains "$esc_md" 'imp\|a' "TC-021e escapes pipes in role cell"
  assert_contains "$esc_md" 'm\|1 x' "TC-021e escapes pipes and newlines in model cell"
  assert_contains "$esc_md" 'a\|b' "TC-021e escapes pipes in sha cell"
}

test_phase2_metrics() {
  local case_root="$TMP/p2-metrics"
  mkdir -p "$case_root"

  # TC-022: multi-repo scan + deduplication + exclude dirs
  local repoA="$case_root/repoA"
  local repoB="$case_root/repoB"
  mkdir -p "$repoA/docs/T1/evidence" "$repoA/docs/T2/evidence" "$repoB/docs/T3/evidence"
  mkdir -p "$repoA/.git/evidence" "$repoA/node_modules/x/evidence" "$repoA/outputs/T_FAKE/evidence"
  printf '{"schema_version":1,"ts":"2026-12-01T10:00:00+08:00","event":"worker_created","role":"implementer","provider":"codex","model":"m1"}\n' >"$repoA/docs/T1/evidence/events.jsonl"
  printf '{"schema_version":1,"ts":"2026-12-01T10:00:00+08:00","event":"worker_created","role":"reviewer","provider":"claude","model":"m2"}\n' >"$repoA/docs/T2/evidence/events.jsonl"
  printf '{"schema_version":1,"ts":"2026-12-01T10:00:00+08:00","event":"worker_created","role":"implementer","provider":"codex","model":"m1"}\n' >"$repoB/docs/T3/evidence/events.jsonl"
  printf '{"schema_version":1,"ts":"2026-12-01T10:00:00+08:00","event":"worker_created"}\n' >"$repoA/.git/evidence/events.jsonl"
  printf '{"schema_version":1,"ts":"2026-12-01T10:00:00+08:00","event":"worker_created"}\n' >"$repoA/node_modules/x/evidence/events.jsonl"
  printf '{"schema_version":1,"ts":"2026-12-01T10:00:00+08:00","event":"worker_created"}\n' >"$repoA/outputs/T_FAKE/evidence/events.jsonl"
  ln -s "$repoA" "$case_root/sym_repoA"

  run_expect_status 0 "$ROOT/render-metrics.sh" metrics --json "$repoA" "$repoA/docs" "$case_root/sym_repoA" "$repoB"
  python3 - "$LAST_OUTPUT" <<'PY' || fail "TC-022 scan/dedup assertion failed"
import json, sys
d = json.loads(sys.argv[1])
assert d["schema_version"] == 1
assert d["summary"]["files_scanned"] == 3, f"expected 3 files, got {d['scanned_files']}"
assert d["summary"]["total_events"] == 3
assert len(d["scanned_files"]) == 3
PY

  # TC-023: FPY with gates.json, skipped no-fallback, profile=records excluded, gate_pass_rate
  local fpy_root="$case_root/fpy"
  mkdir -p "$fpy_root/T1/evidence" "$fpy_root/T2/evidence" "$fpy_root/T3/evidence"
  printf '{"design_review":{"status":"pass","rounds":1},"code_review":{"status":"pass","rounds":2}}\n' >"$fpy_root/T1/evidence/gates.json"
  printf '{"schema_version":1,"ts":"2026-12-01T10:00:00+08:00","event":"worker_created","role":"implementer","provider":"codex","model":"m1"}\n' >"$fpy_root/T1/evidence/events.jsonl"

  printf '{"design_review":{"status":"skipped","user_confirmed":true}}\n' >"$fpy_root/T2/evidence/gates.json"
  cat >"$fpy_root/T2/evidence/events.jsonl" <<'EOF'
{"schema_version":1,"ts":"2026-12-01T10:00:00+08:00","event":"worker_finished","role":"design-reviewer","profile":"requirements","provider":"codex","model":"m1","outcome":"succeeded"}
{"schema_version":1,"ts":"2026-12-01T10:01:00+08:00","event":"worker_finished","role":"reviewer","profile":"standard","provider":"claude","model":"c1","outcome":"succeeded"}
{"schema_version":1,"ts":"2026-12-01T10:02:00+08:00","event":"worker_finished","role":"reviewer","profile":"records","provider":"claude","model":"c-rec","outcome":"failed"}
EOF

  cat >"$fpy_root/T3/evidence/events.jsonl" <<'EOF'
{"schema_version":1,"ts":"2026-12-01T10:00:00+08:00","event":"gate_checked","overall":"fail","exit_code":5}
{"schema_version":1,"ts":"2026-12-01T10:05:00+08:00","event":"gate_checked","overall":"pass","exit_code":0}
EOF

  run_expect_status 0 "$ROOT/render-metrics.sh" metrics --json "$fpy_root"
  python3 - "$LAST_OUTPUT" <<'PY' || fail "TC-023 FPY assertion failed"
import json, sys
d = json.loads(sys.argv[1])
s = d["summary"]
assert s["review_sample_count"] == 3, f"review_sample_count={s['review_sample_count']}"
assert s["first_pass_count"] == 2, f"first_pass_count={s['first_pass_count']}"
assert s["first_pass_yield"] == 0.6667, f"first_pass_yield={s['first_pass_yield']}"
assert s["avg_review_rounds"] == 1.33, f"avg_review_rounds={s['avg_review_rounds']}"
assert s["gate_checks_total"] == 2 and s["gate_pass_rate"] == 0.5
PY

  # TC-024: empty repo and no-review repo -> null (never 0)
  local empty_root="$case_root/empty"
  local norev_root="$case_root/norev"
  mkdir -p "$empty_root" "$norev_root/T1/evidence"
  printf '{"schema_version":1,"ts":"2026-12-01T10:00:00+08:00","event":"worker_finished","role":"implementer","provider":"codex","model":"m1","outcome":"succeeded","duration_s":5.0}\n' >"$norev_root/T1/evidence/events.jsonl"
  for r in "$empty_root" "$norev_root"; do
    run_expect_status 0 "$ROOT/render-metrics.sh" metrics --json "$r"
    python3 - "$LAST_OUTPUT" <<'PY' || fail "TC-024 null check failed"
import json, sys
d = json.loads(sys.argv[1])
assert d["schema_version"] == 1
s = d["summary"]
assert s["first_pass_yield"] is None
assert s["avg_review_rounds"] is None
assert s["gate_pass_rate"] is None
PY
  done

  # TC-025: group stats, odd/even p50, --group-by provider-model
  local grp_root="$case_root/grp"
  mkdir -p "$grp_root/T1/evidence"
  cat >"$grp_root/T1/evidence/events.jsonl" <<'EOF'
{"schema_version":1,"ts":"2026-12-01T10:00:00+08:00","event":"worker_created","role":"implementer","provider":"codex","model":"m1","downgrade":true,"escalation":false,"same_family":false}
{"schema_version":1,"ts":"2026-12-01T10:01:00+08:00","event":"worker_created","role":"reviewer","provider":"codex","model":"m1","downgrade":false,"escalation":true,"same_family":true}
{"schema_version":1,"ts":"2026-12-01T10:02:00+08:00","event":"worker_finished","role":"implementer","provider":"codex","model":"m1","outcome":"succeeded","duration_s":10.0}
{"schema_version":1,"ts":"2026-12-01T10:03:00+08:00","event":"worker_finished","role":"implementer","provider":"codex","model":"m1","outcome":"failed","duration_s":20.0}
{"schema_version":1,"ts":"2026-12-01T10:04:00+08:00","event":"worker_finished","role":"implementer","provider":"codex","model":"m1","outcome":"timeout","duration_s":60.0}
{"schema_version":1,"ts":"2026-12-01T10:05:00+08:00","event":"worker_finished","role":"reviewer","provider":"codex","model":"m1","outcome":"hard_error","duration_s":30.0}
EOF
  run_expect_status 0 "$ROOT/render-metrics.sh" metrics --json "$grp_root"
  python3 - "$LAST_OUTPUT" <<'PY' || fail "TC-025a role-provider-model stats failed"
import json, sys
d = json.loads(sys.argv[1])
by_r = {row["role"]: row for row in d["by_group"]}
imp = by_r["implementer"]
assert imp["executions"] == 3 and imp["succeeded"] == 1 and imp["failed"] == 1 and imp["timeout"] == 1
assert imp["success_rate"] == 0.3333
assert imp["avg_duration_s"] == 30.0 and imp["p50_duration_s"] == 20.0  # odd: [10,20,60] -> 20
assert imp["downgrade_count"] == 1 and imp["escalation_count"] == 0 and imp["same_family_count"] == 0
rev = by_r["reviewer"]
assert rev["executions"] == 1 and rev["hard_error"] == 1 and rev["p50_duration_s"] == 30.0
assert rev["escalation_count"] == 1 and rev["same_family_count"] == 1
PY

  run_expect_status 0 "$ROOT/render-metrics.sh" metrics --json --group-by provider-model "$grp_root"
  python3 - "$LAST_OUTPUT" <<'PY' || fail "TC-025b provider-model merge failed"
import json, sys
d = json.loads(sys.argv[1])
assert len(d["by_group"]) == 1
row = d["by_group"][0]
assert row["provider"] == "codex" and row["model"] == "m1"
assert row["executions"] == 4 and row["succeeded"] == 1
assert row["p50_duration_s"] == 25.0  # even: [10,20,30,60] -> (20+30)/2 = 25.0
assert row["downgrade_count"] == 1 and row["escalation_count"] == 1 and row["same_family_count"] == 1
PY

  # TC-026: malformed lines + --since/--until + exit 2 with empty stdout
  local win_root="$case_root/win"
  mkdir -p "$win_root/T1/evidence"
  cat >"$win_root/T1/evidence/events.jsonl" <<'EOF'
{"schema_version":1,"ts":"2026-11-10T10:00:00+08:00","event":"worker_finished","role":"implementer","provider":"codex","model":"m1","outcome":"succeeded"}
{broken
"not_a_dict"
{"schema_version":1,"ts":"2026-12-01T10:00:00+08:00","event":"worker_finished","role":"implementer","provider":"codex","model":"m1","outcome":"succeeded"}
EOF
  run_expect_status 0 "$ROOT/render-metrics.sh" metrics --since 2026-12-01 --until 2026-12-02 --json "$win_root"
  python3 - "$LAST_OUTPUT" <<'PY' || fail "TC-026a window/malformed failed"
import json, sys
d = json.loads(sys.argv[1])
assert d["summary"]["total_events"] == 1
assert d["summary"]["malformed_lines"] == 2
PY

  # (b)(c)(d): exit 2 and stdout MUST be empty
  local err_out_file="$case_root/err.stdout"
  for bad_args in \
    "--since 2026-12-05 --until 2026-12-01 --json $win_root" \
    "--since 2026-13-40 --json $win_root" \
    "--json $case_root/nonexistent_dir_xyz"; do
    set +e
    # shellcheck disable=SC2086
    "$ROOT/render-metrics.sh" metrics $bad_args >"$err_out_file" 2>/dev/null
    local brc=$?
    set -e
    [[ "$brc" -eq 2 ]] || fail "TC-026 expected exit 2 for '$bad_args', got $brc"
    [[ ! -s "$err_out_file" ]] || fail "TC-026 stdout not empty on exit 2 for '$bad_args'"
  done
}

test_phase2_docs_sync() {
  local mod_skill="$ROOT/../../../SKILL.md"
  local lifecycle="$ROOT/../../../references/standard-full-lifecycle.md"
  local orca_skill="$ROOT/../README.md"
  python3 - "$mod_skill" "$lifecycle" "$orca_skill" <<'PY' || fail "TC-027 docs sync assertion failed"
import sys
s1 = open(sys.argv[1], encoding="utf-8").read()
s2 = open(sys.argv[2], encoding="utf-8").read()
s3 = open(sys.argv[3], encoding="utf-8").read()

assert "emit-event.sh" in s1 and "--emit-events" in s1 and "render-metrics.sh" in s1
assert "records" in s1

assert "--emit-events" in s2 and "events.jsonl" in s2 and "render-metrics.sh render-log" in s2

assert "render-metrics.sh" in s3 and "render-log" in s3 and "metrics" in s3
assert "--task-dir" in s3 and "CROSS_HARNESS_TASK_DIR" in s3
assert "不再手工抄录" in s3
PY
}

test_readonly_sandbox_tmp_and_bytecode_injection() {
  local worktree="$TMP/ro-sandbox-wt"
  mkdir -p "$worktree"
  local cfg="$TMP/ro-sandbox.env"
  cat >"$cfg" <<'EOF'
CROSS_HARNESS_CODEX_MODEL_STANDARD=codex-std
CROSS_HARNESS_CODEX_EFFORT_STANDARD=medium
CROSS_HARNESS_CLAUDE_MODEL_STANDARD=claude-std
CROSS_HARNESS_CLAUDE_EFFORT_STANDARD=medium
CROSS_HARNESS_ANTIGRAVITY_MODEL_STANDARD=gemini-4-hydrogen-high
EOF

  # Codex reviewer gets PYTHONDONTWRITEBYTECODE=1, TMPDIR, writable_roots, and effort=medium
  run_expect_status 0 env -i PATH="$PATH" HOME="$HOME" ORCA_WORKER_GUARD_DIR="$ORCA_WORKER_GUARD_DIR" CROSS_HARNESS_CONFIG="$cfg" \
    "$ROOT/create-workers.sh" --worktree "$worktree" --profile standard --roles reviewer --provider reviewer=codex --provider implementer=antigravity --dry-run
  assert_contains "$LAST_OUTPUT" "PYTHONDONTWRITEBYTECODE=1" "codex reviewer injects PYTHONDONTWRITEBYTECODE=1"
  assert_contains "$LAST_OUTPUT" "TMPDIR=" "codex reviewer injects isolated TMPDIR"
  assert_contains "$LAST_OUTPUT" "sandbox_workspace_write.writable_roots=" "codex reviewer whitelists isolated TMPDIR in writable_roots"
  assert_contains "$LAST_OUTPUT" 'model_reasoning_effort=\"medium\"' "codex standard reviewer honours medium effort"

  # Codex implementer's own command must NOT inject PYTHONDONTWRITEBYTECODE=1
  run_expect_status 0 env -i PATH="$PATH" HOME="$HOME" ORCA_WORKER_GUARD_DIR="$ORCA_WORKER_GUARD_DIR" CROSS_HARNESS_CONFIG="$cfg" \
    "$ROOT/create-workers.sh" --worktree "$worktree" --profile standard --roles implementer --provider implementer=codex --provider reviewer=claude --dry-run
  local impl_cmd
  impl_cmd="$(printf '%s\n' "$LAST_OUTPUT" | python3 -c 'import json,sys; s=sys.stdin.read(); d=json.loads(s[s.index("{"):]); print(d.get("codexCommand",""))')"
  assert_not_contains "$impl_cmd" "PYTHONDONTWRITEBYTECODE=1" "codex implementer command does not inject readonly PYTHONDONTWRITEBYTECODE=1"
  assert_not_contains "$impl_cmd" "writable_roots" "codex implementer command does not inject readonly writable_roots"

  # Claude reviewer gets PYTHONDONTWRITEBYTECODE=1, TMPDIR, and PYTHONDONTWRITEBYTECODE pytest allowlist
  run_expect_status 0 env -i PATH="$PATH" HOME="$HOME" ORCA_WORKER_GUARD_DIR="$ORCA_WORKER_GUARD_DIR" CROSS_HARNESS_CONFIG="$cfg" \
    "$ROOT/create-workers.sh" --worktree "$worktree" --profile standard --roles reviewer --provider reviewer=claude --provider implementer=codex --dry-run
  assert_contains "$LAST_OUTPUT" "PYTHONDONTWRITEBYTECODE=1" "claude reviewer injects PYTHONDONTWRITEBYTECODE=1"
  assert_contains "$LAST_OUTPUT" "TMPDIR=" "claude reviewer injects isolated TMPDIR"
  assert_contains "$LAST_OUTPUT" "Bash(PYTHONDONTWRITEBYTECODE=1 .venv/bin/pytest:*)" "claude reviewer allowlists clean pytest"
  assert_contains "$LAST_OUTPUT" "Bash(python3 -m unittest:*)" "claude reviewer allowlists unittest"

  # Antigravity reviewer gets PYTHONDONTWRITEBYTECODE=1 and TMPDIR
  run_expect_status 0 env -i PATH="$PATH" HOME="$HOME" ORCA_WORKER_GUARD_DIR="$ORCA_WORKER_GUARD_DIR" CROSS_HARNESS_CONFIG="$cfg" \
    "$ROOT/create-workers.sh" --worktree "$worktree" --profile standard --roles reviewer --provider reviewer=antigravity --provider implementer=codex --dry-run
  assert_contains "$LAST_OUTPUT" "PYTHONDONTWRITEBYTECODE=1" "antigravity reviewer injects PYTHONDONTWRITEBYTECODE=1"
  assert_contains "$LAST_OUTPUT" "TMPDIR=" "antigravity reviewer injects isolated TMPDIR"
}

test_validator_role_and_stage_support() {
  local worktree="$TMP/validator-wt"
  mkdir -p "$worktree"
  local cfg="$TMP/validator.env"
  cat >"$cfg" <<'EOF'
CROSS_HARNESS_PROVIDER_VALIDATOR=antigravity
CROSS_HARNESS_ANTIGRAVITY_MODEL_STANDARD=gemini-4-hydrogen-high
CROSS_HARNESS_CLAUDE_MODEL_STANDARD=claude-std
CROSS_HARNESS_CODEX_MODEL_STANDARD=codex-std
EOF

  # 1. Config-selected validator on antigravity (even if implementer is also antigravity, black-box validator is allowed)
  run_expect_status 0 env -i PATH="$PATH" HOME="$HOME" ORCA_WORKER_GUARD_DIR="$ORCA_WORKER_GUARD_DIR" CROSS_HARNESS_CONFIG="$cfg" \
    "$ROOT/create-workers.sh" --worktree "$worktree" --profile standard --roles validator --dry-run
  assert_contains "$LAST_OUTPUT" '"role": "validator"' "validator worker slot created"
  assert_contains "$LAST_OUTPUT" '"provider": "antigravity"' "validator honours CROSS_HARNESS_PROVIDER_VALIDATOR"
  assert_contains "$LAST_OUTPUT" "Validation Worker" "validator terminal title uses Validation Worker"
  assert_contains "$LAST_OUTPUT" "PYTHONDONTWRITEBYTECODE=1" "validator gets clean bytecode env"
  assert_contains "$LAST_OUTPUT" "TMPDIR=" "validator gets isolated TMPDIR"

  # 2. Claude validator includes curl, orca browser, and orca computer allowlist entries
  run_expect_status 0 env -i PATH="$PATH" HOME="$HOME" ORCA_WORKER_GUARD_DIR="$ORCA_WORKER_GUARD_DIR" CROSS_HARNESS_CONFIG="$cfg" \
    "$ROOT/create-workers.sh" --worktree "$worktree" --profile standard --roles validator --provider validator=claude --dry-run
  assert_contains "$LAST_OUTPUT" "Bash(curl:*)" "claude validator allowlists curl"
  assert_contains "$LAST_OUTPUT" "Bash(orca browser:*)" "claude validator allowlists orca browser"
  assert_contains "$LAST_OUTPUT" "Bash(orca computer:*)" "claude validator allowlists orca computer"

  # 3. Codex validator injects writable_roots for isolated TMPDIR
  run_expect_status 0 env -i PATH="$PATH" HOME="$HOME" ORCA_WORKER_GUARD_DIR="$ORCA_WORKER_GUARD_DIR" CROSS_HARNESS_CONFIG="$cfg" \
    "$ROOT/create-workers.sh" --worktree "$worktree" --profile standard --roles validator --provider validator=codex --dry-run
  assert_contains "$LAST_OUTPUT" "sandbox_workspace_write.writable_roots=" "codex validator whitelists isolated TMPDIR"

  # 4. create-task.sh accepts --stage validate, --kind validate, and --stages validate/实测
  local spec_file="$TMP/val-spec.md"
  printf '# Validator Spec\n' >"$spec_file"
  local fake_bin="$TMP/val-fake-bin"
  mkdir -p "$fake_bin"
  cat >"$fake_bin/orca" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*"
EOF
  chmod +x "$fake_bin/orca"
  run_expect_status 0 env PATH="$fake_bin:$PATH" \
    "$ROOT/create-task.sh" --title "T100 黑盒实测" --spec-file "$spec_file" --stage validate --kind validate --stages "design,implement,review,实测,records"
  assert_contains "$LAST_OUTPUT" '"stage":"validate"' "create-task emits stage=validate"
  assert_contains "$LAST_OUTPUT" '"kind":"validate"' "create-task emits kind=validate"
  assert_contains "$LAST_OUTPUT" '"stages":["audit","implement","review","validate","records"]' "create-task normalizes 实测 -> validate"
}

test_pluggable_runner_and_orca_external_plugin() {
  # 1. Run standalone cross-harness runner test suite (zero Orca dep)
  run_expect_status 0 bash "$ROOT/../../../scripts/test-runner.sh"
  assert_contains "$LAST_OUTPUT" "SUMMARY: 7 passed, 0 failed" "test-runner.sh 7/7 passed"

  # 2. Verify cross-harness-orca/scripts/runners/orca.sh plugs into cross-harness/scripts/runner.sh externally
  local repo="$TMP/orca-runner-repo"
  mkdir -p "$repo"
  git -C "$repo" init -q
  local spec="$TMP/orca-runner-spec.md"
  printf '# Orca Bridge Spec\n' >"$spec"
  run_expect_status 0 env CROSS_HARNESS_RUNNER_DIR="$ROOT/runners" \
    "$ROOT/../../../scripts/runner.sh" --repo "$repo" --list-runners --json
  assert_contains "$LAST_OUTPUT" '"name": "orca"' "runner.sh discovers external orca plugin via CROSS_HARNESS_RUNNER_DIR"

  run_expect_status 0 env CROSS_HARNESS_RUNNER_DIR="$ROOT/runners" \
    "$ROOT/../../../scripts/runner.sh" --repo "$repo" --runner orca --json dispatch \
    --role validator --spec-file "$spec" --task-id T888 --dry-run
  assert_contains "$LAST_OUTPUT" '"mode": "orca-bridge"' "orca external runner dry-run returns bridge commands"
  assert_contains "$LAST_OUTPUT" '"--roles", "validator"' "orca external runner routes validator role"
  assert_contains "$LAST_OUTPUT" '"--stage", "validate"' "orca external runner sets stage=validate"
  assert_contains "$LAST_OUTPUT" '"auto_close_on_done": true' "orca external runner enables auto_close_on_done by default"
  assert_contains "$LAST_OUTPUT" '"playwright_allowed": true' "orca external runner enables playwright_allowed for validator"

  run_expect_status 0 env CROSS_HARNESS_RUNNER_DIR="$ROOT/runners" \
    "$ROOT/../../../scripts/runner.sh" --repo "$repo" --runner orca --json dispatch \
    --role reviewer --spec-file "$spec" --task-id T888 --keep-terminal --dry-run
  assert_contains "$LAST_OUTPUT" '"auto_close_on_done": false' "orca external runner honours --keep-terminal"
  assert_contains "$LAST_OUTPUT" '"--keep-terminal"' "orca external runner forwards --keep-terminal to dispatch_watch_template"
  assert_contains "$LAST_OUTPUT" '"playwright_allowed": false' "orca external runner disables playwright_allowed for reviewer"
}

test_active_profile_suite() {
  run_expect_status 0 python3 -B "$ROOT/../../../../../tests/test_active_profile.py"
}

run_test() {
  local test_fn="$1"
  printf 'RUN %s\n' "$test_fn"
  "$test_fn"
}

run_test test_hermetic_model_environment
run_test test_await_worker_exact_match
run_test test_startup_gate_exit_codes
run_test test_dispatch_watch_propagates_startup_failure
run_test test_cleanup_worker_merged_harvests_outputs_and_preserves_branch
run_test test_cleanup_worker_keeps_differing_report_collision
run_test test_cleanup_worker_keeps_dirty_worktree
run_test test_cleanup_worker_keeps_unmerged_commits
run_test test_cleanup_worker_rejects_self_as_merged_target
run_test test_cleanup_worker_keeps_untracked_files_outside_outputs
run_test test_cleanup_worker_keeps_ignored_files_outside_outputs
run_test test_cleanup_worker_allows_report_only_diagnosis
run_test test_cleanup_worker_restores_branch_after_orca_failure
run_test test_validate_stage_model_pair
run_test test_validate_stage_design_review_follows_providers
run_test test_validate_stage_plan_path
run_test test_validate_gates_g7
run_test test_validate_gates_g4_requires_browser_artifacts
run_test test_validate_gates_g4_manifest_and_ui_change_type
run_test test_validate_gates_g8_close_acceptance_evidence
run_test test_validate_gates_implementation_ownership
run_test test_create_workers_profiles
run_test test_model_config_precedence
run_test test_model_fallback_is_explicit
run_test test_model_escalation_is_explicit
run_test test_model_preflight_failure
run_test test_dry_run_skips_preflight
run_test test_preflight_timeout_is_bounded
run_test test_skip_preflight_flag
run_test test_requirements_and_design_reviewer_roles
run_test test_validate_stage_transitions_and_inline_plan
run_test test_validate_gates_spaces_comments_multistack_and_escalated
run_test test_spec_role_and_standard_light_stage_and_gates_json
run_test test_bugfix_scope_guard_cleanup_unstick_dispatch
run_test test_await_worker_ack_and_braces_and_stop_workers
run_test test_create_workers_handles_agent_prefixed_blocked_reasons
run_test test_tiering_guardrails_and_backward_compatibility
run_test test_watchdog_nudge_then_done_without_ack
run_test test_watchdog_exhausted_after_max_nudges
run_test test_watchdog_hard_error_immediate_bailout
run_test test_dispatch_watch_wiring_and_no_watchdog_fallback
run_test test_watchdog_auto_close_on_worker_done_and_opt_out
run_test test_dispatch_task_verifies_active_markers_and_create_task_discipline
run_test test_create_workers_cwd_preserves_model
run_test test_worker_stop_hook_and_wiring
run_test test_create_workers_codex_shared_home_and_hooks_review_trust
run_test test_create_task_metadata_and_idempotency
run_test test_worker_provider_configuration
run_test test_antigravity_provider_guards
run_test test_antigravity_tui_markers
run_test test_create_task_v2_metadata_and_rawspec
run_test test_cross_harness_phase1
run_test test_cross_harness_phase2
run_test test_phase2_create_workers_events
run_test test_phase2_dispatch_task_events
run_test test_phase2_dispatch_watch_and_outcome
run_test test_phase2_render_log
run_test test_phase2_metrics
run_test test_phase2_docs_sync
run_test test_cross_harness_phase3a
run_test test_cross_harness_phase3b
run_test test_cross_harness_phase3c
run_test test_readonly_sandbox_tmp_and_bytecode_injection
run_test test_validator_role_and_stage_support
run_test test_pluggable_runner_and_orca_external_plugin
run_test test_active_profile_suite

if [[ "$FAILURES" -ne 0 ]]; then
  echo "FAILED: $FAILURES assertion(s)" >&2
  exit 1
fi

echo "PASS: cross-harness-orca script regression tests"
