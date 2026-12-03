#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: status.sh [--worktree <selector>]

Emits a read-only JSON snapshot of Orca runtime, tasks, gates, and terminals.
EOF
}

worktree="active"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --worktree) worktree="$2"; shift 2 ;;
    --help|-h) usage; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
done

tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT

orca status --json >"$tmp_dir/runtime.json"
orca orchestration task-list --json >"$tmp_dir/tasks.json"
orca orchestration gate-list --json >"$tmp_dir/gates.json"
orca terminal list --worktree "$worktree" --json >"$tmp_dir/terminals.json"

python3 - "$tmp_dir" <<'PY'
import json
import pathlib
import sys

root = pathlib.Path(sys.argv[1])
result = {}
for name in ("runtime", "tasks", "gates", "terminals"):
    result[name] = json.loads((root / f"{name}.json").read_text())
print(json.dumps(result, ensure_ascii=False, indent=2))
PY
