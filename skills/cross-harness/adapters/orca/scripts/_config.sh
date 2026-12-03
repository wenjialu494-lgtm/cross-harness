#!/usr/bin/env bash
# Shared model configuration loader for cross-harness-orca scripts.
# Configuration layers override ambient environment values key by key.

module_dev_config_error() {
  echo "ERROR: $*" >&2
}

module_dev_config_template() {
  local source_dir
  source_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  (cd "$source_dir/.." && printf '%s/config.example.env' "$PWD")
}

module_dev_repo_root() {
  local root
  if [[ -n "${MODULE_DEV_CONFIG_REPO_ROOT:-}" ]]; then
    printf '%s' "$MODULE_DEV_CONFIG_REPO_ROOT"
    return 0
  fi
  root="$(git rev-parse --show-toplevel 2>/dev/null || true)"
  printf '%s' "${root:-$PWD}"
}

module_dev_explicit_config() {
  printf '%s' "${MODULE_DEV_CONFIG:-}"
}

module_dev_repo_config() {
  printf '%s/.module-dev.env' "$(module_dev_repo_root)"
}

module_dev_home_config() {
  [[ -n "${HOME:-}" ]] || return 0
  printf '%s/.module-dev/config.env' "$HOME"
}

module_dev_config_has_key() {
  local file="$1" key="$2"
  grep -Eq "^[[:space:]]*(export[[:space:]]+)?${key}=" "$file" 2>/dev/null
}

module_dev_load_config_file() {
  local config_file="$1"
  local raw line key value

  [[ -f "$config_file" ]] || return 0
  while IFS= read -r raw || [[ -n "$raw" ]]; do
    line="${raw#"${raw%%[![:space:]]*}"}"
    line="${line%"${line##*[![:space:]]}"}"
    [[ -z "$line" || "$line" == \#* ]] && continue
    line="${line#export }"
    [[ "$line" == *=* ]] || {
      module_dev_config_error "invalid config line in $config_file: $raw"
      return 2
    }
    key="${line%%=*}"
    value="${line#*=}"
    key="${key%"${key##*[![:space:]]}"}"
    value="${value#"${value%%[![:space:]]*}"}"
    value="${value%"${value##*[![:space:]]}"}"
    # Provider names are open-ended (any providers/<name>.sh plugin): the provider
    # token is [A-Z][A-Z0-9]* so it can never swallow the field/profile suffix.
    # Whether a provider actually exists is checked when it is first used.
    if [[ ! "$key" =~ ^MODULE_DEV_[A-Z][A-Z0-9]*_(MODEL|FALLBACK_MODEL|ESCALATION_MODEL|EFFORT|ESCALATION_EFFORT)_(REQUIREMENTS|DIAGNOSIS|STANDARD|FULL|CRITICAL|RECORDS)$ \
      && ! "$key" =~ ^MODULE_DEV_PROVIDER_(SPEC|REQUIREMENTS|DESIGNER|DESIGN_REVIEWER|DIAGNOSIS|IMPLEMENTER|REVIEWER|VALIDATOR)(_(REQUIREMENTS|DIAGNOSIS|STANDARD|FULL|CRITICAL|RECORDS))?$ \
      && ! "$key" =~ ^MODULE_DEV_FAMILY_[A-Z][A-Z0-9]*$ ]]; then
      module_dev_config_error "unsupported config key in $config_file: $key"
      return 2
    fi
    if [[ "$value" == \"*\" && "$value" == *\" ]]; then
      value="${value:1:${#value}-2}"
    elif [[ "$value" == \'*\' && "$value" == *\' ]]; then
      value="${value:1:${#value}-2}"
    fi
    export "$key=$value"
  done <"$config_file"
}

module_dev_load_config() {
  local explicit repo_config home_config
  local config_files=""
  unset MODULE_DEV_CONFIG_FILE
  unset MODULE_DEV_CONFIG_FILES
  explicit="$(module_dev_explicit_config)"
  repo_config="$(module_dev_repo_root)/.module-dev.env"
  home_config="$(module_dev_home_config)"
  if [[ -n "$explicit" ]]; then
    if [[ ! -f "$explicit" ]]; then
      module_dev_config_error "MODULE_DEV_CONFIG points to a missing file: $explicit"
      return 2
    fi
  fi

  # Apply lowest to highest precedence. Each file only overrides keys it defines.
  for config_file in "$home_config" "$repo_config" "$explicit"; do
    [[ -n "$config_file" && -f "$config_file" ]] || continue
    module_dev_load_config_file "$config_file" || return $?
    if [[ -n "$config_files" ]]; then
      config_files="$config_files:$config_file"
    else
      config_files="$config_file"
    fi
  done

  if [[ -n "$explicit" && -f "$explicit" ]]; then
    MODULE_DEV_CONFIG_FILE="$explicit"
  elif [[ -f "$repo_config" ]]; then
    MODULE_DEV_CONFIG_FILE="$repo_config"
  elif [[ -n "$home_config" && -f "$home_config" ]]; then
    MODULE_DEV_CONFIG_FILE="$home_config"
  fi
  export MODULE_DEV_CONFIG_FILE
  MODULE_DEV_CONFIG_FILES="$config_files"
  export MODULE_DEV_CONFIG_FILES
}

module_dev_var_name() {
  local provider="$1" field="$2" profile="$3"
  local provider_upper field_upper profile_upper
  provider_upper="$(printf '%s' "$provider" | tr '[:lower:]' '[:upper:]')"
  field_upper="$(printf '%s' "$field" | tr '[:lower:]' '[:upper:]')"
  profile_upper="$(printf '%s' "$profile" | tr '[:lower:]' '[:upper:]')"
  printf 'MODULE_DEV_%s_%s_%s' "$provider_upper" "$field_upper" "$profile_upper"
}

module_dev_model() {
  local provider="$1" profile="$2"
  local key
  key="$(module_dev_var_name "$provider" model "$profile")"
  printf '%s' "${!key:-}"
}

module_dev_fallback_model() {
  local provider="$1" profile="$2"
  local key
  key="$(module_dev_var_name "$provider" fallback_model "$profile")"
  printf '%s' "${!key:-}"
}

module_dev_escalation_model() {
  local provider="$1" profile="$2"
  local key
  key="$(module_dev_var_name "$provider" escalation_model "$profile")"
  printf '%s' "${!key:-}"
}

module_dev_effort() {
  local provider="$1" profile="$2" default="$3"
  local key
  key="$(module_dev_var_name "$provider" effort "$profile")"
  printf '%s' "${!key:-$default}"
}

module_dev_escalation_effort() {
  local provider="$1" profile="$2"
  local key
  key="$(module_dev_var_name "$provider" escalation_effort "$profile")"
  printf '%s' "${!key:-}"
}

# --- role -> provider resolution -------------------------------------------
# MODULE_DEV_PROVIDER_<ROLE>_<PROFILE> beats MODULE_DEV_PROVIDER_<ROLE>, which
# beats the built-in default passed by the caller.
module_dev_role_key() {
  local role="$1"
  printf '%s' "$role" | tr '[:lower:]-' '[:upper:]_'
}

module_dev_role_provider_key() {
  local role="$1" profile="${2:-}"
  local role_upper profile_upper
  role_upper="$(module_dev_role_key "$role")"
  if [[ -n "$profile" ]]; then
    profile_upper="$(printf '%s' "$profile" | tr '[:lower:]' '[:upper:]')"
    printf 'MODULE_DEV_PROVIDER_%s_%s' "$role_upper" "$profile_upper"
  else
    printf 'MODULE_DEV_PROVIDER_%s' "$role_upper"
  fi
}

# Prints the provider name for a role; empty means "use the built-in default".
module_dev_role_provider() {
  local role="$1" profile="$2" key value
  key="$(module_dev_role_provider_key "$role" "$profile")"
  value="${!key:-}"
  if [[ -z "$value" ]]; then
    key="$(module_dev_role_provider_key "$role")"
    value="${!key:-}"
  fi
  printf '%s' "$value" | tr '[:upper:]' '[:lower:]'
}

# Prints the config key that decided the provider for a role (for audit lines).
module_dev_role_provider_source() {
  local role="$1" profile="$2" key
  key="$(module_dev_role_provider_key "$role" "$profile")"
  if [[ -n "${!key:-}" ]]; then
    module_dev_value_source "$key"
    return
  fi
  key="$(module_dev_role_provider_key "$role")"
  if [[ -n "${!key:-}" ]]; then
    module_dev_value_source "$key"
    return
  fi
  printf 'default'
}

# Built-in role -> provider defaults (single source of truth for create-workers.sh and validate-stage.sh).
module_dev_role_default_provider() {
  case "$1" in
    design-reviewer|implementer) printf 'codex' ;;
    *) printf 'claude' ;;
  esac
}

# Effective provider for a role under a profile: config (<ROLE>_<PROFILE>, <ROLE>) else the built-in default.
module_dev_effective_role_provider() {
  local role="$1" profile="$2" value
  value="$(module_dev_role_provider "$role" "$profile")"
  printf '%s' "${value:-$(module_dev_role_default_provider "$role")}"
}

# The design author is whichever of spec/requirements/designer is explicitly configured, else spec's default.
module_dev_design_author_provider() {
  local profile="$1" role value
  for role in spec requirements designer; do
    value="$(module_dev_role_provider "$role" "$profile")"
    [[ -n "$value" ]] && { printf '%s' "$value"; return; }
  done
  module_dev_role_default_provider spec
}

module_dev_family_override() {
  local provider="$1" key
  key="MODULE_DEV_FAMILY_$(printf '%s' "$provider" | tr '[:lower:]' '[:upper:]')"
  printf '%s' "${!key:-}"
}

module_dev_value_source() {
  local key="$1" config_file
  local explicit repo_config home_config
  explicit="$(module_dev_explicit_config)"
  repo_config="$(module_dev_repo_config)"
  home_config="$(module_dev_home_config)"
  for config_file in "$explicit" "$repo_config" "$home_config"; do
    if [[ -n "$config_file" && -f "$config_file" ]] && module_dev_config_has_key "$config_file" "$key"; then
      printf 'config:%s' "$config_file"
      return
    fi
  done
  if [[ -n "${!key+x}" ]]; then
    printf 'env'
  else
    printf 'default'
  fi
}
