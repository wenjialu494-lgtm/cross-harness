#!/usr/bin/env bash
# cross-harness-orca worker guard for Antigravity (agy) — Stop hook adapter.
#
# Translates agy's Stop event into the protocol worker-stop-hook.sh already speaks
# (Claude/Codex style) and translates the answer back:
#   worker-stop-hook.sh  {"decision":"block","reason":...}  ->  agy {"decision":"continue","reason":...}
#   anything else                                           ->  agy {"decision":""}   (allow stop)
#
# agy's Stop payload carries no last-assistant-message, only transcriptPath; the last
# PLANNER_RESPONSE row of that transcript is what the hard-error detection needs.
# Zero impact on human sessions: no ORCA_CROSS_HARNESS_WORKER=1 => stop is always allowed.
set -euo pipefail

payload="$(cat 2>/dev/null || true)"

allow_stop() {
  printf '{"decision":""}\n'
  exit 0
}

[[ "${ORCA_CROSS_HARNESS_WORKER:-0}" == "1" ]] || allow_stop

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

translated="$(python3 - "$payload" <<'PY'
import json, os, sys

raw = sys.argv[1]
try:
    data = json.loads(raw) if raw.strip() else {}
except Exception:
    data = {}

# Background commands still running: the agent is not really done, never nudge.
if data.get("fullyIdle") is False:
    print("SKIP")
    raise SystemExit(0)

last = ""
path = os.path.expanduser(str(data.get("transcriptPath") or ""))
if path and os.path.isfile(path):
    try:
        with open(path, encoding="utf-8") as fh:
            for line in fh:
                line = line.strip()
                if not line:
                    continue
                try:
                    row = json.loads(line)
                except Exception:
                    continue
                if row.get("type") == "PLANNER_RESPONSE" and isinstance(row.get("content"), str) and row["content"].strip():
                    last = row["content"]
    except OSError:
        pass

err = str(data.get("error") or "")
if err:
    last = (last + "\n" + err).strip()
print(json.dumps({"last_assistant_message": last}, ensure_ascii=False))
PY
)"

[[ "$translated" != "SKIP" ]] || allow_stop

result="$(printf '%s' "$translated" | bash "$SCRIPT_DIR/worker-stop-hook.sh" 2>/dev/null || true)"

python3 - "$result" <<'PY'
import json, sys
try:
    out = json.loads(sys.argv[1]) if sys.argv[1].strip() else {}
except Exception:
    out = {}
if isinstance(out, dict) and out.get("decision") == "block":
    print(json.dumps({"decision": "continue", "reason": out.get("reason", "")}, ensure_ascii=False))
else:
    print('{"decision":""}')
PY
