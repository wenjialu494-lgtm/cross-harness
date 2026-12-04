#!/usr/bin/env bash
# render-metrics.sh — Zero-dependency offline log renderer and cross-model metrics engine.
# Subcommands:
#   render-log  --task-dir <dir> [--record-file <path>] [--dry-run] [--stdout] [-h|--help]
#   metrics     [--json] [--since <YYYY-MM-DD>] [--until <YYYY-MM-DD>] [--group-by <...>] [path ...]
set -euo pipefail

exec python3 - "$@" <<'PY'
import datetime
import json
import os
import re
import statistics
import sys
import tempfile

START_MARKER = "<!-- cross-harness:auto-events:start -->"
END_MARKER = "<!-- cross-harness:auto-events:end -->"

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

VALID_GROUP_BY = {
    "role-provider-model",
    "provider-model",
    "role",
    "provider",
}


def print_help():
    sys.stdout.write(
        "Usage:\n"
        "  render-metrics.sh render-log --task-dir <dir> [--record-file <path>] [--dry-run] [--stdout] [-h|--help]\n"
        "  render-metrics.sh metrics [--json] [--since <YYYY-MM-DD>] [--until <YYYY-MM-DD>] [--group-by <role-provider-model|provider-model|role|provider>] [path ...]\n"
    )


def die(code, msg):
    sys.stderr.write(f"ERROR: {msg}\n")
    sys.exit(code)


def check_no_nul(val, ctx="argument"):
    if isinstance(val, str) and "\x00" in val:
        die(2, f"NUL byte detected in {ctx}")


def parse_ts_utc(raw):
    if not isinstance(raw, str) or not raw.strip():
        return None
    s = raw.strip()
    norm = s[:-1] + "+00:00" if s.endswith("Z") else s
    try:
        dt = datetime.datetime.fromisoformat(norm)
    except ValueError:
        return None
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=datetime.timezone.utc)
    return dt.astimezone(datetime.timezone.utc)


def parse_date_strict(raw, flag_name):
    if not re.fullmatch(r"\d{4}-\d{2}-\d{2}", raw):
        die(2, f"invalid date for {flag_name}: {raw} (expected YYYY-MM-DD)")
    try:
        return datetime.date.fromisoformat(raw)
    except ValueError:
        die(2, f"invalid calendar date for {flag_name}: {raw}")


def read_events_file(ev_path):
    events = []
    malformed = 0
    if not os.path.isfile(ev_path):
        return events, malformed
    with open(ev_path, "r", encoding="utf-8", errors="replace") as fh:
        for idx, raw_line in enumerate(fh):
            line = raw_line.strip()
            if not line:
                continue
            try:
                obj = json.loads(line)
            except Exception:
                malformed += 1
                continue
            if not isinstance(obj, dict) or not isinstance(obj.get("event"), str) or not obj.get("event").strip():
                malformed += 1
                continue
            events.append((idx, obj))
    return events, malformed


def md_cell(val):
    if val is None or val == "":
        return "-"
    s = str(val)
    s = s.replace("\r\n", " ").replace("\r", " ").replace("\n", " ")
    s = s.replace("|", "\\|")
    return s


def render_auto_block(events, malformed_lines):
    if not events:
        lines = ["> 暂无自动采集事件（events.jsonl 不存在或无有效事件）。"]
        if malformed_lines > 0:
            lines.append("")
            lines.append(f"> 注：events.jsonl 中已跳过 {malformed_lines} 行格式异常记录。")
        return "\n".join(lines)

    epoch_min = datetime.datetime.min.replace(tzinfo=datetime.timezone.utc)
    sorted_events = [
        ev for _, ev in sorted(
            events,
            key=lambda pair: (parse_ts_utc(pair[1].get("ts")) or epoch_min, pair[0]),
        )
    ]

    # Lookup maps for worker_finished enrichment
    by_dispatch = {}
    by_orca_task = {}
    by_terminal = {}
    for ev in sorted_events:
        etype = ev.get("event")
        if etype == "worker_created":
            th = ev.get("terminal_handle")
            if th:
                by_terminal[th] = ev
        elif etype == "task_dispatched":
            did = ev.get("dispatch_id")
            otid = ev.get("orca_task_id")
            if did:
                by_dispatch[did] = ev
            if otid:
                by_orca_task[otid] = ev

    out = []

    # Section 1: RESOLUTION & exceptions
    out.append("### Worker RESOLUTION 与模型异常决策")
    out.append("")
    wc_events = [e for e in sorted_events if e.get("event") == "worker_created"]
    if not wc_events:
        out.append("- （暂无 worker_created 事件）")
    else:
        for ev in wc_events:
            ts = ev.get("ts") or "-"
            prov = ev.get("provider") or "-"
            role = ev.get("role") or "-"
            model = ev.get("model") or "-"
            effort = ev.get("effort") or "-"
            family = ev.get("family") or "-"
            res = ev.get("resolution") if isinstance(ev.get("resolution"), dict) else {}
            m_src = res.get("model_source") or "-"
            e_src = res.get("effort_source") or "-"
            p_src = res.get("provider_source") or "-"
            out.append(
                f"- {ts} | RESOLUTION role={prov}:{role} model={model} effort={effort} "
                f"source={m_src} effort-source={e_src} provider-source={p_src} family={family}"
            )
            if ev.get("downgrade") is True:
                out.append(
                    f"- {ts} | DOWNGRADE role={prov}:{role} reason={ev.get('downgrade_reason') or '-'}"
                )
            if ev.get("escalation") is True:
                out.append(
                    f"- {ts} | ESCALATION role={prov}:{role} reason={ev.get('escalation_reason') or '-'}"
                )
            if ev.get("same_family") is True:
                out.append(
                    f"- {ts} | SAME-FAMILY role={prov}:{role} family={family} reason={ev.get('same_family_reason') or '-'}"
                )

    out.append("")

    # Section 2: Worker execution table
    out.append("### Worker 执行流水")
    out.append("")
    out.append("| 时间 | 阶段 | 角色 | Provider | 模型 | 结果 | 耗时(s) | SHA |")
    out.append("|---|---|---|---|---|---|---|---|")
    wf_events = [e for e in sorted_events if e.get("event") == "worker_finished"]
    if not wf_events:
        out.append("| - | - | - | - | - | 暂无执行事件 | - | - |")
    else:
        for ev in wf_events:
            disp = by_dispatch.get(ev.get("dispatch_id")) or by_orca_task.get(ev.get("orca_task_id")) or {}
            th = ev.get("terminal_handle") or disp.get("terminal_handle")
            wc = by_terminal.get(th) or {}
            ts = md_cell(ev.get("ts"))
            stage = md_cell(ev.get("stage") or disp.get("stage") or wc.get("stage"))
            role = md_cell(ev.get("role") or disp.get("role") or wc.get("role"))
            prov = md_cell(ev.get("provider") or disp.get("provider") or wc.get("provider"))
            model = md_cell(ev.get("model") or disp.get("model") or wc.get("model"))
            outcome = md_cell(ev.get("outcome"))
            dur = ev.get("duration_s")
            dur_str = f"{float(dur):.3f}" if isinstance(dur, (int, float)) and not isinstance(dur, bool) else md_cell(dur)
            sha = md_cell(ev.get("sha"))
            out.append(f"| {ts} | {stage} | {role} | {prov} | {model} | {outcome} | {dur_str} | {sha} |")

    out.append("")

    # Section 3: Latest gate_checked
    out.append("### 最新门禁校验（validate-gates）")
    out.append("")
    gc_events = [e for e in sorted_events if e.get("event") == "gate_checked"]
    if not gc_events:
        out.append("- （暂无 gate_checked 事件）")
    else:
        lg = gc_events[-1]
        overall = str(lg.get("overall") or "-").upper()
        ts = lg.get("ts") or "-"
        has_warn = lg.get("has_warn")
        strict_esc = lg.get("strict_escape")
        sha = lg.get("sha") or "-"
        out.append(
            f"- 结论：**{overall}**（ts=`{ts}`, has_warn=`{str(bool(has_warn)).lower()}`, "
            f"strict_escape=`{str(bool(strict_esc)).lower()}`, sha=`{sha}`）"
        )
        gates = lg.get("gates") if isinstance(lg.get("gates"), dict) else {}
        if gates:
            items = [f"{g}={gates[g]}" for g in ("G1", "G2", "G4", "G5", "G6", "G7", "G8", "G9") if g in gates]
            if items:
                out.append(f"- 门禁明细：{', '.join(items)}")
        warns = lg.get("warns") if isinstance(lg.get("warns"), list) else []
        fails = lg.get("fails") if isinstance(lg.get("fails"), list) else []
        if warns:
            out.append(f"- 告警项：{', '.join(str(w) for w in warns)}")
        if fails:
            out.append(f"- 阻断项：{', '.join(str(f) for f in fails)}")

    if malformed_lines > 0:
        out.append("")
        out.append(f"> 注：events.jsonl 中已跳过 {malformed_lines} 行格式异常记录。")

    return "\n".join(out)


def cmd_render_log(argv):
    task_dir = ""
    record_file = ""
    dry_run = False
    to_stdout = False

    i = 0
    while i < len(argv):
        arg = argv[i]
        check_no_nul(arg)
        if arg in ("-h", "--help"):
            print_help()
            sys.exit(0)
        elif arg == "--task-dir":
            if i + 1 >= len(argv):
                die(2, "missing value for --task-dir")
            task_dir = argv[i + 1]
            check_no_nul(task_dir, "--task-dir")
            i += 2
        elif arg == "--record-file":
            if i + 1 >= len(argv):
                die(2, "missing value for --record-file")
            record_file = argv[i + 1]
            check_no_nul(record_file, "--record-file")
            i += 2
        elif arg == "--dry-run":
            dry_run = True
            i += 1
        elif arg == "--stdout":
            to_stdout = True
            i += 1
        else:
            die(2, f"unknown argument for render-log: {arg}")

    if not task_dir or not os.path.isdir(task_dir):
        die(2, f"--task-dir must be an existing directory: {task_dir!r}")

    task_dir_real = os.path.realpath(task_dir)
    target_path = record_file if record_file else os.path.join(task_dir_real, "06-过程记录.md")
    parent_dir = os.path.dirname(os.path.abspath(target_path))
    if not os.path.isdir(parent_dir):
        die(2, f"parent directory for --record-file does not exist: {parent_dir}")

    ev_path = os.path.join(task_dir_real, "evidence", "events.jsonl")
    if os.path.islink(ev_path):
        die(2, f"events.jsonl must not be a symlink: {ev_path}")
    events, malformed = read_events_file(ev_path)
    block_inner = render_auto_block(events, malformed)
    wrapped_block = f"{START_MARKER}\n{block_inner}\n{END_MARKER}"

    if os.path.exists(target_path):
        if os.path.isdir(target_path):
            die(2, f"target record file is a directory: {target_path}")
        with open(target_path, "r", encoding="utf-8", errors="replace") as fh:
            existing = fh.read()

        start_matches = [m.start() for m in re.finditer(re.escape(START_MARKER), existing)]
        end_matches = [m.start() for m in re.finditer(re.escape(END_MARKER), existing)]

        if len(start_matches) == 0 and len(end_matches) == 0:
            base = existing.rstrip("\n")
            if base:
                new_content = f"{base}\n\n## 自动过程事件记录（Auto Events）\n\n{wrapped_block}\n"
            else:
                new_content = f"## 自动过程事件记录（Auto Events）\n\n{wrapped_block}\n"
        elif len(start_matches) == 1 and len(end_matches) == 1 and start_matches[0] < end_matches[0]:
            s_idx = start_matches[0]
            e_idx = end_matches[0]
            prefix = existing[:s_idx]
            suffix = existing[e_idx + len(END_MARKER):]
            new_content = f"{prefix}{wrapped_block}{suffix}"
        else:
            die(2, f"corrupted auto-events markers in {target_path} (start={len(start_matches)}, end={len(end_matches)})")
    else:
        new_content = f"# 06-过程记录\n\n## 自动过程事件记录（Auto Events）\n\n{wrapped_block}\n"

    if to_stdout or dry_run:
        sys.stdout.write(new_content)
        sys.exit(0)

    fd, tmp_path = tempfile.mkstemp(prefix=".render.", dir=parent_dir)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            fh.write(new_content)
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(tmp_path, target_path)
    except Exception as exc:
        if os.path.exists(tmp_path):
            os.unlink(tmp_path)
        die(1, f"failed to write {target_path}: {exc}")


def scan_events_files(roots):
    found = {}
    for root in roots:
        root_real = os.path.realpath(root)
        if os.path.isfile(root_real):
            if os.path.basename(root_real) == "events.jsonl" and os.path.basename(os.path.dirname(root_real)) == "evidence":
                found[root_real] = True
            continue
        if not os.path.isdir(root_real):
            continue

        # Direct explicit path check (allows explicit outputs/<task> positional root)
        direct_ev = os.path.join(root_real, "evidence", "events.jsonl")
        if os.path.isfile(direct_ev):
            found[os.path.realpath(direct_ev)] = True

        for dirpath, dirnames, filenames in os.walk(root_real, followlinks=False):
            dirnames[:] = sorted(d for d in dirnames if d not in EXCLUDE_DIRS)
            if os.path.basename(dirpath) == "evidence" and "events.jsonl" in filenames:
                cand = os.path.join(dirpath, "events.jsonl")
                if os.path.isfile(cand):
                    found[os.path.realpath(cand)] = True
    return sorted(found.keys())


def cmd_metrics(argv):
    as_json = False
    since_raw = None
    until_raw = None
    since_date = None
    until_date = None
    group_by = "role-provider-model"
    paths = []

    i = 0
    while i < len(argv):
        arg = argv[i]
        check_no_nul(arg)
        if arg in ("-h", "--help"):
            print_help()
            sys.exit(0)
        elif arg == "--json":
            as_json = True
            i += 1
        elif arg == "--since":
            if i + 1 >= len(argv):
                die(2, "missing value for --since")
            since_raw = argv[i + 1]
            check_no_nul(since_raw, "--since")
            since_date = parse_date_strict(since_raw, "--since")
            i += 2
        elif arg == "--until":
            if i + 1 >= len(argv):
                die(2, "missing value for --until")
            until_raw = argv[i + 1]
            check_no_nul(until_raw, "--until")
            until_date = parse_date_strict(until_raw, "--until")
            i += 2
        elif arg == "--group-by":
            if i + 1 >= len(argv):
                die(2, "missing value for --group-by")
            group_by = argv[i + 1]
            check_no_nul(group_by, "--group-by")
            if group_by not in VALID_GROUP_BY:
                die(2, f"invalid --group-by: {group_by!r}")
            i += 2
        elif arg.startswith("-"):
            die(2, f"unknown option for metrics: {arg}")
        else:
            paths.append(arg)
            i += 1

    if since_date and until_date and since_date > until_date:
        die(2, f"--since ({since_raw}) must be <= --until ({until_raw})")

    if not paths:
        paths = ["."]

    for p in paths:
        if not os.path.exists(p):
            die(2, f"path does not exist: {p}")

    abs_roots = [os.path.realpath(p) for p in paths]
    scanned_files = scan_events_files(paths)
    has_window = (since_date is not None) or (until_date is not None)

    total_events = 0
    malformed_lines = 0
    tasks_with_events = 0

    review_samples = []
    gate_checks_total = 0
    gate_checks_passed = 0

    groups = {}

    def group_key_for(role, provider, model):
        r = role or "unknown"
        p = provider or "unknown"
        m = model or "unknown"
        if group_by == "role-provider-model":
            return (r, p, m)
        if group_by == "provider-model":
            return (p, m)
        if group_by == "role":
            return (r,)
        return (p,)

    def ensure_group(gk):
        if gk not in groups:
            groups[gk] = {
                "executions": 0,
                "succeeded": 0,
                "failed": 0,
                "timeout": 0,
                "hard_error": 0,
                "escalated": 0,
                "question": 0,
                "startup_failed": 0,
                "nudges_exhausted": 0,
                "durations": [],
                "downgrade_count": 0,
                "escalation_count": 0,
                "same_family_count": 0,
            }
        return groups[gk]

    epoch_min = datetime.datetime.min.replace(tzinfo=datetime.timezone.utc)

    for ev_file in scanned_files:
        raw_events, mal = read_events_file(ev_file)
        malformed_lines += mal

        # Time window filter
        win_events = []
        for idx, ev in raw_events:
            if has_window:
                dt = parse_ts_utc(ev.get("ts"))
                if dt is None:
                    continue
                ev_date = dt.date()
                if since_date and ev_date < since_date:
                    continue
                if until_date and ev_date > until_date:
                    continue
            win_events.append((idx, ev))

        if win_events:
            tasks_with_events += 1
        total_events += len(win_events)

        # Build enrichment maps across raw_events (for terminal -> profile/role/provider/model)
        term_profile = {}
        term_meta = {}
        disp_meta = {}
        for _, ev in raw_events:
            et = ev.get("event")
            if et == "worker_created":
                th = ev.get("terminal_handle")
                if th:
                    term_profile[th] = ev.get("profile")
                    term_meta[th] = ev
            elif et == "task_dispatched":
                did = ev.get("dispatch_id")
                if did:
                    disp_meta[did] = ev

        for _, ev in win_events:
            et = ev.get("event")
            if et == "worker_created":
                gk = group_key_for(ev.get("role"), ev.get("provider"), ev.get("model"))
                g = ensure_group(gk)
                if ev.get("downgrade") is True:
                    g["downgrade_count"] += 1
                if ev.get("escalation") is True:
                    g["escalation_count"] += 1
                if ev.get("same_family") is True:
                    g["same_family_count"] += 1
            elif et == "worker_finished":
                d_ref = disp_meta.get(ev.get("dispatch_id")) or {}
                th = ev.get("terminal_handle") or d_ref.get("terminal_handle")
                wc_ref = term_meta.get(th) or {}
                role = ev.get("role") or d_ref.get("role") or wc_ref.get("role")
                provider = ev.get("provider") or d_ref.get("provider") or wc_ref.get("provider")
                model = ev.get("model") or d_ref.get("model") or wc_ref.get("model")
                gk = group_key_for(role, provider, model)
                g = ensure_group(gk)
                g["executions"] += 1
                outcome = str(ev.get("outcome") or "").strip().lower()
                if outcome in (
                    "succeeded",
                    "failed",
                    "timeout",
                    "hard_error",
                    "escalated",
                    "question",
                    "startup_failed",
                    "nudges_exhausted",
                ):
                    g[outcome] += 1
                dur = ev.get("duration_s")
                if isinstance(dur, (int, float)) and not isinstance(dur, bool):
                    g["durations"].append(float(dur))
            elif et == "gate_checked":
                gate_checks_total += 1
                if str(ev.get("overall") or "").strip().lower() == "pass":
                    gate_checks_passed += 1

        # Evaluate First-Pass Yield samples for this task_dir
        if has_window and not win_events:
            continue

        evidence_dir = os.path.dirname(ev_file)
        gates_path = os.path.join(evidence_dir, "gates.json")
        gates_data = None
        if os.path.isfile(gates_path):
            try:
                loaded = json.load(open(gates_path, encoding="utf-8"))
                if isinstance(loaded, dict):
                    gates_data = loaded
            except Exception:
                gates_data = None

        win_wf_sorted = [
            ev for _, ev in sorted(
                ((idx, ev) for idx, ev in win_events if ev.get("event") == "worker_finished"),
                key=lambda pair: (parse_ts_utc(pair[1].get("ts")) or epoch_min, pair[0]),
            )
        ]

        for kind, target_role in (("design_review", "design-reviewer"), ("code_review", "reviewer")):
            g_entry = gates_data.get(kind) if isinstance(gates_data, dict) else None
            if isinstance(g_entry, dict):
                st = str(g_entry.get("status") or "").strip().lower()
                if st == "skipped":
                    # Explicitly skipped: never constitutes a sample and never falls back to events.jsonl
                    continue
                rounds = g_entry.get("rounds")
                if st in ("pass", "fail") and isinstance(rounds, int) and not isinstance(rounds, bool) and rounds >= 1:
                    review_samples.append({
                        "rounds": rounds,
                        "first_pass": (st == "pass" and rounds == 1),
                    })
                    continue

            # Fallback to worker_finished events (excluding profile == "records")
            matched = []
            for ev in win_wf_sorted:
                d_ref = disp_meta.get(ev.get("dispatch_id")) or {}
                th = ev.get("terminal_handle") or d_ref.get("terminal_handle")
                wc_ref = term_meta.get(th) or {}
                role = ev.get("role") or d_ref.get("role") or wc_ref.get("role")
                if role != target_role:
                    continue
                prof = ev.get("profile") or term_profile.get(th) or wc_ref.get("profile")
                if str(prof or "").strip().lower() == "records":
                    continue
                matched.append(ev)

            if matched:
                review_samples.append({
                    "rounds": len(matched),
                    "first_pass": (len(matched) == 1 and str(matched[0].get("outcome") or "").strip().lower() == "succeeded"),
                })

    review_sample_count = len(review_samples)
    first_pass_count = sum(1 for s in review_samples if s["first_pass"])
    first_pass_yield = round(first_pass_count / review_sample_count, 4) if review_sample_count > 0 else None
    avg_review_rounds = (
        round(sum(s["rounds"] for s in review_samples) / review_sample_count, 2)
        if review_sample_count > 0
        else None
    )
    gate_pass_rate = round(gate_checks_passed / gate_checks_total, 4) if gate_checks_total > 0 else None

    by_group = []
    for gk in sorted(groups.keys()):
        g = groups[gk]
        entry = {}
        if group_by == "role-provider-model":
            entry["role"], entry["provider"], entry["model"] = gk
        elif group_by == "provider-model":
            entry["provider"], entry["model"] = gk
        elif group_by == "role":
            entry["role"] = gk[0]
        else:
            entry["provider"] = gk[0]

        ex = g["executions"]
        durs = g["durations"]
        entry.update({
            "executions": ex,
            "succeeded": g["succeeded"],
            "failed": g["failed"],
            "timeout": g["timeout"],
            "hard_error": g["hard_error"],
            "escalated": g["escalated"],
            "question": g["question"],
            "startup_failed": g["startup_failed"],
            "nudges_exhausted": g["nudges_exhausted"],
            "success_rate": round(g["succeeded"] / ex, 4) if ex > 0 else None,
            "avg_duration_s": round(sum(durs) / len(durs), 2) if durs else None,
            "p50_duration_s": round(statistics.median(durs), 2) if durs else None,
            "downgrade_count": g["downgrade_count"],
            "escalation_count": g["escalation_count"],
            "same_family_count": g["same_family_count"],
        })
        by_group.append(entry)

    report = {
        "schema_version": 1,
        "filters": {
            "roots": abs_roots,
            "since": since_raw,
            "until": until_raw,
            "group_by": group_by,
        },
        "summary": {
            "files_scanned": len(scanned_files),
            "tasks_with_events": tasks_with_events,
            "total_events": total_events,
            "malformed_lines": malformed_lines,
            "review_sample_count": review_sample_count,
            "first_pass_count": first_pass_count,
            "first_pass_yield": first_pass_yield,
            "avg_review_rounds": avg_review_rounds,
            "gate_checks_total": gate_checks_total,
            "gate_checks_passed": gate_checks_passed,
            "gate_pass_rate": gate_pass_rate,
        },
        "by_group": by_group,
        "scanned_files": scanned_files,
    }

    if as_json:
        sys.stdout.write(json.dumps(report, ensure_ascii=False, indent=2) + "\n")
    else:
        s = report["summary"]
        lines = [
            f"Metrics Summary (group_by={group_by})",
            f"- files_scanned: {s['files_scanned']}, tasks_with_events: {s['tasks_with_events']}, total_events: {s['total_events']}, malformed_lines: {s['malformed_lines']}",
            f"- review_sample_count: {s['review_sample_count']}, first_pass_count: {s['first_pass_count']}, first_pass_yield: {s['first_pass_yield']}, avg_review_rounds: {s['avg_review_rounds']}",
            f"- gate_checks_total: {s['gate_checks_total']}, gate_checks_passed: {s['gate_checks_passed']}, gate_pass_rate: {s['gate_pass_rate']}",
        ]
        if by_group:
            lines.append("")
            lines.append("By Group:")
            for row in by_group:
                key_desc = "/".join(
                    str(row[k]) for k in ("role", "provider", "model") if k in row
                )
                lines.append(
                    f"- {key_desc}: exec={row['executions']}, ok={row['succeeded']}, fail={row['failed']}, "
                    f"timeout={row['timeout']}, hard_err={row['hard_error']}, rate={row['success_rate']}, "
                    f"avg_s={row['avg_duration_s']}, p50_s={row['p50_duration_s']}, "
                    f"dg={row['downgrade_count']}, esc={row['escalation_count']}, sf={row['same_family_count']}"
                )
        sys.stdout.write("\n".join(lines) + "\n")


def main():
    argv = sys.argv[1:]
    if not argv or argv[0] in ("-h", "--help"):
        print_help()
        sys.exit(0)
    sub = argv[0]
    if sub == "render-log":
        cmd_render_log(argv[1:])
    elif sub == "metrics":
        cmd_metrics(argv[1:])
    else:
        die(2, f"unknown subcommand: {sub}")


if __name__ == "__main__":
    main()
PY
