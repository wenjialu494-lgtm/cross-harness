#!/usr/bin/env bash
# python-pytest.sh — Plugin Gate: *.py diff 时的可执行 pytest/unittest 实测通过证据校验
# Exit codes: 0=OK, 10=N/A, 11=WARN, 5=FAIL, 2=usage error
set -euo pipefail

task_dir=""
repo=""
base=""
diff_file=""
strict_diff="0"
tier=""
stage=""
strict_escape="0"
gates_manifest=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --task-dir) task_dir="${2:-}"; shift 2 ;;
    --repo) repo="${2:-}"; shift 2 ;;
    --base) base="${2:-}"; shift 2 ;;
    --diff-file) diff_file="${2:-}"; shift 2 ;;
    --strict-diff) strict_diff="${2:-0}"; shift 2 ;;
    --tier) tier="${2:-}"; shift 2 ;;
    --stage) stage="${2:-}"; shift 2 ;;
    --strict-escape) strict_escape="${2:-0}"; shift 2 ;;
    --gates-manifest) gates_manifest="${2:-}"; shift 2 ;;
    -h|--help)
      echo "Usage: python-pytest.sh --task-dir <dir> [--repo <dir>] [--base <ref>] [--diff-file <file>] [--strict-diff 0|1] [--tier <t>] [--stage <s>] [--strict-escape 0|1] [--gates-manifest <file>]"
      exit 0 ;;
    *)
      echo "Unknown option: $1" >&2
      exit 2 ;;
  esac
done

if [[ -z "$repo" || -z "$base" ]]; then
  echo "OK python-pytest Python测试证据: N/A（未提供 --repo/--base）"
  exit 10
fi

diff_files=""
if [[ -n "$diff_file" && -f "$diff_file" ]]; then
  diff_files="$(cat "$diff_file")"
else
  diff_files="$(git -C "$repo" diff --name-only "$base"...HEAD 2>/dev/null || true)"
fi

if ! printf '%s\n' "$diff_files" | grep -qE '\.py$'; then
  echo "OK python-pytest Python测试证据: N/A（diff 未触及 *.py）"
  exit 10
fi

yaml_scalar() {
  local key="$1" file="$2"
  awk -F': *' -v k="$key" '
    $1 == k {
      val = substr($0, index($0, ":") + 1)
      sub(/[[:space:]]*#.*/, "", val)
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", val)
      print val
      exit
    }
  ' "$file" 2>/dev/null || true
}

if [[ -z "$gates_manifest" && -n "$task_dir" && -f "$task_dir/task_plan.md" ]]; then
  task_id="$(yaml_scalar task_id "$task_dir/task_plan.md")"
  for candidate in \
    "$task_dir/evidence/gates.json" \
    "${task_id:+$task_dir/outputs/$task_id/evidence/gates.json}" \
    "${repo:+${task_id:+$repo/outputs/$task_id/evidence/gates.json}}" \
    "${task_id:+$PWD/outputs/$task_id/evidence/gates.json}"; do
    if [[ -n "$candidate" && -f "$candidate" ]]; then
      gates_manifest="$candidate"
      break
    fi
  done
fi

exec python3 - "$task_dir" "$gates_manifest" <<'PY'
import json
import os
import re
import sys

task_dir = sys.argv[1]
gates_manifest = sys.argv[2]

if gates_manifest and os.path.isfile(gates_manifest):
    try:
        data = json.load(open(gates_manifest, encoding="utf-8"))
    except Exception as exc:
        sys.stdout.write(f"FAIL python-pytest Python测试证据: gates.json 解析失败：{exc}\n")
        sys.exit(5)
    if isinstance(data, dict):
        for key in ("python_pytest", "pytest"):
            obj = data.get(key)
            if isinstance(obj, dict):
                status = str(obj.get("status", "")).strip().lower()
                cmd = str(obj.get("command", "")).strip()
                ec = obj.get("exit_code")
                if status != "pass":
                    sys.stdout.write(
                        f"FAIL python-pytest Python测试证据: gates.json {key} 校验失败：status={status or '<empty>'}（期望 pass）\n"
                    )
                    sys.exit(5)
                if not cmd or not re.search(r"\b(pytest|unittest)\b", cmd, re.I):
                    sys.stdout.write(
                        f"FAIL python-pytest Python测试证据: gates.json {key} 校验失败：command 必须包含可执行 pytest 或 unittest 调用\n"
                    )
                    sys.exit(5)
                if type(ec) is not int or ec != 0:
                    sys.stdout.write(
                        f"FAIL python-pytest Python测试证据: gates.json {key} 校验失败：exit_code={ec if ec is not None else '<missing>'}（期望 0）\n"
                    )
                    sys.exit(5)
                sys.stdout.write(f"OK python-pytest Python测试证据: gates.json {key} 校验通过\n")
                sys.exit(0)

candidates = []
if task_dir and os.path.isdir(task_dir):
    rec = os.path.join(task_dir, "06-过程记录.md")
    if not os.path.isfile(rec):
        rec = os.path.join(task_dir, "05-过程记录.md")
    if os.path.isfile(rec):
        candidates.append((os.path.basename(rec), rec))
    ev_dir = os.path.join(task_dir, "evidence")
    if os.path.isdir(ev_dir):
        for fn in sorted(os.listdir(ev_dir)):
            if fn == "events.jsonl":
                continue
            if fn.endswith((".txt", ".log", ".md", ".json")):
                fp = os.path.join(ev_dir, fn)
                if os.path.isfile(fp):
                    candidates.append((f"evidence/{fn}", fp))

RE_PYTEST_CMD = re.compile(
    r"(?:^|[`$|;\s])(?:uv\s+run\s+|poetry\s+run\s+|\.venv/bin/|python3?\s+-m\s+)?pytest\b"
)
RE_PYTEST_PASS = re.compile(r"\b[1-9][0-9]*\s+passed\b")
RE_PYTEST_BAD = re.compile(r"(?:\b[1-9][0-9]*\s+(?:failed|errors?)\b|\bFAILED\b)")

RE_UNITTEST_CMD = re.compile(r"(?:^|[`$|;\s])python3?\s+-m\s+unittest\b")
RE_UNITTEST_RAN = re.compile(r"Ran\s+[1-9][0-9]*\s+tests?\s+in\s+")
RE_UNITTEST_OK = re.compile(r"\bOK\b")
RE_UNITTEST_BAD = re.compile(r"\bFAILED\b")


def has_valid_evidence(text):
    lines = text.splitlines()
    n = len(lines)
    for i, line in enumerate(lines):
        if RE_PYTEST_CMD.search(line):
            win_end = min(n, i + 81)
            for j in range(i + 1, win_end):
                if j > i + 1 and (RE_PYTEST_CMD.search(lines[j]) or RE_UNITTEST_CMD.search(lines[j])):
                    break
                if RE_PYTEST_PASS.search(lines[j]):
                    slice_text = "\n".join(lines[i + 1 : j + 1])
                    if not RE_PYTEST_BAD.search(slice_text):
                        return True
        if RE_UNITTEST_CMD.search(line):
            win_end = min(n, i + 81)
            for j in range(i + 1, win_end):
                if j > i + 1 and (RE_PYTEST_CMD.search(lines[j]) or RE_UNITTEST_CMD.search(lines[j])):
                    break
                if RE_UNITTEST_RAN.search(lines[j]):
                    ok_end = min(n, j + 11)
                    for k in range(j + 1, ok_end):
                        if RE_UNITTEST_OK.search(lines[k]):
                            slice_text = "\n".join(lines[i + 1 : k + 1])
                            if not RE_UNITTEST_BAD.search(slice_text):
                                return True
    return False


for label, path in candidates:
    try:
        content = open(path, "rb").read().decode("utf-8", errors="replace")
    except OSError:
        continue
    if has_valid_evidence(content):
        sys.stdout.write(
            f"OK python-pytest Python测试证据: 可执行 pytest/unittest 实测通过证据存在 ({label})\n"
        )
        sys.exit(0)

sys.stdout.write(
    "FAIL python-pytest Python测试证据: diff 触及 *.py，但缺少可执行的 pytest/unittest 实测通过证据\n"
)
sys.exit(5)
PY
