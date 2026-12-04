#!/usr/bin/env bash
# check-env-facts.sh — Safe-by-default anti-drift env-facts checker (5-layer read-only sandbox)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export CROSS_HARNESS_RESOLVE_ENV_FACTS_SCRIPT="$SCRIPT_DIR/resolve-env-facts.sh"

exec python3 - "$@" <<'PY'
import datetime
import json
import os
import re
import shlex
import signal
import subprocess
import sys

CLASS_A_EXACT = {
    ("java", "-version"),
    ("node", "-v"),
    ("node", "--version"),
    ("npm", "-v"),
    ("npm", "--version"),
    ("pnpm", "-v"),
    ("pnpm", "--version"),
    ("python3", "--version"),
    ("python3", "-V"),
    ("python", "--version"),
    ("python", "-V"),
    ("go", "version"),
    ("mvn", "-version"),
    ("mvn", "--version"),
    ("bash", "--version"),
    ("git", "--version"),
}

CLASS_B_EXACT = {
    ("git", "rev-parse", "--show-toplevel"),
    ("git", "rev-parse", "--abbrev-ref", "HEAD"),
    ("git", "rev-parse", "HEAD"),
    ("git", "branch", "--show-current"),
    ("git", "status", "--short"),
}

SAFE_ENV_KEYS = (
    "PATH",
    "HOME",
    "LANG",
    "LC_ALL",
    "LC_CTYPE",
    "TERM",
    "TMPDIR",
    "USER",
    "LOGNAME",
    "JAVA_HOME",
    "GOROOT",
    "GOPATH",
    "NVM_DIR",
    "PYENV_ROOT",
    "VIRTUAL_ENV",
)

METACHAR_TOKENS = (";", "|", "&", "`", "$(", "${", ">", "<", "\n", "\r", "\x00")
NO_CMD_VALUES = {"", "-", "none", "n/a"}

RE_EF_HEADING = re.compile(r'^(#{2,4})\s+(EF-[A-Za-z0-9_-]+)(?:\s+(.*))?$')
RE_ANY_HEADING = re.compile(r'^#{1,4}\s+')
RE_KEYWORDS = re.compile(r'^\s*[-*]\s*(?:\*\*)?\s*(?:关键词|keywords)\s*(?:\*\*)?\s*[:：](.*)$', re.I)
RE_STATUS = re.compile(r'^\s*[-*]\s*(?:\*\*)?\s*(?:状态|status)\s*(?:\*\*)?\s*[:：](.*)$', re.I)
RE_VERIFIED_DATE = re.compile(r'^\s*[-*]\s*(?:\*\*)?\s*(?:验证日期|verified_at|verified_date)\s*(?:\*\*)?\s*[:：](.*)$', re.I)
RE_SOURCE_TASK = re.compile(r'^\s*[-*]\s*(?:\*\*)?\s*(?:来源任务|source_task)\s*(?:\*\*)?\s*[:：](.*)$', re.I)
RE_VERIFY_CMD = re.compile(r'^\s*[-*]\s*(?:\*\*)?\s*(?:verify_cmd|核验命令)\s*(?:\*\*)?\s*[:：](.*)$', re.I)
RE_EXPECTED = re.compile(r'^\s*[-*]\s*(?:\*\*)?\s*(?:expected|期望输出)\s*(?:\*\*)?\s*[:：](.*)$', re.I)


def print_help():
    sys.stdout.write(
        "Usage: check-env-facts.sh [options]\n\n"
        "Options:\n"
        "  --repo <dir>           Repository root (default .)\n"
        "  --file <path>          Explicit env-facts file (overrides resolve-env-facts.sh)\n"
        "  --run-checks           Execute whitelisted read-only verify_cmd probes (default off)\n"
        "  --stale-days <N>       Stale threshold in days (non-negative integer, default 30)\n"
        "  --timeout <sec>        Per-command timeout in seconds (1..60, default 5)\n"
        "  --today <YYYY-MM-DD>   Reference date (default today)\n"
        "  --keyword <k1,k2>      Filter entries matching any keyword (case-insensitive)\n"
        "  --json                 Output structured JSON (schema_version: 1)\n"
        "  -h, --help             Show this help message and exit 0\n"
    )


def die_usage(msg):
    sys.stderr.write(f"ERROR: {msg}\n")
    sys.exit(2)


def parse_date_strict(raw, flag_name):
    if not re.fullmatch(r'\d{4}-\d{2}-\d{2}', raw):
        die_usage(f"invalid date for {flag_name}: {raw} (expected YYYY-MM-DD)")
    try:
        return datetime.date.fromisoformat(raw)
    except ValueError:
        die_usage(f"invalid calendar date for {flag_name}: {raw}")


def strip_comments_and_fences(text):
    out_lines = []
    in_fence = False
    fence_char = ""
    fence_len = 0
    in_comment = False

    for raw_line in text.splitlines():
        line = raw_line
        if in_fence:
            m_close = re.match(r'^\s*(`{3,}|~{3,})\s*$', line)
            if m_close and m_close.group(1)[0] == fence_char and len(m_close.group(1)) >= fence_len:
                in_fence = False
                fence_char = ""
                fence_len = 0
            out_lines.append("")
            continue

        if not in_comment:
            m_open = re.match(r'^\s*(`{3,}|~{3,})', line)
            if m_open:
                in_fence = True
                fence_char = m_open.group(1)[0]
                fence_len = len(m_open.group(1))
                out_lines.append("")
                continue

        cleaned_parts = []
        pos = 0
        n = len(line)
        while pos < n:
            if in_comment:
                end_idx = line.find("-->", pos)
                if end_idx == -1:
                    pos = n
                    break
                in_comment = False
                pos = end_idx + 3
            else:
                start_idx = line.find("<!--", pos)
                if start_idx == -1:
                    cleaned_parts.append(line[pos:])
                    break
                cleaned_parts.append(line[pos:start_idx])
                end_idx = line.find("-->", start_idx + 4)
                if end_idx == -1:
                    in_comment = True
                    break
                pos = end_idx + 3
        out_lines.append("".join(cleaned_parts))

    return out_lines


def normalize_outer_backticks(raw):
    val = raw.strip()
    if len(val) >= 2 and val[0] == "`" and val[-1] == "`":
        val = val[1:-1].strip()
    return val


def is_sensitive_rel_path(path_str):
    norm = path_str.replace("\\", "/").strip()
    parts = [p for p in norm.split("/") if p and p != "."]
    if not parts:
        return False
    for seg in parts:
        seg_l = seg.lower()
        if seg_l in (".ssh", ".aws", ".env"):
            return True
        if seg_l.startswith(".env."):
            return True
        if "credentials" in seg_l or "secret" in seg_l:
            return True
    base_l = parts[-1].lower()
    if base_l in ("id_rsa", "id_ed25519") or base_l.startswith("id_rsa.") or base_l.startswith("id_ed25519."):
        return True
    for ext in (".pem", ".key", ".p12", ".pfx"):
        if base_l.endswith(ext):
            return True
    return False


def audit_and_parse_cmd(verify_cmd, repo_real):
    """
    Returns (allowed, argv, reason).
    Layer 2 + Layer 3 strict validation.
    """
    for tok in METACHAR_TOKENS:
        if tok in verify_cmd:
            return False, None, f"包含禁用 shell 元字符或反引号: {repr(tok)}"

    try:
        argv = shlex.split(verify_cmd, posix=True)
    except ValueError as exc:
        return False, None, f"命令行词法拆解失败: {exc}"

    if not argv:
        return False, None, "空命令行"

    cmd = argv[0]
    if "/" in cmd or "\\" in cmd:
        return False, None, f"命令名禁止包含路径分隔符: {cmd}"

    tup = tuple(argv)
    if tup in CLASS_A_EXACT or tup in CLASS_B_EXACT:
        return True, argv, ""

    if len(argv) == 3 and cmd == "test" and argv[1] in ("-f", "-d"):
        target = argv[2]
        if not target:
            return False, None, "test 路径不能为空"
        if target.startswith("/") or target.startswith("~") or "\\" in target:
            return False, None, f"test 路径禁止绝对路径或家目录路径: {target}"
        segs = target.split("/")
        if ".." in segs:
            return False, None, f"test 路径禁止 '..' 向上穿越: {target}"
        if is_sensitive_rel_path(target):
            return False, None, f"test 路径命中敏感文件保护规则: {target}"
        target_real = os.path.realpath(os.path.join(repo_real, target))
        if not (target_real == repo_real or target_real.startswith(repo_real + os.sep)):
            return False, None, f"test 路径解析后逃逸出仓库根目录: {target}"
        rel_real = os.path.relpath(target_real, repo_real)
        if is_sensitive_rel_path(rel_real):
            return False, None, f"test 目标真实路径命中敏感文件保护规则: {rel_real}"
        return True, argv, ""

    return False, None, f"命令或参数未在只读白名单中授权: {argv!r}"


def run_whitelisted_cmd(argv, repo_real, timeout_sec):
    clean_env = {k: os.environ[k] for k in SAFE_ENV_KEYS if k in os.environ}
    try:
        proc = subprocess.Popen(
            argv,
            shell=False,
            cwd=repo_real,
            env=clean_env,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            start_new_session=True,
        )
    except FileNotFoundError:
        return "failed", "", f"命令未安装或不在 PATH 中: {argv[0]}"
    except OSError as exc:
        return "failed", "", f"命令启动失败: {exc}"

    try:
        raw_out, _ = proc.communicate(timeout=timeout_sec)
    except subprocess.TimeoutExpired:
        try:
            os.killpg(proc.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        try:
            raw_out, _ = proc.communicate()
        except Exception:
            raw_out = b""
        excerpt = raw_out[:4096].decode("utf-8", errors="replace") if raw_out else ""
        return "timeout", excerpt, f"命令执行超时（>{timeout_sec}s，已清理进程组）"

    full_out = (raw_out or b"").decode("utf-8", errors="replace")
    excerpt = (raw_out or b"")[:4096].decode("utf-8", errors="replace")
    if proc.returncode != 0:
        return "failed", excerpt, f"命令返回非零退出码: {proc.returncode}"
    return "ok", excerpt, full_out


def parse_entries(filepath):
    with open(filepath, "rb") as fh:
        text = fh.read().decode("utf-8", errors="replace")
    lines = strip_comments_and_fences(text)

    entries = []
    cur = None
    for line in lines:
        m_ef = RE_EF_HEADING.match(line)
        if m_ef:
            if cur is not None:
                entries.append(cur)
            cur = {
                "id": m_ef.group(2),
                "title": (m_ef.group(3) or "").strip(),
                "lines": [],
            }
            continue
        if RE_ANY_HEADING.match(line):
            if cur is not None:
                entries.append(cur)
                cur = None
            continue
        if cur is not None:
            cur["lines"].append(line)

    if cur is not None:
        entries.append(cur)

    parsed = []
    for item in entries:
        keywords = []
        declared_status = "active"
        verified_date_raw = ""
        source_task = ""
        raw_cmd = ""
        raw_expected = ""

        for ln in item["lines"]:
            m = RE_KEYWORDS.match(ln)
            if m:
                val = normalize_outer_backticks(m.group(1))
                keywords = [k.strip() for k in re.split(r'[,，]', val) if k.strip()]
                continue
            m = RE_STATUS.match(ln)
            if m:
                val = normalize_outer_backticks(m.group(1)).lower()
                if val:
                    declared_status = val
                continue
            m = RE_VERIFIED_DATE.match(ln)
            if m:
                verified_date_raw = normalize_outer_backticks(m.group(1))
                continue
            m = RE_SOURCE_TASK.match(ln)
            if m:
                source_task = normalize_outer_backticks(m.group(1))
                continue
            m = RE_VERIFY_CMD.match(ln)
            if m:
                raw_cmd = m.group(1)
                continue
            m = RE_EXPECTED.match(ln)
            if m:
                raw_expected = m.group(1)
                continue

        cmd_norm = normalize_outer_backticks(raw_cmd)
        if cmd_norm.lower() in NO_CMD_VALUES:
            verify_cmd = ""
        else:
            verify_cmd = cmd_norm

        expected_norm = normalize_outer_backticks(raw_expected)

        parsed.append({
            "id": item["id"],
            "title": item["title"],
            "keywords": keywords,
            "declared_status": declared_status,
            "verified_date": verified_date_raw or None,
            "source_task": source_task,
            "verify_cmd": verify_cmd,
            "expected": expected_norm,
        })

    return parsed


def main():
    argv = sys.argv[1:]
    repo_arg = "."
    file_arg = None
    run_checks = False
    stale_days = 30
    timeout_sec = 5
    today_date = datetime.date.today()
    keyword_filter = []
    json_mode = False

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
        elif arg == "--run-checks":
            run_checks = True
            i += 1
        elif arg == "--stale-days":
            if i + 1 >= len(argv):
                die_usage("--stale-days requires a non-negative integer")
            try:
                stale_days = int(argv[i + 1])
            except ValueError:
                die_usage(f"invalid --stale-days: {argv[i + 1]}")
            if stale_days < 0:
                die_usage("--stale-days must be >= 0")
            i += 2
        elif arg == "--timeout":
            if i + 1 >= len(argv):
                die_usage("--timeout requires an integer between 1 and 60")
            try:
                timeout_sec = int(argv[i + 1])
            except ValueError:
                die_usage(f"invalid --timeout: {argv[i + 1]}")
            if not (1 <= timeout_sec <= 60):
                die_usage("--timeout must be in 1..60")
            i += 2
        elif arg == "--today":
            if i + 1 >= len(argv):
                die_usage("--today requires YYYY-MM-DD")
            today_date = parse_date_strict(argv[i + 1], "--today")
            i += 2
        elif arg == "--keyword":
            if i + 1 >= len(argv):
                die_usage("--keyword requires comma-separated keywords")
            keyword_filter = [k.strip().lower() for k in re.split(r'[,，]', argv[i + 1]) if k.strip()]
            i += 2
        elif arg == "--json":
            json_mode = True
            i += 1
        else:
            die_usage(f"unknown option: {arg}")

    if not os.path.exists(repo_arg) or not os.path.isdir(repo_arg):
        die_usage(f"--repo directory does not exist: {repo_arg}")
    repo_real = os.path.realpath(repo_arg)

    if file_arg is not None:
        if os.path.isabs(file_arg):
            target_file = os.path.realpath(file_arg)
        else:
            target_file = os.path.realpath(os.path.join(repo_real, file_arg))
        if not os.path.isfile(target_file):
            die_usage(f"env-facts file not found: {file_arg}")
    else:
        resolver = os.environ.get("CROSS_HARNESS_RESOLVE_ENV_FACTS_SCRIPT", "")
        if not resolver or not os.path.isfile(resolver):
            die_usage("resolve-env-facts.sh not found")
        res = subprocess.run(
            ["bash", resolver, "--repo", repo_real, "--json"],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        if res.returncode != 0:
            err_txt = res.stderr.strip() or f"unable to resolve env-facts file under {repo_real}"
            die_usage(err_txt)
        try:
            res_data = json.loads(res.stdout)
            target_file = res_data["path"]
        except Exception as exc:
            die_usage(f"failed to parse resolver output: {exc}")
        if not target_file or not os.path.isfile(target_file):
            die_usage("resolved env-facts file does not exist")

    entries = parse_entries(target_file)
    if keyword_filter:
        kw_set = set(keyword_filter)
        entries = [
            e for e in entries
            if any(k.lower() in kw_set for k in e["keywords"])
        ]

    summary = {
        "total": len(entries),
        "fresh": 0,
        "drift": 0,
        "stale": 0,
        "blocked_unsafe": 0,
    }

    results = []
    for e in entries:
        vdate_str = e["verified_date"]
        age_days = None
        date_valid = False
        if vdate_str and re.fullmatch(r'\d{4}-\d{2}-\d{2}', vdate_str):
            try:
                vdate = datetime.date.fromisoformat(vdate_str)
                age_days = (today_date - vdate).days
                date_valid = True
            except ValueError:
                date_valid = False

        is_stale = False
        stale_reason = ""
        if e["declared_status"] == "stale":
            is_stale = True
            stale_reason = "条目已手工标记状态为 stale"
        elif not date_valid:
            is_stale = True
            stale_reason = "缺少或非法的验证日期"
        elif age_days > stale_days:
            is_stale = True
            stale_reason = f"已超过过期阈值（{age_days} > {stale_days} 天）"

        verify_cmd = e["verify_cmd"]
        expected = e["expected"]
        output_excerpt = ""

        if not run_checks:
            verify_state = "skipped_safe" if verify_cmd else "no_cmd"
            if is_stale:
                status = "STALE"
                reason = stale_reason
            else:
                status = "FRESH"
                if verify_cmd:
                    reason = "静态检查未过期（未启用 --run-checks，已跳过命令执行）"
                else:
                    reason = "静态检查未过期（无 verify_cmd）"
        else:
            if not verify_cmd:
                verify_state = "no_cmd"
                if is_stale:
                    status = "STALE"
                    reason = stale_reason
                else:
                    status = "FRESH"
                    reason = "核验通过（无 verify_cmd，未过期）"
            else:
                allowed, cmd_argv, audit_err = audit_and_parse_cmd(verify_cmd, repo_real)
                if not allowed:
                    status = "BLOCKED_UNSAFE"
                    verify_state = "blocked"
                    reason = f"安全拦截: {audit_err}"
                else:
                    run_state, excerpt, run_msg = run_whitelisted_cmd(cmd_argv, repo_real, timeout_sec)
                    output_excerpt = excerpt
                    if run_state == "timeout":
                        status = "DRIFT"
                        verify_state = "timeout"
                        reason = run_msg
                    elif run_state == "failed":
                        status = "DRIFT"
                        verify_state = "failed"
                        reason = run_msg
                    else:
                        full_out = run_msg
                        if expected and expected not in full_out:
                            status = "DRIFT"
                            verify_state = "failed"
                            reason = f"输出不包含期望子串: {expected}"
                        elif is_stale:
                            status = "STALE"
                            verify_state = "verified"
                            reason = f"命令核验通过，但{stale_reason}"
                        else:
                            status = "FRESH"
                            verify_state = "verified"
                            reason = "只读命令核验通过且未过期"

        if status == "FRESH":
            summary["fresh"] += 1
        elif status == "DRIFT":
            summary["drift"] += 1
        elif status == "STALE":
            summary["stale"] += 1
        elif status == "BLOCKED_UNSAFE":
            summary["blocked_unsafe"] += 1

        results.append({
            "id": e["id"],
            "title": e["title"],
            "keywords": e["keywords"],
            "declared_status": e["declared_status"],
            "verified_date": vdate_str,
            "age_days": age_days,
            "verify_cmd": verify_cmd,
            "expected": expected,
            "status": status,
            "verify_state": verify_state,
            "reason": reason,
            "output_excerpt": output_excerpt,
        })

    mode = "run-checks" if run_checks else "static"
    payload = {
        "schema_version": 1,
        "file": target_file,
        "mode": mode,
        "today": today_date.isoformat(),
        "stale_days": stale_days,
        "summary": summary,
        "entries": results,
    }

    if json_mode:
        sys.stdout.write(json.dumps(payload, ensure_ascii=False, indent=2) + "\n")
    else:
        lines_txt = [
            "=== Env Facts Check ===",
            f"File: {target_file}",
            f"Mode: {mode} | Today: {today_date.isoformat()} | Stale threshold: {stale_days}d",
            f"Summary: total={summary['total']} fresh={summary['fresh']} drift={summary['drift']} stale={summary['stale']} blocked_unsafe={summary['blocked_unsafe']}",
        ]
        for r in results:
            lines_txt.append(f"- {r['id']} [{r['status']}/{r['verify_state']}] {r['title']}: {r['reason']}")
        sys.stdout.write("\n".join(lines_txt) + "\n")

    if summary["drift"] > 0 or summary["blocked_unsafe"] > 0:
        sys.exit(1)
    elif summary["stale"] > 0:
        sys.exit(3)
    else:
        sys.exit(0)


if __name__ == "__main__":
    main()
PY
