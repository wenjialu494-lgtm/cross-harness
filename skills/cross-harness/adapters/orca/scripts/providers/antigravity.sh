#!/usr/bin/env bash
# cross-harness-orca provider plugin: Google Antigravity CLI (`agy`, Google family).
#
# Sourced by create-workers.sh (never executed directly). Contract: providers/README.md.
#
# Guard model (verified against agy hooks docs + live runs):
#   * agy never loads hooks from --settings, so the worker guard is installed once as a named
#     global hook (~/.gemini/config/hooks.json -> "cross-harness-orca-worker"). Both handlers are
#     no-ops unless ORCA_CROSS_HARNESS_WORKER=1, so human agy sessions are unaffected.
#   * Per worker state travels through env vars set in the launch command:
#       ORCA_WORKER_GUARD_ID   -> agy-stop-hook.sh / worker-stop-hook.sh state file
#       ORCA_AGY_POLICY_FILE   -> agy-pre-tool-guard.sh role policy (command allowlist, write gate)
#       ORCA_SCOPE_FILE        -> optional .orca-scope.json write scope (shared with scope-guard.sh)
#   * The same policy also feeds `--settings` permissions so allowlisted commands (notably
#     `orca orchestration send`, which needs to leave the sandbox) never block on a prompt.

provider_antigravity_display() { printf 'Antigravity'; }

# Model id decides the family: agy also serves Claude models, which must count as Anthropic
# for the cross-family review guard. Override with CROSS_HARNESS_FAMILY_ANTIGRAVITY if needed.
provider_antigravity_family() {
  case "${1:-}" in
    claude-*) printf 'anthropic' ;;
    gpt-*|o[0-9]*|codex*) printf 'openai' ;;
    ""|gemini-*) printf 'google' ;;
    *) printf 'unknown' ;;
  esac
}

provider_antigravity_default_effort() {
  case "$1" in
    records) printf 'low' ;;
    *) printf 'high' ;;
  esac
}

provider_antigravity_valid_effort() {
  case "$1" in low|medium|high|xhigh|max) return 0 ;; *) return 1 ;; esac
}

# Model ids from `agy models` (first column). Override the lister with CROSS_HARNESS_ANTIGRAVITY_MODEL_LIST_CMD.
provider_antigravity_model_recognized() {
  local model="$1" command output rc
  command="${CROSS_HARNESS_ANTIGRAVITY_MODEL_LIST_CMD:-}"
  if [[ -z "$command" ]]; then
    command -v agy >/dev/null 2>&1 || { preflight_unavailable "$model" "agy models (agy not on PATH)"; return 0; }
    command="agy models | cut -f1"
  fi
  set +e
  output="$(run_preflight_command "$command" 2>/dev/null)"
  rc=$?
  set -e
  if [[ "$rc" -ne 0 ]]; then
    preflight_unavailable "$model" "agy models"
    return 0
  fi
  printf '%s\n' "$output" | grep -Fxq "$model" || model_not_recognized "$model"
}

_agy_policy_file() { printf '%s/agy-policy-%s.json' "$guard_dir" "$1"; }
_agy_settings_file() { printf '%s/agy-settings-%s.json' "$guard_dir" "$1"; }

# agy model ids may bake the effort in (gemini-4-hydrogen-high); only pass --effort for ids without one.
# Orchestrator ids (gemini-pro-orchestrator-*) never take --effort.
_agy_model_effort_suffix() {
  case "$1" in
    *-xhigh) printf 'xhigh' ;;
    *-high) printf 'high' ;;
    *-medium) printf 'medium' ;;
    *-low) printf 'low' ;;
  esac
}

_agy_is_readonly_role() {
  case "$1" in reviewer|design-reviewer|diagnosis|validator) return 0 ;; *) return 1 ;; esac
}

_agy_worker_tmp_dir() {
  printf '%s/tmp-%s' "$guard_dir" "$1"
}

# provider_antigravity_build_command <role> <model> <effort> <guard_id> <override_cmd>
provider_antigravity_build_command() {
  local role="$1" model="$2" effort="$3" guard_id="$4" override_cmd="$5"
  local command suffix scope_abs="" worker_tmp_dir=""
  if [[ -n "$scope_file" ]]; then
    [[ -f "$scope_file" ]] || { echo "--scope-file 不存在: $scope_file" >&2; exit 2; }
    scope_abs="$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$scope_file")"
  fi
  if _agy_is_readonly_role "$role"; then
    worker_tmp_dir="$(_agy_worker_tmp_dir "$guard_id")"
  fi
  local env_vars=(
    "ORCA_CROSS_HARNESS_WORKER=1"
    "ORCA_WORKER_GUARD_ID=$(shell_quote "$guard_id")"
    "ORCA_WORKER_PROVIDER=antigravity"
    "ORCA_AGY_POLICY_FILE=$(shell_quote "$(_agy_policy_file "$guard_id")")"
  )
  [[ -n "$worker_tmp_dir" ]] && env_vars+=("PYTHONDONTWRITEBYTECODE=1" "TMPDIR=$(shell_quote "$worker_tmp_dir")")
  [[ -n "$scope_abs" ]] && env_vars+=("ORCA_SCOPE_FILE=$(shell_quote "$scope_abs")")
  [[ "${no_commit:-0}" == "1" ]] && env_vars+=("ORCA_WORKER_NO_COMMIT=1")

  if [[ -z "$override_cmd" ]]; then
    command="agy"
    [[ -n "$model" ]] && command+=" --model $(shell_quote "$model")"
    suffix="$(_agy_model_effort_suffix "$model")"
    if [[ "$model" == *orchestrator* ]]; then
      : # Orchestrator planner/executor effort is set inside /model; standalone --effort does not apply to it.
    elif [[ -z "$suffix" ]]; then
      command+=" --effort $(shell_quote "$effort")"
    elif [[ "$suffix" != "$effort" ]]; then
      # Only an explicitly configured effort can contradict the model id; the profile default is not a choice.
      local effort_key
      effort_key="$(cross_harness_var_name antigravity effort "${profile:-standard}")"
      [[ -n "${!effort_key:-}" || -n "$(get_provider_cli effort antigravity)" ]] \
        && echo "WARN: antigravity model '$model' already encodes effort=$suffix; configured effort=$effort is not passed (pick a model id that matches, e.g. ...-$effort)." >&2
    fi
    command+=" --settings $(shell_quote "$(_agy_settings_file "$guard_id")")"
  else
    command="$override_cmd"
    if [[ "$command" != *"--settings"* ]]; then
      command+=" --settings $(shell_quote "$(_agy_settings_file "$guard_id")")"
    fi
  fi
  command="$(inject_worker_env "$command" "${env_vars[@]}")"
  if [[ -n "$cwd" && "$command" != cd\ * ]]; then
    command="cd $(shell_quote "$cwd") && $command"
  fi
  printf '%s' "$command"
}

provider_antigravity_pretrust() {
  local target_dir="$1"
  [[ -n "$target_dir" && -d "$target_dir" ]] || return 0
  # Antigravity CLI: ~/.gemini/antigravity-cli/settings.json trustedWorkspaces（原子写）
  python3 - "$target_dir" <<'PY'
import json, os, sys, tempfile

target = sys.argv[1]
real = os.path.realpath(target)
cfg_path = os.path.expanduser("~/.gemini/antigravity-cli/settings.json")
os.makedirs(os.path.dirname(cfg_path), exist_ok=True)
data = {}
if os.path.exists(cfg_path):
    try:
        raw = open(cfg_path, encoding="utf-8").read().strip()
        if raw:
            data = json.loads(raw)
    except Exception as exc:
        print(f"WARN: 读取 {cfg_path} 失败，跳过 Antigravity 目录预信任: {exc}", file=sys.stderr)
        sys.exit(0)
if not isinstance(data, dict):
    sys.exit(0)

trusted = data.get("trustedWorkspaces")
if not isinstance(trusted, list):
    trusted = []

added = []
for candidate in (target, real):
    if candidate and candidate not in trusted:
        trusted.append(candidate)
        added.append(candidate)

if added:
    data["trustedWorkspaces"] = trusted
    fd, tmp_path = tempfile.mkstemp(prefix=".settings.json.", dir=os.path.dirname(cfg_path) or ".")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            json.dump(data, fh, ensure_ascii=False, indent=2)
            fh.write("\n")
        os.replace(tmp_path, cfg_path)
        print(f"已预信任 Antigravity 目录: {', '.join(added)}", file=sys.stderr)
    except Exception:
        if os.path.exists(tmp_path):
            os.unlink(tmp_path)
        raise
PY
}

provider_antigravity_post_start() { return 0; }

# Global named hook entry (idempotent, only touches its own key, atomic write).
_agy_install_global_hooks() {
  local hooks_file="${CROSS_HARNESS_AGY_HOOKS_FILE:-${HOME:-}/.gemini/config/hooks.json}"
  [[ -n "$hooks_file" ]] || return 0
  mkdir -p "$(dirname "$hooks_file")"
  python3 - "$hooks_file" "$SCRIPT_DIR/agy-pre-tool-guard.sh" "$SCRIPT_DIR/agy-stop-hook.sh" <<'PY'
import json, os, shlex, sys, tempfile

path, pre_guard, stop_hook = sys.argv[1:4]
data = {}
if os.path.isfile(path):
    try:
        raw = open(path, encoding="utf-8").read().strip()
        if raw:
            data = json.loads(raw)
    except Exception as exc:
        print(f"ERROR: cannot parse {path}: {exc}; refusing to overwrite it", file=sys.stderr)
        sys.exit(1)
if not isinstance(data, dict):
    print(f"ERROR: {path} is not a JSON object; refusing to overwrite it", file=sys.stderr)
    sys.exit(1)

entry = {
    "PreToolUse": [{
        "matcher": "write_file|edit_file|write_to_file|replace_file_content|multi_replace_file_content|run_command|search_web|read_url_content|invoke_subagent|define_subagent|manage_subagents|schedule",
        "hooks": [{"type": "command", "command": f"bash {shlex.quote(pre_guard)}", "timeout": 15}],
    }],
    "Stop": [{"type": "command", "command": f"bash {shlex.quote(stop_hook)}", "timeout": 15}],
}
if data.get("cross-harness-orca-worker") == entry:
    sys.exit(0)
data["cross-harness-orca-worker"] = entry
fd, tmp = tempfile.mkstemp(prefix=".hooks.json.", dir=os.path.dirname(path) or ".")
try:
    with os.fdopen(fd, "w", encoding="utf-8") as fh:
        json.dump(data, fh, ensure_ascii=False, indent=2)
        fh.write("\n")
    os.replace(tmp, path)
    print(f"已安装 Antigravity worker 守卫 hook: {path}", file=sys.stderr)
except Exception:
    if os.path.exists(tmp):
        os.unlink(tmp)
    raise
PY
}

# provider_antigravity_prepare_guard <role> <guard_id> <override_cmd>
provider_antigravity_prepare_guard() {
  local role="$1" guard_id="$2"
  mkdir -p "$guard_dir"
  if _agy_is_readonly_role "$role"; then
    mkdir -p "$(_agy_worker_tmp_dir "$guard_id")"
  fi
  python3 - "$role" "$(_agy_policy_file "$guard_id")" "$(_agy_settings_file "$guard_id")" "${cwd:-$worktree_path}" "${no_commit:-0}" <<'PY'
import json, os, sys

role, policy_path, settings_path, trust_dir, no_commit_flag = sys.argv[1:6]
no_commit = no_commit_flag == "1"

GIT_READ = ["git status", "git diff", "git show", "git log", "git rev-parse", "git grep", "git -C"]
READERS = ["rg", "ls", "wc", "nl", "cat", "head", "tail", "pwd", "echo", "find"]
VERIFY = [
    "bash -n", "./test-scripts.sh", "mvn", "xmllint", "pytest",
    "python3 -m pytest", "python -m pytest", ".venv/bin/python -m pytest", ".venv/bin/pytest",
    "python3 -m unittest", ".venv/bin/python -m unittest",
    "python3 -m compileall", ".venv/bin/python -m compileall",
    "pnpm test", "pnpm run test", "npm test", "npx vitest",
]
ORCA = [
    "orca status",
    "orca orchestration check",
    "orca orchestration send",
    "orca orchestration ask",
    "orca orchestration reply",
    "orca orchestration task-update",
    "orca orchestration inbox",
]
EDITORS = ["sed", "awk", "ruby"]
IMPLEMENT = [
    "git add", "git commit", "git restore", "git stash list",
    "./mvnw", "./gradlew", "gradle", "npm run", "pnpm", "npx tsc", "go test", "cargo test",
    "python3", ".venv/bin/python", "mkdir", "cp", "mv",
]
VALIDATOR_EXTRA = [
    "curl", "orca browser", "orca computer",
    "npx playwright test", "pnpm playwright", "pnpm test:dev", "pnpm run test:dev",
]
# cross-harness Core #6: workers never fetch/pull/merge/rebase/push/checkout.
# cross-harness Core #3: full Playwright/E2E suites belong exclusively to validator;
# white-box reviewer never runs Playwright at all.
DENY = ["git push", "git fetch", "git pull", "git merge", "git rebase", "git checkout"]
E2E_FULL_DENY = [
    "pnpm test:dev", "pnpm run test:dev", "npm run test:dev",
    "pnpm test:e2e", "pnpm run test:e2e", "npm run test:e2e",
]
REVIEWER_PLAYWRIGHT_DENY = ["npx playwright", "pnpm playwright", "playwright"] + E2E_FULL_DENY

allow = GIT_READ + READERS + VERIFY + ORCA
if role != "diagnosis":
    allow += EDITORS
if role == "implementer":
    allow += IMPLEMENT
    DENY = DENY + E2E_FULL_DENY
if role == "reviewer":
    DENY = DENY + REVIEWER_PLAYWRIGHT_DENY
if role == "validator":
    allow += VALIDATOR_EXTRA
if no_commit:
    allow = [c for c in allow if c not in ("git add", "git commit")]
    DENY = DENY + ["git add", "git commit"]

policy = {
    "role": role,
    "allow_write": role != "diagnosis",
    "deny_tools": ["search_web", "read_url_content", "invoke_subagent", "define_subagent", "manage_subagents", "schedule"],
    "allow_commands": allow,
    "deny_commands": DENY,
}
os.makedirs(os.path.dirname(policy_path) or ".", exist_ok=True)
with open(policy_path, "w", encoding="utf-8") as fh:
    json.dump(policy, fh, ensure_ascii=False, indent=2)
    fh.write("\n")

settings = {"permissions": {
    "allow": [f"command({c})" for c in allow],
    "deny": [f"command({c})" for c in DENY],
}}
trusted = []
user_cfg = os.path.expanduser("~/.gemini/antigravity-cli/settings.json")
if os.path.isfile(user_cfg):
    try:
        existing = json.load(open(user_cfg, encoding="utf-8")).get("trustedWorkspaces")
        if isinstance(existing, list):
            trusted.extend(x for x in existing if isinstance(x, str) and x)
    except Exception:
        pass
effective_dir = trust_dir if (trust_dir and os.path.isdir(trust_dir)) else os.getcwd()
for candidate in (effective_dir, os.path.realpath(effective_dir)):
    if candidate and candidate not in trusted:
        trusted.append(candidate)
if trusted:
    settings["trustedWorkspaces"] = trusted
with open(settings_path, "w", encoding="utf-8") as fh:
    json.dump(settings, fh, ensure_ascii=False, indent=2)
    fh.write("\n")
PY
  _agy_install_global_hooks
}

provider_antigravity_result_extras() {
  python3 - <<'PY'
import json
print(json.dumps({"guard": "global-hook:cross-harness-orca-worker"}))
PY
}
