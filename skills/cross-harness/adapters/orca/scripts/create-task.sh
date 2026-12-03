#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'USAGE'
Usage: create-task.sh --title <text> --spec-file <path> [--display-name <text>] [--deps <json-array>] [--parent <task-id>] [--repo <name>] [--branch <name>] [--group <key>] [--group-title <text>] [--stage <audit|design|implement|review|validate|records>] [--cwd <dir>] [--raw-spec] [--project-key <key>] [--project-title <text>] [--dashboard-workspace-id <id>] [--dashboard-task-id <id>] [--main-task-key <key>] [--main-task-title <text>] [--child-task-key <key>] [--child-task-title <text>] [--kind <design|implement|review|validate|records|other>] [--tier <LIGHT|STANDARD|FULL>] [--stages <comma-separated>]
USAGE
}

title=""
display_name=""
spec_file=""
deps=""
parent=""
raw_spec="0"
repo=""
branch=""
group=""
group_title=""
stage=""
meta_cwd=""

# v2 optional metadata
project_key=""
project_title=""
dashboard_workspace_id=""
dashboard_task_id=""
main_task_key=""
main_task_title=""
child_task_key=""
child_task_title=""
kind=""
tier=""
stages=""

require_value() {
  [[ "$1" -ge 2 ]] || { echo "Missing value for $2" >&2; usage >&2; exit 2; }
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --title) require_value "$#" "$1"; title="$2"; shift 2 ;;
    --display-name) require_value "$#" "$1"; display_name="$2"; shift 2 ;;
    --spec-file) require_value "$#" "$1"; spec_file="$2"; shift 2 ;;
    --deps) require_value "$#" "$1"; deps="$2"; shift 2 ;;
    --parent) require_value "$#" "$1"; parent="$2"; shift 2 ;;
    --repo) require_value "$#" "$1"; repo="$2"; shift 2 ;;
    --branch) require_value "$#" "$1"; branch="$2"; shift 2 ;;
    --group) require_value "$#" "$1"; group="$2"; shift 2 ;;
    --group-title) require_value "$#" "$1"; group_title="$2"; shift 2 ;;
    --stage) require_value "$#" "$1"; stage="$2"; shift 2 ;;
    --cwd) require_value "$#" "$1"; meta_cwd="$2"; shift 2 ;;
    --project-key) require_value "$#" "$1"; project_key="$2"; shift 2 ;;
    --project-title) require_value "$#" "$1"; project_title="$2"; shift 2 ;;
    --dashboard-workspace-id) require_value "$#" "$1"; dashboard_workspace_id="$2"; shift 2 ;;
    --dashboard-task-id) require_value "$#" "$1"; dashboard_task_id="$2"; shift 2 ;;
    --main-task-key) require_value "$#" "$1"; main_task_key="$2"; shift 2 ;;
    --main-task-title) require_value "$#" "$1"; main_task_title="$2"; shift 2 ;;
    --child-task-key) require_value "$#" "$1"; child_task_key="$2"; shift 2 ;;
    --child-task-title) require_value "$#" "$1"; child_task_title="$2"; shift 2 ;;
    --kind) require_value "$#" "$1"; kind="$2"; shift 2 ;;
    --tier) require_value "$#" "$1"; tier="$2"; shift 2 ;;
    --stages) require_value "$#" "$1"; stages="$2"; shift 2 ;;
    --raw-spec) raw_spec="1"; shift ;;
    --help|-h) usage; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
done

[[ -n "$title" && -n "$spec_file" ]] || { usage >&2; exit 2; }
[[ -f "$spec_file" ]] || { echo "Spec file not found: $spec_file" >&2; exit 1; }


# Fail-fast validation of dashboard IDs, kind and tier before any mock task-create.
if [[ -n "$dashboard_workspace_id" ]]; then
  if ! [[ "$dashboard_workspace_id" =~ ^[1-9][0-9]*$ ]]; then
    echo "Invalid dashboardWorkspaceId: $dashboard_workspace_id" >&2
    exit 2
  fi
fi
if [[ -n "$dashboard_task_id" ]]; then
  if ! [[ "$dashboard_task_id" =~ ^[1-9][0-9]*$ ]]; then
    echo "Invalid dashboardTaskId: $dashboard_task_id" >&2
    exit 2
  fi
fi
if [[ -n "$kind" ]]; then
  case "$kind" in
    design|implement|review|validate|records|other) ;;
    *) echo "Invalid kind: $kind" >&2; exit 2 ;;
  esac
fi
if [[ -n "$tier" ]]; then
  case "$tier" in
    LIGHT|STANDARD|FULL) ;;
    *) echo "Invalid tier: $tier" >&2; exit 2 ;;
  esac
fi
spec="$(cat "$spec_file")"

# Validate stages early (fail fast) before any task-create.
if [[ -n "$stages" ]]; then
  python3 - "$stages" <<'PY'
import sys
aliases = {"audit", "diagnosis", "design", "审计", "诊断", "方案", "方案设计",
           "implement", "impl", "coding", "实现", "编码", "编码实现",
           "review", "verify", "评审", "独立评审",
           "validate", "validator", "实测", "盲测", "验收", "黑盒实测",
           "records", "archive", "归档", "档案归档"}
raw = sys.argv[1]
count = 0
for s in raw.split(","):
    s = s.strip().lower()
    if not s:
        continue
    if s not in aliases:
        print(f"invalid stage: {s}", file=sys.stderr)
        sys.exit(2)
    count += 1
if count == 0:
    print("invalid stages: empty stage list", file=sys.stderr)
    sys.exit(2)
PY
fi

discipline_rule='[执行纪律] 第一轮回复必须立即调用工具（读文件/跑命令），严禁仅输出“我将检查/准备执行”之类纯计划文本后结束回合；完成全部验收项后务必通过 orca orchestration send 发送 worker_done（注意：--files-modified 必须是逗号分隔的单个 CSV 参数，勿用空格分隔多个路径）。'
if [[ "$raw_spec" != "1" ]]; then
  detect_dir="${meta_cwd:-.}"
  if [[ -z "$repo" && -d "$detect_dir" ]]; then
    repo_top="$(git -C "$detect_dir" rev-parse --show-toplevel 2>/dev/null || true)"
    if [[ -n "$repo_top" ]]; then
      repo="$(basename "$repo_top")"
    fi
  fi
  if [[ -z "$branch" && -d "$detect_dir" ]]; then
    branch="$(git -C "$detect_dir" branch --show-current 2>/dev/null || true)"
  fi
  if [[ -n "$group" && -z "$group_title" ]]; then
    if [[ -n "$display_name" ]]; then
      group_title="$display_name"
    else
      group_title="$title"
    fi
  fi

  if [[ "$spec" != *"[执行纪律]"* ]]; then
    spec="${discipline_rule}"$'\n\n'"${spec}"
  fi

  if [[ "$spec" != *"<!-- orca-meta:"* ]]; then
    meta_json="$(
      ORCA_META_REPO="$repo" \
      ORCA_META_BRANCH="$branch" \
      ORCA_META_GROUP="$group" \
      ORCA_META_GROUP_TITLE="$group_title" \
      ORCA_META_STAGE="$stage" \
      ORCA_META_PROJECT_KEY="$project_key" \
      ORCA_META_PROJECT_TITLE="$project_title" \
      ORCA_META_DASHBOARD_WORKSPACE_ID="$dashboard_workspace_id" \
      ORCA_META_DASHBOARD_TASK_ID="$dashboard_task_id" \
      ORCA_META_MAIN_TASK_KEY="$main_task_key" \
      ORCA_META_MAIN_TASK_TITLE="$main_task_title" \
      ORCA_META_CHILD_TASK_KEY="$child_task_key" \
      ORCA_META_CHILD_TASK_TITLE="$child_task_title" \
      ORCA_META_KIND="$kind" \
      ORCA_META_TIER="$tier" \
      ORCA_META_STAGES="$stages" \
      python3 -c '
import json, os
v2_fields = [
    ("projectKey", os.environ.get("ORCA_META_PROJECT_KEY", "")),
    ("projectTitle", os.environ.get("ORCA_META_PROJECT_TITLE", "")),
    ("dashboardWorkspaceId", os.environ.get("ORCA_META_DASHBOARD_WORKSPACE_ID", "")),
    ("dashboardTaskId", os.environ.get("ORCA_META_DASHBOARD_TASK_ID", "")),
    ("mainTaskKey", os.environ.get("ORCA_META_MAIN_TASK_KEY", "")),
    ("mainTaskTitle", os.environ.get("ORCA_META_MAIN_TASK_TITLE", "")),
    ("childTaskKey", os.environ.get("ORCA_META_CHILD_TASK_KEY", "")),
    ("childTaskTitle", os.environ.get("ORCA_META_CHILD_TASK_TITLE", "")),
    ("kind", os.environ.get("ORCA_META_KIND", "")),
    ("tier", os.environ.get("ORCA_META_TIER", "")),
    ("stages", os.environ.get("ORCA_META_STAGES", "")),
]
legacy_fields = [
    ("repo", os.environ.get("ORCA_META_REPO", "")),
    ("branch", os.environ.get("ORCA_META_BRANCH", "")),
    ("group", os.environ.get("ORCA_META_GROUP", "")),
    ("groupTitle", os.environ.get("ORCA_META_GROUP_TITLE", "")),
    ("stage", os.environ.get("ORCA_META_STAGE", "")),
]

has_v2 = any(v for _, v in v2_fields if v)
payload = {}
for k, v in legacy_fields:
    if v:
        payload[k] = v
if has_v2:
    payload["schemaVersion"] = 2
    for k, v in v2_fields:
        if not v:
            continue
        if k in ("dashboardWorkspaceId", "dashboardTaskId"):
            try:
                payload[k] = int(v)
            except ValueError:
                pass
        elif k == "stages":
            normalized = []
            seen = set()
            aliases = {
                "audit": "audit", "diagnosis": "audit", "design": "audit",
                "审计": "audit", "诊断": "audit", "方案": "audit", "方案设计": "audit",
                "implement": "implement", "impl": "implement", "coding": "implement",
                "实现": "implement", "编码": "implement", "编码实现": "implement",
                "review": "review", "verify": "review", "评审": "review", "独立评审": "review",
                "validate": "validate", "validator": "validate", "实测": "validate", "盲测": "validate", "验收": "validate", "黑盒实测": "validate",
                "records": "records", "archive": "records", "归档": "records", "档案归档": "records",
            }
            for s in v.split(","):
                s = s.strip().lower()
                if not s:
                    continue
                key = aliases.get(s, s)
                if key in seen:
                    continue
                seen.add(key)
                normalized.append(key)
            if normalized:
                payload[k] = normalized
        else:
            payload[k] = v
if payload:
    print(json.dumps(payload, ensure_ascii=False, separators=(",", ":")))
'
    )"
    if [[ -n "$meta_json" ]]; then
      spec="<!-- orca-meta: ${meta_json} -->"$'\n'"${spec}"
    fi
  fi
fi

# Ensure byte-exact preservation of trailing newlines when raw-spec is used (bounded, no wc -c loop).
if [[ "$raw_spec" == "1" ]]; then
  trailing_newlines="$(python3 - "$spec_file" <<'PY'
import sys
with open(sys.argv[1], "rb") as fh:
    data = fh.read()
count = 0
for b in reversed(data):
    if b == 10:
        count += 1
    else:
        break
print(count)
PY
)"
  if [[ "$trailing_newlines" -gt 0 ]]; then
    printf -v _raw_nl_pad '%*s' "$trailing_newlines" ''
    spec+="${_raw_nl_pad// /$'\n'}"
  fi
fi

command=(orca orchestration task-create --task-title "$title" --spec "$spec" --json)
[[ -n "$display_name" ]] && command+=(--display-name "$display_name")
[[ -n "$deps" ]] && command+=(--deps "$deps")
[[ -n "$parent" ]] && command+=(--parent "$parent")

"${command[@]}"
