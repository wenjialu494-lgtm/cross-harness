#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

usage() {
  cat <<'EOF'
Usage: dispatch-task.sh --task <task-id> --terminal <handle> [--coordinator <handle>] [--run <run-id>] [--idle-timeout-ms <n>] [--verify-timeout-ms <n>] [--task-dir <dir>] [--role <role>] [--stage <stage>] [--task-id <id>]

派单防御：
1. 派单前等待终端 tui-idle（默认 60000ms），超时 exit 2 不发任务（宁可明确失败，不可静默被吞）
2. 派单后 15s 内（默认 15000ms）验证任务 id 出现在终端输出，未出现 exit 3 报错
EOF
}

task_id=""
terminal_handle=""
coordinator_handle=""
run_id=""
idle_timeout_ms=60000
verify_timeout_ms=15000
task_dir="${CROSS_HARNESS_TASK_DIR:-}"
event_role=""
event_stage=""
event_task_id=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --task) [[ $# -ge 2 ]] || { echo "missing value for --task" >&2; exit 2; }; task_id="$2"; shift 2 ;;
    --terminal) [[ $# -ge 2 ]] || { echo "missing value for --terminal" >&2; exit 2; }; terminal_handle="$2"; shift 2 ;;
    --coordinator) [[ $# -ge 2 ]] || { echo "missing value for --coordinator" >&2; exit 2; }; coordinator_handle="$2"; shift 2 ;;
    --run) [[ $# -ge 2 ]] || { echo "missing value for --run" >&2; exit 2; }; run_id="$2"; shift 2 ;;
    --idle-timeout-ms) [[ $# -ge 2 ]] || { echo "missing value for --idle-timeout-ms" >&2; exit 2; }; idle_timeout_ms="$2"; shift 2 ;;
    --verify-timeout-ms) [[ $# -ge 2 ]] || { echo "missing value for --verify-timeout-ms" >&2; exit 2; }; verify_timeout_ms="$2"; shift 2 ;;
    --task-dir) [[ $# -ge 2 ]] || { echo "missing value for --task-dir" >&2; exit 2; }; task_dir="$2"; shift 2 ;;
    --role) [[ $# -ge 2 ]] || { echo "missing value for --role" >&2; exit 2; }; event_role="$2"; shift 2 ;;
    --stage) [[ $# -ge 2 ]] || { echo "missing value for --stage" >&2; exit 2; }; event_stage="$2"; shift 2 ;;
    --task-id) [[ $# -ge 2 ]] || { echo "missing value for --task-id" >&2; exit 2; }; event_task_id="$2"; shift 2 ;;
    --help|-h) usage; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
done

[[ -n "$task_id" && -n "$terminal_handle" ]] || { usage >&2; exit 2; }

python3 "$SCRIPT_DIR/../../../scripts/task_gate.py" --repo "$PWD" --task-id "$event_task_id"

# 1. 派单前等 idle：防止 TUI 启动竞态期注入被吞（更新弹窗/启动屏会吃掉 dispatch 文本）
if ! orca terminal wait --terminal "$terminal_handle" --for tui-idle --timeout-ms "$idle_timeout_ms" --json >/dev/null 2>&1; then
  echo "ERROR: terminal $terminal_handle did not reach tui-idle within ${idle_timeout_ms}ms; task NOT dispatched (exit 2). 检查终端状态后重试。" >&2
  exit 2
fi

command=(orca orchestration dispatch --task "$task_id" --to "$terminal_handle" --inject --json)
[[ -n "$coordinator_handle" ]] && command+=(--from "$coordinator_handle")
[[ -n "$run_id" ]] && command+=(--run "$run_id")

dispatch_out="$("${command[@]}")"
if [[ -n "$dispatch_out" ]]; then
  printf '%s\n' "$dispatch_out"
fi

# 提取 dispatchId/runId、生成 startedAt，并 read-merge 写入 worker Stop Hook 守卫状态
guard_dir="${ORCA_WORKER_GUARD_DIR:-/tmp/orca-worker-guard}"
dispatch_meta_json="$(python3 - "$guard_dir" "$task_id" "$terminal_handle" "$run_id" "$dispatch_out" "$task_dir" "$event_role" "$event_stage" <<'PY' 2>/dev/null || true
import datetime, json, os, sys, tempfile

guard_dir, task_id, terminal_handle, explicit_run_id, dispatch_out, task_dir, cli_role, cli_stage = sys.argv[1:9]
resolved_run_id = explicit_run_id.strip()
resolved_dispatch_id = ""
if dispatch_out.strip():
    decoder = json.JSONDecoder()
    idx = 0
    while idx < len(dispatch_out):
        start = dispatch_out.find("{", idx)
        if start == -1:
            break
        try:
            obj, end = decoder.raw_decode(dispatch_out, start)
            idx = end
            if isinstance(obj, dict):
                res = obj.get("result") or {}
                if isinstance(res, dict):
                    disp = res.get("dispatch") or {}
                    if not resolved_dispatch_id:
                        dcand = (disp.get("id") if isinstance(disp, dict) else None) or res.get("dispatchId")
                        if isinstance(dcand, str) and dcand.strip():
                            resolved_dispatch_id = dcand.strip()
                    if not resolved_run_id:
                        cand = res.get("runId") or (disp.get("run_id") if isinstance(disp, dict) else None) or (disp.get("runId") if isinstance(disp, dict) else None)
                        if isinstance(cand, str) and cand.strip():
                            resolved_run_id = cand.strip()
        except Exception:
            idx = start + 1

started_at = datetime.datetime.now().astimezone().isoformat(timespec="seconds")

os.makedirs(guard_dir, exist_ok=True)
guard_id = ""
map_path = os.path.join(guard_dir, "by-terminal", terminal_handle)
if os.path.isfile(map_path):
    try:
        guard_id = open(map_path, encoding="utf-8").read().strip()
    except Exception:
        guard_id = ""

meta_role, meta_provider, meta_model = "", "", ""
if guard_id:
    meta_path = os.path.join(guard_dir, f"{guard_id}.meta")
    if os.path.isfile(meta_path):
        try:
            mdata = json.load(open(meta_path, encoding="utf-8"))
            if isinstance(mdata, dict):
                meta_role = str(mdata.get("role") or "").strip()
                meta_provider = str(mdata.get("provider") or "").strip()
                meta_model = str(mdata.get("model") or "").strip()
        except Exception:
            pass

ev_role, ev_provider, ev_model = "", "", ""
if task_dir and os.path.isdir(task_dir):
    ev_file = os.path.join(os.path.realpath(task_dir), "evidence", "events.jsonl")
    if os.path.isfile(ev_file) and not os.path.islink(ev_file):
        try:
            with open(ev_file, "r", encoding="utf-8", errors="replace") as fh:
                for line in fh:
                    line = line.strip()
                    if not line:
                        continue
                    try:
                        rec = json.loads(line)
                    except Exception:
                        continue
                    if isinstance(rec, dict) and rec.get("event") == "worker_created" and rec.get("terminal_handle") == terminal_handle:
                        ev_role = str(rec.get("role") or "").strip() or ev_role
                        ev_provider = str(rec.get("provider") or "").strip() or ev_provider
                        ev_model = str(rec.get("model") or "").strip() or ev_model
        except Exception:
            pass

resolved_role = cli_role.strip() or meta_role or ev_role
resolved_provider = meta_provider or ev_provider
resolved_model = meta_model or ev_model

targets = [os.path.join(guard_dir, f"{terminal_handle}.json")]
if guard_id and guard_id != terminal_handle:
    targets.append(os.path.join(guard_dir, f"{guard_id}.json"))

for target in targets:
    existing = {}
    if os.path.isfile(target):
        try:
            loaded = json.load(open(target, encoding="utf-8"))
            if isinstance(loaded, dict):
                existing = loaded
        except Exception:
            existing = {}
    state = dict(existing)
    state.setdefault("nudges", 0)
    state.setdefault("escalated", False)
    state["taskId"] = task_id
    state["terminal"] = terminal_handle
    state["runId"] = resolved_run_id
    state["startedAt"] = started_at
    if resolved_dispatch_id:
        state["dispatchId"] = resolved_dispatch_id
    if resolved_role:
        state["role"] = resolved_role
    if resolved_provider:
        state["provider"] = resolved_provider
    if resolved_model:
        state["model"] = resolved_model
    if cli_stage.strip():
        state["stage"] = cli_stage.strip().upper()
    fd, tmp_path = tempfile.mkstemp(prefix=".guard.", dir=guard_dir)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            json.dump(state, fh, ensure_ascii=False, indent=2)
            fh.write("\n")
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(tmp_path, target)
    except Exception:
        if os.path.exists(tmp_path):
            os.unlink(tmp_path)
        raise

print(json.dumps({
    "dispatch_id": resolved_dispatch_id or None,
    "run_id": resolved_run_id or None,
    "started_at": started_at,
    "role": resolved_role or None,
    "provider": resolved_provider or None,
    "model": resolved_model or None,
}, ensure_ascii=False))
PY
)"

merge_guard_on_verified() {
  [[ -n "$dispatch_meta_json" ]] || return 0
  python3 - "$guard_dir" "$task_id" "$terminal_handle" "$dispatch_meta_json" "$event_stage" <<'PY' 2>/dev/null || true
import json, os, sys, tempfile
guard_dir, task_id, terminal_handle, meta_raw, cli_stage = sys.argv[1:6]
meta = json.loads(meta_raw)
guard_id = ""
map_path = os.path.join(guard_dir, "by-terminal", terminal_handle)
if os.path.isfile(map_path):
    try:
        guard_id = open(map_path, encoding="utf-8").read().strip()
    except Exception:
        guard_id = ""
targets = [os.path.join(guard_dir, f"{terminal_handle}.json")]
if guard_id and guard_id != terminal_handle:
    targets.append(os.path.join(guard_dir, f"{guard_id}.json"))
for target in targets:
    existing = {}
    if os.path.isfile(target):
        try:
            loaded = json.load(open(target, encoding="utf-8"))
            if isinstance(loaded, dict):
                existing = loaded
        except Exception:
            existing = {}
    state = dict(existing)
    state.setdefault("nudges", 0)
    state.setdefault("escalated", False)
    state["taskId"] = task_id
    state["terminal"] = terminal_handle
    if meta.get("run_id"):
        state["runId"] = meta["run_id"]
    if meta.get("dispatch_id"):
        state["dispatchId"] = meta["dispatch_id"]
    if meta.get("started_at"):
        state["startedAt"] = meta["started_at"]
    if meta.get("role"):
        state["role"] = meta["role"]
    if meta.get("provider"):
        state["provider"] = meta["provider"]
    if meta.get("model"):
        state["model"] = meta["model"]
    if cli_stage.strip():
        state["stage"] = cli_stage.strip().upper()
    fd, tmp_path = tempfile.mkstemp(prefix=".guard.", dir=guard_dir)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            json.dump(state, fh, ensure_ascii=False, indent=2)
            fh.write("\n")
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(tmp_path, target)
    except Exception:
        if os.path.exists(tmp_path):
            os.unlink(tmp_path)
        raise
PY
}

emit_task_dispatched_safe() {
  [[ -n "$task_dir" ]] || return 0
  local emitter="$SCRIPT_DIR/../../../scripts/emit-event.sh"
  if [[ ! -x "$emitter" ]]; then
    echo "WARN: emit-event failed (missing executable $emitter)" >&2
    return 0
  fi
  local payload_json
  payload_json="$(python3 - "$task_id" "$terminal_handle" "$dispatch_meta_json" <<'PY' 2>/dev/null || true
import json, sys
orca_task_id, term, meta_raw = sys.argv[1:4]
meta = json.loads(meta_raw) if meta_raw.strip() else {}
print(json.dumps({
    "orca_task_id": orca_task_id,
    "dispatch_id": meta.get("dispatch_id"),
    "run_id": meta.get("run_id"),
    "terminal_handle": term,
    "role": meta.get("role"),
    "provider": meta.get("provider"),
    "model": meta.get("model"),
    "started_at": meta.get("started_at"),
}, ensure_ascii=False, separators=(",", ":")))
PY
)"
  if [[ -z "$payload_json" ]]; then
    echo "WARN: emit-event failed (failed to build task_dispatched payload)" >&2
    return 0
  fi
  local cmd=("$emitter" --task-dir "$task_dir" --event task_dispatched --payload-json "$payload_json")
  [[ -n "$event_task_id" ]] && cmd+=(--task-id "$event_task_id")
  [[ -n "$event_stage" ]] && cmd+=(--stage "$event_stage")
  local rc=0
  set +e
  "${cmd[@]}" >/dev/null
  rc=$?
  set -e
  if [[ "$rc" -ne 0 ]]; then
    echo "WARN: emit-event failed (rc=$rc)" >&2
  fi
  return 0
}

# 2. 落地验证：15s 内任务 id 必须精确出现在终端输出（边界匹配防 task_1 误匹配 task_10，放宽读取行数防长任务书滚出）
# 若长任务书滚出 200 行但终端已出现活动执行标记（Working / esc to interrupt / • Explored / • Ran ），同样视为落地成功
elapsed=0
step=3000
while [[ $elapsed -lt $verify_timeout_ms ]]; do
  if orca terminal read --terminal "$terminal_handle" --limit 200 2>/dev/null \
    | python3 -c '
import re, sys
text = sys.stdin.read()
pat = r"(?<![A-Za-z0-9_-])" + re.escape(sys.argv[1]) + r"(?![A-Za-z0-9_-])"
active_pat = r"(?:\bWorking\b|esc to interrupt|• Explored|• Ran |^\s*[\u2800-\u28ff]+\s+[A-Za-z])"
sys.exit(0 if (re.search(pat, text) or re.search(active_pat, text, re.M)) else 1)
' "$task_id"; then
    merge_guard_on_verified
    emit_task_dispatched_safe
    echo "DISPATCH_VERIFIED: task $task_id landed on $terminal_handle" >&2
    exit 0
  fi
  sleep $((step / 1000))
  elapsed=$((elapsed + step))
done

echo "ERROR: task $task_id NOT observed in terminal $terminal_handle within ${verify_timeout_ms}ms after dispatch (exit 3). 可能仍被吞，需人工核查终端。" >&2
exit 3
