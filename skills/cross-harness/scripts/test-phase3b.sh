#!/usr/bin/env bash
# test-phase3b.sh — Zero-Orca-dependency regression suite for T050 Phase 3B
# Covers TC-001..TC-010, TC-012, TC-013 (12 cases).
set -euo pipefail

if ! command -v python3 >/dev/null 2>&1 || ! python3 -c 'import sys; sys.exit(0 if sys.version_info >= (3, 11) else 1)' 2>/dev/null; then
  printf 'ERROR: test-phase3b.sh requires python3 >= 3.11 (with stdlib tomllib) to execute Phase 3B TOML end-to-end tests\n' >&2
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
for tool in bash sh env cat chmod cp mkdir rm mv ln touch grep awk sed sort head tail tr wc mktemp dirname basename id cmp diff uname readlink date python3 git jq test printf find xargs shasum; do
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

GATES_SCRIPT="$SCRIPT_DIR/validate-gates.sh"
EMIT_SCRIPT="$SCRIPT_DIR/emit-event.sh"
RPC_SCRIPT="$SCRIPT_DIR/resolve-project-config.sh"
INIT_SCRIPT="$SCRIPT_DIR/init-project.sh"
GATES_DIR="$SCRIPT_DIR/gates"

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
}

init_git_repo() {
  local repo="$1"
  mkdir -p "$repo"
  git -C "$repo" init -q
  git -C "$repo" config user.email "test@example.com"
  git -C "$repo" config user.name "Test User"
  printf '# init\n' >"$repo/README.md"
  git -C "$repo" add README.md
  git -C "$repo" commit -q -m "init"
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
    printf 'task_id: T_P3B\n'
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

tc_001() {
  local tc="TC-001"
  local case_tmp="$TMP_ROOT/$tc"
  local repo="$case_tmp/repo"
  init_git_repo "$repo"

  local p
  for p in template-render url-contract ddl-crud secret-scan python-pytest; do
    [[ -x "$GATES_DIR/$p.sh" ]] || { fail_case "$tc" "missing executable plugin $GATES_DIR/$p.sh"; return; }
  done

  cat >"$repo/.cross-harness.toml" <<'EOF'
schema_version = 1
[gates]
plugins = ["secret-scan"]
EOF

  # (a) --list-gates without <task_dir>
  run_capture "$GATES_SCRIPT" --list-gates
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "(a) --list-gates rc=$LAST_RC err=$LAST_STDERR"; return; }
  if ! python3 - "$LAST_STDOUT" <<'PY'
import sys
out = sys.argv[1]
for g in ("G4", "G6", "G7", "G8", "G9"):
    assert g in out, f"missing core gate {g}"
for p in ("template-render", "url-contract", "ddl-crud", "secret-scan", "python-pytest"):
    assert p in out, f"missing plugin {p}"
PY
  then
    fail_case "$tc" "(a) --list-gates missing gates/plugins: $LAST_STDOUT"
    return
  fi

  # (b) --repo <tmp_repo> --list-gates shows active plugins per repo config
  run_capture "$GATES_SCRIPT" --repo "$repo" --list-gates
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "(b) --repo --list-gates rc=$LAST_RC err=$LAST_STDERR"; return; }
  if ! python3 - "$LAST_STDOUT" <<'PY'
import re, sys
out = sys.argv[1]
m = re.search(r'(?im)^active\s+plugins\s*:\s*(.+)$', out)
assert m, f"missing Active Plugins line:\n{out}"
active = [x.strip() for x in m.group(1).split(",") if x.strip()]
assert active == ["secret-scan"], f"expected ['secret-scan'], got {active}"
PY
  then
    fail_case "$tc" "(b) active plugin list mismatch: $LAST_STDOUT"
    return
  fi

  # (c) --help shows --plugins and --list-gates
  run_capture "$GATES_SCRIPT" --help
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "(c) --help rc=$LAST_RC"; return; }
  [[ "$LAST_STDOUT" == *"--plugins"* && "$LAST_STDOUT" == *"--list-gates"* ]] || {
    fail_case "$tc" "(c) --help missing --plugins or --list-gates: $LAST_STDOUT"; return
  }

  pass_case "$tc" "--list-gates, repo active list, and --help contract verified"
}

tc_002() {
  local tc="TC-002"
  local case_tmp="$TMP_ROOT/$tc"
  local task_dir="$case_tmp/task"
  build_g8_pass_task "$task_dir" "2" "" "STANDARD" "CLOSE" "none"

  local repo_a="$case_tmp/repo_a"
  local repo_b="$case_tmp/repo_b"
  local repo_c="$case_tmp/repo_c"
  local repo_d="$case_tmp/repo_d"
  local repo_e="$case_tmp/repo_e"
  init_git_repo "$repo_a"
  init_git_repo "$repo_b"
  init_git_repo "$repo_c"
  init_git_repo "$repo_d"
  init_git_repo "$repo_e"

  cat >"$repo_b/.cross-harness.toml" <<'EOF'
schema_version = 1
[gates]
plugins = []
EOF

  local base_c
  base_c="$(git -C "$repo_c" rev-parse HEAD)"
  cat >"$repo_c/.cross-harness.toml" <<'EOF'
schema_version = 1
[gates]
plugins = ["secret-scan"]
EOF
  mkdir -p "$repo_c/templates"
  printf '<html><body>hello</body></html>\n' >"$repo_c/templates/a.html"
  git -C "$repo_c" add .cross-harness.toml templates/a.html
  git -C "$repo_c" commit -q -m "add template"

  cat >"$repo_d/.cross-harness.toml" <<'EOF'
schema_version = 1
[gates]
plugins = ["none"]
EOF

  printf 'schema_version = [broken\n' >"$repo_e/.cross-harness.toml"

  # (1) no --repo and no --plugins -> legacy 3 plugins
  run_capture "$GATES_SCRIPT" "$task_dir"
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "(1) rc=$LAST_RC out=$LAST_STDOUT err=$LAST_STDERR"; return; }
  [[ "$LAST_STDOUT" == *"OK G1"* && "$LAST_STDOUT" == *"OK G2"* && "$LAST_STDOUT" == *"OK G5"* ]] || {
    fail_case "$tc" "(1) missing legacy 3 N/A output: $LAST_STDOUT"; return
  }

  # (2)-(a) & (2)-(b) -> legacy 3 plugins
  for r in "$repo_a" "$repo_b"; do
    run_capture "$GATES_SCRIPT" "$task_dir" --repo "$r"
    [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "(2ab) $r rc=$LAST_RC err=$LAST_STDERR"; return; }
    [[ "$LAST_STDOUT" == *"OK G1"* && "$LAST_STDOUT" == *"OK G2"* && "$LAST_STDOUT" == *"OK G5"* ]] || {
      fail_case "$tc" "(2ab) $r missing legacy 3 output: $LAST_STDOUT"; return
    }
  done

  # (2)-(c) -> only secret-scan (no G1 failure despite templates/a.html)
  run_capture "$GATES_SCRIPT" "$task_dir" --repo "$repo_c" --base "$base_c"
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "(2c) rc=$LAST_RC out=$LAST_STDOUT err=$LAST_STDERR"; return; }
  [[ "$LAST_STDOUT" == *"OK secret-scan"* && "$LAST_STDOUT" != *" G1 "* ]] || {
    fail_case "$tc" "(2c) unexpected output: $LAST_STDOUT"; return
  }

  # (2)-(d) -> ["none"] disables all plugins
  run_capture "$GATES_SCRIPT" "$task_dir" --repo "$repo_d"
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "(2d) rc=$LAST_RC err=$LAST_STDERR"; return; }
  [[ "$LAST_STDOUT" != *" G1 "* && "$LAST_STDOUT" != *" G2 "* && "$LAST_STDOUT" != *" G5 "* && "$LAST_STDOUT" != *"secret-scan"* ]] || {
    fail_case "$tc" "(2d) plugins not disabled: $LAST_STDOUT"; return
  }

  # (3) --plugins none and --plugins "" disable all plugins even with repo_c
  for opt in "none" ""; do
    run_capture "$GATES_SCRIPT" "$task_dir" --repo "$repo_c" --base "$base_c" --plugins "$opt"
    [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "(3) opt='$opt' rc=$LAST_RC err=$LAST_STDERR"; return; }
    [[ "$LAST_STDOUT" != *"secret-scan"* && "$LAST_STDOUT" != *" G1 "* ]] || {
      fail_case "$tc" "(3) opt='$opt' did not disable plugins: $LAST_STDOUT"; return
    }
  done

  # (4) --plugins secret-scan overrides repo_a default
  local base_a
  base_a="$(git -C "$repo_a" rev-parse HEAD)"
  run_capture "$GATES_SCRIPT" "$task_dir" --repo "$repo_a" --base "$base_a" --plugins secret-scan
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "(4) rc=$LAST_RC err=$LAST_STDERR"; return; }
  [[ "$LAST_STDOUT" == *"OK secret-scan"* && "$LAST_STDOUT" != *" G1 "* ]] || {
    fail_case "$tc" "(4) override failed: $LAST_STDOUT"; return
  }

  # (2)-(e) broken TOML -> exit 2 fail-closed (also with --plugins override)
  run_capture "$GATES_SCRIPT" "$task_dir" --repo "$repo_e"
  [[ "$LAST_RC" -eq 2 ]] || { fail_case "$tc" "(2e) expected exit 2, got $LAST_RC"; return; }
  run_capture "$GATES_SCRIPT" "$task_dir" --repo "$repo_e" --plugins secret-scan
  [[ "$LAST_RC" -eq 2 ]] || { fail_case "$tc" "(2e+override) expected exit 2, got $LAST_RC"; return; }

  pass_case "$tc" "plugin resolution priority, legacy fallback, none disable, and broken config exit 2 verified"
}

tc_003() {
  local tc="TC-003"
  local case_tmp="$TMP_ROOT/$tc"
  local task_dir="$case_tmp/task"
  build_g8_pass_task "$task_dir" "2" "" "STANDARD" "CLOSE" "none"

  # (a) Illegal plugin names
  local bad_name
  for bad_name in "../evil" "a/b" "bad name" "bad;id" "secret-scan," ",secret-scan" "a,,b" "none,secret-scan"; do
    run_capture "$GATES_SCRIPT" "$task_dir" --plugins "$bad_name"
    [[ "$LAST_RC" -eq 5 && "$LAST_STDOUT" == *"FAIL PLUGIN"* ]] || {
      fail_case "$tc" "(a) '$bad_name' expected exit 5 + FAIL PLUGIN, got rc=$LAST_RC out=$LAST_STDOUT err=$LAST_STDERR"; return
    }
  done

  # (b) Unknown plugin
  run_capture "$GATES_SCRIPT" "$task_dir" --plugins no-such-gate
  [[ "$LAST_RC" -eq 5 && "$LAST_STDOUT" == *"FAIL PLUGIN no-such-gate"* ]] || {
    fail_case "$tc" "(b) expected exit 5 + FAIL PLUGIN no-such-gate, got rc=$LAST_RC out=$LAST_STDOUT"; return
  }

  # Isolated copy of scripts/ for (c)(d)(e) so repo files remain untouched
  local iso_scripts="$case_tmp/iso_scripts"
  mkdir -p "$iso_scripts/gates"
  cp "$GATES_SCRIPT" "$RPC_SCRIPT" "$EMIT_SCRIPT" "$SCRIPT_DIR/defect-escape-report.sh" "$iso_scripts/"
  cp "$GATES_DIR"/*.sh "$iso_scripts/gates/" 2>/dev/null || true
  chmod 0755 "$iso_scripts/"*.sh "$iso_scripts/gates/"*.sh 2>/dev/null || true

  # (c) Non-executable file & directory inside gates/
  printf '#!/usr/bin/env bash\nexit 0\n' >"$iso_scripts/gates/nonexec.sh"
  chmod 0644 "$iso_scripts/gates/nonexec.sh"
  mkdir -p "$iso_scripts/gates/dirgate.sh"
  for gname in nonexec dirgate; do
    run_capture "$iso_scripts/validate-gates.sh" "$task_dir" --plugins "$gname"
    [[ "$LAST_RC" -eq 5 && "$LAST_STDOUT" == *"FAIL PLUGIN $gname"* ]] || {
      fail_case "$tc" "(c) '$gname' expected exit 5 + FAIL PLUGIN, got rc=$LAST_RC out=$LAST_STDOUT"; return
    }
  done

  # (d) Symlink escape outside gates/
  local marker="$case_tmp/sentinel_executed"
  local outside="$case_tmp/outside.sh"
  cat >"$outside" <<EOF
#!/usr/bin/env bash
touch "$marker"
echo "OK outside outside: ran"
exit 0
EOF
  chmod 0755 "$outside"
  ln -s "$outside" "$iso_scripts/gates/evil-link.sh"

  run_capture "$iso_scripts/validate-gates.sh" "$task_dir" --plugins evil-link
  [[ "$LAST_RC" -eq 5 && "$LAST_STDOUT" == *"FAIL PLUGIN evil-link"* && ! -e "$marker" ]] || {
    fail_case "$tc" "(d) symlink escape failed: rc=$LAST_RC marker_exists=$([[ -e "$marker" ]] && echo 1 || echo 0) out=$LAST_STDOUT"; return
  }

  # (e) Crashing plugin exit 2 -> fail-closed exit 5
  cat >"$iso_scripts/gates/crash-gate.sh" <<'EOF'
#!/usr/bin/env bash
exit 2
EOF
  chmod 0755 "$iso_scripts/gates/crash-gate.sh"
  run_capture "$iso_scripts/validate-gates.sh" "$task_dir" --plugins crash-gate
  [[ "$LAST_RC" -eq 5 && "$LAST_STDOUT" == *"FAIL PLUGIN crash-gate"* ]] || {
    fail_case "$tc" "(e) crash-gate expected exit 5, got rc=$LAST_RC out=$LAST_STDOUT"; return
  }

  pass_case "$tc" "fail-closed security guards (name, missing, nonexec, symlink escape, crash) verified"
}

tc_004() {
  local tc="TC-004"
  local case_tmp="$TMP_ROOT/$tc"

  # (a) G1 template-render
  local repo_g1="$case_tmp/repo_g1"
  init_git_repo "$repo_g1"
  local base_g1
  base_g1="$(git -C "$repo_g1" rev-parse HEAD)"
  mkdir -p "$repo_g1/templates"
  printf '<div>order</div>\n' >"$repo_g1/templates/order.html"
  git -C "$repo_g1" add templates/order.html
  git -C "$repo_g1" commit -q -m "add template"

  local task_g1="$case_tmp/task_g1"
  build_g8_pass_task "$task_g1" "2" "" "STANDARD" "CLOSE" "none"
  run_capture "$GATES_SCRIPT" "$task_g1" --repo "$repo_g1" --base "$base_g1"
  [[ "$LAST_RC" -eq 5 && "$LAST_STDOUT" == *"FAIL G1"* ]] || { fail_case "$tc" "(a1) expected FAIL G1 rc=5, got rc=$LAST_RC out=$LAST_STDOUT"; return; }

  printf -- '- RenderTest 通过\n' >>"$task_g1/06-过程记录.md"
  run_capture "$GATES_SCRIPT" "$task_g1" --repo "$repo_g1" --base "$base_g1"
  [[ "$LAST_RC" -eq 0 && "$LAST_STDOUT" == *"OK G1"* ]] || { fail_case "$tc" "(a2) expected OK G1 rc=0, got rc=$LAST_RC out=$LAST_STDOUT"; return; }

  build_g8_pass_task "$task_g1" "2" "" "STANDARD" "CLOSE" "none"
  mkdir -p "$task_g1/evidence"
  printf '{"template_render":{"status":"pass","command":"mvn test","exit_code":0}}\n' >"$task_g1/evidence/gates.json"
  run_capture "$GATES_SCRIPT" "$task_g1" --repo "$repo_g1" --base "$base_g1"
  [[ "$LAST_RC" -eq 0 && "$LAST_STDOUT" == *"OK G1"* ]] || { fail_case "$tc" "(a3) expected OK G1 via json, got rc=$LAST_RC out=$LAST_STDOUT"; return; }

  printf '{"template_render":{"status":"pass","command":"mvn test","exit_code":1}}\n' >"$task_g1/evidence/gates.json"
  run_capture "$GATES_SCRIPT" "$task_g1" --repo "$repo_g1" --base "$base_g1"
  [[ "$LAST_RC" -eq 5 && "$LAST_STDOUT" == *"FAIL G1"* ]] || { fail_case "$tc" "(a4) expected FAIL G1 on exit_code=1, got rc=$LAST_RC out=$LAST_STDOUT"; return; }

  # (b) G2 url-contract
  local repo_g2="$case_tmp/repo_g2"
  init_git_repo "$repo_g2"
  local base_g2
  base_g2="$(git -C "$repo_g2" rev-parse HEAD)"
  mkdir -p "$repo_g2/components" "$repo_g2/app/routers"
  printf '<template></template>\n' >"$repo_g2/components/App.vue"
  printf 'def get_items(): return []\n' >"$repo_g2/app/routers/api.py"
  git -C "$repo_g2" add components/App.vue app/routers/api.py
  git -C "$repo_g2" commit -q -m "add vue + router"

  local task_g2="$case_tmp/task_g2"
  build_g8_pass_task "$task_g2" "2" "" "STANDARD" "CLOSE" "none"
  run_capture "$GATES_SCRIPT" "$task_g2" --repo "$repo_g2" --base "$base_g2"
  [[ "$LAST_RC" -eq 0 && "$LAST_STDOUT" == *"WARN G2"* && "$LAST_STDOUT" == *"PASS(with WARN:"* ]] || {
    fail_case "$tc" "(b1) expected WARN G2 rc=0, got rc=$LAST_RC out=$LAST_STDOUT"; return
  }

  printf -- '- 契约测试：前端 URL 与后端 router 已核对\n' >>"$task_g2/06-过程记录.md"
  run_capture "$GATES_SCRIPT" "$task_g2" --repo "$repo_g2" --base "$base_g2"
  [[ "$LAST_RC" -eq 0 && "$LAST_STDOUT" == *"OK G2"* && "$LAST_STDOUT" != *"WARN G2"* ]] || {
    fail_case "$tc" "(b2) expected OK G2 rc=0, got rc=$LAST_RC out=$LAST_STDOUT"; return
  }

  # (c) G5 ddl-crud
  local repo_g5="$case_tmp/repo_g5"
  init_git_repo "$repo_g5"
  local base_g5
  base_g5="$(git -C "$repo_g5" rev-parse HEAD)"
  mkdir -p "$repo_g5/ddl"
  printf 'CREATE TABLE t_x (id INT);\n' >"$repo_g5/ddl/001.sql"
  git -C "$repo_g5" add ddl/001.sql
  git -C "$repo_g5" commit -q -m "add sql"

  local task_g5="$case_tmp/task_g5"
  build_g8_pass_task "$task_g5" "2" "" "STANDARD" "CLOSE" "none"
  run_capture "$GATES_SCRIPT" "$task_g5" --repo "$repo_g5" --base "$base_g5"
  [[ "$LAST_RC" -eq 5 && "$LAST_STDOUT" == *"FAIL G5"* ]] || { fail_case "$tc" "(c1) expected FAIL G5 rc=5, got rc=$LAST_RC out=$LAST_STDOUT"; return; }

  printf -- '- 联合冒烟：真实 CRUD insert 全路径通过\n' >>"$task_g5/06-过程记录.md"
  run_capture "$GATES_SCRIPT" "$task_g5" --repo "$repo_g5" --base "$base_g5"
  [[ "$LAST_RC" -eq 0 && "$LAST_STDOUT" == *"OK G5"* ]] || { fail_case "$tc" "(c2) expected OK G5 rc=0, got rc=$LAST_RC out=$LAST_STDOUT"; return; }

  build_g8_pass_task "$task_g5" "2" "" "STANDARD" "CLOSE" "none"
  mkdir -p "$task_g5/evidence"
  printf '{"ddl_crud_smoke":{"status":"pass","command":"pytest tests/test_ddl.py","exit_code":0}}\n' >"$task_g5/evidence/gates.json"
  run_capture "$GATES_SCRIPT" "$task_g5" --repo "$repo_g5" --base "$base_g5"
  [[ "$LAST_RC" -eq 0 && "$LAST_STDOUT" == *"OK G5"* ]] || { fail_case "$tc" "(c3) expected OK G5 via json, got rc=$LAST_RC out=$LAST_STDOUT"; return; }

  printf '{"ddl_crud_smoke":{"status":"fail","command":"pytest tests/test_ddl.py","exit_code":1}}\n' >"$task_g5/evidence/gates.json"
  run_capture "$GATES_SCRIPT" "$task_g5" --repo "$repo_g5" --base "$base_g5"
  [[ "$LAST_RC" -eq 5 && "$LAST_STDOUT" == *"FAIL G5"* ]] || { fail_case "$tc" "(c4) expected FAIL G5 via json fail, got rc=$LAST_RC out=$LAST_STDOUT"; return; }

  # (d) N/A exact messages when none of G1/G2/G5 triggered
  local repo_na="$case_tmp/repo_na"
  init_git_repo "$repo_na"
  local base_na
  base_na="$(git -C "$repo_na" rev-parse HEAD)"
  printf 'update readme\n' >>"$repo_na/README.md"
  git -C "$repo_na" add README.md
  git -C "$repo_na" commit -q -m "update readme"
  local task_na="$case_tmp/task_na"
  build_g8_pass_task "$task_na" "2" "" "STANDARD" "CLOSE" "none"
  run_capture "$GATES_SCRIPT" "$task_na" --repo "$repo_na" --base "$base_na"
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "(d) expected rc=0, got $LAST_RC"; return; }
  [[ "$LAST_STDOUT" == *"OK G1 模板渲染测试: N/A（diff 未触及 templates/**）"* \
     && "$LAST_STDOUT" == *"OK G2 URL 契约测试: N/A（diff 未同时触及页面与 controller）"* \
     && "$LAST_STDOUT" == *"OK G5 DDL 联合冒烟: N/A（无 DDL）"* ]] || {
    fail_case "$tc" "(d) exact N/A wording mismatch: $LAST_STDOUT"; return
  }

  # (e) spy-args parameter passthrough + strict_diff=1 vs 0 boundary
  local iso_scripts="$case_tmp/iso_scripts"
  mkdir -p "$iso_scripts/gates"
  cp "$GATES_SCRIPT" "$RPC_SCRIPT" "$EMIT_SCRIPT" "$SCRIPT_DIR/defect-escape-report.sh" "$iso_scripts/"
  cp "$GATES_DIR"/*.sh "$iso_scripts/gates/" 2>/dev/null || true
  chmod 0755 "$iso_scripts/"*.sh "$iso_scripts/gates/"*.sh 2>/dev/null || true

  local spy_out="$case_tmp/spy.args"
  cat >"$iso_scripts/gates/spy-args.sh" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$@" > "$spy_out"
echo "OK spy-args spy: ok"
exit 0
EOF
  chmod 0755 "$iso_scripts/gates/spy-args.sh"

  local task_spy="$case_tmp/task_spy"
  build_g8_pass_task "$task_spy" "2" "1" "STANDARD" "CLOSE" "none"
  mkdir -p "$task_spy/evidence"
  printf '{"merged_smoke":{"status":"na"}}\n' >"$task_spy/evidence/gates.json"

  # strict-diff=1, strict-escape=1
  run_capture "$iso_scripts/validate-gates.sh" "$task_spy" --repo "$repo_g1" --base "$base_g1" --strict-escape --plugins spy-args
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "(e1) spy rc=$LAST_RC out=$LAST_STDOUT err=$LAST_STDERR"; return; }
  if ! python3 - "$spy_out" "$task_spy" "$repo_g1" "$base_g1" "$task_spy/evidence/gates.json" <<'PY'
import sys
args = open(sys.argv[1], encoding="utf-8").read().splitlines()
kv = {args[i]: args[i + 1] for i in range(0, len(args), 2)}
assert kv["--task-dir"] == sys.argv[2]
assert kv["--repo"] == sys.argv[3]
assert kv["--base"] == sys.argv[4]
assert kv["--strict-diff"] == "1", kv
assert kv["--strict-escape"] == "1", kv
assert kv["--tier"] == "STANDARD", kv
assert kv["--stage"] == "CLOSE", kv
assert kv["--gates-manifest"] == sys.argv[5], kv
PY
  then
    fail_case "$tc" "(e1) spy-args mismatch"
    return
  fi

  # strict-diff=0, strict-escape=0
  run_capture "$iso_scripts/validate-gates.sh" "$task_spy" --plugins spy-args
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "(e2) spy rc=$LAST_RC"; return; }
  if ! python3 - "$spy_out" <<'PY'
import sys
args = open(sys.argv[1], encoding="utf-8").read().splitlines()
kv = {args[i]: args[i + 1] for i in range(0, len(args), 2)}
assert kv["--strict-diff"] == "0", kv
assert kv["--strict-escape"] == "0", kv
assert kv["--repo"] == ""
assert kv["--base"] == ""
PY
  then
    fail_case "$tc" "(e2) spy-args strict-diff=0 mismatch"
    return
  fi

  # strict_diff=1 docs/preview.html -> G1 N/A; strict_diff=0 docs/preview.html -> G1 FAIL
  local repo_doc_html="$case_tmp/repo_doc_html"
  init_git_repo "$repo_doc_html"
  local base_doc_html
  base_doc_html="$(git -C "$repo_doc_html" rev-parse HEAD)"
  mkdir -p "$repo_doc_html/docs"
  printf '<html>doc</html>\n' >"$repo_doc_html/docs/preview.html"
  git -C "$repo_doc_html" add docs/preview.html
  git -C "$repo_doc_html" commit -q -m "add docs html"

  local task_doc_html="$case_tmp/task_doc_html"
  build_g8_pass_task "$task_doc_html" "2" "" "STANDARD" "CLOSE" "none"
  printf -- '- 产物：docs/preview.html\n' >>"$task_doc_html/06-过程记录.md"

  run_capture "$GATES_SCRIPT" "$task_doc_html" --repo "$repo_doc_html" --base "$base_doc_html"
  [[ "$LAST_RC" -eq 0 && "$LAST_STDOUT" == *"OK G1 模板渲染测试: N/A"* ]] || {
    fail_case "$tc" "(e3) strict_diff=1 docs/preview.html expected G1 N/A, got rc=$LAST_RC out=$LAST_STDOUT"; return
  }

  run_capture "$GATES_SCRIPT" "$task_doc_html"
  [[ "$LAST_RC" -eq 5 && "$LAST_STDOUT" == *"FAIL G1"* ]] || {
    fail_case "$tc" "(e4) strict_diff=0 docs/preview.html expected FAIL G1, got rc=$LAST_RC out=$LAST_STDOUT"; return
  }

  pass_case "$tc" "legacy 3 plugins equivalence, N/A wording, spy-args contract, and strict_diff boundary verified"
}

tc_005() {
  local tc="TC-005"
  local case_tmp="$TMP_ROOT/$tc"
  local task_dir="$case_tmp/task"
  build_g8_pass_task "$task_dir" "2" "" "STANDARD" "CLOSE" "none"

  # (a1) no --repo/--base -> N/A
  run_capture "$GATES_SCRIPT" "$task_dir" --plugins secret-scan
  [[ "$LAST_RC" -eq 0 && "$LAST_STDOUT" == *"OK secret-scan"* && "$LAST_STDOUT" == *"N/A"* ]] || {
    fail_case "$tc" "(a1) expected OK secret-scan N/A, got rc=$LAST_RC out=$LAST_STDOUT"; return
  }

  # (a2) empty added lines (only deleted lines) -> N/A
  local repo_del="$case_tmp/repo_del"
  init_git_repo "$repo_del"
  printf 'old_secret = "%s%s"\n' 'AKIA' 'IOSFODNN7EXAMPLE' >"$repo_del/old.py"
  git -C "$repo_del" add old.py
  git -C "$repo_del" commit -q -m "add old"
  local base_del
  base_del="$(git -C "$repo_del" rev-parse HEAD)"
  printf '' >"$repo_del/old.py"
  git -C "$repo_del" add old.py
  git -C "$repo_del" commit -q -m "delete line"
  run_capture "$GATES_SCRIPT" "$task_dir" --repo "$repo_del" --base "$base_del" --plugins secret-scan
  [[ "$LAST_RC" -eq 0 && "$LAST_STDOUT" == *"OK secret-scan"* && "$LAST_STDOUT" == *"N/A"* ]] || {
    fail_case "$tc" "(a2) deleted-only diff expected N/A, got rc=$LAST_RC out=$LAST_STDOUT"; return
  }

  # (b) safe code + ignore comment + env/placeholder exemptions + deleted secret + binary file
  local repo_ok="$case_tmp/repo_ok"
  init_git_repo "$repo_ok"
  local old_ghp
  old_ghp="ghp_OldDeletedToken1234567890abcd"
  printf 'OLD_TOKEN = "%s"\n' "$old_ghp" >"$repo_ok/legacy.py"
  git -C "$repo_ok" add legacy.py
  git -C "$repo_ok" commit -q -m "base with old secret"
  local base_ok
  base_ok="$(git -C "$repo_ok" rev-parse HEAD)"

  cat >"$repo_ok/.cross-harness.toml" <<'EOF'
schema_version = 1
[gates]
plugins = ["secret-scan"]
EOF
  python3 - "$repo_ok" <<'PY'
import os, sys
repo = sys.argv[1]
with open(os.path.join(repo, "legacy.py"), "w", encoding="utf-8") as fh:
    fh.write("# removed old token\n")
tok_ignored = "ghp_" + "IgnoredValidLookingPat987654321"
with open(os.path.join(repo, "app.py"), "w", encoding="utf-8") as fh:
    fh.write(
        'SAFE_VAL = "hello world"\n'
        f'TEST_PAT = "{tok_ignored}"  # secret-scan: ignore\n'
        'api_key = "${API_KEY}"\n'
        'api_key = "example_placeholder_value_1234"\n'
    )
with open(os.path.join(repo, "blob.bin"), "wb") as fh:
    fh.write(b"\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR" + b"ghp_BinaryBlobShouldSkip1234567890\x00")
PY
  git -C "$repo_ok" add .cross-harness.toml legacy.py app.py blob.bin
  git -C "$repo_ok" commit -q -m "exemptions and deletions"

  run_capture "$GATES_SCRIPT" "$task_dir" --repo "$repo_ok" --base "$base_ok"
  [[ "$LAST_RC" -eq 0 && "$LAST_STDOUT" == *"OK secret-scan"* ]] || {
    fail_case "$tc" "(b) exemptions expected exit 0, got rc=$LAST_RC out=$LAST_STDOUT err=$LAST_STDERR"; return
  }

  # (c) 4 leak categories: private-key, github-pat, aws-access-key, high-entropy hardcoded-secret-assign
  local sec1 sec2 sec3 sec4
  sec1="-----BEGIN ""PRIVATE KEY-----"
  sec2="ghp_""A1B2C3D4E5F6G7H8I9J0K1L2M3N4"
  sec3="AKIA""9Z8Y7X6W5V4U3T2S"
  sec4="Ab3Cd5Ef7Gh9Jk2Mn4Pq6Rs8Tv0Wx1Yz"

  local idx=0
  for spec in \
    "private-key|key.pem|${sec1}" \
    "github-pat|pat.py|TOKEN = \"${sec2}\"" \
    "aws-access-key|aws.py|AWS_KEY = \"${sec3}\"" \
    "hardcoded-secret-assign|cfg.py|api_key = \"${sec4}\""; do
    idx=$((idx + 1))
    local rule fname line plain
    IFS='|' read -r rule fname line <<<"$spec"
    case "$idx" in
      1) plain="$sec1" ;;
      2) plain="$sec2" ;;
      3) plain="$sec3" ;;
      4) plain="$sec4" ;;
    esac

    local r_leak="$case_tmp/repo_leak_${idx}"
    init_git_repo "$r_leak"
    local b_leak
    b_leak="$(git -C "$r_leak" rev-parse HEAD)"
    printf '# safe header\n%s\n' "$line" >"$r_leak/$fname"
    git -C "$r_leak" add "$fname"
    git -C "$r_leak" commit -q -m "leak $rule"

    run_capture "$GATES_SCRIPT" "$task_dir" --repo "$r_leak" --base "$b_leak" --plugins secret-scan
    [[ "$LAST_RC" -eq 5 && "$LAST_STDOUT" == *"FAIL secret-scan"* && "$LAST_STDOUT" == *"$fname:2"* && "$LAST_STDOUT" == *"rule=$rule"* ]] || {
      fail_case "$tc" "(c$idx) $rule expected exit 5 + $fname:2 + rule=$rule, got rc=$LAST_RC out=$LAST_STDOUT err=$LAST_STDERR"; return
    }
    if [[ "$LAST_STDOUT" == *"$plain"* || "$LAST_STDERR" == *"$plain"* ]]; then
      fail_case "$tc" "(c$idx) $rule echoed plaintext secret!"
      return
    fi
  done

  pass_case "$tc" "secret-scan N/A, exemptions, binary/delete skip, 4 leak classes, and zero plaintext echo verified"
}

tc_006() {
  local tc="TC-006"
  local case_tmp="$TMP_ROOT/$tc"
  local task_dir="$case_tmp/task"
  build_g8_pass_task "$task_dir" "2" "" "STANDARD" "CLOSE" "none"

  # (a) no --repo/--base -> N/A
  run_capture "$GATES_SCRIPT" "$task_dir" --plugins python-pytest
  [[ "$LAST_RC" -eq 0 && "$LAST_STDOUT" == *"OK python-pytest"* && "$LAST_STDOUT" == *"N/A"* ]] || {
    fail_case "$tc" "(a) expected N/A exit 0, got rc=$LAST_RC out=$LAST_STDOUT"; return
  }

  # (b) diff only touches README.md -> N/A
  local repo_doc="$case_tmp/repo_doc"
  init_git_repo "$repo_doc"
  local base_doc
  base_doc="$(git -C "$repo_doc" rev-parse HEAD)"
  printf 'more docs\n' >>"$repo_doc/README.md"
  git -C "$repo_doc" add README.md
  git -C "$repo_doc" commit -q -m "doc only"
  run_capture "$GATES_SCRIPT" "$task_dir" --repo "$repo_doc" --base "$base_doc" --plugins python-pytest
  [[ "$LAST_RC" -eq 0 && "$LAST_STDOUT" == *"OK python-pytest"* && "$LAST_STDOUT" == *"N/A"* ]] || {
    fail_case "$tc" "(b) expected N/A exit 0, got rc=$LAST_RC out=$LAST_STDOUT"; return
  }

  # Repo touching app/calc.py
  local repo_py="$case_tmp/repo_py"
  init_git_repo "$repo_py"
  local base_py
  base_py="$(git -C "$repo_py" rev-parse HEAD)"
  mkdir -p "$repo_py/app"
  printf 'def add(a, b): return a + b\n' >"$repo_py/app/calc.py"
  git -C "$repo_py" add app/calc.py
  git -C "$repo_py" commit -q -m "add calc.py"

  # (c) negative cases
  local neg_idx=0
  for neg_body in \
    $'自测通过\n' \
    $'```text\n$ pytest -q\n1 failed, 2 passed in 0.12s\n```\n' \
    $'```text\n$ pytest -q\n0 passed in 0.01s\n```\n' \
    $'Ran 5 tests in 0.01s\n\nOK\n' \
    $'3 passed in 0.12s\n'; do
    neg_idx=$((neg_idx + 1))
    build_g8_pass_task "$task_dir" "2" "" "STANDARD" "CLOSE" "none"
    printf '%s\n' "$neg_body" >>"$task_dir/06-过程记录.md"
    run_capture "$GATES_SCRIPT" "$task_dir" --repo "$repo_py" --base "$base_py" --plugins python-pytest
    [[ "$LAST_RC" -eq 5 && "$LAST_STDOUT" == *"FAIL python-pytest"* ]] || {
      fail_case "$tc" "(c$neg_idx) expected FAIL python-pytest exit 5, got rc=$LAST_RC out=$LAST_STDOUT"; return
    }
  done

  # (d1) pytest -q + 3 passed
  build_g8_pass_task "$task_dir" "2" "" "STANDARD" "CLOSE" "none"
  cat >>"$task_dir/06-过程记录.md" <<'EOF'
```text
$ pytest -q
3 passed in 0.12s
```
EOF
  run_capture "$GATES_SCRIPT" "$task_dir" --repo "$repo_py" --base "$base_py" --plugins python-pytest
  [[ "$LAST_RC" -eq 0 && "$LAST_STDOUT" == *"OK python-pytest"* ]] || {
    fail_case "$tc" "(d1) pytest evidence expected exit 0, got rc=$LAST_RC out=$LAST_STDOUT"; return
  }

  # (d2) python3 -m unittest + Ran 2 tests in 0.01s + OK
  build_g8_pass_task "$task_dir" "2" "" "STANDARD" "CLOSE" "none"
  cat >>"$task_dir/06-过程记录.md" <<'EOF'
```text
$ python3 -m unittest discover -s tests
Ran 2 tests in 0.01s

OK
```
EOF
  run_capture "$GATES_SCRIPT" "$task_dir" --repo "$repo_py" --base "$base_py" --plugins python-pytest
  [[ "$LAST_RC" -eq 0 && "$LAST_STDOUT" == *"OK python-pytest"* ]] || {
    fail_case "$tc" "(d2) unittest evidence expected exit 0, got rc=$LAST_RC out=$LAST_STDOUT"; return
  }

  # (d3) gates.json.python_pytest pass
  build_g8_pass_task "$task_dir" "2" "" "STANDARD" "CLOSE" "none"
  mkdir -p "$task_dir/evidence"
  printf '{"python_pytest":{"status":"pass","command":"pytest -q","exit_code":0}}\n' >"$task_dir/evidence/gates.json"
  run_capture "$GATES_SCRIPT" "$task_dir" --repo "$repo_py" --base "$base_py" --plugins python-pytest
  [[ "$LAST_RC" -eq 0 && "$LAST_STDOUT" == *"OK python-pytest"* ]] || {
    fail_case "$tc" "(d3) gates.json expected exit 0, got rc=$LAST_RC out=$LAST_STDOUT"; return
  }

  pass_case "$tc" "python-pytest N/A, anti-forgery rejections, and pytest/unittest/gates.json pass verified"
}

tc_007() {
  local tc="TC-007"
  local case_tmp="$TMP_ROOT/$tc"
  local repo="$case_tmp/repo"
  init_git_repo "$repo"
  local base_sha
  base_sha="$(git -C "$repo" rev-parse HEAD)"

  cat >"$repo/.cross-harness.toml" <<'EOF'
schema_version = 1
[gates]
plugins = ["secret-scan", "python-pytest"]
EOF
  mkdir -p "$repo/app"
  printf 'def f(): return 1\n' >"$repo/app/mod.py"
  git -C "$repo" add .cross-harness.toml app/mod.py
  git -C "$repo" commit -q -m "add python module"

  # (a1) PASS with --emit-events
  local task_pass="$case_tmp/task_pass"
  build_g8_pass_task "$task_pass" "2" "" "STANDARD" "CLOSE" "none"
  cat >>"$task_pass/06-过程记录.md" <<'EOF'
```text
$ pytest -q
2 passed in 0.05s
```
EOF
  run_capture "$GATES_SCRIPT" "$task_pass" --repo "$repo" --base "$base_sha" --emit-events
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "(a1) expected exit 0, got rc=$LAST_RC out=$LAST_STDOUT err=$LAST_STDERR"; return; }

  # (a2) FAIL with --emit-events (missing python-pytest evidence)
  local task_fail="$case_tmp/task_fail"
  build_g8_pass_task "$task_fail" "2" "" "STANDARD" "CLOSE" "none"
  run_capture "$GATES_SCRIPT" "$task_fail" --repo "$repo" --base "$base_sha" --emit-events
  [[ "$LAST_RC" -eq 5 ]] || { fail_case "$tc" "(a2) expected exit 5, got rc=$LAST_RC out=$LAST_STDOUT"; return; }

  if ! python3 - "$task_pass/evidence/events.jsonl" "$task_fail/evidence/events.jsonl" <<'PY'
import json, sys
rp = json.loads(open(sys.argv[1], encoding="utf-8").read().splitlines()[0])
assert rp["event"] == "gate_checked"
assert rp["overall"] == "pass" and rp["exit_code"] == 0
assert set(rp["gates"].keys()) == {"G1", "G2", "G4", "G5", "G6", "G7", "G8", "G9"}
assert rp["plugins"] == {"secret-scan": "ok", "python-pytest": "ok"}, rp["plugins"]

rf = json.loads(open(sys.argv[2], encoding="utf-8").read().splitlines()[0])
assert rf["overall"] == "fail" and rf["exit_code"] == 5
assert rf["plugins"] == {"secret-scan": "ok", "python-pytest": "fail"}, rf["plugins"]
PY
  then
    fail_case "$tc" "(a) events.jsonl plugins assertion failed"
    return
  fi

  # (b) worker_created redaction unchanged
  local task_sec="$case_tmp/task_sec"
  mkdir -p "$task_sec"
  run_capture "$EMIT_SCRIPT" --task-dir "$task_sec" --event worker_created --payload-json '{"secret":"raw","api_key":"k"}'
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "(b) emit-event failed rc=$LAST_RC err=$LAST_STDERR"; return; }

  # (c) gate_checked non-enum secret injection in plugins MUST still be redacted
  local inj_json='{"plugins":{"secret-scan":"ghp_A1B2C3D4E5F6G7H8I9J0K1L2","custom-plugin":"ghp_A1B2C3D4E5F6G7H8I9J0K1L2"}}'
  run_capture "$EMIT_SCRIPT" --task-dir "$task_sec" --event gate_checked --overall fail --exit-code 5 --payload-json "$inj_json"
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "(c) emit-event failed rc=$LAST_RC err=$LAST_STDERR"; return; }

  if ! python3 - "$task_sec/evidence/events.jsonl" <<'PY'
import json, sys
lines = open(sys.argv[1], encoding="utf-8").read().splitlines()
assert len(lines) == 2
r1 = json.loads(lines[0])
assert r1["secret"] == "[REDACTED]" and r1["api_key"] == "[REDACTED]"
r2 = json.loads(lines[1])
assert "ghp_" not in json.dumps(r2)
assert r2["plugins"]["secret-scan"] == "[REDACTED]", r2["plugins"]
assert r2["plugins"]["custom-plugin"] == "[REDACTED]", r2["plugins"]
PY
  then
    fail_case "$tc" "(bc) redaction assertion failed"
    return
  fi

  pass_case "$tc" "--emit-events plugins state preservation & strict redaction verified"
}

tc_008() {
  local tc="TC-008"
  local case_tmp="$TMP_ROOT/$tc"

  # Synthetic legacy project
  local leg_task="$case_tmp/leg_task"
  build_g8_pass_task "$leg_task" "2" "" "STANDARD" "CLOSE" "none"
  run_capture "$GATES_SCRIPT" "$leg_task"
  [[ "$LAST_RC" -eq 0 && "$LAST_STDOUT" == *"OK G1"* && "$LAST_STDOUT" == *"OK G2"* && "$LAST_STDOUT" == *"OK G5"* && "$LAST_STDOUT" == *"PASS: 全部门禁证据齐备"* ]] || {
    fail_case "$tc" "legacy synthetic task mismatch: rc=$LAST_RC out=$LAST_STDOUT"; return
  }

  # Legacy archive read-only zero-mutation check (self-contained)
  local t046="$case_tmp/legacy-archive-a"
  local t047="$case_tmp/legacy-archive-b"
  cp -R "$leg_task" "$t046"
  cp -R "$leg_task" "$t047"

  local snap_before="$case_tmp/snap.before"
  local snap_after="$case_tmp/snap.after"
  python3 - "$t046" "$t047" >"$snap_before" <<'PY'
import hashlib, os, sys
for root_dir in sys.argv[1:]:
    for dirpath, _, filenames in sorted(os.walk(root_dir)):
        for fn in sorted(filenames):
            p = os.path.join(dirpath, fn)
            h = hashlib.sha256(open(p, "rb").read()).hexdigest()
            print(f"{h}  {p}")
PY

  run_capture "$GATES_SCRIPT" "$t047"
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "T047 archive expected exit 0, got rc=$LAST_RC out=$LAST_STDOUT err=$LAST_STDERR"; return; }

  run_capture "$GATES_SCRIPT" "$t046"
  [[ "$LAST_RC" -eq 0 || "$LAST_RC" -eq 5 ]] || { fail_case "$tc" "T046 archive unexpected rc=$LAST_RC err=$LAST_STDERR"; return; }

  python3 - "$t046" "$t047" >"$snap_after" <<'PY'
import hashlib, os, sys
for root_dir in sys.argv[1:]:
    for dirpath, _, filenames in sorted(os.walk(root_dir)):
        for fn in sorted(filenames):
            p = os.path.join(dirpath, fn)
            h = hashlib.sha256(open(p, "rb").read()).hexdigest()
            print(f"{h}  {p}")
PY
  diff -u "$snap_before" "$snap_after" >/dev/null || { fail_case "$tc" "T046/T047 archives modified!"; return; }

  pass_case "$tc" "legacy synthetic project and T046/T047 read-only zero-mutation verified"
}

tc_009() {
  local tc="TC-009"
  local f1="$CROSS_HARNESS_DIR/SKILL.md"
  local f2="$CROSS_HARNESS_DIR/references/standard-full-lifecycle.md"
  if python3 - "$f1" "$f2" <<'PY'
import sys
s1 = open(sys.argv[1], encoding="utf-8").read()
s2 = open(sys.argv[2], encoding="utf-8").read()

for doc_name, txt in (("SKILL.md", s1), ("standard-full-lifecycle.md", s2)):
    for kw in (
        "Core", "Plugin", "template-render", "url-contract", "ddl-crud",
        "secret-scan", "python-pytest", "--list-gates", "--plugins",
        ".cross-harness.toml", "gates.plugins"
    ):
        assert kw in txt, f"{doc_name} missing Phase 3B keyword: {kw}"

# Preserve Phase 1/2/3A keywords in SKILL.md
for kw in (
    "coding_standards", ".cross-harness.toml", "resolve-project-config.sh", "init-project.sh",
    "templates/", "env-facts.md", "defect-escape-report.sh", "resolve-env-facts.sh",
    "check-env-facts.sh", "emit-event.sh", "--emit-events", "render-metrics.sh", "records"
):
    assert kw in s1, f"SKILL.md missing preserved keyword: {kw}"

# Preserve Phase 1/2/3A keywords in standard-full-lifecycle.md
for kw in (
    "init-project.sh", ".cross-harness.toml", "Model/Schema", "commands.build",
    "resolve-env-facts.sh", "check-env-facts.sh", "G9", "bug_escape_schema_version: 1",
    "--emit-events", "events.jsonl", "render-metrics.sh render-log"
):
    assert kw in s2, f"standard-full-lifecycle.md missing preserved keyword: {kw}"
PY
  then
    pass_case "$tc" "docs sync and Phase 1/2/3A keyword preservation verified"
  else
    fail_case "$tc" "docs sync assertion failed"
  fi
}

tc_010() {
  local tc="TC-010"
  if command -v orca >/dev/null 2>&1; then
    fail_case "$tc" "orca unexpectedly found in isolated PATH: $(command -v orca)"
    return
  fi

  if python3 - "$CROSS_HARNESS_DIR" <<'PY'
import os, re, sys

mod_dir = sys.argv[1]
scripts_dir = os.path.join(mod_dir, "scripts")
gates_dir = os.path.join(scripts_dir, "gates")

sh_files = []
for fn in sorted(os.listdir(scripts_dir)):
    p = os.path.join(scripts_dir, fn)
    if os.path.isfile(p) and fn.endswith(".sh"):
        sh_files.append((fn, p, fn in ("test-phase1.sh", "test-phase2.sh", "test-phase3a.sh", "test-phase3b.sh", "test-phase3c.sh")))
if os.path.isdir(gates_dir):
    for fn in sorted(os.listdir(gates_dir)):
        p = os.path.join(gates_dir, fn)
        if os.path.isfile(p) and fn.endswith(".sh"):
            sh_files.append((f"gates/{fn}", p, False))

for name, p, is_test in sh_files:
    text = open(p, encoding="utf-8").read()
    # Bash 3.2 compatibility: no declare -A anywhere in shell code
    code_lines = [ln for ln in text.splitlines() if not ln.lstrip().startswith("#")]
    code = "\n".join(code_lines)
    assert not re.search(r'(?m)^[ \t]*declare\s+-A\b', code), f"{name} uses Bash 4+ declare"
    assert not re.search(r'(?:^|[\s;|&`(])orca\s+(?:orchestration|terminal|worktree|status)\b', code, re.M), (
        f"{name} invokes orca CLI"
    )
    if not is_test:
        assert "cross-harness-orca" not in text, f"{name} references cross-harness-orca"
        for bad in ("PyYAML", "yaml.safe_load", "import yaml", "from yaml", "import tomli", "from tomli", "tomli."):
            assert bad not in text, f"{name} contains third-party dep {bad}"

# Full-file check on validate-gates.sh (code AND comments) for literal events.jsonl
vg_text = open(os.path.join(scripts_dir, "validate-gates.sh"), encoding="utf-8").read()
assert "events.jsonl" not in vg_text, "validate-gates.sh must not contain literal 'events.jsonl' anywhere"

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
    pass_case "$tc" "zero Orca reverse dep, Bash 3.2, zero third-party deps, and zero events.jsonl in validate-gates.sh verified"
  else
    fail_case "$tc" "static isolation / Bash 3.2 / events.jsonl scan failed"
  fi
}

tc_012() {
  local tc="TC-012"
  local case_tmp="$TMP_ROOT/$tc"
  mkdir -p "$case_tmp"

  for forbidden in \
    "$CROSS_HARNESS_DIR/trackers" \
    "$CROSS_HARNESS_DIR/gates" \
    "$REPO_ROOT/.cross-harness.yaml"; do
    if [[ -e "$forbidden" ]]; then
      fail_case "$tc" "OUT-1/OUT-2 forbidden path exists: $forbidden"
      return
    fi
  done

  if ! python3 - "$GATES_SCRIPT" "$EMIT_SCRIPT" "$GATES_DIR" <<'PY'
import os, sys
files = [sys.argv[1], sys.argv[2]]
gdir = sys.argv[3]
if os.path.isdir(gdir):
    for fn in sorted(os.listdir(gdir)):
        if fn.endswith(".sh"):
            files.append(os.path.join(gdir, fn))
for p in files:
    src = open(p, encoding="utf-8").read()
    for bad in ("PyYAML", "import yaml", "yaml.safe_load", "import tomli", "from tomli"):
        assert bad not in src, f"{p} contains forbidden token {bad}"
PY
  then
    fail_case "$tc" "OUT-2 forbidden parser/third-party dependency detected"
    return
  fi

  printf 'schema_version: 1\n' >"$case_tmp/bad.yaml"
  run_capture "$RPC_SCRIPT" --file "$case_tmp/bad.yaml" --validate
  [[ "$LAST_RC" -eq 2 ]] || { fail_case "$tc" "expected .yaml config rejected with exit 2, got $LAST_RC"; return; }

  pass_case "$tc" "OUT-1 & OUT-2 boundaries (no trackers/, no YAML/third-party deps) verified"
}

tc_013() {
  local tc="TC-013"
  local case_tmp="$TMP_ROOT/$tc"
  local repo="$case_tmp/repo"
  mkdir -p "$repo"

  if ! python3 - "$INIT_SCRIPT" <<'PY'
import sys
src = open(sys.argv[1], encoding="utf-8").read()
for tok in ("secret-scan", "template-render", "url-contract", "ddl-crud", "--list-gates"):
    assert tok not in src, f"init-project.sh unexpectedly modified with Phase 3B token: {tok}"
PY
  then
    fail_case "$tc" "OUT-3 init-project.sh contains Phase 3B tokens"
    return
  fi

  run_capture "$INIT_SCRIPT" --repo "$repo"
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "init-project.sh rc=$LAST_RC err=$LAST_STDERR"; return; }
  run_capture "$RPC_SCRIPT" --repo "$repo" --json
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "resolve-project-config.sh rc=$LAST_RC err=$LAST_STDERR"; return; }
  if ! python3 - "$LAST_STDOUT" "$repo/.cross-harness.toml" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["config"]["gates"] == {"core": [], "plugins": []}, d["config"]["gates"]
toml_txt = open(sys.argv[2], encoding="utf-8").read()
assert "core = []" in toml_txt and "plugins = []" in toml_txt, toml_txt
PY
  then
    fail_case "$tc" "OUT-3 init-project.sh default gates contract changed: $LAST_STDOUT"
    return
  fi

  pass_case "$tc" "OUT-3 init-project.sh untouched and default gates={core:[],plugins:[]} preserved"
}

main() {
  local cases=(
    tc_001 tc_002 tc_003 tc_004 tc_005 tc_006
    tc_007 tc_008 tc_009 tc_010 tc_012 tc_013
  )
  for fn in "${cases[@]}"; do
    "$fn"
  done
  printf '\nSUMMARY: %d passed, %d failed\n' "$PASSED" "$FAILURES"
  [[ "$FAILURES" -eq 0 ]]
}

main "$@"
