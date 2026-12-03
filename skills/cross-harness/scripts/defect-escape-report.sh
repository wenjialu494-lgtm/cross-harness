#!/usr/bin/env bash
# defect-escape-report.sh — Cross-repo defect escape loop analyzer (bash + python3 stdlib)
set -euo pipefail

exec python3 - "$@" <<'PY'
import datetime
import json
import os
import re
import sys

EXCLUDE_DIRS = {
    ".git",
    "node_modules",
    "target",
    "dist",
    "build",
    ".venv",
    "venv",
    "__pycache__",
    "outputs",
    "test-results",
    ".gstack",
}

FOUND_STAGES = {"DEV", "REVIEW", "ACCEPTANCE", "UAT", "PROD"}
ESCAPED_FOUND_STAGES = {"REVIEW", "ACCEPTANCE", "UAT", "PROD"}
ESCAPE_STAGES = {"REQ", "DESIGN", "DEV", "TEST", "REVIEW", "ENV", "LEGACY"}
HOOK_PREFIXES = {"test", "gate", "env-fact", "skill", "none"}
PLACEHOLDERS = {"-", "—", "--", "todo", "tbd", "n/a", "na", "待定", "待补", "待填", "无"}

SECTION_KEYWORDS = (
    "记录规范",
    "当前状态",
    "状态说明",
    "汇总",
    "总览",
    "最终复核",
    "处置边界",
    "残余风险",
    "说明",
    "附录",
    "变更记录",
    "统计",
)

RE_SCHEMA_VERSION = re.compile(r'^\s*(?:>\s*)?bug_escape_schema_version\s*[:：]\s*([0-9]+)\s*$')
RE_HEADING = re.compile(r'^(#{1,3})\s+(.+?)\s*$')
RE_STANDARD_BUG = re.compile(r'^(BUG-[A-Za-z0-9_-]+)(?:\s+(.*))?$')
RE_LEGACY_NUM_PREFIX = re.compile(r'^\d+[\.、\s]')
RE_LEGACY_ID = re.compile(
    r'^((?:[A-Z][A-Z0-9]*-(?:R\d+|P[0-3]|BUG|ISSUE|DEF|FIX)-[A-Za-z0-9_-]+'
    r'|[A-Z][A-Z0-9]*-\d+(?:-[A-Za-z0-9_-]+)?|P[0-3]-\d+))(?:\s|$|[:：—–-])'
)
RE_BUG_DATE = re.compile(r'^BUG-(\d{4})(\d{2})(\d{2})-')
RE_REGISTER_LINE = re.compile(r'^\s*[-*]\s*(?:\*\*)?\s*登记\s*(?:\*\*)?\s*[:：](.*)$')
RE_ISO_DATE = re.compile(r'\b(\d{4}-\d{2}-\d{2})\b')

RE_FOUND_LINE = re.compile(
    r'^\s*[-*]\s*(?:\*\*)?\s*(?:发现阶段\s*[（(]\s*found_stage\s*[）)]|found_stage|发现阶段)\s*(?:\*\*)?\s*[:：](.*)$'
)
RE_ESCAPE_LINE = re.compile(
    r'^\s*[-*]\s*(?:\*\*)?\s*(?:逃逸环节\s*[（(]\s*escape_stage\s*[）)]|escape_stage|逃逸环节)\s*(?:\*\*)?\s*[:：](.*)$'
)
RE_HOOK_LINE = re.compile(
    r'^\s*[-*]\s*(?:\*\*)?\s*(?:防复发落点\s*[（(]\s*prevention_hook\s*[）)]|prevention_hook|防复发落点)\s*(?:\*\*)?\s*[:：](.*)$'
)


def print_help():
    sys.stdout.write(
        "Usage: defect-escape-report.sh [options] [repo_or_dir ...]\n\n"
        "Options:\n"
        "  --file <path>              Analyze a single Bug log file (cannot be combined with directories)\n"
        "  --json                     Output structured JSON (schema_version: 1)\n"
        "  --since <YYYY-MM-DD>       Only include bugs on or after date\n"
        "  --until <YYYY-MM-DD>       Only include bugs on or before date\n"
        "  --repeat-threshold <N>     Repeat escape alert threshold (positive integer, default 2)\n"
        "  --include-light            Also scan task_record.md for standard BUG-* entries\n"
        "  -h, --help                 Show this help message and exit 0\n"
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


def valid_date_or_none(y, m, d):
    try:
        return datetime.date(int(y), int(m), int(d))
    except ValueError:
        return None


def strip_comments_and_fences(text):
    """Line-by-line state machine removing HTML comments and fenced code blocks."""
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

        # Process HTML comments on this line (supports multi-line and inline comments)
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


def normalize_scalar(raw):
    val = raw.strip()
    if len(val) >= 2 and val[0] == "`" and val[-1] == "`":
        val = val[1:-1].strip()
    return val


def normalize_stage(raw):
    val = normalize_scalar(raw)
    val = re.sub(r'[（(].*?[）)]', '', val).strip().upper()
    return val


def is_placeholder(val):
    if not val:
        return True
    if val.lower() in PLACEHOLDERS:
        return True
    if re.fullmatch(r'<[^>]*>', val):
        return True
    return False


def validate_prevention_hook(raw):
    """
    Returns (status, cleaned_value, error_reason)
    status in {"ok", "missing_or_placeholder", "invalid_format"}
    """
    val = normalize_scalar(raw)
    if is_placeholder(val):
        return "missing_or_placeholder", val, "prevention_hook 缺失或为占位符"

    parts = [p.strip() for p in re.split(r'[;；]', val)]
    if not parts or any(not p for p in parts):
        return "invalid_format", val, f"prevention_hook 格式非法（含空分段）: {val}"

    for part in parts:
        if len(part) >= 2 and part[0] == "`" and part[-1] == "`":
            part = part[1:-1].strip()
        if is_placeholder(part):
            return "invalid_format", val, f"prevention_hook 包含占位符分段: {part}"
        m = re.match(r'^([A-Za-z-]+):(.*)$', part)
        if not m:
            return "invalid_format", val, f"prevention_hook 缺少合法前缀(<prefix>:<detail>): {part}"
        prefix = m.group(1).lower()
        detail = m.group(2).strip()
        if prefix not in HOOK_PREFIXES:
            return "invalid_format", val, f"prevention_hook 前缀非法({prefix}): {part}"
        if is_placeholder(detail):
            return "invalid_format", val, f"prevention_hook 明细为空或占位符: {part}"

    return "ok", val, ""


def is_structural_heading(title_text):
    if RE_LEGACY_NUM_PREFIX.match(title_text):
        return True
    for kw in SECTION_KEYWORDS:
        if kw in title_text:
            return True
    return False


def parse_file(filepath, allow_legacy_headings, since_date, until_date):
    with open(filepath, "rb") as fh:
        raw_bytes = fh.read()

    parse_warnings = []
    text = raw_bytes.decode("utf-8", errors="replace")
    if "\ufffd" in text:
        parse_warnings.append(f"{filepath}: 包含非 UTF-8 字节序列（已替换解码）")

    lines = strip_comments_and_fences(text)

    file_schema = None
    for line in lines:
        m_schema = RE_SCHEMA_VERSION.match(line)
        if m_schema:
            file_schema = int(m_schema.group(1))
            break

    raw_entries = []
    cur = None

    for line in lines:
        m_head = RE_HEADING.match(line)
        if m_head:
            if cur is not None:
                raw_entries.append(cur)
                cur = None
            hashes, title_text = m_head.group(1), m_head.group(2).strip()
            if len(hashes) in (2, 3):
                m_std = RE_STANDARD_BUG.match(title_text)
                if m_std:
                    cur = {
                        "bug_id": m_std.group(1),
                        "heading_style": "standard_bug",
                        "lines": [],
                    }
                elif allow_legacy_headings and not is_structural_heading(title_text):
                    m_leg = RE_LEGACY_ID.match(title_text)
                    if m_leg:
                        cur = {
                            "bug_id": m_leg.group(1),
                            "heading_style": "legacy_id",
                            "lines": [],
                        }
            continue

        if cur is not None:
            cur["lines"].append(line)

    if cur is not None:
        raw_entries.append(cur)

    parsed_entries = []
    for item in raw_entries:
        bug_id = item["bug_id"]
        entry_date = None
        m_bd = RE_BUG_DATE.match(bug_id)
        if m_bd:
            entry_date = valid_date_or_none(m_bd.group(1), m_bd.group(2), m_bd.group(3))

        has_found = False
        has_escape = False
        has_hook = False
        raw_found = ""
        raw_escape = ""
        raw_hook = ""

        for ln in item["lines"]:
            if entry_date is None:
                m_reg = RE_REGISTER_LINE.match(ln)
                if m_reg:
                    for cand in RE_ISO_DATE.findall(m_reg.group(1)):
                        try:
                            entry_date = datetime.date.fromisoformat(cand)
                            break
                        except ValueError:
                            continue

            m_f = RE_FOUND_LINE.match(ln)
            if m_f:
                has_found = True
                raw_found = m_f.group(1)
                continue

            m_e = RE_ESCAPE_LINE.match(ln)
            if m_e:
                has_escape = True
                raw_escape = m_e.group(1)
                continue

            m_h = RE_HOOK_LINE.match(ln)
            if m_h:
                has_hook = True
                raw_hook = m_h.group(1)
                continue

        if since_date is not None or until_date is not None:
            if entry_date is None:
                parse_warnings.append(f"{filepath} ({bug_id}): 无有效日期，已跳过时间窗口过滤")
                continue
            if since_date is not None and entry_date < since_date:
                continue
            if until_date is not None and entry_date > until_date:
                continue

        parsed_entries.append({
            "file": filepath,
            "bug_id": bug_id,
            "heading_style": item["heading_style"],
            "date": entry_date.isoformat() if entry_date else None,
            "has_found": has_found,
            "has_escape": has_escape,
            "has_hook": has_hook,
            "raw_found": raw_found,
            "raw_escape": raw_escape,
            "raw_hook": raw_hook,
        })

    return file_schema, parsed_entries, parse_warnings


def main():
    argv = sys.argv[1:]
    file_arg = None
    json_mode = False
    since_raw = None
    until_raw = None
    repeat_threshold = 2
    include_light = False
    roots_raw = []

    i = 0
    while i < len(argv):
        arg = argv[i]
        if arg in ("-h", "--help"):
            print_help()
            sys.exit(0)
        elif arg == "--file":
            if i + 1 >= len(argv) or not argv[i + 1]:
                die_usage("--file requires a file path")
            file_arg = argv[i + 1]
            i += 2
        elif arg == "--json":
            json_mode = True
            i += 1
        elif arg == "--since":
            if i + 1 >= len(argv):
                die_usage("--since requires YYYY-MM-DD")
            since_raw = argv[i + 1]
            i += 2
        elif arg == "--until":
            if i + 1 >= len(argv):
                die_usage("--until requires YYYY-MM-DD")
            until_raw = argv[i + 1]
            i += 2
        elif arg == "--repeat-threshold":
            if i + 1 >= len(argv):
                die_usage("--repeat-threshold requires a positive integer")
            try:
                repeat_threshold = int(argv[i + 1])
            except ValueError:
                die_usage(f"invalid --repeat-threshold: {argv[i + 1]}")
            if repeat_threshold < 1:
                die_usage("--repeat-threshold must be >= 1")
            i += 2
        elif arg == "--include-light":
            include_light = True
            i += 1
        elif arg.startswith("-"):
            die_usage(f"unknown option: {arg}")
        else:
            roots_raw.append(arg)
            i += 1

    since_date = parse_date_strict(since_raw, "--since") if since_raw is not None else None
    until_date = parse_date_strict(until_raw, "--until") if until_raw is not None else None
    if since_date is not None and until_date is not None and since_date > until_date:
        die_usage(f"--since ({since_raw}) must not be after --until ({until_raw})")

    if file_arg is not None and roots_raw:
        die_usage("--file cannot be combined with positional directory arguments")

    scanned_files_set = set()
    roots_resolved = []

    if file_arg is not None:
        if not os.path.exists(file_arg):
            die_usage(f"file does not exist: {file_arg}")
        if not os.path.isfile(file_arg):
            die_usage(f"--file path is not a regular file: {file_arg}")
        real_f = os.path.realpath(file_arg)
        scanned_files_set.add(real_f)
        roots_resolved.append(real_f)
    else:
        if not roots_raw:
            roots_raw = ["."]
        for r in roots_raw:
            if not os.path.exists(r):
                die_usage(f"path does not exist: {r}")
            if not os.path.isdir(r):
                die_usage(f"positional argument must be a directory: {r}")
            real_r = os.path.realpath(r)
            if real_r not in roots_resolved:
                roots_resolved.append(real_r)
            for dirpath, dirnames, filenames in os.walk(real_r, followlinks=False):
                dirnames[:] = sorted(d for d in dirnames if d not in EXCLUDE_DIRS)
                for fname in sorted(filenames):
                    if fname == "08-Bug修复记录.md" or (include_light and fname == "task_record.md"):
                        full_p = os.path.realpath(os.path.join(dirpath, fname))
                        if os.path.isfile(full_p):
                            scanned_files_set.add(full_p)

    scanned_files = sorted(scanned_files_set)

    parse_warnings = []
    file_schemas = {}
    all_raw_entries = []

    for fpath in scanned_files:
        allow_legacy = (file_arg is not None) or (os.path.basename(fpath) == "08-Bug修复记录.md")
        f_schema, f_entries, f_warnings = parse_file(fpath, allow_legacy, since_date, until_date)
        file_schemas[fpath] = f_schema
        all_raw_entries.extend(f_entries)
        parse_warnings.extend(f_warnings)

    by_found_stage = {}
    by_escape_stage = {}
    repeat_buckets = {}
    unclosed_hooks = []
    invalid_entries = []
    entries_out = []

    total_bugs = len(all_raw_entries)
    tagged_bugs = 0
    dev_exempt_bugs = 0
    legacy_untagged = 0

    for item in all_raw_entries:
        fpath = item["file"]
        bug_id = item["bug_id"]
        has_found = item["has_found"]
        has_escape = item["has_escape"]
        has_hook = item["has_hook"]
        issues = []

        if not has_found and not has_escape and not has_hook:
            legacy_untagged += 1
            entries_out.append({
                "file": fpath,
                "bug_id": bug_id,
                "heading_style": item["heading_style"],
                "date": item["date"],
                "found_stage": None,
                "escape_stage": None,
                "prevention_hook": None,
                "classification": "legacy_untagged",
                "issues": [],
            })
            continue

        tagged_bugs += 1
        found_norm = normalize_stage(item["raw_found"]) if has_found else ""
        escape_norm = normalize_stage(item["raw_escape"]) if has_escape else ""
        hook_norm = normalize_scalar(item["raw_hook"]) if has_hook else ""

        if not has_found:
            reason = "部分打标但缺失 found_stage"
            invalid_entries.append({
                "file": fpath,
                "bug_id": bug_id,
                "field": "found_stage",
                "value": "",
                "reason": reason,
            })
            issues.append(reason)
            if has_escape and escape_norm and escape_norm not in ESCAPE_STAGES:
                r2 = f"非法 escape_stage 枚举值: {escape_norm}"
                invalid_entries.append({"file": fpath, "bug_id": bug_id, "field": "escape_stage", "value": escape_norm, "reason": r2})
                issues.append(r2)
            if has_hook:
                h_status, _, h_err = validate_prevention_hook(item["raw_hook"])
                if h_status == "invalid_format":
                    invalid_entries.append({"file": fpath, "bug_id": bug_id, "field": "prevention_hook", "value": hook_norm, "reason": h_err})
                    issues.append(h_err)
            entries_out.append({
                "file": fpath,
                "bug_id": bug_id,
                "heading_style": item["heading_style"],
                "date": item["date"],
                "found_stage": None,
                "escape_stage": escape_norm or None,
                "prevention_hook": hook_norm or None,
                "classification": "invalid",
                "issues": issues,
            })
            continue

        if found_norm == "":
            reason = "found_stage 不能为空"
            invalid_entries.append({
                "file": fpath,
                "bug_id": bug_id,
                "field": "found_stage",
                "value": "",
                "reason": reason,
            })
            issues.append(reason)
            if has_escape and escape_norm and escape_norm not in ESCAPE_STAGES:
                r2 = f"非法 escape_stage 枚举值: {escape_norm}"
                invalid_entries.append({"file": fpath, "bug_id": bug_id, "field": "escape_stage", "value": escape_norm, "reason": r2})
                issues.append(r2)
            if has_hook:
                h_status, _, h_err = validate_prevention_hook(item["raw_hook"])
                if h_status == "invalid_format":
                    invalid_entries.append({"file": fpath, "bug_id": bug_id, "field": "prevention_hook", "value": hook_norm, "reason": h_err})
                    issues.append(h_err)
            entries_out.append({
                "file": fpath,
                "bug_id": bug_id,
                "heading_style": item["heading_style"],
                "date": item["date"],
                "found_stage": "",
                "escape_stage": escape_norm or None,
                "prevention_hook": hook_norm or None,
                "classification": "invalid",
                "issues": issues,
            })
            continue

        if found_norm not in FOUND_STAGES:
            reason = f"非法 found_stage 枚举值: {found_norm}"
            invalid_entries.append({
                "file": fpath,
                "bug_id": bug_id,
                "field": "found_stage",
                "value": found_norm,
                "reason": reason,
            })
            issues.append(reason)
            if has_escape and escape_norm and escape_norm not in ESCAPE_STAGES:
                r2 = f"非法 escape_stage 枚举值: {escape_norm}"
                invalid_entries.append({"file": fpath, "bug_id": bug_id, "field": "escape_stage", "value": escape_norm, "reason": r2})
                issues.append(r2)
            if has_hook:
                h_status, _, h_err = validate_prevention_hook(item["raw_hook"])
                if h_status == "invalid_format":
                    invalid_entries.append({"file": fpath, "bug_id": bug_id, "field": "prevention_hook", "value": hook_norm, "reason": h_err})
                    issues.append(h_err)
            entries_out.append({
                "file": fpath,
                "bug_id": bug_id,
                "heading_style": item["heading_style"],
                "date": item["date"],
                "found_stage": found_norm,
                "escape_stage": escape_norm or None,
                "prevention_hook": hook_norm or None,
                "classification": "invalid",
                "issues": issues,
            })
            continue

        by_found_stage[found_norm] = by_found_stage.get(found_norm, 0) + 1

        if found_norm == "DEV":
            dev_invalid = False
            if has_escape and escape_norm != "":
                if escape_norm not in ESCAPE_STAGES:
                    r_e = f"DEV 手填了非法 escape_stage 枚举值: {escape_norm}"
                    invalid_entries.append({"file": fpath, "bug_id": bug_id, "field": "escape_stage", "value": escape_norm, "reason": r_e})
                    issues.append(r_e)
                    dev_invalid = True
                else:
                    by_escape_stage[escape_norm] = by_escape_stage.get(escape_norm, 0) + 1
            if has_hook and hook_norm != "":
                h_status, _, h_err = validate_prevention_hook(item["raw_hook"])
                if h_status == "invalid_format":
                    invalid_entries.append({"file": fpath, "bug_id": bug_id, "field": "prevention_hook", "value": hook_norm, "reason": h_err})
                    issues.append(h_err)
                    dev_invalid = True
            if dev_invalid:
                classification = "invalid"
            else:
                classification = "dev_exempt"
                dev_exempt_bugs += 1
            entries_out.append({
                "file": fpath,
                "bug_id": bug_id,
                "heading_style": item["heading_style"],
                "date": item["date"],
                "found_stage": found_norm,
                "escape_stage": escape_norm or None,
                "prevention_hook": hook_norm or None,
                "classification": classification,
                "issues": issues,
            })
            continue

        # Escaped defect: found_norm in {REVIEW, ACCEPTANCE, UAT, PROD}
        escape_ok = True
        if not has_escape or escape_norm == "":
            r_e = "逃逸缺陷缺失 escape_stage"
            invalid_entries.append({"file": fpath, "bug_id": bug_id, "field": "escape_stage", "value": "", "reason": r_e})
            issues.append(r_e)
            escape_ok = False
        elif escape_norm not in ESCAPE_STAGES:
            r_e = f"非法 escape_stage 枚举值: {escape_norm}"
            invalid_entries.append({"file": fpath, "bug_id": bug_id, "field": "escape_stage", "value": escape_norm, "reason": r_e})
            issues.append(r_e)
            escape_ok = False
        else:
            by_escape_stage[escape_norm] = by_escape_stage.get(escape_norm, 0) + 1
            if escape_norm != "LEGACY":
                repeat_buckets.setdefault(escape_norm, []).append(bug_id)

        hook_ok = True
        if not has_hook:
            h_status, h_val, h_err = "missing_or_placeholder", "", "prevention_hook 缺失或为占位符"
        else:
            h_status, h_val, h_err = validate_prevention_hook(item["raw_hook"])

        if h_status == "missing_or_placeholder":
            hook_ok = False
            unclosed_hooks.append({
                "file": fpath,
                "bug_id": bug_id,
                "found_stage": found_norm,
                "escape_stage": escape_norm or None,
                "prevention_hook": h_val,
                "reason": h_err,
            })
            issues.append(h_err)
        elif h_status == "invalid_format":
            hook_ok = False
            unclosed_hooks.append({
                "file": fpath,
                "bug_id": bug_id,
                "found_stage": found_norm,
                "escape_stage": escape_norm or None,
                "prevention_hook": h_val,
                "reason": h_err,
            })
            invalid_entries.append({
                "file": fpath,
                "bug_id": bug_id,
                "field": "prevention_hook",
                "value": h_val,
                "reason": h_err,
            })
            issues.append(h_err)

        classification = "escaped_closed" if (escape_ok and hook_ok) else "escaped_unclosed"
        entries_out.append({
            "file": fpath,
            "bug_id": bug_id,
            "heading_style": item["heading_style"],
            "date": item["date"],
            "found_stage": found_norm,
            "escape_stage": escape_norm or None,
            "prevention_hook": hook_norm or None,
            "classification": classification,
            "issues": issues,
        })

    repeat_alerts = []
    for esc_stage in sorted(repeat_buckets.keys()):
        ids = repeat_buckets[esc_stage]
        if len(ids) >= repeat_threshold:
            repeat_alerts.append({
                "escape_stage": esc_stage,
                "count": len(ids),
                "threshold": repeat_threshold,
                "bug_ids": ids,
                "recommendation": f"同类逃逸已达阈值(>={repeat_threshold})，优先固化 gate/test，必要时修订对应 skill 规则",
            })

    if file_arg is not None or len(scanned_files) == 1:
        top_schema = file_schemas[scanned_files[0]] if scanned_files else None
    else:
        top_schema = None

    payload = {
        "schema_version": 1,
        "roots": roots_resolved,
        "filters": {
            "since": since_raw,
            "until": until_raw,
            "repeat_threshold": repeat_threshold,
            "include_light": include_light,
        },
        "bug_escape_schema_version": top_schema,
        "file_schemas": file_schemas,
        "scanned_files": scanned_files,
        "total_bugs": total_bugs,
        "tagged_bugs": tagged_bugs,
        "dev_exempt_bugs": dev_exempt_bugs,
        "legacy_untagged": legacy_untagged,
        "by_found_stage": dict(sorted(by_found_stage.items())),
        "by_escape_stage": dict(sorted(by_escape_stage.items())),
        "repeat_alerts": repeat_alerts,
        "unclosed_hooks": unclosed_hooks,
        "invalid_entries": invalid_entries,
        "entries": entries_out,
        "parse_warnings": parse_warnings,
    }

    if json_mode:
        sys.stdout.write(json.dumps(payload, ensure_ascii=False, indent=2) + "\n")
    else:
        lines_txt = [
            "=== Defect Escape Report ===",
            f"Scanned files: {len(scanned_files)}",
            f"Total bugs: {total_bugs} (tagged: {tagged_bugs}, dev_exempt: {dev_exempt_bugs}, legacy_untagged: {legacy_untagged})",
            f"By found_stage: {json.dumps(payload['by_found_stage'], ensure_ascii=False)}",
            f"By escape_stage: {json.dumps(payload['by_escape_stage'], ensure_ascii=False)}",
        ]
        if repeat_alerts:
            lines_txt.append(f"Repeat alerts ({len(repeat_alerts)}):")
            for al in repeat_alerts:
                lines_txt.append(f"  - {al['escape_stage']}: {al['count']} ({', '.join(al['bug_ids'])})")
        else:
            lines_txt.append("Repeat alerts: 0")

        if unclosed_hooks:
            lines_txt.append(f"Unclosed hooks ({len(unclosed_hooks)}):")
            for u in unclosed_hooks:
                lines_txt.append(f"  - {u['bug_id']} [{u['found_stage']}]: {u['reason']}")
        else:
            lines_txt.append("Unclosed hooks: 0")

        if invalid_entries:
            lines_txt.append(f"Invalid entries ({len(invalid_entries)}):")
            for inv in invalid_entries:
                lines_txt.append(f"  - {inv['bug_id']} ({inv['field']}): {inv['reason']}")
        else:
            lines_txt.append("Invalid entries: 0")

        if parse_warnings:
            lines_txt.append(f"Parse warnings ({len(parse_warnings)}):")
            for w in parse_warnings:
                lines_txt.append(f"  - {w}")

        sys.stdout.write("\n".join(lines_txt) + "\n")


if __name__ == "__main__":
    main()
PY
