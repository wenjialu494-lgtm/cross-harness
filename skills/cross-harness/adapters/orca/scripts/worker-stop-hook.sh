#!/usr/bin/env bash
set -euo pipefail

# Always drain stdin first so the parent CLI never sees SIGPIPE.
stdin_payload="$(cat 2>/dev/null || true)"

# Zero-impact guard for manual/non-worker sessions.
if [[ "${ORCA_CROSS_HARNESS_WORKER:-0}" != "1" ]]; then
  printf '{}\n'
  exit 0
fi

guard_dir="${ORCA_WORKER_GUARD_DIR:-/tmp/orca-worker-guard}"
state_file=""
if [[ -n "${ORCA_WORKER_GUARD_ID:-}" && -f "${guard_dir}/${ORCA_WORKER_GUARD_ID}.json" ]]; then
  state_file="${guard_dir}/${ORCA_WORKER_GUARD_ID}.json"
elif [[ -n "${ORCA_WORKER_TERMINAL:-}" && -f "${guard_dir}/${ORCA_WORKER_TERMINAL}.json" ]]; then
  state_file="${guard_dir}/${ORCA_WORKER_TERMINAL}.json"
elif [[ -n "${ORCA_TERMINAL:-}" && -f "${guard_dir}/${ORCA_TERMINAL}.json" ]]; then
  state_file="${guard_dir}/${ORCA_TERMINAL}.json"
fi

if [[ -z "$state_file" || ! -f "$state_file" ]]; then
  printf '{}\n'
  exit 0
fi

state_info="$(python3 - "$state_file" "${ORCA_WORKER_TERMINAL:-${ORCA_TERMINAL:-}}" <<'PY' 2>/dev/null || true
import json, sys
path = sys.argv[1]
env_term = sys.argv[2]
try:
    with open(path, encoding="utf-8") as fh:
        data = json.load(fh)
except Exception:
    raise SystemExit(1)
if not isinstance(data, dict):
    raise SystemExit(1)
task_id = str(data.get("taskId") or "").strip()
escalated = bool(data.get("escalated", False))
if not task_id or escalated:
    raise SystemExit(1)
terminal = str(data.get("terminal") or env_term or "").strip()
run_id = str(data.get("runId") or "").strip()
try:
    nudges = int(data.get("nudges", 0))
except Exception:
    nudges = 0
print(json.dumps({
    "taskId": task_id,
    "terminal": terminal,
    "runId": run_id,
    "nudges": max(0, nudges),
}, ensure_ascii=False))
PY
)"

if [[ -z "$state_info" ]]; then
  printf '{}\n'
  exit 0
fi

task_id="$(printf '%s' "$state_info" | python3 -c 'import json,sys; print(json.load(sys.stdin)["taskId"])')"
terminal="$(printf '%s' "$state_info" | python3 -c 'import json,sys; print(json.load(sys.stdin)["terminal"])')"
run_id="$(printf '%s' "$state_info" | python3 -c 'import json,sys; print(json.load(sys.stdin)["runId"])')"
nudges="$(printf '%s' "$state_info" | python3 -c 'import json,sys; print(json.load(sys.stdin)["nudges"])')"

run_args=()
[[ -n "$run_id" ]] && run_args=(--run "$run_id")

check_cmd=(orca orchestration check)
[[ -n "$run_id" ]] && check_cmd+=(--run "$run_id")
[[ -z "$run_id" && -n "$terminal" ]] && check_cmd+=(--terminal "$terminal")
check_cmd+=(--all --json)
check_out="$("${check_cmd[@]}" 2>/dev/null || true)"

inbox_out="$(orca orchestration inbox --limit 50 --json 2>/dev/null || true)"

tl_cmd=(orca orchestration task-list)
[[ -n "$run_id" ]] && tl_cmd+=(--run "$run_id")
tl_cmd+=(--json)
tl_out="$("${tl_cmd[@]}" 2>/dev/null || true)"

is_reported="$(python3 - "$task_id" "$check_out" "$inbox_out" "$tl_out" <<'PY' 2>/dev/null || true
import json, sys

task_id = sys.argv[1]
raw_sources = sys.argv[2:]
decoder = json.JSONDecoder()

def extract_objects(raw):
    objs = []
    idx = 0
    length = len(raw)
    while idx < length:
        start = raw.find("{", idx)
        if start == -1:
            break
        try:
            obj, end = decoder.raw_decode(raw, start)
            if isinstance(obj, dict):
                objs.append(obj)
            idx = end
        except Exception:
            idx = start + 1
    return objs

for raw in raw_sources[:2]:
    for d in extract_objects(raw):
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
            if m.get("type") not in ("worker_done", "escalation", "question"):
                continue
            payload = m.get("payload") or {}
            if isinstance(payload, str):
                try:
                    payload = json.loads(payload)
                except Exception:
                    payload = {}
            if isinstance(payload, dict) and payload.get("taskId") == task_id:
                print("REPORTED")
                raise SystemExit(0)

for d in extract_objects(raw_sources[2]):
    if not d.get("ok", True):
        continue
    res = d.get("result")
    tasks = res if isinstance(res, list) else (res.get("tasks") or [] if isinstance(res, dict) else [])
    for t in tasks:
        if not isinstance(t, dict):
            continue
        tid = t.get("id") or t.get("taskId")
        status = str(t.get("status") or "").lower()
        if tid == task_id and status in ("completed", "succeeded", "failed", "cancelled"):
            print("REPORTED")
            raise SystemExit(0)
PY
)"

cleanup_matching_guards() {
  local target_task="$1"
  shift
  python3 - "$target_task" "$@" <<'PY' 2>/dev/null || true
import json, os, sys
target_task = sys.argv[1]
for p in sys.argv[2:]:
    if not p or not os.path.isfile(p):
        continue
    try:
        data = json.load(open(p, encoding="utf-8"))
        if isinstance(data, dict) and data.get("taskId") == target_task:
            os.unlink(p)
    except Exception:
        pass
PY
}

sibling_guard=""
if [[ -n "$terminal" && "${guard_dir}/${terminal}.json" != "$state_file" ]]; then
  sibling_guard="${guard_dir}/${terminal}.json"
fi

if [[ "$is_reported" == "REPORTED" ]]; then
  cleanup_matching_guards "$task_id" "$state_file" "$sibling_guard"
  printf '{}\n'
  exit 0
fi

max_nudges="${ORCA_STOP_HOOK_MAX_NUDGES:-2}"
if [[ ! "$max_nudges" =~ ^[0-9]+$ ]]; then
  max_nudges=2
fi

decision_json="$(python3 - "$stdin_payload" "$nudges" "$max_nudges" <<'PY'
import json, re, sys

raw_stdin = sys.argv[1]
nudges = int(sys.argv[2])
max_nudges = int(sys.argv[3])

last_msg = ""
if raw_stdin.strip():
    try:
        parsed = json.loads(raw_stdin)
        if isinstance(parsed, dict):
            val = parsed.get("last_assistant_message")
            if isinstance(val, str):
                last_msg = val
    except Exception:
        pass

lower_msg = last_msg.lower()
hard_errors = [
    "401 unauthorized",
    "context_length_exceeded",
    "maximum context length",
    "workspace path restrictions",
]
matched_err = ""
for pat in hard_errors:
    if pat in lower_msg:
        matched_err = pat
        break

snippet = re.sub(r"\s+", " ", last_msg).strip()
if len(snippet) > 200:
    snippet = snippet[:197] + "..."
if not snippet:
    snippet = "(empty)"

if matched_err:
    action = "ESCALATE"
    reason_tag = f"hard_error:{matched_err}"
elif nudges < max_nudges:
    action = "BLOCK"
    reason_tag = "premature_stop"
else:
    action = "ESCALATE"
    reason_tag = "max_nudges_exhausted"

print(json.dumps({
    "action": action,
    "reasonTag": reason_tag,
    "snippet": snippet,
}, ensure_ascii=False))
PY
)"

action="$(printf '%s' "$decision_json" | python3 -c 'import json,sys; print(json.load(sys.stdin)["action"])')"
reason_tag="$(printf '%s' "$decision_json" | python3 -c 'import json,sys; print(json.load(sys.stdin)["reasonTag"])')"
last_msg_snippet="$(printf '%s' "$decision_json" | python3 -c 'import json,sys; print(json.load(sys.stdin)["snippet"])')"

update_guard_files() {
  local mode="$1"
  shift
  python3 - "$mode" "$task_id" "$@" <<'PY' 2>/dev/null || true
import json, os, sys, tempfile
mode = sys.argv[1]
target_task = sys.argv[2]
for p in sys.argv[3:]:
    if not p or not os.path.isfile(p):
        continue
    try:
        with open(p, encoding="utf-8") as fh:
            data = json.load(fh)
        if not isinstance(data, dict) or data.get("taskId") != target_task:
            continue
        if mode == "inc_nudge":
            data["nudges"] = int(data.get("nudges", 0)) + 1
        elif mode == "escalated":
            data["escalated"] = True
        parent = os.path.dirname(p) or "."
        fd, tmp = tempfile.mkstemp(prefix=".guard.", dir=parent)
        try:
            with os.fdopen(fd, "w", encoding="utf-8") as out:
                json.dump(data, out, ensure_ascii=False, indent=2)
                out.write("\n")
            os.replace(tmp, p)
        except Exception:
            if os.path.exists(tmp):
                os.unlink(tmp)
            raise
    except Exception:
        pass
PY
}

if [[ "$action" == "BLOCK" ]]; then
  update_guard_files "inc_nudge" "$state_file" "$sibling_guard"
  python3 - "$task_id" <<'PY'
import json, sys
task_id = sys.argv[1]
reason = (
    f"你在停止任务前尚未通过 orca orchestration send 发送 worker_done（或 question/escalation）。"
    f"严禁静默停止：请立即调用工具继续执行任务（taskId={task_id}），"
    f"完成后务必发送 worker_done；若确实阻塞请发送 question 或 escalation。"
)
print(json.dumps({"decision": "block", "reason": reason}, ensure_ascii=False))
PY
  exit 0
fi

payload_json="$(python3 - "$task_id" "$terminal" "$reason_tag" "$nudges" <<'PY'
import json, sys
print(json.dumps({
    "taskId": sys.argv[1],
    "terminal": sys.argv[2],
    "reason": sys.argv[3],
    "nudges": int(sys.argv[4]),
}, ensure_ascii=False))
PY
)"

send_cmd=(orca orchestration send)
[[ ${#run_args[@]} -gt 0 ]] && send_cmd+=("${run_args[@]}")
[[ -n "$terminal" ]] && send_cmd+=(--from "$terminal")
send_cmd+=(
  --type escalation
  --subject "Worker 停止前未交工 (${task_id})"
  --body "Worker (${terminal:-unknown}) 在未发送 worker_done/question/escalation 的情况下停止了任务（已自动拦停续跑 ${nudges} 次）。原因：${reason_tag}。最后输出摘要：${last_msg_snippet}"
  --payload "$payload_json"
  --json
)
"${send_cmd[@]}" >/dev/null 2>&1 || true

update_guard_files "escalated" "$state_file" "$sibling_guard"
printf '{}\n'
exit 0
