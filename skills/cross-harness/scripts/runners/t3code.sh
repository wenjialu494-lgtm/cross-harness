#!/usr/bin/env bash
# runners/t3code.sh — Pluggable adapter for T3 Code (pingdotgg/t3code · `t3` CLI)
# Prepares isolated git worktree + structured handoff packet `.t3code-task.md`
# and launches or hands off cleanly to `t3` (multi-surface desktop/web/mobile control panel).
set -euo pipefail

exec python3 - "$@" <<'PY'
import json
import os
import re
import shutil
import subprocess
import sys
import time

VALID_ROLES = {"spec", "design-reviewer", "diagnosis", "implementer", "reviewer", "validator", "records"}


def die(msg, code=2):
    sys.stderr.write(f"ERROR: {msg}\n")
    sys.exit(code)


def t3_binary():
    env_bin = os.environ.get("CROSS_HARNESS_T3_BIN", "").strip()
    if env_bin:
        return env_bin
    for cand in ("t3", "t3code"):
        if shutil.which(cand):
            return cand
    return "t3"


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
        "auto_close_on_done": os.environ.get("CROSS_HARNESS_AUTO_CLOSE_ON_DONE", "1").strip() != "0",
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
            die(f"unknown option for t3code runner: {t}")
    return action, opts


def do_probe():
    b = t3_binary()
    resolved = shutil.which(b)
    npx_ok = shutil.which("npx") is not None
    out = {
        "runner": "t3code",
        "available": resolved is not None,
        "binary": resolved or b,
        "npx_fallback_available": npx_ok,
        "install_hint": "npx t3@latest (https://github.com/pingdotgg/t3code)",
        "capabilities": [
            "isolated-worktree-handoff",
            "multi-surface-ui",
            "byo-agent-cli",
            "auto-close-on-done",
            "playwright-role-isolation",
        ],
    }
    sys.stdout.write(json.dumps(out, ensure_ascii=False) + "\n")


def do_dispatch(opts):
    role = opts["role"]
    if role not in VALID_ROLES:
        die(f"invalid --role '{role}'")
    spec_file = opts["spec_file"]
    if not spec_file or not os.path.isfile(spec_file):
        die(f"--spec-file is required and must exist: {spec_file!r}")

    repo_real = os.path.realpath(opts["repo"])
    ts = int(time.time())
    safe_task = re.sub(r"[^A-Za-z0-9._-]", "-", opts["task_id"] or "task")
    run_id = f"t3_{ts}_{os.getpid()}_{role}"

    work_dir = repo_real
    branch = opts["branch"] or ""
    if opts["worktree"]:
        branch = branch or f"md/{safe_task}-{role}-{ts}"
        work_dir = os.path.join(repo_real, ".cross-harness", "worktrees", f"{safe_task}-{role}-{ts}")

    handoff_file = os.path.join(work_dir, ".t3code-task.md")
    b = t3_binary()
    launch_cmd = [b, work_dir]

    if opts["dry_run"]:
        out = {
            "runner": "t3code",
            "run_id": run_id,
            "dry_run": True,
            "mode": "handoff",
            "role": role,
            "provider": opts["provider"] or None,
            "model": opts["model"] or None,
            "effort": opts["effort"] or None,
            "auto_close_on_done": opts["auto_close_on_done"],
            "on_done_cleanup": "close_t3_thread_after_harvest" if opts["auto_close_on_done"] else "keep_t3_thread",
            "playwright_allowed": role == "validator",
            "work_dir": work_dir,
            "branch": branch or None,
            "handoff_file": handoff_file,
            "command": launch_cmd,
        }
        sys.stdout.write(json.dumps(out, ensure_ascii=False) + "\n")
        return

    resolved = shutil.which(b)
    if not resolved:
        die(
            f"t3code CLI ('{b}') not found on PATH; install or run via `npx t3@latest` "
            "(or set CROSS_HARNESS_T3_BIN to an executable path)",
            1,
        )

    if opts["worktree"]:
        os.makedirs(os.path.dirname(work_dir), exist_ok=True)
        wt_proc = subprocess.run(
            ["git", "-C", repo_real, "worktree", "add", "-b", branch, work_dir, "HEAD"],
            capture_output=True, text=True,
        )
        if wt_proc.returncode != 0:
            die(f"git worktree add failed: {wt_proc.stderr.strip() or wt_proc.stdout.strip()}", 1)

    spec_text = open(spec_file, encoding="utf-8").read()
    pw_rule = (
        "validator 唯一负责 Playwright 真浏览器实测（严禁读 03-开发设计.md 与源码）"
        if role == "validator"
        else ("reviewer 白盒只读评审，严禁运行 Playwright" if role == "reviewer" else "DEV 实现聚焦单元/契约/构建测试，严禁运行全量 Playwright/E2E")
    )
    close_rule = "完成后立即关闭该 T3 线程/终端（保留 worktree 待合并后清理）" if opts["auto_close_on_done"] else "保留 T3 线程以便多轮复用"
    header = (
        f"<!-- cross-harness-runner: t3code | run_id={run_id} | role={role} "
        f"| provider={opts['provider'] or 'auto'} | model={opts['model'] or 'default'} "
        f"| effort={opts['effort'] or 'default'} | auto_close_on_done={str(opts['auto_close_on_done']).lower()} "
        f"| playwright_allowed={str(role == 'validator').lower()} -->\n"
        f"> **[Cross-Harness Guard]** {pw_rule}；{close_rule}。\n\n"
    )
    open(handoff_file, "w", encoding="utf-8").write(header + spec_text)

    # Invoke t3 CLI with work_dir; fail-closed if CLI exits non-zero
    proc = subprocess.run([resolved, work_dir], capture_output=True, text=True)
    if proc.returncode != 0:
        die(f"t3code launch failed (exit={proc.returncode}): {proc.stderr.strip() or proc.stdout.strip()}", proc.returncode)

    out = {
        "runner": "t3code",
        "run_id": run_id,
        "dry_run": False,
        "mode": "handoff",
        "role": role,
        "provider": opts["provider"] or None,
        "auto_close_on_done": opts["auto_close_on_done"],
        "on_done_cleanup": "close_t3_thread_after_harvest" if opts["auto_close_on_done"] else "keep_t3_thread",
        "playwright_allowed": role == "validator",
        "work_dir": work_dir,
        "branch": branch or None,
        "handoff_file": handoff_file,
        "command": [resolved, work_dir],
        "exit_code": 0,
        "stdout_preview": proc.stdout.strip()[:400],
    }
    sys.stdout.write(json.dumps(out, ensure_ascii=False) + "\n")


def do_status():
    do_probe()


def main():
    action, opts = parse_args(sys.argv[1:])
    if action == "probe":
        do_probe()
    elif action == "dispatch":
        do_dispatch(opts)
    elif action == "status":
        do_status()
    else:
        die(f"unsupported action: {action}")


if __name__ == "__main__":
    main()
PY
