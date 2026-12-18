#!/usr/bin/env bash
# Shared model configuration loader for cross-harness-orca scripts.
# Configuration layers override ambient environment values key by key.

cross_harness_config_error() {
  echo "ERROR: $*" >&2
}

cross_harness_config_template() {
  local source_dir
  source_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  (cd "$source_dir/.." && printf '%s/config.example.env' "$PWD")
}

cross_harness_repo_root() {
  local root
  if [[ -n "${CROSS_HARNESS_CONFIG_REPO_ROOT:-}" ]]; then
    printf '%s' "$CROSS_HARNESS_CONFIG_REPO_ROOT"
    return 0
  fi
  root="$(git rev-parse --show-toplevel 2>/dev/null || true)"
  printf '%s' "${root:-$PWD}"
}

cross_harness_explicit_config() {
  printf '%s' "${CROSS_HARNESS_CONFIG:-}"
}

cross_harness_repo_config() {
  printf '%s/.cross-harness.env' "$(cross_harness_repo_root)"
}

cross_harness_home_config() {
  [[ -n "${HOME:-}" ]] || return 0
  printf '%s/.cross-harness/config.env' "$HOME"
}

cross_harness_active_profile_pointer() {
  [[ -n "${HOME:-}" ]] || return 0
  printf '%s/.cross-harness/active-profile' "$HOME"
}

cross_harness_active_profile_enabled() {
  local pointer
  pointer="$(cross_harness_active_profile_pointer)"
  [[ -n "$pointer" && ( -e "$pointer" || -L "$pointer" ) ]]
}

cross_harness_is_config_key() {
  local key="$1"
  # Provider names are open-ended (any providers/<name>.sh plugin): the provider
  # token is [A-Z][A-Z0-9]* so it can never swallow the field/profile suffix.
  [[ "$key" =~ ^CROSS_HARNESS_[A-Z][A-Z0-9]*_(MODEL|FALLBACK_MODEL|ESCALATION_MODEL|EFFORT|ESCALATION_EFFORT)_(REQUIREMENTS|DIAGNOSIS|STANDARD|FULL|CRITICAL|RECORDS)$ \
    || "$key" =~ ^CROSS_HARNESS_PROVIDER_(SPEC|REQUIREMENTS|DESIGNER|DESIGN_REVIEWER|DIAGNOSIS|IMPLEMENTER|REVIEWER|VALIDATOR)(_(REQUIREMENTS|DIAGNOSIS|STANDARD|FULL|CRITICAL|RECORDS))?$ \
    || "$key" =~ ^CROSS_HARNESS_FAMILY_[A-Z][A-Z0-9]*$ ]]
}

cross_harness_clear_config_vars() {
  local var_name
  while IFS= read -r var_name; do
    [[ -n "$var_name" ]] || continue
    if cross_harness_is_config_key "$var_name"; then
      unset "$var_name"
    fi
  done < <(compgen -v CROSS_HARNESS_ || true)
}

cross_harness_resolve_active_profile() {
  local pointer line_count=0 raw_line="" first_line="" trimmed="" target_file
  _CROSS_HARNESS_ACTIVE_PROFILE_FILE=""
  pointer="$(cross_harness_active_profile_pointer)"
  if [[ -L "$pointer" && ! -e "$pointer" ]]; then
    cross_harness_config_error "active-profile is a broken symlink: $pointer"
    return 2
  fi
  if [[ ! -f "$pointer" ]]; then
    cross_harness_config_error "active-profile must be a regular file: $pointer"
    return 2
  fi
  while IFS= read -r raw_line || [[ -n "$raw_line" ]]; do
    line_count=$((line_count + 1))
    if [[ "$line_count" -eq 1 ]]; then
      first_line="$raw_line"
    else
      cross_harness_config_error "active-profile must be a single line: $pointer"
      return 2
    fi
  done <"$pointer"
  trimmed="${first_line#"${first_line%%[![:space:]]*}"}"
  trimmed="${trimmed%"${trimmed##*[![:space:]]}"}"
  if [[ "$line_count" -eq 0 || -z "$trimmed" ]]; then
    cross_harness_config_error "active-profile is empty: $pointer"
    return 2
  fi
  if [[ "$first_line" != "$trimmed" || ! "$first_line" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ || "$first_line" == *".."* ]]; then
    cross_harness_config_error "invalid active-profile name '$first_line': $pointer"
    return 2
  fi
  target_file="${HOME}/.cross-harness/profiles/${first_line}.env"
  if [[ -L "$target_file" && ! -e "$target_file" ]]; then
    cross_harness_config_error "active profile file is a broken symlink: $target_file"
    return 2
  fi
  if [[ ! -f "$target_file" ]]; then
    cross_harness_config_error "active profile file not found: $target_file"
    return 2
  fi
  CROSS_HARNESS_ACTIVE_PROFILE="$first_line"
  export CROSS_HARNESS_ACTIVE_PROFILE
  _CROSS_HARNESS_ACTIVE_PROFILE_FILE="$target_file"
}

cross_harness_config_has_key() {
  local file="$1" key="$2"
  grep -Eq "^[[:space:]]*(export[[:space:]]+)?${key}[[:space:]]*=" "$file" 2>/dev/null
}

cross_harness_load_config_file() {
  local config_file="$1"
  local raw line key value

  [[ -f "$config_file" ]] || return 0
  while IFS= read -r raw || [[ -n "$raw" ]]; do
    line="${raw#"${raw%%[![:space:]]*}"}"
    line="${line%"${line##*[![:space:]]}"}"
    [[ -z "$line" || "$line" == \#* ]] && continue
    line="${line#export }"
    [[ "$line" == *=* ]] || {
      cross_harness_config_error "invalid config line in $config_file: $raw"
      return 2
    }
    key="${line%%=*}"
    value="${line#*=}"
    key="${key#"${key%%[![:space:]]*}"}"
    key="${key%"${key##*[![:space:]]}"}"
    value="${value#"${value%%[![:space:]]*}"}"
    value="${value%"${value##*[![:space:]]}"}"
    if ! cross_harness_is_config_key "$key"; then
      cross_harness_config_error "unsupported config key in $config_file: $key"
      return 2
    fi
    if [[ "$value" == \"*\" && "$value" == *\" ]]; then
      value="${value:1:${#value}-2}"
    elif [[ "$value" == \'*\' && "$value" == *\' ]]; then
      value="${value:1:${#value}-2}"
    fi
    export "$key=$value"
    if [[ "${CROSS_HARNESS_ACTIVE_PROFILE_MODE:-0}" == "1" ]]; then
      _CROSS_HARNESS_ACTIVE_LOADED_KEYS="${_CROSS_HARNESS_ACTIVE_LOADED_KEYS:-} $key"
    fi
  done <"$config_file"
}

cross_harness_load_config() {
  local explicit repo_config home_config active_file k
  local config_files=""
  unset CROSS_HARNESS_CONFIG_FILE
  unset CROSS_HARNESS_CONFIG_FILES
  unset CROSS_HARNESS_ACTIVE_PROFILE
  unset CROSS_HARNESS_ACTIVE_PROFILE_MODE
  explicit="$(cross_harness_explicit_config)"
  if [[ -n "$explicit" ]]; then
    if [[ -L "$explicit" && ! -e "$explicit" ]]; then
      cross_harness_config_error "CROSS_HARNESS_CONFIG is a broken symlink: $explicit"
      return 2
    fi
    if [[ ! -f "$explicit" ]]; then
      cross_harness_config_error "CROSS_HARNESS_CONFIG points to a missing file: $explicit"
      return 2
    fi
  fi

  if cross_harness_active_profile_enabled; then
    CROSS_HARNESS_ACTIVE_PROFILE_MODE="1"
    export CROSS_HARNESS_ACTIVE_PROFILE_MODE
    cross_harness_clear_config_vars
    _CROSS_HARNESS_ACTIVE_LOADED_KEYS=""
    if [[ -n "$explicit" ]]; then
      active_file="$explicit"
    else
      cross_harness_resolve_active_profile || return $?
      active_file="$_CROSS_HARNESS_ACTIVE_PROFILE_FILE"
    fi
    cross_harness_load_config_file "$active_file" || return $?
    CROSS_HARNESS_CONFIG_FILE="$active_file"
    CROSS_HARNESS_CONFIG_FILES="$active_file"
    export CROSS_HARNESS_CONFIG_FILE CROSS_HARNESS_CONFIG_FILES
    return 0
  fi

  if [[ -n "${_CROSS_HARNESS_ACTIVE_LOADED_KEYS:-}" ]]; then
    for k in $_CROSS_HARNESS_ACTIVE_LOADED_KEYS; do
      unset "$k"
    done
    _CROSS_HARNESS_ACTIVE_LOADED_KEYS=""
  fi

  repo_config="$(cross_harness_repo_root)/.cross-harness.env"
  home_config="$(cross_harness_home_config)"

  # Apply lowest to highest precedence. Each file only overrides keys it defines.
  for config_file in "$home_config" "$repo_config" "$explicit"; do
    [[ -n "$config_file" && -f "$config_file" ]] || continue
    cross_harness_load_config_file "$config_file" || return $?
    if [[ -n "$config_files" ]]; then
      config_files="$config_files:$config_file"
    else
      config_files="$config_file"
    fi
  done

  if [[ -n "$explicit" && -f "$explicit" ]]; then
    CROSS_HARNESS_CONFIG_FILE="$explicit"
  elif [[ -f "$repo_config" ]]; then
    CROSS_HARNESS_CONFIG_FILE="$repo_config"
  elif [[ -n "$home_config" && -f "$home_config" ]]; then
    CROSS_HARNESS_CONFIG_FILE="$home_config"
  fi
  export CROSS_HARNESS_CONFIG_FILE
  CROSS_HARNESS_CONFIG_FILES="$config_files"
  export CROSS_HARNESS_CONFIG_FILES
}

cross_harness_var_name() {
  local provider="$1" field="$2" profile="$3"
  local provider_upper field_upper profile_upper
  provider_upper="$(printf '%s' "$provider" | tr '[:lower:]' '[:upper:]')"
  field_upper="$(printf '%s' "$field" | tr '[:lower:]' '[:upper:]')"
  profile_upper="$(printf '%s' "$profile" | tr '[:lower:]' '[:upper:]')"
  printf 'CROSS_HARNESS_%s_%s_%s' "$provider_upper" "$field_upper" "$profile_upper"
}

cross_harness_model() {
  local provider="$1" profile="$2"
  local key
  key="$(cross_harness_var_name "$provider" model "$profile")"
  printf '%s' "${!key:-}"
}

cross_harness_fallback_model() {
  local provider="$1" profile="$2"
  local key
  key="$(cross_harness_var_name "$provider" fallback_model "$profile")"
  printf '%s' "${!key:-}"
}

cross_harness_escalation_model() {
  local provider="$1" profile="$2"
  local key
  key="$(cross_harness_var_name "$provider" escalation_model "$profile")"
  printf '%s' "${!key:-}"
}

cross_harness_effort() {
  local provider="$1" profile="$2" default="$3"
  local key
  key="$(cross_harness_var_name "$provider" effort "$profile")"
  printf '%s' "${!key:-$default}"
}

cross_harness_escalation_effort() {
  local provider="$1" profile="$2"
  local key
  key="$(cross_harness_var_name "$provider" escalation_effort "$profile")"
  printf '%s' "${!key:-}"
}

# --- role -> provider resolution -------------------------------------------
# CROSS_HARNESS_PROVIDER_<ROLE>_<PROFILE> beats CROSS_HARNESS_PROVIDER_<ROLE>, which
# beats the built-in default passed by the caller.
cross_harness_role_key() {
  local role="$1"
  printf '%s' "$role" | tr '[:lower:]-' '[:upper:]_'
}

cross_harness_role_provider_key() {
  local role="$1" profile="${2:-}"
  local role_upper profile_upper
  role_upper="$(cross_harness_role_key "$role")"
  if [[ -n "$profile" ]]; then
    profile_upper="$(printf '%s' "$profile" | tr '[:lower:]' '[:upper:]')"
    printf 'CROSS_HARNESS_PROVIDER_%s_%s' "$role_upper" "$profile_upper"
  else
    printf 'CROSS_HARNESS_PROVIDER_%s' "$role_upper"
  fi
}

# Prints the provider name for a role; empty means "use the built-in default".
cross_harness_role_provider() {
  local role="$1" profile="$2" key value
  key="$(cross_harness_role_provider_key "$role" "$profile")"
  value="${!key:-}"
  if [[ -z "$value" ]]; then
    key="$(cross_harness_role_provider_key "$role")"
    value="${!key:-}"
  fi
  printf '%s' "$value" | tr '[:upper:]' '[:lower:]'
}

# Prints the config key that decided the provider for a role (for audit lines).
cross_harness_role_provider_source() {
  local role="$1" profile="$2" key
  key="$(cross_harness_role_provider_key "$role" "$profile")"
  if [[ -n "${!key:-}" ]]; then
    cross_harness_value_source "$key"
    return
  fi
  key="$(cross_harness_role_provider_key "$role")"
  if [[ -n "${!key:-}" ]]; then
    cross_harness_value_source "$key"
    return
  fi
  printf 'default'
}

# Built-in role -> provider defaults (single source of truth for create-workers.sh and validate-stage.sh).
cross_harness_role_default_provider() {
  case "$1" in
    design-reviewer|implementer) printf 'codex' ;;
    *) printf 'claude' ;;
  esac
}

# Effective provider for a role under a profile: config (<ROLE>_<PROFILE>, <ROLE>) else the built-in default (or fail in active mode).
cross_harness_effective_role_provider() {
  local role="$1" profile="$2" value
  value="$(cross_harness_role_provider "$role" "$profile")"
  if [[ -n "$value" ]]; then
    printf '%s' "$value"
    return 0
  fi
  if [[ "${CROSS_HARNESS_ACTIVE_PROFILE_MODE:-0}" == "1" ]]; then
    return 1
  fi
  printf '%s' "$(cross_harness_role_default_provider "$role")"
}

# Effective providers (unique, one per line) assigned to any design author role
# (spec, requirements, designer) under <profile>. Returns 1 in active mode when none is configured.
cross_harness_design_author_providers() {
  local profile="$1" spec_prov req_prov des_prov p seen=" " found=0
  spec_prov="$(cross_harness_role_provider spec "$profile")"
  if [[ -z "$spec_prov" && "${CROSS_HARNESS_ACTIVE_PROFILE_MODE:-0}" != "1" ]]; then
    spec_prov="$(cross_harness_role_default_provider spec)"
  fi
  req_prov="$(cross_harness_role_provider requirements "$profile")"
  [[ -n "$req_prov" ]] || req_prov="$spec_prov"
  des_prov="$(cross_harness_role_provider designer "$profile")"
  [[ -n "$des_prov" ]] || des_prov="$spec_prov"

  for p in "$spec_prov" "$req_prov" "$des_prov"; do
    [[ -n "$p" ]] || continue
    if [[ "$seen" != *" $p "* ]]; then
      seen+="$p "
      printf '%s\n' "$p"
      found=1
    fi
  done
  [[ "$found" -eq 1 ]]
}

# The primary design author provider (for single-provider callers).
cross_harness_design_author_provider() {
  local first
  first="$(cross_harness_design_author_providers "$1" || true)"
  first="${first%%$'\n'*}"
  [[ -n "$first" ]] || return 1
  printf '%s' "$first"
}

cross_harness_family_override() {
  local provider="$1" key
  key="CROSS_HARNESS_FAMILY_$(printf '%s' "$provider" | tr '[:lower:]' '[:upper:]')"
  printf '%s' "${!key:-}"
}

cross_harness_value_source() {
  local key="$1" config_file
  if [[ "${CROSS_HARNESS_ACTIVE_PROFILE_MODE:-0}" == "1" ]]; then
    config_file="${CROSS_HARNESS_CONFIG_FILE:-}"
    if [[ -n "$config_file" && " ${_CROSS_HARNESS_ACTIVE_LOADED_KEYS:-} " == *" ${key} "* ]]; then
      printf 'config:%s' "$config_file"
    else
      printf 'default'
    fi
    return
  fi
  local explicit repo_config home_config
  explicit="$(cross_harness_explicit_config)"
  repo_config="$(cross_harness_repo_config)"
  home_config="$(cross_harness_home_config)"
  for config_file in "$explicit" "$repo_config" "$home_config"; do
    if [[ -n "$config_file" && -f "$config_file" ]] && cross_harness_config_has_key "$config_file" "$key"; then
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
