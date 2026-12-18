#!/usr/bin/env bash
# cross-harness-orca/scripts/runners/orca.sh — External pluggable Orca runner adapter
# Implements the cross-harness runner.sh plugin contract via Dependency Inversion:
# cross-harness-orca plugs INTO cross-harness (via CROSS_HARNESS_RUNNER_DIR or ~/.cross-harness/runners/orca.sh),
# while cross-harness itself retains zero dependency on Orca.
set -euo pipefail

ORCA_SCRIPTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

exec python3 - "$ORCA_SCRIPTS_DIR" "$@" <<'PY'
import json
import os
import shutil
import subprocess
import sys

VALID_ROLES = {"spec", "design-reviewer", "diagnosis", "implementer", "reviewer", "validator", "records"}


def die(msg, code=2):
    sys.stderr.write(f"ERROR: {msg}\n")
    sys.exit(code)


def parse_args(argv):
    if not argv:
        die("missing action")
    action = argv[0]
    opts = {
        "repo": os.environ.get("CROSS_HARNESS_REPO_ROOT", "."),
        "role": "implementer",
        "provider": "",
        "model": "",
        "effort": "",
        "spec_file": "",
        "worktree": False,
        "branch": "",
        "task_dir": "",
        "task_id": "",
        "stage": "",
        "timeout": 0,
        "output_file": "",
        "scope_file": "",
        "run_id": "",
        "dry_run": False,
        "auto_close_on_done": (
            os.environ.get("ORCA_AUTO_CLOSE_ON_DONE", os.environ.get("CROSS_HARNESS_AUTO_CLOSE_ON_DONE", "1")).strip() != "0"
        ),
    }
    i = 1
    while i < len(argv):
        t = argv[i]
        if t == "--worktree":
            opts["worktree"] = True
            i += 1
        elif t == "--no-worktree":
            opts["worktree"] = False
            i += 1
        elif t == "--dry-run":
            opts["dry_run"] = True
            i += 1
        elif t == "--keep-terminal":
            opts["auto_close_on_done"] = False
            i += 1
        elif t == "--auto-close":
            opts["auto_close_on_done"] = True
            i += 1
        elif t in (
            "--repo", "--role", "--provider", "--model", "--effort",
            "--spec-file", "--branch", "--task-dir", "--task-id", "--stage",
            "--timeout", "--output-file", "--scope-file", "--run-id",
        ):
            if i + 1 >= len(argv):
                die(f"missing value for {t}")
            opts[t[2:].replace("-", "_")] = argv[i + 1]
            i += 2
        else:
            die(f"unknown option for orca runner: {t}")
    return action, opts


def role_to_profile(role, stage):
    if role in ("spec", "design-reviewer"):
        return "requirements"
    if role == "diagnosis":
        return "diagnosis"
    if role == "records":
        return "records"
    if stage and stage.lower() in ("critical", "full"):
        return stage.lower()
    return "standard"


def do_probe(orca_scripts_dir):
    orca_bin = shutil.which("orca")
    runtime_ready = False
    status_detail = {}
    if orca_bin:
        proc = subprocess.run([orca_bin, "status", "--json"], capture_output=True, text=True)
        if proc.returncode == 0:
            try:
                status_detail = json.loads(proc.stdout)
                runtime_ready = bool(status_detail.get("ok", True))
            except Exception:
                runtime_ready = True
    out = {
        "runner": "orca",
        "available": bool(orca_bin and runtime_ready),
        "binary": orca_bin,
        "runtime_ready": runtime_ready,
        "scripts_dir": orca_scripts_dir,
        "capabilities": [
            "interactive-tui-supervision",
            "cross-family-review-guard",
            "stop-hook-anti-early-stop",
            "scope-file-guard",
            "watchdog-supervision",
            "auto-close-on-done",
            "playwright-role-isolation",
            "orca-monitor-metadata",
        ],
    }
    sys.stdout.write(json.dumps(out, ensure_ascii=False) + "\n")


def do_dispatch(orca_scripts_dir, opts):
    role = opts["role"]
    if role not in VALID_ROLES:
        die(f"invalid --role '{role}'")
    spec_file = opts["spec_file"]
    if not spec_file or not os.path.isfile(spec_file):
        die(f"--spec-file is required and must exist: {spec_file!r}")

    repo_real = os.path.realpath(opts["repo"])
    profile = role_to_profile(role, opts["stage"])
    effective_role = "reviewer" if role == "records" else role

    create_workers = os.path.join(orca_scripts_dir, "create-workers.sh")
    create_task = os.path.join(orca_scripts_dir, "create-task.sh")
    dispatch_task = os.path.join(orca_scripts_dir, "dispatch-task.sh")
    dispatch_watch = os.path.join(orca_scripts_dir, "dispatch-watch.sh")

    cw_cmd = [create_workers, "--worktree", "active", "--cwd", repo_real, "--profile", profile, "--roles", effective_role]
    if opts["task_id"]:
        cw_cmd.extend(["--task-id", opts["task_id"]])
    if opts["provider"]:
        cw_cmd.extend(["--provider", f"{effective_role}={opts['provider']}"])
    if opts["scope_file"]:
        cw_cmd.extend(["--scope-file", opts["scope_file"]])
    if opts["task_dir"]:
        cw_cmd.extend(["--task-dir", opts["task_dir"]])

    stage_val = opts["stage"] or ("validate" if role == "validator" else ("review" if role in ("reviewer", "design-reviewer") else role))
    ct_cmd = [
        create_task,
        "--title", f"{opts['task_id'] or 'task'} {role}",
        "--spec-file", os.path.realpath(spec_file),
        "--stage", stage_val,
        "--cwd", repo_real,
    ]
    if opts["task_id"]:
        ct_cmd.extend(["--group", opts["task_id"]])

    dw_cmd = [dispatch_watch]
    if not opts["auto_close_on_done"]:
        dw_cmd.append("--keep-terminal")
    dw_cmd.extend(["<dispatch_id>", "<task_id>", os.path.realpath(spec_file)])

    bridge = {
        "runner": "orca",
        "dry_run": opts["dry_run"],
        "mode": "orca-bridge",
        "role": role,
        "profile": profile,
        "auto_close_on_done": opts["auto_close_on_done"],
        "on_done_cleanup": "watchdog_auto_close_terminal" if opts["auto_close_on_done"] else "keep_terminal",
        "playwright_allowed": role == "validator",
        "work_dir": repo_real,
        "commands": {
            "create_workers": cw_cmd,
            "create_task": ct_cmd,
            "dispatch_task_template": [dispatch_task, "--task", "<task_id>", "--terminal", "<worker_handle>"] + (["--task-id", opts["task_id"]] if opts["task_id"] else []),
            "dispatch_watch_template": dw_cmd,
        },
    }

    if opts["dry_run"]:
        sys.stdout.write(json.dumps(bridge, ensure_ascii=False) + "\n")
        return

    if not shutil.which("orca"):
        die("orca CLI not found on PATH; switch to --runner headless or --runner subagent for zero-Orca execution", 1)

    # Verify Orca runtime is ready before returning executable orchestration commands
    st = subprocess.run(["orca", "status", "--json"], capture_output=True, text=True)
    if st.returncode != 0:
        die(f"orca runtime not ready: {st.stderr.strip() or st.stdout.strip()}", 1)

    sys.stdout.write(json.dumps(bridge, ensure_ascii=False) + "\n")


def main():
    orca_scripts_dir = sys.argv[1]
    action, opts = parse_args(sys.argv[2:])
    if action in ("probe", "status"):
        do_probe(orca_scripts_dir)
    elif action == "dispatch":
        do_dispatch(orca_scripts_dir, opts)
    else:
        die(f"unsupported action: {action}")


if __name__ == "__main__":
    main()
PY
