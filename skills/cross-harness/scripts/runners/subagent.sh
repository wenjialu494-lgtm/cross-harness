#!/usr/bin/env bash
# runners/subagent.sh — Host-native subagent orchestration adapter (zero external CLI required)
# Produces a standardized, self-contained JSON dispatch packet consumable by any host agent's
# native subagent primitive (Antigravity invoke_subagent, Claude Code Agent, Codex subagent, etc.).
set -euo pipefail

exec python3 - "$@" <<'PY'
import json
import os
import sys
import time

READONLY_ROLES = {"reviewer", "design-reviewer", "diagnosis", "validator"}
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
        "provider": "host-subagent",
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
        if t in ("--worktree", "--no-worktree", "--dry-run", "--keep-terminal", "--auto-close"):
            if t == "--worktree":
                opts["worktree"] = True
            elif t == "--no-worktree":
                opts["worktree"] = False
            elif t == "--dry-run":
                opts["dry_run"] = True
            elif t == "--keep-terminal":
                opts["auto_close_on_done"] = False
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
            die(f"unknown option for subagent runner: {t}")
    return action, opts


def do_probe():
    out = {
        "runner": "subagent",
        "available": True,
        "capabilities": [
            "zero-external-dependency",
            "host-native-subagent-packet",
            "role-boundary-guards",
            "blind-validator-isolation",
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
    readonly = role in READONLY_ROLES
    blind_to_source = role == "validator"
    spec_text = open(spec_file, encoding="utf-8").read()
    run_id = f"sub_{int(time.time())}_{os.getpid()}_{role}"

    recommended_workspace = "branch" if (opts["worktree"] and not readonly) else "inherit"
    recommended_subagent_type = "research" if (readonly and role in ("design-reviewer", "diagnosis")) else "self"

    guard_preamble = (
        "[Worker Guard] 你是被 cross-harness 编排器派发的子 Agent：跳过本仓库流程登记与定级机制，仅执行以下指派范围。"
    )
    if blind_to_source:
        guard_preamble += " 严禁读取 03-开发设计.md 与业务源码，仅按 04-测试用例.md 与运行手册执行黑盒实测（你是唯一负责 Playwright 真浏览器与截图视觉巡检的节点）。"
    elif role == "reviewer":
        guard_preamble += " 只读白盒代码评审角色：严禁修改任何业务源码与测试文件，严禁运行 Playwright / 全量浏览器 E2E 套件（真浏览器验收统一交由下游黑盒 Validator）。"
    elif readonly:
        guard_preamble += " 只读角色：严禁修改任何业务源码与测试文件，仅输出结构化评审/诊断结论。"
    elif role == "implementer":
        guard_preamble += " DEV 实现角色：聚焦单元/契约/构建测试，严禁运行全量 Playwright / E2E 套件（如 pnpm test:dev、npm run test:e2e）；全量浏览器验收统一由下游黑盒 Validator 执行。"

    out = {
        "runner": "subagent",
        "run_id": run_id,
        "dry_run": opts["dry_run"],
        "mode": "host-subagent-packet",
        "role": role,
        "readonly": readonly,
        "blind_to_source": blind_to_source,
        "playwright_allowed": blind_to_source,
        "auto_close_on_done": opts["auto_close_on_done"],
        "on_done_cleanup": "kill_subagent_after_harvest" if opts["auto_close_on_done"] else "keep_subagent",
        "work_dir": repo_real,
        "recommended_subagent_type": recommended_subagent_type,
        "recommended_workspace": recommended_workspace,
        "recommended_env": {"PYTHONDONTWRITEBYTECODE": "1"} if readonly else {},
        "prompt": guard_preamble + "\n\n" + spec_text,
        "spec_file": os.path.realpath(spec_file),
        "task_dir": opts["task_dir"] or None,
        "task_id": opts["task_id"] or None,
        "stage": opts["stage"] or None,
    }
    sys.stdout.write(json.dumps(out, ensure_ascii=False) + "\n")


def main():
    action, opts = parse_args(sys.argv[1:])
    if action in ("probe", "status"):
        do_probe()
    elif action == "dispatch":
        do_dispatch(opts)
    else:
        die(f"unsupported action: {action}")


if __name__ == "__main__":
    main()
PY
