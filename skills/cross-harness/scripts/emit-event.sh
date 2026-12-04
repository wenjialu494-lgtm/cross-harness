#!/usr/bin/env bash
# emit-event.sh — Zero-dependency concurrent-safe structured event writer for cross-harness.
# Writes compact UTF-8 JSON lines to <task_dir>/evidence/events.jsonl (schema_version: 1).
# Exit codes: 0=success (empty stdout), 1=I/O error, 2=usage/schema/path-safety error.
set -euo pipefail

exec python3 - "$@" <<'PY'
import datetime
import errno
import fcntl
import json
import math
import os
import re
import sys

VALID_EVENTS = {"worker_created", "task_dispatched", "worker_finished", "gate_checked"}
VALID_OUTCOMES = {
    "succeeded",
    "failed",
    "escalated",
    "question",
    "timeout",
    "startup_failed",
    "hard_error",
    "nudges_exhausted",
}
VALID_OVERALLS = {"pass", "fail"}

EXACT_SENSITIVE_KEYS = {
    "env",
    "environ",
    "token",
    "access_token",
    "refresh_token",
    "id_token",
    "auth_token",
    "cookie",
    "set_cookie",
    "secret",
    "client_secret",
    "password",
    "passwd",
    "api_key",
    "apikey",
    "authorization",
    "private_key",
    "credential",
    "credentials",
}

SENSITIVE_WORDS = {
    "token",
    "cookie",
    "secret",
    "password",
    "passwd",
    "apikey",
    "authorization",
    "credential",
    "credentials",
    "environ",
}

SENSITIVE_PAIRS = {
    ("api", "key"),
    ("set", "cookie"),
    ("private", "key"),
}

TRUNCATE_FIELDS = {
    "downgrade_reason",
    "escalation_reason",
    "same_family_reason",
    "reason",
    "summary",
    "error",
    "message",
    "note",
    "blocked_reason",
    "detail",
}

RE_BEARER = re.compile(r"Bearer\s+[A-Za-z0-9._\-~+/]+=*")
RE_SECRET_TOKEN = re.compile(
    r"(?:sk-[A-Za-z0-9_-]{16,}|ghp_[A-Za-z0-9]{20,}|gho_[A-Za-z0-9]{20,}|xox[baprs]-[A-Za-z0-9-]+|AKIA[0-9A-Z]{16})"
)
RE_KV_SECRET = re.compile(
    r"(?i)\b(token|access_token|refresh_token|secret|password|passwd|api_key|apikey|cookie|authorization)\s*[:=]\s*[^\s;,&\"']+"
)


def print_help():
    sys.stdout.write(
        "Usage: emit-event.sh --task-dir <dir> --event <worker_created|task_dispatched|worker_finished|gate_checked> [options]\n\n"
        "Options:\n"
        "  --task-dir <dir>           Required. Target task directory (writes <task_dir>/evidence/events.jsonl)\n"
        "  --event <type>             Required. Event type enum\n"
        "  --task-id <id>             Optional. Override task_id from task_plan.md\n"
        "  --stage <stage>            Optional. Override current_stage from task_plan.md\n"
        "  --ts <iso8601>             Optional. Override ISO 8601 timestamp\n"
        "  --role <role>              Optional. Worker role\n"
        "  --provider <name>          Optional. Provider name\n"
        "  --family <name>            Optional. Model family\n"
        "  --model <name>             Optional. Model name\n"
        "  --effort <level>           Optional. Effort level\n"
        "  --profile <name>           Optional. Profile name\n"
        "  --orca-task-id <id>        Optional. Orca task ID\n"
        "  --dispatch-id <id>         Optional. Orca dispatch ID\n"
        "  --run-id <id>              Optional. Orca run ID\n"
        "  --terminal-handle <h>      Optional. Orca terminal handle\n"
        "  --outcome <outcome>        Optional. worker_finished outcome enum\n"
        "  --exit-code <int>          Optional. Integer exit code\n"
        "  --started-at <iso8601>     Optional. ISO 8601 start timestamp\n"
        "  --duration-s <float>       Optional. Non-negative duration in seconds\n"
        "  --sha <sha>                Optional. Git short SHA\n"
        "  --overall <pass|fail>      Optional. gate_checked overall status\n"
        "  --strict-escape <0|1|bool> Optional. Whether G9 strict escape is enabled\n"
        "  --payload-json <json>      Optional. JSON object of extra fields (mutually exclusive with --payload-stdin)\n"
        "  --payload-stdin            Optional. Read JSON object from stdin\n"
        "  -h, --help                 Show this help and exit 0\n"
    )


def die(code, msg):
    sys.stderr.write(f"ERROR: {msg}\n")
    sys.exit(code)


def check_no_nul(val, context="argument"):
    if isinstance(val, str):
        if "\x00" in val:
            die(2, f"NUL byte detected in {context}")
    elif isinstance(val, dict):
        for k, v in val.items():
            check_no_nul(k, f"{context} key")
            check_no_nul(v, f"{context}.{k}")
    elif isinstance(val, list):
        for item in val:
            check_no_nul(item, context)


def parse_iso8601(raw, field_name):
    if not isinstance(raw, str) or not raw.strip():
        die(2, f"invalid ISO 8601 timestamp for {field_name}: {raw!r}")
    s = raw.strip()
    if "T" not in s and "t" not in s and " " not in s:
        die(2, f"invalid ISO 8601 datetime for {field_name}: {raw!r}")
    norm = s[:-1] + "+00:00" if s.endswith("Z") else s
    try:
        dt = datetime.datetime.fromisoformat(norm)
    except ValueError:
        die(2, f"invalid ISO 8601 datetime for {field_name}: {raw!r}")
    if dt.tzinfo is None:
        die(2, f"ISO 8601 datetime for {field_name} must include timezone offset: {raw!r}")
    return s


def parse_bool_flag(raw, field_name):
    if isinstance(raw, bool):
        return raw
    s = str(raw).strip().lower()
    if s in ("1", "true", "yes"):
        return True
    if s in ("0", "false", "no"):
        return False
    die(2, f"invalid boolean for {field_name}: {raw!r}")


def read_task_plan_scalars(plan_path):
    res = {}
    if not os.path.isfile(plan_path):
        return res
    try:
        with open(plan_path, "r", encoding="utf-8", errors="replace") as fh:
            for line in fh:
                m = re.match(r"^\s*([A-Za-z0-9_]+)\s*:\s*(.*?)\s*$", line)
                if not m:
                    continue
                key = m.group(1)
                if key not in ("task_id", "current_stage"):
                    continue
                val = re.sub(r"\s+#.*$", "", m.group(2)).strip()
                if (val.startswith('"') and val.endswith('"')) or (val.startswith("'") and val.endswith("'")):
                    if len(val) >= 2:
                        val = val[1:-1]
                if val:
                    res[key] = val
    except OSError:
        return res
    return res


def is_sensitive_key(key):
    kl = str(key).lower()
    if kl in EXACT_SENSITIVE_KEYS:
        return True
    parts = [p for p in re.split(r"[_.\-]+", kl) if p]
    for p in parts:
        if p in SENSITIVE_WORDS:
            return True
    for i in range(len(parts) - 1):
        if (parts[i], parts[i + 1]) in SENSITIVE_PAIRS:
            return True
    return False


def scrub_string(s, field_name=None):
    s = RE_BEARER.sub("Bearer [REDACTED]", s)
    s = RE_SECRET_TOKEN.sub("[REDACTED]", s)
    s = RE_KV_SECRET.sub(r"\1=[REDACTED]", s)
    if field_name in TRUNCATE_FIELDS and len(s) > 1024:
        s = s[:1021] + "..."
    return s


def sanitize_value(val, field_name=None, event_type=None, in_gate_plugins=False):
    if isinstance(val, dict):
        out = {}
        for k, v in val.items():
            if (
                in_gate_plugins
                and event_type == "gate_checked"
                and isinstance(v, str)
                and v in ("ok", "na", "warn", "fail")
            ):
                out[k] = v
            elif is_sensitive_key(k):
                out[k] = "[REDACTED]"
            else:
                child_in_gate_plugins = (
                    field_name is None
                    and event_type == "gate_checked"
                    and k == "plugins"
                    and isinstance(v, dict)
                )
                out[k] = sanitize_value(
                    v,
                    k,
                    event_type=event_type,
                    in_gate_plugins=child_in_gate_plugins,
                )
        return out
    if isinstance(val, list):
        return [
            sanitize_value(item, None, event_type=event_type, in_gate_plugins=False)
            for item in val
        ]
    if isinstance(val, str):
        return scrub_string(val, field_name)
    return val


def main():
    argv = sys.argv[1:]
    for a in argv:
        check_no_nul(a, "CLI argument")

    value_flags = {
        "--task-dir",
        "--event",
        "--task-id",
        "--stage",
        "--ts",
        "--role",
        "--provider",
        "--family",
        "--model",
        "--effort",
        "--profile",
        "--orca-task-id",
        "--dispatch-id",
        "--run-id",
        "--terminal-handle",
        "--outcome",
        "--exit-code",
        "--started-at",
        "--duration-s",
        "--sha",
        "--overall",
        "--strict-escape",
        "--payload-json",
    }

    opts = {}
    payload_stdin = False
    i = 0
    while i < len(argv):
        arg = argv[i]
        if arg in ("-h", "--help"):
            print_help()
            sys.exit(0)
        elif arg == "--payload-stdin":
            payload_stdin = True
            i += 1
        elif arg in value_flags:
            if i + 1 >= len(argv):
                die(2, f"missing value for {arg}")
            opts[arg] = argv[i + 1]
            i += 2
        else:
            die(2, f"unknown argument: {arg}")

    if "--payload-json" in opts and payload_stdin:
        die(2, "--payload-json and --payload-stdin are mutually exclusive")

    task_dir = opts.get("--task-dir", "")
    event_type = opts.get("--event", "")
    if not task_dir:
        die(2, "--task-dir is required")
    if not event_type:
        die(2, "--event is required")
    if event_type not in VALID_EVENTS:
        die(2, f"unknown event type: {event_type}")

    payload = {}
    raw_payload_text = None
    if "--payload-json" in opts:
        raw_payload_text = opts["--payload-json"]
    elif payload_stdin:
        raw_bytes = sys.stdin.buffer.read()
        if b"\x00" in raw_bytes:
            die(2, "NUL byte detected in --payload-stdin")
        raw_payload_text = raw_bytes.decode("utf-8", errors="strict")

    if raw_payload_text is not None:
        check_no_nul(raw_payload_text, "payload JSON")
        try:
            parsed = json.loads(raw_payload_text)
        except Exception as exc:
            die(2, f"invalid JSON payload: {exc}")
        if not isinstance(parsed, dict):
            die(2, "payload JSON must be an object")
        check_no_nul(parsed, "payload JSON")
        payload = parsed

    # Path safety 4-step checks
    if not os.path.isdir(task_dir):
        die(2, f"--task-dir does not exist or is not a directory: {task_dir}")
    task_dir_real = os.path.realpath(task_dir)
    if task_dir_real == "/":
        die(2, "--task-dir cannot resolve to /")

    evidence_dir = os.path.join(task_dir_real, "evidence")
    if os.path.islink(evidence_dir):
        ev_real = os.path.realpath(evidence_dir)
        if not (ev_real == task_dir_real or ev_real.startswith(task_dir_real + os.sep)):
            die(2, f"evidence symlink escapes task_dir: {evidence_dir} -> {ev_real}")
    if os.path.lexists(evidence_dir) and not os.path.isdir(evidence_dir):
        die(2, f"evidence path exists and is not a directory: {evidence_dir}")
    if not os.path.isdir(evidence_dir):
        try:
            os.makedirs(evidence_dir, exist_ok=True)
        except OSError as exc:
            die(1, f"failed to create evidence directory {evidence_dir}: {exc}")

    events_path = os.path.join(evidence_dir, "events.jsonl")
    if os.path.islink(events_path):
        die(2, f"events.jsonl must not be a symlink: {events_path}")
    if os.path.isdir(events_path):
        die(2, f"events.jsonl is a directory: {events_path}")

    # Build record from payload + explicit CLI flags (CLI wins)
    record = dict(payload)
    record["schema_version"] = 1
    record["event"] = event_type

    plan_scalars = read_task_plan_scalars(os.path.join(task_dir_real, "task_plan.md"))

    # task_id
    if "--task-id" in opts and opts["--task-id"] != "":
        record["task_id"] = opts["--task-id"]
    elif record.get("task_id") in (None, ""):
        record["task_id"] = plan_scalars.get("task_id")

    # stage
    if "--stage" in opts and opts["--stage"] != "":
        record["stage"] = opts["--stage"].upper()
    elif record.get("stage") not in (None, ""):
        record["stage"] = str(record["stage"]).upper()
    elif "current_stage" in plan_scalars:
        record["stage"] = plan_scalars["current_stage"].upper()
    else:
        record["stage"] = None

    # ts
    if "--ts" in opts:
        record["ts"] = parse_iso8601(opts["--ts"], "--ts")
    elif "ts" in record and record["ts"] is not None:
        record["ts"] = parse_iso8601(record["ts"], "ts")
    else:
        record["ts"] = datetime.datetime.now().astimezone().isoformat(timespec="seconds")

    # Optional string CLI mappings
    str_flag_map = {
        "--role": "role",
        "--provider": "provider",
        "--family": "family",
        "--model": "model",
        "--effort": "effort",
        "--profile": "profile",
        "--orca-task-id": "orca_task_id",
        "--dispatch-id": "dispatch_id",
        "--run-id": "run_id",
        "--terminal-handle": "terminal_handle",
    }
    for flag, key in str_flag_map.items():
        if flag in opts:
            record[key] = opts[flag] if opts[flag] != "" else None

    if "--sha" in opts:
        record["sha"] = opts["--sha"] if opts["--sha"] != "" else None
    elif "sha" in record and record["sha"] == "":
        record["sha"] = None

    if "--started-at" in opts:
        if opts["--started-at"] == "":
            record["started_at"] = None
        else:
            record["started_at"] = parse_iso8601(opts["--started-at"], "--started-at")
    elif "started_at" in record and record["started_at"] is not None:
        record["started_at"] = parse_iso8601(record["started_at"], "started_at")

    if "--exit-code" in opts:
        try:
            record["exit_code"] = int(opts["--exit-code"])
        except ValueError:
            die(2, f"invalid integer for --exit-code: {opts['--exit-code']!r}")
    elif "exit_code" in record and record["exit_code"] is not None:
        if isinstance(record["exit_code"], bool) or not isinstance(record["exit_code"], int):
            die(2, f"exit_code must be an integer: {record['exit_code']!r}")

    if "--duration-s" in opts:
        try:
            dur = float(opts["--duration-s"])
        except ValueError:
            die(2, f"invalid float for --duration-s: {opts['--duration-s']!r}")
        if math.isnan(dur) or math.isinf(dur) or dur < 0:
            die(2, f"duration_s must be a non-negative finite number: {opts['--duration-s']!r}")
        record["duration_s"] = round(dur, 3)
    elif "duration_s" in record and record["duration_s"] is not None:
        if isinstance(record["duration_s"], bool) or not isinstance(record["duration_s"], (int, float)):
            die(2, f"duration_s must be a number: {record['duration_s']!r}")
        dur = float(record["duration_s"])
        if math.isnan(dur) or math.isinf(dur) or dur < 0:
            die(2, f"duration_s must be non-negative: {record['duration_s']!r}")
        record["duration_s"] = round(dur, 3)

    if "--outcome" in opts:
        out_val = opts["--outcome"]
        if out_val not in VALID_OUTCOMES:
            die(2, f"invalid --outcome: {out_val!r}")
        record["outcome"] = out_val
    elif event_type == "worker_finished" and "outcome" in record and record["outcome"] is not None:
        if record["outcome"] not in VALID_OUTCOMES:
            die(2, f"invalid outcome: {record['outcome']!r}")

    if "--overall" in opts:
        ov_val = opts["--overall"]
        if ov_val not in VALID_OVERALLS:
            die(2, f"invalid --overall: {ov_val!r}")
        record["overall"] = ov_val
    elif event_type == "gate_checked" and "overall" in record and record["overall"] is not None:
        if record["overall"] not in VALID_OVERALLS:
            die(2, f"invalid overall: {record['overall']!r}")

    if "--strict-escape" in opts:
        record["strict_escape"] = parse_bool_flag(opts["--strict-escape"], "--strict-escape")
    elif "strict_escape" in record and record["strict_escape"] is not None:
        if not isinstance(record["strict_escape"], bool):
            record["strict_escape"] = parse_bool_flag(record["strict_escape"], "strict_escape")

    check_no_nul(record, "event record")
    sanitized = sanitize_value(record, event_type=event_type)
    # Preserve schema_version=1 and core envelope keys
    sanitized["schema_version"] = 1
    sanitized["ts"] = record["ts"]
    sanitized["event"] = event_type
    sanitized["task_id"] = record["task_id"]
    sanitized["stage"] = record["stage"]

    line_bytes = (json.dumps(sanitized, ensure_ascii=False, separators=(",", ":")) + "\n").encode("utf-8")

    open_flags = os.O_RDWR | os.O_CREAT | getattr(os, "O_NOFOLLOW", 0)
    try:
        fd = os.open(events_path, open_flags, 0o644)
    except OSError as exc:
        if exc.errno == errno.ELOOP:
            die(2, f"events.jsonl must not be a symlink: {events_path}")
        die(1, f"failed to open {events_path}: {exc}")

    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        size = os.lseek(fd, 0, os.SEEK_END)
        prefix = b""
        if size > 0:
            os.lseek(fd, size - 1, os.SEEK_SET)
            last_byte = os.read(fd, 1)
            if last_byte != b"\n":
                prefix = b"\n"
            os.lseek(fd, 0, os.SEEK_END)
        buf = prefix + line_bytes
        view = memoryview(buf)
        written = 0
        while written < len(buf):
            n = os.write(fd, view[written:])
            if n <= 0:
                raise OSError("short write to events.jsonl")
            written += n
        os.fsync(fd)
    except OSError as exc:
        die(1, f"failed to write {events_path}: {exc}")
    finally:
        try:
            fcntl.flock(fd, fcntl.LOCK_UN)
        except OSError:
            pass
        os.close(fd)


if __name__ == "__main__":
    main()
PY
