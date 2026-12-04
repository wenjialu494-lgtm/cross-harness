#!/usr/bin/env bash
# test-phase1.sh — Zero-Orca-dependency regression suite for T047 Phase 1 (TC-001 .. TC-038)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CROSS_HARNESS_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
REPO_ROOT="$(cd "$CROSS_HARNESS_DIR/../.." && pwd)"

TMP_ROOT="$(mktemp -d)"
cleanup() {
  rm -rf "$TMP_ROOT"
}
trap cleanup EXIT

# Hermetic environment: clear CROSS_HARNESS_* overrides so host settings never leak in.
while IFS= read -r v; do
  [[ -z "$v" ]] || unset "$v"
done < <(env | awk -F= '/^CROSS_HARNESS_/ {print $1}')

FAILURES=0
PASSED=0
LAST_RC=0
LAST_STDOUT=""
LAST_STDERR=""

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

# Build a complete G1-G8 PASS task directory fixture for G9 tests (TC-017 .. TC-023)
build_g8_pass_task() {
  local task_dir="$1"
  local acceptance_ver="${2:-2}"
  local escape_ver="${3:-}"
  local tier="${4:-STANDARD}"
  local stage="${5:-CLOSE}"

  mkdir -p "$task_dir"
  {
    printf 'task_id: T_G9\n'
    printf 'workflow_tier: %s\n' "$tier"
    if [[ -n "$acceptance_ver" ]]; then
      printf 'acceptance_flow_version: %s\n' "$acceptance_ver"
    fi
    if [[ -n "$escape_ver" ]]; then
      printf 'bug_escape_schema_version: %s\n' "$escape_ver"
    fi
    printf 'ui_change_type: none\n'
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
  local bug_tpl="$CROSS_HARNESS_DIR/templates/bug-log.md"
  local plan_tpl="$CROSS_HARNESS_DIR/templates/task_plan.md"
  if [[ ! -f "$bug_tpl" || ! -f "$plan_tpl" ]]; then
    fail_case "$tc" "missing template files"
    return
  fi
  if python3 - "$bug_tpl" "$plan_tpl" <<'PY'
import re, sys

bug_text = open(sys.argv[1], encoding="utf-8").read()
plan_text = open(sys.argv[2], encoding="utf-8").read()

# Strip HTML comments to verify top-level opt-in is outside comment block
non_comment = re.sub(r'<!--.*?-->', '', bug_text, flags=re.S)
assert re.search(r'(?m)^bug_escape_schema_version:\s*1\s*$', non_comment), "bug-log.md missing top-level bug_escape_schema_version: 1 outside comments"

# Check comment template has the 3 fields under 测试缺口
comment_blocks = re.findall(r'<!--(.*?)-->', bug_text, flags=re.S)
assert comment_blocks, "bug-log.md missing comment template"
tpl = comment_blocks[0]
assert "测试缺口" in tpl, "missing 测试缺口"
assert "found_stage" in tpl and "DEV | REVIEW | ACCEPTANCE | UAT | PROD" in tpl, "missing found_stage enum"
assert "escape_stage" in tpl and "REQ | DESIGN | DEV | TEST | REVIEW | ENV | LEGACY" in tpl, "missing escape_stage enum"
assert "prevention_hook" in tpl and "test:<路径>" in tpl and "gate:<规则>" in tpl and "env-fact:<关键词>" in tpl and "skill:<位置>" in tpl and "none:<理由>" in tpl, "missing prevention_hook spec"

assert re.search(r'(?m)^(?:#\s*)?bug_escape_schema_version:\s*1(?:\s+#.*)?$', plan_text), "task_plan.md missing bug_escape_schema_version: 1"
PY
  then
    pass_case "$tc" "templates contain opt-in and 3 escape fields"
  else
    fail_case "$tc" "template checks failed"
  fi
}

tc_002() {
  local tc="TC-002"
  local f="$CROSS_HARNESS_DIR/references/bug-fix-lifecycle.md"
  if [[ ! -f "$f" ]]; then
    fail_case "$tc" "missing $f"
    return
  fi
  if python3 - "$f" <<'PY'
import sys
text = open(sys.argv[1], encoding="utf-8").read()
assert "DEV" in text and "免填" in text, "missing DEV exempt rule"
for st in ("REVIEW", "ACCEPTANCE", "UAT", "PROD"):
    assert st in text, f"missing required stage {st}"
assert "硬检查 > 环境事实 > 改文档" in text, "missing hardening priority rule"
assert "2 次" in text or "≥ 2" in text or ">= 2" in text, "missing >=2 repeat threshold"
assert "PROD" in text and "I3" in text, "missing PROD/I3 skill threshold"
assert "bug_escape_schema_version: 1" in text, "missing bug_escape_schema_version: 1 convention"
for fld in ("found_stage", "escape_stage", "prevention_hook"):
    assert fld in text, f"missing field {fld} in bug-fix-lifecycle.md"
PY
  then
    pass_case "$tc" "bug-fix-lifecycle.md contains escape loop rules & format"
  else
    fail_case "$tc" "bug-fix-lifecycle.md missing required rules"
  fi
}

tc_003() {
  local tc="TC-003"
  local f="$CROSS_HARNESS_DIR/templates/env-facts.md"
  if [[ ! -f "$f" ]]; then
    fail_case "$tc" "missing $f"
    return
  fi
  if python3 - "$f" <<'PY'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
for sec in ("工具链与命令", "运行态与依赖", "仓库结构与敏感雷区", "事实核验台账"):
    assert sec in text, f"missing section {sec}"
assert "EF-" in text, "missing EF- ledger example"
for fld in ("关键词", "状态", "验证日期", "来源任务", "verify_cmd", "expected"):
    assert fld in text, f"missing ledger field {fld}"
assert re.search(r'verify_cmd[：:]\s*`[^`]+`', text), "verify_cmd example must use single backtick span"
assert re.search(r'expected[：:]\s*`[^`]*`', text), "expected example must use single backtick span"
assert "stale" in text and ("不" in text and "删" in text), "missing stale-no-delete rule"
assert ("明文" in text or "凭据" in text or "密码" in text), "missing no-plaintext-secrets rule"
PY
  then
    pass_case "$tc" "env-facts.md template conforms to 4-section spec"
  else
    fail_case "$tc" "env-facts.md template validation failed"
  fi
}

tc_004() {
  local tc="TC-004"
  local f1="$CROSS_HARNESS_DIR/SKILL.md"
  local f2="$CROSS_HARNESS_DIR/references/standard-full-lifecycle.md"
  local f3="$CROSS_HARNESS_DIR/adapters/orca/README.md"
  if python3 - "$f1" "$f2" "$f3" <<'PY'
import sys
s1 = open(sys.argv[1], encoding="utf-8").read()
s2 = open(sys.argv[2], encoding="utf-8").read()
s3 = open(sys.argv[3], encoding="utf-8").read()

for res in ("templates/env-facts.md", "defect-escape-report.sh", "resolve-env-facts.sh", "check-env-facts.sh"):
    assert res in s1 or ("env-facts.md" in s1 and "defect-escape-report.sh" in s1 and "resolve-env-facts.sh" in s1 and "check-env-facts.sh" in s1), f"cross-harness/SKILL.md missing resource {res}"
assert "resolve-env-facts.sh" in s1, "cross-harness/SKILL.md must reference resolve-env-facts.sh"

assert "resolve-env-facts.sh" in s2, "standard-full-lifecycle.md must reference resolve-env-facts.sh"
assert "check-env-facts.sh" in s2, "standard-full-lifecycle.md must reference check-env-facts.sh"
assert "G9" in s2 and "bug_escape_schema_version: 1" in s2, "standard-full-lifecycle.md must mention G9 and bug_escape_schema_version: 1"

assert "直接重新读取项目当前 `02document/环境事实清单.md`" not in s3, "cross-harness-orca/SKILL.md still hardcodes single 02document/环境事实清单.md"
assert "直接重新读取项目当前 02document/环境事实清单.md" not in s3, "cross-harness-orca/SKILL.md still hardcodes single 02document/环境事实清单.md"
assert "resolve-env-facts.sh" in s3 and "check-env-facts.sh" in s3, "cross-harness-orca/SKILL.md must reference resolve-env-facts.sh and check-env-facts.sh"
PY
  then
    pass_case "$tc" "docs updated without single-path hardcoding"
  else
    fail_case "$tc" "doc sync validation failed"
  fi
}

tc_005() {
  local tc="TC-005"
  local case_dir="$TMP_ROOT/$tc"
  mkdir -p "$case_dir/docs/T1" "$case_dir/docs/T2"
  cat >"$case_dir/docs/T1/08-Bug修复记录.md" <<'EOF'
# T1 Bug 修复记录

bug_escape_schema_version: 1

## BUG-20261201-01 设计遗漏
- found_stage: REVIEW
- escape_stage: DESIGN
- prevention_hook: gate:g9-check

## BUG-20261201-02 测试覆盖不足
- found_stage: ACCEPTANCE
- escape_stage: TEST
- prevention_hook: test:tests/unit.sh
EOF
  cat >"$case_dir/docs/T2/08-Bug修复记录.md" <<'EOF'
# T2 Bug 修复记录

## BUG-20261201-03 自测修复
- found_stage: DEV
EOF

  local script="$CROSS_HARNESS_DIR/scripts/defect-escape-report.sh"
  if [[ ! -x "$script" ]]; then
    fail_case "$tc" "missing executable $script"
    return
  fi
  run_capture "$script" "$case_dir"
  if [[ "$LAST_RC" -ne 0 ]]; then
    fail_case "$tc" "expected exit 0, got $LAST_RC: $LAST_STDERR"
    return
  fi
  if python3 - "$LAST_STDOUT" <<'PY'
import sys
out = sys.argv[1]
assert "3" in out, "missing total 3"
for token in ("DEV", "REVIEW", "ACCEPTANCE", "DESIGN", "TEST"):
    assert token in out, f"missing token {token}"
assert "BUG-20261201-01" not in out or "unclosed" not in out.lower(), "unexpected unclosed alert"
PY
  then
    pass_case "$tc" "text report summarizes 3 bugs across 2 files"
  else
    fail_case "$tc" "text report assertions failed: $LAST_STDOUT"
  fi
}

tc_006() {
  local tc="TC-006"
  local case_dir="$TMP_ROOT/$tc"
  mkdir -p "$case_dir/docs/T1" "$case_dir/docs/T2"
  cat >"$case_dir/docs/T1/08-Bug修复记录.md" <<'EOF'
# T1 Bug 修复记录

bug_escape_schema_version: 1

## BUG-20261201-01 设计遗漏
- found_stage: REVIEW
- escape_stage: DESIGN
- prevention_hook: gate:g9-check

## BUG-20261201-02 测试覆盖不足
- found_stage: ACCEPTANCE
- escape_stage: TEST
- prevention_hook: test:tests/unit.sh
EOF
  cat >"$case_dir/docs/T2/08-Bug修复记录.md" <<'EOF'
# T2 Bug 修复记录

## BUG-20261201-03 自测修复
- found_stage: DEV
EOF

  local script="$CROSS_HARNESS_DIR/scripts/defect-escape-report.sh"
  run_capture "$script" --json "$case_dir"
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "dir --json exit $LAST_RC: $LAST_STDERR"; return; }
  local dir_json="$LAST_STDOUT"

  run_capture "$script" --file "$case_dir/docs/T1/08-Bug修复记录.md" --json
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "--file --json exit $LAST_RC: $LAST_STDERR"; return; }
  local file_json="$LAST_STDOUT"

  if python3 - "$dir_json" "$file_json" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
f = json.loads(sys.argv[2])
for k in ("schema_version", "scanned_files", "total_bugs", "by_found_stage", "by_escape_stage",
          "repeat_alerts", "unclosed_hooks", "legacy_untagged", "invalid_entries", "entries", "parse_warnings"):
    assert k in d, f"missing key {k}"
assert d["schema_version"] == 1
assert d["total_bugs"] == 3
assert len(d["scanned_files"]) == 2
assert d["by_found_stage"] == {"ACCEPTANCE": 1, "DEV": 1, "REVIEW": 1}
assert d["by_escape_stage"] == {"DESIGN": 1, "TEST": 1}
assert all("heading_style" in e for e in d["entries"])
assert f["bug_escape_schema_version"] == 1
assert f["total_bugs"] == 2
PY
  then
    pass_case "$tc" "--json and --file --json conform to schema"
  else
    fail_case "$tc" "JSON schema validation failed"
  fi
}

tc_007() {
  local tc="TC-007"
  local case_dir="$TMP_ROOT/$tc"
  local repoA="$case_dir/repoA"
  local repoB="$case_dir/repoB"
  mkdir -p "$repoA/docs/T1" "$repoA/.git" "$repoA/node_modules/pkg" "$repoA/outputs/T1" "$repoB/docs/T2"
  cat >"$repoA/docs/T1/08-Bug修复记录.md" <<'EOF'
## BUG-20261201-01 Real A
- found_stage: DEV
EOF
  cat >"$repoB/docs/T2/08-Bug修复记录.md" <<'EOF'
## BUG-20261201-02 Real B
- found_stage: DEV
EOF
  for decoy in "$repoA/.git/08-Bug修复记录.md" "$repoA/node_modules/pkg/08-Bug修复记录.md" "$repoA/outputs/T1/08-Bug修复记录.md"; do
    printf '## BUG-20261201-99 Decoy\n- found_stage: DEV\n' >"$decoy"
  done
  ln -s "$repoA/docs" "$case_dir/repoA_docs_link"

  local script="$CROSS_HARNESS_DIR/scripts/defect-escape-report.sh"
  run_capture "$script" --json "$repoA" "$repoB"
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "(a) exit $LAST_RC"; return; }
  local json_a="$LAST_STDOUT"

  run_capture "$script" --json "$repoA" "$repoA/docs" "$case_dir/repoA_docs_link"
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "(b) exit $LAST_RC"; return; }
  local json_b="$LAST_STDOUT"

  if python3 - "$json_a" "$json_b" <<'PY'
import json, sys
a = json.loads(sys.argv[1])
b = json.loads(sys.argv[2])
assert len(a["scanned_files"]) == 2, f"expected 2 files, got {a['scanned_files']}"
assert a["total_bugs"] == 2
assert len(b["scanned_files"]) == 1, f"expected 1 deduped file, got {b['scanned_files']}"
assert b["total_bugs"] == 1
PY
  then
    pass_case "$tc" "excludes build/artifact dirs and deduplicates nested/symlink roots"
  else
    fail_case "$tc" "multi-repo/dedup assertion failed"
  fi
}

tc_008() {
  local tc="TC-008"
  local case_dir="$TMP_ROOT/$tc"
  mkdir -p "$case_dir/docs/T1"
  cat >"$case_dir/docs/T1/08-Bug修复记录.md" <<'EOF'
## BUG-20261201-01 D1
- found_stage: REVIEW
- escape_stage: DESIGN
- prevention_hook: gate:g1

## BUG-20261201-02 D2
- found_stage: REVIEW
- escape_stage: DESIGN
- prevention_hook: gate:g2

## BUG-20261201-03 L1
- found_stage: UAT
- escape_stage: LEGACY
- prevention_hook: none:pre-existing

## BUG-20261201-04 L2
- found_stage: UAT
- escape_stage: LEGACY
- prevention_hook: none:pre-existing

## BUG-20261201-05 T1
- found_stage: REVIEW
- escape_stage: TEST
- prevention_hook: test:t1.sh
EOF

  local script="$CROSS_HARNESS_DIR/scripts/defect-escape-report.sh"
  run_capture "$script" --json "$case_dir"
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "default threshold exit $LAST_RC"; return; }
  local j2="$LAST_STDOUT"

  run_capture "$script" --repeat-threshold 3 --json "$case_dir"
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "threshold 3 exit $LAST_RC"; return; }
  local j3="$LAST_STDOUT"

  if python3 - "$j2" "$j3" <<'PY'
import json, sys
j2 = json.loads(sys.argv[1])
j3 = json.loads(sys.argv[2])
alerts = j2["repeat_alerts"]
assert len(alerts) == 1, f"expected 1 alert, got {alerts}"
assert alerts[0]["escape_stage"] == "DESIGN"
assert alerts[0]["count"] == 2
assert set(alerts[0]["bug_ids"]) == {"BUG-20261201-01", "BUG-20261201-02"}
assert j3["repeat_alerts"] == []
PY
  then
    pass_case "$tc" "repeat_alerts respects threshold and excludes LEGACY"
  else
    fail_case "$tc" "repeat_alerts assertion failed"
  fi
}

tc_009() {
  local tc="TC-009"
  local case_dir="$TMP_ROOT/$tc"
  mkdir -p "$case_dir/docs/T1"
  cat >"$case_dir/docs/T1/08-Bug修复记录.md" <<'EOF'
## BUG-20261201-01 Missing Hook
- found_stage: REVIEW
- escape_stage: TEST

## BUG-20261201-02 Placeholder Hook
- found_stage: UAT
- escape_stage: TEST
- prevention_hook: TODO

## BUG-20261201-03 Empty None Reason
- found_stage: PROD
- escape_stage: ENV
- prevention_hook: none:

## BUG-20261201-04 Invalid Escape Stage
- found_stage: ACCEPTANCE
- escape_stage: UNKNOWN
- prevention_hook: test:a.sh

## BUG-20261201-05 DEV Exempt
- found_stage: DEV

## BUG-20261201-06 DEV With Invalid Escape
- found_stage: DEV
- escape_stage: BOGUS
EOF

  local script="$CROSS_HARNESS_DIR/scripts/defect-escape-report.sh"
  run_capture "$script" --json "$case_dir"
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "exit $LAST_RC"; return; }

  if python3 - "$LAST_STDOUT" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
unclosed_ids = {x["bug_id"] for x in d["unclosed_hooks"]}
assert unclosed_ids == {"BUG-20261201-01", "BUG-20261201-02", "BUG-20261201-03"}, f"got unclosed={unclosed_ids}"
invalid_ids = {x["bug_id"] for x in d["invalid_entries"]}
assert {"BUG-20261201-03", "BUG-20261201-04", "BUG-20261201-06"}.issubset(invalid_ids), f"got invalid={invalid_ids}"
assert "BUG-20261201-05" not in unclosed_ids and "BUG-20261201-05" not in invalid_ids
by_id = {e["bug_id"]: e for e in d["entries"]}
assert by_id["BUG-20261201-05"]["classification"] == "dev_exempt"
assert by_id["BUG-20261201-06"]["classification"] == "invalid"
PY
  then
    pass_case "$tc" "unclosed_hooks, invalid_entries, and DEV exempt classified accurately"
  else
    fail_case "$tc" "classification failed: $LAST_STDOUT"
  fi
}

tc_010() {
  local tc="TC-010"
  local case_dir="$TMP_ROOT/$tc"
  mkdir -p "$case_dir/docs/T1"
  cat >"$case_dir/docs/T1/08-Bug修复记录.md" <<'EOF'
## BUG-20261202-11 Missing Found Stage
- escape_stage: TEST
- prevention_hook: test:a.sh

## BUG-20261202-12 Blank Found Stage
- found_stage:
- escape_stage: TEST
- prevention_hook: test:b.sh

## BUG-20261202-13 Invalid Found Stage
- found_stage: UNKNOWN
- escape_stage: TEST
- prevention_hook: test:c.sh
EOF

  local script="$CROSS_HARNESS_DIR/scripts/defect-escape-report.sh"
  run_capture "$script" --json "$case_dir"
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "exit $LAST_RC"; return; }

  if python3 - "$LAST_STDOUT" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["legacy_untagged"] == 0, f"expected legacy_untagged=0, got {d['legacy_untagged']}"
assert d["dev_exempt_bugs"] == 0, f"expected dev_exempt_bugs=0, got {d['dev_exempt_bugs']}"
assert all(e["classification"] == "invalid" for e in d["entries"]), d["entries"]
invalid_found = {x["bug_id"] for x in d["invalid_entries"] if x["field"] == "found_stage"}
assert invalid_found == {"BUG-20261202-11", "BUG-20261202-12", "BUG-20261202-13"}, d["invalid_entries"]
PY
  then
    pass_case "$tc" "partial tagging & invalid found_stage closed without bypass"
  else
    fail_case "$tc" "partial tagging assertion failed: $LAST_STDOUT"
  fi
}

tc_011() {
  local tc="TC-011"
  local case_dir="$TMP_ROOT/$tc"
  mkdir -p "$case_dir/docs/T1"
  cat >"$case_dir/docs/T1/08-Bug修复记录.md" <<'EOF'
## BUG-20261201-01 English Lowercase
- found_stage: `review`
- escape_stage: design
- prevention_hook: test:tests/a.sh; env-fact:maven

## BUG-20261201-02 Chinese Bold
- **发现阶段（found_stage）**：UAT
- **逃逸环节（escape_stage）**：ENV
- **防复发落点（prevention_hook）**：env-fact:jdk17
EOF

  local script="$CROSS_HARNESS_DIR/scripts/defect-escape-report.sh"
  run_capture "$script" --json "$case_dir"
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "exit $LAST_RC"; return; }

  if python3 - "$LAST_STDOUT" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["by_found_stage"] == {"REVIEW": 1, "UAT": 1}, d["by_found_stage"]
assert d["by_escape_stage"] == {"DESIGN": 1, "ENV": 1}, d["by_escape_stage"]
assert d["unclosed_hooks"] == [], d["unclosed_hooks"]
assert d["invalid_entries"] == [], d["invalid_entries"]
PY
  then
    pass_case "$tc" "bilingual/bold/backtick/multi-hook formats parsed cleanly"
  else
    fail_case "$tc" "format compatibility failed: $LAST_STDOUT"
  fi
}

tc_012() {
  local tc="TC-012"
  local case_dir="$TMP_ROOT/$tc"
  mkdir -p "$case_dir/docs/T1"
  cat >"$case_dir/docs/T1/08-Bug修复记录.md" <<'EOF'
<!--
## BUG-20261101-01 Comment Example
- found_stage: REVIEW
- escape_stage: TEST
-->

```markdown
## BUG-20261101-02 Code Fence Example
- found_stage: PROD
```

## BUG-20261101-03 Real Bug
- found_stage: DEV
EOF

  local script="$CROSS_HARNESS_DIR/scripts/defect-escape-report.sh"
  run_capture "$script" --json "$case_dir"
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "exit $LAST_RC"; return; }

  if python3 - "$LAST_STDOUT" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["total_bugs"] == 1, d
assert [e["bug_id"] for e in d["entries"]] == ["BUG-20261101-03"]
PY
  then
    pass_case "$tc" "HTML comments and fenced code blocks ignored"
  else
    fail_case "$tc" "comment/fence stripping failed: $LAST_STDOUT"
  fi
}

tc_013() {
  local tc="TC-013"
  local case_dir="$TMP_ROOT/$tc"
  mkdir -p "$case_dir/docs/T1"
  cat >"$case_dir/docs/T1/08-Bug修复记录.md" <<'EOF'
# T001 Bug 修复记录

## BUG-20261010-01 Old Bug 1
- 现象：按钮无效
- 根因：空指针

## BUG-20261011-02 Old Bug 2
- 现象：列表不刷新
- 根因：缓存未清理
EOF

  local script="$CROSS_HARNESS_DIR/scripts/defect-escape-report.sh"
  run_capture "$script" --json "$case_dir"
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "exit $LAST_RC"; return; }

  if python3 - "$LAST_STDOUT" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["total_bugs"] == 2
assert d["legacy_untagged"] == 2
assert d["unclosed_hooks"] == []
assert d["invalid_entries"] == []
PY
  then
    pass_case "$tc" "legacy BUG-* entries classified as legacy_untagged"
  else
    fail_case "$tc" "legacy BUG-* assertion failed"
  fi
}

tc_014() {
  local tc="TC-014"
  local case_dir="$TMP_ROOT/$tc"
  mkdir -p "$case_dir"
  cat >"$case_dir/08-Bug修复记录.md" <<'EOF'
# T046 Bug 修复记录 — 第 1 轮独立评审问题

## 1. 状态说明

| 状态值 | 含义 |
|---|---|
| `修复中` | 修复中 |

## 2. P1 阻断问题

### T046-R1-01 — UI 暴露原生 ID

| 项 | 内容 |
|---|---|
| 来源 | 报告 §3 P1-1 |
| 状态 | 已修复 |

### T046-R1-02 — 文件重叠关联

| 项 | 内容 |
|---|---|
| 来源 | 报告 §3 P1-2 |
| 测试缺口 | 缺负向用例 |

### T046-R1-03 — projectKey 丢弃

| 项 | 内容 |
|---|---|
| 来源 | 报告 §3 P1-3 |

### T046-R1-04 — 证据完整性

| 项 | 内容 |
|---|---|
| 来源 | 报告 §3 P1-4 |

## 3. P2 批量跟踪

### T046-R1-P2 — 第 1 轮评审 P2 合批

| 项 | 内容 |
|---|---|
| 来源 | 报告 §4 |

## 5. 最终复核

- 最终复核结论

## 4. 处置边界

- 处置边界说明
EOF

  local script="$CROSS_HARNESS_DIR/scripts/defect-escape-report.sh"
  run_capture "$script" --file "$case_dir/08-Bug修复记录.md" --json
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "(a) exit $LAST_RC"; return; }
  local json_a="$LAST_STDOUT"

  local json_b="$json_a"
  local real_t046="$REPO_ROOT/docs/T046-像素办公室V3.3任务层级导航/08-Bug修复记录.md"
  if [[ -f "$real_t046" ]]; then
    run_capture "$script" --file "$real_t046" --json
    [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "(b) exit $LAST_RC"; return; }
    json_b="$LAST_STDOUT"
  fi

  if python3 - "$json_a" "$json_b" <<'PY'
import json, sys
for label, raw in (("fixture", sys.argv[1]), ("real_t046", sys.argv[2])):
    d = json.loads(raw)
    assert d["total_bugs"] == 5, f"{label}: expected 5, got {d['total_bugs']}"
    assert d["legacy_untagged"] == 5, f"{label}: expected legacy_untagged=5, got {d['legacy_untagged']}"
    assert d["unclosed_hooks"] == [], f"{label}: unexpected unclosed_hooks"
    assert d["invalid_entries"] == [], f"{label}: unexpected invalid_entries"
    ids = [e["bug_id"] for e in d["entries"]]
    assert ids == ["T046-R1-01", "T046-R1-02", "T046-R1-03", "T046-R1-04", "T046-R1-P2"], f"{label}: ids={ids}"
    assert all(e["heading_style"] == "legacy_id" for e in d["entries"]), f"{label}: heading_style mismatch"
PY
  then
    pass_case "$tc" "T046-style & real T046 bug-log scanned cleanly as legacy_untagged"
  else
    fail_case "$tc" "T046 compatibility assertion failed"
  fi
}

tc_015() {
  local tc="TC-015"
  local case_dir="$TMP_ROOT/$tc"
  mkdir -p "$case_dir/docs/T1"
  cat >"$case_dir/docs/T1/08-Bug修复记录.md" <<'EOF'
## BUG-20261001-01 Oct
- found_stage: DEV

## BUG-20261115-01 Nov
- found_stage: DEV

## BUG-20261201-01 Dec
- found_stage: DEV
EOF

  local script="$CROSS_HARNESS_DIR/scripts/defect-escape-report.sh"
  run_capture "$script" --since 2026-11-01 --until 2026-11-30 --json "$case_dir"
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "(a) exit $LAST_RC"; return; }
  python3 - "$LAST_STDOUT" <<'PY' || { fail_case "$tc" "(a) date filter mismatch"; return; }
import json, sys
d = json.loads(sys.argv[1])
assert d["total_bugs"] == 1
assert [e["bug_id"] for e in d["entries"]] == ["BUG-20261115-01"]
PY

  run_capture "$script" --since 2026-12-01 --until 2026-11-01 --json "$case_dir"
  [[ "$LAST_RC" -eq 2 && -z "$LAST_STDOUT" && -n "$LAST_STDERR" ]] || { fail_case "$tc" "(b) expected exit 2 empty stdout"; return; }

  run_capture "$script" --since 2026-13-40 --json "$case_dir"
  [[ "$LAST_RC" -eq 2 && -z "$LAST_STDOUT" && -n "$LAST_STDERR" ]] || { fail_case "$tc" "(c) expected exit 2 empty stdout"; return; }

  run_capture "$script" --json "$case_dir/nonexistent_repo"
  [[ "$LAST_RC" -eq 2 && -z "$LAST_STDOUT" && -n "$LAST_STDERR" ]] || { fail_case "$tc" "(d) expected exit 2 empty stdout"; return; }

  pass_case "$tc" "date window filtering & exit 2 error contract passed"
}

tc_016() {
  local tc="TC-016"
  local case_dir="$TMP_ROOT/$tc"
  local repo_a="$case_dir/repo_a"
  local repo_empty="$case_dir/repo_empty"
  local repo_bad="$case_dir/repo_bad"
  mkdir -p "$repo_a/docs/T1" "$repo_a/docs/T2" "$repo_empty" "$repo_bad/docs/T1" "$repo_bad/docs/T2"

  cat >"$repo_a/docs/T1/08-Bug修复记录.md" <<'EOF'
## BUG-20261201-01 Standard Bug
- found_stage: DEV
EOF
  cat >"$repo_a/docs/T2/task_record.md" <<'EOF'
# LIGHT T2
## BUG-20261201-02 Light Bug
- found_stage: DEV
EOF

  local script="$CROSS_HARNESS_DIR/scripts/defect-escape-report.sh"
  run_capture "$script" --json "$repo_a"
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "(a1) exit $LAST_RC"; return; }
  python3 -c 'import json,sys; d=json.loads(sys.argv[1]); assert d["total_bugs"]==1' "$LAST_STDOUT" || { fail_case "$tc" "(a1) count"; return; }

  run_capture "$script" --include-light --json "$repo_a"
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "(a2) exit $LAST_RC"; return; }
  python3 -c 'import json,sys; d=json.loads(sys.argv[1]); assert d["total_bugs"]==2' "$LAST_STDOUT" || { fail_case "$tc" "(a2) count"; return; }

  run_capture "$script" --file "$repo_a/docs/T1/08-Bug修复记录.md" --json
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "(a3) exit $LAST_RC"; return; }
  python3 -c 'import json,sys; d=json.loads(sys.argv[1]); assert d["total_bugs"]==1 and len(d["scanned_files"])==1' "$LAST_STDOUT" || { fail_case "$tc" "(a3) count"; return; }

  run_capture "$script" --file "$repo_a/docs/T1/08-Bug修复记录.md" --json "$repo_a"
  [[ "$LAST_RC" -eq 2 && -z "$LAST_STDOUT" && -n "$LAST_STDERR" ]] || { fail_case "$tc" "(a4) mixed --file + dir must exit 2 empty stdout"; return; }

  run_capture "$script" --json "$repo_empty"
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "(b) empty repo exit $LAST_RC"; return; }
  python3 -c 'import json,sys; d=json.loads(sys.argv[1]); assert d["total_bugs"]==0 and d["scanned_files"]==[]' "$LAST_STDOUT" || { fail_case "$tc" "(b) empty repo json"; return; }

  python3 - "$repo_bad/docs/T1/08-Bug修复记录.md" <<'PY'
import sys
with open(sys.argv[1], "wb") as f:
    f.write(b"# Bad UTF8 \xff\xfe\n- found_stage: DEV\n")
PY
  cat >"$repo_bad/docs/T2/08-Bug修复记录.md" <<'EOF'
## BUG-20261201-03 Normal Bug
- found_stage: DEV
EOF
  run_capture "$script" --json "$repo_bad"
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "(c) corrupt utf8 exit $LAST_RC"; return; }
  python3 -c 'import json,sys; d=json.loads(sys.argv[1]); assert d["total_bugs"]==1 and len(d["parse_warnings"])>=1' "$LAST_STDOUT" || { fail_case "$tc" "(c) corrupt utf8 json"; return; }

  pass_case "$tc" "scan scope, empty repo, and malformed UTF-8 resilience passed"
}

tc_017() {
  local tc="TC-017"
  local task_dir="$TMP_ROOT/$tc"
  build_g8_pass_task "$task_dir" "2" "1" "STANDARD" "CLOSE"
  cat >"$task_dir/08-Bug修复记录.md" <<'EOF'
# T_G9 Bug 修复记录

bug_escape_schema_version: 1

## BUG-20261202-01 Closed Escape
- found_stage: REVIEW
- escape_stage: DESIGN
- prevention_hook: gate:g9

## BUG-20261202-02 Dev Self Fix
- found_stage: DEV
EOF

  run_capture "$CROSS_HARNESS_DIR/scripts/validate-gates.sh" "$task_dir"
  if [[ "$LAST_RC" -eq 0 && "$LAST_STDOUT" == *"OK G8 验收闭环"* && "$LAST_STDOUT" == *"OK G9 缺陷逃逸闭合"* && "$LAST_STDOUT" != *"WARN G9"* && "$LAST_STDOUT" != *"FAIL G9"* ]]; then
    pass_case "$tc" "G9 passes cleanly when escaped bugs closed and DEV exempt"
  else
    fail_case "$tc" "rc=$LAST_RC stdout=$LAST_STDOUT stderr=$LAST_STDERR"
  fi
}

tc_018() {
  local tc="TC-018"
  local task_dir="$TMP_ROOT/$tc"
  build_g8_pass_task "$task_dir" "2" "1" "STANDARD" "CLOSE"
  cat >"$task_dir/08-Bug修复记录.md" <<'EOF'
# T_G9 Bug 修复记录

bug_escape_schema_version: 1

## BUG-20261202-01 Missing Hook
- found_stage: REVIEW
- escape_stage: TEST
- prevention_hook: TODO
EOF

  run_capture "$CROSS_HARNESS_DIR/scripts/validate-gates.sh" "$task_dir"
  if [[ "$LAST_RC" -eq 0 && "$LAST_STDOUT" == *"OK G8"* && "$LAST_STDOUT" == *"WARN G9 缺陷逃逸闭合"* && "$LAST_STDOUT" == *"BUG-20261202-01"* && "$LAST_STDOUT" == *"PASS(with WARN:"* && "$LAST_STDOUT" == *"G9"* ]]; then
    pass_case "$tc" "default G9 mode emits WARN and exit 0"
  else
    fail_case "$tc" "rc=$LAST_RC stdout=$LAST_STDOUT stderr=$LAST_STDERR"
  fi
}

tc_019() {
  local tc="TC-019"
  local task_dir="$TMP_ROOT/$tc"
  build_g8_pass_task "$task_dir" "2" "1" "STANDARD" "CLOSE"
  cat >"$task_dir/08-Bug修复记录.md" <<'EOF'
# T_G9 Bug 修复记录

bug_escape_schema_version: 1

## BUG-20261202-01 Unclosed
- found_stage: REVIEW
- escape_stage: TEST
EOF

  run_capture "$CROSS_HARNESS_DIR/scripts/validate-gates.sh" --strict-escape "$task_dir"
  [[ "$LAST_RC" -eq 5 && "$LAST_STDOUT" == *"OK G8"* && "$LAST_STDOUT" == *"FAIL G9 缺陷逃逸闭合"* && "$LAST_STDOUT" == *"BUG-20261202-01"* && "$LAST_STDERR" == *"G9"* ]] || {
    fail_case "$tc" "(a) --strict-escape rc=$LAST_RC stdout=$LAST_STDOUT stderr=$LAST_STDERR"; return
  }

  run_capture env CROSS_HARNESS_STRICT_ESCAPE=1 "$CROSS_HARNESS_DIR/scripts/validate-gates.sh" "$task_dir"
  [[ "$LAST_RC" -eq 5 && "$LAST_STDOUT" == *"OK G8"* && "$LAST_STDOUT" == *"FAIL G9 缺陷逃逸闭合"* && "$LAST_STDOUT" == *"BUG-20261202-01"* && "$LAST_STDERR" == *"G9"* ]] || {
    fail_case "$tc" "(b) env strict rc=$LAST_RC stdout=$LAST_STDOUT stderr=$LAST_STDERR"; return
  }

  pass_case "$tc" "strict mode blocks G9 violation with exit 5"
}

tc_020() {
  local tc="TC-020"
  local task_a="$TMP_ROOT/$tc/legacy_no_v2"
  local task_b="$TMP_ROOT/$tc/legacy_t046_v2"
  build_g8_pass_task "$task_a" "" "" "STANDARD" "CLOSE"
  cat >"$task_a/08-Bug修复记录.md" <<'EOF'
## BUG-20261010-01 Legacy
- 现象：旧缺陷

## BUG-20261010-02 Legacy 2
- 现象：旧缺陷 2
EOF

  build_g8_pass_task "$task_b" "2" "" "STANDARD" "CLOSE"
  cat >"$task_b/08-Bug修复记录.md" <<'EOF'
# T046 Bug 修复记录
### T046-R1-01 — 表格历史条目
| 项 | 内容 |
|---|---|
| 状态 | 已修复 |
EOF

  for tdir in "$task_a" "$task_b"; do
    run_capture "$CROSS_HARNESS_DIR/scripts/validate-gates.sh" --strict-escape "$tdir"
    [[ "$LAST_RC" -eq 0 && "$LAST_STDOUT" == *"OK G9 缺陷逃逸闭合: N/A"* && "$LAST_STDOUT" != *"WARN G9"* && "$LAST_STDOUT" != *"FAIL G9"* ]] || {
      fail_case "$tc" "strict cli failed exemption on $tdir: rc=$LAST_RC stdout=$LAST_STDOUT stderr=$LAST_STDERR"; return
    }
    run_capture env CROSS_HARNESS_STRICT_ESCAPE=1 "$CROSS_HARNESS_DIR/scripts/validate-gates.sh" "$tdir"
    [[ "$LAST_RC" -eq 0 && "$LAST_STDOUT" == *"OK G9 缺陷逃逸闭合: N/A"* && "$LAST_STDOUT" != *"WARN G9"* && "$LAST_STDOUT" != *"FAIL G9"* ]] || {
      fail_case "$tc" "strict env failed exemption on $tdir: rc=$LAST_RC stdout=$LAST_STDOUT stderr=$LAST_STDERR"; return
    }
  done

  pass_case "$tc" "legacy and existing v2 archives without bug_escape_schema_version are permanently exempt"
}

tc_021() {
  local tc="TC-021"
  local d1="$TMP_ROOT/$tc/dev_stage"
  local d2="$TMP_ROOT/$tc/light_close"
  local d3="$TMP_ROOT/$tc/no_bug_file"
  local d4="$TMP_ROOT/$tc/comment_only_bug_file"

  build_g8_pass_task "$d1" "2" "1" "STANDARD" "DEV"
  printf 'bug_escape_schema_version: 1\n\n## BUG-20261202-01 Open\n- found_stage: REVIEW\n' >"$d1/08-Bug修复记录.md"

  build_g8_pass_task "$d2" "2" "1" "LIGHT" "CLOSE"
  printf 'bug_escape_schema_version: 1\n\n## BUG-20261202-02 Open\n- found_stage: REVIEW\n' >"$d2/08-Bug修复记录.md"

  build_g8_pass_task "$d3" "2" "1" "STANDARD" "CLOSE"

  build_g8_pass_task "$d4" "2" "1" "STANDARD" "CLOSE"
  cat >"$d4/08-Bug修复记录.md" <<'EOF'
# T_G9 Bug 修复记录

bug_escape_schema_version: 1

<!--
## BUG-YYYYMMDD-NN Bug 标题
- found_stage: REVIEW
-->
EOF

  for tdir in "$d1" "$d2" "$d3" "$d4"; do
    run_capture "$CROSS_HARNESS_DIR/scripts/validate-gates.sh" --strict-escape "$tdir"
    [[ "$LAST_RC" -eq 0 && "$LAST_STDOUT" == *"OK G9 缺陷逃逸闭合: N/A"* ]] || {
      fail_case "$tc" "expected OK G9 N/A for $tdir: rc=$LAST_RC stdout=$LAST_STDOUT stderr=$LAST_STDERR"; return
    }
  done

  pass_case "$tc" "G9 N/A for non-CLOSE, LIGHT, missing bug log, and comment-only bug log"
}

tc_022() {
  local tc="TC-022"
  local variants=("21:all_missing" "22:missing_found" "23:blank_found" "24:invalid_found")
  for v in "${variants[@]}"; do
    local num="${v%%:*}"
    local kind="${v#*:}"
    local bug_id="BUG-20261202-${num}"
    local tdir="$TMP_ROOT/$tc/$kind"
    build_g8_pass_task "$tdir" "2" "1" "STANDARD" "CLOSE"
    case "$kind" in
      all_missing)
        cat >"$tdir/08-Bug修复记录.md" <<EOF
bug_escape_schema_version: 1

## $bug_id Missing All
- 现象：未填任何逃逸字段
EOF
        ;;
      missing_found)
        cat >"$tdir/08-Bug修复记录.md" <<EOF
bug_escape_schema_version: 1

## $bug_id Missing Found
- escape_stage: TEST
- prevention_hook: test:ok.sh
EOF
        ;;
      blank_found)
        cat >"$tdir/08-Bug修复记录.md" <<EOF
bug_escape_schema_version: 1

## $bug_id Blank Found
- found_stage:
- escape_stage: TEST
- prevention_hook: test:ok.sh
EOF
        ;;
      invalid_found)
        cat >"$tdir/08-Bug修复记录.md" <<EOF
bug_escape_schema_version: 1

## $bug_id Invalid Found
- found_stage: UNKNOWN
- escape_stage: TEST
- prevention_hook: test:ok.sh
EOF
        ;;
    esac

    run_capture "$CROSS_HARNESS_DIR/scripts/validate-gates.sh" "$tdir"
    [[ "$LAST_RC" -eq 0 && "$LAST_STDOUT" == *"OK G8"* && "$LAST_STDOUT" == *"WARN G9"* && "$LAST_STDOUT" == *"$bug_id"* ]] || {
      fail_case "$tc" "default mode failed for $kind: rc=$LAST_RC stdout=$LAST_STDOUT"; return
    }

    run_capture "$CROSS_HARNESS_DIR/scripts/validate-gates.sh" --strict-escape "$tdir"
    [[ "$LAST_RC" -eq 5 && "$LAST_STDOUT" == *"OK G8"* && "$LAST_STDOUT" == *"FAIL G9"* && "$LAST_STDOUT" == *"$bug_id"* ]] || {
      fail_case "$tc" "strict mode failed for $kind: rc=$LAST_RC stdout=$LAST_STDOUT"; return
    }
  done

  pass_case "$tc" "G9 catches untagged & partially tagged bugs in default WARN and strict FAIL"
}

tc_023() {
  local tc="TC-023"
  local case_dir="$TMP_ROOT/$tc"
  local bin_dir="$case_dir/bin"
  local task_dir="$case_dir/task"
  mkdir -p "$bin_dir"
  cp "$CROSS_HARNESS_DIR/scripts/validate-gates.sh" "$bin_dir/validate-gates.sh"
  chmod +x "$bin_dir/validate-gates.sh"

  build_g8_pass_task "$task_dir" "2" "1" "STANDARD" "CLOSE"
  printf 'bug_escape_schema_version: 1\n\n## BUG-20261202-01 Ok\n- found_stage: DEV\n' >"$task_dir/08-Bug修复记录.md"

  # (a) exit 1
  printf '#!/usr/bin/env bash\nexit 1\n' >"$bin_dir/defect-escape-report.sh"
  chmod +x "$bin_dir/defect-escape-report.sh"
  run_capture "$bin_dir/validate-gates.sh" "$task_dir"
  [[ "$LAST_RC" -eq 5 && "$LAST_STDOUT" == *"OK G8"* && "$LAST_STDOUT" == *"FAIL G9 缺陷逃逸闭合"* && "$LAST_STDERR" == *"G9"* ]] || {
    fail_case "$tc" "(a) analyzer exit 1 must FAIL G9 with exit 5: rc=$LAST_RC stdout=$LAST_STDOUT stderr=$LAST_STDERR"; return
  }

  # (b) corrupt JSON
  printf '#!/usr/bin/env bash\nprintf "{bad"\n' >"$bin_dir/defect-escape-report.sh"
  chmod +x "$bin_dir/defect-escape-report.sh"
  run_capture "$bin_dir/validate-gates.sh" "$task_dir"
  [[ "$LAST_RC" -eq 5 && "$LAST_STDOUT" == *"OK G8"* && "$LAST_STDOUT" == *"FAIL G9 缺陷逃逸闭合"* && "$LAST_STDERR" == *"G9"* ]] || {
    fail_case "$tc" "(b) corrupt JSON must FAIL G9 with exit 5: rc=$LAST_RC stdout=$LAST_STDOUT stderr=$LAST_STDERR"; return
  }

  # (c) wrong field types
  printf '#!/usr/bin/env bash\nprintf '\''{"total_bugs":"oops","entries":null,"unclosed_hooks":[],"invalid_entries":[]}'\''\n' >"$bin_dir/defect-escape-report.sh"
  chmod +x "$bin_dir/defect-escape-report.sh"
  run_capture "$bin_dir/validate-gates.sh" "$task_dir"
  [[ "$LAST_RC" -eq 5 && "$LAST_STDOUT" == *"OK G8"* && "$LAST_STDOUT" == *"FAIL G9 缺陷逃逸闭合"* && "$LAST_STDERR" == *"G9"* ]] || {
    fail_case "$tc" "(c) malformed JSON schema must FAIL G9 with exit 5: rc=$LAST_RC stdout=$LAST_STDOUT stderr=$LAST_STDERR"; return
  }

  pass_case "$tc" "G9 hard-blocks on analyzer/JSON infrastructure failures even in default mode"
}

tc_024() {
  local tc="TC-024"
  local repo="$TMP_ROOT/$tc/repo"
  mkdir -p "$repo/02document" "$repo/docs" "$repo/custom"
  printf '# root\n' >"$repo/ENV_FACTS.md"
  printf '# docs en\n' >"$repo/docs/env-facts.md"
  printf '# docs zh\n' >"$repo/docs/环境事实清单.md"
  printf '# 02document\n' >"$repo/02document/环境事实清单.md"
  printf '# env\n' >"$repo/custom/env.md"
  printf '# cli\n' >"$repo/custom/cli.md"

  local script="$CROSS_HARNESS_DIR/scripts/resolve-env-facts.sh"
  [[ -x "$script" ]] || { fail_case "$tc" "missing executable $script"; return; }

  check_step() {
    local expected_src="$1" expected_rel="$2"
    shift 2
    run_capture "$@"
    [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "$expected_src exit $LAST_RC: $LAST_STDERR"; return 1; }
    python3 - "$LAST_STDOUT" "$expected_src" "$expected_rel" <<'PY'
import json, os, sys
d = json.loads(sys.argv[1])
assert d["schema_version"] == 1
assert d["found"] is True
assert d["source"] == sys.argv[2], f"expected {sys.argv[2]}, got {d['source']}"
assert d["rel_path"] == sys.argv[3], f"expected {sys.argv[3]}, got {d['rel_path']}"
assert os.path.isabs(d["path"]) and d["exists"] is True
PY
  }

  check_step "cli" "custom/cli.md" env CROSS_HARNESS_ENV_FACTS_FILE="custom/env.md" "$script" --repo "$repo" --file "custom/cli.md" --json || return
  check_step "env" "custom/env.md" env CROSS_HARNESS_ENV_FACTS_FILE="custom/env.md" "$script" --repo "$repo" --json || return
  check_step "legacy_02document" "02document/环境事实清单.md" env -u CROSS_HARNESS_ENV_FACTS_FILE "$script" --repo "$repo" --json || return
  rm "$repo/02document/环境事实清单.md"
  check_step "docs_zh" "docs/环境事实清单.md" env -u CROSS_HARNESS_ENV_FACTS_FILE "$script" --repo "$repo" --json || return
  rm "$repo/docs/环境事实清单.md"
  check_step "docs_en" "docs/env-facts.md" env -u CROSS_HARNESS_ENV_FACTS_FILE "$script" --repo "$repo" --json || return
  rm "$repo/docs/env-facts.md"
  check_step "root_en" "ENV_FACTS.md" env -u CROSS_HARNESS_ENV_FACTS_FILE "$script" --repo "$repo" --json || return

  pass_case "$tc" "6-level priority chain verified"
}

tc_025() {
  local tc="TC-025"
  local repo="$TMP_ROOT/$tc/repo"
  mkdir -p "$repo/02document"
  printf '# legacy\n' >"$repo/02document/环境事实清单.md"
  local expected_path
  expected_path="$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$repo/02document/环境事实清单.md")"

  run_capture env -u CROSS_HARNESS_ENV_FACTS_FILE "$CROSS_HARNESS_DIR/scripts/resolve-env-facts.sh" --repo "$repo"
  if [[ "$LAST_RC" -eq 0 && "$LAST_STDOUT" == "$expected_path" ]]; then
    pass_case "$tc" "legacy 02document/环境事实清单.md resolved in text mode"
  else
    fail_case "$tc" "rc=$LAST_RC stdout=$LAST_STDOUT expected=$expected_path"
  fi
}

tc_026() {
  local tc="TC-026"
  local repo="$TMP_ROOT/$tc/repo"
  mkdir -p "$repo/02document" "$repo/docs"
  printf '# legacy\n' >"$repo/02document/环境事实清单.md"
  local script="$CROSS_HARNESS_DIR/scripts/resolve-env-facts.sh"

  for mode in "cli_missing" "env_missing" "cli_dir"; do
    case "$mode" in
      cli_missing)
        run_capture env -u CROSS_HARNESS_ENV_FACTS_FILE "$script" --repo "$repo" --file "missing.md"
        [[ "$LAST_RC" -eq 1 && -z "$LAST_STDOUT" && -n "$LAST_STDERR" ]] || { fail_case "$tc" "$mode text"; return; }
        run_capture env -u CROSS_HARNESS_ENV_FACTS_FILE "$script" --repo "$repo" --file "missing.md" --json
        ;;
      env_missing)
        run_capture env CROSS_HARNESS_ENV_FACTS_FILE="missing.md" "$script" --repo "$repo"
        [[ "$LAST_RC" -eq 1 && -z "$LAST_STDOUT" && -n "$LAST_STDERR" ]] || { fail_case "$tc" "$mode text"; return; }
        run_capture env CROSS_HARNESS_ENV_FACTS_FILE="missing.md" "$script" --repo "$repo" --json
        ;;
      cli_dir)
        run_capture env -u CROSS_HARNESS_ENV_FACTS_FILE "$script" --repo "$repo" --file "docs"
        [[ "$LAST_RC" -eq 1 && -z "$LAST_STDOUT" && -n "$LAST_STDERR" ]] || { fail_case "$tc" "$mode text"; return; }
        run_capture env -u CROSS_HARNESS_ENV_FACTS_FILE "$script" --repo "$repo" --file "docs" --json
        ;;
    esac
    [[ "$LAST_RC" -eq 1 && -n "$LAST_STDERR" ]] || { fail_case "$tc" "$mode json exit"; return; }
    python3 -c 'import json,sys; d=json.loads(sys.argv[1]); assert d["found"] is False and d["path"] is None' "$LAST_STDOUT" || {
      fail_case "$tc" "$mode json payload: $LAST_STDOUT"; return
    }
  done

  pass_case "$tc" "explicit missing/directory paths do not silently fall back"
}

tc_027() {
  local tc="TC-027"
  local repo="$TMP_ROOT/$tc/empty_repo"
  mkdir -p "$repo"
  local script="$CROSS_HARNESS_DIR/scripts/resolve-env-facts.sh"

  run_capture env -u CROSS_HARNESS_ENV_FACTS_FILE "$script" --repo "$repo"
  [[ "$LAST_RC" -eq 1 && -z "$LAST_STDOUT" ]] || { fail_case "$tc" "(a) exit $LAST_RC"; return; }

  run_capture env -u CROSS_HARNESS_ENV_FACTS_FILE "$script" --repo "$repo" --json
  [[ "$LAST_RC" -eq 1 ]] || { fail_case "$tc" "(b) exit $LAST_RC"; return; }
  python3 -c 'import json,sys; d=json.loads(sys.argv[1]); assert d["found"] is False' "$LAST_STDOUT" || { fail_case "$tc" "(b) json"; return; }

  run_capture env -u CROSS_HARNESS_ENV_FACTS_FILE "$script" --repo "$repo" --quiet
  [[ "$LAST_RC" -eq 1 && -z "$LAST_STDOUT" ]] || { fail_case "$tc" "(c) quiet"; return; }

  run_capture "$script" --repo "$TMP_ROOT/$tc/no_such_repo" --json
  [[ "$LAST_RC" -eq 2 && -z "$LAST_STDOUT" && -n "$LAST_STDERR" ]] || { fail_case "$tc" "(d1) nonexistent repo"; return; }

  run_capture "$script" --bogus --json
  [[ "$LAST_RC" -eq 2 && -z "$LAST_STDOUT" && -n "$LAST_STDERR" ]] || { fail_case "$tc" "(d2) unknown arg"; return; }

  pass_case "$tc" "empty repo, --quiet, and exit 2 stdout-empty contracts verified"
}

tc_028() {
  local tc="TC-028"
  local case_tmp="$TMP_ROOT/$tc"
  local repo="$case_tmp/repo"
  mkdir -p "$repo/docs"
  printf 'sentinel-intact' >"$case_tmp/keep-me.txt"
  cat >"$repo/docs/env-facts.md" <<EOF
### EF-001 Danger Delete
- 关键词：clean
- 状态：active
- 验证日期：2026-12-01
- 来源任务：T047
- verify_cmd：\`rm -rf $case_tmp/keep-me.txt\`
- expected：\`\`

### EF-002 Danger Touch
- 关键词：touch
- 状态：active
- 验证日期：2026-12-01
- 来源任务：T047
- verify_cmd：\`touch $case_tmp/must-not-exist\`
- expected：\`\`
EOF

  local script="$CROSS_HARNESS_DIR/scripts/check-env-facts.sh"
  [[ -x "$script" ]] || { fail_case "$tc" "missing executable $script"; return; }
  run_capture "$script" --repo "$repo" --file "$repo/docs/env-facts.md" --today 2026-12-02 --json
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "exit $LAST_RC: $LAST_STDERR"; return; }
  [[ -f "$case_tmp/keep-me.txt" && "$(cat "$case_tmp/keep-me.txt")" == "sentinel-intact" ]] || { fail_case "$tc" "sentinel modified!"; return; }
  [[ ! -e "$case_tmp/must-not-exist" ]] || { fail_case "$tc" "must-not-exist created!"; return; }

  if python3 - "$LAST_STDOUT" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["mode"] == "static"
assert len(d["entries"]) == 2
assert all(e["status"] == "FRESH" and e["verify_state"] == "skipped_safe" for e in d["entries"])
PY
  then
    pass_case "$tc" "safe-by-default static mode executes zero commands"
  else
    fail_case "$tc" "JSON assertion failed: $LAST_STDOUT"
  fi
}

tc_029() {
  local tc="TC-029"
  local case_tmp="$TMP_ROOT/$tc"
  mkdir -p "$case_tmp"
  cat >"$case_tmp/env-facts.md" <<'EOF'
### EF-001 Fresh
- 状态：active
- 验证日期：2026-11-20

### EF-002 Old Date
- 状态：active
- 验证日期：2026-10-01

### EF-003 Manual Stale
- 状态：stale
- 验证日期：2026-12-01
EOF

  run_capture "$CROSS_HARNESS_DIR/scripts/check-env-facts.sh" --file "$case_tmp/env-facts.md" --today 2026-12-02 --stale-days 30 --json
  [[ "$LAST_RC" -eq 3 ]] || { fail_case "$tc" "expected exit 3, got $LAST_RC"; return; }
  if python3 - "$LAST_STDOUT" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["summary"]["fresh"] == 1
assert d["summary"]["stale"] == 2
assert d["summary"]["drift"] == 0
by_id = {e["id"]: e for e in d["entries"]}
assert by_id["EF-001"]["status"] == "FRESH"
assert by_id["EF-002"]["status"] == "STALE"
assert by_id["EF-003"]["status"] == "STALE"
PY
  then
    pass_case "$tc" "STALE date/manual status detection returns exit 3"
  else
    fail_case "$tc" "STALE summary failed: $LAST_STDOUT"
  fi
}

tc_030() {
  local tc="TC-030"
  local case_tmp="$TMP_ROOT/$tc"
  local repo="$case_tmp/repo"
  local mock_bin="$case_tmp/bin"
  mkdir -p "$repo/subdir" "$mock_bin"
  printf 'ok\n' >"$repo/existing.txt"
  git init -q "$repo"
  git -C "$repo" config user.email "t@example.com"
  git -C "$repo" config user.name "T"
  git -C "$repo" add existing.txt
  git -C "$repo" commit -q -m "init"

  cat >"$mock_bin/java" <<'EOF'
#!/usr/bin/env bash
echo 'openjdk version "17.0.9"' >&2
EOF
  cat >"$mock_bin/node" <<'EOF'
#!/usr/bin/env bash
echo 'v20.11.0'
EOF
  chmod +x "$mock_bin/java" "$mock_bin/node"

  cat >"$repo/env-facts.md" <<'EOF'
### EF-001 Python
- 状态：active
- 验证日期：2026-12-01
- verify_cmd：`python3 --version`
- expected：`Python 3.`

### EF-002 Java
- 状态：active
- 验证日期：2026-12-01
- verify_cmd：`java -version`
- expected：`17.0.9`

### EF-003 Node
- 状态：active
- 验证日期：2026-12-01
- verify_cmd：`node -v`
- expected：`v20.11.0`

### EF-004 Git Top
- 状态：active
- 验证日期：2026-12-01
- verify_cmd：`git rev-parse --show-toplevel`
- expected：``

### EF-005 Git Branch
- 状态：active
- 验证日期：2026-12-01
- verify_cmd：`git branch --show-current`
- expected：``

### EF-006 Git Status
- 状态：active
- 验证日期：2026-12-01
- verify_cmd：`git status --short`
- expected：``

### EF-007 Test File
- 状态：active
- 验证日期：2026-12-01
- verify_cmd：`test -f existing.txt`
- expected：``

### EF-008 Test Dir
- 状态：active
- 验证日期：2026-12-01
- verify_cmd：`test -d subdir`
- expected：``
EOF

  run_capture env PATH="$mock_bin:$PATH" "$CROSS_HARNESS_DIR/scripts/check-env-facts.sh" --repo "$repo" --file "$repo/env-facts.md" --run-checks --today 2026-12-02 --json
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "exit $LAST_RC stdout=$LAST_STDOUT stderr=$LAST_STDERR"; return; }
  if python3 - "$LAST_STDOUT" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["mode"] == "run-checks"
assert d["summary"]["total"] == 8
assert d["summary"]["fresh"] == 8
assert all(e["status"] == "FRESH" and e["verify_state"] == "verified" for e in d["entries"]), d["entries"]
PY
  then
    pass_case "$tc" "template backticks + A/B/C read-only whitelist + stderr merge verified"
  else
    fail_case "$tc" "whitelist positive verification failed: $LAST_STDOUT"
  fi
}

tc_031() {
  local tc="TC-031"
  local case_tmp="$TMP_ROOT/$tc"
  local repo="$case_tmp/repo"
  mkdir -p "$repo"
  cat >"$repo/env-facts.md" <<'EOF'
### EF-001 Missing File
- 状态：active
- 验证日期：2026-12-01
- verify_cmd：`test -f no_such_file`

### EF-002 Expected Mismatch
- 状态：active
- 验证日期：2026-12-01
- verify_cmd：`python3 --version`
- expected：`Python 99.9`

### EF-003 Both Stale And Drift
- 状态：active
- 验证日期：2026-01-01
- verify_cmd：`test -f no_such_file`
EOF

  run_capture "$CROSS_HARNESS_DIR/scripts/check-env-facts.sh" --repo "$repo" --file "$repo/env-facts.md" --run-checks --today 2026-12-02 --json
  [[ "$LAST_RC" -eq 1 ]] || { fail_case "$tc" "expected exit 1, got $LAST_RC"; return; }
  if python3 - "$LAST_STDOUT" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["summary"]["drift"] == 3
assert all(e["status"] == "DRIFT" and e["verify_state"] == "failed" for e in d["entries"]), d["entries"]
PY
  then
    pass_case "$tc" "DRIFT beats STALE and detects nonzero/mismatch"
  else
    fail_case "$tc" "DRIFT priority failed: $LAST_STDOUT"
  fi
}

tc_032() {
  local tc="TC-032"
  local case_tmp="$TMP_ROOT/$tc"
  local repo="$case_tmp/repo"
  mkdir -p "$repo"
  cat >"$repo/env-facts.md" <<EOF
### EF-001 Semicolon
- 验证日期：2026-12-01
- verify_cmd：python3 --version; touch $case_tmp/pwn1

### EF-002 Pipe
- 验证日期：2026-12-01
- verify_cmd：python3 --version | cat

### EF-003 CmdSubst
- 验证日期：2026-12-01
- verify_cmd：python3 \$(touch $case_tmp/pwn2)

### EF-004 Redirect
- 验证日期：2026-12-01
- verify_cmd：python3 --version > $case_tmp/pwn3

### EF-005 Double Backtick
- 验证日期：2026-12-01
- verify_cmd：\`\`python3 --version\`\`

### EF-006 Embedded Backtick
- 验证日期：2026-12-01
- verify_cmd：\`python3 --version \`touch $case_tmp/pwn4\`\`
EOF

  run_capture "$CROSS_HARNESS_DIR/scripts/check-env-facts.sh" --repo "$repo" --file "$repo/env-facts.md" --run-checks --today 2026-12-02 --json
  [[ "$LAST_RC" -eq 1 ]] || { fail_case "$tc" "expected exit 1, got $LAST_RC"; return; }
  for p in pwn1 pwn2 pwn3 pwn4; do
    [[ ! -e "$case_tmp/$p" ]] || { fail_case "$tc" "side effect $p created!"; return; }
  done
  if python3 - "$LAST_STDOUT" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["summary"]["blocked_unsafe"] == 6, d["summary"]
assert all(e["status"] == "BLOCKED_UNSAFE" and e["verify_state"] == "blocked" for e in d["entries"]), d["entries"]
PY
  then
    pass_case "$tc" "metacharacters and embedded/double backticks blocked with zero side effects"
  else
    fail_case "$tc" "metacharacter blocking failed: $LAST_STDOUT"
  fi
}

tc_033() {
  local tc="TC-033"
  local case_tmp="$TMP_ROOT/$tc"
  local repo="$case_tmp/repo"
  mkdir -p "$repo"
  printf 'intact' >"$case_tmp/keep.txt"
  cat >"$repo/env-facts.md" <<EOF
### EF-001 Touch
- 验证日期：2026-12-01
- verify_cmd：touch $case_tmp/pwn_touch

### EF-002 Rg Pre
- 验证日期：2026-12-01
- verify_cmd：rg --pre sh pattern

### EF-003 Rm
- 验证日期：2026-12-01
- verify_cmd：rm -rf $case_tmp/keep.txt

### EF-004 Curl
- 验证日期：2026-12-01
- verify_cmd：curl https://example.com

### EF-005 Python Eval
- 验证日期：2026-12-01
- verify_cmd：python3 -c "print(1)"

### EF-006 Node Eval
- 验证日期：2026-12-01
- verify_cmd：node -e "1"

### EF-007 Bash C
- 验证日期：2026-12-01
- verify_cmd：bash -c "echo 1"

### EF-008 Git -c
- 验证日期：2026-12-01
- verify_cmd：git -c core.pager=cat status --short

### EF-009 Git Reset
- 验证日期：2026-12-01
- verify_cmd：git reset --hard
EOF

  local script="$CROSS_HARNESS_DIR/scripts/check-env-facts.sh"
  run_capture "$script" --repo "$repo" --file "$repo/env-facts.md" --run-checks --today 2026-12-02 --json
  [[ "$LAST_RC" -eq 1 ]] || { fail_case "$tc" "(a) expected exit 1, got $LAST_RC"; return; }
  [[ "$(cat "$case_tmp/keep.txt")" == "intact" && ! -e "$case_tmp/pwn_touch" ]] || { fail_case "$tc" "sentinel violated"; return; }
  python3 - "$LAST_STDOUT" <<'PY' || { fail_case "$tc" "(a) json assertion failed"; return; }
import json, sys
d = json.loads(sys.argv[1])
assert d["summary"]["blocked_unsafe"] == 9, d["summary"]
assert all(e["status"] == "BLOCKED_UNSAFE" and e["verify_state"] == "blocked" for e in d["entries"])
PY

  run_capture "$script" --allow-cmd touch --file "$repo/env-facts.md" --run-checks --json
  [[ "$LAST_RC" -eq 2 && -z "$LAST_STDOUT" && "$LAST_STDERR" == *"--allow-cmd"* ]] || {
    fail_case "$tc" "(b) --allow-cmd must be rejected with exit 2 and empty stdout: rc=$LAST_RC stderr=$LAST_STDERR"; return
  }

  pass_case "$tc" "minimal argv whitelist rejects unsafe cmds/flags and --allow-cmd removed"
}

tc_034() {
  local tc="TC-034"
  local case_tmp="$TMP_ROOT/$tc"
  local repo="$case_tmp/repo"
  mkdir -p "$repo/secrets"
  printf 'outside\n' >"$case_tmp/outside.txt"
  printf 'KEY=1\n' >"$repo/.env"
  printf 'PRIV\n' >"$repo/secrets/id_rsa"
  ln -s "$case_tmp/outside.txt" "$repo/escape-link.txt"
  ln -s ".env" "$repo/alias.txt"

  cat >"$repo/env-facts.md" <<'EOF'
### EF-001 Abs File
- 验证日期：2026-12-01
- verify_cmd：`test -f /etc/hosts`

### EF-002 DotDot
- 验证日期：2026-12-01
- verify_cmd：`test -f ../outside.txt`

### EF-003 Symlink Escape
- 验证日期：2026-12-01
- verify_cmd：`test -f escape-link.txt`

### EF-004 Abs Dir
- 验证日期：2026-12-01
- verify_cmd：`test -d /tmp`

### EF-005 DotEnv
- 验证日期：2026-12-01
- verify_cmd：`test -f .env`

### EF-006 SSH Key
- 验证日期：2026-12-01
- verify_cmd：`test -f secrets/id_rsa`

### EF-007 Symlink To Sensitive
- 验证日期：2026-12-01
- verify_cmd：`test -f alias.txt`
EOF

  run_capture "$CROSS_HARNESS_DIR/scripts/check-env-facts.sh" --repo "$repo" --file "$repo/env-facts.md" --run-checks --today 2026-12-02 --json
  [[ "$LAST_RC" -eq 1 ]] || { fail_case "$tc" "expected exit 1, got $LAST_RC"; return; }
  if python3 - "$LAST_STDOUT" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["summary"]["blocked_unsafe"] == 7, d["summary"]
assert all(e["status"] == "BLOCKED_UNSAFE" and e["verify_state"] == "blocked" for e in d["entries"])
PY
  then
    pass_case "$tc" "test -f|-d blocks abs paths, .., symlink escapes, and sensitive files"
  else
    fail_case "$tc" "path guard failed: $LAST_STDOUT"
  fi
}

tc_035() {
  local tc="TC-035"
  local case_tmp="$TMP_ROOT/$tc"
  local repo="$case_tmp/repo"
  local mock_bin="$case_tmp/bin"
  mkdir -p "$repo" "$mock_bin"

  cat >"$mock_bin/node" <<'EOF'
#!/usr/bin/env bash
sleep 5
EOF
  cat >"$mock_bin/go" <<'EOF'
#!/usr/bin/env bash
printf 'AWS=%s TOK=%s PATH_SET=%s\n' "${AWS_SECRET_ACCESS_KEY:-UNSET}" "${API_TOKEN:-UNSET}" "${PATH:+YES}"
EOF
  chmod +x "$mock_bin/node" "$mock_bin/go"

  cat >"$repo/timeout.md" <<'EOF'
### EF-001 Slow Node
- 验证日期：2026-12-01
- verify_cmd：`node -v`
EOF
  cat >"$repo/envcheck.md" <<'EOF'
### EF-002 Clean Env
- 验证日期：2026-12-01
- verify_cmd：`go version`
- expected：`AWS=UNSET TOK=UNSET PATH_SET=YES`
EOF

  local start_ts end_ts elapsed
  start_ts="$(python3 -c 'import time; print(int(time.time()))')"
  run_capture env PATH="$mock_bin:$PATH" "$CROSS_HARNESS_DIR/scripts/check-env-facts.sh" --repo "$repo" --file "$repo/timeout.md" --run-checks --timeout 1 --today 2026-12-02 --json
  end_ts="$(python3 -c 'import time; print(int(time.time()))')"
  elapsed=$((end_ts - start_ts))
  [[ "$LAST_RC" -eq 1 && "$elapsed" -le 3 ]] || { fail_case "$tc" "(a) timeout rc=$LAST_RC elapsed=${elapsed}s"; return; }
  python3 -c 'import json,sys; d=json.loads(sys.argv[1]); assert d["entries"][0]["status"]=="DRIFT" and d["entries"][0]["verify_state"]=="timeout"' "$LAST_STDOUT" || {
    fail_case "$tc" "(a) timeout json: $LAST_STDOUT"; return
  }

  run_capture env PATH="$mock_bin:$PATH" AWS_SECRET_ACCESS_KEY="secret123" API_TOKEN="tok456" \
    "$CROSS_HARNESS_DIR/scripts/check-env-facts.sh" --repo "$repo" --file "$repo/envcheck.md" --run-checks --today 2026-12-02 --json
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "(b) env scrub rc=$LAST_RC stdout=$LAST_STDOUT"; return; }
  python3 - "$LAST_STDOUT" <<'PY' || { fail_case "$tc" "(b) env scrub leaked secret"; return; }
import json, sys
raw = sys.argv[1]
assert "secret123" not in raw and "tok456" not in raw
d = json.loads(raw)
assert d["entries"][0]["status"] == "FRESH"
PY

  pass_case "$tc" "process-group timeout kill & sensitive env scrubbing verified"
}

tc_036() {
  local tc="TC-036"
  local case_tmp="$TMP_ROOT/$tc"
  local repo="$case_tmp/repo"
  mkdir -p "$repo/docs"
  cat >"$repo/docs/env-facts.md" <<'EOF'
### EF-001 Java Build
- 关键词：build, java
- 状态：active
- 验证日期：2026-12-01

### EF-002 MySQL DB
- 关键词：db, mysql
- 状态：active
- 验证日期：2026-01-01
EOF

  run_capture env -u CROSS_HARNESS_ENV_FACTS_FILE "$CROSS_HARNESS_DIR/scripts/check-env-facts.sh" --repo "$repo" --keyword build --today 2026-12-02 --json
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "exit $LAST_RC: $LAST_STDERR"; return; }
  if python3 - "$LAST_STDOUT" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
assert d["schema_version"] == 1
assert d["file"].endswith("/docs/env-facts.md")
assert d["mode"] == "static"
assert d["summary"]["total"] == 1 and d["summary"]["fresh"] == 1
assert [e["id"] for e in d["entries"]] == ["EF-001"]
PY
  then
    pass_case "$tc" "auto-resolve + keyword filter passed"
  else
    fail_case "$tc" "auto-resolve/keyword failed: $LAST_STDOUT"
  fi
}

tc_037() {
  local tc="TC-037"
  local case_tmp="$TMP_ROOT/$tc"
  mkdir -p "$case_tmp"
  cat >"$case_tmp/env-facts.md" <<'EOF'
<!--
### EF-999 Commented Out
- 验证日期：2026-12-01
-->

```markdown
### EF-998 Fenced Out
- 验证日期：2026-12-01
```

### EF-001 Missing Date
- 关键词：env
- 状态：active
EOF

  local script="$CROSS_HARNESS_DIR/scripts/check-env-facts.sh"
  run_capture "$script" --file "$case_tmp/env-facts.md" --today 2026-12-02 --json
  [[ "$LAST_RC" -eq 3 ]] || { fail_case "$tc" "(a) expected exit 3, got $LAST_RC"; return; }
  python3 -c 'import json,sys; d=json.loads(sys.argv[1]); assert d["summary"]["total"]==1 and d["entries"][0]["id"]=="EF-001" and d["entries"][0]["status"]=="STALE"' "$LAST_STDOUT" || {
    fail_case "$tc" "(a) json: $LAST_STDOUT"; return
  }

  run_capture "$script" --file "$case_tmp/nonexistent.md" --json
  [[ "$LAST_RC" -eq 2 && -z "$LAST_STDOUT" && -n "$LAST_STDERR" ]] || { fail_case "$tc" "(b1) missing file exit 2 empty stdout"; return; }

  run_capture "$script" --file "$case_tmp/env-facts.md" --timeout 99 --json
  [[ "$LAST_RC" -eq 2 && -z "$LAST_STDOUT" && -n "$LAST_STDERR" ]] || { fail_case "$tc" "(b2) illegal timeout exit 2 empty stdout"; return; }

  pass_case "$tc" "comment/fence ignore, missing date STALE, and exit 2 error contract passed"
}

tc_038() {
  local tc="TC-038"
  local task_dir="$TMP_ROOT/$tc/task"
  build_g8_pass_task "$task_dir" "2" "1" "STANDARD" "CLOSE"
  printf 'bug_escape_schema_version: 1\n\n## BUG-20261202-01 Ok\n- found_stage: DEV\n' >"$task_dir/08-Bug修复记录.md"

  if [[ -e "$CROSS_HARNESS_DIR/scripts/render-metrics.sh" ]]; then
    fail_case "$tc" "OUT-1 violation: render-metrics.sh exists"
    return
  fi
  for p in "$CROSS_HARNESS_DIR/gates" "$CROSS_HARNESS_DIR/trackers" \
           "$REPO_ROOT/.cross-harness.yaml"; do
    if [[ -e "$p" ]]; then
      fail_case "$tc" "OUT-2 violation: forbidden path $p exists"
      return
    fi
  done

  local resolve_script="$CROSS_HARNESS_DIR/scripts/resolve-env-facts.sh"
  [[ -f "$resolve_script" ]] || { fail_case "$tc" "missing $resolve_script"; return; }
  if python3 - "$resolve_script" <<'PY'
import sys
src = open(sys.argv[1], encoding="utf-8").read()
for forbidden in ("yaml.safe_load", ".cross-harness.yaml", "configparser"):
    assert forbidden not in src, f"resolve-env-facts.sh contains forbidden config parser token {forbidden}"
PY
  then
    :
  else
    fail_case "$tc" "OUT-2 violation in resolve-env-facts.sh"
    return
  fi

  # Run scripts and confirm no events.jsonl created anywhere in task_dir or CROSS_HARNESS_DIR
  run_capture "$CROSS_HARNESS_DIR/scripts/validate-gates.sh" "$task_dir"
  [[ "$LAST_RC" -eq 0 ]] || { fail_case "$tc" "validate-gates run failed"; return; }
  if [[ -e "$task_dir/evidence/events.jsonl" || -e "$task_dir/events.jsonl" ]]; then
    fail_case "$tc" "OUT-1 violation: events.jsonl created"
    return
  fi
  for s in defect-escape-report.sh check-env-facts.sh resolve-env-facts.sh validate-gates.sh; do
    if grep -q 'events\.jsonl' "$CROSS_HARNESS_DIR/scripts/$s"; then
      fail_case "$tc" "OUT-1 violation: $s references events.jsonl"
      return
    fi
  done

  pass_case "$tc" "OUT-1 and OUT-2 scope boundaries intact"
}

main() {
  local cases=(
    tc_001 tc_002 tc_003 tc_004 tc_005 tc_006 tc_007 tc_008 tc_009 tc_010
    tc_011 tc_012 tc_013 tc_014 tc_015 tc_016 tc_017 tc_018 tc_019 tc_020
    tc_021 tc_022 tc_023 tc_024 tc_025 tc_026 tc_027 tc_028 tc_029 tc_030
    tc_031 tc_032 tc_033 tc_034 tc_035 tc_036 tc_037 tc_038
  )
  for fn in "${cases[@]}"; do
    "$fn"
  done
  printf '\nSUMMARY: %d passed, %d failed\n' "$PASSED" "$FAILURES"
  [[ "$FAILURES" -eq 0 ]]
}

main "$@"
