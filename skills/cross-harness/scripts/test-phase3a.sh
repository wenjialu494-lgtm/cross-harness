#!/usr/bin/env bash
# test-phase3a.sh — Zero-Orca-dependency regression suite for T049 Phase 3A
# Covers TC-001..TC-015, TC-017, TC-018 (17 cases).
set -euo pipefail

# Precondition gate: require python3 >= 3.11 (stdlib tomllib) for full TOML E2E tests.
if ! command -v python3 >/dev/null 2>&1 || ! python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)' 2>/dev/null; then
  printf 'ERROR: test-phase3a.sh requires python3 >= 3.11 (with stdlib tomllib) to execute Phase 3A TOML end-to-end tests\n' >&2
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

# Construct an isolated PATH without `orca` (or mvn/pnpm/cargo) to prove zero Orca dependency.
ISOLATED_BIN="$TMP_ROOT/isolated-bin"
mkdir -p "$ISOLATED_BIN"
for tool in bash sh env cat chmod cp mkdir rm mv ln touch grep awk sed sort head tail tr wc mktemp dirname basename id cmp diff uname readlink date python3 git jq test; do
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

RPC_SCRIPT="$CROSS_HARNESS_DIR/scripts/resolve-project-config.sh"
REF_SCRIPT="$CROSS_HARNESS_DIR/scripts/resolve-env-facts.sh"
INIT_SCRIPT="$CROSS_HARNESS_DIR/scripts/init-project.sh"
CEF_SCRIPT="$CROSS_HARNESS_DIR/scripts/check-env-facts.sh"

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

make_no_tomllib_pypath() {
  local dir="$1"
  mkdir -p "$dir"
  cat >"$dir/tomllib.py" <<'PY'
raise ModuleNotFoundError("No module named 'tomllib' (simulated Python < 3.11)")
PY
}

tc_001() {
  local tc="TC-001"
  local case_tmp="$TMP_ROOT/$tc"
  local repo_toml="$case_tmp/repo_toml"
  local repo_json="$case_tmp/repo_json"
  local repo_both="$case_tmp/repo_both"
  mkdir -p "$repo_toml" "$repo_json" "$repo_both" "$case_tmp/ext"

  [[ -x "$RPC_SCRIPT" ]] || { fail_case "$tc" "missing executable $RPC_SCRIPT"; return; }

  cat >"$repo_toml/.cross-harness.toml" <<'EOF'
# Leading comment
schema_version = 1 # inline comment
project = "toml-proj"
stack = ["python-pytest"] # stack comment
EOF

  cat >"$repo_json/.cross-harness.json" <<'EOF'
{
  "schema_version": 1,
  "project": "json-proj",
  "stack": ["node-npm"]
}
EOF

  cat >"$repo_both/.cross-harness.toml" <<'EOF'
schema_version = 1
project = "from-toml"
EOF
  cat >"$repo_both/.cross-harness.json" <<'EOF'
{
  "schema_version": 1,
  "project": "from-json"
}
EOF

  cat >"$case_tmp/ext/cli.toml" <<'EOF'
schema_version = 1
project = "from-cli"
EOF
  cat >"$case_tmp/ext/env.json" <<'EOF'
{"schema_version": 1, "project": "from-env"}
EOF

  # (a) TOML with comments
  run_capture "$RPC_SCRIPT" --repo "$repo_toml" --json
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "(a) exit $LAST_RC: $LAST_STDERR"; return; }
  python3 - "$LAST_STDOUT" <<'PY' || { fail_case "$tc" "(a) JSON mismatch: $LAST_STDOUT"; return; }
import json, sys
d = json.loads(sys.argv[1])
assert d["source"] == "toml" and d["format"] == "toml"
assert d["found"] is True and d["valid"] is True
assert d["config"]["project"] == "toml-proj"
assert d["config"]["stack"] == ["python-pytest"]
PY

  # (b) JSON fallback
  run_capture "$RPC_SCRIPT" --repo "$repo_json" --json
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "(b) exit $LAST_RC: $LAST_STDERR"; return; }
  python3 - "$LAST_STDOUT" <<'PY' || { fail_case "$tc" "(b) JSON mismatch: $LAST_STDOUT"; return; }
import json, sys
d = json.loads(sys.argv[1])
assert d["source"] == "json" and d["format"] == "json"
assert d["config"]["project"] == "json-proj"
PY

  # (c) Both exist -> TOML wins, WARN on stderr, stdout pure JSON
  run_capture "$RPC_SCRIPT" --repo "$repo_both" --json
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "(c) exit $LAST_RC: $LAST_STDERR"; return; }
  [[ "$LAST_STDERR" == *"WARN:"* && "$LAST_STDERR" == *".cross-harness.toml"* && "$LAST_STDERR" == *".cross-harness.json"* ]] || {
    fail_case "$tc" "(c) missing coexistence WARN on stderr: $LAST_STDERR"; return
  }
  python3 - "$LAST_STDOUT" <<'PY' || { fail_case "$tc" "(c) stdout not pure JSON or wrong project: $LAST_STDOUT"; return; }
import json, sys
d = json.loads(sys.argv[1])
assert d["source"] == "toml" and d["format"] == "toml"
assert d["config"]["project"] == "from-toml"
PY

  # (d) --file > CROSS_HARNESS_CONFIG_FILE > .cross-harness.toml
  run_capture env CROSS_HARNESS_CONFIG_FILE="$case_tmp/ext/env.json" "$RPC_SCRIPT" --repo "$repo_both" --json
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "(d1) env override exit $LAST_RC: $LAST_STDERR"; return; }
  python3 - "$LAST_STDOUT" <<'PY' || { fail_case "$tc" "(d1) env override mismatch: $LAST_STDOUT"; return; }
import json, sys
d = json.loads(sys.argv[1])
assert d["source"] == "env" and d["config"]["project"] == "from-env"
PY

  run_capture env CROSS_HARNESS_CONFIG_FILE="$case_tmp/ext/env.json" "$RPC_SCRIPT" --repo "$repo_both" --file "$case_tmp/ext/cli.toml" --json
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "(d2) cli override exit $LAST_RC: $LAST_STDERR"; return; }
  python3 - "$LAST_STDOUT" <<'PY' || { fail_case "$tc" "(d2) cli override mismatch: $LAST_STDOUT"; return; }
import json, sys
d = json.loads(sys.argv[1])
assert d["source"] == "cli" and d["config"]["project"] == "from-cli"
PY

  pass_case "$tc" "TOML/JSON format support, coexistence WARN, and precedence verified"
}

tc_002() {
  local tc="TC-002"
  local case_tmp="$TMP_ROOT/$tc"
  local no_toml_py="$case_tmp/no_tomllib"
  local repo_toml="$case_tmp/repo_toml"
  local repo_json="$case_tmp/repo_json"
  mkdir -p "$repo_toml" "$repo_json"
  make_no_tomllib_pypath "$no_toml_py"

  [[ -x "$RPC_SCRIPT" ]] || { fail_case "$tc" "missing executable $RPC_SCRIPT"; return; }

  printf 'schema_version = 1\nproject = "p1"\n' >"$repo_toml/.cross-harness.toml"
  printf '{"schema_version": 1, "project": "p2"}\n' >"$repo_json/.cross-harness.json"
  printf 'schema_version: 1\n' >"$case_tmp/.cross-harness.yaml"

  # (a) Missing tomllib + .cross-harness.toml -> exit 2, empty stdout, clear upgrade/json hint
  run_capture env PYTHONPATH="$no_toml_py" "$RPC_SCRIPT" --repo "$repo_toml" --json
  [[ "$LAST_RC" -eq 2 && "$LAST_STDOUT_BYTES" -eq 0 ]] || {
    fail_case "$tc" "(a) expected exit 2 empty stdout, got rc=$LAST_RC bytes=$LAST_STDOUT_BYTES stderr=$LAST_STDERR"; return
  }
  [[ "$LAST_STDERR" == *"tomllib"* && ( "$LAST_STDERR" == *"3.11"* || "$LAST_STDERR" == *".cross-harness.json"* ) ]] || {
    fail_case "$tc" "(a) stderr missing actionable hint: $LAST_STDERR"; return
  }

  # (b) Missing tomllib + .cross-harness.json -> exit 0
  run_capture env PYTHONPATH="$no_toml_py" "$RPC_SCRIPT" --repo "$repo_json" --json
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "(b) expected exit 0 for JSON fallback, got $LAST_RC: $LAST_STDERR"; return; }
  python3 - "$LAST_STDOUT" <<'PY' || { fail_case "$tc" "(b) JSON mismatch: $LAST_STDOUT"; return; }
import json, sys
d = json.loads(sys.argv[1])
assert d["source"] == "json" and d["config"]["project"] == "p2"
PY

  # (c) Reject .yaml -> exit 2, empty stdout
  run_capture "$RPC_SCRIPT" --repo "$repo_json" --file "$case_tmp/.cross-harness.yaml" --json
  [[ "$LAST_RC" -eq 2 && "$LAST_STDOUT_BYTES" -eq 0 && -n "$LAST_STDERR" ]] || {
    fail_case "$tc" "(c) expected exit 2 empty stdout for .yaml, got rc=$LAST_RC bytes=$LAST_STDOUT_BYTES"; return
  }

  pass_case "$tc" "missing tomllib protection and YAML rejection verified"
}

tc_003() {
  local tc="TC-003"
  local case_tmp="$TMP_ROOT/$tc"
  local repo_min="$case_tmp/my-min-repo"
  local repo_full="$case_tmp/repo_full"
  mkdir -p "$repo_min" "$repo_full"

  [[ -x "$RPC_SCRIPT" ]] || { fail_case "$tc" "missing executable $RPC_SCRIPT"; return; }

  printf 'schema_version = 1\n' >"$repo_min/.cross-harness.toml"
  cat >"$repo_full/.cross-harness.toml" <<'EOF'
schema_version = 1
project = "full-app"
stack = ["python-uv", "node-pnpm"]
env_facts_path = "docs/env-facts.md"
coding_standards = ["python-dev"]

[commands]
build = "pnpm run build"
test = "uv run pytest -q"
lint = "ruff check ."
format = "ruff format --check ."

[risk_paths]
impact_i3 = ["**/billing/**"]
complexity_l3 = ["**/statemachine/**"]

[gates]
core = ["G1", "G7"]
plugins = ["python-pytest"]

[tracker]
type = "github"
repo = "org/full-app"
EOF

  run_capture "$RPC_SCRIPT" --repo "$repo_min" --json
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "(a) exit $LAST_RC: $LAST_STDERR"; return; }
  python3 - "$LAST_STDOUT" <<'PY' || { fail_case "$tc" "(a) defaults mismatch: $LAST_STDOUT"; return; }
import json, sys
d = json.loads(sys.argv[1])
c = d["config"]
assert c["schema_version"] == 1
assert c["project"] == "my-min-repo"
assert c["stack"] == []
assert c["env_facts_path"] is None
assert c["coding_standards"] == []
assert c["commands"] == {"build": None, "test": None, "lint": None, "format": None}
assert c["risk_paths"] == {"impact_i3": [], "complexity_l3": []}
assert c["gates"] == {"core": [], "plugins": []}
assert c["tracker"] == {"type": "mcp-dashboard"}
PY

  run_capture "$RPC_SCRIPT" --repo "$repo_full" --json
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "(b) exit $LAST_RC: $LAST_STDERR"; return; }
  python3 - "$LAST_STDOUT" <<'PY' || { fail_case "$tc" "(b) full schema mismatch: $LAST_STDOUT"; return; }
import json, sys
d = json.loads(sys.argv[1])
c = d["config"]
assert c["project"] == "full-app"
assert c["stack"] == ["python-uv", "node-pnpm"]
assert c["env_facts_path"] == "docs/env-facts.md"
assert c["coding_standards"] == ["python-dev"]
assert c["commands"] == {
    "build": "pnpm run build",
    "test": "uv run pytest -q",
    "lint": "ruff check .",
    "format": "ruff format --check .",
}
assert c["risk_paths"] == {"impact_i3": ["**/billing/**"], "complexity_l3": ["**/statemachine/**"]}
assert c["gates"] == {"core": ["G1", "G7"], "plugins": ["python-pytest"]}
assert c["tracker"] == {"type": "github", "repo": "org/full-app"}
PY

  pass_case "$tc" "Schema v1 defaults and full-field passthrough verified"
}

tc_004() {
  local tc="TC-004"
  local case_tmp="$TMP_ROOT/$tc"
  mkdir -p "$case_tmp"

  [[ -x "$RPC_SCRIPT" ]] || { fail_case "$tc" "missing executable $RPC_SCRIPT"; return; }

  check_invalid_toml() {
    local name="$1" content="$2"
    local repo="$case_tmp/t_$name"
    mkdir -p "$repo"
    printf '%s\n' "$content" >"$repo/.cross-harness.toml"
    run_capture "$RPC_SCRIPT" --repo "$repo" --json
    [[ "$LAST_RC" -eq 2 && "$LAST_STDOUT_BYTES" -eq 0 && -n "$LAST_STDERR" ]] || {
      fail_case "$tc" "invalid toml ($name) rc=$LAST_RC bytes=$LAST_STDOUT_BYTES stderr=$LAST_STDERR"
      return 1
    }
  }

  check_invalid_json() {
    local name="$1" content="$2"
    local repo="$case_tmp/j_$name"
    mkdir -p "$repo"
    printf '%s\n' "$content" >"$repo/.cross-harness.json"
    run_capture "$RPC_SCRIPT" --repo "$repo" --json
    [[ "$LAST_RC" -eq 2 && "$LAST_STDOUT_BYTES" -eq 0 && -n "$LAST_STDERR" ]] || {
      fail_case "$tc" "invalid json ($name) rc=$LAST_RC bytes=$LAST_STDOUT_BYTES stderr=$LAST_STDERR"
      return 1
    }
  }

  check_invalid_toml "missing_ver" 'project = "no-ver"' || return
  check_invalid_toml "ver_2" 'schema_version = 2' || return
  check_invalid_json "bool_ver" '{"schema_version": true}' || return
  check_invalid_toml "unknown_top" $'schema_version = 1\nenv_fact_path = "docs/a.md"' || return
  check_invalid_toml "unknown_cmd" $'schema_version = 1\n[commands]\nrun = "x"' || return
  check_invalid_toml "unknown_risk" $'schema_version = 1\n[risk_paths]\nlow = ["a"]' || return
  check_invalid_toml "unknown_gates" $'schema_version = 1\n[gates]\nextra = ["G1"]' || return
  check_invalid_toml "unknown_tracker" $'schema_version = 1\n[tracker]\ntype = "local"\nbogus = "1"' || return
  check_invalid_toml "bad_stack_type" $'schema_version = 1\nstack = "python"' || return
  check_invalid_toml "bad_tracker_type" $'schema_version = 1\n[tracker]\ntype = "jira"' || return
  check_invalid_toml "broken_toml" 'schema_version = [' || return
  check_invalid_json "broken_json" '{"schema_version": 1,' || return

  pass_case "$tc" "fail-closed schema & syntax rejection with empty stdout verified"
}

tc_005() {
  local tc="TC-005"
  local case_tmp="$TMP_ROOT/$tc"
  local repo="$case_tmp/repo"
  local empty_repo="$case_tmp/empty_repo"
  mkdir -p "$repo" "$empty_repo"

  [[ -x "$RPC_SCRIPT" ]] || { fail_case "$tc" "missing executable $RPC_SCRIPT"; return; }

  cat >"$repo/.cross-harness.toml" <<'EOF'
schema_version = 1
project = "cli-demo"
stack = ["python-pytest", "node-pnpm"]

[commands]
test = "pytest -q"
EOF

  # --get text & json
  run_capture "$RPC_SCRIPT" --repo "$repo" --get project
  [[ "$LAST_RC" -eq 0 && "$LAST_STDOUT" == "cli-demo" ]] || { fail_case "$tc" "--get project text failed"; return; }

  run_capture "$RPC_SCRIPT" --repo "$repo" --get commands.test --json
  [[ "$LAST_RC" -eq 0 && "$LAST_STDOUT" == '"pytest -q"' ]] || { fail_case "$tc" "--get commands.test json: $LAST_STDOUT"; return; }

  run_capture "$RPC_SCRIPT" --repo "$repo" --get stack
  [[ "$LAST_RC" -eq 0 && "$LAST_STDOUT" == $'python-pytest\nnode-pnpm' ]] || { fail_case "$tc" "--get stack text: $LAST_STDOUT"; return; }

  run_capture "$RPC_SCRIPT" --repo "$repo" --get stack --json
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "--get stack json rc=$LAST_RC"; return; }
  python3 -c 'import json,sys; assert json.loads(sys.argv[1]) == ["python-pytest", "node-pnpm"]' "$LAST_STDOUT" || {
    fail_case "$tc" "--get stack json payload: $LAST_STDOUT"; return
  }

  # --get nonexistent -> exit 2 empty stdout
  run_capture "$RPC_SCRIPT" --repo "$repo" --get nonexistent --json
  [[ "$LAST_RC" -eq 2 && "$LAST_STDOUT_BYTES" -eq 0 ]] || { fail_case "$tc" "--get nonexistent must exit 2 empty stdout"; return; }

  # --validate & --help
  run_capture "$RPC_SCRIPT" --repo "$repo" --validate
  [[ "$LAST_RC" -eq 0 && "$LAST_STDOUT" == *"OK:"* ]] || { fail_case "$tc" "--validate failed: $LAST_STDOUT"; return; }

  run_capture "$RPC_SCRIPT" --help
  [[ "$LAST_RC" -eq 0 && "$LAST_STDOUT" == *"Usage:"* ]] || { fail_case "$tc" "--help failed"; return; }

  # empty repo -> default fallback exit 0
  run_capture "$RPC_SCRIPT" --repo "$empty_repo" --json
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "empty repo exit $LAST_RC"; return; }
  python3 - "$LAST_STDOUT" <<'PY' || { fail_case "$tc" "empty repo json mismatch: $LAST_STDOUT"; return; }
import json, sys
d = json.loads(sys.argv[1])
assert d["found"] is False and d["source"] == "default" and d["format"] == "default"
assert d["config_path"] is None and d["rel_path"] is None and d["valid"] is True
assert d["config"]["project"] == "empty_repo"
PY

  # explicit missing --file / env -> exit 2 empty stdout
  run_capture "$RPC_SCRIPT" --repo "$empty_repo" --file "$case_tmp/missing.toml" --json
  [[ "$LAST_RC" -eq 2 && "$LAST_STDOUT_BYTES" -eq 0 ]] || { fail_case "$tc" "missing --file must exit 2 empty stdout"; return; }

  run_capture env CROSS_HARNESS_CONFIG_FILE="$case_tmp/missing.toml" "$RPC_SCRIPT" --repo "$empty_repo" --json
  [[ "$LAST_RC" -eq 2 && "$LAST_STDOUT_BYTES" -eq 0 ]] || { fail_case "$tc" "missing env file must exit 2 empty stdout"; return; }

  pass_case "$tc" "CLI --get/--validate/--help, default fallback, and explicit-missing contracts verified"
}

tc_006() {
  local tc="TC-006"
  local case_tmp="$TMP_ROOT/$tc"
  mkdir -p "$case_tmp"
  printf 'outside\n' >"$case_tmp/outside.md"

  [[ -x "$RPC_SCRIPT" ]] || { fail_case "$tc" "missing executable $RPC_SCRIPT"; return; }

  local i=0
  for bad_path in "/etc/passwd" "../outside.md" "docs/../../outside.md"; do
    i=$((i + 1))
    local repo="$case_tmp/r$i"
    mkdir -p "$repo"
    printf 'schema_version = 1\nenv_facts_path = "%s"\n' "$bad_path" >"$repo/.cross-harness.toml"
    run_capture "$RPC_SCRIPT" --repo "$repo" --json
    [[ "$LAST_RC" -eq 2 && "$LAST_STDOUT_BYTES" -eq 0 && -n "$LAST_STDERR" ]] || {
      fail_case "$tc" "attack '$bad_path' rc=$LAST_RC bytes=$LAST_STDOUT_BYTES"; return
    }
  done

  # (d) Symlink escape (including dangling symlink pointing outside repo)
  local repo_sym="$case_tmp/r_sym"
  mkdir -p "$repo_sym/docs"
  ln -s "../../outside-nonexistent.md" "$repo_sym/docs/link.md"
  printf 'schema_version = 1\nenv_facts_path = "docs/link.md"\n' >"$repo_sym/.cross-harness.toml"
  run_capture "$RPC_SCRIPT" --repo "$repo_sym" --json
  [[ "$LAST_RC" -eq 2 && "$LAST_STDOUT_BYTES" -eq 0 && -n "$LAST_STDERR" ]] || {
    fail_case "$tc" "symlink escape rc=$LAST_RC bytes=$LAST_STDOUT_BYTES"; return
  }

  # (e) Null byte in JSON
  local repo_null="$case_tmp/r_null"
  mkdir -p "$repo_null"
  printf '{"schema_version": 1, "env_facts_path": "docs/a\\u0000b.md"}\n' >"$repo_null/.cross-harness.json"
  run_capture "$RPC_SCRIPT" --repo "$repo_null" --json
  [[ "$LAST_RC" -eq 2 && "$LAST_STDOUT_BYTES" -eq 0 && -n "$LAST_STDERR" ]] || {
    fail_case "$tc" "null byte attack rc=$LAST_RC bytes=$LAST_STDOUT_BYTES"; return
  }

  pass_case "$tc" "5-layer env_facts_path traversal and symlink escape protection verified"
}

tc_007() {
  local tc="TC-007"
  local case_tmp="$TMP_ROOT/$tc"
  local repo="$case_tmp/repo"
  mkdir -p "$repo/02document" "$repo/docs" "$repo/custom"
  printf '# root\n' >"$repo/ENV_FACTS.md"
  printf '# docs en\n' >"$repo/docs/env-facts.md"
  printf '# docs zh\n' >"$repo/docs/环境事实清单.md"
  printf '# 02document\n' >"$repo/02document/环境事实清单.md"
  printf '# cfg\n' >"$repo/docs/cfg-facts.md"
  printf '# env\n' >"$repo/custom/env.md"
  printf '# cli\n' >"$repo/custom/cli.md"

  printf 'schema_version = 1\nenv_facts_path = "docs/cfg-facts.md"\n' >"$repo/.cross-harness.toml"

  check_lvl() {
    local exp_src="$1" exp_rel="$2"
    shift 2
    run_capture "$@"
    [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "$exp_src rc=$LAST_RC stderr=$LAST_STDERR"; return 1; }
    if ! python3 - "$LAST_STDOUT" "$exp_src" "$exp_rel" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["found"] is True
assert d["source"] == sys.argv[2], f"expected {sys.argv[2]}, got {d['source']}"
assert d["rel_path"] == sys.argv[3], f"expected {sys.argv[3]}, got {d['rel_path']}"
PY
    then
      fail_case "$tc" "expected source=$exp_src rel=$exp_rel, got: $LAST_STDOUT"
      return 1
    fi
  }

  check_lvl "cli" "custom/cli.md" env CROSS_HARNESS_ENV_FACTS_FILE="custom/env.md" "$REF_SCRIPT" --repo "$repo" --file "custom/cli.md" --json || return 0
  check_lvl "env" "custom/env.md" env CROSS_HARNESS_ENV_FACTS_FILE="custom/env.md" "$REF_SCRIPT" --repo "$repo" --json || return 0
  check_lvl "config" "docs/cfg-facts.md" "$REF_SCRIPT" --repo "$repo" --json || return 0

  # Omit env_facts_path in config -> fall through to level 4..7
  printf 'schema_version = 1\n' >"$repo/.cross-harness.toml"
  check_lvl "legacy_02document" "02document/环境事实清单.md" "$REF_SCRIPT" --repo "$repo" --json || return 0
  rm "$repo/02document/环境事实清单.md"
  check_lvl "docs_zh" "docs/环境事实清单.md" "$REF_SCRIPT" --repo "$repo" --json || return 0
  rm "$repo/docs/环境事实清单.md"
  check_lvl "docs_en" "docs/env-facts.md" "$REF_SCRIPT" --repo "$repo" --json || return 0
  rm "$repo/docs/env-facts.md"
  check_lvl "root_en" "ENV_FACTS.md" "$REF_SCRIPT" --repo "$repo" --json || return 0

  pass_case "$tc" "7-level env-facts resolution chain verified"
}

tc_008() {
  local tc="TC-008"
  local case_tmp="$TMP_ROOT/$tc"
  local repo_miss="$case_tmp/repo_miss"
  local repo_dir="$case_tmp/repo_dir"
  local repo_bad="$case_tmp/repo_bad"
  local repo_esc="$case_tmp/repo_esc"
  local repo_old="$case_tmp/repo_old"
  mkdir -p "$repo_miss/02document" "$repo_dir/02document" "$repo_dir/docs" "$repo_bad/02document" "$repo_esc/02document" "$repo_old/02document"

  printf '# legacy\n' >"$repo_miss/02document/环境事实清单.md"
  printf '# legacy\n' >"$repo_dir/02document/环境事实清单.md"
  printf '# legacy\n' >"$repo_bad/02document/环境事实清单.md"
  printf '# legacy\n' >"$repo_esc/02document/环境事实清单.md"
  printf '# legacy\n' >"$repo_old/02document/环境事实清单.md"

  printf 'schema_version = 1\nenv_facts_path = "docs/missing.md"\n' >"$repo_miss/.cross-harness.toml"
  printf 'schema_version = 1\nenv_facts_path = "docs"\n' >"$repo_dir/.cross-harness.toml"
  printf 'schema_version = 2\n' >"$repo_bad/.cross-harness.toml"
  printf 'schema_version = 1\nenv_facts_path = "../outside.md"\n' >"$repo_esc/.cross-harness.toml"

  # (a1) configured missing file -> exit 1, source=config, no fallback
  run_capture "$REF_SCRIPT" --repo "$repo_miss" --json
  [[ "$LAST_RC" -eq 1 ]] || { fail_case "$tc" "(a1) expected exit 1, got $LAST_RC"; return; }
  python3 - "$LAST_STDOUT" <<'PY' || { fail_case "$tc" "(a1) json: $LAST_STDOUT"; return; }
import json, sys
d = json.loads(sys.argv[1])
assert d["found"] is False and d["path"] is None and d["source"] == "config"
PY

  # (a2) configured directory -> exit 1, source=config, no fallback
  run_capture "$REF_SCRIPT" --repo "$repo_dir" --json
  [[ "$LAST_RC" -eq 1 ]] || { fail_case "$tc" "(a2) expected exit 1, got $LAST_RC"; return; }
  python3 - "$LAST_STDOUT" <<'PY' || { fail_case "$tc" "(a2) json: $LAST_STDOUT"; return; }
import json, sys
d = json.loads(sys.argv[1])
assert d["found"] is False and d["path"] is None and d["source"] == "config"
PY

  # (b) malformed config or path escape -> exit 2, empty stdout
  for r in "$repo_bad" "$repo_esc"; do
    run_capture "$REF_SCRIPT" --repo "$r" --json
    [[ "$LAST_RC" -eq 2 && "$LAST_STDOUT_BYTES" -eq 0 && -n "$LAST_STDERR" ]] || {
      fail_case "$tc" "(b) expected exit 2 empty stdout for $r, got rc=$LAST_RC bytes=$LAST_STDOUT_BYTES"; return
    }
  done

  # (c) legacy repo with no config -> exit 0, legacy_02document
  run_capture "$REF_SCRIPT" --repo "$repo_old" --json
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "(c) legacy rc=$LAST_RC"; return; }
  python3 - "$LAST_STDOUT" <<'PY' || { fail_case "$tc" "(c) json: $LAST_STDOUT"; return; }
import json, sys
d = json.loads(sys.argv[1])
assert d["found"] is True and d["source"] == "legacy_02document"
PY

  pass_case "$tc" "resolve-env-facts fail-closed and legacy zero-breakage verified"
}

tc_009() {
  local tc="TC-009"
  local case_tmp="$TMP_ROOT/$tc"
  local repo_dry="$case_tmp/repo_dry"
  local repo_keep="$case_tmp/repo_keep"
  local repo_force="$case_tmp/repo_force"
  local repo_bad="$case_tmp/repo_bad"
  local repo_fb="$case_tmp/repo_fb"
  local no_toml_py="$case_tmp/no_tomllib"
  mkdir -p "$repo_dry" "$repo_keep/docs" "$repo_force/docs" "$repo_bad/docs" "$repo_fb"
  make_no_tomllib_pypath "$no_toml_py"

  [[ -x "$INIT_SCRIPT" ]] || { fail_case "$tc" "missing executable $INIT_SCRIPT"; return; }

  printf 'pyproject\n' >"$repo_dry/requirements.txt"
  printf 'reqs\n' >"$repo_fb/requirements.txt"

  # (a) --dry-run writes zero files
  run_capture "$INIT_SCRIPT" --repo "$repo_dry" --dry-run --json
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "(a) dry-run rc=$LAST_RC stderr=$LAST_STDERR"; return; }
  [[ ! -e "$repo_dry/.cross-harness.toml" && ! -e "$repo_dry/docs" ]] || {
    fail_case "$tc" "(a) dry-run wrote files to disk"; return
  }

  # (b) default does not overwrite existing files
  printf 'schema_version = 1\nproject = "custom-keep"\n' >"$repo_keep/.cross-harness.toml"
  printf '# custom-keep-facts\n' >"$repo_keep/docs/env-facts.md"
  printf 'schema_version = 1\nproject = "custom-keep"\n' >"$repo_force/.cross-harness.toml"
  printf '# custom-keep-facts\n' >"$repo_force/docs/env-facts.md"

  run_capture "$INIT_SCRIPT" --repo "$repo_keep" --json
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "(b) rc=$LAST_RC stderr=$LAST_STDERR"; return; }
  [[ "$(cat "$repo_keep/.cross-harness.toml")" == $'schema_version = 1\nproject = "custom-keep"' ]] || {
    fail_case "$tc" "(b) overwrote existing .cross-harness.toml"; return
  }
  [[ "$(cat "$repo_keep/docs/env-facts.md")" == "# custom-keep-facts" ]] || {
    fail_case "$tc" "(b) overwrote existing env-facts.md"; return
  }
  python3 - "$LAST_STDOUT" <<'PY' || { fail_case "$tc" "(b) action mismatch: $LAST_STDOUT"; return; }
import json, sys
d = json.loads(sys.argv[1])
assert d["config_file"]["action"] == "skipped_exists"
assert d["env_facts_file"]["action"] == "skipped_exists"
PY

  # (c) --force overwrites atomically
  run_capture "$INIT_SCRIPT" --repo "$repo_force" --force --json
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "(c) force rc=$LAST_RC stderr=$LAST_STDERR"; return; }
  python3 - "$LAST_STDOUT" <<'PY' || { fail_case "$tc" "(c) force json: $LAST_STDOUT"; return; }
import json, sys
d = json.loads(sys.argv[1])
assert d["config_file"]["action"] == "overwritten"
assert d["env_facts_file"]["action"] == "overwritten"
PY
  run_capture "$RPC_SCRIPT" --repo "$repo_force" --validate
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "(c) validate failed after force"; return; }

  # (d) Illegal args -> exit 2 empty stdout
  printf 'outside\n' >"$case_tmp/outside.md"
  ln -s "../../outside.md" "$repo_bad/docs/sym.md"
  for bad_call in \
    "--env-facts-path ../escape.md" \
    "--env-facts-path /abs.md" \
    "--env-facts-path docs" \
    "--env-facts-path docs/sym.md" \
    "--format yaml" \
    "--tracker jira"
  do
    # shellcheck disable=SC2086
    run_capture "$INIT_SCRIPT" --repo "$repo_bad" $bad_call --json
    [[ "$LAST_RC" -eq 2 && "$LAST_STDOUT_BYTES" -eq 0 && -n "$LAST_STDERR" ]] || {
      fail_case "$tc" "(d) '$bad_call' rc=$LAST_RC bytes=$LAST_STDOUT_BYTES"; return
    }
  done

  # (e) Missing tomllib fallback contract
  run_capture env PYTHONPATH="$no_toml_py" "$INIT_SCRIPT" --repo "$repo_fb" --format toml --json
  [[ "$LAST_RC" -eq 2 && "$LAST_STDOUT_BYTES" -eq 0 && "$LAST_STDERR" == *"tomllib"* ]] || {
    fail_case "$tc" "(e1) explicit --format toml without tomllib rc=$LAST_RC bytes=$LAST_STDOUT_BYTES stderr=$LAST_STDERR"; return
  }

  run_capture env PYTHONPATH="$no_toml_py" "$INIT_SCRIPT" --repo "$repo_fb" --json
  [[ "$LAST_RC" -eq 0 && "$LAST_STDERR" == *"WARN:"* ]] || {
    fail_case "$tc" "(e2) default fallback rc=$LAST_RC stderr=$LAST_STDERR"; return
  }
  [[ -f "$repo_fb/.cross-harness.json" && ! -e "$repo_fb/.cross-harness.toml" ]] || {
    fail_case "$tc" "(e2) expected .cross-harness.json only"; return
  }
  python3 - "$LAST_STDOUT" <<'PY' || { fail_case "$tc" "(e2) json fallback fields: $LAST_STDOUT"; return; }
import json, sys
d = json.loads(sys.argv[1])
assert d["format"] == "json"
assert d["format_fallback"] == "tomllib unavailable"
PY
  run_capture env PYTHONPATH="$no_toml_py" "$RPC_SCRIPT" --repo "$repo_fb" --validate
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "(e2) --validate failed in no-tomllib env: $LAST_STDERR"; return; }

  pass_case "$tc" "init-project dry-run, idempotency, --force, safety guards, and tomllib fallback verified"
}

tc_010() {
  local tc="TC-010"
  local case_tmp="$TMP_ROOT/$tc"
  local r_uv="$case_tmp/py_uv"
  local r_poetry="$case_tmp/py_poetry"
  local r_venv="$case_tmp/py_venv"
  local r_pytest="$case_tmp/py_pytest"
  local r_unittest="$case_tmp/py_unittest"
  mkdir -p "$r_uv" "$r_poetry" "$r_venv/.venv/bin" "$r_pytest" "$r_unittest"

  [[ -x "$INIT_SCRIPT" ]] || { fail_case "$tc" "missing executable $INIT_SCRIPT"; return; }

  touch "$r_uv/uv.lock"
  printf '[project]\nname = "uvapp"\n[tool.ruff]\nline-length = 100\n' >"$r_uv/pyproject.toml"

  touch "$r_poetry/poetry.lock"
  printf '[tool.poetry]\nname = "poetryapp"\n' >"$r_poetry/pyproject.toml"

  printf '[project]\nname = "venvapp"\n' >"$r_venv/pyproject.toml"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$r_venv/.venv/bin/pytest"
  chmod +x "$r_venv/.venv/bin/pytest"

  printf '[pytest]\naddopts = -q\n' >"$r_pytest/pytest.ini"
  printf 'requests==2.31.0\n' >"$r_unittest/requirements.txt"

  local today_str
  today_str="$(date +%Y-%m-%d)"

  check_py_repo() {
    local repo="$1" exp_stack="$2" exp_test="$3" exp_lint="$4"
    run_capture "$INIT_SCRIPT" --repo "$repo" --json
    [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "init $repo rc=$LAST_RC stderr=$LAST_STDERR"; return 1; }
    run_capture "$RPC_SCRIPT" --repo "$repo" --validate
    [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "validate $repo failed: $LAST_STDERR"; return 1; }
    run_capture "$RPC_SCRIPT" --repo "$repo" --json
    [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "resolve $repo failed"; return 1; }
    if ! python3 - "$LAST_STDOUT" "$exp_stack" "$exp_test" "$exp_lint" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
c = d["config"]
assert sys.argv[2] in c["stack"], f"expected {sys.argv[2]} in {c['stack']}"
assert c["commands"]["test"] == sys.argv[3], f"expected test={sys.argv[3]}, got {c['commands']['test']}"
exp_lint = sys.argv[4] or None
assert c["commands"]["lint"] == exp_lint, f"expected lint={exp_lint}, got {c['commands']['lint']}"
assert c["coding_standards"] == ["python-dev"], c["coding_standards"]
assert "**/migrations/**" in c["risk_paths"]["impact_i3"], c["risk_paths"]
PY
    then
      fail_case "$tc" "$repo config mismatch: $LAST_STDOUT"
      return 1
    fi
    grep -q "$today_str" "$repo/docs/env-facts.md" || { fail_case "$tc" "$repo env-facts missing today $today_str"; return 1; }
  }

  check_py_repo "$r_uv" "python-uv" "uv run pytest -q" "ruff check ." || return 0
  check_py_repo "$r_poetry" "python-poetry" "poetry run pytest -q" "" || return 0
  check_py_repo "$r_venv" "python-pytest" ".venv/bin/pytest -q" "" || return 0
  check_py_repo "$r_pytest" "python-pytest" "pytest -q" "" || return 0
  check_py_repo "$r_unittest" "python-unittest" "python3 -m unittest discover" "" || return 0

  pass_case "$tc" "5 Python ecosystem probes (uv/poetry/venv/pytest/unittest + ruff) verified"
}

tc_011() {
  local tc="TC-011"
  local case_tmp="$TMP_ROOT/$tc"
  local r_mvn="$case_tmp/java_mvn"
  local r_grd="$case_tmp/java_grd"
  local r_node="$case_tmp/node_pnpm"
  local r_go="$case_tmp/go_mod"
  local r_rust="$case_tmp/rust_cargo"
  mkdir -p "$r_mvn" "$r_grd" "$r_node" "$r_go" "$r_rust"

  [[ -x "$INIT_SCRIPT" ]] || { fail_case "$tc" "missing executable $INIT_SCRIPT"; return; }

  printf '<project></project>\n' >"$r_mvn/pom.xml"
  printf 'plugins {}\n' >"$r_grd/build.gradle.kts"
  cat >"$r_node/package.json" <<'EOF'
{
  "name": "web",
  "scripts": {
    "build": "vite build",
    "test": "vitest run",
    "lint": "eslint ."
  }
}
EOF
  touch "$r_node/pnpm-lock.yaml"
  printf 'module example.com/app\ngo 1.22\n' >"$r_go/go.mod"
  printf '[package]\nname = "rsapp"\nversion = "0.1.0"\n' >"$r_rust/Cargo.toml"

  # Test Java Maven with JSON + github tracker + custom env-facts-path
  run_capture "$INIT_SCRIPT" --repo "$r_mvn" --format json --tracker github --env-facts-path "custom/facts.md" --json
  [[ "$LAST_RC" -eq 0 && -f "$r_mvn/.cross-harness.json" && -f "$r_mvn/custom/facts.md" ]] || {
    fail_case "$tc" "java_mvn init failed rc=$LAST_RC stderr=$LAST_STDERR"; return
  }
  run_capture "$RPC_SCRIPT" --repo "$r_mvn" --validate
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "java_mvn validate failed"; return; }
  run_capture "$RPC_SCRIPT" --repo "$r_mvn" --json
  python3 - "$LAST_STDOUT" <<'PY' || { fail_case "$tc" "java_mvn config mismatch: $LAST_STDOUT"; return; }
import json, sys
c = json.loads(sys.argv[1])["config"]
assert "java-maven" in c["stack"]
assert c["coding_standards"] == ["java-dev"]
assert c["env_facts_path"] == "custom/facts.md"
assert c["tracker"] == {"type": "github"}
PY

  # Test Java Gradle with local tracker
  run_capture "$INIT_SCRIPT" --repo "$r_grd" --tracker local --json
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "java_grd init failed"; return; }
  run_capture "$RPC_SCRIPT" --repo "$r_grd" --validate
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "java_grd validate failed"; return; }
  run_capture "$RPC_SCRIPT" --repo "$r_grd" --json
  python3 - "$LAST_STDOUT" <<'PY' || { fail_case "$tc" "java_grd mismatch: $LAST_STDOUT"; return; }
import json, sys
c = json.loads(sys.argv[1])["config"]
assert "java-gradle" in c["stack"] and c["tracker"] == {"type": "local"}
PY

  # Test Node pnpm
  run_capture "$INIT_SCRIPT" --repo "$r_node" --json
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "node_pnpm init failed"; return; }
  run_capture "$RPC_SCRIPT" --repo "$r_node" --validate
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "node_pnpm validate failed"; return; }
  run_capture "$RPC_SCRIPT" --repo "$r_node" --json
  python3 - "$LAST_STDOUT" <<'PY' || { fail_case "$tc" "node_pnpm mismatch: $LAST_STDOUT"; return; }
import json, sys
c = json.loads(sys.argv[1])["config"]
assert c["stack"] == ["node-pnpm"]
assert c["commands"]["build"] == "pnpm run build"
assert c["commands"]["test"] == "pnpm test"
assert c["commands"]["lint"] == "pnpm run lint"
PY

  # Test Go
  run_capture "$INIT_SCRIPT" --repo "$r_go" --json
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "go init failed"; return; }
  run_capture "$RPC_SCRIPT" --repo "$r_go" --validate
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "go validate failed"; return; }
  run_capture "$RPC_SCRIPT" --repo "$r_go" --json
  python3 - "$LAST_STDOUT" <<'PY' || { fail_case "$tc" "go mismatch: $LAST_STDOUT"; return; }
import json, sys
c = json.loads(sys.argv[1])["config"]
assert c["stack"] == ["go"] and c["commands"]["test"] == "go test ./..."
PY

  # Test Rust
  run_capture "$INIT_SCRIPT" --repo "$r_rust" --json
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "rust init failed"; return; }
  run_capture "$RPC_SCRIPT" --repo "$r_rust" --validate
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "rust validate failed"; return; }
  run_capture "$RPC_SCRIPT" --repo "$r_rust" --json
  python3 - "$LAST_STDOUT" <<'PY' || { fail_case "$tc" "rust mismatch: $LAST_STDOUT"; return; }
import json, sys
c = json.loads(sys.argv[1])["config"]
assert c["stack"] == ["rust-cargo"] and c["commands"]["test"] == "cargo test" and c["commands"]["lint"] == "cargo clippy"
PY

  pass_case "$tc" "Java/Node/Go/Rust probes, JSON format, --tracker, and --env-facts-path verified"
}

tc_012() {
  local tc="TC-012"
  local case_tmp="$TMP_ROOT/$tc"
  local r_mix="$case_tmp/mixed"
  local r_empty="$case_tmp/custom_empty"
  mkdir -p "$r_mix" "$r_empty"

  [[ -x "$INIT_SCRIPT" ]] || { fail_case "$tc" "missing executable $INIT_SCRIPT"; return; }

  printf '[project]\nname = "mix"\ndependencies = ["pytest"]\n' >"$r_mix/pyproject.toml"
  printf '{"name":"mix-ui","scripts":{"build":"vite build","test":"vitest run"}}\n' >"$r_mix/package.json"
  touch "$r_mix/pnpm-lock.yaml"

  run_capture "$INIT_SCRIPT" --repo "$r_mix" --json
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "(a) mixed init rc=$LAST_RC stderr=$LAST_STDERR"; return; }
  run_capture "$RPC_SCRIPT" --repo "$r_mix" --validate
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "(a) mixed validate failed"; return; }
  run_capture "$RPC_SCRIPT" --repo "$r_mix" --json
  python3 - "$LAST_STDOUT" "$r_mix/docs/env-facts.md" <<'PY' || { fail_case "$tc" "(a) mixed mismatch"; return; }
import json, sys
c = json.loads(sys.argv[1])["config"]
assert "python-pytest" in c["stack"] and "node-pnpm" in c["stack"], c["stack"]
imp = c["risk_paths"]["impact_i3"]
assert len(imp) == len(set(imp)), "risk_paths.impact_i3 contains duplicates"
ef_text = open(sys.argv[2], encoding="utf-8").read()
assert "pytest" in ef_text and "pnpm" in ef_text, "env-facts.md missing dual-stack commands"
PY

  run_capture "$INIT_SCRIPT" --repo "$r_empty" --json
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "(b) empty init rc=$LAST_RC stderr=$LAST_STDERR"; return; }
  run_capture "$RPC_SCRIPT" --repo "$r_empty" --validate
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "(b) empty validate failed"; return; }
  run_capture "$RPC_SCRIPT" --repo "$r_empty" --json
  python3 - "$LAST_STDOUT" <<'PY' || { fail_case "$tc" "(b) empty mismatch: $LAST_STDOUT"; return; }
import json, sys
c = json.loads(sys.argv[1])["config"]
assert c["stack"] == ["custom"] and c["coding_standards"] == []
PY

  pass_case "$tc" "mixed-stack deduped merge and custom fallback verified"
}

tc_013() {
  local tc="TC-013"
  local case_tmp="$TMP_ROOT/$tc"
  local r_py="$case_tmp/e2e_py"
  local r_java="$case_tmp/e2e_java"
  local r_node="$case_tmp/e2e_node"
  local r_mix="$case_tmp/e2e_mix"
  local r_cust="$case_tmp/e2e_cust"
  mkdir -p "$r_py" "$r_java" "$r_node" "$r_mix" "$r_cust"

  [[ -x "$INIT_SCRIPT" && -x "$RPC_SCRIPT" && -x "$REF_SCRIPT" && -x "$CEF_SCRIPT" ]] || {
    fail_case "$tc" "missing required script(s)"; return
  }

  touch "$r_py/uv.lock"
  printf '[project]\nname = "e2epy"\n' >"$r_py/pyproject.toml"
  printf '<project></project>\n' >"$r_java/pom.xml"
  printf '{"name":"e2enode","scripts":{"test":"vitest run"}}\n' >"$r_node/package.json"
  touch "$r_node/pnpm-lock.yaml"
  printf '[project]\nname = "e2emix"\ndependencies=["pytest"]\n' >"$r_mix/pyproject.toml"
  printf '{"name":"e2emix-ui","scripts":{"build":"vite build"}}\n' >"$r_mix/package.json"
  touch "$r_mix/pnpm-lock.yaml"

  for repo in "$r_py" "$r_java" "$r_node" "$r_mix" "$r_cust"; do
    run_capture "$INIT_SCRIPT" --repo "$repo" --json
    [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "step1 init $repo rc=$LAST_RC stderr=$LAST_STDERR"; return; }

    run_capture "$RPC_SCRIPT" --repo "$repo" --validate
    [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "step2 validate $repo rc=$LAST_RC stderr=$LAST_STDERR"; return; }

    run_capture "$REF_SCRIPT" --repo "$repo" --json
    [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "step3 resolve $repo rc=$LAST_RC stderr=$LAST_STDERR"; return; }
    python3 -c 'import json,sys; d=json.loads(sys.argv[1]); assert d["found"] is True and d["source"]=="config"' "$LAST_STDOUT" || {
      fail_case "$tc" "step3 source!=config for $repo: $LAST_STDOUT"; return
    }

    run_capture "$CEF_SCRIPT" --repo "$repo" --run-checks --json
    [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "step4 check-env-facts $repo rc=$LAST_RC stdout=$LAST_STDOUT stderr=$LAST_STDERR"; return; }
    python3 - "$LAST_STDOUT" "$repo" <<'PY' || { fail_case "$tc" "step4 FRESH assertion failed for $repo: $LAST_STDOUT"; return; }
import json, sys
d = json.loads(sys.argv[1])
s = d["summary"]
assert s["drift"] == 0, f"{sys.argv[2]} drift={s}"
assert s["blocked_unsafe"] == 0, f"{sys.argv[2]} blocked={s}"
assert s["stale"] == 0, f"{sys.argv[2]} stale={s}"
assert s["fresh"] >= 1, f"{sys.argv[2]} fresh={s}"
PY
  done

  pass_case "$tc" "5-stack E2E loop (init -> validate -> resolve -> check --run-checks) all FRESH"
}

tc_014() {
  local tc="TC-014"
  local f1="$CROSS_HARNESS_DIR/SKILL.md"
  local f2="$CROSS_HARNESS_DIR/references/standard-full-lifecycle.md"
  local f3="$CROSS_HARNESS_DIR/adapters/orca/README.md"

  if python3 - "$f1" "$f2" "$f3" <<'PY'
import sys
s1 = open(sys.argv[1], encoding="utf-8").read()
s2 = open(sys.argv[2], encoding="utf-8").read()
s3 = open(sys.argv[3], encoding="utf-8").read()

# Hardcoded java-dev removal checks
assert "Read `java-dev` when Java/Spring/MyBatis files are in scope" not in s1
assert "Read java-dev when Java/Spring/MyBatis files are in scope" not in s1
assert "coding_standards" in s1 and ".cross-harness.toml" in s1
assert "resolve-project-config.sh" in s1 and "init-project.sh" in s1
# Preserve Phase 1 & 2 keywords
assert "templates/" in s1 and "env-facts.md" in s1, "cross-harness/SKILL.md missing templates/env-facts.md"
for kw in ("defect-escape-report.sh", "resolve-env-facts.sh",
           "check-env-facts.sh", "emit-event.sh", "--emit-events", "render-metrics.sh", "records"):
    assert kw in s1, f"cross-harness/SKILL.md missing preserved keyword: {kw}"

# standard-full-lifecycle.md
assert "init-project.sh" in s2 and ".cross-harness.toml" in s2
assert "Model/Mapper" not in s2 and "Model/Schema" in s2
assert "commands.build" in s2
for kw in ("resolve-env-facts.sh", "check-env-facts.sh", "G9", "bug_escape_schema_version: 1",
           "--emit-events", "events.jsonl", "render-metrics.sh render-log"):
    assert kw in s2, f"standard-full-lifecycle.md missing preserved keyword: {kw}"

# cross-harness-orca/SKILL.md
assert "read `java-dev` when Java/Spring/MyBatis is in scope" not in s3
assert "read java-dev when Java/Spring/MyBatis is in scope" not in s3
assert "coding_standards" in s3 and "resolve-project-config.sh" in s3
for kw in ("resolve-env-facts.sh", "check-env-facts.sh", "render-metrics.sh", "render-log",
           "metrics", "--task-dir", "CROSS_HARNESS_TASK_DIR", "不再手工抄录"):
    assert kw in s3, f"cross-harness-orca/SKILL.md missing preserved keyword: {kw}"
assert "直接重新读取项目当前 `02document/环境事实清单.md`" not in s3
assert "直接重新读取项目当前 02document/环境事实清单.md" not in s3
PY
  then
    pass_case "$tc" "stack de-hardcoding and doc sync verified with Phase 1/2 compatibility"
  else
    fail_case "$tc" "doc sync / de-hardcoding assertion failed"
  fi
}

tc_015() {
  local tc="TC-015"
  local case_tmp="$TMP_ROOT/$tc"
  local low_py_bin="$case_tmp/low_py_bin"
  mkdir -p "$low_py_bin"

  if command -v orca >/dev/null 2>&1; then
    fail_case "$tc" "orca unexpectedly found in isolated PATH: $(command -v orca)"
    return
  fi

  # Verify header python3 >= 3.11 gate fails fast with exit 2 when python3 < 3.11
  for tool in bash env cat printf; do
    if tp="$(type -P "$tool" 2>/dev/null)"; then
      ln -sf "$tp" "$low_py_bin/$tool"
    fi
  done
  cat >"$low_py_bin/python3" <<'EOF'
#!/usr/bin/env bash
exit 1
EOF
  chmod +x "$low_py_bin/python3"
  run_capture env PATH="$low_py_bin" bash "$SCRIPT_DIR/test-phase3a.sh"
  [[ "$LAST_RC" -eq 2 && "$LAST_STDERR" == *"3.11"* ]] || {
    fail_case "$tc" "python3 >= 3.11 gate failed: rc=$LAST_RC stderr=$LAST_STDERR"; return
  }

  # Stage 1 & Stage 2 zero reverse dependency static scan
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
    if fn == "test-phase1.sh":
        assert "cross-harness-orca/scripts" not in text, f"{fn} references cross-harness-orca/scripts"
    else:
        assert "cross-harness-orca" not in text, f"{fn} references cross-harness-orca"
    code_lines = [ln for ln in text.splitlines() if not ln.lstrip().startswith("#")]
    code = "\n".join(code_lines)
    assert not re.search(r'(?:^|[\s;|&`(])orca\s+(?:orchestration|terminal|worktree|status)\b', code, re.M), (
        f"{fn} invokes orca CLI"
    )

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
    pass_case "$tc" "python3>=3.11 gate and zero Orca reverse dependency verified"
  else
    fail_case "$tc" "zero Orca reverse dependency scan failed"
  fi
}

tc_017() {
  local tc="TC-017"
  for forbidden in \
    "$CROSS_HARNESS_DIR/gates" \
    "$CROSS_HARNESS_DIR/trackers"
  do
    if [[ -e "$forbidden" ]]; then
      fail_case "$tc" "OUT-1/OUT-2 violation: forbidden path exists: $forbidden"
      return
    fi
  done
  pass_case "$tc" "OUT-1/OUT-2 Phase 3B/3C boundaries remain uncreated"
}

tc_018() {
  local tc="TC-018"
  for s in "$RPC_SCRIPT" "$REF_SCRIPT" "$INIT_SCRIPT"; do
    [[ -f "$s" ]] || { fail_case "$tc" "missing script $s"; return; }
  done
  if python3 - "$RPC_SCRIPT" "$REF_SCRIPT" "$INIT_SCRIPT" <<'PY'
import re, sys
for p in sys.argv[1:]:
    src = open(p, encoding="utf-8").read()
    for bad in ("PyYAML", "yaml.safe_load", "import yaml", "from yaml", "import tomli", "from tomli", "tomli."):
        assert bad not in src, f"{p} contains forbidden third-party token {bad}"
    assert not re.search(r'def\s+parse_yaml', src), f"{p} implements YAML parser"
PY
  then
    pass_case "$tc" "OUT-3 zero third-party deps and no YAML parser implementation verified"
  else
    fail_case "$tc" "OUT-3 check failed"
  fi
}

main() {
  local cases=(
    tc_001 tc_002 tc_003 tc_004 tc_005 tc_006 tc_007 tc_008
    tc_009 tc_010 tc_011 tc_012 tc_013 tc_014 tc_015 tc_017 tc_018
  )
  for fn in "${cases[@]}"; do
    "$fn"
  done
  printf '\nSUMMARY: %d passed, %d failed\n' "$PASSED" "$FAILURES"
  [[ "$FAILURES" -eq 0 ]]
}

main "$@"
