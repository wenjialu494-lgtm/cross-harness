#!/usr/bin/env bash
# validate-stage.sh — 阶段切换强制校验
# 用法: validate-stage.sh <task_dir> <target_stage>
# 退出码: 0=通过 2=前置条件不满足 3=task_plan.md 缺失或格式错误
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=_config.sh
source "$SCRIPT_DIR/_config.sh"

task_dir="${1:-}"
target_stage="${2:-}"

if [[ -z "$task_dir" || -z "$target_stage" ]]; then
  echo "Usage: validate-stage.sh <task_dir> <target_stage>" >&2
  exit 2
fi

plan_file="$task_dir/task_plan.md"

if [[ ! -f "$plan_file" ]]; then
  echo "ERROR: task_plan.md not found in $task_dir" >&2
  exit 3
fi

cross_harness_load_config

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

# 从 task_plan.md 提取当前阶段、层级和各 step 状态
current_stage="$(yaml_scalar current_stage "$plan_file")"
current_step="$(yaml_scalar current_step "$plan_file")"
workflow_tier="$(yaml_scalar workflow_tier "$plan_file" | tr '[:lower:]' '[:upper:]')"
[[ -n "$workflow_tier" ]] || workflow_tier="FULL"

if [[ -z "$current_stage" ]]; then
  echo "ERROR: cannot parse current_stage from $plan_file" >&2
  exit 3
fi

find_gates_manifest() {
  local task_id candidate
  task_id="$(yaml_scalar task_id "$plan_file")"
  for candidate in \
    "$task_dir/evidence/gates.json" \
    "${task_id:+$task_dir/outputs/$task_id/evidence/gates.json}" \
    "${task_id:+$PWD/outputs/$task_id/evidence/gates.json}"; do
    [[ -n "$candidate" && -f "$candidate" ]] && {
      printf '%s' "$candidate"
      return 0
    }
  done
  return 1
}

# 检查某个 step 是否 completed
step_completed() {
  local step_id="$1"
  grep -q "^  ${step_id}: { status: completed" "$plan_file"
}

# 检查文件是否存在
file_exists() {
  [[ -f "$task_dir/$1" ]]
}

# 设计评审双方的 provider 跟随配置（CROSS_HARNESS_PROVIDER_*，默认 spec=claude / design-reviewer=codex），
# 模型集合取各自 provider 在 requirements 档的 primary/fallback/escalation。
capitalize() {
  printf '%s' "$1" | awk '{print toupper(substr($0,1,1)) substr($0,2)}'
}

provider_has_requirements_models() {
  local provider="$1" primary fallback escalation
  primary="$(cross_harness_model "$provider" requirements)"
  if [[ "${CROSS_HARNESS_ACTIVE_PROFILE_MODE:-0}" == "1" ]]; then
    [[ -n "$primary" ]]
    return
  fi
  fallback="$(cross_harness_fallback_model "$provider" requirements)"
  escalation="$(cross_harness_escalation_model "$provider" requirements)"
  [[ -n "$primary$fallback$escalation" ]]
}

missing_requirements_models_error() {
  local rp="$1" ap="$2"
  if [[ "${CROSS_HARNESS_ACTIVE_PROFILE_MODE:-0}" == "1" ]]; then
    echo "ERROR: missing requirements models in active profile (${CROSS_HARNESS_CONFIG_FILE:-active-profile}). Fill CROSS_HARNESS_${rp}_MODEL_REQUIREMENTS and CROSS_HARNESS_${ap}_MODEL_REQUIREMENTS." >&2
  else
    echo "ERROR: missing requirements models. Copy $(cross_harness_config_template) to ~/.cross-harness/config.env (or set \$CROSS_HARNESS_CONFIG), then fill CROSS_HARNESS_${rp}_MODEL_REQUIREMENTS and CROSS_HARNESS_${ap}_MODEL_REQUIREMENTS." >&2
  fi
}

model_matches_provider_requirements() {
  local provider="$1" model="$2" primary fallback escalation
  [[ -n "$model" ]] || return 1
  primary="$(cross_harness_model "$provider" requirements)"
  fallback="$(cross_harness_fallback_model "$provider" requirements)"
  escalation="$(cross_harness_escalation_model "$provider" requirements)"
  [[ ( -n "$primary" && "$model" == "$primary" ) || ( -n "$fallback" && "$model" == "$fallback" ) || ( -n "$escalation" && "$model" == "$escalation" ) ]]
}

provider_in_author_providers() {
  local target="$1" ap
  for ap in "${author_providers[@]}"; do
    [[ "$ap" == "$target" ]] && return 0
  done
  return 1
}

join_author_providers_csv() {
  local out="" ap
  for ap in "${author_providers[@]}"; do
    out="${out:+$out, }$ap"
  done
  printf '%s' "$out"
}

wrong_author_provider_error() {
  local rec_provider="$1"
  if [[ ${#author_providers[@]} -eq 1 ]]; then
    echo "ERROR: recorded design author provider '$rec_provider' does not match the configured spec provider '${author_providers[0]}'." >&2
  else
    echo "ERROR: recorded design author provider '$rec_provider' does not match any configured design author provider ($(join_author_providers_csv))." >&2
  fi
}

load_design_review_context() {
  local author_providers_raw _ap rp ap_upper has_any_author_model=0
  reviewer_provider="$(cross_harness_effective_role_provider design-reviewer requirements || true)"
  if [[ -z "$reviewer_provider" ]]; then
    echo "ERROR: missing CROSS_HARNESS_PROVIDER_DESIGN_REVIEWER (or CROSS_HARNESS_PROVIDER_DESIGN_REVIEWER_REQUIREMENTS) in active profile (${CROSS_HARNESS_CONFIG_FILE:-active-profile})." >&2
    return 1
  fi
  author_providers_raw="$(cross_harness_design_author_providers requirements || true)"
  if [[ -z "$author_providers_raw" ]]; then
    echo "ERROR: missing CROSS_HARNESS_PROVIDER_SPEC (or REQUIREMENTS/DESIGNER) in active profile (${CROSS_HARNESS_CONFIG_FILE:-active-profile})." >&2
    return 1
  fi
  author_providers=()
  while IFS= read -r _ap; do
    [[ -n "$_ap" ]] && author_providers+=("$_ap")
  done <<<"$author_providers_raw"
  rp="$(printf '%s' "$reviewer_provider" | tr '[:lower:]' '[:upper:]')"
  ap_upper="$(printf '%s' "${author_providers[0]}" | tr '[:lower:]' '[:upper:]')"
  if ! provider_has_requirements_models "$reviewer_provider"; then
    missing_requirements_models_error "$rp" "$ap_upper"
    return 1
  fi
  for _ap in "${author_providers[@]}"; do
    if provider_has_requirements_models "$_ap"; then
      has_any_author_model=1
      break
    fi
  done
  if [[ "$has_any_author_model" -eq 0 ]]; then
    missing_requirements_models_error "$rp" "$ap_upper"
    return 1
  fi
}

# 检查设计评审结论：优先读结构化 gates.json(.design_review)，缺省降级读 06-过程记录.md
# 普通 STANDARD 允许用户直接确认跳过 Codex 设计评审；FULL 及 I3/L3 高风险 STANDARD 必须跨族模型 PASS。
review_passed() {
  local record="$task_dir/06-过程记录.md"
  local gates_file="" status user_confirmed
  local impact complexity needs_cross_family=0
  local reviewer_provider="" rec_reviewer_provider="" rec_author_provider=""
  local -a author_providers=()
  local line record_reviewer record_author
  [[ -f "$record" ]] || record="$task_dir/05-过程记录.md"

  impact="$(yaml_scalar impact "$plan_file" | tr '[:lower:]' '[:upper:]')"
  complexity="$(yaml_scalar complexity "$plan_file" | tr '[:lower:]' '[:upper:]')"
  if [[ "$impact" == "I3" || "$complexity" == "L3" ]]; then
    needs_cross_family=1
  fi

  gates_file="$(find_gates_manifest || true)"
  if [[ -n "$gates_file" ]] && jq -e '.design_review | type == "object"' "$gates_file" >/dev/null 2>&1; then
    status="$(jq -r '.design_review.status // ""' "$gates_file" | tr '[:upper:]' '[:lower:]')"
    user_confirmed="$(jq -r '.design_review.user_confirmed // false' "$gates_file")"
    if [[ "$status" == "skipped" ]]; then
      if [[ $needs_cross_family -eq 1 ]]; then
        echo "ERROR: impact=${impact:-none}/complexity=${complexity:-none} requires formal design/fix-plan review (status=pass); design_review.status=skipped is not allowed." >&2
        return 1
      fi
      if [[ "$workflow_tier" == "STANDARD" && "$user_confirmed" == "true" ]]; then
        return 0
      fi
      echo "ERROR: design_review.status=skipped is only allowed for STANDARD with user_confirmed=true (workflow_tier=$workflow_tier)." >&2
      return 1
    fi
    if [[ "$status" != "pass" ]]; then
      echo "ERROR: gates.json design_review.status must be 'pass' (got '$status')." >&2
      return 1
    fi
    load_design_review_context || return 1
    record_reviewer="$(jq -r '.design_review.reviewer_model // ""' "$gates_file")"
    record_author="$(jq -r '.design_review.author_model // ""' "$gates_file")"
    rec_reviewer_provider="$(jq -r '.design_review.reviewer_provider // ""' "$gates_file" | tr '[:upper:]' '[:lower:]')"
    rec_author_provider="$(jq -r '.design_review.author_provider // ""' "$gates_file" | tr '[:upper:]' '[:lower:]')"
    if [[ -z "$record_reviewer" || -z "$record_author" ]]; then
      echo "ERROR: gates.json design_review requires reviewer_model and author_model." >&2
      return 1
    fi
    if [[ -n "$rec_reviewer_provider" && "$rec_reviewer_provider" != "$reviewer_provider" ]]; then
      echo "ERROR: recorded design reviewer provider '$rec_reviewer_provider' does not match the configured design-reviewer provider '$reviewer_provider'." >&2
      return 1
    fi
    if [[ -n "$rec_author_provider" ]] && ! provider_in_author_providers "$rec_author_provider"; then
      wrong_author_provider_error "$rec_author_provider"
      return 1
    fi
    if [[ "$record_reviewer" == "$record_author" ]]; then
      echo "ERROR: design review requires different cross-family models; reviewer and author recorded the same model '$record_reviewer'." >&2
      return 1
    fi
    if ! model_matches_provider_requirements "$reviewer_provider" "$record_reviewer"; then
      echo "ERROR: recorded $(capitalize "$reviewer_provider") reviewer '$record_reviewer' is not the configured requirements primary/fallback/escalation model." >&2
      return 1
    fi
    if [[ -n "$rec_author_provider" ]]; then
      if ! provider_has_requirements_models "$rec_author_provider"; then
        missing_requirements_models_error "$(printf '%s' "$reviewer_provider" | tr '[:lower:]' '[:upper:]')" "$(printf '%s' "$rec_author_provider" | tr '[:lower:]' '[:upper:]')"
        return 1
      fi
      if ! model_matches_provider_requirements "$rec_author_provider" "$record_author"; then
        echo "ERROR: recorded $(capitalize "$rec_author_provider") author '$record_author' is not the configured requirements primary/fallback/escalation model." >&2
        return 1
      fi
    else
      local matched_author="" ap_candidate
      for ap_candidate in "${author_providers[@]}"; do
        if provider_has_requirements_models "$ap_candidate" && model_matches_provider_requirements "$ap_candidate" "$record_author"; then
          matched_author="$ap_candidate"
          break
        fi
      done
      if [[ -z "$matched_author" ]]; then
        if [[ ${#author_providers[@]} -eq 1 ]]; then
          echo "ERROR: recorded $(capitalize "${author_providers[0]}") author '$record_author' is not the configured requirements primary/fallback/escalation model." >&2
        else
          echo "ERROR: recorded author '$record_author' is not the configured requirements primary/fallback/escalation model for any assigned design author provider ($(join_author_providers_csv))." >&2
        fi
        return 1
      fi
    fi
    return 0
  fi

  # 普通 STANDARD 且非 I3/L3、无 Codex 评审行时，允许以 06-过程记录.md 中的用户直接确认放行
  if [[ "$workflow_tier" == "STANDARD" && $needs_cross_family -eq 0 ]] && grep -Eq '用户确认.*(跳过|直接进入|设计|用例)' "$record" 2>/dev/null; then
    return 0
  fi

  load_design_review_context || return 1
  # Record line: 第N轮 | 设计评审 | 评审人 <Provider>/<model> | 作者 <Provider>/<model> | PASS
  line="$(grep -E '^[[:space:]]*-?[[:space:]]*第[0-9]+轮[[:space:]]*\|[[:space:]]*设计评审[[:space:]]*\|[[:space:]]*评审人[[:space:]]+[A-Za-z][A-Za-z0-9]*/[^|]+[[:space:]]*\|[[:space:]]*作者[[:space:]]+[A-Za-z][A-Za-z0-9]*/[^|]+[[:space:]]*\|[[:space:]]*PASS' "$record" 2>/dev/null | tail -n 1 || true)"
  [[ -n "$line" ]] || return 1
  record_reviewer="$(printf '%s\n' "$line" | sed -E 's/.*评审人[[:space:]]+[A-Za-z][A-Za-z0-9]*\/([^|[:space:]]+).*/\1/')"
  record_author="$(printf '%s\n' "$line" | sed -E 's/.*作者[[:space:]]+[A-Za-z][A-Za-z0-9]*\/([^|[:space:]]+).*/\1/')"
  rec_reviewer_provider="$(printf '%s\n' "$line" | sed -E 's/.*评审人[[:space:]]+([A-Za-z][A-Za-z0-9]*)\/.*/\1/' | tr '[:upper:]' '[:lower:]')"
  rec_author_provider="$(printf '%s\n' "$line" | sed -E 's/.*作者[[:space:]]+([A-Za-z][A-Za-z0-9]*)\/.*/\1/' | tr '[:upper:]' '[:lower:]')"
  if [[ "$rec_reviewer_provider" != "$reviewer_provider" ]]; then
    echo "ERROR: recorded design reviewer provider '$rec_reviewer_provider' does not match the configured design-reviewer provider '$reviewer_provider'." >&2
    return 1
  fi
  if ! provider_in_author_providers "$rec_author_provider"; then
    wrong_author_provider_error "$rec_author_provider"
    return 1
  fi
  if [[ "$record_reviewer" == "$record_author" ]]; then
    echo "ERROR: design review requires different cross-family models; reviewer and author recorded the same model '$record_reviewer'." >&2
    return 1
  fi
  if ! provider_has_requirements_models "$rec_author_provider"; then
    missing_requirements_models_error "$(printf '%s' "$reviewer_provider" | tr '[:lower:]' '[:upper:]')" "$(printf '%s' "$rec_author_provider" | tr '[:lower:]' '[:upper:]')"
    return 1
  fi
  if ! model_matches_provider_requirements "$reviewer_provider" "$record_reviewer"; then
    echo "ERROR: recorded $(capitalize "$reviewer_provider") reviewer '$record_reviewer' is not the configured requirements primary/fallback/escalation model." >&2
    return 1
  fi
  if ! model_matches_provider_requirements "$rec_author_provider" "$record_author"; then
    echo "ERROR: recorded $(capitalize "$rec_author_provider") author '$record_author' is not the configured requirements primary/fallback/escalation model." >&2
    return 1
  fi
  return 0
}

# MCP 状态核验（2026-09-28 强化）：task_plan.current_stage 必须与看板 status 按映射表一致，否则 exit 4
# 阶段→status 映射与 cross-harness/references/standard-full-lifecycle.md「Stage Status Mapping」保持一致
expected_mcp_status() {
  case "$1" in
    INIT)   echo "todo" ;;
    REQ|DESIGN|REVIEW) echo "design_in_progress" ;;
    PLAN)   echo "design_done" ;;
    DEV)    echo "in_progress" ;;
    TEST|CLOSE) echo "in_progress|pending_acceptance" ;;  # DEV/TEST 完成后可先转 pending_acceptance，CLOSE 完成才 done
    *)      echo "" ;;
  esac
}

mcp_status_matches() {
  local actual="$1" allowed="$2" item
  IFS='|' read -r -a _allowed_items <<<"$allowed"
  for item in "${_allowed_items[@]}"; do
    [[ "$actual" == "$item" ]] && return 0
  done
  return 1
}

check_mcp_status() {
  local plan="$1" stage="$2"
  local ws code token base actual expected
  ws="$(yaml_scalar workspace_id "$plan")"
  code="$(yaml_scalar task_id "$plan")"
  expected=$(expected_mcp_status "$stage")
  # 信息不全或未定义映射时降级跳过（不误伤老档案），但在输出中提示
  if [[ -z "$ws" || -z "$code" || -z "$expected" ]]; then
    echo "WARN: task_plan 缺 workspace_id/task_id 或阶段无映射，跳过 MCP 状态核验（建议补 workspace_id 字段）" >&2
    return 0
  fi
  token=$(python3 -c "import json,os;print(json.load(open(os.path.expanduser('~/.claude.json')))['mcpServers']['project-dashboard']['env']['PROJECT_DASHBOARD_MCP_TOKEN'])" 2>/dev/null || true)
  base=$(python3 -c "import json,os;print(json.load(open(os.path.expanduser('~/.claude.json')))['mcpServers']['project-dashboard']['env'].get('PROJECT_DASHBOARD_MCP_BASE_URL','http://127.0.0.1:9182'))" 2>/dev/null || true)
  if [[ -z "$token" ]]; then
    echo "WARN: 无法读取 dashboard token，跳过 MCP 状态核验" >&2
    return 0
  fi
  actual=$(curl -s -m 10 -H "Authorization: Bearer $token" "$base/api/tasks?code=$code&workspace_id=$ws" 2>/dev/null | python3 -c "
import sys, json
try:
    d = json.load(sys.stdin)
    t = d[0] if isinstance(d, list) and d else d
    print(t.get('status', ''))
except Exception:
    print('')" 2>/dev/null)
  if [[ -z "$actual" ]]; then
    echo "WARN: dashboard 查询失败（服务不可达？），跳过 MCP 状态核验" >&2
    return 0
  fi
  if ! mcp_status_matches "$actual" "$expected"; then
    echo "ERROR: MCP 状态不一致——task_plan.current_stage=${stage} 期望看板 status=${expected}，实际=${actual}。先通过 project-dashboard MCP update_task 同步状态再转换阶段（Stage Status Mapping，2026-09-28 整改）" >&2
    exit 4
  fi
}

# 阶段顺序（bash 3.2 兼容，不用关联数组）
stage_order() {
  case "$1" in
    INIT)   echo 1 ;;
    REQ)    echo 2 ;;
    DESIGN) echo 3 ;;
    REVIEW) echo 4 ;;
    PLAN)   echo 5 ;;
    DEV)    echo 6 ;;
    TEST)   echo 7 ;;
    CLOSE)  echo 8 ;;
    *)      echo 0 ;;
  esac
}

current_order=$(stage_order "$current_stage")
target_order=$(stage_order "$target_stage")

if [[ $target_order -le $current_order ]]; then
  echo "ERROR: cannot move from $current_stage to $target_stage (backward or same stage)" >&2
  exit 2
fi

# MCP 状态核验：当前阶段与看板一致性（exit 4）
check_mcp_status "$plan_file" "$current_stage"

# 逐阶段校验前置条件
case "$target_stage" in
  REQ)
    # REQ 前置: INIT 完成（STANDARD 轻量档不强求独立拆出 00-需求原文片段.md）
    if ! step_completed "INIT.1"; then
      echo "ERROR: REQ requires INIT.1 completed" >&2
      exit 2
    fi
    if [[ "$workflow_tier" != "STANDARD" ]] && ! file_exists "00-需求原文片段.md"; then
      echo "ERROR: INIT requires 00-需求原文片段.md (从权威需归逐字裁剪)" >&2
      exit 2
    fi
    ;;

  DESIGN)
    # DESIGN 前置: REQ 阶段边界完成（STANDARD 轻量档允许需求/边界并入 03-开发设计.md）
    if ! step_completed "REQ.1"; then
      echo "ERROR: DESIGN requires REQ.1 completed (current_stage=$current_stage)" >&2
      exit 2
    fi
    if [[ "$workflow_tier" != "STANDARD" ]]; then
      if ! file_exists "01-需求理解.md"; then
        echo "ERROR: DESIGN requires 01-需求理解.md (需求消化产物，非原文复读)" >&2
        exit 2
      fi
      if ! file_exists "02-边界与范围约束.md"; then
        echo "ERROR: DESIGN requires 02-边界与范围约束.md" >&2
        exit 2
      fi
    fi
    ;;

  REVIEW)
    # REVIEW 前置: DESIGN 完成 + 设计文档存在
    if ! step_completed "DESIGN.1"; then
      echo "ERROR: REVIEW requires DESIGN.1 completed" >&2
      exit 2
    fi
    if ! file_exists "03-开发设计.md"; then
      echo "ERROR: REVIEW requires 03-开发设计.md" >&2
      exit 2
    fi
    ;;

  PLAN)
    # PLAN 前置: REVIEW PASS
    if ! review_passed; then
      echo "ERROR: PLAN requires a design-review PASS line in 06-过程记录.md (legacy: 05-过程记录.md) whose reviewer (design-reviewer provider, default Codex) and author (spec provider, default Claude) models match configuration and differ." >&2
      exit 2
    fi
    ;;

  DEV)
    # DEV 前置: PLAN 完成 + 用户批准
    if ! step_completed "PLAN.1"; then
      echo "ERROR: DEV requires PLAN.1 completed" >&2
      exit 2
    fi
    # STANDARD 裁剪：05 可并入 03-设计末节"实施步骤"（改动面<5文件时）
    if ! file_exists "05-实施计划.md" && ! file_exists "04-实施计划.md" && ! grep -q "实施步骤" "$task_dir/03-开发设计.md" 2>/dev/null; then
      echo "ERROR: DEV requires 05-实施计划.md（legacy: 04-实施计划.md；或 03-开发设计.md 末节含'实施步骤'，STANDARD 小任务裁剪）" >&2
      exit 2
    fi
    ;;

  TEST)
    # TEST 前置: DEV 完成
    if ! step_completed "DEV.1"; then
      echo "ERROR: TEST requires DEV.1 completed" >&2
      exit 2
    fi
    ;;

  CLOSE)
    # CLOSE 前置: TEST 完成
    if ! step_completed "TEST.1"; then
      echo "ERROR: CLOSE requires TEST.1 completed" >&2
      exit 2
    fi
    ;;
esac

echo "OK: transition $current_stage -> $target_stage allowed"
exit 0
