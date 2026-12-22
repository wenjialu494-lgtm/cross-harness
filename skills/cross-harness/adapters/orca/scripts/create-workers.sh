#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=_config.sh
source "$SCRIPT_DIR/_config.sh"

usage() {
  cat <<'EOF'
Usage: create-workers.sh [options]

Options:
  --worktree <selector>       Orca worktree selector (default: active)
  --profile <name>            requirements|diagnosis|standard|full|critical|records (default: standard)
  --roles <roles>             spec|requirements|designer|design-reviewer|diagnosis|implementer|reviewer|validator|both
                              spec = Spec Worker (REQ+DESIGN; requirements/designer kept as aliases)
                              validator = independent black-box runtime/UI verification worker
                              both = implementer + reviewer (default: both)
  --provider <role>=<name>    Run <role> on provider <name> for this launch (repeatable).
                              Overrides CROSS_HARNESS_PROVIDER_<ROLE>[_<PROFILE>] from config.
                              Built-in defaults: spec/requirements/designer/diagnosis/reviewer/validator=claude,
                              design-reviewer/implementer=codex. Any providers/<name>.sh plugin works
                              (built-ins: codex, claude, antigravity; user plugins in
                              ~/.cross-harness/providers/<name>.sh or $CROSS_HARNESS_PROVIDER_DIR).
  --list-providers            List discoverable providers with their model family and exit
  --allow-same-family         Allow implementer/reviewer (or spec/design-reviewer) on the same model
                              family. Cross-family review is the default and violating it is an error.
  --same-family-reason <text> Required with --allow-same-family so the exception can be recorded
  --<provider>-model <model>  Optional model override for that provider (e.g. --codex-model)
  --<provider>-effort <level> Override that provider's profile effort (e.g. --claude-effort)
  --<provider>-command <cmd>  Override the generated launch command of that provider
  --allow-downgrade           Explicitly select the configured fallback models
  --downgrade-reason <text>   Required reason when --allow-downgrade selects fallbacks
  --escalate                  Explicitly select configured escalation model/effort (mutually exclusive with --allow-downgrade)
  --escalation-reason <text>  Required reason when --escalate upgrades model or effort
  --skip-preflight            Skip model existence checks for a real launch
  --print-resolution          Explicitly enable resolved role/model/effort/source lines (default: on)
  --claude-permission-mode <mode>
                              Claude permission mode (default: dontAsk)
  --claude-allowed-tools <csv>
                              Override the bounded Claude worker tool allowlist
  --scope-file <path>         Enable the PreToolUse scope guard for the worker (claude, antigravity):
                              a .orca-scope.json already placed in the worker's worktree
                              ({"allowed": [...]}). Out-of-scope writes are hard-blocked, not merely
                              reviewed later.
  --no-commit                 Same-worktree concurrent write mode: disable worker git add/commit
                              (antigravity sets ORCA_WORKER_NO_COMMIT=1; claude omits git add/commit
                              from implementer allowlist). Supervisor stages & commits sequentially.
  --cwd <dir>                 Working directory for worker execution (pre-trusted; injects -C for Codex and cd for Claude)
  --timeout-ms <n>            Worker startup timeout (default: 60000)
  --task-dir <dir>            Optional task directory for emitting worker_created events (fallback: CROSS_HARNESS_TASK_DIR)
  --task-id <id>              Optional task ID override for emitted events
  --stage <stage>             Optional lifecycle stage override for emitted events
  --dry-run                   Print the resolved profile and commands without starting workers

Model mappings are required for every worker the selected role creates:
CROSS_HARNESS_<PROVIDER>_MODEL_<PROFILE>, CROSS_HARNESS_<PROVIDER>_FALLBACK_MODEL_<PROFILE>,
CROSS_HARNESS_<PROVIDER>_EFFORT_<PROFILE>, and optional
CROSS_HARNESS_<PROVIDER>_ESCALATION_MODEL_<PROFILE> / CROSS_HARNESS_<PROVIDER>_ESCALATION_EFFORT_<PROFILE>.
Configuration is resolved from ~/.cross-harness/profiles/<name>.env as the sole
role/model file when ~/.cross-harness/active-profile exists (no stacking from
config.env, ./.cross-harness.env, or ambient env; CROSS_HARNESS_CONFIG
temporarily overrides the file without changing active-profile, and implicit
role/effort defaults are disabled). Without active-profile, configuration is
resolved key by key from $CROSS_HARNESS_CONFIG, then ./.cross-harness.env,
then ~/.cross-harness/config.env, then ambient CROSS_HARNESS_* variables.
Explicit --<provider>-model flags override every file and environment source. Missing
models fail before any terminal is created. The main-session model is selected
by the host session and is not a worker configuration key.

Model choice follows the preferred/fallback/escalation rules in cross-harness-orca/SKILL.md.
Fallback never triggers automatically: use --allow-downgrade with
--downgrade-reason <text>, and effort must be high on every provider. A
configured fallback model is only used with that explicit opt-in. Escalation never
triggers automatically either: use --escalate with
--escalation-reason <text> to apply configured escalation model and/or effort.
Record who/round/reason in 06-过程记录.md. Selected models are checked
only for real launches. Configure CROSS_HARNESS_CODEX_MODEL_LIST_CMD and/or
CROSS_HARNESS_CLAUDE_MODEL_LIST_CMD or CROSS_HARNESS_CLAUDE_MODEL_PROBE_CMD to
enable preflight; checks are bounded by CROSS_HARNESS_PREFLIGHT_TIMEOUT (default 10s).
--dry-run skips preflight entirely.
EOF
}

worktree="active"
profile="standard"
roles="both"
claude_permission_mode="dontAsk"
scope_file=""
no_commit="0"
claude_allowed_tools=""
cwd=""
timeout_ms="60000"
dry_run="0"
allow_downgrade="0"
print_resolution="1"
downgrade_reason=""
escalate="0"
escalation_reason=""
skip_preflight="0"
list_providers="0"
allow_same_family="0"
same_family_reason=""
task_dir="${CROSS_HARNESS_TASK_DIR:-}"
event_task_id=""
event_stage=""
preflight_timeout="${CROSS_HARNESS_PREFLIGHT_TIMEOUT:-10}"
provider_cli_overrides=()

# Per-provider CLI overrides live in dynamically named variables
# (model_cli_<p>, effort_cli_<p>, command_cli_<p>) because the provider set is open-ended.
set_provider_cli() {
  local kind="$1" provider="$2" value="$3"
  printf -v "${kind}_cli_${provider}" '%s' "$value"
}

get_provider_cli() {
  local kind="$1" provider="$2" name
  name="${kind}_cli_${provider}"
  printf '%s' "${!name:-}"
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --worktree) worktree="$2"; shift 2 ;;
    --profile) profile="$2"; shift 2 ;;
    --roles) roles="$2"; shift 2 ;;
    --provider)
      [[ "${2:-}" =~ ^[a-z-]+=[a-z][a-z0-9]*$ ]] || { echo "Invalid --provider value (expected <role>=<provider>): ${2:-}" >&2; exit 2; }
      provider_cli_overrides+=("$2"); shift 2 ;;
    --list-providers) list_providers="1"; shift ;;
    --allow-same-family) allow_same_family="1"; shift ;;
    --same-family-reason) same_family_reason="$2"; shift 2 ;;
    --allow-downgrade) allow_downgrade="1"; shift ;;
    --downgrade-reason) downgrade_reason="$2"; shift 2 ;;
    --escalate) escalate="1"; shift ;;
    --escalation-reason) escalation_reason="$2"; shift 2 ;;
    --skip-preflight) skip_preflight="1"; shift ;;
    --print-resolution) print_resolution="1"; shift ;;
    --claude-permission-mode) claude_permission_mode="$2"; shift 2 ;;
    --claude-allowed-tools) claude_allowed_tools="$2"; shift 2 ;;
    --scope-file) scope_file="$2"; shift 2 ;;
    --no-commit) no_commit="1"; shift ;;
    --cwd) cwd="$2"; shift 2 ;;
    --timeout-ms) timeout_ms="$2"; shift 2 ;;
    --task-dir) [[ $# -ge 2 ]] || { echo "missing value for --task-dir" >&2; exit 2; }; task_dir="$2"; shift 2 ;;
    --task-id) [[ $# -ge 2 ]] || { echo "missing value for --task-id" >&2; exit 2; }; event_task_id="$2"; shift 2 ;;
    --stage) [[ $# -ge 2 ]] || { echo "missing value for --stage" >&2; exit 2; }; event_stage="$2"; shift 2 ;;
    --dry-run) dry_run="1"; shift ;;
    --help|-h) usage; exit 0 ;;
    --[a-z]*-model|--[a-z]*-effort|--[a-z]*-command)
      _flag="${1#--}"
      _kind="${_flag##*-}"
      _provider="${_flag%-*}"
      [[ "$_provider" =~ ^[a-z][a-z0-9]*$ ]] || { echo "Unknown argument: $1" >&2; usage >&2; exit 2; }
      set_provider_cli "$_kind" "$_provider" "${2:?missing value for $1}"
      shift 2 ;;
    *) echo "Unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
done

command -v python3 >/dev/null 2>&1 || { echo "python3 is not on PATH" >&2; exit 1; }
[[ "$preflight_timeout" =~ ^[1-9][0-9]*$ ]] || { echo "Invalid CROSS_HARNESS_PREFLIGHT_TIMEOUT: $preflight_timeout" >&2; exit 2; }

cross_harness_load_config

# ---------------------------------------------------------------------------
# Shared helpers (providers are sourced after these exist and may call them)
# ---------------------------------------------------------------------------
guard_dir="${ORCA_WORKER_GUARD_DIR:-/tmp/orca-worker-guard}"
worker_stop_hook="$SCRIPT_DIR/worker-stop-hook.sh"
guard_ts="$(date +%s)"

shell_quote() {
  local s="$1"
  if [[ -z "$s" ]]; then
    printf "''"
  elif [[ "$s" =~ ^[A-Za-z0-9_./:@%+=,-]+$ ]]; then
    printf '%s' "$s"
  else
    printf "'%s'" "${s//\'/\'\\\'\'}"
  fi
}

model_not_recognized() {
  local model="$1"
  echo "ERROR: 模型 ${model} 未被 agent 识别,请检查配置或先在 agent 侧注册" >&2
  exit 2
}

preflight_unavailable() {
  local model="$1" command_name="$2"
  echo "WARN: 无法校验模型 ${model}: ${command_name} 在 ${preflight_timeout}s 内未完成或执行失败；继续启动。请检查预检命令，或使用 --skip-preflight 明确跳过。" >&2
}

run_with_timeout() {
  local seconds="$1"
  shift
  if command -v timeout >/dev/null 2>&1; then
    timeout "$seconds" "$@"
  elif command -v gtimeout >/dev/null 2>&1; then
    gtimeout "$seconds" "$@"
  else
    perl -e 'alarm shift; exec @ARGV' "$seconds" "$@"
  fi
}

run_preflight_command() {
  local command_string="$1"
  shift
  run_with_timeout "$preflight_timeout" bash -c "$command_string" "$@"
}

inject_worker_env() {
  local cmd="$1"
  shift
  local assignments=("$@")
  local env_str="" item
  for item in "${assignments[@]}"; do
    env_str+="${item} "
  done
  if [[ "$cmd" == *"&&"* || "$cmd" == *";"* ]]; then
    printf 'export %s; %s' "${env_str% }" "$cmd"
  else
    printf 'env %s%s' "$env_str" "$cmd"
  fi
}

print_resolution_line() {
  local role="$1" model="$2" effort="$3" source="$4" effort_source="$5" extra="${6:-}"
  printf 'RESOLUTION role=%s model=%s effort=%s source=%s effort-source=%s%s\n' \
    "$role" "$model" "$effort" "$source" "$effort_source" "$extra" >&2
}

# ---------------------------------------------------------------------------
# Provider registry: providers/<name>.sh (built-in) or
# ${CROSS_HARNESS_PROVIDER_DIR:-~/.cross-harness/providers}/<name>.sh (user plugins).
# ---------------------------------------------------------------------------
user_provider_dir="${CROSS_HARNESS_PROVIDER_DIR:-${HOME:-}/.cross-harness/providers}"
loaded_providers=" "

provider_file() {
  local name="$1"
  if [[ -f "$SCRIPT_DIR/providers/$name.sh" ]]; then
    printf '%s' "$SCRIPT_DIR/providers/$name.sh"
  elif [[ -n "$user_provider_dir" && -f "$user_provider_dir/$name.sh" ]]; then
    printf '%s' "$user_provider_dir/$name.sh"
  fi
}

provider_has() {
  declare -F "provider_${1}_${2}" >/dev/null 2>&1
}

load_provider() {
  local name="$1" file hook
  [[ "$loaded_providers" == *" $name "* ]] && return 0
  [[ "$name" =~ ^[a-z][a-z0-9]*$ ]] || { echo "ERROR: invalid provider name '$name' (expected [a-z][a-z0-9]*)." >&2; exit 2; }
  file="$(provider_file "$name")"
  if [[ -z "$file" ]]; then
    echo "ERROR: unknown provider '$name': no $SCRIPT_DIR/providers/$name.sh and no ${user_provider_dir:-<CROSS_HARNESS_PROVIDER_DIR>}/$name.sh" >&2
    exit 2
  fi
  # shellcheck source=/dev/null
  source "$file"
  for hook in display family build_command; do
    provider_has "$name" "$hook" || { echo "ERROR: provider '$name' ($file) does not define provider_${name}_${hook}." >&2; exit 2; }
  done
  loaded_providers+="$name "
}

# Optional hooks fall back to neutral defaults so a minimal plugin stays small.
call_provider() {
  local name="$1" hook="$2"
  shift 2
  if provider_has "$name" "$hook"; then
    "provider_${name}_${hook}" "$@"
    return
  fi
  case "$hook" in
    default_effort) printf 'high' ;;
    valid_effort) case "${1:-}" in low|medium|high|xhigh|max) return 0 ;; *) return 1 ;; esac ;;
    model_recognized) preflight_unavailable "${1:-}" "provider_${name}_model_recognized (not implemented)" ;;
    result_extras) printf '{}' ;;
    pretrust|prepare_guard|post_start) return 0 ;;
    *) echo "ERROR: provider '$name' lacks required hook '$hook'." >&2; exit 2 ;;
  esac
}

provider_family_of() {
  local name="$1" model="${2:-}" override
  if [[ "$model" == group/* ]]; then
    printf 'unknown'
    return
  fi
  override="$(cross_harness_family_override "$name")"
  if [[ -n "$override" ]]; then
    printf '%s' "$override"
  else
    "provider_${name}_family" "$model"
  fi
}

if [[ "$list_providers" == "1" ]]; then
  {
    ls "$SCRIPT_DIR/providers" 2>/dev/null || true
    [[ -d "$user_provider_dir" ]] && ls "$user_provider_dir" 2>/dev/null || true
  } | sed -n 's/^\([a-z][a-z0-9]*\)\.sh$/\1/p' | sort -u | while IFS= read -r _p; do
    ( load_provider "$_p"; printf '%s\tfamily=%s\tfile=%s\n' "$_p" "$(provider_family_of "$_p")" "$(provider_file "$_p")" )
  done
  exit 0
fi

# Built-in providers are always loaded: dry-run reports legacy codex*/claude* keys for them.
load_provider codex
load_provider claude

# ---------------------------------------------------------------------------
# Roles -> slots
# ---------------------------------------------------------------------------
case "$profile" in
  requirements|diagnosis|standard|full|critical|records) ;;
  *)
    echo "Unknown profile: $profile" >&2
    usage >&2
    exit 2
    ;;
esac

if [[ "$allow_downgrade" -eq 1 && "$escalate" -eq 1 ]]; then
  echo "ERROR: --escalate and --allow-downgrade are mutually exclusive." >&2
  exit 2
fi

role_default_provider() {
  cross_harness_role_default_provider "$1"
}

role_title_suffix() {
  case "$1" in
    spec) printf 'Spec Worker' ;;
    requirements) printf 'Requirements Worker' ;;
    designer) printf 'Design Worker' ;;
    design-reviewer) printf 'Design Review Worker' ;;
    diagnosis) printf 'Bug Diagnosis Worker' ;;
    implementer) printf 'Implementation Worker' ;;
    reviewer) printf 'Review Worker' ;;
    validator) printf 'Validation Worker' ;;
  esac
}

role_result_key() {
  case "$1" in
    design-reviewer) printf 'designReviewer' ;;
    *) printf '%s' "$1" ;;
  esac
}

case "$roles" in
  spec|requirements|designer|design-reviewer|diagnosis|implementer|reviewer|validator) role_list=("$roles") ;;
  both) role_list=(implementer reviewer) ;;
  *)
    echo "Unknown roles value: $roles" >&2
    usage >&2
    exit 2
    ;;
esac

# Resolves a role's provider: CLI --provider > config (<ROLE>_<PROFILE>, <ROLE>) > built-in default (disabled in active mode).
resolve_role_provider() {
  local role="$1" entry value
  for entry in ${provider_cli_overrides[@]+"${provider_cli_overrides[@]}"}; do
    if [[ "${entry%%=*}" == "$role" ]]; then
      printf '%s\tCLI' "${entry#*=}"
      return 0
    fi
  done
  value="$(cross_harness_role_provider "$role" "$profile")"
  if [[ -n "$value" ]]; then
    printf '%s\t%s' "$value" "$(cross_harness_role_provider_source "$role" "$profile")"
    return 0
  fi
  # requirements/designer are legacy aliases of spec: without their own setting they follow spec's.
  if [[ "$role" == "requirements" || "$role" == "designer" ]]; then
    for entry in ${provider_cli_overrides[@]+"${provider_cli_overrides[@]}"}; do
      if [[ "${entry%%=*}" == "spec" ]]; then
        printf '%s\tCLI' "${entry#*=}"
        return 0
      fi
    done
    value="$(cross_harness_role_provider spec "$profile")"
    if [[ -n "$value" ]]; then
      printf '%s\t%s' "$value" "$(cross_harness_role_provider_source spec "$profile")"
      return 0
    fi
  fi
  if [[ "${CROSS_HARNESS_ACTIVE_PROFILE_MODE:-0}" == "1" ]]; then
    return 1
  fi
  printf '%s\tdefault' "$(role_default_provider "$role")"
}

slot_role=(); slot_provider=(); slot_provider_source=(); slot_title=(); slot_guard=()
slot_model=(); slot_effort=(); slot_model_source=(); slot_effort_source=()
slot_fallback=(); slot_esc_model=(); slot_esc_effort=(); slot_command=(); slot_handle=()
slot_family=(); slot_override=(); slot_esc_model_key=(); slot_esc_effort_key=()
slot_same_family=(); slot_same_family_reason=()

upper() { printf '%s' "$1" | tr '[:lower:]' '[:upper:]'; }

for role in "${role_list[@]}"; do
  if ! resolved="$(resolve_role_provider "$role")"; then
    role_key="$(cross_harness_role_key "$role")"
    profile_upper="$(upper "$profile")"
    hint="CROSS_HARNESS_PROVIDER_${role_key}_${profile_upper} or CROSS_HARNESS_PROVIDER_${role_key}"
    if [[ "$role" == "requirements" || "$role" == "designer" ]]; then
      hint+=" (or CROSS_HARNESS_PROVIDER_SPEC)"
    fi
    echo "ERROR: no provider configured for role '$role' under profile '$profile' in active profile (${CROSS_HARNESS_CONFIG_FILE:-active-profile}). Set $hint, or pass --provider ${role}=<provider>." >&2
    exit 2
  fi
  provider="${resolved%%$'\t'*}"
  load_provider "$provider"
  slot_role+=("$role")
  slot_provider+=("$provider")
  slot_provider_source+=("${resolved#*$'\t'}")
  slot_title+=("$(call_provider "$provider" display) - $(role_title_suffix "$role")")
  slot_guard+=("wk_${guard_ts}_$$_${role}")
  slot_handle+=("")
  slot_same_family+=("0")
  slot_same_family_reason+=("")
done

# --- per-slot model / effort resolution (fallback & escalation are explicit-only) ---
for i in "${!slot_role[@]}"; do
  p="${slot_provider[$i]}"
  role="${slot_role[$i]}"
  if [[ "${CROSS_HARNESS_ACTIVE_PROFILE_MODE:-0}" == "1" ]]; then
    default_effort=""
  else
    default_effort="$(call_provider "$p" default_effort "$profile")"
  fi
  mapped_primary="$(cross_harness_model "$p" "$profile")"
  mapped_fallback="$(cross_harness_fallback_model "$p" "$profile")"
  mapped_esc_model="$(cross_harness_escalation_model "$p" "$profile")"
  mapped_effort="$(cross_harness_effort "$p" "$profile" "$default_effort")"
  mapped_esc_effort="$(cross_harness_escalation_effort "$p" "$profile")"
  cli_model="$(get_provider_cli model "$p")"
  cli_effort="$(get_provider_cli effort "$p")"
  slot_override+=("$(get_provider_cli command "$p")")

  uses_fallback=0; uses_esc_model=0; uses_esc_effort=0
  if [[ -z "$cli_model" && "$allow_downgrade" -eq 1 ]]; then
    mapped_model="$mapped_fallback"; uses_fallback=1
  elif [[ -z "$cli_model" && "$escalate" -eq 1 && -n "$mapped_esc_model" ]]; then
    mapped_model="$mapped_esc_model"; uses_esc_model=1
  else
    mapped_model="$mapped_primary"
  fi
  if [[ -z "$cli_effort" && "$escalate" -eq 1 && -n "$mapped_esc_effort" ]]; then
    mapped_effort="$mapped_esc_effort"; uses_esc_effort=1
  fi

  primary_key="$(cross_harness_var_name "$p" model "$profile")"
  fallback_key="$(cross_harness_var_name "$p" fallback_model "$profile")"
  esc_model_key="$(cross_harness_var_name "$p" escalation_model "$profile")"
  effort_key="$(cross_harness_var_name "$p" effort "$profile")"
  esc_effort_key="$(cross_harness_var_name "$p" escalation_effort "$profile")"

  if [[ -n "$cli_model" ]]; then
    model_source="CLI"
  elif [[ "$uses_fallback" -eq 1 ]]; then
    model_source="fallback:$(cross_harness_value_source "$fallback_key")"
  elif [[ "$uses_esc_model" -eq 1 ]]; then
    model_source="escalation:$(cross_harness_value_source "$esc_model_key")"
  else
    model_source="$(cross_harness_value_source "$primary_key")"
  fi
  if [[ -n "$cli_effort" ]]; then
    effort_source="CLI"
  elif [[ "$uses_esc_effort" -eq 1 ]]; then
    effort_source="escalation:$(cross_harness_value_source "$esc_effort_key")"
  else
    effort_source="$(cross_harness_value_source "$effort_key")"
  fi

  slot_model+=("${cli_model:-$mapped_model}")
  slot_effort+=("${cli_effort:-$mapped_effort}")
  slot_model_source+=("$model_source")
  slot_effort_source+=("$effort_source")
  slot_fallback+=("$uses_fallback")
  slot_esc_model+=("$uses_esc_model")
  slot_esc_effort+=("$uses_esc_effort")
  slot_esc_model_key+=("$esc_model_key")
  slot_esc_effort_key+=("$esc_effort_key")
done

for i in "${!slot_role[@]}"; do
  if [[ "${slot_fallback[$i]}" -eq 1 && -z "$downgrade_reason" ]]; then
    echo "ERROR: --allow-downgrade requires --downgrade-reason <text> so the degradation can be recorded." >&2
    exit 2
  fi
done
if [[ "$escalate" -eq 1 ]]; then
  if [[ -z "$escalation_reason" ]]; then
    echo "ERROR: --escalate requires --escalation-reason <text> so the escalation can be recorded." >&2
    exit 2
  fi
  for i in "${!slot_role[@]}"; do
    p="${slot_provider[$i]}"
    if [[ -z "$(get_provider_cli model "$p")" && -z "$(get_provider_cli effort "$p")" && "${slot_esc_model[$i]}" -eq 0 && "${slot_esc_effort[$i]}" -eq 0 ]]; then
      echo "ERROR: --escalate requested for ${p}:${slot_role[$i]} (profile '${profile}'), but neither ${slot_esc_model_key[$i]} nor ${slot_esc_effort_key[$i]} is configured." >&2
      exit 2
    fi
  done
fi

# 硬断言：profile 映射不到模型/effort 时直接报错，禁止静默回退到 CLI 默认模型（曾致 REQUIREMENTS 档漏配静默用错模型）
for i in "${!slot_role[@]}"; do
  p="${slot_provider[$i]}"
  if [[ "${slot_fallback[$i]}" -eq 1 && -z "${slot_model[$i]}" ]]; then
    echo "ERROR: no $(call_provider "$p" display) fallback model resolved for role '${slot_role[$i]}' under profile '$profile'. Fill CROSS_HARNESS_$(upper "$p")_FALLBACK_MODEL_$(upper "$profile"), or pass --${p}-model." >&2
    exit 2
  fi
  if [[ -z "${slot_model[$i]}" ]]; then
    if [[ "${CROSS_HARNESS_ACTIVE_PROFILE_MODE:-0}" == "1" ]]; then
      echo "ERROR: no $(call_provider "$p" display) model resolved for role '${slot_role[$i]}' under profile '$profile' in active profile (${CROSS_HARNESS_CONFIG_FILE:-active-profile}). Fill CROSS_HARNESS_$(upper "$p")_MODEL_$(upper "$profile"), or pass --${p}-model." >&2
    else
      echo "ERROR: no $(call_provider "$p" display) model resolved for profile '$profile'. Copy $(cross_harness_config_template) to ~/.cross-harness/config.env (or set \$CROSS_HARNESS_CONFIG), fill CROSS_HARNESS_$(upper "$p")_MODEL_$(upper "$profile"), or pass --${p}-model." >&2
    fi
    exit 2
  fi
  if [[ -z "${slot_effort[$i]}" ]]; then
    echo "ERROR: no $(call_provider "$p" display) effort resolved for role '${slot_role[$i]}' under profile '$profile' in active profile (${CROSS_HARNESS_CONFIG_FILE:-active-profile}). Fill CROSS_HARNESS_$(upper "$p")_EFFORT_$(upper "$profile"), or pass --${p}-effort." >&2
    exit 2
  fi
  slot_family+=("$(provider_family_of "$p" "${slot_model[$i]}")")
done

# --- cross-family review guard -------------------------------------------------
# Implementer is reviewed by reviewer; spec/requirements/designer is reviewed by design-reviewer.
# Same family on both sides defeats independent review, so it is an error unless explicitly allowed.
slot_index_of_role() {
  local want="$1" j
  for j in "${!slot_role[@]}"; do
    [[ "${slot_role[$j]}" == "$want" ]] && { printf '%s' "$j"; return 0; }
  done
  return 1
}

# Prints "<provider>\t<family>" for a role (slot of this launch, else config/default resolution).
role_provider_family() {
  local role="$1" idx p model
  if idx="$(slot_index_of_role "$role")"; then
    printf '%s\t%s' "${slot_provider[$idx]}" "${slot_family[$idx]}"
    return 0
  fi
  p="$(resolve_role_provider "$role")" || return 1
  p="${p%%$'\t'*}"
  [[ -n "$(provider_file "$p")" ]] || return 1
  load_provider "$p"
  model="$(get_provider_cli model "$p")"
  [[ -n "$model" ]] || model="$(cross_harness_model "$p" "$profile")"
  printf '%s\t%s' "$p" "$(provider_family_of "$p" "$model")"
}

if [[ "$allow_same_family" -eq 1 && -z "$same_family_reason" ]]; then
  echo "ERROR: --allow-same-family requires --same-family-reason <text> so the exception can be recorded." >&2
  exit 2
fi

# requirements/designer are aliases of spec: they only take part in the check when launched now or
# explicitly configured; otherwise their built-in default would shadow the real (configured) author.
role_explicitly_set() {
  local role="$1" entry
  for entry in ${provider_cli_overrides[@]+"${provider_cli_overrides[@]}"}; do
    [[ "${entry%%=*}" == "$role" ]] && return 0
  done
  [[ -n "$(cross_harness_role_provider "$role" "$profile")" ]]
}

if [[ "$profile" != "records" ]]; then
  for pair in "implementer:reviewer" "spec:design-reviewer" "requirements:design-reviewer" "designer:design-reviewer"; do
    role_a="${pair%%:*}"; role_b="${pair##*:}"
    case "$role_a" in
      requirements|designer)
        slot_index_of_role "$role_a" >/dev/null || role_explicitly_set "$role_a" || continue ;;
    esac
    slot_index_of_role "$role_a" >/dev/null || slot_index_of_role "$role_b" >/dev/null || continue
    if review_index="$(slot_index_of_role "$role_b")" &&
       [[ -z "${slot_family[$review_index]}" || "${slot_family[$review_index]}" == unknown ]]; then
      echo "ERROR: cannot verify the model family for $role_b (${slot_provider[$review_index]})." >&2
      exit 2
    fi
    info_a="$(role_provider_family "$role_a")" || continue
    info_b="$(role_provider_family "$role_b")" || continue
    prov_a="${info_a%%$'\t'*}"; fam_a="${info_a#*$'\t'}"
    prov_b="${info_b%%$'\t'*}"; fam_b="${info_b#*$'\t'}"
    if slot_index_of_role "$role_b" >/dev/null &&
       [[ -z "$fam_a" || -z "$fam_b" || "$fam_a" == unknown || "$fam_b" == unknown ]]; then
      echo "ERROR: cannot verify the model families for $role_a ($prov_a) and $role_b ($prov_b)." >&2
      exit 2
    fi
    if [[ -n "$fam_a" && "$fam_a" == "$fam_b" ]]; then
      if [[ "$allow_same_family" -eq 1 ]]; then
        printf 'SAME-FAMILY %s=%s %s=%s family=%s reason=%s\n' "$role_a" "$prov_a" "$role_b" "$prov_b" "$fam_a" "$same_family_reason" >&2
        for sf_idx in "${!slot_role[@]}"; do
          if [[ "${slot_role[$sf_idx]}" == "$role_a" || "${slot_role[$sf_idx]}" == "$role_b" ]]; then
            slot_same_family[$sf_idx]="1"
            slot_same_family_reason[$sf_idx]="$same_family_reason"
          fi
        done
      else
        echo "ERROR: ${role_a} (${prov_a}) and ${role_b} (${prov_b}) are on the same model family '${fam_a}'; independent cross-family review would be lost. Pick different providers (CROSS_HARNESS_PROVIDER_$(cross_harness_role_key "$role_a") / CROSS_HARNESS_PROVIDER_$(cross_harness_role_key "$role_b") or --provider), or pass --allow-same-family --same-family-reason <text>." >&2
        exit 2
      fi
    fi
  done
fi

# --- effort / permission validation ----------------------------------------------
for i in "${!slot_role[@]}"; do
  p="${slot_provider[$i]}"
  if ! call_provider "$p" valid_effort "${slot_effort[$i]}"; then
    echo "Invalid $(call_provider "$p" display) effort: ${slot_effort[$i]}" >&2
    exit 2
  fi
done
case "$claude_permission_mode" in acceptEdits|auto|bypassPermissions|default|dontAsk|plan) ;; *) echo "Invalid Claude permission mode: $claude_permission_mode" >&2; exit 2 ;; esac
for i in "${!slot_role[@]}"; do
  if [[ "${slot_fallback[$i]}" == "1" && "${slot_effort[$i]}" != "high" ]]; then
    echo "ERROR: a fallback run requires effort=high for the selected $(call_provider "${slot_provider[$i]}" display) role." >&2
    exit 2
  fi
done

# --- build launch commands ---------------------------------------------------------
worktree_path=""
case "$worktree" in
  path:*) worktree_path="${worktree#path:}" ;;
  *::*) worktree_path="${worktree##*::}" ;;
  active) worktree_path="$PWD" ;;
esac

for i in "${!slot_role[@]}"; do
  slot_command+=("$("provider_${slot_provider[$i]}_build_command" "${slot_role[$i]}" "${slot_model[$i]}" "${slot_effort[$i]}" "${slot_guard[$i]}" "${slot_override[$i]}")")
done

if [[ "$print_resolution" == "1" ]]; then
  for i in "${!slot_role[@]}"; do
    print_resolution_line "${slot_provider[$i]}:${slot_role[$i]}" "${slot_model[$i]}" "${slot_effort[$i]}" "${slot_model_source[$i]}" "${slot_effort_source[$i]}" \
      " provider-source=${slot_provider_source[$i]} family=${slot_family[$i]}"
    [[ "${slot_fallback[$i]}" == "1" ]] && printf 'DOWNGRADE role=%s:%s reason=%s\n' "${slot_provider[$i]}" "${slot_role[$i]}" "$downgrade_reason" >&2
    [[ "$escalate" == "1" ]] && printf 'ESCALATION role=%s:%s reason=%s\n' "${slot_provider[$i]}" "${slot_role[$i]}" "$escalation_reason" >&2
  done
fi

# Flattened slot description handed to the python JSON emitters (11 fields per slot).
slot_args=()
for i in "${!slot_role[@]}"; do
  slot_args+=(
    "${slot_role[$i]}" "${slot_provider[$i]}" "${slot_family[$i]}" "${slot_title[$i]}"
    "${slot_model[$i]}" "${slot_effort[$i]}" "${slot_command[$i]}" "${slot_guard[$i]}"
    "${slot_provider_source[$i]}" "$(call_provider "${slot_provider[$i]}" result_extras "${slot_role[$i]}")" "$i"
  )
done

# Legacy codex*/claude* views: first slot of that provider, else profile defaults.
legacy_effort() {
  local p="$1" i
  for i in "${!slot_role[@]}"; do
    [[ "${slot_provider[$i]}" == "$p" ]] && { printf '%s' "${slot_effort[$i]}"; return; }
  done
  local cli default_eff=""
  cli="$(get_provider_cli effort "$p")"
  if [[ "${CROSS_HARNESS_ACTIVE_PROFILE_MODE:-0}" != "1" ]]; then
    default_eff="$(call_provider "$p" default_effort "$profile")"
  fi
  printf '%s' "${cli:-$(cross_harness_effort "$p" "$profile" "$default_eff")}"
}
legacy_claude_role="reviewer"
for i in "${!slot_role[@]}"; do
  [[ "${slot_provider[$i]}" == "claude" ]] && { legacy_claude_role="${slot_role[$i]}"; break; }
done
legacy_codex_effort="$(legacy_effort codex)"
legacy_claude_effort="$(legacy_effort claude)"
legacy_claude_tools="$(provider_claude_allowed_tools "$legacy_claude_role")"

if [[ "$dry_run" == "1" ]]; then
  python3 - "$profile" "$roles" "$cwd" "$legacy_codex_effort" "$legacy_claude_effort" "$claude_permission_mode" "$legacy_claude_tools" "${slot_args[@]+"${slot_args[@]}"}" <<'PY'
import json
import sys

profile, roles, cwd_val, codex_effort, claude_effort, perm_mode, claude_tools = sys.argv[1:8]
rest = sys.argv[8:]
slots = [rest[i:i + 11] for i in range(0, len(rest), 11)]

def first(provider):
    for s in slots:
        if s[1] == provider:
            return s
    return None

codex, claude = first("codex"), first("claude")
workers = [{
    "role": s[0], "provider": s[1], "family": s[2], "title": s[3], "model": s[4] or None,
    "effort": s[5], "command": s[6], "providerSource": s[8],
} for s in slots]

print(json.dumps({
    "profile": profile,
    "roles": roles,
    "cwd": cwd_val or None,
    "codexRole": codex[0] if codex else None,
    "codexTitle": codex[3] if codex else None,
    "codexModel": (codex[4] or None) if codex else None,
    "claudeModel": (claude[4] or None) if claude else None,
    "claudeRole": claude[0] if claude else None,
    "codexEffort": codex_effort,
    "claudeEffort": claude_effort,
    "claudePermissionMode": perm_mode,
    "claudeAllowedTools": claude_tools,
    "codexCommand": codex[6] if codex else None,
    "claudeCommand": claude[6] if claude else None,
    "claudeTitle": claude[3] if claude else None,
    "workers": workers,
}, ensure_ascii=False, indent=2))
PY
  exit 0
fi

python3 "$SCRIPT_DIR/../../../scripts/task_gate.py" --repo "${cwd:-$PWD}" --task-id "$event_task_id"

if [[ "$skip_preflight" == "1" ]]; then
  echo "WARN: model preflight explicitly skipped by --skip-preflight." >&2
else
  for i in "${!slot_role[@]}"; do
    call_provider "${slot_provider[$i]}" model_recognized "${slot_model[$i]}"
  done
fi

command -v orca >/dev/null 2>&1 || { echo "orca is not on PATH" >&2; exit 1; }

# 新仓库零手工：预配置各 provider 的目录信任，避免 worker 首启被 trust 弹窗卡死
pretrust_dir() {
  local target_dir="$1" p
  [[ -n "$target_dir" && -d "$target_dir" ]] || return 0
  for p in $(printf '%s\n' "${slot_provider[@]}" | sort -u); do
    call_provider "$p" pretrust "$target_dir"
  done
}

pretrust_dir "$worktree_path"
[[ -n "$cwd" && "$cwd" != "$worktree_path" ]] && pretrust_dir "$cwd"

for i in "${!slot_role[@]}"; do
  call_provider "${slot_provider[$i]}" prepare_guard "${slot_role[$i]}" "${slot_guard[$i]}" "${slot_override[$i]}"
done

tmp_dir="$(mktemp -d)"
keep_workers="0"

cleanup() {
  exit_code=$?
  if [[ "$keep_workers" != "1" ]]; then
    local h
    for h in ${slot_handle[@]+"${slot_handle[@]}"}; do
      [[ -n "$h" ]] && orca terminal close --terminal "$h" --json >/dev/null 2>&1 || true
    done
  fi
  rm -rf "$tmp_dir"
  exit "$exit_code"
}
trap cleanup EXIT

record_terminal_guard_mapping() {
  local guard_id="$1"
  local handle="$2"
  local provider="$3"
  local role="$4"
  local model="${5:-}"
  local effort="${6:-}"
  local prof="${7:-}"
  [[ -n "$guard_id" && -n "$handle" ]] || return 0
  mkdir -p "$guard_dir/by-terminal"
  printf '%s\n' "$guard_id" >"$guard_dir/by-terminal/$handle"
  python3 - "$guard_dir/${guard_id}.meta" "$guard_id" "$handle" "$provider" "$role" "$model" "$effort" "$prof" <<'PY'
import json, sys
out_path, guard_id, handle, provider, role, model, effort, prof = sys.argv[1:9]
payload = {
    "guardId": guard_id,
    "terminal": handle,
    "provider": provider,
    "role": role,
}
if model:
    payload["model"] = model
if effort:
    payload["effort"] = effort
if prof:
    payload["profile"] = prof
with open(out_path, "w", encoding="utf-8") as fh:
    json.dump(payload, fh, ensure_ascii=False, indent=2)
    fh.write("\n")
PY
}

for i in "${!slot_role[@]}"; do
  p="${slot_provider[$i]}"
  orca terminal create --worktree "$worktree" --title "${slot_title[$i]}" --command "${slot_command[$i]}" --json >"$tmp_dir/slot-$i.json"
  slot_handle[$i]="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["result"]["terminal"]["handle"])' "$tmp_dir/slot-$i.json")"
  record_terminal_guard_mapping "${slot_guard[$i]}" "${slot_handle[$i]}" "$p" "${slot_role[$i]}" "${slot_model[$i]}" "${slot_effort[$i]}" "$profile"
  orca terminal wait --terminal "${slot_handle[$i]}" --for tui-idle --timeout-ms "$timeout_ms" --json >"$tmp_dir/slot-$i-wait.json" || true
  call_provider "$p" post_start "${slot_handle[$i]}" "$tmp_dir" "$timeout_ms" "$tmp_dir/slot-$i-wait.json"
done

python3 - "$tmp_dir" "$profile" "$roles" "$cwd" "${slot_args[@]+"${slot_args[@]}"}" <<'PY'
import json
import pathlib
import sys

root = pathlib.Path(sys.argv[1])
profile, roles, cwd_val = sys.argv[2:5]
rest = sys.argv[5:]
slots = [rest[i:i + 11] for i in range(0, len(rest), 11)]

RESULT_KEYS = {
    "spec": "spec", "requirements": "requirements", "designer": "designer",
    "design-reviewer": "designReviewer", "diagnosis": "diagnosis",
    "implementer": "implementer", "reviewer": "reviewer", "validator": "validator",
}

result = {
    "ok": True, "worktree": None, "cwd": cwd_val or None, "profile": profile, "roles": roles,
    "spec": None, "requirements": None, "designer": None, "designReviewer": None,
    "diagnosis": None, "implementer": None, "reviewer": None, "validator": None, "workers": [],
}

for role, provider, family, title_unused, model, effort, command, guard_id, provider_source, extras, idx in slots:
    created = json.loads((root / f"slot-{idx}.json").read_text())
    waited = json.loads((root / f"slot-{idx}-wait.json").read_text())
    terminal = created["result"]["terminal"]
    wait = waited["result"]["wait"]
    result["worktree"] = result["worktree"] or terminal["worktreeId"]
    worker = {
        "provider": provider,
        "family": family,
        "model": model or None,
        "effort": effort,
    }
    try:
        worker.update(json.loads(extras or "{}"))
    except Exception:
        pass
    worker.update({
        "command": command,
        "handle": terminal["handle"],
        "title": terminal["title"],
        "idle": wait.get("satisfied", False),
        "blockedReason": wait.get("blockedReason"),
    })
    result["ok"] = result["ok"] and worker["idle"]
    result[RESULT_KEYS[role]] = worker
    result["workers"].append({"role": role, **worker})

print(json.dumps(result, ensure_ascii=False, indent=2))
if not result["ok"]:
    raise SystemExit(1)
PY

emit_event_safe() {
  local emitter="$SCRIPT_DIR/../../../scripts/emit-event.sh"
  if [[ ! -x "$emitter" ]]; then
    echo "WARN: emit-event failed (missing executable $emitter)" >&2
    return 0
  fi
  local rc=0
  set +e
  "$emitter" "$@" >/dev/null
  rc=$?
  set -e
  if [[ "$rc" -ne 0 ]]; then
    echo "WARN: emit-event failed (rc=$rc)" >&2
  fi
  return 0
}

if [[ -n "$task_dir" ]]; then
  for i in "${!slot_role[@]}"; do
    slot_wt_id="$(python3 -c 'import json,sys; print((json.load(open(sys.argv[1])).get("result") or {}).get("terminal",{}).get("worktreeId") or "")' "$tmp_dir/slot-$i.json" 2>/dev/null || true)"
    slot_payload="$(python3 - \
      "${slot_model_source[$i]}" "${slot_effort_source[$i]}" "${slot_provider_source[$i]}" \
      "${slot_fallback[$i]}" "$downgrade_reason" \
      "$escalate" "$escalation_reason" \
      "${slot_same_family[$i]}" "${slot_same_family_reason[$i]}" \
      "$slot_wt_id" <<'PY' 2>/dev/null || true
import json, sys
m_src, e_src, p_src, fb, fb_reason, esc, esc_reason, sf, sf_reason, wt_id = sys.argv[1:11]
dg = (fb == "1")
es = (esc == "1")
sfb = (sf == "1")
print(json.dumps({
    "resolution": {
        "model_source": m_src,
        "effort_source": e_src,
        "provider_source": p_src,
    },
    "downgrade": dg,
    "downgrade_reason": fb_reason if dg else None,
    "escalation": es,
    "escalation_reason": esc_reason if es else None,
    "same_family": sfb,
    "same_family_reason": sf_reason if sfb else None,
    "worktree": wt_id or None,
}, ensure_ascii=False, separators=(",", ":")))
PY
)"
    if [[ -z "$slot_payload" ]]; then
      echo "WARN: emit-event failed (failed to build worker_created payload)" >&2
      continue
    fi
    emit_cmd=(
      --task-dir "$task_dir"
      --event worker_created
      --role "${slot_role[$i]}"
      --provider "${slot_provider[$i]}"
      --family "${slot_family[$i]}"
      --model "${slot_model[$i]}"
      --effort "${slot_effort[$i]}"
      --profile "$profile"
      --terminal-handle "${slot_handle[$i]}"
      --payload-json "$slot_payload"
    )
    [[ -n "$event_task_id" ]] && emit_cmd+=(--task-id "$event_task_id")
    [[ -n "$event_stage" ]] && emit_cmd+=(--stage "$event_stage")
    emit_event_safe "${emit_cmd[@]}"
  done
fi

keep_workers="1"
