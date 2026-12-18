#!/usr/bin/env bash
# trackers/github.sh — GitHub Issues tracker adapter via gh CLI (argv-only, no shell invocation)
set -euo pipefail

exec python3 - "$@" <<'PY'
import json
import os
import re
import subprocess
import sys

OWNER_REPO_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9_.-]*/[A-Za-z0-9][A-Za-z0-9_.-]*$")
VALID_STAGES = {"INIT", "REQ", "DESIGN", "REVIEW", "PLAN", "DEV", "TEST", "CLOSE"}
VALID_ACTIONS = {"get", "update_stage", "attach_deliverables", "close"}


def die(msg, code=2):
    sys.stderr.write(f"ERROR: {msg}\n")
    sys.exit(code)


def parse_task_id(raw_id):
    if not isinstance(raw_id, str) or "\x00" in raw_id:
        die(f"invalid --task-id {raw_id!r}")
    s = raw_id.strip()
    if s.startswith("#"):
        s = s[1:]
    if not re.fullmatch(r"[0-9]+", s):
        die(f"invalid GitHub issue --task-id {raw_id!r} (expected positive integer)")
    num = int(s)
    if num <= 0:
        die(f"invalid GitHub issue --task-id {raw_id!r} (must be >= 1)")
    return num


def validate_github_repo(raw_repo):
    if not isinstance(raw_repo, str) or "\x00" in raw_repo:
        die(f"invalid --github-repo {raw_repo!r}")
    r = raw_repo.strip()
    if not OWNER_REPO_RE.match(r):
        die(f"invalid GitHub owner/repo {raw_repo!r}")
    owner, repo_name = r.split("/", 1)
    if owner in (".", "..") or repo_name in (".", "..") or ".." in r.split("/"):
        die(f"invalid GitHub owner/repo {raw_repo!r}")
    return r


def validate_ref(raw_ref):
    if not isinstance(raw_ref, str) or "\x00" in raw_ref or "=" not in raw_ref:
        die(f"--ref must be in '<name>=<path_or_url>' format (got: {raw_ref!r})")
    k, v = raw_ref.split("=", 1)
    if not k.strip() or not v.strip():
        die(f"--ref key and value must be non-empty (got: {raw_ref!r})")
    return f"{k.strip()}={v.strip()}"


def parse_args(argv):
    opts = {
        "action": None,
        "task_id": None,
        "github_repo": None,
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
        elif tok in ("--repo", "--tracker", "--task-id", "--github-repo", "--title", "--stage", "--status", "--note", "--summary", "--deliverable", "--file", "--ref"):
            if i + 1 >= len(argv):
                die(f"missing value for {tok}")
            val = argv[i + 1]
            if tok == "--repo":
                opts["repo"] = val
            elif tok == "--tracker":
                pass
            elif tok == "--task-id":
                opts["task_id"] = val
            elif tok == "--github-repo":
                opts["github_repo"] = val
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
            elif k == "--github-repo":
                opts["github_repo"] = val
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


def run_gh(gh_bin, args_list, repo_dir):
    cmd = [gh_bin] + args_list
    try:
        proc = subprocess.run(cmd, capture_output=True, text=True, cwd=repo_dir)
    except FileNotFoundError as exc:
        die(f"gh CLI not found ({gh_bin}): {exc}", 1)
    except OSError as exc:
        die(f"failed to execute gh CLI ({gh_bin}): {exc}", 1)
    if proc.returncode != 0:
        detail = proc.stderr.strip() or proc.stdout.strip() or f"exit code {proc.returncode}"
        die(f"gh command failed ({' '.join(args_list[:2])}): {detail}", 1)
    return proc.stdout


def build_deliverables_markdown(deliverables, files, refs, summary=None):
    lines = []
    if summary is not None and summary.strip():
        lines.append(f"**Summary:** {summary}")
    if deliverables or files:
        lines.append("**Deliverables:**")
        for d in deliverables:
            lines.append(f"- {d}")
        for f in files:
            lines.append(f"- file: {f}")
    if refs:
        lines.append("**Refs:**")
        for r in refs:
            lines.append(f"- {r}")
    return "\n".join(lines)


def emit_result(result, json_flag):
    if os.environ.get("TRACKER_OUTPUT_FORMAT") == "result_json" or json_flag:
        sys.stdout.write(json.dumps(result, ensure_ascii=False) + "\n")
    else:
        sys.stdout.write(f"OK: github result={json.dumps(result, ensure_ascii=False)}\n")


def main():
    opts = parse_args(sys.argv[1:])
    action = opts["action"]
    if action not in VALID_ACTIONS:
        die(f"unknown or missing action: {action!r}")

    repo_env = os.environ.get("TRACKER_REPO_DIR") or opts["repo"] or "."
    if not os.path.isdir(repo_env):
        die(f"repository directory does not exist: {repo_env!r}")
    repo_dir = os.path.realpath(repo_env)

    cfg_raw = os.environ.get("TRACKER_CONFIG_JSON", "")
    cfg_tracker = {}
    if cfg_raw.strip():
        try:
            cfg_tracker = json.loads(cfg_raw).get("config", {}).get("tracker", {}) or {}
        except json.JSONDecodeError as exc:
            die(f"invalid TRACKER_CONFIG_JSON: {exc}")

    if opts["task_id"] is None:
        die("missing required --task-id")
    issue_num = parse_task_id(opts["task_id"])

    gh_repo = None
    if opts["github_repo"] is not None:
        gh_repo = validate_github_repo(opts["github_repo"])
    elif cfg_tracker.get("repo"):
        gh_repo = validate_github_repo(cfg_tracker["repo"])

    stage_norm = None
    if action == "update_stage":
        if opts["stage"] is None:
            die("update_stage requires --stage <STAGE>")
        stage_norm = opts["stage"].strip().upper()
        if stage_norm not in VALID_STAGES:
            die(f"invalid --stage {opts['stage']!r} (expected one of {sorted(VALID_STAGES)})")

    for d in opts["deliverables"]:
        if not isinstance(d, str) or "\x00" in d or not d.strip():
            die("--deliverable must be a non-empty string")
    for f in opts["files"]:
        if not isinstance(f, str) or "\x00" in f or not f.strip():
            die("--file must be a non-empty string")
    validated_refs = [validate_ref(r) for r in opts["refs"]]

    if action == "attach_deliverables":
        if not opts["deliverables"] and not opts["files"] and not validated_refs:
            die("attach_deliverables requires at least one --deliverable, --file, or --ref")

    gh_bin = os.environ.get("GH_BIN") or "gh"
    repo_flags = ["--repo", gh_repo] if gh_repo else []

    if action == "get":
        fields = "number,title,state,labels"
        if os.environ.get("CROSS_HARNESS_READ_CRITERIA") == "1":
            fields += ",body"
        out = run_gh(
            gh_bin,
            ["issue", "view", str(issue_num)] + repo_flags + ["--json", fields],
            repo_dir,
        )
        try:
            data = json.loads(out)
        except json.JSONDecodeError as exc:
            die(f"gh issue view returned invalid JSON: {exc}", 1)
        data["repo"] = gh_repo
        emit_result(data, opts["json"])

    elif action == "update_stage":
        label = f"stage:{stage_norm}"
        run_gh(
            gh_bin,
            ["issue", "edit", str(issue_num)] + repo_flags + ["--add-label", label],
            repo_dir,
        )
        commented = False
        if opts["note"] is not None and opts["note"] != "":
            run_gh(
                gh_bin,
                ["issue", "comment", str(issue_num)] + repo_flags + ["--body", opts["note"]],
                repo_dir,
            )
            commented = True
        emit_result(
            {
                "issue": issue_num,
                "stage": stage_norm,
                "labels_added": [label],
                "commented": commented,
            },
            opts["json"],
        )

    elif action == "attach_deliverables":
        body = build_deliverables_markdown(opts["deliverables"], opts["files"], validated_refs)
        run_gh(
            gh_bin,
            ["issue", "comment", str(issue_num)] + repo_flags + ["--body", body],
            repo_dir,
        )
        deliv_out = list(opts["deliverables"]) + [f"file:{f}" for f in opts["files"]]
        emit_result(
            {
                "issue": issue_num,
                "commented": True,
                "deliverables": deliv_out,
                "refs": validated_refs,
            },
            opts["json"],
        )

    elif action == "close":
        has_content = bool(
            (opts["summary"] is not None and opts["summary"].strip())
            or opts["deliverables"]
            or opts["files"]
            or validated_refs
        )
        commented = False
        if has_content:
            body = build_deliverables_markdown(
                opts["deliverables"], opts["files"], validated_refs, summary=opts["summary"]
            )
            run_gh(
                gh_bin,
                ["issue", "comment", str(issue_num)] + repo_flags + ["--body", body],
                repo_dir,
            )
            commented = True
        run_gh(
            gh_bin,
            ["issue", "close", str(issue_num)] + repo_flags,
            repo_dir,
        )
        emit_result(
            {
                "issue": issue_num,
                "closed": True,
                "commented": commented,
            },
            opts["json"],
        )


if __name__ == "__main__":
    main()
PY
