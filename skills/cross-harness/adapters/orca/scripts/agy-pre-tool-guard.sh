#!/usr/bin/env bash
# cross-harness-orca worker guard for Antigravity (agy) — PreToolUse hook adapter.
#
# Installed once as the global named hook "cross-harness-orca-worker" by
# providers/antigravity.sh. Zero impact on human sessions: without
# ORCA_CROSS_HARNESS_WORKER=1 every call is answered with {"decision":"allow"}.
#
# Input  (stdin): agy PreToolUse JSON  {"toolCall":{"name":...,"args":{...}}, ...}
# Output (stdout): {"decision":"allow|auto_approve|deny","reason":...}
#
# Policy (ORCA_AGY_POLICY_FILE, written per worker by the provider):
#   allow_write      false => every file-writing tool is denied (read-only roles, e.g. diagnosis)
#   deny_tools       tool names that are always denied (web, subagents, schedulers)
#   allow_commands   run_command allowlist (token-prefix match per shell segment)
#   deny_commands    never allowed, checked first (git push/fetch/pull/merge/rebase/checkout)
# Write scope (ORCA_SCOPE_FILE) is enforced by delegating to scope-guard.sh so Claude and
# Antigravity workers share one implementation (and one .orca-scope.json format). Writes are
# additionally confined to the workspace (+ agy artifact dir) and never reach .git/.
# Allowlisted commands and writes that pass every gate answer "auto_approve": unattended workers
# have nobody to click an approval prompt, so "ask" would hang them (or be auto-denied in -p mode).
set -euo pipefail

payload="$(cat 2>/dev/null || true)"

if [[ "${ORCA_CROSS_HARNESS_WORKER:-0}" != "1" ]]; then
  printf '{"decision":"allow"}\n'
  exit 0
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

python3 - "$payload" "$SCRIPT_DIR/scope-guard.sh" <<'PY'
import json
import os
import re
import shlex
import subprocess
import sys

payload_raw, scope_guard = sys.argv[1:3]

WRITE_TOOLS = {"write_file", "edit_file", "write_to_file", "replace_file_content", "multi_replace_file_content"}
PATH_KEYS = ("Path", "TargetFile", "AbsolutePath", "FilePath", "file_path")


def emit(decision, reason=None):
    out = {"decision": decision}
    if reason:
        out["reason"] = reason
    print(json.dumps(out, ensure_ascii=False))
    sys.exit(0)


try:
    payload = json.loads(payload_raw) if payload_raw.strip() else {}
except Exception:
    emit("deny", "cross-harness-orca guard: unparseable PreToolUse payload (fail-closed)")

call = payload.get("toolCall") or {}
name = call.get("name") or ""
args = call.get("args") or {}

policy = None
policy_path = os.environ.get("ORCA_AGY_POLICY_FILE", "")
if policy_path:
    try:
        policy = json.load(open(policy_path, encoding="utf-8"))
    except Exception:
        emit("deny", f"cross-harness-orca guard: policy file unreadable: {policy_path} (fail-closed)")


def normalize_segment(segment):
    """Return the effective command words of one shell segment, or None for a bare `cd`."""
    try:
        words = shlex.split(segment)
    except ValueError:
        words = segment.split()
    # leading VAR=value assignments and transparent wrappers
    while words and re.match(r"^[A-Za-z_][A-Za-z0-9_]*=", words[0]):
        words = words[1:]
    changed = True
    while changed and words:
        changed = False
        if words[0] in ("env", "nohup", "nice"):
            words = words[1:]
            changed = True
        elif words[0] == "timeout" and len(words) > 2:
            words = words[2:]
            changed = True
    if not words or words[0] == "cd":
        return None
    # `git -C <dir> <sub>` must be judged by <sub>, otherwise `git -C x push` would hide the push.
    if words[0] == "git":
        rest = words[1:]
        cleaned = []
        skip = False
        for w in rest:
            if skip:
                skip = False
                continue
            if w == "-C":
                skip = True
                continue
            cleaned.append(w)
        words = ["git"] + cleaned
    return words


def matches(words, prefix):
    pw = prefix.split()
    return words[:len(pw)] == pw


def check_scope_path(path, scope_guard):
    proc = subprocess.run(
        ["bash", scope_guard],
        input=json.dumps({"tool_input": {"file_path": path}}),
        capture_output=True, text=True, env=os.environ.copy(),
    )
    if proc.returncode != 0:
        return (proc.stderr or "SCOPE GUARD: path outside allowed scope").strip()
    return None


def validate_git_add_or_commit(words, seg, scope_guard):
    if len(words) < 2 or words[0] != "git" or words[1] not in ("add", "commit"):
        return None
    sub = words[1]
    if os.environ.get("ORCA_WORKER_NO_COMMIT") == "1":
        return (
            f"same-worktree concurrent mode (--no-commit / ORCA_WORKER_NO_COMMIT=1): "
            f"'git {sub}' is forbidden; leave scoped edits in the working tree for the Supervisor "
            f"to stage and commit sequentially"
        )
    scope_env = os.environ.get("ORCA_SCOPE_FILE", "")
    rest = words[2:]

    if sub == "add":
        flags = []
        paths = []
        after_dd = False
        for tok in rest:
            if not after_dd and tok == "--":
                after_dd = True
                continue
            if not after_dd and tok.startswith("-"):
                flags.append(tok)
            else:
                paths.append(tok)
        for fl in flags:
            if fl in ("-A", "--all", "-u", "--update"):
                return (
                    f"broad 'git add {fl}' is forbidden; stage only explicit files within your scope "
                    f"(e.g. git add -- <file1> <file2>): {seg.strip()}"
                )
            if fl.startswith("-") and not fl.startswith("--") and any(ch in fl[1:] for ch in ("A", "u")):
                return (
                    f"broad 'git add {fl}' is forbidden; stage only explicit files within your scope "
                    f"(e.g. git add -- <file1> <file2>): {seg.strip()}"
                )
        if not paths:
            return f"'git add' requires explicit file paths within your scope: {seg.strip()}"
        for p in paths:
            norm = p.rstrip("/")
            if norm in ("", ".", "..", ":") or p.startswith(":(") or any(ch in p for ch in ("*", "?", "[")):
                return (
                    f"broad path '{p}' in 'git add' is forbidden; stage explicit files within your scope "
                    f"(e.g. git add -- <file1> <file2>): {seg.strip()}"
                )
            if scope_env:
                err = check_scope_path(p, scope_guard)
                if err:
                    return err
        return None

    # sub == "commit"
    # Walk flags before "--", skipping option arguments of flags like -m / -F / -C / -c / --author / --date.
    VALUE_FLAGS = {"-m", "--message", "-F", "--file", "-C", "--reuse-message", "-c", "--reedit-message",
                   "--author", "--date", "--cleanup", "--fixup", "--squash", "-t", "--template", "-S", "--gpg-sign"}
    paths = []
    after_dd = False
    i = 0
    while i < len(rest):
        tok = rest[i]
        if not after_dd and tok == "--":
            after_dd = True
            i += 1
            continue
        if after_dd:
            paths.append(tok)
            i += 1
            continue
        if tok in ("-a", "--all"):
            return (
                f"broad 'git commit {tok}' is forbidden; stage explicit files and commit only your scoped paths "
                f"(git commit --only -m ... -- <files>): {seg.strip()}"
            )
        if tok.startswith("-") and not tok.startswith("--"):
            # Combined short flags like -am "msg" or -sa; stop scanning short flag chars once a value-taking flag (m/F/c/C/t/u) appears.
            for ch in tok[1:]:
                if ch == "a":
                    return (
                        f"broad 'git commit {tok}' is forbidden; stage explicit files and commit only your scoped paths "
                        f"(git commit --only -m ... -- <files>): {seg.strip()}"
                    )
                if ch in ("m", "F", "c", "C", "t", "u"):
                    break
            if tok in VALUE_FLAGS:
                i += 2
                continue
            i += 1
            continue
        if tok in VALUE_FLAGS:
            i += 2
            continue
        if not tok.startswith("-"):
            paths.append(tok)
        i += 1
    if scope_env and paths:
        for p in paths:
            err = check_scope_path(p, scope_guard)
            if err:
                return err
    return None


def evaluate_command(command, allow, deny, scope_guard):
    if re.search(r"\$\(|`|<\(|>\(", command):
        return "deny", "command/process substitution is not allowed for workers"
    segments = [s for s in re.split(r"&&|\|\||;|\||\n", command) if s.strip()]
    for seg in segments:
        words = normalize_segment(seg)
        if words is None:
            continue
        for d in deny:
            if matches(words, d):
                return "deny", f"'{d}' is forbidden for workers (cross-harness Core #6): {seg.strip()}"
        if not any(matches(words, a) for a in allow):
            return "deny", f"command not in the worker allowlist: {seg.strip()}"
        git_err = validate_git_add_or_commit(words, seg, scope_guard)
        if git_err:
            return "deny", git_err
    return "auto_approve", None


if policy and name in set(policy.get("deny_tools") or []):
    emit("deny", f"tool '{name}' is disabled for cross-harness-orca workers")

if name in WRITE_TOOLS:
    if policy and not policy.get("allow_write", True):
        emit("deny", f"role '{policy.get('role')}' is read-only: file writes are not allowed")
    path = ""
    for key in PATH_KEYS:
        if args.get(key):
            path = args[key]
            break
    if path:
        # Writes must stay inside the workspace (or agy's own artifact dir) and never touch .git/.
        roots = [os.path.realpath(r) for r in (payload.get("workspacePaths") or []) if r]
        artifact_dir = payload.get("artifactDirectoryPath") or ""
        if artifact_dir:
            roots.append(os.path.realpath(os.path.expanduser(artifact_dir)))
        base = (payload.get("workspacePaths") or [payload.get("cwd") or os.getcwd()])[0]
        resolved = os.path.realpath(path if os.path.isabs(path) else os.path.join(base, path))
        if ".git" in resolved.split(os.sep):
            emit("deny", f"writes inside .git/ are forbidden for workers: {resolved}")
        if roots and not any(resolved == r or resolved.startswith(r.rstrip(os.sep) + os.sep) for r in roots):
            emit("deny", f"write outside the workspace is forbidden for workers: {resolved}")
        scope_env = os.environ.get("ORCA_SCOPE_FILE", "")
        if scope_env:
            proc = subprocess.run(
                ["bash", scope_guard],
                input=json.dumps({"tool_input": {"file_path": path}}),
                capture_output=True, text=True, env=os.environ.copy(),
            )
            if proc.returncode != 0:
                emit("deny", (proc.stderr or "SCOPE GUARD: write blocked").strip())
    # Unattended workers cannot answer an approval prompt: a write that passed every gate above is approved here.
    emit("auto_approve" if policy else "allow")

if name == "run_command" and policy:
    decision, reason = evaluate_command(
        args.get("CommandLine") or "",
        policy.get("allow_commands") or [],
        policy.get("deny_commands") or [],
        scope_guard,
    )
    emit(decision, reason)

emit("allow")
PY
