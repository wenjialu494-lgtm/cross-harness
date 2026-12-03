#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: stop-workers.sh [--implementer <handle>] [--reviewer <handle>] [--terminal <handle> ...]

Closes one or more explicitly supplied worker terminals. It does not reset orchestration state or modify files.
EOF
}

implementer=""
reviewer=""
terminals=()

while [[ $# -gt 0 ]]; do
  case "$1" in
    --implementer) implementer="$2"; shift 2 ;;
    --reviewer) reviewer="$2"; shift 2 ;;
    --terminal) terminals+=("$2"); shift 2 ;;
    --help|-h) usage; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
done

if [[ -z "$implementer" && -z "$reviewer" && "${#terminals[@]}" -eq 0 ]]; then
  usage >&2
  exit 2
fi

tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT

if [[ -n "$implementer" ]]; then
  orca terminal close --terminal "$implementer" --json >"$tmp_dir/implementer.json"
fi
if [[ -n "$reviewer" ]]; then
  orca terminal close --terminal "$reviewer" --json >"$tmp_dir/reviewer.json"
fi
idx=0
for handle in "${terminals[@]}"; do
  orca terminal close --terminal "$handle" --json >"$tmp_dir/terminal_${idx}.json"
  idx=$((idx + 1))
done

python3 - "$tmp_dir" "$idx" <<'PY'
import json
import pathlib
import sys

root = pathlib.Path(sys.argv[1])
count = int(sys.argv[2])
result = {}
for key in ("implementer", "reviewer"):
    path = root / f"{key}.json"
    if path.exists():
        result[key] = json.loads(path.read_text())
if count > 0:
    result["terminals"] = [json.loads((root / f"terminal_{i}.json").read_text()) for i in range(count)]
print(json.dumps(result, ensure_ascii=False, indent=2))
PY
