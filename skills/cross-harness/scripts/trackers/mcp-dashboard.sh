#!/usr/bin/env bash
# trackers/mcp-dashboard.sh — Deterministic project-dashboard MCP bridge contract adapter
set -euo pipefail

exec python3 - "$@" <<'PY'
import json
import os
import re
import sys

VALID_ACTIONS = {"get", "update_stage", "attach_deliverables", "close"}
STAGE_TO_STATUS = {
    "INIT": "todo",
    "REQ": "design_in_progress",
    "DESIGN": "design_in_progress",
    "REVIEW": "design_in_progress",
    "PLAN": "design_done",
    "DEV": "in_progress",
    "TEST": "in_progress",
}
ALLOWED_STATUSES = {
    "todo",
    "design_in_progress",
    "design_done",
    "in_progress",
    "blocked",
    "pending_acceptance",
}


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


def parse_task_id(raw_id):
    if not isinstance(raw_id, str) or "\x00" in raw_id:
        die(f"invalid --task-id {raw_id!r}")
    s = raw_id.strip()
    if s.startswith("#"):
        s = s[1:]
    if not re.fullmatch(r"[0-9]+", s):
        die(f"invalid MCP --task-id {raw_id!r} (expected positive integer)")
    num = int(s)
    if num <= 0:
        die(f"invalid MCP --task-id {raw_id!r} (must be >= 1)")
    return num


def parse_ref_obj(raw_ref):
    if not isinstance(raw_ref, str) or "\x00" in raw_ref or "=" not in raw_ref:
        die(f"--ref must be in '<name>=<path_or_url>' format (got: {raw_ref!r})")
    k, v = raw_ref.split("=", 1)
    if not k.strip() or not v.strip():
        die(f"--ref key and value must be non-empty (got: {raw_ref!r})")
    return {"name": k.strip(), "path_or_url": v.strip(), "ref_type": "link"}


def parse_args(argv):
    opts = {
        "action": None,
        "task_id": None,
        "expected_row_version": None,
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
        elif tok in ("--repo", "--tracker", "--task-id", "--expected-row-version", "--title", "--stage", "--status", "--note", "--summary", "--deliverable", "--file", "--ref"):
            if i + 1 >= len(argv):
                die(f"missing value for {tok}")
            val = argv[i + 1]
            if tok == "--repo":
                opts["repo"] = val
            elif tok == "--tracker":
                pass
            elif tok == "--task-id":
                opts["task_id"] = val
            elif tok == "--expected-row-version":
                opts["expected_row_version"] = val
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
            elif k == "--expected-row-version":
                opts["expected_row_version"] = val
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


def emit_result(result, json_flag):
    if os.environ.get("TRACKER_OUTPUT_FORMAT") == "result_json" or json_flag:
        sys.stdout.write(json.dumps(result, ensure_ascii=False) + "\n")
    else:
        sys.stdout.write(
            f"OK: mcp_bridge tool={result.get('tool')} arguments={json.dumps(result.get('arguments'), ensure_ascii=False)}\n"
        )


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
    task_id = parse_task_id(opts["task_id"])

    workspace_id = cfg_tracker.get("workspace_id")

    validated_deliverables = []
    for d in opts["deliverables"]:
        if not isinstance(d, str) or "\x00" in d or not d.strip():
            die("--deliverable must be a non-empty string")
        validated_deliverables.append(d)

    validated_files = [
        {"path": validate_repo_relpath(fp, "file", repo_real)} for fp in opts["files"]
    ]
    validated_refs = [parse_ref_obj(r) for r in opts["refs"]]

    if action == "get":
        result = {
            "mode": "mcp_bridge",
            "mcp_server": "project-dashboard",
            "tool": "get_task",
            "arguments": {"task_id": task_id},
        }

    elif action == "update_stage":
        if opts["stage"] is None:
            die("update_stage requires --stage <STAGE>")
        stage_norm = opts["stage"].strip().upper()
        if stage_norm == "CLOSE":
            die("CLOSE stage is forbidden in update_stage (close_task-only); use the 'close' action instead")
        if stage_norm not in STAGE_TO_STATUS:
            die(f"invalid --stage {opts['stage']!r} (expected one of {sorted(STAGE_TO_STATUS.keys())})")
        if opts["status"] is not None:
            status_val = opts["status"].strip()
            if status_val == "done":
                die("--status done is forbidden in update_stage (close_task-only); use the 'close' action instead")
            if status_val not in ALLOWED_STATUSES:
                die(f"invalid --status {opts['status']!r} (expected one of {sorted(ALLOWED_STATUSES)})")
        else:
            status_val = STAGE_TO_STATUS[stage_norm]

        result = {
            "mode": "mcp_bridge",
            "mcp_server": "project-dashboard",
            "tool": "transition_task_status",
            "arguments": {"task_id": task_id, "status": status_val},
        }

    elif action == "attach_deliverables":
        if not validated_deliverables and not validated_files and not validated_refs:
            die("attach_deliverables requires at least one --deliverable, --file, or --ref")
        if not validated_deliverables and not validated_files:
            result = {
                "mode": "mcp_bridge",
                "mcp_server": "project-dashboard",
                "tool": "update_task",
                "arguments": {"task_id": task_id, "refs": validated_refs},
            }
        else:
            result = {
                "mode": "mcp_bridge",
                "mcp_server": "project-dashboard",
                "tool": "update_task_deliverables",
                "arguments": {
                    "task_id": task_id,
                    "deliverables": validated_deliverables,
                    "deliverable_files": validated_files,
                },
            }
            if validated_refs:
                result["followup_calls"] = [
                    {
                        "mcp_server": "project-dashboard",
                        "tool": "update_task",
                        "arguments": {"task_id": task_id, "refs": validated_refs},
                    }
                ]

    elif action == "close":
        raw_erv = opts["expected_row_version"]
        if raw_erv is None or not re.fullmatch(r"[0-9]+", str(raw_erv).strip()):
            die("close requires --expected-row-version <non-negative integer>")
        erv = int(str(raw_erv).strip())
        delivs = list(validated_deliverables)
        if opts["summary"] is not None and opts["summary"].strip():
            delivs.append(f"summary: {opts['summary']}")
        result = {
            "mode": "mcp_bridge",
            "mcp_server": "project-dashboard",
            "tool": "close_task",
            "arguments": {
                "task_id": task_id,
                "expected_row_version": erv,
                "refs": validated_refs,
                "deliverables": delivs,
                "deliverable_files": validated_files,
                "subtasks": [],
            },
        }

    if type(workspace_id) is int and workspace_id > 0:
        result["workspace_id"] = workspace_id

    emit_result(result, opts["json"])


if __name__ == "__main__":
    main()
PY
