#!/usr/bin/env bash
# resolve-env-facts.sh — Universal environment facts path resolver (7-level precedence)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export CROSS_HARNESS_RESOLVE_PROJECT_CONFIG_SCRIPT="$SCRIPT_DIR/resolve-project-config.sh"

exec python3 - "$@" <<'PY'
import json
import os
import subprocess
import sys

CANDIDATES = (
    ("legacy_02document", "02document/环境事实清单.md"),
    ("docs_zh", "docs/环境事实清单.md"),
    ("docs_en", "docs/env-facts.md"),
    ("root_en", "ENV_FACTS.md"),
)


def print_help():
    sys.stdout.write(
        "Usage: resolve-env-facts.sh [--repo <dir>] [--file <explicit_path>] [--json] [--quiet] [-h|--help]\n\n"
        "Precedence (first hit wins; explicit cli/env/config missing or directory fails without fallback):\n"
        "  1. --file <path>                                        (source: cli)\n"
        "  2. CROSS_HARNESS_ENV_FACTS_FILE                            (source: env)\n"
        "  3. .cross-harness.toml/.cross-harness.json env_facts_path     (source: config)\n"
        "  4. <repo>/02document/环境事实清单.md                      (source: legacy_02document)\n"
        "  5. <repo>/docs/环境事实清单.md                            (source: docs_zh)\n"
        "  6. <repo>/docs/env-facts.md                             (source: docs_en)\n"
        "  7. <repo>/ENV_FACTS.md                                  (source: root_en)\n"
    )


def die_usage(msg):
    sys.stderr.write(f"ERROR: {msg}\n")
    sys.exit(2)


def is_within_repo(target_real, repo_real):
    return target_real == repo_real or target_real.startswith(repo_real + os.sep)


def resolve_explicit(raw_path, repo_real):
    if "\x00" in raw_path:
        return None, "路径包含非法空字符"
    if os.path.isabs(raw_path):
        cand = raw_path
        real_p = os.path.realpath(cand)
    else:
        parts = raw_path.replace("\\", "/").split("/")
        if ".." in parts:
            cand_real = os.path.realpath(os.path.join(repo_real, raw_path))
            if not is_within_repo(cand_real, repo_real):
                return None, f"相对路径禁止越出仓库根目录: {raw_path}"
        cand = os.path.join(repo_real, raw_path)
        real_p = os.path.realpath(cand)
    if not os.path.exists(real_p):
        return None, f"显式指定的环境事实清单不存在: {raw_path}"
    if not os.path.isfile(real_p):
        return None, f"显式指定的环境事实清单不是常规文件: {raw_path}"
    return real_p, None


def compute_rel_path(real_p, repo_real):
    if is_within_repo(real_p, repo_real):
        return os.path.relpath(real_p, repo_real).replace(os.sep, "/")
    return real_p


def emit_not_found(json_mode, quiet_mode, source, checked, error_msg):
    sys.stderr.write(f"ERROR: {error_msg}\n")
    if json_mode:
        payload = {
            "schema_version": 1,
            "found": False,
            "path": None,
            "rel_path": None,
            "source": source,
            "exists": False,
            "checked_candidates": checked,
            "error": error_msg,
        }
        sys.stdout.write(json.dumps(payload, ensure_ascii=False, indent=2) + "\n")
    elif not quiet_mode:
        pass
    sys.exit(1)


def main():
    argv = sys.argv[1:]
    repo_arg = "."
    file_arg = None
    json_mode = False
    quiet_mode = False

    i = 0
    while i < len(argv):
        arg = argv[i]
        if arg in ("-h", "--help"):
            print_help()
            sys.exit(0)
        elif arg == "--repo":
            if i + 1 >= len(argv) or not argv[i + 1]:
                die_usage("--repo requires a directory path")
            repo_arg = argv[i + 1]
            i += 2
        elif arg == "--file":
            if i + 1 >= len(argv) or not argv[i + 1]:
                die_usage("--file requires a file path")
            file_arg = argv[i + 1]
            i += 2
        elif arg == "--json":
            json_mode = True
            i += 1
        elif arg == "--quiet":
            quiet_mode = True
            i += 1
        else:
            die_usage(f"unknown option: {arg}")

    if not os.path.exists(repo_arg):
        die_usage(f"--repo directory does not exist: {repo_arg}")
    if not os.path.isdir(repo_arg):
        die_usage(f"--repo path is not a directory: {repo_arg}")

    repo_real = os.path.realpath(repo_arg)

    if file_arg is not None:
        resolved, err = resolve_explicit(file_arg, repo_real)
        if err is not None:
            emit_not_found(json_mode, quiet_mode, "cli", [file_arg], err)
        rel_p = compute_rel_path(resolved, repo_real)
        if json_mode:
            payload = {
                "schema_version": 1,
                "found": True,
                "path": resolved,
                "rel_path": rel_p,
                "source": "cli",
                "exists": True,
                "checked_candidates": [rel_p],
            }
            sys.stdout.write(json.dumps(payload, ensure_ascii=False, indent=2) + "\n")
        elif not quiet_mode:
            sys.stdout.write(resolved + "\n")
        sys.exit(0)

    env_file = os.environ.get("CROSS_HARNESS_ENV_FACTS_FILE", "").strip()
    if env_file:
        resolved, err = resolve_explicit(env_file, repo_real)
        if err is not None:
            emit_not_found(json_mode, quiet_mode, "env", [env_file], err)
        rel_p = compute_rel_path(resolved, repo_real)
        if json_mode:
            payload = {
                "schema_version": 1,
                "found": True,
                "path": resolved,
                "rel_path": rel_p,
                "source": "env",
                "exists": True,
                "checked_candidates": [rel_p],
            }
            sys.stdout.write(json.dumps(payload, ensure_ascii=False, indent=2) + "\n")
        elif not quiet_mode:
            sys.stdout.write(resolved + "\n")
        sys.exit(0)

    # Level 3: repository config (.cross-harness.toml / .cross-harness.json) env_facts_path
    cfg_resolver = os.environ.get("CROSS_HARNESS_RESOLVE_PROJECT_CONFIG_SCRIPT", "")
    if not cfg_resolver or not os.path.isfile(cfg_resolver):
        die_usage("resolve-project-config.sh not found")
    cfg_res = subprocess.run(
        ["bash", cfg_resolver, "--repo", repo_real, "--json"],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        text=True,
    )
    if cfg_res.stderr:
        sys.stderr.write(cfg_res.stderr if cfg_res.stderr.endswith("\n") else cfg_res.stderr + "\n")
    if cfg_res.returncode != 0:
        sys.exit(2)
    try:
        cfg_data = json.loads(cfg_res.stdout)
    except Exception as exc:
        die_usage(f"failed to parse resolve-project-config output: {exc}")

    cfg_env_facts = (cfg_data.get("config") or {}).get("env_facts_path")
    if cfg_env_facts:
        cand_path = os.path.join(repo_real, cfg_env_facts)
        cand_real = os.path.realpath(cand_path)
        if not is_within_repo(cand_real, repo_real) or cand_real == repo_real:
            die_usage(f"配置的 env_facts_path 越界或指向仓库根目录: {cfg_env_facts}")
        if not os.path.exists(cand_real) or not os.path.isfile(cand_real):
            emit_not_found(
                json_mode,
                quiet_mode,
                "config",
                [cfg_env_facts],
                f"配置指定的环境事实清单不存在或不是常规文件: {cfg_env_facts}",
            )
        rel_p = compute_rel_path(cand_real, repo_real)
        if json_mode:
            payload = {
                "schema_version": 1,
                "found": True,
                "path": cand_real,
                "rel_path": rel_p,
                "source": "config",
                "exists": True,
                "checked_candidates": [rel_p],
            }
            sys.stdout.write(json.dumps(payload, ensure_ascii=False, indent=2) + "\n")
        elif not quiet_mode:
            sys.stdout.write(cand_real + "\n")
        sys.exit(0)

    checked = []
    for src_name, rel_cand in CANDIDATES:
        checked.append(rel_cand)
        cand_path = os.path.join(repo_real, rel_cand)
        cand_real = os.path.realpath(cand_path)
        if not is_within_repo(cand_real, repo_real):
            continue
        if os.path.isfile(cand_real):
            if json_mode:
                payload = {
                    "schema_version": 1,
                    "found": True,
                    "path": cand_real,
                    "rel_path": rel_cand,
                    "source": src_name,
                    "exists": True,
                    "checked_candidates": checked,
                }
                sys.stdout.write(json.dumps(payload, ensure_ascii=False, indent=2) + "\n")
            elif not quiet_mode:
                sys.stdout.write(cand_real + "\n")
            sys.exit(0)

    emit_not_found(
        json_mode,
        quiet_mode,
        "none",
        checked,
        f"未在仓库 {repo_real} 找到环境事实清单（已检查: {', '.join(checked)}）",
    )


if __name__ == "__main__":
    main()
PY
