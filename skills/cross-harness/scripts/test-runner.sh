#!/usr/bin/env bash
# test-runner.sh — Regression tests for pluggable orchestration runner.sh & built-in runners (headless / t3code / subagent)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RUNNER="$SCRIPT_DIR/runner.sh"
RPC="$SCRIPT_DIR/resolve-project-config.sh"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

PASSED=0
FAILED=0

pass_case() { echo "PASS $1: $2"; PASSED=$((PASSED + 1)); }
fail_case() { echo "FAIL $1: $2" >&2; FAILED=$((FAILED + 1)); }

make_repo() {
  local d="$1" key
  mkdir -p "$d"
  git -C "$d" init -q
  case "$d" in
    "$TMP/r3"|"$TMP/r4"|"$TMP/r5"|"$TMP/r7")
      mkdir -p "$d/.cross-harness/tasks"
      echo '{"schema_version":1,"tracker":{"type":"local"}}' >"$d/.cross-harness.json"
      for key in T999 T404 T505 T7; do
        printf '{"task_id":"%s","status":"in_progress","title":"runner","requirement_id":"R1","dependencies":[],"acceptance":"verify dispatch"}' "$key" >"$d/.cross-harness/tasks/$key.json"
      done
      ;;
  esac
  git -C "$d" config user.name "test"
  git -C "$d" config user.email "test@local"
  printf 'hello\n' >"$d/README.md"
  git -C "$d" add README.md
  git -C "$d" commit -q -m "初始化：测试仓库"
}

# TC-RN-01: --list-runners discovers all 3 built-in runners and respects default
tc_01() {
  local repo="$TMP/r1"
  make_repo "$repo"
  local out
  out="$(env -i PATH="$PATH" HOME="$TMP/empty-home" CROSS_HARNESS_REQUIREMENT_ID=R1 CROSS_HARNESS_TASK_ID=T7 "$RUNNER" --repo "$repo" --list-runners --json)"
  if python3 - "$out" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["ok"] is True
assert d["default_runner"] == "headless"
names = [r["name"] for r in d["runners"]]
assert names == ["headless", "subagent", "t3code"], f"unexpected runners: {names}"
PY
  then pass_case "TC-RN-01" "--list-runners discovers builtin headless, subagent, t3code"; else fail_case "TC-RN-01" "list failed: $out"; fi
}

# TC-RN-02: resolve-project-config.sh validates [runner] schema and rejects invalid fields
tc_02() {
  local repo="$TMP/r2"
  make_repo "$repo"
  cat >"$repo/.cross-harness.toml" <<'EOF'
schema_version = 1
[runner]
type = "t3code"
worktree = true
EOF
  local out
  out="$("$RPC" --repo "$repo" --json)"
  if python3 - "$out" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["config"]["runner"] == {"type": "t3code", "worktree": True}
PY
  then
    # Invalid runner.type rejected
    local bad="$TMP/r2-bad"
    make_repo "$bad"
    printf 'schema_version = 1\n[runner]\ntype = "../escape"\n' >"$bad/.cross-harness.toml"
    set +e
    "$RPC" --repo "$bad" --validate >/dev/null 2>&1
    local rc=$?
    set -e
    if [[ "$rc" -eq 2 ]]; then
      pass_case "TC-RN-02" "[runner] Schema v1 validation & traversal rejection verified"
    else
      fail_case "TC-RN-02" "expected exit 2 for bad runner.type, got $rc"
    fi
  else
    fail_case "TC-RN-02" "valid [runner] parse failed: $out"
  fi
}

# TC-RN-03: headless runner dry-run (readonly TMPDIR/PYTHONDONTWRITEBYTECODE/writable_roots + worktree) & live fake CLI execution + events.jsonl
tc_03() {
  local repo="$TMP/r3"
  make_repo "$repo"
  local spec="$TMP/spec.md"
  printf '# Spec for T999\n' >"$spec"
  local out
  out="$(env -i PATH="$PATH" HOME="$TMP/empty-home" CROSS_HARNESS_REQUIREMENT_ID=R1 CROSS_HARNESS_TASK_ID=T7 "$RUNNER" --repo "$repo" --runner headless --json dispatch \
    --role reviewer --provider codex --model test-m --effort medium --spec-file "$spec" --worktree --task-id T999 --dry-run)"
  if ! python3 - "$out" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
r = d["result"]
assert r["runner"] == "headless" and r["dry_run"] is True and r["readonly"] is True
assert r["env"]["PYTHONDONTWRITEBYTECODE"] == "1"
assert "TMPDIR" in r["env"]
assert any("writable_roots" in c for c in r["command"])
assert r["branch"].startswith("md/T999-reviewer-")
PY
  then fail_case "TC-RN-03" "headless dry-run failed: $out"; return; fi

  # Live execution with fake codex CLI emitting turn.completed usage + events.jsonl emission
  local fake_bin="$TMP/fake-bin"
  mkdir -p "$fake_bin"
  cat >"$fake_bin/fake-codex" <<'EOF'
#!/usr/bin/env bash
cat >/dev/null
printf '{"type":"thread.started","thread_id":"th-123"}\n'
printf '{"type":"item.completed","item":{"type":"agent_message","text":"VERDICT: PASS"}}\n'
printf '{"type":"turn.completed","usage":{"input_tokens":1000,"cached_input_tokens":800,"output_tokens":120}}\n'
EOF
  chmod +x "$fake_bin/fake-codex"
  local task_dir="$repo/docs/T999-test"
  mkdir -p "$task_dir/evidence"
  printf 'task_id: T999\ncurrent_stage: TEST\n' >"$task_dir/task_plan.md"

  local live_out
  live_out="$(env -i PATH="$fake_bin:$PATH" HOME="$TMP/empty-home" CROSS_HARNESS_REQUIREMENT_ID=R1 CROSS_HARNESS_TASK_ID=T7 CROSS_HARNESS_HEADLESS_CODEX_BIN="$fake_bin/fake-codex" \
    "$RUNNER" --repo "$repo" --runner headless --json dispatch \
    --role reviewer --provider codex --model test-m --effort medium --spec-file "$spec" --task-dir "$task_dir" --task-id T999 --stage TEST)"
  if python3 - "$live_out" "$task_dir/evidence/events.jsonl" <<'PY'
import json, os, sys
d = json.loads(sys.argv[1])
r = d["result"]
assert r["exit_code"] == 0
assert r["usage"]["total_tokens"] == 1120
assert r["usage"]["cached_input_tokens"] == 800
assert "VERDICT: PASS" in r["usage"]["last_message_preview"]
assert os.path.isfile(sys.argv[2]), "events.jsonl not created"
evs = [json.loads(ln) for ln in open(sys.argv[2], encoding="utf-8") if ln.strip()]
types = [e.get("event") or e.get("event_type") or e.get("type") for e in evs]
assert "task_dispatched" in types and "worker_finished" in types, f"unexpected events: {types}"
PY
  then pass_case "TC-RN-03" "headless dry-run, fake CLI execution, token parsing, and events.jsonl verified"; else fail_case "TC-RN-03" "headless live failed: $live_out"; fi
}

# TC-RN-04: t3code runner dry-run + live fake t3 CLI + worktree handoff (.t3code-task.md)
tc_04() {
  local repo="$TMP/r4"
  make_repo "$repo"
  local spec="$TMP/t3-spec.md"
  printf '# Implement Feature X\n' >"$spec"
  local fake_bin="$TMP/t3-bin"
  mkdir -p "$fake_bin"
  cat >"$fake_bin/fake-t3" <<'EOF'
#!/usr/bin/env bash
printf 'LAUNCHED_T3:%s\n' "$1"
EOF
  chmod +x "$fake_bin/fake-t3"

  local out
  out="$(env -i PATH="$fake_bin:$PATH" HOME="$TMP/empty-home" CROSS_HARNESS_REQUIREMENT_ID=R1 CROSS_HARNESS_TASK_ID=T7 CROSS_HARNESS_T3_BIN="$fake_bin/fake-t3" \
    "$RUNNER" --repo "$repo" --runner t3code --json dispatch \
    --role implementer --spec-file "$spec" --worktree --task-id T404)"
  if python3 - "$out" <<'PY'
import json, os, sys
d = json.loads(sys.argv[1])
r = d["result"]
assert r["runner"] == "t3code" and r["exit_code"] == 0
assert os.path.isfile(r["handoff_file"]), "missing .t3code-task.md"
txt = open(r["handoff_file"], encoding="utf-8").read()
assert "Implement Feature X" in txt and "role=implementer" in txt
assert "LAUNCHED_T3:" in r["stdout_preview"]
PY
  then pass_case "TC-RN-04" "t3code worktree handoff (.t3code-task.md) and CLI dispatch verified"; else fail_case "TC-RN-04" "t3code failed: $out"; fi
}

# TC-RN-05: subagent runner produces blind validator packet with zero external CLI
tc_05() {
  local repo="$TMP/r5"
  make_repo "$repo"
  local spec="$TMP/val-spec.md"
  printf '# 04-测试用例.md 实测\n' >"$spec"
  local out
  out="$(env -i PATH="$PATH" HOME="$TMP/empty-home" CROSS_HARNESS_REQUIREMENT_ID=R1 CROSS_HARNESS_TASK_ID=T7 "$RUNNER" --repo "$repo" --runner subagent --json dispatch \
    --role validator --spec-file "$spec" --task-id T505)"
  if python3 - "$out" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
r = d["result"]
assert r["runner"] == "subagent" and r["readonly"] is True and r["blind_to_source"] is True
assert "严禁读取 03-开发设计.md" in r["prompt"]
assert r["recommended_env"].get("PYTHONDONTWRITEBYTECODE") == "1"
PY
  then pass_case "TC-RN-05" "subagent blind validator packet verified"; else fail_case "TC-RN-05" "subagent failed: $out"; fi
}

# TC-RN-06: external pluggable runner discovery via CROSS_HARNESS_RUNNER_DIR & config precedence
tc_06() {
  local repo="$TMP/r6"
  make_repo "$repo"
  local ext_dir="$TMP/ext-runners"
  mkdir -p "$ext_dir"
  cat >"$ext_dir/custom-ci.sh" <<'EOF'
#!/usr/bin/env bash
printf '{"runner":"custom-ci","available":true,"mode":"external-plugin"}\n'
EOF
  chmod +x "$ext_dir/custom-ci.sh"
  printf 'schema_version = 1\n[runner]\ntype = "custom-ci"\n' >"$repo/.cross-harness.toml"

  local out
  out="$(env -i PATH="$PATH" HOME="$TMP/empty-home" CROSS_HARNESS_REQUIREMENT_ID=R1 CROSS_HARNESS_TASK_ID=T7 CROSS_HARNESS_RUNNER_DIR="$ext_dir" \
    "$RUNNER" --repo "$repo" --json probe)"
  if python3 - "$out" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["runner"] == "custom-ci" and d["runner_source"] == "config"
assert d["result"]["mode"] == "external-plugin"
PY
  then pass_case "TC-RN-06" "external plugin discovery via CROSS_HARNESS_RUNNER_DIR and .cross-harness.toml precedence verified"; else fail_case "TC-RN-06" "external plugin failed: $out"; fi
}

# TC-RN-07: unified auto-close-on-done (--keep-terminal / CROSS_HARNESS_AUTO_CLOSE_ON_DONE=0) & Playwright role isolation across headless / t3code / subagent
tc_07() {
  local repo="$TMP/r7"
  make_repo "$repo"
  local spec="$TMP/spec7.md"
  printf '# Verify Task\n' >"$spec"

  # 1. headless live: cleans readonly TMPDIR on rc=0 by default, preserves on --keep-terminal and on rc!=0
  local fake_bin="$TMP/fake-bin7"
  mkdir -p "$fake_bin"
  cat >"$fake_bin/fake-codex-ok" <<'EOF'
#!/usr/bin/env bash
cat >/dev/null
printf '{"type":"turn.completed","usage":{"input_tokens":10,"cached_input_tokens":0,"output_tokens":5}}\n'
EOF
  cat >"$fake_bin/fake-codex-fail" <<'EOF'
#!/usr/bin/env bash
cat >/dev/null
echo "boom" >&2
exit 1
EOF
  chmod +x "$fake_bin/fake-codex-ok" "$fake_bin/fake-codex-fail"

  local ok_out keep_out claude_rev_out claude_val_out sub_out sub_keep_out t3_keep_out
  ok_out="$(env -i PATH="$fake_bin:$PATH" HOME="$TMP/empty-home" CROSS_HARNESS_REQUIREMENT_ID=R1 CROSS_HARNESS_TASK_ID=T7 CROSS_HARNESS_HEADLESS_CODEX_BIN="$fake_bin/fake-codex-ok" \
    "$RUNNER" --repo "$repo" --runner headless --json dispatch --role reviewer --provider codex --spec-file "$spec")"
  keep_out="$(env -i PATH="$fake_bin:$PATH" HOME="$TMP/empty-home" CROSS_HARNESS_REQUIREMENT_ID=R1 CROSS_HARNESS_TASK_ID=T7 CROSS_HARNESS_HEADLESS_CODEX_BIN="$fake_bin/fake-codex-ok" \
    "$RUNNER" --repo "$repo" --runner headless --json dispatch --role reviewer --provider codex --spec-file "$spec" --keep-terminal)"
  claude_rev_out="$(env -i PATH="$PATH" HOME="$TMP/empty-home" CROSS_HARNESS_REQUIREMENT_ID=R1 CROSS_HARNESS_TASK_ID=T7 "$RUNNER" --repo "$repo" --runner headless --json dispatch \
    --role reviewer --provider claude --spec-file "$spec" --dry-run)"
  claude_val_out="$(env -i PATH="$PATH" HOME="$TMP/empty-home" CROSS_HARNESS_REQUIREMENT_ID=R1 CROSS_HARNESS_TASK_ID=T7 "$RUNNER" --repo "$repo" --runner headless --json dispatch \
    --role validator --provider claude --spec-file "$spec" --dry-run)"
  sub_out="$(env -i PATH="$PATH" HOME="$TMP/empty-home" CROSS_HARNESS_REQUIREMENT_ID=R1 CROSS_HARNESS_TASK_ID=T7 "$RUNNER" --repo "$repo" --runner subagent --json dispatch \
    --role reviewer --spec-file "$spec")"
  sub_keep_out="$(env -i PATH="$PATH" HOME="$TMP/empty-home" CROSS_HARNESS_REQUIREMENT_ID=R1 CROSS_HARNESS_TASK_ID=T7 CROSS_HARNESS_AUTO_CLOSE_ON_DONE=0 \
    "$RUNNER" --repo "$repo" --runner subagent --json dispatch --role implementer --spec-file "$spec")"
  t3_keep_out="$(env -i PATH="$PATH" HOME="$TMP/empty-home" CROSS_HARNESS_REQUIREMENT_ID=R1 CROSS_HARNESS_TASK_ID=T7 "$RUNNER" --repo "$repo" --runner t3code --json dispatch \
    --role reviewer --spec-file "$spec" --keep-terminal --dry-run)"

  if python3 - "$ok_out" "$keep_out" "$claude_rev_out" "$claude_val_out" "$sub_out" "$sub_keep_out" "$t3_keep_out" <<'PY'
import json, os, sys

ok_r = json.loads(sys.argv[1])["result"]
assert ok_r["auto_close_on_done"] is True and ok_r["session_closed"] is True
assert ok_r["tmp_dir_cleaned"] is True and not os.path.exists(ok_r["tmp_dir"]), f"tmp_dir not cleaned: {ok_r}"
assert ok_r["playwright_allowed"] is False

keep_r = json.loads(sys.argv[2])["result"]
assert keep_r["auto_close_on_done"] is False and keep_r["tmp_dir_cleaned"] is False
assert os.path.isdir(keep_r["tmp_dir"]), f"--keep-terminal should retain tmp_dir: {keep_r}"

rev_r = json.loads(sys.argv[3])["result"]
assert rev_r["playwright_allowed"] is False
assert "--disallowedTools" in rev_r["command"]
assert any("playwright" in c for c in rev_r["command"])

val_r = json.loads(sys.argv[4])["result"]
assert val_r["playwright_allowed"] is True
assert "--disallowedTools" not in val_r["command"]

sub_r = json.loads(sys.argv[5])["result"]
assert sub_r["auto_close_on_done"] is True
assert sub_r["on_done_cleanup"] == "kill_subagent_after_harvest"
assert sub_r["playwright_allowed"] is False and "严禁运行 Playwright" in sub_r["prompt"]

sub_keep_r = json.loads(sys.argv[6])["result"]
assert sub_keep_r["auto_close_on_done"] is False
assert sub_keep_r["on_done_cleanup"] == "keep_subagent"
assert "严禁运行全量 Playwright" in sub_keep_r["prompt"]

t3_keep_r = json.loads(sys.argv[7])["result"]
assert t3_keep_r["auto_close_on_done"] is False
assert t3_keep_r["on_done_cleanup"] == "keep_t3_thread"
assert t3_keep_r["playwright_allowed"] is False
PY
  then pass_case "TC-RN-07" "unified auto-close-on-done (--keep-terminal / env) & Playwright role isolation verified across headless/t3code/subagent"; else fail_case "TC-RN-07" "cross-runner auto-close/guard check failed"; fi
}

tc_01
tc_02
tc_03
tc_04
tc_05
tc_06
tc_07

echo "SUMMARY: $PASSED passed, $FAILED failed"
[[ "$FAILED" -eq 0 ]]
