#!/usr/bin/env bash
# resolve-project-config.sh — Zero-external-dependency Schema v1 config resolver & validator
set -euo pipefail

exec "${CROSS_HARNESS_PYTHON:-python3}" - "$@" <<'PY'
import json
import os
import sys

try:
    import tomllib
except ModuleNotFoundError:
    tomllib = None

TOP_KEYS = {
    "schema_version",
    "project",
    "stack",
    "env_facts_path",
    "coding_standards",
    "commands",
    "risk_paths",
    "gates",
    "tracker",
    "runner",
}
COMMAND_KEYS = {"build", "test", "lint", "format"}
RISK_KEYS = {"impact_i3", "complexity_l3"}
GATE_KEYS = {"core", "plugins"}
TRACKER_KEYS = {"type", "workspace_id", "project_key", "repo", "file", "path"}
TRACKER_TYPES = {"mcp-dashboard", "github", "local"}
RUNNER_KEYS = {"type", "worktree", "dir"}
ENVELOPE_KEYS = {"schema_version", "found", "source", "format", "config_path", "rel_path", "valid"}


def print_help():
    sys.stdout.write(
        "Usage: resolve-project-config.sh [--repo <dir>] [--file <path>] [--get <dot.path>] [--json] [--validate] [-h|--help]\n\n"
        "Precedence:\n"
        "  1. --file <path>              (source: cli)\n"
        "  2. CROSS_HARNESS_CONFIG_FILE     (source: env)\n"
        "  3. <repo>/.cross-harness.toml    (source: toml)\n"
        "  4. <repo>/.cross-harness.json    (source: json)\n"
        "  5. Built-in defaults          (source: default, config_path: null, exit 0)\n"
    )


def die(msg):
    sys.stderr.write(f"ERROR: {msg}\n")
    sys.exit(2)


def is_within_repo(target_real, repo_real):
    return target_real == repo_real or target_real.startswith(repo_real + os.sep)


def is_strict_within_repo(target_real, repo_real):
    return target_real != repo_real and target_real.startswith(repo_real + os.sep)


def compute_rel_path(real_p, repo_real):
    if real_p is None:
        return None
    if is_within_repo(real_p, repo_real):
        return os.path.relpath(real_p, repo_real).replace(os.sep, "/")
    return real_p


def validate_safe_repo_relpath(raw_path, field_name, repo_real):
    if not isinstance(raw_path, str):
        die(f"'{field_name}' must be a string or null")
    if "\x00" in raw_path:
        die(f"'{field_name}' contains illegal null byte")
    p = raw_path.strip()
    if not p:
        return None
    if os.path.isabs(p) or p.startswith("/") or p.startswith("~") or "\\" in p:
        die(f"'{field_name}' must be a relative path inside repository (got: {raw_path!r})")
    parts = p.split("/")
    if ".." in parts:
        die(f"'{field_name}' must not contain '..' traversal (got: {raw_path!r})")
    target_real = os.path.realpath(os.path.join(repo_real, p))
    if not is_strict_within_repo(target_real, repo_real):
        die(f"'{field_name}' escapes repository root after symlink resolution: {raw_path!r}")
    return p


def validate_str_list(val, field_name):
    if not isinstance(val, list):
        die(f"'{field_name}' must be a list of non-empty strings")
    out = []
    for idx, item in enumerate(val):
        if not isinstance(item, str) or not item.strip():
            die(f"'{field_name}[{idx}]' must be a non-empty string")
        out.append(item)
    return out


def validate_and_normalize(raw, repo_real, found):
    if not isinstance(raw, dict):
        die("configuration root must be a table/object")

    unknown_top = sorted(set(raw.keys()) - TOP_KEYS)
    if unknown_top:
        die(f"unknown top-level key(s): {', '.join(unknown_top)}")

    if found:
        if "schema_version" not in raw:
            die("missing required field 'schema_version'")
        sv = raw["schema_version"]
        if type(sv) is not int or sv != 1:
            die(f"'schema_version' must be integer 1 (got: {sv!r})")

    default_project = os.path.basename(repo_real) or "root"
    if "project" in raw and raw["project"] is not None:
        proj = raw["project"]
        if not isinstance(proj, str):
            die("'project' must be a string")
        project = proj.strip() if proj.strip() else default_project
    else:
        project = default_project

    stack = validate_str_list(raw["stack"], "stack") if "stack" in raw else []

    if "env_facts_path" in raw and raw["env_facts_path"] is not None:
        env_facts_path = validate_safe_repo_relpath(raw["env_facts_path"], "env_facts_path", repo_real)
    else:
        env_facts_path = None

    coding_standards = (
        validate_str_list(raw["coding_standards"], "coding_standards")
        if "coding_standards" in raw
        else []
    )

    commands = {"build": None, "test": None, "lint": None, "format": None}
    if "commands" in raw:
        cmds_raw = raw["commands"]
        if not isinstance(cmds_raw, dict):
            die("'commands' must be a table/object")
        unknown_cmds = sorted(set(cmds_raw.keys()) - COMMAND_KEYS)
        if unknown_cmds:
            die(f"unknown key(s) in 'commands': {', '.join(unknown_cmds)}")
        for k, v in cmds_raw.items():
            if v is None:
                commands[k] = None
            elif isinstance(v, str):
                commands[k] = v if v.strip() else None
            else:
                die(f"'commands.{k}' must be a string or null")

    risk_paths = {"impact_i3": [], "complexity_l3": []}
    if "risk_paths" in raw:
        rp_raw = raw["risk_paths"]
        if not isinstance(rp_raw, dict):
            die("'risk_paths' must be a table/object")
        unknown_rp = sorted(set(rp_raw.keys()) - RISK_KEYS)
        if unknown_rp:
            die(f"unknown key(s) in 'risk_paths': {', '.join(unknown_rp)}")
        for k, v in rp_raw.items():
            risk_paths[k] = validate_str_list(v, f"risk_paths.{k}")

    gates = {"core": [], "plugins": []}
    if "gates" in raw:
        g_raw = raw["gates"]
        if not isinstance(g_raw, dict):
            die("'gates' must be a table/object")
        unknown_g = sorted(set(g_raw.keys()) - GATE_KEYS)
        if unknown_g:
            die(f"unknown key(s) in 'gates': {', '.join(unknown_g)}")
        for k, v in g_raw.items():
            gates[k] = validate_str_list(v, f"gates.{k}")

    tracker = {"type": "mcp-dashboard"}
    if "tracker" in raw:
        t_raw = raw["tracker"]
        if not isinstance(t_raw, dict):
            die("'tracker' must be a table/object")
        unknown_t = sorted(set(t_raw.keys()) - TRACKER_KEYS)
        if unknown_t:
            die(f"unknown key(s) in 'tracker': {', '.join(unknown_t)}")
        t_out = {}
        if "type" in t_raw:
            t_type = t_raw["type"]
            if not isinstance(t_type, str) or t_type not in TRACKER_TYPES:
                die(f"'tracker.type' must be one of {sorted(TRACKER_TYPES)} (got: {t_type!r})")
            t_out["type"] = t_type
        else:
            t_out["type"] = "mcp-dashboard"
        if "workspace_id" in t_raw and t_raw["workspace_id"] is not None:
            wid = t_raw["workspace_id"]
            if type(wid) is not int or wid <= 0:
                die(f"'tracker.workspace_id' must be a positive integer (got: {wid!r})")
            t_out["workspace_id"] = wid
        elif "workspace_id" in t_raw:
            t_out["workspace_id"] = None
        for k in ("project_key", "repo", "file", "path"):
            if k in t_raw:
                v = t_raw[k]
                if v is None:
                    t_out[k] = None
                elif isinstance(v, str) and v.strip():
                    t_out[k] = v
                else:
                    die(f"'tracker.{k}' must be a non-empty string or null")
        tracker = t_out

    runner = {"type": "headless", "worktree": False}
    if "runner" in raw:
        rn_raw = raw["runner"]
        if not isinstance(rn_raw, dict):
            die("'runner' must be a table/object")
        unknown_rn = sorted(set(rn_raw.keys()) - RUNNER_KEYS)
        if unknown_rn:
            die(f"unknown key(s) in 'runner': {', '.join(unknown_rn)}")
        rn_out = {"type": "headless", "worktree": False}
        if "type" in rn_raw:
            rn_type = rn_raw["type"]
            if not isinstance(rn_type, str) or not rn_type.strip():
                die(f"'runner.type' must be a non-empty string (got: {rn_type!r})")
            import re as _re
            if not _re.match(r"^[a-z0-9][a-z0-9-]*$", rn_type.strip()):
                die(f"'runner.type' must match ^[a-z0-9][a-z0-9-]*$ (got: {rn_type!r})")
            rn_out["type"] = rn_type.strip()
        if "worktree" in rn_raw:
            if type(rn_raw["worktree"]) is not bool:
                die(f"'runner.worktree' must be a boolean (got: {rn_raw['worktree']!r})")
            rn_out["worktree"] = rn_raw["worktree"]
        if "dir" in rn_raw:
            if rn_raw["dir"] is None:
                rn_out["dir"] = None
            else:
                rn_out["dir"] = validate_safe_repo_relpath(rn_raw["dir"], "runner.dir", repo_real)
        runner = rn_out

    return {
        "schema_version": 1,
        "project": project,
        "stack": stack,
        "env_facts_path": env_facts_path,
        "coding_standards": coding_standards,
        "commands": commands,
        "risk_paths": risk_paths,
        "gates": gates,
        "tracker": tracker,
        "runner": runner,
    }


def detect_format_by_name(path_str):
    lower = path_str.lower()
    if lower.endswith((".yaml", ".yml")):
        die(f"YAML configuration is not supported ({path_str}); use .cross-harness.toml or .cross-harness.json")
    if lower.endswith(".toml"):
        return "toml"
    if lower.endswith(".json"):
        return "json"
    die(f"unsupported configuration file extension ({path_str}); expected .toml or .json")


def resolve_explicit_file(raw_path, source_label, repo_real):
    if "\x00" in raw_path:
        die(f"{source_label} config path contains illegal null byte")
    if os.path.isabs(raw_path):
        cand = raw_path
    else:
        parts = raw_path.replace("\\", "/").split("/")
        if ".." in parts:
            cand_real = os.path.realpath(os.path.join(repo_real, raw_path))
            if not is_within_repo(cand_real, repo_real):
                die(f"{source_label} config path escapes repository root: {raw_path}")
        cand = os.path.join(repo_real, raw_path)

    if not os.path.lexists(cand):
        die(f"{source_label} config file not found: {raw_path}")
    real_p = os.path.realpath(cand)
    if not os.path.isabs(raw_path) and not is_within_repo(real_p, repo_real):
        die(f"{source_label} config symlink escapes repository root: {raw_path}")
    if not os.path.exists(real_p) or not os.path.isfile(real_p):
        die(f"{source_label} config path is not a regular file: {raw_path}")
    fmt = detect_format_by_name(cand)
    return real_p, fmt


def parse_config_file(real_p, fmt):
    if fmt == "toml":
        if tomllib is None:
            die(
                f"cannot parse TOML config '{real_p}': Python {sys.version.split()[0]} lacks stdlib 'tomllib' "
                "(requires Python 3.11+); upgrade Python to 3.11+ or use .cross-harness.json"
            )
        try:
            with open(real_p, "rb") as fh:
                return tomllib.load(fh)
        except Exception as exc:
            die(f"invalid TOML syntax in {real_p}: {exc}")
    else:
        try:
            with open(real_p, "rb") as fh:
                try:
                    return json.loads(fh.read().decode("utf-8"))
                except (json.JSONDecodeError, UnicodeDecodeError) as exc:
                    die(f"invalid JSON config {real_p!r}: {exc}")
        except Exception as exc:
            die(f"invalid JSON syntax in {real_p}: {exc}")


def lookup_dot_path(dot_path, cfg, envelope):
    parts = dot_path.split(".")
    if not dot_path or any(not p for p in parts):
        die(f"invalid --get path: {dot_path!r}")

    cur = cfg
    found_in_cfg = True
    for p in parts:
        if isinstance(cur, dict) and p in cur:
            cur = cur[p]
        else:
            found_in_cfg = False
            break
    if found_in_cfg:
        return cur

    if len(parts) == 1 and parts[0] in ENVELOPE_KEYS:
        return envelope[parts[0]]

    die(f"config path not found: {dot_path}")


def main():
    argv = sys.argv[1:]
    repo_arg = "."
    file_arg = None
    get_path = None
    json_mode = False
    validate_mode = False

    i = 0
    while i < len(argv):
        arg = argv[i]
        if arg in ("-h", "--help"):
            print_help()
            sys.exit(0)
        elif arg == "--repo":
            if i + 1 >= len(argv) or not argv[i + 1]:
                die("--repo requires a directory path")
            repo_arg = argv[i + 1]
            i += 2
        elif arg == "--file":
            if i + 1 >= len(argv) or not argv[i + 1]:
                die("--file requires a file path")
            file_arg = argv[i + 1]
            i += 2
        elif arg == "--get":
            if i + 1 >= len(argv) or not argv[i + 1]:
                die("--get requires a dot.path")
            get_path = argv[i + 1]
            i += 2
        elif arg == "--json":
            json_mode = True
            i += 1
        elif arg == "--validate":
            validate_mode = True
            i += 1
        else:
            die(f"unknown option: {arg}")

    if not os.path.exists(repo_arg):
        die(f"--repo directory does not exist: {repo_arg}")
    if not os.path.isdir(repo_arg):
        die(f"--repo path is not a directory: {repo_arg}")
    repo_real = os.path.realpath(repo_arg)

    env_cfg = os.environ.get("CROSS_HARNESS_CONFIG_FILE", "").strip()

    found = False
    source = "default"
    fmt = "default"
    config_path = None
    raw_cfg = {}

    if file_arg is not None:
        config_path, fmt = resolve_explicit_file(file_arg, "cli", repo_real)
        source = "cli"
        found = True
    elif env_cfg:
        config_path, fmt = resolve_explicit_file(env_cfg, "env", repo_real)
        source = "env"
        found = True
    else:
        toml_cand = os.path.join(repo_real, ".cross-harness.toml")
        json_cand = os.path.join(repo_real, ".cross-harness.json")
        has_toml = os.path.lexists(toml_cand)
        has_json = os.path.lexists(json_cand)
        if has_toml and has_json:
            sys.stderr.write(
                f"WARN: both .cross-harness.toml and .cross-harness.json exist in {repo_real}; using .cross-harness.toml\n"
            )
            chosen_cand, source, fmt = toml_cand, "toml", "toml"
            found = True
        elif has_toml:
            chosen_cand, source, fmt = toml_cand, "toml", "toml"
            found = True
        elif has_json:
            chosen_cand, source, fmt = json_cand, "json", "json"
            found = True
        else:
            chosen_cand = None

        if found:
            real_p = os.path.realpath(chosen_cand)
            if not is_strict_within_repo(real_p, repo_real):
                die(f"config file symlink escapes repository root: {chosen_cand}")
            if not os.path.exists(real_p) or not os.path.isfile(real_p):
                die(f"config path is not a regular file: {chosen_cand}")
            config_path = real_p

    if found:
        raw_cfg = parse_config_file(config_path, fmt)

    norm_cfg = validate_and_normalize(raw_cfg, repo_real, found)
    rel_path = compute_rel_path(config_path, repo_real)

    envelope = {
        "schema_version": 1,
        "found": found,
        "source": source,
        "format": fmt,
        "config_path": config_path,
        "rel_path": rel_path,
        "valid": True,
        "config": norm_cfg,
    }

    if get_path is not None:
        val = lookup_dot_path(get_path, norm_cfg, envelope)
        if json_mode:
            sys.stdout.write(json.dumps(val, ensure_ascii=False) + "\n")
        else:
            if val is None:
                pass
            elif isinstance(val, bool):
                sys.stdout.write(("true" if val else "false") + "\n")
            elif isinstance(val, list):
                for item in val:
                    sys.stdout.write(f"{item}\n")
            elif isinstance(val, dict):
                sys.stdout.write(json.dumps(val, ensure_ascii=False) + "\n")
            else:
                sys.stdout.write(f"{val}\n")
        sys.exit(0)

    if json_mode:
        sys.stdout.write(json.dumps(envelope, ensure_ascii=False, indent=2) + "\n")
    elif validate_mode:
        loc = rel_path if rel_path is not None else "default"
        sys.stdout.write(f"OK: valid cross-harness config (source={source}, path={loc})\n")
    else:
        if config_path is not None:
            sys.stdout.write(config_path + "\n")

    sys.exit(0)


if __name__ == "__main__":
    main()
PY
