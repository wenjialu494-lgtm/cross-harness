#!/usr/bin/env bash
# runners/headless.sh — Zero-dependency portable headless CLI orchestration backend
# Runs codex exec / claude -p / agy -p directly (with optional native git worktree,
# read-only sandbox TMPDIR+PYTHONDONTWRITEBYTECODE=1 isolation, exact token capture,
# and opt-in events.jsonl emission). Zero dependency on any external TUI orchestrator.
set -euo pipefail

exec python3 - "$@" <<'PY'
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time

READONLY_ROLES = {"reviewer", "design-reviewer", "diagnosis", "validator"}
VALID_ROLES = {"spec", "design-reviewer", "diagnosis", "implementer", "reviewer", "validator", "records"}
VALID_PROVIDERS = {"codex", "claude", "antigravity"}


def die(msg, code=2):
    sys.stderr.write(f"ERROR: {msg}\n")
    sys.exit(code)


def emit_event_fail_open(task_dir, event_type, payload=None, **opts_kv):
    if not task_dir:
        return
    scripts_dir = os.environ.get("CROSS_HARNESS_SCRIPTS_DIR", "")
    emitter = os.path.join(scripts_dir, "emit-event.sh")
    if not os.path.isfile(emitter) or not os.access(emitter, os.X_OK):
        return
    flag_map = {
        "task_id": "--task-id",
        "stage": "--stage",
        "role": "--role",
        "provider": "--provider",
        "model": "--model",
        "effort": "--effort",
        "run_id": "--run-id",
        "outcome": "--outcome",
        "exit_code": "--exit-code",
        "duration_s": "--duration-s",
    }
    cmd = [emitter, "--task-dir", task_dir, "--event", event_type]
    for k, v in opts_kv.items():
        if v is None or v == "" or k not in flag_map:
            continue
        cmd.extend([flag_map[k], str(v)])
    if payload:
        cmd.extend(["--payload-json", json.dumps(payload, ensure_ascii=False)])
    try:
        subprocess.run(cmd, capture_output=True, text=True, timeout=10)
    except Exception:
        pass


def cli_binary(provider):
    env_override = os.environ.get(f"CROSS_HARNESS_HEADLESS_{provider.upper()}_BIN", "").strip()
    if env_override:
        return env_override
    return {"codex": "codex", "claude": "claude", "antigravity": "agy"}[provider]


def detect_provider_cli(provider):
    b = cli_binary(provider)
    resolved = shutil.which(b)
    return resolved is not None, resolved or b


def parse_args(argv):
    if not argv:
        die("missing action")
    action = argv[0]
    opts = {
        "repo": os.environ.get("CROSS_HARNESS_REPO_ROOT", "."),
        "role": "implementer",
        "provider": "codex",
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
            key = t[2:].replace("-", "_")
            opts[key] = int(argv[i + 1]) if key == "timeout" else argv[i + 1]
            i += 2
        else:
            die(f"unknown option for headless runner: {t}")
    return action, opts


def do_probe(opts):
    providers = {}
    for p in sorted(VALID_PROVIDERS):
        ok, path = detect_provider_cli(p)
        providers[p] = {"available": ok, "binary": path}
    any_ok = any(v["available"] for v in providers.values())
    req_p = opts["provider"]
    if req_p and req_p in providers:
        available = providers[req_p]["available"]
    else:
        available = any_ok
    out = {
        "runner": "headless",
        "available": available,
        "capabilities": [
            "zero-external-orchestrator",
            "native-git-worktree",
            "readonly-tmp-isolation",
            "auto-close-on-done",
            "playwright-role-isolation",
            "token-usage-telemetry",
            "events-jsonl",
        ],
        "providers": providers,
    }
    sys.stdout.write(json.dumps(out, ensure_ascii=False) + "\n")


def build_cli_command(provider, role, work_dir, model, effort, readonly, worker_tmp_dir):
    binary = cli_binary(provider)
    if provider == "codex":
        cmd = [binary, "exec", "-C", work_dir, "-s", "workspace-write", "--skip-git-repo-check", "--json"]
        if readonly:
            cmd.extend(["-c", f'sandbox_workspace_write.writable_roots=["{worker_tmp_dir}"]'])
        if model:
            cmd.extend(["-m", model])
        if effort:
            cmd.extend(["-c", f'model_reasoning_effort="{effort}"'])
        cmd.append("-")
        return cmd
    if provider == "claude":
        cmd = [binary, "-p", "--output-format", "json"]
        if readonly:
            cmd.extend(["--permission-mode", "dontAsk"])
        if role == "reviewer":
            cmd.extend(["--disallowedTools", "Bash(npx playwright:*),Bash(pnpm playwright:*),Bash(pnpm test:dev:*),Bash(pnpm run test:dev:*),Bash(npm run test:e2e:*)"])
        elif role == "implementer":
            cmd.extend(["--disallowedTools", "Bash(pnpm test:dev:*),Bash(pnpm run test:dev:*),Bash(npm run test:dev:*),Bash(pnpm test:e2e:*),Bash(npm run test:e2e:*)"])
        if model:
            cmd.extend(["--model", model])
        if effort:
            cmd.extend(["--effort", effort])
        return cmd
    if provider == "antigravity":
        cmd = [binary, "-p"]
        if model:
            cmd.extend(["--model", model])
        if effort and not re.search(r"-(low|medium|high|xhigh)$", model or ""):
            cmd.extend(["--effort", effort])
        return cmd
    die(f"unsupported provider '{provider}' for headless runner")


def role_guard_preamble(role):
    if role == "validator":
        return (
            "[Cross-Harness Role Guard · validator] 严禁读取 03-开发设计.md 与业务源码；"
            "你是唯一负责执行真浏览器 Playwright 与截图视觉巡检的黑盒实测节点。"
        )
    if role == "reviewer":
        return (
            "[Cross-Harness Role Guard · reviewer] 只读白盒代码评审角色：严禁修改代码，"
            "严禁运行 Playwright / 全量浏览器 E2E 套件（真浏览器验收统一由下游黑盒 Validator 执行）。"
        )
    if role == "implementer":
        return (
            "[Cross-Harness Role Guard · implementer] DEV 实现角色：聚焦单元/契约/构建测试，"
            "严禁运行全量 Playwright / E2E 套件（如 pnpm test:dev、npm run test:e2e）；全量浏览器验收统一由下游黑盒 Validator 执行。"
        )
    return ""


def parse_usage(provider, stdout_text):
    input_tok = cached_tok = output_tok = turns = 0
    last_msg = ""
    thread_id = ""
    if provider == "codex":
        for line in stdout_text.splitlines():
            line = line.strip()
            if not line.startswith("{"):
                continue
            try:
                ev = json.loads(line)
            except Exception:
                continue
            if ev.get("type") == "thread.started":
                thread_id = ev.get("thread_id", "")
            elif ev.get("type") == "turn.completed":
                turns += 1
                u = ev.get("usage") or {}
                input_tok += int(u.get("input_tokens") or 0)
                cached_tok += int(u.get("cached_input_tokens") or 0)
                output_tok += int(u.get("output_tokens") or 0)
            elif ev.get("type") == "item.completed":
                item = ev.get("item") or {}
                if item.get("type") == "agent_message" and item.get("text"):
                    last_msg = item["text"]
    elif provider == "claude":
        try:
            data = json.loads(stdout_text)
            if isinstance(data, dict):
                turns = int(data.get("num_turns") or 1)
                u = data.get("usage") or {}
                input_tok = int(u.get("input_tokens") or 0) + int(u.get("cache_read_input_tokens") or 0)
                cached_tok = int(u.get("cache_read_input_tokens") or 0)
                output_tok = int(u.get("output_tokens") or 0)
                last_msg = str(data.get("result") or "")
                thread_id = str(data.get("session_id") or "")
        except Exception:
            last_msg = stdout_text.strip()
    else:
        last_msg = stdout_text.strip()
        turns = 1 if last_msg else 0
    return {
        "thread_id": thread_id,
        "turns": turns,
        "input_tokens": input_tok,
        "cached_input_tokens": cached_tok,
        "uncached_input_tokens": max(0, input_tok - cached_tok),
        "output_tokens": output_tok,
        "total_tokens": input_tok + output_tok,
        "last_message_preview": last_msg[:1200],
    }


def prepare_worktree(repo_real, role, task_id, branch_name, dry_run):
    ts = int(time.time())
    safe_task = re.sub(r"[^A-Za-z0-9._-]", "-", task_id or "task")
    branch = branch_name or f"md/{safe_task}-{role}-{ts}"
    wt_root = os.path.join(repo_real, ".cross-harness", "worktrees")
    wt_path = os.path.join(wt_root, f"{safe_task}-{role}-{ts}")
    if dry_run:
        return wt_path, branch, False
    os.makedirs(wt_root, exist_ok=True)
    proc = subprocess.run(
        ["git", "-C", repo_real, "worktree", "add", "-b", branch, wt_path, "HEAD"],
        capture_output=True, text=True,
    )
    if proc.returncode != 0:
        die(f"git worktree add failed: {proc.stderr.strip() or proc.stdout.strip()}", 1)
    return wt_path, branch, True


def do_dispatch(opts):
    role = opts["role"]
    provider = opts["provider"].lower()
    if role not in VALID_ROLES:
        die(f"invalid --role '{role}' (expected one of: {', '.join(sorted(VALID_ROLES))})")
    if provider not in VALID_PROVIDERS:
        die(f"invalid --provider '{provider}' (expected one of: {', '.join(sorted(VALID_PROVIDERS))})")
    spec_file = opts["spec_file"]
    if not spec_file or not os.path.isfile(spec_file):
        die(f"--spec-file is required and must exist: {spec_file!r}")

    repo_real = os.path.realpath(opts["repo"])
    readonly = role in READONLY_ROLES
    run_id = f"hl_{int(time.time())}_{os.getpid()}_{role}"
    worker_tmp_dir = os.path.join(tempfile.gettempdir(), f"cross-harness-headless-{run_id}")

    work_dir = repo_real
    branch = ""
    wt_created = False
    if opts["worktree"]:
        work_dir, branch, wt_created = prepare_worktree(repo_real, role, opts["task_id"], opts["branch"], opts["dry_run"])

    cmd = build_cli_command(provider, role, work_dir, opts["model"], opts["effort"], readonly, worker_tmp_dir)
    guard_preamble = role_guard_preamble(role)
    env_additions = {"CROSS_HARNESS_RUNNER": "headless", "CROSS_HARNESS_WORKER_ROLE": role}
    if readonly:
        env_additions["PYTHONDONTWRITEBYTECODE"] = "1"
        env_additions["TMPDIR"] = worker_tmp_dir

    if opts["dry_run"]:
        out = {
            "runner": "headless",
            "run_id": run_id,
            "dry_run": True,
            "role": role,
            "provider": provider,
            "model": opts["model"] or None,
            "effort": opts["effort"] or None,
            "readonly": readonly,
            "auto_close_on_done": opts["auto_close_on_done"],
            "on_done_cleanup": "process_exits_and_clean_tmp_dir" if opts["auto_close_on_done"] else "keep_tmp_dir",
            "playwright_allowed": role == "validator",
            "work_dir": work_dir,
            "branch": branch or None,
            "command": cmd,
            "env": env_additions,
            "spec_file": os.path.realpath(spec_file),
        }
        sys.stdout.write(json.dumps(out, ensure_ascii=False) + "\n")
        return

    ok_cli, bin_path = detect_provider_cli(provider)
    if not ok_cli:
        die(f"CLI for provider '{provider}' not found on PATH: {bin_path}", 1)

    if readonly:
        os.makedirs(worker_tmp_dir, exist_ok=True)

    raw_prompt = open(spec_file, encoding="utf-8").read()
    prompt = (guard_preamble + "\n\n" + raw_prompt) if guard_preamble else raw_prompt
    run_env = os.environ.copy()
    run_env.update(env_additions)

    emit_event_fail_open(
        opts["task_dir"], "task_dispatched",
        payload={"runner": "headless"},
        task_id=opts["task_id"], stage=opts["stage"], role=role,
        provider=provider, model=opts["model"], effort=opts["effort"], run_id=run_id,
    )

    t0 = time.time()
    timeout_val = opts["timeout"] if opts["timeout"] > 0 else None
    try:
        proc = subprocess.run(
            cmd,
            input=prompt,
            cwd=work_dir,
            env=run_env,
            capture_output=True,
            text=True,
            timeout=timeout_val,
        )
        rc = proc.returncode
        stdout_text = proc.stdout
        stderr_text = proc.stderr
    except subprocess.TimeoutExpired as exc:
        rc = 124
        stdout_text = exc.stdout or ""
        stderr_text = (exc.stderr or "") + "\nERROR: headless runner timed out\n"
    t1 = time.time()

    if opts["output_file"]:
        os.makedirs(os.path.dirname(os.path.realpath(opts["output_file"])) or ".", exist_ok=True)
        open(opts["output_file"], "w", encoding="utf-8").write(stdout_text)

    usage = parse_usage(provider, stdout_text)
    duration_sec = round(t1 - t0, 2)

    # Auto-clean transient sandbox TMPDIR on clean exit (never touches git worktree/branch/runs).
    # Keep TMPDIR on failure/timeout or when --keep-terminal / CROSS_HARNESS_AUTO_CLOSE_ON_DONE=0.
    tmp_dir_cleaned = False
    if readonly and rc == 0 and opts["auto_close_on_done"] and os.path.isdir(worker_tmp_dir):
        try:
            shutil.rmtree(worker_tmp_dir)
            tmp_dir_cleaned = True
        except Exception:
            tmp_dir_cleaned = False

    emit_event_fail_open(
        opts["task_dir"], "worker_finished",
        payload={"runner": "headless", "total_tokens": usage["total_tokens"], "output_tokens": usage["output_tokens"]},
        task_id=opts["task_id"], stage=opts["stage"], role=role,
        provider=provider, model=opts["model"], effort=opts["effort"], run_id=run_id,
        outcome="succeeded" if rc == 0 else ("timeout" if rc == 124 else "failed"),
        exit_code=rc, duration_s=duration_sec,
    )

    # Record run state under .cross-harness/runs/<run_id>.json
    runs_dir = os.path.join(repo_real, ".cross-harness", "runs")
    os.makedirs(runs_dir, exist_ok=True)
    record = {
        "runner": "headless",
        "run_id": run_id,
        "dry_run": False,
        "role": role,
        "provider": provider,
        "model": opts["model"] or None,
        "effort": opts["effort"] or None,
        "readonly": readonly,
        "auto_close_on_done": opts["auto_close_on_done"],
        "session_closed": True,
        "tmp_dir": worker_tmp_dir if readonly else None,
        "tmp_dir_cleaned": tmp_dir_cleaned,
        "playwright_allowed": role == "validator",
        "work_dir": work_dir,
        "branch": branch or None,
        "worktree_created": wt_created,
        "exit_code": rc,
        "duration_sec": duration_sec,
        "usage": usage,
        "stderr_preview": stderr_text[-500:] if stderr_text else "",
    }
    open(os.path.join(runs_dir, f"{run_id}.json"), "w", encoding="utf-8").write(
        json.dumps(record, ensure_ascii=False, indent=2) + "\n"
    )

    if rc != 0:
        sys.stderr.write(f"ERROR: headless dispatch failed (exit={rc}): {stderr_text[-400:]}\n")
        sys.exit(rc)

    sys.stdout.write(json.dumps(record, ensure_ascii=False) + "\n")


def do_status(opts):
    repo_real = os.path.realpath(opts["repo"])
    runs_dir = os.path.join(repo_real, ".cross-harness", "runs")
    if opts["run_id"]:
        p = os.path.join(runs_dir, f"{opts['run_id']}.json")
        if not os.path.isfile(p):
            die(f"run_id not found: {opts['run_id']}", 1)
        sys.stdout.write(open(p, encoding="utf-8").read())
        return
    runs = []
    if os.path.isdir(runs_dir):
        for fn in sorted(os.listdir(runs_dir)):
            if fn.endswith(".json"):
                try:
                    d = json.load(open(os.path.join(runs_dir, fn), encoding="utf-8"))
                    runs.append({
                        "run_id": d.get("run_id"),
                        "role": d.get("role"),
                        "provider": d.get("provider"),
                        "exit_code": d.get("exit_code"),
                        "duration_sec": d.get("duration_sec"),
                    })
                except Exception:
                    pass
    sys.stdout.write(json.dumps({"runner": "headless", "runs": runs}, ensure_ascii=False) + "\n")


def main():
    action, opts = parse_args(sys.argv[1:])
    if action == "probe":
        do_probe(opts)
    elif action == "dispatch":
        do_dispatch(opts)
    elif action == "status":
        do_status(opts)
    else:
        die(f"unsupported action: {action}")


if __name__ == "__main__":
    main()
PY
