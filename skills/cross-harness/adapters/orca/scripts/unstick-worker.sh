#!/usr/bin/env bash
# unstick-worker.sh <dispatch_id> [spec_file]
# 驱散 worker 启动期卡页（Codex 为主；Antigravity 仅需识别“工作中/空闲”）（警告页/hooks trust 页），可选投喂任务书并验证进入 Working。
# 背景：Codex TUI 新会话常见三层卡页——①startup warnings(k dismiss)②hooks trust review(t trust + esc)
# ③hooks 汇总页(esc close)。setup_state=failed 时 orca 的任务注入不执行，需手动投喂 spec。
# 2026-10-21 三次实战（行15/行16 worker）后固化。
set -u
_INJECTED=""

DISPATCH="${1:?usage: unstick-worker.sh <dispatch_id> [spec_file]}"
SPEC_FILE="${2:-}"

HANDLE=$(orca orchestration worker-show --dispatch "$DISPATCH" --json 2>/dev/null \
  | python3 -c "import json,sys;r=json.load(sys.stdin)['result'];print((r.get('worker') or {}).get('agent_terminal_handle') or r.get('terminal') or '')" 2>/dev/null)
if [ -z "$HANDLE" ]; then echo "ERROR: cannot resolve terminal handle for $DISPATCH"; exit 1; fi

send() { orca terminal send --terminal "$HANDLE" --text "$1" >/dev/null 2>&1; }
read_tail() { orca orchestration worker-read --dispatch "$DISPATCH" 2>/dev/null | tail -25; }

# Antigravity (agy) TUI has no "Working" / "esc to interrupt": while busy it shows a braille spinner
# line ("⣽  Generating", "⣟  Running command…"); idle is an empty ">" prompt under a divider.
agy_working() { printf '%s\n' "$1" | tail -n 8 | grep -Eq '^[[:space:]]*[⠀-⣿]+[[:space:]]+[A-Za-z]'; }
agy_idle() { printf '%s\n' "$1" | grep -v '^[[:space:]]*$' | tail -n 1 | grep -Eq '^[[:space:]]*>[[:space:]]*$'; }

for i in $(seq 1 8); do
  OUT=$(read_tail)
  if agy_working "$OUT"; then echo "STATE: working (round $i)"; exit 0; fi
  if agy_idle "$OUT" && [ -n "$SPEC_FILE" ] && [ -z "$_INJECTED" ] && [ -f "$SPEC_FILE" ]; then
    orca terminal send --terminal "$HANDLE" --text "$(cat "$SPEC_FILE")" --enter >/dev/null 2>&1
    _INJECTED=1
    echo "STATE: spec injected (round $i)"
    sleep 3
    continue
  fi
  case "$OUT" in
    *"Working"*|*"esc to interrupt"*) echo "STATE: working (round $i)"; exit 0 ;;
    *"keep & next"*)              send "k" ;;
    *"review required"*|*"t trust"*) send "t" ;;
    *"esc back"*|*"esc close"*)   send $'\e' ;;
    *"Ask Codex to do anything"*)
      if [ -n "$SPEC_FILE" ] && [ -z "$_INJECTED" ]; then
        if [ ! -f "$SPEC_FILE" ]; then
          echo "ERROR: spec file not found: $SPEC_FILE (round $i)" >&2
          exit 2
        fi
        orca terminal send --terminal "$HANDLE" --text "$(cat "$SPEC_FILE")" --enter >/dev/null 2>&1
        _INJECTED=1
        echo "STATE: spec injected (round $i)"
      elif [ -n "$SPEC_FILE" ]; then
        echo "STATE: idle-at-prompt after injection; waiting for turn to start (round $i)"
      else
        echo "ERROR: idle-at-prompt and no spec file was provided (round $i)" >&2
        exit 2
      fi ;;
    *) sleep 3 ;;
  esac
  sleep 3
done

OUT=$(read_tail)
if agy_working "$OUT"; then echo "STATE: working (final)"; exit 0; fi
case "$OUT" in
  *"Working"*|*"esc to interrupt"*) echo "STATE: working (final)"; exit 0 ;;
  *) echo "STATE: still-stuck"; echo "$OUT" | tail -8; exit 2 ;;
esac
