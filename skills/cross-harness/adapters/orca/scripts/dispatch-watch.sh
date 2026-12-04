#!/usr/bin/env bash
# dispatch-watch.sh [--no-watchdog] [--keep-terminal|--auto-close] [--task-dir <dir>] [--terminal <handle>] [--role <role>] [--stage <stage>] [--provider <provider>] [--model <model>] [--task-id <id>] <dispatch_id> <task_id> [spec_file]
# 派遣后一键监督:先跑 unstick-worker 启动门(清警告/trust页+补投任务书),再挂 watchdog-worker
# 防早停监护(收到 worker_done/completed 默认自动关闭该 worker 终端进程，不触碰 worktree；传 --keep-terminal 或 ORCA_AUTO_CLOSE_ON_DONE=0 可保留终端；--no-watchdog 或 ORCA_DISABLE_WATCHDOG=1 时回退 await-worker)。
# 退出码: 0=收到 worker_done/escalation/question 或任务终态, 2=超时,
#         3=启动门失败(不挂监听,按启动故障处理), 4=硬错误立即退出, 5=自动催促耗尽
# 由 Supervisor 以后台 Bash 任务运行(run_in_background),退出时 harness 唤醒 Supervisor。
# 背景:2026-10-21 事故——行14 worker_done 已投递但被动 nudge 未唤醒主会话;
# 根因是当轮派遣后没挂 await-worker,只靠 Orca UI 的被动 nudge(时序不受控)。
# 规则:worker-start 成功后必须同一轮 arm 本脚本,禁止只派不听。
set -u

NO_WATCHDOG="${ORCA_DISABLE_WATCHDOG:-0}"
CLI_KEEP_TERMINAL="0"
CLI_AUTO_CLOSE="0"
TASK_DIR="${CROSS_HARNESS_TASK_DIR:-}"
CLI_TERMINAL=""
CLI_ROLE=""
CLI_STAGE=""
CLI_PROVIDER=""
CLI_MODEL=""
CLI_TASK_ID=""

ARGS=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --no-watchdog) NO_WATCHDOG="1"; shift ;;
    --keep-terminal) CLI_KEEP_TERMINAL="1"; CLI_AUTO_CLOSE="0"; shift ;;
    --auto-close) CLI_AUTO_CLOSE="1"; CLI_KEEP_TERMINAL="0"; shift ;;
    --task-dir) [[ $# -ge 2 ]] || { echo "missing value for --task-dir" >&2; exit 2; }; TASK_DIR="$2"; shift 2 ;;
    --terminal) [[ $# -ge 2 ]] || { echo "missing value for --terminal" >&2; exit 2; }; CLI_TERMINAL="$2"; shift 2 ;;
    --role) [[ $# -ge 2 ]] || { echo "missing value for --role" >&2; exit 2; }; CLI_ROLE="$2"; shift 2 ;;
    --stage) [[ $# -ge 2 ]] || { echo "missing value for --stage" >&2; exit 2; }; CLI_STAGE="$2"; shift 2 ;;
    --provider) [[ $# -ge 2 ]] || { echo "missing value for --provider" >&2; exit 2; }; CLI_PROVIDER="$2"; shift 2 ;;
    --model) [[ $# -ge 2 ]] || { echo "missing value for --model" >&2; exit 2; }; CLI_MODEL="$2"; shift 2 ;;
    --task-id) [[ $# -ge 2 ]] || { echo "missing value for --task-id" >&2; exit 2; }; CLI_TASK_ID="$2"; shift 2 ;;
    *) ARGS+=("$1"); shift ;;
  esac
done
set -- ${ARGS[@]+"${ARGS[@]}"}

DISPATCH="${1:?usage: dispatch-watch.sh [--no-watchdog] <dispatch_id> <task_id> [spec_file]}"
TASK_ID="${2:?need task_id for --match-taskid}"
SPEC_FILE="${3:-}"
DIR="$(cd "$(dirname "$0")" && pwd)"

watch_clock_json="$(python3 -c 'import datetime, json, time; print(json.dumps({"started_at": datetime.datetime.now().astimezone().isoformat(timespec="seconds"), "mono": time.monotonic()}))' 2>/dev/null || true)"

emit_worker_finished_safe() {
  local final_rc="$1"
  local startup_failed="$2"
  local out_file="$3"
  [[ -n "$TASK_DIR" ]] || return 0
  local emitter="$DIR/../../../scripts/emit-event.sh"
  if [[ ! -x "$emitter" ]]; then
    echo "WARN: emit-event failed (missing executable $emitter)" >&2
    return 0
  fi
  local guard_dir="${ORCA_WORKER_GUARD_DIR:-/tmp/orca-worker-guard}"
  local watch_mode="watchdog"
  [[ "$NO_WATCHDOG" == "1" ]] && watch_mode="await"

  local ev_json
  ev_json="$(python3 - \
    "$TASK_DIR" "$DISPATCH" "$TASK_ID" "$final_rc" "$startup_failed" \
    "$out_file" "$guard_dir" "$watch_mode" "$watch_clock_json" \
    "$CLI_TERMINAL" "$CLI_ROLE" "$CLI_STAGE" "$CLI_PROVIDER" "$CLI_MODEL" "$CLI_TASK_ID" <<'PY' 2>/dev/null || true
import datetime, json, os, re, shutil, subprocess, sys, time

(
    task_dir, dispatch_id, orca_task_id, final_rc_s, startup_failed_s,
    out_file, guard_dir, watch_mode, clock_raw,
    cli_terminal, cli_role, cli_stage, cli_provider, cli_model, cli_task_id
) = sys.argv[1:16]

final_rc = int(final_rc_s)
startup_failed = (startup_failed_s == "1")

watch_out = ""
if out_file and os.path.isfile(out_file):
    try:
        watch_out = open(out_file, "r", encoding="utf-8", errors="replace").read()
    except Exception:
        watch_out = ""

# Determine outcome
if startup_failed:
    outcome = "startup_failed"
elif final_rc == 3:
    outcome = "hard_error"
elif final_rc == 2:
    outcome = "timeout"
elif final_rc == 4:
    outcome = "hard_error"
elif final_rc == 5:
    outcome = "nudges_exhausted"
elif final_rc == 0:
    if re.search(r"^TYPE:\s*escalation\b", watch_out, re.M):
        outcome = "escalated"
    elif re.search(r"^TYPE:\s*question\b", watch_out, re.M):
        outcome = "question"
    elif re.search(r"^OUTCOME:\s*failed\b", watch_out, re.M) or re.search(
        r"^WATCHDOG_EVENT:\s*task_status=(?:failed|cancelled)\b", watch_out, re.M
    ):
        outcome = "failed"
    else:
        outcome = "succeeded"
else:
    outcome = "failed"

# Read events.jsonl (best effort)
events = []
if os.path.isdir(task_dir):
    ev_path = os.path.join(os.path.realpath(task_dir), "evidence", "events.jsonl")
    if os.path.isfile(ev_path) and not os.path.islink(ev_path):
        try:
            with open(ev_path, "r", encoding="utf-8", errors="replace") as fh:
                for ln in fh:
                    ln = ln.strip()
                    if not ln:
                        continue
                    try:
                        obj = json.loads(ln)
                        if isinstance(obj, dict):
                            events.append(obj)
                    except Exception:
                        continue
        except Exception:
            pass

# Latest task_dispatched matching dispatch_id, else orca_task_id
matched_disp = None
for ev in reversed(events):
    if ev.get("event") == "task_dispatched" and ev.get("dispatch_id") == dispatch_id:
        matched_disp = ev
        break
if matched_disp is None:
    for ev in reversed(events):
        if ev.get("event") == "task_dispatched" and ev.get("orca_task_id") == orca_task_id:
            matched_disp = ev
            break

# Scan guard_dir json files
guard_json_records = []
if guard_dir and os.path.isdir(guard_dir):
    try:
        for fn in sorted(os.listdir(guard_dir)):
            if not fn.endswith(".json"):
                continue
            p = os.path.join(guard_dir, fn)
            if not os.path.isfile(p):
                continue
            try:
                d = json.load(open(p, encoding="utf-8"))
                if isinstance(d, dict):
                    guard_json_records.append((fn, d))
            except Exception:
                continue
    except Exception:
        pass

def find_guard_match(term_hint=None):
    for _, d in guard_json_records:
        if d.get("dispatchId") == dispatch_id:
            return d
    for _, d in guard_json_records:
        if d.get("taskId") == orca_task_id:
            return d
    if term_hint:
        for fn, d in guard_json_records:
            if fn == f"{term_hint}.json" or d.get("terminal") == term_hint:
                return d
    return None

# Step 1: Resolve terminal_handle
terminal_handle = cli_terminal.strip()
if not terminal_handle and matched_disp:
    terminal_handle = str(matched_disp.get("terminal_handle") or "").strip()
if not terminal_handle:
    gm = find_guard_match()
    if gm:
        terminal_handle = str(gm.get("terminal") or "").strip()
if not terminal_handle and final_rc != 0:
    m_term = re.search(r"\bterminal=([^\s]+)", watch_out)
    if m_term:
        terminal_handle = m_term.group(1).strip()
if not terminal_handle and shutil.which("orca"):
    try:
        proc = subprocess.run(
            ["orca", "orchestration", "worker-show", "--dispatch", dispatch_id, "--json"],
            capture_output=True, text=True, timeout=5,
        )
        if proc.returncode == 0 and proc.stdout.strip():
            ws = json.loads(proc.stdout)
            res = ws.get("result") or {}
            if isinstance(res, dict):
                w = res.get("worker") or {}
                cand = (w.get("agent_terminal_handle") if isinstance(w, dict) else None) or res.get("terminal")
                if isinstance(cand, str) and cand.strip():
                    terminal_handle = cand.strip()
    except Exception:
        pass

# Latest worker_created matching terminal_handle
matched_wc = None
if terminal_handle:
    for ev in reversed(events):
        if ev.get("event") == "worker_created" and ev.get("terminal_handle") == terminal_handle:
            matched_wc = ev
            break

# Guard json + meta for terminal_handle
gm = find_guard_match(terminal_handle)
guard_meta = {}
if guard_dir and terminal_handle:
    by_term = os.path.join(guard_dir, "by-terminal", terminal_handle)
    if os.path.isfile(by_term):
        try:
            gid = open(by_term, encoding="utf-8").read().strip()
            if gid:
                mp = os.path.join(guard_dir, f"{gid}.meta")
                if os.path.isfile(mp):
                    md = json.load(open(mp, encoding="utf-8"))
                    if isinstance(md, dict):
                        guard_meta = md
                if gm is None:
                    gp = os.path.join(guard_dir, f"{gid}.json")
                    if os.path.isfile(gp):
                        gd = json.load(open(gp, encoding="utf-8"))
                        if isinstance(gd, dict):
                            gm = gd
        except Exception:
            pass

def pick(*vals):
    for v in vals:
        if isinstance(v, str) and v.strip():
            return v.strip()
    return None

role = pick(
    cli_role,
    matched_disp.get("role") if matched_disp else None,
    matched_wc.get("role") if matched_wc else None,
    gm.get("role") if gm else None,
    guard_meta.get("role"),
)
provider = pick(
    cli_provider,
    matched_disp.get("provider") if matched_disp else None,
    matched_wc.get("provider") if matched_wc else None,
    gm.get("provider") if gm else None,
    guard_meta.get("provider"),
)
model = pick(
    cli_model,
    matched_disp.get("model") if matched_disp else None,
    matched_wc.get("model") if matched_wc else None,
    gm.get("model") if gm else None,
    guard_meta.get("model"),
)
stage = pick(
    cli_stage,
    matched_disp.get("stage") if matched_disp else None,
    matched_wc.get("stage") if matched_wc else None,
    gm.get("stage") if gm else None,
)
if stage:
    stage = stage.upper()

biz_task_id = pick(
    cli_task_id,
    matched_disp.get("task_id") if matched_disp else None,
    matched_wc.get("task_id") if matched_wc else None,
)

upstream_started_at = pick(
    matched_disp.get("started_at") if matched_disp else None,
    gm.get("startedAt") if gm else None,
)

clock = {}
if clock_raw.strip():
    try:
        clock = json.loads(clock_raw)
    except Exception:
        clock = {}

now_dt = datetime.datetime.now().astimezone()
if upstream_started_at:
    started_at = upstream_started_at
    try:
        norm = upstream_started_at[:-1] + "+00:00" if upstream_started_at.endswith("Z") else upstream_started_at
        s_dt = datetime.datetime.fromisoformat(norm)
        if s_dt.tzinfo is None:
            s_dt = s_dt.replace(tzinfo=now_dt.tzinfo)
        duration_s = round(max(0.0, (now_dt - s_dt).total_seconds()), 3)
    except Exception:
        duration_s = 0.0
else:
    started_at = clock.get("started_at") or now_dt.isoformat(timespec="seconds")
    if isinstance(clock.get("mono"), (int, float)):
        duration_s = round(max(0.0, time.monotonic() - float(clock["mono"])), 3)
    else:
        duration_s = 0.0

sha = None
try:
    gproc = subprocess.run(["git", "-C", task_dir, "rev-parse", "--short", "HEAD"], capture_output=True, text=True, timeout=5)
    if gproc.returncode == 0 and gproc.stdout.strip():
        sha = gproc.stdout.strip()
except Exception:
    pass

payload = {
    "orca_task_id": orca_task_id,
    "dispatch_id": dispatch_id,
    "terminal_handle": terminal_handle or None,
    "role": role,
    "provider": provider,
    "model": model,
    "outcome": outcome,
    "exit_code": final_rc,
    "started_at": started_at,
    "duration_s": duration_s,
    "sha": sha,
    "watch_mode": watch_mode,
}
print(json.dumps({
    "task_id": biz_task_id,
    "stage": stage,
    "payload": payload,
}, ensure_ascii=False, separators=(",", ":")))
PY
)"
  if [[ -z "$ev_json" ]]; then
    echo "WARN: emit-event failed (failed to build worker_finished payload)" >&2
    return 0
  fi

  local biz_tid biz_stg payload_json
  biz_tid="$(python3 -c 'import json,sys; print(json.loads(sys.argv[1]).get("task_id") or "")' "$ev_json" 2>/dev/null || true)"
  biz_stg="$(python3 -c 'import json,sys; print(json.loads(sys.argv[1]).get("stage") or "")' "$ev_json" 2>/dev/null || true)"
  payload_json="$(python3 -c 'import json,sys; print(json.dumps(json.loads(sys.argv[1])["payload"], ensure_ascii=False, separators=(",", ":")))' "$ev_json" 2>/dev/null || true)"

  local cmd=("$emitter" --task-dir "$TASK_DIR" --event worker_finished --payload-json "$payload_json")
  [[ -n "$biz_tid" ]] && cmd+=(--task-id "$biz_tid")
  [[ -n "$biz_stg" ]] && cmd+=(--stage "$biz_stg")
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

if ! "$DIR/unstick-worker.sh" "$DISPATCH" "$SPEC_FILE"; then
  echo "ERROR: startup gate failed for dispatch $DISPATCH; waiter not armed" >&2
  emit_worker_finished_safe 3 1 ""
  exit 3
fi

if [[ -z "$TASK_DIR" ]]; then
  if [[ "$NO_WATCHDOG" == "1" ]]; then
    exec "$DIR/await-worker.sh" --timeout-ms 900000 --match-taskid "$TASK_ID"
  fi
  wd_cmd=("$DIR/watchdog-worker.sh" --dispatch "$DISPATCH" --task "$TASK_ID")
  [[ -n "$CLI_TERMINAL" ]] && wd_cmd+=(--terminal "$CLI_TERMINAL")
  [[ "$CLI_KEEP_TERMINAL" == "1" ]] && wd_cmd+=(--keep-terminal)
  [[ "$CLI_AUTO_CLOSE" == "1" ]] && wd_cmd+=(--auto-close)
  exec "${wd_cmd[@]}"
fi

watch_out="$(mktemp)"
trap 'rm -f "$watch_out"' EXIT

watch_rc=0
if [[ "$NO_WATCHDOG" == "1" ]]; then
  "$DIR/await-worker.sh" --timeout-ms 900000 --match-taskid "$TASK_ID" | tee "$watch_out"
  watch_rc=${PIPESTATUS[0]}
else
  wd_cmd=("$DIR/watchdog-worker.sh" --dispatch "$DISPATCH" --task "$TASK_ID")
  [[ -n "$CLI_TERMINAL" ]] && wd_cmd+=(--terminal "$CLI_TERMINAL")
  [[ "$CLI_KEEP_TERMINAL" == "1" ]] && wd_cmd+=(--keep-terminal)
  [[ "$CLI_AUTO_CLOSE" == "1" ]] && wd_cmd+=(--auto-close)
  "${wd_cmd[@]}" | tee "$watch_out"
  watch_rc=${PIPESTATUS[0]}
fi

emit_worker_finished_safe "$watch_rc" 0 "$watch_out"
exit "$watch_rc"
