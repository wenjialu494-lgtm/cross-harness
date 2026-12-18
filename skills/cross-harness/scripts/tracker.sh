#!/usr/bin/env bash
# tracker.sh — Unified pluggable task-tracker dispatcher (mcp-dashboard / github / local)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

exec "${CROSS_HARNESS_PYTHON:-python3}" - "$SCRIPT_DIR" "$@" <<'PY'
import json
import os
import re
import subprocess
import sys

NAME_RE = re.compile(r"^[a-z0-9][a-z0-9-]*$")
VALID_ACTIONS = ("get", "update_stage", "attach_deliverables", "close")
VALUE_OPTIONS = {
    "--repo",
    "--tracker",
    "--task-id",
    "--state-dir",
    "--github-repo",
    "--expected-row-version",
    "--title",
    "--stage",
    "--status",
    "--note",
    "--deliverable",
    "--file",
    "--ref",
    "--summary",
}


def print_help():
    sys.stdout.write(
        "Usage:\n"
        "  tracker.sh [--repo <dir>] [--tracker <type>] [--json] <action> [action-options]\n"
        "  tracker.sh --list-trackers [--repo <dir>] [--json]\n\n"
        "Actions:\n"
        "  get                   --task-id <id>\n"
        "  update_stage          --task-id <id> --stage <STAGE> [--title <t>] [--status <s>] [--note <n>]\n"
        "  attach_deliverables   --task-id <id> [--deliverable <d>] [--file <p>] [--ref <k=v>]\n"
        "  close                 --task-id <id> [--expected-row-version <int>] [--deliverable <d>] [--file <p>] [--ref <k=v>] [--summary <s>]\n"
    )


def die(msg, code=2):
    sys.stderr.write(f"ERROR: {msg}\n")
    sys.exit(code)


def validate_trackers_dir(script_dir):
    script_dir_real = os.path.realpath(script_dir)
    trackers_raw = os.path.join(script_dir, "trackers")
    if os.path.islink(trackers_raw):
        die("trackers directory must not be a symlink")
    trackers_real = os.path.realpath(trackers_raw)
    if not trackers_real.startswith(script_dir_real + os.sep):
        die("trackers directory escapes scripts directory")
    if not os.path.isdir(trackers_real):
        die(f"trackers directory missing: {trackers_real}")
    return trackers_real


def list_trackers(script_dir):
    trackers_real = validate_trackers_dir(script_dir)
    found = []
    for fn in sorted(os.listdir(trackers_real)):
        if not fn.endswith(".sh"):
            continue
        name = fn[:-3]
        if not NAME_RE.match(name):
            continue
        p = os.path.join(trackers_real, fn)
        if os.path.islink(p):
            p_real = os.path.realpath(p)
            if not p_real.startswith(trackers_real + os.sep):
                continue
        else:
            p_real = os.path.realpath(p)
        if os.path.isfile(p_real) and os.access(p_real, os.X_OK):
            found.append(name)
    return found


def resolve_config(script_dir, repo_real):
    rpc = os.path.join(script_dir, "resolve-project-config.sh")
    if not os.path.isfile(rpc) or not os.access(rpc, os.X_OK):
        die(f"resolve-project-config.sh missing or not executable: {rpc}")
    proc = subprocess.run([rpc, "--repo", repo_real, "--json"], capture_output=True, text=True)
    if proc.returncode != 0:
        err = proc.stderr.strip() or proc.stdout.strip() or "config resolution failed"
        die(err, 2)
    try:
        cfg_data = json.loads(proc.stdout)
    except json.JSONDecodeError as exc:
        die(f"invalid config resolver JSON: {exc}", 2)
    return proc.stdout, cfg_data


def format_human_summary(tracker_name, action, repo_real, result):
    parts = [f"tracker={tracker_name}", f"action={action}", f"repo={repo_real}"]
    if isinstance(result, dict):
        if "tool" in result:
            parts.append(f"tool={result['tool']}")
        if "task_id" in result:
            parts.append(f"task_id={result['task_id']}")
        elif "issue" in result:
            parts.append(f"issue={result['issue']}")
        elif "number" in result:
            parts.append(f"issue={result['number']}")
        if "stage" in result:
            parts.append(f"stage={result['stage']}")
        if "status" in result:
            parts.append(f"status={result['status']}")
        elif "state" in result:
            parts.append(f"state={result['state']}")
    return "OK: " + " ".join(parts)


def main():
    script_dir = sys.argv[1]
    raw_args = sys.argv[2:]

    repo_arg = "."
    tracker_cli_set = False
    tracker_cli_val = ""
    json_mode = False
    list_mode = False
    help_mode = False
    non_global = []

    i = 0
    while i < len(raw_args):
        tok = raw_args[i]
        if tok in ("-h", "--help"):
            help_mode = True
            i += 1
        elif tok == "--json":
            json_mode = True
            i += 1
        elif tok == "--list-trackers":
            list_mode = True
            i += 1
        elif tok == "--repo":
            if i + 1 >= len(raw_args):
                die("missing value for --repo")
            repo_arg = raw_args[i + 1]
            i += 2
        elif tok.startswith("--repo="):
            repo_arg = tok.split("=", 1)[1]
            i += 1
        elif tok == "--tracker":
            if i + 1 >= len(raw_args):
                die("missing value for --tracker")
            tracker_cli_set = True
            tracker_cli_val = raw_args[i + 1]
            i += 2
        elif tok.startswith("--tracker="):
            tracker_cli_set = True
            tracker_cli_val = tok.split("=", 1)[1]
            i += 1
        else:
            non_global.append(tok)
            i += 1

    if help_mode and not non_global and not list_mode:
        print_help()
        sys.exit(0)

    if not repo_arg or not os.path.isdir(repo_arg):
        die(f"repository directory does not exist: {repo_arg!r}")
    repo_real = os.path.realpath(repo_arg)

    if list_mode:
        if non_global:
            die(f"unexpected arguments with --list-trackers: {' '.join(non_global)}")
        trackers = list_trackers(script_dir)
        if json_mode:
            sys.stdout.write(json.dumps(trackers, ensure_ascii=False) + "\n")
        else:
            sys.stdout.write("\n".join(trackers) + ("\n" if trackers else ""))
        sys.exit(0)

    # Identify action while allowing adapter options before or after <action>.
    action = None
    j = 0
    while j < len(non_global):
        tok = non_global[j]
        if tok == "--":
            if j + 1 < len(non_global) and action is None:
                action = non_global[j + 1]
            break
        if tok.startswith("--"):
            if "=" not in tok and tok in VALUE_OPTIONS:
                j += 2
            else:
                j += 1
            continue
        if tok.startswith("-"):
            j += 1
            continue
        if action is None:
            action = tok
            break
        j += 1

    if action is None:
        die("missing action (expected one of: get, update_stage, attach_deliverables, close)")
    if action not in VALID_ACTIONS:
        die(f"unknown action {action!r} (expected one of: {', '.join(VALID_ACTIONS)})")

    cfg_json_raw, cfg_data = resolve_config(script_dir, repo_real)

    if tracker_cli_set:
        tracker_name = tracker_cli_val
    else:
        tracker_name = cfg_data.get("config", {}).get("tracker", {}).get("type") or "mcp-dashboard"

    if not isinstance(tracker_name, str) or not NAME_RE.match(tracker_name):
        die(f"invalid tracker name: {tracker_name!r}")

    trackers_real = validate_trackers_dir(script_dir)
    adapter_raw = os.path.join(trackers_real, f"{tracker_name}.sh")
    adapter_real = os.path.realpath(adapter_raw)
    if not adapter_real.startswith(trackers_real + os.sep):
        die(f"tracker adapter escapes trackers directory: {tracker_name}")
    if not os.path.isfile(adapter_real) or not os.access(adapter_real, os.X_OK):
        die(f"tracker adapter not found or not executable: {adapter_raw}")

    env = dict(os.environ)
    env["TRACKER_REPO_DIR"] = repo_real
    env["TRACKER_CONFIG_JSON"] = cfg_json_raw
    env["TRACKER_OUTPUT_FORMAT"] = "result_json"

    proc = subprocess.run([adapter_real] + raw_args, capture_output=True, text=True, env=env)
    if proc.returncode != 0:
        if proc.stderr:
            sys.stderr.write(proc.stderr)
            if not proc.stderr.endswith("\n"):
                sys.stderr.write("\n")
        else:
            sys.stderr.write(f"ERROR: tracker adapter '{tracker_name}' failed with exit code {proc.returncode}\n")
        sys.exit(proc.returncode)

    try:
        result = json.loads(proc.stdout)
    except json.JSONDecodeError as exc:
        die(f"tracker adapter '{tracker_name}' returned invalid JSON: {exc}", 1)

    if json_mode:
        envelope = {
            "schema_version": 1,
            "ok": True,
            "tracker": tracker_name,
            "action": action,
            "repo": repo_real,
            "result": result,
        }
        sys.stdout.write(json.dumps(envelope, ensure_ascii=False) + "\n")
    else:
        sys.stdout.write(format_human_summary(tracker_name, action, repo_real, result) + "\n")


if __name__ == "__main__":
    main()
PY
