#!/usr/bin/env bash
# cross-harness-orca scope 机械护栏（PreToolUse hook，Claude worker 专用）
#
# 输入：stdin 为 PreToolUse 的 hook JSON（含 tool_name / tool_input.file_path）
# 行为：worker 工作目录（cwd）存在 .orca-scope.json 时，Edit/Write/NotebookEdit 的
#       file_path 必须命中其中任一 pattern，否则 exit 2 硬阻断。
#       无 .orca-scope.json 时放行（该 hook 只对显式声明 scope 的 dispatch 生效）。
#
# .orca-scope.json 格式：
#   {"allowed": ["app/graph/", "app/routers/smart_match.py", "outputs/", "REVIEW_FINDINGS.json"]}
# pattern 规则：以 / 结尾 = 目录前缀；其余按 shell glob（fnmatch）。
set -euo pipefail

input="$(cat)"
file_path="$(python3 -c '
import json, sys
ti = json.loads(sys.stdin.read()).get("tool_input", {})
print(ti.get("file_path") or ti.get("notebook_path") or "")
' <<<"$input")"
[[ -z "$file_path" ]] && exit 0  # 非文件写入类调用（理论上 matcher 已过滤，防御）

if [[ -n "${ORCA_SCOPE_FILE:-}" ]]; then
  scope_file="$ORCA_SCOPE_FILE"
  if [[ ! -f "$scope_file" ]]; then
    echo "SCOPE GUARD: 指定的 ORCA_SCOPE_FILE 不存在: ${scope_file}（fail-closed）" >&2
    exit 2
  fi
else
  scope_file="$PWD/.orca-scope.json"
  [[ ! -f "$scope_file" ]] && exit 0  # 未声明 scope，放行
fi

python3 - "$file_path" "$scope_file" <<'PY'
import fnmatch
import json
import os
import sys

file_path, scope_file = sys.argv[1], sys.argv[2]
allowed = json.load(open(scope_file, encoding="utf-8"))["allowed"]

# 统一解析软链并转为相对路径匹配（基准 = scope 文件所在目录，即 worktree 根）。
# 相对路径与绝对路径一律经过 realpath，阻断 ../ 穿越与软链逃逸。
base = os.path.realpath(os.path.dirname(os.path.abspath(scope_file)))
raw_fp = file_path if os.path.isabs(file_path) else os.path.join(base, file_path)
fp = os.path.realpath(raw_fp)
try:
    rel = os.path.relpath(fp, base)
except ValueError:
    rel = file_path

if rel == ".." or rel.startswith("../") or os.path.isabs(rel):
    print(f"SCOPE GUARD: {rel} 越出 worktree 根目录（.orca-scope.json）。"
          f"如确需修改，请通过 Orca 向 coordinator 申请扩大 scope，不要绕行。", file=sys.stderr)
    sys.exit(2)

for pattern in allowed:
    if pattern.endswith("/") and (rel + "/").startswith(pattern):
        sys.exit(0)
    if fnmatch.fnmatch(rel, pattern):
        sys.exit(0)

print(f"SCOPE GUARD: {rel} 不在 dispatch 允许的范围内（.orca-scope.json）。"
      f"如确需修改，请通过 Orca 向 coordinator 申请扩大 scope，不要绕行。", file=sys.stderr)
sys.exit(2)
PY
