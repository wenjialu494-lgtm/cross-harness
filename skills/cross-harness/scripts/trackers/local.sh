#!/usr/bin/env bash
# trackers/local.sh — Zero-external-dependency local JSON task tracker adapter
set -euo pipefail

exec python3 - "$@" <<'PY'
import datetime
import fcntl
import json
import os
import re
import sys

TASK_ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$")
VALID_STAGES = {"INIT", "REQ", "DESIGN", "REVIEW", "PLAN", "DEV", "TEST", "CLOSE"}
VALID_ACTIONS = {"get", "update_stage", "attach_deliverables", "close"}


def die(msg, code=2):
    sys.stderr.write(f"ERROR: {msg}\n")
    sys.exit(code)


def is_strict_within(target_real, root_real):
    return target_real != root_real and target_real.startswith(root_real + os.sep)


def validate_repo_relpath(raw_path, field_name, repo_real):
    if not isinstance(raw_path, str) or "\x00" in raw_path:
        die(f"'{field_name}' contains illegal value or null byte")
    p = raw_path.strip()
    if not p:
        die(f"'{field_name}' must not be empty")
    if os.path.isabs(p) or p.startswith("/") or p.startswith("~") or "\\" in p:
        die(f"'{field_name}' must be a relative path inside repository (got: {raw_path!r})")
    raw_parts = p.split("/")
    if ".." in raw_parts:
        die(f"'{field_name}' must not contain '..' traversal (got: {raw_path!r})")
    parts = [seg for seg in raw_parts if seg and seg != "."]
    if not parts:
        die(f"'{field_name}' must point to a path inside repository (got: {raw_path!r})")
    rel = "/".join(parts)
    target_real = os.path.realpath(os.path.join(repo_real, rel))
    if not is_strict_within(target_real, repo_real):
        die(f"'{field_name}' escapes repository root after symlink resolution: {raw_path!r}")
    return rel


def validate_ref(raw_ref):
    if not isinstance(raw_ref, str) or "\x00" in raw_ref:
        die("invalid --ref value")
    if "=" not in raw_ref:
        die(f"--ref must be in '<name>=<path_or_url>' format (got: {raw_ref!r})")
    k, v = raw_ref.split("=", 1)
    if not k.strip() or not v.strip():
        die(f"--ref key and value must be non-empty (got: {raw_ref!r})")
    return f"{k.strip()}={v.strip()}"


def validate_task_id(raw_id):
    if not isinstance(raw_id, str) or "\x00" in raw_id or not TASK_ID_RE.match(raw_id):
        die(f"invalid --task-id {raw_id!r} (must match {TASK_ID_RE.pattern})")
    return raw_id


def parse_args(argv):
    opts = {
        "action": None,
        "task_id": None,
        "state_dir": None,
        "title": None,
        "stage": None,
        "status": None,
        "note": None,
        "summary": None,
        "deliverables": [],
        "files": [],
        "refs": [],
        "json": False,
        "repo": None,
    }
    i = 0
    while i < len(argv):
        tok = argv[i]
        if tok == "--json":
            opts["json"] = True
            i += 1
        elif tok in ("--repo", "--tracker", "--task-id", "--state-dir", "--title", "--stage", "--status", "--note", "--summary", "--deliverable", "--file", "--ref"):
            if i + 1 >= len(argv):
                die(f"missing value for {tok}")
            val = argv[i + 1]
            if tok == "--repo":
                opts["repo"] = val
            elif tok == "--tracker":
                pass
            elif tok == "--task-id":
                opts["task_id"] = val
            elif tok == "--state-dir":
                opts["state_dir"] = val
            elif tok == "--title":
                opts["title"] = val
            elif tok == "--stage":
                opts["stage"] = val
            elif tok == "--status":
                opts["status"] = val
            elif tok == "--note":
                opts["note"] = val
            elif tok == "--summary":
                opts["summary"] = val
            elif tok == "--deliverable":
                opts["deliverables"].append(val)
            elif tok == "--file":
                opts["files"].append(val)
            elif tok == "--ref":
                opts["refs"].append(val)
            i += 2
        elif tok.startswith("--") and "=" in tok:
            k, val = tok.split("=", 1)
            if k == "--repo":
                opts["repo"] = val
            elif k == "--tracker":
                pass
            elif k == "--task-id":
                opts["task_id"] = val
            elif k == "--state-dir":
                opts["state_dir"] = val
            elif k == "--title":
                opts["title"] = val
            elif k == "--stage":
                opts["stage"] = val
            elif k == "--status":
                opts["status"] = val
            elif k == "--note":
                opts["note"] = val
            elif k == "--summary":
                opts["summary"] = val
            elif k == "--deliverable":
                opts["deliverables"].append(val)
            elif k == "--file":
                opts["files"].append(val)
            elif k == "--ref":
                opts["refs"].append(val)
            else:
                die(f"unknown option: {k}")
            i += 1
        elif tok.startswith("-"):
            die(f"unknown option: {tok}")
        else:
            if opts["action"] is None:
                opts["action"] = tok
            else:
                die(f"unexpected positional argument: {tok}")
            i += 1
    return opts


def atomic_write_json(target_path, record):
    parent = os.path.dirname(target_path)
    base = os.path.basename(target_path)
    tmp_path = os.path.join(parent, f".{base}.{os.getpid()}.tmp")
    payload = json.dumps(record, ensure_ascii=False, indent=2) + "\n"
    try:
        with open(tmp_path, "w", encoding="utf-8") as tf:
            tf.write(payload)
            tf.flush()
            os.fsync(tf.fileno())
        os.replace(tmp_path, target_path)
    except Exception:
        try:
            if os.path.exists(tmp_path):
                os.unlink(tmp_path)
        except OSError:
            pass
        raise


def now_iso():
    return datetime.datetime.now().astimezone().isoformat(timespec="seconds")


def main():
    opts = parse_args(sys.argv[1:])
    action = opts["action"]
    if action not in VALID_ACTIONS:
        die(f"unknown or missing action: {action!r}")

    repo_env = os.environ.get("TRACKER_REPO_DIR") or opts["repo"] or "."
    if not os.path.isdir(repo_env):
        die(f"repository directory does not exist: {repo_env!r}")
    repo_real = os.path.realpath(repo_env)

    cfg_raw = os.environ.get("TRACKER_CONFIG_JSON", "")
    cfg_tracker = {}
    if cfg_raw.strip():
        try:
            cfg_tracker = json.loads(cfg_raw).get("config", {}).get("tracker", {}) or {}
        except json.JSONDecodeError as exc:
            die(f"invalid TRACKER_CONFIG_JSON: {exc}")

    if opts["task_id"] is None:
        die("missing required --task-id")
    task_id = validate_task_id(opts["task_id"])

    if opts["state_dir"] is not None:
        state_dir_raw = opts["state_dir"]
    elif cfg_tracker.get("path"):
        state_dir_raw = cfg_tracker["path"]
    else:
        state_dir_raw = ".cross-harness/tasks"

    state_dir_rel = validate_repo_relpath(state_dir_raw, "state-dir", repo_real)
    state_dir_real = os.path.realpath(os.path.join(repo_real, state_dir_rel))
    target_path = os.path.join(state_dir_real, f"{task_id}.json")
    lock_path = os.path.join(state_dir_real, f"{task_id}.json.lock")

    # Validate action-specific arguments upfront (fail-closed exit 2 before touching disk)
    stage_norm = None
    if action == "update_stage":
        if opts["stage"] is None:
            die("update_stage requires --stage <STAGE>")
        stage_norm = opts["stage"].strip().upper()
        if stage_norm not in VALID_STAGES:
            die(f"invalid --stage {opts['stage']!r} (expected one of {sorted(VALID_STAGES)})")
        if opts["status"] is not None and not opts["status"].strip():
            die("--status must not be empty")

    validated_deliverables = []
    for d in opts["deliverables"]:
        if not isinstance(d, str) or "\x00" in d or not d.strip():
            die("--deliverable must be a non-empty string")
        validated_deliverables.append(d)
    for fp in opts["files"]:
        rel = validate_repo_relpath(fp, "file", repo_real)
        validated_deliverables.append(f"file:{rel}")

    validated_refs = [validate_ref(r) for r in opts["refs"]]

    if action == "attach_deliverables":
        if not validated_deliverables and not validated_refs:
            die("attach_deliverables requires at least one --deliverable, --file, or --ref")

    if action == "get":
        if not os.path.isfile(target_path):
            die(f"task not found: {task_id}", 1)
        try:
            with open(target_path, "r", encoding="utf-8") as f:
                record = json.load(f)
        except Exception as exc:
            die(f"failed to read task '{task_id}': {exc}", 1)
        emit_result(record, opts["json"])
        return

    if action in ("attach_deliverables", "close") and not os.path.isfile(target_path):
        die(f"task not found: {task_id}", 1)

    if action == "update_stage":
        os.makedirs(state_dir_real, exist_ok=True)

    with open(lock_path, "a+", encoding="utf-8") as lock_f:
        fcntl.flock(lock_f.fileno(), fcntl.LOCK_EX)
        try:
            ts = now_iso()
            if action == "update_stage":
                if os.path.isfile(target_path):
                    with open(target_path, "r", encoding="utf-8") as f:
                        record = json.load(f)
                    record["stage"] = stage_norm
                    if opts["title"] is not None:
                        record["title"] = opts["title"]
                    if opts["status"] is not None:
                        record["status"] = opts["status"].strip()
                    if opts["note"] is not None:
                        record["note"] = opts["note"]
                    record["updated_at"] = ts
                else:
                    record = {
                        "schema_version": 1,
                        "task_id": task_id,
                        "stage": stage_norm,
                        "status": opts["status"].strip() if opts["status"] is not None else "in_progress",
                        "deliverables": [],
                        "refs": [],
                        "created_at": ts,
                        "updated_at": ts,
                    }
                    if opts["title"] is not None:
                        record["title"] = opts["title"]
                    if opts["note"] is not None:
                        record["note"] = opts["note"]
                atomic_write_json(target_path, record)

            elif action == "attach_deliverables":
                if not os.path.isfile(target_path):
                    die(f"task not found: {task_id}", 1)
                with open(target_path, "r", encoding="utf-8") as f:
                    record = json.load(f)
                existing_delivs = record.setdefault("deliverables", [])
                existing_refs = record.setdefault("refs", [])
                changed = False
                for item in validated_deliverables:
                    if item not in existing_delivs:
                        existing_delivs.append(item)
                        changed = True
                for ref_item in validated_refs:
                    if ref_item not in existing_refs:
                        existing_refs.append(ref_item)
                        changed = True
                if changed:
                    record["updated_at"] = ts
                    atomic_write_json(target_path, record)

            elif action == "close":
                if not os.path.isfile(target_path):
                    die(f"task not found: {task_id}", 1)
                with open(target_path, "r", encoding="utf-8") as f:
                    record = json.load(f)
                existing_delivs = record.setdefault("deliverables", [])
                existing_refs = record.setdefault("refs", [])
                changed = False
                for item in validated_deliverables:
                    if item not in existing_delivs:
                        existing_delivs.append(item)
                        changed = True
                for ref_item in validated_refs:
                    if ref_item not in existing_refs:
                        existing_refs.append(ref_item)
                        changed = True
                if opts["summary"] is not None and record.get("summary") != opts["summary"]:
                    record["summary"] = opts["summary"]
                    changed = True
                already_closed = record.get("status") == "done" and bool(record.get("closed_at"))
                if not already_closed:
                    record["status"] = "done"
                    record["closed_at"] = ts
                    changed = True
                if changed:
                    record["updated_at"] = ts
                    atomic_write_json(target_path, record)
        finally:
            fcntl.flock(lock_f.fileno(), fcntl.LOCK_UN)

    emit_result(record, opts["json"])


def emit_result(record, json_flag):
    if os.environ.get("TRACKER_OUTPUT_FORMAT") == "result_json" or json_flag:
        sys.stdout.write(json.dumps(record, ensure_ascii=False) + "\n")
    else:
        sys.stdout.write(
            f"OK: task_id={record.get('task_id')} stage={record.get('stage')} status={record.get('status')}\n"
        )


if __name__ == "__main__":
    main()
PY
