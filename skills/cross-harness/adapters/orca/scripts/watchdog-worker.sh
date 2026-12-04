#!/usr/bin/env bash
# watchdog-worker.sh — anti-early-stop runtime watchdog for Orca workers.
# Zero model switching: operates strictly on the existing worker terminal.
# Zero mailbox mutation: checks Orca via --peek ONLY (never bare check or --ack).
# Auto-closes the worker terminal process on worker_done / task_status=completed by default
# (never touches worktree/branch/reports; never closes on question/escalation/errors/timeout;
# opt out with --keep-terminal or ORCA_AUTO_CLOSE_ON_DONE=0).
# Exit codes:
#   0 = matching worker_done / escalation / question arrived (or task already completed/failed/cancelled)
#   2 = timeout_ms elapsed without completion
#   3 = missing/invalid arguments or failed to resolve worker terminal handle
#   4 = hard error observed in terminal output (401/502/503/context/workspace path restrictions)
#   5 = premature-idle auto-nudges exhausted (--max-nudges reached)
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: watchdog-worker.sh --dispatch <dispatch_id> --task <task_id> [--terminal <handle>] [--run <run_id>] [--max-nudges <n=3>] [--idle-grace-sec <n=20>] [--poll-sec <n=5>] [--timeout-ms <n=900000>] [--keep-terminal|--auto-close]
EOF
}

DISPATCH=""
TASK_ID=""
HANDLE=""
RUN_ID=""
MAX_NUDGES="3"
IDLE_GRACE_SEC="20"
POLL_SEC="5"
TIMEOUT_MS="900000"
AUTO_CLOSE_ON_DONE="${ORCA_AUTO_CLOSE_ON_DONE:-${CROSS_HARNESS_AUTO_CLOSE_ON_DONE:-1}}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dispatch) DISPATCH="${2:-}"; shift 2 ;;
    --task) TASK_ID="${2:-}"; shift 2 ;;
    --terminal) HANDLE="${2:-}"; shift 2 ;;
    --run) RUN_ID="${2:-}"; shift 2 ;;
    --max-nudges) MAX_NUDGES="${2:-}"; shift 2 ;;
    --idle-grace-sec) IDLE_GRACE_SEC="${2:-}"; shift 2 ;;
    --poll-sec) POLL_SEC="${2:-}"; shift 2 ;;
    --timeout-ms) TIMEOUT_MS="${2:-}"; shift 2 ;;
    --keep-terminal) AUTO_CLOSE_ON_DONE="0"; shift ;;
    --auto-close) AUTO_CLOSE_ON_DONE="1"; shift ;;
    --help|-h) usage; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; usage >&2; exit 3 ;;
  esac
done

[[ -n "$TASK_ID" ]] || { echo "ERROR: --task is required" >&2; usage >&2; exit 3; }
[[ -n "$DISPATCH" || -n "$HANDLE" ]] || { echo "ERROR: --dispatch or --task/--terminal is required" >&2; usage >&2; exit 3; }
[[ "$MAX_NUDGES" =~ ^[0-9]+$ ]] || { echo "ERROR: invalid --max-nudges: $MAX_NUDGES" >&2; exit 3; }
[[ "$TIMEOUT_MS" =~ ^[1-9][0-9]*$ ]] || { echo "ERROR: invalid --timeout-ms: $TIMEOUT_MS" >&2; exit 3; }
python3 -c '
import sys
grace = float(sys.argv[1])
poll = float(sys.argv[2])
if grace < 0 or poll <= 0:
    raise SystemExit(1)
' "$IDLE_GRACE_SEC" "$POLL_SEC" 2>/dev/null || { echo "ERROR: invalid --idle-grace-sec or --poll-sec" >&2; exit 3; }

if [[ -z "$HANDLE" ]]; then
  HANDLE="$(orca orchestration worker-show --dispatch "$DISPATCH" --json 2>/dev/null \
    | python3 -c "import json,sys; r=json.load(sys.stdin)['result']; print((r.get('worker') or {}).get('agent_terminal_handle') or r.get('terminal') or '')" 2>/dev/null || true)"
fi

if [[ -z "$HANDLE" ]]; then
  echo "ERROR: cannot resolve terminal handle for dispatch $DISPATCH" >&2
  exit 3
fi

now_ms() {
  python3 -c 'import time; print(int(time.monotonic() * 1000))'
}

check_peek_event() {
  local peek_cmd=(orca orchestration check)
  [[ -n "$RUN_ID" ]] && peek_cmd+=(--run "$RUN_ID")
  peek_cmd+=(--peek --types worker_done,escalation,question --json)
  local raw
  raw="$("${peek_cmd[@]}" 2>/dev/null || true)"
  [[ -n "$raw" ]] || return 1
  printf '%s' "$raw" | python3 -c '
import json, sys
task_id = sys.argv[1]
raw = sys.stdin.read()
decoder = json.JSONDecoder()
objects = []
idx = 0
length = len(raw)
while idx < length:
    start = raw.find("{", idx)
    if start == -1:
        break
    try:
        obj, end = decoder.raw_decode(raw, start)
        if isinstance(obj, dict):
            objects.append(obj)
        idx = end
    except Exception:
        idx = start + 1

for d in objects:
    if d.get("_keepalive") or not d.get("ok", True):
        continue
    r = d.get("result")
    msgs = []
    if isinstance(r, list):
        msgs = r
    elif isinstance(r, dict):
        msgs = r.get("messages") or r.get("batch") or ([r] if r.get("type") else [])
    for m in msgs:
        if not isinstance(m, dict):
            continue
        mtype = m.get("type")
        if mtype not in ("worker_done", "escalation", "question"):
            continue
        payload = m.get("payload") or {}
        if isinstance(payload, str):
            try:
                payload = json.loads(payload)
            except Exception:
                payload = {}
        if not isinstance(payload, dict) or payload.get("taskId") != task_id:
            continue
        print(f"WATCHDOG_EVENT: {mtype} task={task_id}")
        print("TYPE:", mtype)
        print("SUBJECT:", m.get("subject") or "")
        print("BODY:", m.get("body") or "")
        if mtype == "worker_done":
            outcome = str(payload.get("outcome") or "").strip().lower() or "succeeded"
            print("OUTCOME:", outcome)
        if payload.get("reportPath"):
            print("REPORT:", payload.get("reportPath", ""))
        sys.exit(0)
sys.exit(1)
' "$TASK_ID"
}

check_task_terminal_status() {
  local tl_cmd=(orca orchestration task-list)
  [[ -n "$RUN_ID" ]] && tl_cmd+=(--run "$RUN_ID")
  tl_cmd+=(--json)
  local raw
  raw="$("${tl_cmd[@]}" 2>/dev/null || true)"
  [[ -n "$raw" ]] || return 1
  printf '%s' "$raw" | python3 -c '
import json, sys
task_id = sys.argv[1]
try:
    data = json.loads(sys.stdin.read())
except Exception:
    sys.exit(1)
if not isinstance(data, dict) or not data.get("ok", True):
    sys.exit(1)
res = data.get("result")
tasks = res if isinstance(res, list) else (res.get("tasks") or [] if isinstance(res, dict) else [])
for t in tasks:
    if not isinstance(t, dict):
        continue
    tid = t.get("id") or t.get("taskId")
    status = (t.get("status") or "").lower()
    if tid == task_id and status in ("completed", "failed", "cancelled"):
        print(f"WATCHDOG_EVENT: task_status={status} task={task_id}")
        print("OUTCOME:", "succeeded" if status == "completed" else "failed")
        sys.exit(0)
sys.exit(1)
' "$TASK_ID"
}

classify_terminal_tail() {
  python3 -c '
import re, sys
lines = sys.stdin.read().splitlines()
last25 = lines[-25:]
text25 = "\n".join(last25)

hard_errors = [
    "401 unauthorized",
    "502 bad gateway",
    "503 service unavailable",
    "context_length_exceeded",
    "maximum context length",
    "workspace path restrictions",
]
lower25 = text25.lower()
for pat in hard_errors:
    if pat in lower25:
        print(f"HARD_ERROR:{pat}")
        sys.exit(0)

non_empty = [ln for ln in last25 if ln.strip()]
tail8 = "\n".join(non_empty[-8:])
tail6 = "\n".join(non_empty[-6:])

# Antigravity: idle is an empty ">" prompt line; busy is a braille spinner line ("⣽  Generating").
idle_re = re.compile(r"(Ask Codex to do anything|Codex ready|^\s*❯|^\s*>\s*$)", re.M)
agy_busy_re = re.compile(r"^\s*[\u2800-\u28ff]+\s+[A-Za-z]", re.M)
worked_re = re.compile(r"Worked for ")

if re.search(r"(\bWorking\b|esc to interrupt|Hatching|Sprouting|Thinking|Sautéed)", tail8) or agy_busy_re.search(tail8):
    print("ACTIVE")
    sys.exit(0)

last2 = "\n".join(non_empty[-2:])
last3 = "\n".join(non_empty[-3:])
if ("• Explored" in last3 or "• Ran " in last3) and not (idle_re.search(last2) or worked_re.search(last2)):
    print("ACTIVE")
    sys.exit(0)

if idle_re.search(tail6) or (worked_re.search(tail6) and not re.search(r"\bworker_done\b", text25)):
    print("IDLE")
    sys.exit(0)

print("UNKNOWN")
'
}

add_float() {
  python3 -c 'import sys; print(f"{float(sys.argv[1]) + float(sys.argv[2]):.6f}")' "$1" "$2"
}

gte_float() {
  python3 -c 'import sys; sys.exit(0 if float(sys.argv[1]) >= float(sys.argv[2]) - 1e-9 else 1)' "$1" "$2"
}

maybe_auto_close_terminal() {
  local event_text="$1"
  [[ "$AUTO_CLOSE_ON_DONE" == "1" && -n "$HANDLE" ]] || return 0
  case "$event_text" in
    *"WATCHDOG_EVENT: worker_done "*|*"WATCHDOG_EVENT: task_status=completed "*)
      if orca terminal close --terminal "$HANDLE" --json >/dev/null 2>&1; then
        printf 'WATCHDOG_TERMINAL_CLOSED: terminal=%s task=%s\n' "$HANDLE" "$TASK_ID" >&2
      else
        printf 'WATCHDOG_TERMINAL_CLOSE_FAILED: terminal=%s task=%s\n' "$HANDLE" "$TASK_ID" >&2
      fi
      ;;
  esac
  return 0
}

start_ms="$(now_ms)"
idle_secs="0"
nudge_count=0

while true; do
  if event_out="$(check_peek_event)"; then
    printf '%s\n' "$event_out"
    maybe_auto_close_terminal "$event_out"
    exit 0
  fi

  if status_out="$(check_task_terminal_status)"; then
    printf '%s\n' "$status_out"
    maybe_auto_close_terminal "$status_out"
    exit 0
  fi

  tail_out="$(orca terminal read --terminal "$HANDLE" --limit 30 2>/dev/null || true)"
  state="$(printf '%s\n' "$tail_out" | classify_terminal_tail)"

  case "$state" in
    HARD_ERROR:*)
      reason="${state#HARD_ERROR:}"
      printf 'WATCHDOG_HARD_ERROR: %s task=%s terminal=%s\n' "$reason" "$TASK_ID" "$HANDLE"
      printf '%s\n' "$tail_out" | tail -n 15
      exit 4
      ;;
    ACTIVE)
      idle_secs="0"
      ;;
    IDLE)
      idle_secs="$(add_float "$idle_secs" "$POLL_SEC")"
      if gte_float "$idle_secs" "$IDLE_GRACE_SEC"; then
        if [[ "$nudge_count" -lt "$MAX_NUDGES" ]]; then
          nudge_count=$((nudge_count + 1))
          if [[ "$nudge_count" -eq 1 ]]; then
            nudge_msg="检测到你尚未发送 worker_done（也未提问）就回到了空闲状态。严禁只输出计划文字，请立即调用工具继续执行当前任务（taskId=${TASK_ID}），完成后务必通过 orca orchestration send 发送 worker_done。"
          elif [[ "$nudge_count" -eq 2 ]]; then
            nudge_msg="第 2 次自动催促：请立即调用工具完成剩余步骤并验证；如遇阻塞请通过 orca orchestration send 发送 question/escalation，不要空回复结束回合（taskId=${TASK_ID}）。"
          else
            nudge_msg="最后一次自动催促：请立刻执行或发送 escalation 说明具体阻塞点（taskId=${TASK_ID}）。"
          fi
          orca terminal send --terminal "$HANDLE" --text "$nudge_msg" --enter --json >/dev/null 2>&1 || true
          printf 'WATCHDOG_AUTO_NUDGE: count=%s/%s task=%s terminal=%s\n' "$nudge_count" "$MAX_NUDGES" "$TASK_ID" "$HANDLE" >&2
          idle_secs="0"
        else
          printf 'WATCHDOG_EXHAUSTED: nudges=%s task=%s terminal=%s\n' "$nudge_count" "$TASK_ID" "$HANDLE"
          printf '%s\n' "$tail_out" | tail -n 15
          exit 5
        fi
      fi
      ;;
    *)
      ;;
  esac

  elapsed_ms=$(( $(now_ms) - start_ms ))
  if [[ "$elapsed_ms" -ge "$TIMEOUT_MS" ]]; then
    printf 'WATCHDOG_TIMEOUT: task=%s terminal=%s timeout_ms=%s\n' "$TASK_ID" "$HANDLE" "$TIMEOUT_MS"
    exit 2
  fi

  sleep "$POLL_SEC"
done
