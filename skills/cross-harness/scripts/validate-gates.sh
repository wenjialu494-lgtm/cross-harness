#!/usr/bin/env bash
# validate-gates.sh — cross-harness 验收前门禁 Core / Plugin 分层校验引擎
# 用法: validate-gates.sh <task_dir> [--repo <git_repo>] [--base <git_ref>] [--plugins <csv|none>] [--strict-escape] [--emit-events]
#       validate-gates.sh --list-gates [--repo <git_repo>] [--plugins <csv|none>]
# 退出码: 0=通过(可含 WARN) 2=用法/配置错误 3=task_plan.md 缺失或格式错误 5=门禁证据缺失或插件安全阻断
#
# Core Gates (内建):
#   G4 页面证据(TEST)  G6 合并态冒烟(CLOSE)  G7 需求覆盖矩阵(DESIGN)  G8 验收闭环(CLOSE)  G9 缺陷逃逸闭合(CLOSE)  TIER 定级一致性
# Plugin Gates (skills/cross-harness/scripts/gates/*.sh):
#   默认 legacy 3 插件 (template-render, url-contract, ddl-crud)，或由 .cross-harness.toml/.cross-harness.json gates.plugins / --plugins 指定
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

print_usage() {
  cat <<'EOF'
Usage: validate-gates.sh <task_dir> [--repo <git_repo>] [--base <git_ref>] [--plugins <csv|none>] [--strict-escape] [--emit-events]
       validate-gates.sh --list-gates [--repo <git_repo>] [--plugins <csv|none>]
EOF
}

task_dir=""
repo=""
base=""
list_gates=0
plugins_cli_set=0
plugins_cli_raw=""
strict_escape=0
if [[ "${CROSS_HARNESS_STRICT_ESCAPE:-0}" == "1" ]]; then
  strict_escape=1
fi
emit_events=0
if [[ "${CROSS_HARNESS_EMIT_EVENTS:-0}" == "1" ]]; then
  emit_events=1
fi

while [[ $# -gt 0 ]]; do
  case "$1" in
    --repo)
      [[ $# -ge 2 ]] || { print_usage >&2; exit 2; }
      repo="$2"; shift 2 ;;
    --base)
      [[ $# -ge 2 ]] || { print_usage >&2; exit 2; }
      base="$2"; shift 2 ;;
    --plugins)
      [[ $# -ge 2 ]] || { print_usage >&2; exit 2; }
      plugins_cli_set=1
      plugins_cli_raw="$2"
      shift 2 ;;
    --list-gates)
      list_gates=1; shift ;;
    --strict-escape) strict_escape=1; shift ;;
    --emit-events) emit_events=1; shift ;;
    -h|--help)
      print_usage
      exit 0 ;;
    *)
      if [[ -z "$task_dir" ]]; then task_dir="$1"; shift
      else print_usage >&2; exit 2; fi ;;
  esac
done

diff_list_file=""
plugin_states_file=""
plugin_plan_file=""
cleanup_tmp() {
  rm -f "${diff_list_file:-}" "${plugin_states_file:-}" "${plugin_plan_file:-}" 2>/dev/null || true
}
trap cleanup_tmp EXIT

# ---------- 仓库配置与激活插件解析 ----------
cfg_json=""
if [[ -n "$repo" ]]; then
  rpc_script="$SCRIPT_DIR/resolve-project-config.sh"
  if [[ ! -x "$rpc_script" ]]; then
    echo "ERROR: resolve-project-config.sh missing or not executable: $rpc_script" >&2
    exit 2
  fi
  set +e
  cfg_json="$("$rpc_script" --repo "$repo" --json)"
  rpc_rc=$?
  set -e
  if [[ "$rpc_rc" -ne 0 ]]; then
    exit 2
  fi
fi

plugin_plan_file="$(mktemp)"
python3 - "$SCRIPT_DIR" "$plugins_cli_set" "$plugins_cli_raw" "$repo" "$cfg_json" >"$plugin_plan_file" <<'PY'
import json
import os
import re
import sys

script_dir, cli_set, cli_raw, repo, cfg_json = sys.argv[1:6]
gates_dir_real = os.path.realpath(os.path.join(script_dir, "gates"))

LEGACY_PLUGINS = ["template-render", "url-contract", "ddl-crud"]
NAME_RE = re.compile(r"^[a-z0-9][a-z0-9-]*$")

if cli_set == "1":
    if cli_raw == "" or cli_raw == "none":
        requested = []
    else:
        requested = cli_raw.split(",")
elif repo:
    data = json.loads(cfg_json)
    source = data.get("source", "default")
    cfg_plugins = data.get("config", {}).get("gates", {}).get("plugins", [])
    if source == "default" or len(cfg_plugins) == 0:
        requested = list(LEGACY_PLUGINS)
    elif cfg_plugins == ["none"]:
        requested = []
    else:
        requested = list(cfg_plugins)
else:
    requested = list(LEGACY_PLUGINS)

available = []
if os.path.isdir(gates_dir_real):
    for fn in sorted(os.listdir(gates_dir_real)):
        if not fn.endswith(".sh"):
            continue
        pname = fn[:-3]
        if not NAME_RE.match(pname):
            continue
        cand = os.path.join(gates_dir_real, fn)
        if not os.path.lexists(cand) or not os.path.exists(cand):
            continue
        real_p = os.path.realpath(cand)
        if os.path.dirname(real_p) == gates_dir_real and os.path.isfile(real_p) and os.access(real_p, os.X_OK):
            available.append(pname)

resolved = []
for raw_name in requested:
    display_name = raw_name if raw_name != "" else "<empty>"
    valid = True
    real_p = ""
    if raw_name == "none" or not NAME_RE.match(raw_name):
        valid = False
    else:
        cand = os.path.join(gates_dir_real, f"{raw_name}.sh")
        if not os.path.lexists(cand) or not os.path.exists(cand):
            valid = False
        else:
            real_p = os.path.realpath(cand)
            if not (
                os.path.dirname(real_p) == gates_dir_real
                and os.path.isfile(real_p)
                and os.access(real_p, os.X_OK)
            ):
                valid = False
                real_p = ""
    resolved.append({
        "name": display_name,
        "valid": valid,
        "path": real_p if valid else "",
    })

print(json.dumps({
    "gates_dir": gates_dir_real,
    "available": available,
    "requested": requested,
    "resolved": resolved,
}, ensure_ascii=False))
PY

if [[ "$list_gates" -eq 1 ]]; then
  python3 - "$plugin_plan_file" <<'PY'
import json, sys
plan = json.load(open(sys.argv[1], encoding="utf-8"))
sys.stdout.write("Core Gates:\n")
for gid, desc in (
    ("G4", "页面证据 (TEST)"),
    ("G6", "合并态冒烟 (CLOSE)"),
    ("G7", "需求覆盖矩阵 (DESIGN)"),
    ("G8", "验收闭环 (CLOSE)"),
    ("G9", "缺陷逃逸闭合 (CLOSE)"),
    ("TIER", "定级一致性提示"),
):
    sys.stdout.write(f"  {gid:<4} {desc}\n")
sys.stdout.write("Available Plugins (skills/cross-harness/scripts/gates):\n")
if plan["available"]:
    for p in plan["available"]:
        sys.stdout.write(f"  - {p}\n")
else:
    sys.stdout.write("  (none)\n")
active = plan["requested"]
sys.stdout.write("Active Plugins: " + (", ".join(active) if active else "none") + "\n")
PY
  exit 0
fi

if [[ -z "$task_dir" ]]; then
  print_usage >&2
  exit 2
fi

plan_file="$task_dir/task_plan.md"
if [[ ! -f "$plan_file" ]]; then
  echo "ERROR: task_plan.md not found in $task_dir" >&2
  exit 3
fi

yaml_scalar() {
  local key="$1" file="$2"
  awk -F': *' -v k="$key" '
    $1 == k {
      val = substr($0, index($0, ":") + 1)
      sub(/[[:space:]]*#.*/, "", val)
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", val)
      print val
      exit
    }
  ' "$file" 2>/dev/null || true
}

record_file="$task_dir/06-过程记录.md"
# 存量档案仍按登记时版本读取 05；新档案统一使用 06。
[[ -f "$record_file" ]] || record_file="$task_dir/05-过程记录.md"
# 证据语料 = task_plan + 06（存量兼容 05；使用数组防路径含空格时拆分）
corpus_files=("$plan_file")
if [[ -f "$record_file" ]]; then
  corpus_files+=("$record_file")
fi

# ---------- 触及面判定 ----------
# 文件清单来源: 优先 --repo+--base 的真实 diff；降级: task_plan artifacts 行 + 06 中的路径
diff_files=""
if [[ -n "$repo" && -n "$base" ]]; then
  diff_files=$(git -C "$repo" diff --name-only "$base"...HEAD 2>/dev/null || true)
fi
strict_diff=1
if [[ -z "$diff_files" ]]; then
  strict_diff=0
  # 降级启发: task_plan 的 artifacts 值 + 06 中出现的 repo 相对路径（多技术栈）
  diff_files=$(cat "${corpus_files[@]}" 2>/dev/null | grep -oE '[A-Za-z0-9_./-]+\.(html|java|js|ts|tsx|jsx|vue|py|go|sql|xml)' | sort -u || true)
fi

diff_list_file="$(mktemp)"
if [[ -n "$diff_files" ]]; then
  printf '%s\n' "$diff_files" >"$diff_list_file"
else
  : >"$diff_list_file"
fi

tpl_hit=0
ddl_hit=0
page_hit=0
if [[ $strict_diff -eq 1 ]]; then
  # 真实 diff：严格前缀判定
  if echo "$diff_files" | grep -q 'templates/.*\.html'; then tpl_hit=1; page_hit=1; fi
else
  # 降级启发：归档中出现的任何 .html 路径按服务端模板对待（过程档案极少引用非模板 html）
  if echo "$diff_files" | grep -q '\.html'; then tpl_hit=1; page_hit=1; fi
fi
if echo "$diff_files" | grep -qE '(static/.*\.js|\.(vue|tsx|jsx)$|(pages|components)/.*\.(js|ts)$)'; then page_hit=1; fi
if echo "$diff_files" | grep -q '\.sql'; then ddl_hit=1; fi
if [[ -d "$task_dir/ddl" ]] && ls "$task_dir/ddl"/*.sql >/dev/null 2>&1; then ddl_hit=1; fi

merge_hit=0
merge_na=0
if [[ -n "$repo" && -n "$base" ]]; then
  if [[ -n $(git -C "$repo" log --merges --oneline "$base"...HEAD 2>/dev/null || true) ]]; then
    merge_hit=1
  fi
fi
# 显式 N/A 记法（含全角逗号/半角逗号两种写法）
if cat "${corpus_files[@]}" 2>/dev/null | grep -q '无合并[，,] *N/A'; then merge_na=1; fi

# ---------- 证据检索辅助 ----------
fails=""
warns=""

grep_corpus() {
  # $1 = ERE 模式
  cat "${corpus_files[@]}" 2>/dev/null | grep -Eq "$1"
}

evidence_reference_paths() {
  grep -hE '(截图|Screenshot|screenshot|Trace|trace|证据)' "${corpus_files[@]}" 2>/dev/null \
    | grep -Eo '[~A-Za-z0-9_./<>-]+\.(png|jpe?g|webp|gif|trace|zip|json|txt)' \
    | sort -u
}

evidence_path_exists() {
  local path="$1" root
  [[ "$path" == *"<"* || "$path" == *">"* ]] && return 1
  if [[ "$path" == "~/"* ]]; then
    path="$HOME/${path#\~/}"
  fi
  if [[ "$path" == /* ]]; then
    [[ -f "$path" ]]
    return
  fi
  for root in "$repo" "$PWD" "$task_dir"; do
    [[ -n "$root" && -f "$root/$path" ]] && return 0
  done
  return 1
}

browser_evidence_missing() {
  local missing=""
  grep_corpus '(^|[|[:space:]])(Runner|runner|执行器|浏览器 runner)[[:space:]]*[:：][[:space:]]*[^[:space:]|]+' || missing="$missing runner 名称"
  grep_corpus '(脚本路径|脚本/命令路径|命令路径|Script path|script path)[[:space:]]*[:：][[:space:]]*[^[:space:]|]+' || missing="$missing 脚本/命令路径"
  grep_corpus '(运行命令|执行命令|Run command|run command|command)[[:space:]]*[:：][[:space:]]*[^[:space:]|]+' || missing="$missing 运行命令"
  grep_corpus '([A-Za-z0-9_./-]+\.(png|jpe?g|webp|gif|trace)|[A-Za-z0-9_./-]*trace[A-Za-z0-9_./-]*\.(zip|json|txt))' || missing="$missing 截图/trace 引用"
  local missing_files
  missing_files="$(
    while IFS= read -r evidence_path; do
      [[ -z "$evidence_path" ]] && continue
      evidence_path_exists "$evidence_path" || printf '%s ' "$evidence_path"
    done < <(evidence_reference_paths)
  )"
  [[ -z "$missing_files" ]] || missing="$missing 证据文件不存在:${missing_files% }"
  printf '%s' "$missing"
}

evidence_file_path() {
  local path="$1" base="${2:-}" root
  [[ "$path" == *"<"* || "$path" == *">"* ]] && return 1
  if [[ "$path" == "~/"* ]]; then
    path="$HOME/${path#\~/}"
  fi
  if [[ "$path" == /* ]]; then
    [[ -f "$path" ]] && printf '%s' "$path"
    return
  fi
  for root in "$base" "$repo" "$PWD" "$task_dir"; do
    if [[ -n "$root" && -f "$root/$path" ]]; then
      printf '%s/%s' "$root" "$path"
      return 0
    fi
  done
  return 1
}

find_evidence_manifest() {
  local task_id candidate
  task_id="$(yaml_scalar task_id "$plan_file")"
  for candidate in \
    "$task_dir/evidence/evidence.json" \
    "${task_id:+$task_dir/outputs/$task_id/evidence/evidence.json}" \
    "${repo:+${task_id:+$repo/outputs/$task_id/evidence/evidence.json}}" \
    "${task_id:+$PWD/outputs/$task_id/evidence/evidence.json}"; do
    [[ -n "$candidate" && -f "$candidate" ]] && {
      printf '%s' "$candidate"
      return 0
    }
  done
  return 1
}

find_gates_manifest() {
  local task_id candidate
  task_id="$(yaml_scalar task_id "$plan_file")"
  for candidate in \
    "$task_dir/evidence/gates.json" \
    "${task_id:+$task_dir/outputs/$task_id/evidence/gates.json}" \
    "${repo:+${task_id:+$repo/outputs/$task_id/evidence/gates.json}}" \
    "${task_id:+$PWD/outputs/$task_id/evidence/gates.json}"; do
    [[ -n "$candidate" && -f "$candidate" ]] && {
      printf '%s' "$candidate"
      return 0
    }
  done
  return 1
}

gates_manifest="$(find_gates_manifest || true)"

gates_json_has() {
  local key="$1"
  [[ -n "$gates_manifest" ]] && jq -e --arg k "$key" '.[$k] | type == "object"' "$gates_manifest" >/dev/null 2>&1
}

gates_json_pass_error() {
  local key="$1" status command exit_code
  status="$(jq -r --arg k "$key" '.[$k].status // ""' "$gates_manifest" | tr '[:upper:]' '[:lower:]')"
  command="$(jq -r --arg k "$key" '.[$k].command // ""' "$gates_manifest")"
  exit_code="$(jq -r --arg k "$key" 'if (.[$k].exit_code | type) == "number" then (.[$k].exit_code | tostring) else "" end' "$gates_manifest")"
  if [[ "$status" != "pass" ]]; then
    printf 'status=%s（期望 pass）' "${status:-<empty>}"
    return
  fi
  if [[ -z "${command//[[:space:]]/}" ]]; then
    printf '缺少非空 command'
    return
  fi
  if [[ "$exit_code" != "0" ]]; then
    printf 'exit_code=%s（期望 0）' "${exit_code:-<missing>}"
    return
  fi
}

manifest_missing_fields() {
  local manifest="$1" field missing=""
  for field in runner script command; do
    jq -e --arg field "$field" '.[$field] | type == "string" and length > 0' "$manifest" >/dev/null 2>&1 \
      || missing="$missing $field"
  done
  jq -e '.exit_code | type == "number"' "$manifest" >/dev/null 2>&1 \
    || missing="$missing exit_code"
  jq -e '.artifacts | type == "array" and length > 0 and all(.[]; type == "string" and length > 0)' "$manifest" >/dev/null 2>&1 \
    || missing="$missing artifacts[]"
  printf '%s' "$missing"
}

manifest_evidence_error() {
  local manifest="$1" ui_type="$2"
  local base script command exit_code artifact missing_fields
  local visual_artifact="0"
  base="$(dirname "$manifest")"

  if ! jq -e 'type == "object"' "$manifest" >/dev/null 2>&1; then
    printf 'evidence.json 不是合法 JSON 对象'
    return
  fi
  missing_fields="$(manifest_missing_fields "$manifest")"
  if [[ -n "$missing_fields" ]]; then
    printf 'evidence.json 缺少字段:%s' "$missing_fields"
    return
  fi

  script="$(jq -r '.script' "$manifest")"
  if ! evidence_file_path "$script" "$base" >/dev/null; then
    printf '脚本文件不存在:%s' "$script"
    return
  fi

  command="$(jq -r '.command' "$manifest")"
  if [[ -z "${command//[[:space:]]/}" ]]; then
    printf '运行命令为空'
    return
  fi

  exit_code="$(jq -r '.exit_code' "$manifest")"
  if [[ "$exit_code" != "0" ]]; then
    printf 'exit_code非0:%s' "$exit_code"
    return
  fi

  while IFS= read -r artifact; do
    [[ -n "$artifact" ]] || continue
    if [[ "$artifact" =~ \.(png|jpe?g|webp|gif|trace|zip)$ ]]; then
      visual_artifact="1"
    fi
    if ! evidence_file_path "$artifact" "$base" >/dev/null; then
      printf 'artifact 文件不存在:%s' "$artifact"
      return
    fi
  done < <(jq -r '.artifacts[] | select(type == "string")' "$manifest")

  if [[ "$(jq -r '.artifacts | map(select(type == "string")) | length' "$manifest")" -eq 0 ]]; then
    printf 'artifacts[] 不包含文件路径'
    return
  fi
  if [[ "$ui_type" == "behavior" && "$visual_artifact" -ne 1 ]]; then
    printf 'behavior 证据缺少截图/trace artifact'
  fi
}

mark_warn() {
  local gate="$1"
  if [[ " $warns " != *" $gate "* ]]; then
    warns="$warns $gate"
  fi
}

g4_has_behavior_hint() {
  local path actual
  while IFS= read -r path; do
    [[ -n "$path" ]] || continue
    case "$path" in
      *.js|*.html|*.vue|*.ts|*.tsx|*.jsx) ;;
      *) continue ;;
    esac
    actual="$(evidence_file_path "$path" "$task_dir" || true)"
    [[ -n "$actual" ]] || continue
    if grep -Eq 'addEventListener|on(click|change|submit)=|onClick|fetch\(|axios\.|\$fetch|useFetch|fetchData|@click|v-on:|hx-' "$actual"; then
      return 0
    fi
  done <<<"$diff_files"
  return 1
}

na_corpus() {
  # $1 = N/A 记法模式（允许"无X，N/A"/"X N/A"）
  cat "${corpus_files[@]}" 2>/dev/null | grep -Eq "$1"
}

gate_state_G1="na"
gate_state_G2="na"
gate_state_G4="na"
gate_state_G5="na"
gate_state_G6="na"
gate_state_G7="na"
gate_state_G8="na"
gate_state_G9="na"

gate_state_rank() {
  case "$1" in
    fail) echo 3 ;;
    warn) echo 2 ;;
    ok)   echo 1 ;;
    *)    echo 0 ;;
  esac
}

record_gate_state() {
  local gate="$1" new_state="$2" cur_state=""
  case "$gate" in
    G1) cur_state="$gate_state_G1" ;;
    G2) cur_state="$gate_state_G2" ;;
    G4) cur_state="$gate_state_G4" ;;
    G5) cur_state="$gate_state_G5" ;;
    G6) cur_state="$gate_state_G6" ;;
    G7) cur_state="$gate_state_G7" ;;
    G8) cur_state="$gate_state_G8" ;;
    G9) cur_state="$gate_state_G9" ;;
    *) return 0 ;;
  esac
  if [[ "$(gate_state_rank "$new_state")" -gt "$(gate_state_rank "$cur_state")" ]]; then
    case "$gate" in
      G1) gate_state_G1="$new_state" ;;
      G2) gate_state_G2="$new_state" ;;
      G4) gate_state_G4="$new_state" ;;
      G5) gate_state_G5="$new_state" ;;
      G6) gate_state_G6="$new_state" ;;
      G7) gate_state_G7="$new_state" ;;
      G8) gate_state_G8="$new_state" ;;
      G9) gate_state_G9="$new_state" ;;
    esac
  fi
}

report() {
  # $1=OK|WARN|FAIL $2=门禁号 $3=名称 $4=说明 [$5=na]
  local level="$1" gate="$2" name="$3" msg="$4" na_flag="${5:-}"
  echo "$level $gate $name: $msg"
  local mapped="ok"
  case "$level" in
    FAIL) mapped="fail" ;;
    WARN) mapped="warn" ;;
    OK)
      if [[ "$na_flag" == "na" ]] || [[ "$msg" == N/A* ]]; then
        mapped="na"
      else
        mapped="ok"
      fi
      ;;
  esac
  record_gate_state "$gate" "$mapped"
}

current_stage="$(yaml_scalar current_stage "$plan_file")"
workflow_tier="$(yaml_scalar workflow_tier "$plan_file")"
acceptance_flow_version="$(yaml_scalar acceptance_flow_version "$plan_file")"

# ---------- 执行 Plugin Gates ----------
plugin_states_file="$(mktemp)"
: >"$plugin_states_file"

record_plugin_state() {
  local pname="$1" state="$2"
  printf '%s\t%s\n' "$pname" "$state" >>"$plugin_states_file"
  case "$pname" in
    template-render) record_gate_state G1 "$state" ;;
    url-contract)    record_gate_state G2 "$state" ;;
    ddl-crud)        record_gate_state G5 "$state" ;;
  esac
}

legacy_gate_label() {
  case "$1" in
    template-render) echo "G1" ;;
    url-contract)    echo "G2" ;;
    ddl-crud)        echo "G5" ;;
    *)               echo "$1" ;;
  esac
}

plugin_count="$(jq -r '.resolved | length' "$plugin_plan_file")"
idx=0
while [[ "$idx" -lt "$plugin_count" ]]; do
  p_name="$(jq -r --argjson i "$idx" '.resolved[$i].name' "$plugin_plan_file")"
  p_valid="$(jq -r --argjson i "$idx" '.resolved[$i].valid' "$plugin_plan_file")"
  p_path="$(jq -r --argjson i "$idx" '.resolved[$i].path' "$plugin_plan_file")"

  if [[ "$p_valid" != "true" ]]; then
    echo "FAIL PLUGIN ${p_name}: 插件缺失、非法名称、不可执行或路径越界（fail-closed）"
    fails="$fails PLUGIN:${p_name}"
    record_plugin_state "$p_name" "fail"
  else
    set +e
    plugin_out="$("$p_path" \
      --task-dir "$task_dir" \
      --repo "$repo" \
      --base "$base" \
      --diff-file "$diff_list_file" \
      --strict-diff "$strict_diff" \
      --tier "$workflow_tier" \
      --stage "$current_stage" \
      --strict-escape "$strict_escape" \
      --gates-manifest "$gates_manifest")"
    p_rc=$?
    set -e

    g_label="$(legacy_gate_label "$p_name")"
    case "$p_rc" in
      0)
        if printf '%s\n' "$plugin_out" | grep -q '^FAIL '; then
          printf '%s\n' "$plugin_out"
          fails="$fails ${g_label}"
          record_plugin_state "$p_name" "fail"
        else
          [[ -z "$plugin_out" ]] || printf '%s\n' "$plugin_out"
          record_plugin_state "$p_name" "ok"
        fi
        ;;
      10)
        if [[ -n "$plugin_out" ]]; then
          printf '%s\n' "$plugin_out"
        else
          echo "OK $p_name $p_name: N/A"
        fi
        record_plugin_state "$p_name" "na"
        ;;
      11)
        if [[ -n "$plugin_out" ]]; then
          printf '%s\n' "$plugin_out"
        else
          echo "WARN $p_name $p_name: 告警"
        fi
        mark_warn "$g_label"
        record_plugin_state "$p_name" "warn"
        ;;
      5)
        if [[ -n "$plugin_out" ]]; then
          printf '%s\n' "$plugin_out"
        else
          echo "FAIL $p_name $p_name: 门禁失败"
        fi
        fails="$fails ${g_label}"
        record_plugin_state "$p_name" "fail"
        ;;
      *)
        echo "FAIL PLUGIN ${p_name}: 插件异常退出（exit_code=${p_rc}）"
        fails="$fails PLUGIN:${p_name}"
        record_plugin_state "$p_name" "fail"
        ;;
    esac
  fi
  idx=$((idx + 1))
done

# ---------- 执行 Core Gates ----------
# G4 页面证据（TEST）：按声明风险裁剪；旧 Markdown 只兼容读取并 WARN。
ui_change_type="$(yaml_scalar ui_change_type "$plan_file" | tr '[:upper:]' '[:lower:]')"
case "$ui_change_type" in
  behavior|presentation|none) ;;
  "")
    ui_change_type="behavior"
    ;;
  *)
    report WARN G4 "页面证据" "未知 ui_change_type=${ui_change_type}，按 behavior 保守处理"
    mark_warn G4
    ui_change_type="behavior"
    ;;
esac

if [[ "$ui_change_type" == "presentation" ]] && g4_has_behavior_hint; then
  report WARN G4 "页面证据" "ui_change_type=presentation 但改动含交互行为线索，请人工确认声明与 diff 一致"
  mark_warn G4
fi

if [[ "$ui_change_type" == "presentation" ]] \
  && ! grep_corpus '(仅|只是).*(文案|静态|样式|展示)|非行为|不是行为|无交互'; then
  report FAIL G4 "页面证据" "presentation 必须在档案说明为何不是行为变更"
  fails="$fails G4"
fi

if [[ "$ui_change_type" == "none" ]]; then
  report OK G4 "页面证据" "N/A（ui_change_type=none）" na
  if [[ $page_hit -eq 1 ]]; then
    report WARN G4 "页面证据" "ui_change_type=none 但 diff/artifacts 触及页面文件，请人工确认声明与改动一致"
    mark_warn G4
  fi
elif [[ $page_hit -eq 0 && $tpl_hit -eq 0 ]]; then
  report OK G4 "页面证据" "N/A（diff 未触及页面/前端）" na
else
  evidence_manifest="$(find_evidence_manifest || true)"
  if [[ -n "$evidence_manifest" ]]; then
    g4_manifest_error="$(manifest_evidence_error "$evidence_manifest" "$ui_change_type")"
    if [[ -z "$g4_manifest_error" ]]; then
      report OK G4 "页面证据" "$ui_change_type 的 evidence.json 字段、脚本、exit_code 与 artifact 均有效"
    else
      report FAIL G4 "页面证据" "evidence.json 校验失败：$g4_manifest_error"
      fails="$fails G4"
    fi
  elif [[ "$ui_change_type" == "presentation" ]] && grep_corpus '渲染级|RenderTest|TemplateEngine'; then
    legacy_missing="$(browser_evidence_missing)"
    if [[ -z "$legacy_missing" ]]; then
      report WARN G4 "页面证据" "旧 Markdown 渲染证据可读，但未使用 evidence.json"
      mark_warn G4
    else
      report FAIL G4 "页面证据" "presentation 旧证据不完整（缺少:${legacy_missing}）"
      fails="$fails G4"
    fi
  else
    legacy_missing="$(browser_evidence_missing)"
    if [[ -z "$legacy_missing" ]]; then
      report WARN G4 "页面证据" "旧 Markdown 浏览器证据可读，但未使用 evidence.json"
      mark_warn G4
    elif na_corpus '无页面改动[，,] *N/A'; then
      report OK G4 "页面证据" "N/A（旧档案记法：无页面改动）" na
    else
      report FAIL G4 "页面证据" "页面证据不完整（缺少:${legacy_missing}）；behavior 需真实浏览器证据，presentation 可提供渲染级证据"
      fails="$fails G4"
    fi
  fi
fi

# G6 合并态冒烟（CLOSE 前；优先 gates.json.merged_smoke，缺省兼容旧 Markdown 文本）
if gates_json_has "merged_smoke"; then
  g6_status="$(jq -r '.merged_smoke.status // ""' "$gates_manifest" | tr '[:upper:]' '[:lower:]')"
  if [[ "$g6_status" == "na" ]]; then
    if [[ $merge_hit -eq 1 ]]; then
      report FAIL G6 "合并态冒烟" "任务区间存在 merge 提交，gates.json.merged_smoke 不得声明 na"
      fails="$fails G6"
    else
      report OK G6 "合并态冒烟" "N/A（gates.json merged_smoke=na）" na
    fi
  else
    g6_err="$(gates_json_pass_error "merged_smoke")"
    if [[ -z "$g6_err" ]]; then
      report OK G6 "合并态冒烟" "gates.json merged_smoke 校验通过"
    else
      report FAIL G6 "合并态冒烟" "gates.json merged_smoke 校验失败：${g6_err}"
      fails="$fails G6"
    fi
  fi
elif [[ $merge_na -eq 1 ]]; then
  report OK G6 "合并态冒烟" "N/A（归档记法：无合并）" na
elif [[ $merge_hit -eq 1 ]]; then
  if grep_corpus '合并态'; then
    report OK G6 "合并态冒烟" "合并态冒烟记录存在（旧 Markdown 文本匹配）"
  else
    report FAIL G6 "合并态冒烟" "任务区间存在 merge 提交，但无 gates.json.merged_smoke 或合并态冒烟记录（冲突处置须注明）"
    fails="$fails G6"
  fi
else
  if [[ -z "$repo" || -z "$base" ]]; then
    report WARN G6 "合并态冒烟" "未提供 --repo/--base，无法判定任务区间是否有合并；若有合并过他人提交须补合并态冒烟记录"
    mark_warn G6
  else
    report OK G6 "合并态冒烟" "N/A（任务区间无 merge 提交）" na
  fi
fi

# G7 需求覆盖矩阵（DESIGN 门禁，2026-10-12 起，BUG-20261012-01 实证）
if [[ -f "$task_dir/03-开发设计.md" ]]; then
  if grep -q '覆盖矩阵' "$task_dir/03-开发设计.md"; then
    report OK G7 "需求覆盖矩阵" "03-开发设计.md 含「需求覆盖矩阵」小节"
  else
    report FAIL G7 "需求覆盖矩阵" "03-开发设计.md 存在但无「需求覆盖矩阵」小节（DESIGN 门禁，2026-10-12 起）"
    fails="$fails G7"
  fi
else
  report OK G7 "需求覆盖矩阵" "N/A（无 03 设计文档）" na
fi

# G8 验收闭环（CLOSE 门禁，验收流程语义版本 2）
case_file="$task_dir/04-测试用例.md"
[[ -f "$case_file" ]] || case_file="$task_dir/03-测试用例.md"

acceptance_case_ids() {
  awk -F'|' '
    /^##[[:space:]]*1([.[:space:]]|$)/ { in_cases=1; next }
    /^##[[:space:]]*2([.[:space:]]|$)/ { in_cases=0 }
    in_cases && /^\|/ {
      id=$2
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", id)
      if (id ~ /^TC-[A-Za-z0-9_-]+$/) print id
    }
  ' "$1" | sort -u
}

execution_rows() {
  awk -F'|' '
    /^##[[:space:]]*2([.[:space:]]|$)/ { in_results=1; next }
    /^##[[:space:]]*3([.[:space:]]|$)/ { in_results=0 }
    in_results && /^\|/ {
      id=$2; result=$4; bug=$6
      note=$7
      for (i=8; i<=NF-1; i++) {
        note = note "|" $i
      }
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", id)
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", result)
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", bug)
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", note)
      result=toupper(result)
      if (id ~ /^TC-[A-Za-z0-9_-]+$/) {
        if (!(id in seen)) {
          seen[id]=1
          order[++count]=id
        }
        last_result[id]=result
        last_bug[id]=bug
        last_note[id]=note
      }
    }
    END {
      for (i=1; i<=count; i++) {
        id=order[i]
        print id "\t" last_result[id] "\t" last_bug[id] "\t" last_note[id]
      }
    }
  ' "$1"
}

g8_has_user_disposition() {
  local case_id="$1" note="$2"
  if [[ "$note" =~ 用户 && "$note" =~ (裁决|决定|确认) && "$note" =~ (延期|延后|接受|风险) ]]; then
    return 0
  fi
  grep_corpus "${case_id}.*用户.*(裁决|决定|确认).*(延期|延后|接受|风险)" \
    || grep_corpus "用户.*(裁决|决定|确认).*(延期|延后|接受|风险).*${case_id}"
}

g8_has_escalated_decision() {
  local case_id="$1" note="$2"
  if [[ "$note" =~ 用户 && "$note" =~ (裁决|决定|确认|批准|同意) && "$note" =~ (延期|延后|接受|风险|放行|通过|豁免|关闭|认可|线下) ]]; then
    return 0
  fi
  grep_corpus "${case_id}.*用户.*(裁决|决定|确认|批准|同意).*(延期|延后|接受|风险|放行|通过|豁免|关闭|认可|线下)" \
    || grep_corpus "用户.*(裁决|决定|确认|批准|同意).*(延期|延后|接受|风险|放行|通过|豁免|关闭|认可|线下).*${case_id}"
}

g8_failed=0
g8_error() {
  report FAIL G8 "验收闭环" "$1"
  g8_failed=1
}

if [[ "$current_stage" != "CLOSE" ]]; then
  report OK G8 "验收闭环" "N/A（仅在 CLOSE 前执行）" na
elif [[ "$workflow_tier" == "LIGHT" ]]; then
  report OK G8 "验收闭环" "N/A（LIGHT 在 task_record.md 记录验收要点与验证命令）" na
elif [[ "$acceptance_flow_version" != "2" && "$acceptance_flow_version" != "2026-10-23" ]]; then
  report OK G8 "验收闭环" "N/A（未声明验收流程版本 2，存量档案按登记时版本读取，不追溯补表）" na
elif [[ ! -f "$case_file" ]]; then
  g8_error "CLOSE 前缺少 04-测试用例.md（验收流程版本 2）"
else
  acceptance_ids="$(acceptance_case_ids "$case_file")"
  results="$(execution_rows "$case_file")"

  if [[ -z "$acceptance_ids" ]]; then
    g8_error "用例表未识别到 TC-* 用例"
  fi

  if [[ -z "$results" ]]; then
    g8_error "执行记录为空；每条用例必须有 PASS/FAIL/ESCALATED/OBSOLETE 结果"
  else
    missing_results="$(
      while IFS= read -r case_id; do
        [[ -z "$case_id" ]] && continue
        grep -q "^${case_id}	" <<<"$results" || printf '%s ' "$case_id"
      done <<<"$acceptance_ids"
    )"
    [[ -z "$missing_results" ]] || g8_error "以下用例缺执行结果: ${missing_results% }"

    invalid_results="$(awk -F'\t' '$2 !~ /^(PASS|FAIL|ESCALATED|OBSOLETE)$/ {printf "%s ", $1}' <<<"$results")"
    [[ -z "$invalid_results" ]] || g8_error "以下用例结果非法或为空: ${invalid_results% }"

    unknown_results="$(
      while IFS=$'\t' read -r case_id _; do
        [[ -z "$case_id" ]] && continue
        grep -q "^${case_id}$" <<<"$acceptance_ids" || printf '%s ' "$case_id"
      done <<<"$results"
    )"
    [[ -z "$unknown_results" ]] || g8_error "执行记录含验收表中不存在的用例: ${unknown_results% }"

    fail_without_bug="$(
      awk -F'\t' '$2 == "FAIL" && ($3 == "" || $3 == "-" || $3 == "—" || toupper($3) == "NONE" || toupper($3) == "N/A") {printf "%s ", $1}' <<<"$results"
    )"
    [[ -z "$fail_without_bug" ]] || g8_error "FAIL 用例必须挂 Bug ID: ${fail_without_bug% }"

    fail_without_disposition="$(
      while IFS=$'\t' read -r case_id result _ note; do
        [[ "$result" == "FAIL" ]] || continue
        g8_has_user_disposition "$case_id" "$note" || printf '%s ' "$case_id"
      done <<<"$results"
    )"
    [[ -z "$fail_without_disposition" ]] || g8_error "FAIL 用例必须取得明确的用户延期/接受风险裁决: ${fail_without_disposition% }"

    escalated_without_decision="$(
      while IFS=$'\t' read -r case_id result _ note; do
        [[ "$result" == "ESCALATED" ]] || continue
        g8_has_escalated_decision "$case_id" "$note" || printf '%s ' "$case_id"
      done <<<"$results"
    )"
    [[ -z "$escalated_without_decision" ]] || g8_error "ESCALATED 用例必须有用户裁决记录: ${escalated_without_decision% }"

    obsolete_without_reason="$(
      awk -F'\t' '$2 == "OBSOLETE" && ($4 == "" || $4 == "-" || $4 == "—") {printf "%s ", $1}' <<<"$results"
    )"
    [[ -z "$obsolete_without_reason" ]] || g8_error "OBSOLETE 用例必须写原因: ${obsolete_without_reason% }"
  fi

  if [[ $g8_failed -eq 0 ]]; then
    report OK G8 "验收闭环" "按文件顺序取最终轮；PASS/OBSOLETE 可关闭，FAIL/ESCALATED 均有 Bug（FAIL）与用户裁决（如适用）"
  fi
fi

if [[ $g8_failed -eq 1 ]]; then
  fails="$fails G8"
fi

# G9 缺陷逃逸闭合（CLOSE 门禁，仅对同时声明 v2 与 bug_escape_schema_version: 1 的新档案生效）
buglog_escape_schema_version() {
  local f="$1"
  python3 - "$f" <<'PY' 2>/dev/null || true
import re, sys
text = open(sys.argv[1], "rb").read().decode("utf-8", errors="replace")
in_fence = False
fence_char = ""
fence_len = 0
in_comment = False
for raw_line in text.splitlines():
    if in_fence:
        m = re.match(r'^\s*(`{3,}|~{3,})\s*$', raw_line)
        if m and m.group(1)[0] == fence_char and len(m.group(1)) >= fence_len:
            in_fence = False
        continue
    if not in_comment:
        m_open = re.match(r'^\s*(`{3,}|~{3,})', raw_line)
        if m_open:
            in_fence = True
            fence_char = m_open.group(1)[0]
            fence_len = len(m_open.group(1))
            continue
    parts = []
    pos = 0
    n = len(raw_line)
    while pos < n:
        if in_comment:
            end = raw_line.find("-->", pos)
            if end == -1:
                pos = n
                break
            in_comment = False
            pos = end + 3
        else:
            start = raw_line.find("<!--", pos)
            if start == -1:
                parts.append(raw_line[pos:])
                break
            parts.append(raw_line[pos:start])
            end = raw_line.find("-->", start + 4)
            if end == -1:
                in_comment = True
                break
            pos = end + 3
    clean = "".join(parts)
    m_s = re.match(r'^\s*(?:>\s*)?bug_escape_schema_version\s*[:：]\s*([0-9]+)\s*$', clean)
    if m_s:
        print(m_s.group(1))
        break
PY
}

bug_log_file="$task_dir/08-Bug修复记录.md"
if [[ "$current_stage" != "CLOSE" ]]; then
  report OK G9 "缺陷逃逸闭合" "N/A（仅在 CLOSE 前执行）" na
elif [[ "$workflow_tier" == "LIGHT" ]]; then
  report OK G9 "缺陷逃逸闭合" "N/A（LIGHT 档不强制 08-Bug修复记录.md）" na
elif [[ "$acceptance_flow_version" != "2" && "$acceptance_flow_version" != "2026-10-23" ]]; then
  report OK G9 "缺陷逃逸闭合" "N/A（未声明验收流程版本 2，存量档案永久豁免）" na
elif [[ ! -f "$bug_log_file" ]]; then
  report OK G9 "缺陷逃逸闭合" "N/A（无 08-Bug修复记录.md）" na
else
  plan_escape_schema="$(yaml_scalar bug_escape_schema_version "$plan_file")"
  buglog_escape_schema="$(buglog_escape_schema_version "$bug_log_file")"
  if [[ "$plan_escape_schema" != "1" && "$buglog_escape_schema" != "1" ]]; then
    report OK G9 "缺陷逃逸闭合" "N/A（未声明 bug_escape_schema_version: 1，存量 v2 档案永久豁免）" na
  else
    script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    escape_analyzer="$script_dir/defect-escape-report.sh"
    if [[ ! -x "$escape_analyzer" ]]; then
      report FAIL G9 "缺陷逃逸闭合" "基础设施失败：defect-escape-report.sh 缺失或不可执行"
      fails="$fails G9"
    elif ! command -v jq >/dev/null 2>&1; then
      report FAIL G9 "缺陷逃逸闭合" "基础设施失败：缺少 jq"
      fails="$fails G9"
    elif ! g9_report_json="$("$escape_analyzer" --file "$bug_log_file" --json 2>/dev/null)"; then
      report FAIL G9 "缺陷逃逸闭合" "基础设施失败：defect-escape-report.sh 执行异常"
      fails="$fails G9"
    elif ! jq -e 'type == "object" and (.total_bugs | type == "number" and floor == .) and (.entries | type == "array") and (.unclosed_hooks | type == "array") and (.invalid_entries | type == "array")' <<<"$g9_report_json" >/dev/null 2>&1; then
      report FAIL G9 "缺陷逃逸闭合" "基础设施失败：defect-escape-report.sh 返回非法 JSON 或关键字段类型异常"
      fails="$fails G9"
    elif [[ "$buglog_escape_schema" == "1" ]] && ! jq -e '.bug_escape_schema_version == 1' <<<"$g9_report_json" >/dev/null 2>&1; then
      report FAIL G9 "缺陷逃逸闭合" "基础设施失败：defect-escape-report.sh 解析 bug_escape_schema_version 与门禁前置识别不一致"
      fails="$fails G9"
    else
      g9_total="$(jq -r '.total_bugs' <<<"$g9_report_json")"
      if [[ "$g9_total" -eq 0 ]]; then
        report OK G9 "缺陷逃逸闭合" "N/A（无已确认 Bug 条目）" na
      else
        g9_violations="$(jq -r '[(.unclosed_hooks[]?.bug_id), (.invalid_entries[]?.bug_id), (.entries[]? | select(.classification == "legacy_untagged") | .bug_id)] | unique | join(", ")' <<<"$g9_report_json")"
        if [[ -z "$g9_violations" ]]; then
          g9_closed="$(jq -r '[.entries[]? | select(.classification == "escaped_closed")] | length' <<<"$g9_report_json")"
          g9_dev="$(jq -r '[.entries[]? | select(.classification == "dev_exempt")] | length' <<<"$g9_report_json")"
          report OK G9 "缺陷逃逸闭合" "已校验 ${g9_total} 条 Bug（${g9_closed} 条逃逸缺陷全部闭合，${g9_dev} 条 DEV 自测免填）"
        elif [[ "$strict_escape" -eq 1 ]]; then
          report FAIL G9 "缺陷逃逸闭合" "存在未闭环或非法逃逸记录（${g9_violations}）"
          fails="$fails G9"
        else
          report WARN G9 "缺陷逃逸闭合" "存在未闭环或非法逃逸记录（${g9_violations}）（过渡期 WARN，可传 --strict-escape 启用阻断）"
          mark_warn G9
        fi
      fi
    fi
  fi
fi

# ---------- 定级一致性 WARN 检查（仅提示，不阻断） ----------
tier_upper="$(printf '%s' "$workflow_tier" | tr '[:lower:]' '[:upper:]')"
impact_upper="$(yaml_scalar impact "$plan_file" | tr '[:lower:]' '[:upper:]')"
complexity_upper="$(yaml_scalar complexity "$plan_file" | tr '[:lower:]' '[:upper:]')"
if [[ "$tier_upper" == "FULL" && ( -n "$impact_upper" || -n "$complexity_upper" ) ]]; then
  if [[ "$impact_upper" != "I3" || "$complexity_upper" != "L3" ]]; then
    report WARN TIER "定级一致性" "[WARN] workflow_tier=FULL 但 impact=${impact_upper:-none}/complexity=${complexity_upper:-none} 非 I3+L3，疑似过度升档，请复核定级依据"
    mark_warn TIER
  fi
fi
if [[ "$tier_upper" == "LIGHT" ]]; then
  if echo "$diff_files" | grep -qE '(Mapper\.xml|\.sql)$' || [[ $ddl_hit -eq 1 ]]; then
    report WARN TIER "定级一致性" "[WARN] workflow_tier=LIGHT 但变更触及 Mapper.xml 或 .sql 文件，请确认是否需升级为 STANDARD/FULL"
    mark_warn TIER
  fi
fi

emit_gate_checked_event() {
  local overall="$1" exit_code="$2"
  [[ "$emit_events" -eq 1 ]] || return 0
  local emitter="$SCRIPT_DIR/emit-event.sh"
  if [[ ! -x "$emitter" ]]; then
    echo "WARN: emit-event failed (missing executable $emitter)" >&2
    return 0
  fi

  local sha=""
  if [[ -n "$repo" ]]; then
    sha="$(git -C "$repo" rev-parse --short HEAD 2>/dev/null || true)"
  fi
  if [[ -z "$sha" ]]; then
    sha="$(git -C "$task_dir" rev-parse --short HEAD 2>/dev/null || true)"
  fi

  local payload_json
  payload_json="$(python3 - \
    "$gate_state_G1" "$gate_state_G2" "$gate_state_G4" "$gate_state_G5" \
    "$gate_state_G6" "$gate_state_G7" "$gate_state_G8" "$gate_state_G9" \
    "$warns" "$fails" "$plugin_states_file" <<'PY' 2>/dev/null || true
import json, sys
g1, g2, g4, g5, g6, g7, g8, g9, warns_raw, fails_raw, pfile = sys.argv[1:12]
warns = list(dict.fromkeys(w for w in warns_raw.split() if w))
fails = list(dict.fromkeys(f for f in fails_raw.split() if f))
allowed_states = {"ok", "na", "warn", "fail"}
plugins = {}
with open(pfile, encoding="utf-8") as fh:
    for line in fh:
        line = line.rstrip("\n")
        if not line:
            continue
        k, state = line.split("\t", 1)
        assert state in allowed_states, f"invalid plugin state: {state!r}"
        plugins[k] = state
print(json.dumps({
    "has_warn": len(warns) > 0,
    "gates": {
        "G1": g1,
        "G2": g2,
        "G4": g4,
        "G5": g5,
        "G6": g6,
        "G7": g7,
        "G8": g8,
        "G9": g9,
    },
    "plugins": plugins,
    "warns": warns,
    "fails": fails,
}, ensure_ascii=False, separators=(",", ":")))
PY
)"
  if [[ -z "$payload_json" ]]; then
    echo "WARN: emit-event failed (failed to serialize gate_checked payload)" >&2
    return 0
  fi

  local rc=0
  set +e
  "$emitter" \
    --task-dir "$task_dir" \
    --event gate_checked \
    --overall "$overall" \
    --exit-code "$exit_code" \
    --strict-escape "$strict_escape" \
    --sha "$sha" \
    --payload-json "$payload_json" >/dev/null
  rc=$?
  set -e
  if [[ "$rc" -ne 0 ]]; then
    echo "WARN: emit-event failed (rc=$rc)" >&2
  fi
  return 0
}

# ---------- 汇总 ----------
if [[ -n "$fails" ]]; then
  emit_gate_checked_event "fail" 5
  echo "" >&2
  echo "ERROR: 门禁证据缺失（阻断）:$fails —— 按 standard-full-lifecycle.md DESIGN/DEV/TEST/CLOSE 门禁补齐后再转换状态" >&2
  exit 5
fi
emit_gate_checked_event "pass" 0
if [[ -n "$warns" ]]; then
  echo "PASS(with WARN:$warns)"
else
  echo "PASS: 全部门禁证据齐备"
fi
exit 0
