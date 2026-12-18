#!/usr/bin/env bash
# runner.sh — Unified pluggable orchestration runner dispatcher (headless / t3code / subagent / external plugins)
# Zero reverse dependency on any specific external orchestrator.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

exec python3 - "$SCRIPT_DIR" "$@" <<'PY'
import json
import os
import re
import subprocess
import sys

NAME_RE = re.compile(r"^[a-z0-9][a-z0-9-]*$")
VALID_ACTIONS = ("probe", "dispatch", "status")
VALUE_OPTIONS = {
    "--repo",
    "--runner",
    "--runner-dir",
    "--role",
    "--provider",
    "--model",
    "--effort",
    "--spec-file",
    "--branch",
    "--task-dir",
    "--task-id",
    "--stage",
    "--timeout",
    "--output-file",
    "--run-id",
    "--scope-file",
    "--extra-args",
}


def print_help():
    sys.stdout.write(
        "Usage:\n"
        "  runner.sh --list-runners [--repo <dir>] [--runner-dir <dirs>] [--json]\n"
        "  runner.sh [--repo <dir>] [--runner <name>] [--runner-dir <dirs>] [--json] <action> [options]\n\n"
        "Actions:\n"
        "  probe     [--provider <p>]\n"
        "  dispatch  --role <spec|design-reviewer|diagnosis|implementer|reviewer|validator|records>\n"
        "            --spec-file <path> [--provider <p>] [--model <m>] [--effort <e>]\n"
        "            [--worktree] [--branch <name>] [--task-dir <dir>] [--task-id <id>]\n"
        "            [--stage <s>] [--timeout <sec>] [--output-file <path>] [--scope-file <path>]\n"
        "            [--keep-terminal|--auto-close] [--dry-run]\n"
        "  status    [--run-id <id>]\n\n"
        "Auto-close contract (all runners):\n"
        "  Completed worker sessions/terminals/temp sandboxes auto-close on success by default\n"
        "  (worktrees & branches are NEVER deleted automatically). Opt out via --keep-terminal or\n"
        "  CROSS_HARNESS_AUTO_CLOSE_ON_DONE=0.\n\n"
        "Runner selection precedence:\n"
        "  --runner <name> > CROSS_HARNESS_RUNNER > .cross-harness.toml runner.type > headless\n"
        "Plugin discovery directories (later overrides earlier by name):\n"
        "  1. built-in skills/cross-harness/scripts/runners/\n"
        "  2. ~/.cross-harness/runners/\n"
        "  3. repo config runner.dir (if configured)\n"
        "  4. CROSS_HARNESS_RUNNER_DIR (colon-separated) and --runner-dir\n"
    )


def die(msg, code=2):
    sys.stderr.write(f"ERROR: {msg}\n")
    sys.exit(code)


def validate_builtin_runners_dir(script_dir):
    script_dir_real = os.path.realpath(script_dir)
    runners_raw = os.path.join(script_dir, "runners")
    if os.path.islink(runners_raw):
        die("runners directory must not be a symlink")
    runners_real = os.path.realpath(runners_raw)
    if not runners_real.startswith(script_dir_real + os.sep):
        die("runners directory escapes scripts directory")
    if not os.path.isdir(runners_real):
        die(f"runners directory missing: {runners_real}")
    return runners_real


def resolve_config(script_dir, repo_real):
    rpc = os.path.join(script_dir, "resolve-project-config.sh")
    if not os.path.isfile(rpc) or not os.access(rpc, os.X_OK):
        return "{}", {"config": {"runner": {"type": "headless", "worktree": False}}}
    proc = subprocess.run([rpc, "--repo", repo_real, "--json"], capture_output=True, text=True)
    if proc.returncode != 0:
        err = proc.stderr.strip() or proc.stdout.strip() or "config resolution failed"
        die(err, 2)
    try:
        return proc.stdout, json.loads(proc.stdout)
    except json.JSONDecodeError as exc:
        die(f"invalid config resolver JSON: {exc}", 2)


def discover_runners(script_dir, repo_real, cfg_runner_dir, cli_runner_dirs):
    """Discover executable *.sh runner plugins across built-in and external dirs."""
    builtin_dir = validate_builtin_runners_dir(script_dir)
    search_dirs = [("builtin", builtin_dir)]

    home_dir = os.environ.get("HOME", "")
    if home_dir:
        user_dir = os.path.join(home_dir, ".cross-harness", "runners")
        if os.path.isdir(user_dir):
            search_dirs.append(("user", os.path.realpath(user_dir)))

    if cfg_runner_dir:
        cand = os.path.realpath(os.path.join(repo_real, cfg_runner_dir))
        if (cand == repo_real or cand.startswith(repo_real + os.sep)) and os.path.isdir(cand):
            search_dirs.append(("repo-config", cand))

    env_dirs = os.environ.get("CROSS_HARNESS_RUNNER_DIR", "")
    for raw_d in (env_dirs.split(":") if env_dirs else []):
        raw_d = raw_d.strip()
        if raw_d and os.path.isdir(raw_d):
            search_dirs.append(("env", os.path.realpath(raw_d)))

    for raw_d in cli_runner_dirs:
        raw_d = raw_d.strip()
        if not raw_d:
            continue
        if not os.path.isdir(raw_d):
            die(f"--runner-dir does not exist: {raw_d}")
        search_dirs.append(("cli", os.path.realpath(raw_d)))

    found = {}
    for source, d in search_dirs:
        if not os.path.isdir(d):
            continue
        for fn in sorted(os.listdir(d)):
            if not fn.endswith(".sh"):
                continue
            name = fn[:-3]
            if not NAME_RE.match(name):
                continue
            p = os.path.join(d, fn)
            p_real = os.path.realpath(p)
            if source == "builtin" and not p_real.startswith(d + os.sep):
                continue
            if os.path.isfile(p_real) and os.access(p_real, os.X_OK):
                found[name] = {"name": name, "path": p_real, "source": source}
    return found


def format_human_summary(runner_name, action, repo_real, result):
    parts = [f"runner={runner_name}", f"action={action}", f"repo={repo_real}"]
    if isinstance(result, dict):
        for key in ("available", "role", "provider", "mode", "work_dir", "exit_code", "dry_run"):
            if key in result and result[key] is not None:
                parts.append(f"{key}={result[key]}")
    return "OK: " + " ".join(parts)


def main():
    script_dir = sys.argv[1]
    raw_args = sys.argv[2:]

    repo_arg = "."
    runner_cli_set = False
    runner_cli_val = ""
    cli_runner_dirs = []
    json_mode = False
    list_mode = False
    help_mode = False
    action_args = []

    i = 0
    while i < len(raw_args):
        tok = raw_args[i]
        if tok in ("-h", "--help"):
            help_mode = True
            i += 1
        elif tok == "--json":
            json_mode = True
            i += 1
        elif tok == "--list-runners":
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
        elif tok == "--runner":
            if i + 1 >= len(raw_args):
                die("missing value for --runner")
            runner_cli_set = True
            runner_cli_val = raw_args[i + 1]
            i += 2
        elif tok.startswith("--runner="):
            runner_cli_set = True
            runner_cli_val = tok.split("=", 1)[1]
            i += 1
        elif tok == "--runner-dir":
            if i + 1 >= len(raw_args):
                die("missing value for --runner-dir")
            cli_runner_dirs.extend([x for x in raw_args[i + 1].split(":") if x.strip()])
            i += 2
        elif tok.startswith("--runner-dir="):
            cli_runner_dirs.extend([x for x in tok.split("=", 1)[1].split(":") if x.strip()])
            i += 1
        else:
            action_args.append(tok)
            if tok in VALUE_OPTIONS and i + 1 < len(raw_args):
                action_args.append(raw_args[i + 1])
                i += 2
            else:
                i += 1

    if help_mode:
        print_help()
        sys.exit(0)

    if not os.path.isdir(repo_arg):
        die(f"--repo path does not exist or is not a directory: {repo_arg}")
    repo_real = os.path.realpath(repo_arg)

    cfg_json_str, cfg_data = resolve_config(script_dir, repo_real)
    runner_cfg = (cfg_data.get("config") or {}).get("runner") or {}
    cfg_runner_type = runner_cfg.get("type") or "headless"
    cfg_runner_dir = runner_cfg.get("dir") or ""
    cfg_worktree = bool(runner_cfg.get("worktree", False))

    discovered = discover_runners(script_dir, repo_real, cfg_runner_dir, cli_runner_dirs)

    if list_mode:
        names = sorted(discovered.keys())
        if json_mode:
            payload = {
                "schema_version": 1,
                "ok": True,
                "default_runner": cfg_runner_type,
                "runners": [discovered[n] for n in names],
            }
            sys.stdout.write(json.dumps(payload, ensure_ascii=False) + "\n")
        else:
            for n in names:
                info = discovered[n]
                mark = " (default)" if n == cfg_runner_type else ""
                sys.stdout.write(f"{n}\t[{info['source']}]\t{info['path']}{mark}\n")
        sys.exit(0)

    if not action_args:
        die("missing action (expected: probe | dispatch | status; or use --list-runners)")

    action = action_args[0]
    rest = action_args[1:]
    if action not in VALID_ACTIONS:
        die(f"unsupported action '{action}' (expected one of: {', '.join(VALID_ACTIONS)})")

    if runner_cli_set:
        runner_name = runner_cli_val.strip()
        runner_source = "cli"
    elif os.environ.get("CROSS_HARNESS_RUNNER", "").strip():
        runner_name = os.environ["CROSS_HARNESS_RUNNER"].strip()
        runner_source = "env"
    else:
        runner_name = cfg_runner_type
        runner_source = "config" if cfg_data.get("found") else "default"

    if not NAME_RE.match(runner_name):
        die(f"invalid runner name '{runner_name}' (must match ^[a-z0-9][a-z0-9-]*$)")
    if runner_name not in discovered:
        avail = ", ".join(sorted(discovered.keys())) or "(none)"
        die(f"runner plugin '{runner_name}' not found (available: {avail})")

    runner_path = discovered[runner_name]["path"]

    # Dry runs must never require a dashboard connection. Distinguish flags from values.
    if action == "dispatch":
        options = iter(rest)
        dry, task_ids = False, []
        for option in options:
            if option in VALUE_OPTIONS:
                value = next(options, "")
                if option == "--task-id":
                    task_ids.append(value)
            elif option == "--dry-run":
                dry = True
        if not dry:
            if len(task_ids) > 1:
                die("登记检查失败：重复的 --task-id")
            gate = [os.environ.get("CROSS_HARNESS_PYTHON", sys.executable), os.path.join(script_dir, "task_gate.py"), "--repo", repo_real]
            if task_ids:
                gate.extend(["--task-id", task_ids[0]])
            if subprocess.run(gate).returncode:
                sys.exit(2)

    # Inherit repo config runner.worktree=true on dispatch unless already set
    if action == "dispatch" and cfg_worktree and "--worktree" not in rest and "--no-worktree" not in rest:
        rest = ["--worktree"] + rest

    env = os.environ.copy()
    env["CROSS_HARNESS_SCRIPTS_DIR"] = os.path.realpath(script_dir)
    env["CROSS_HARNESS_REPO_ROOT"] = repo_real
    env["CROSS_HARNESS_PROJECT_CONFIG_JSON"] = cfg_json_str
    env["CROSS_HARNESS_RUNNER_NAME"] = runner_name
    env["CROSS_HARNESS_RUNNER_SOURCE"] = runner_source

    proc = subprocess.run([runner_path, action, "--repo", repo_real] + rest, env=env, capture_output=True, text=True)
    if proc.returncode != 0:
        if proc.stderr.strip():
            sys.stderr.write(proc.stderr)
            if not proc.stderr.endswith("\n"):
                sys.stderr.write("\n")
        elif proc.stdout.strip():
            sys.stderr.write(proc.stdout)
            if not proc.stdout.endswith("\n"):
                sys.stderr.write("\n")
        else:
            sys.stderr.write(f"ERROR: runner '{runner_name}' failed with exit code {proc.returncode}\n")
        sys.exit(proc.returncode)

    raw_out = proc.stdout.strip()
    try:
        result_obj = json.loads(raw_out) if raw_out else {}
    except json.JSONDecodeError as exc:
        die(f"runner '{runner_name}' returned non-JSON stdout: {exc}", 1)

    if json_mode:
        envelope = {
            "schema_version": 1,
            "ok": True,
            "runner": runner_name,
            "runner_source": runner_source,
            "action": action,
            "repo": repo_real,
            "result": result_obj,
        }
        sys.stdout.write(json.dumps(envelope, ensure_ascii=False) + "\n")
    else:
        sys.stdout.write(format_human_summary(runner_name, action, repo_real, result_obj) + "\n")


if __name__ == "__main__":
    main()
PY
