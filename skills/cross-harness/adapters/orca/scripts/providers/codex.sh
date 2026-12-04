#!/usr/bin/env bash
# cross-harness-orca provider plugin: Codex CLI (OpenAI family).
#
# Sourced by create-workers.sh (never executed directly). Provider contract is
# documented in providers/README.md. Behaviour here is a verbatim port of the
# former inline Codex branch of create-workers.sh.

provider_codex_display() { printf 'Codex'; }

provider_codex_family() { printf 'openai'; }

# Profile default effort (config key CROSS_HARNESS_CODEX_EFFORT_<PROFILE> wins).
provider_codex_default_effort() {
  case "$1" in
    records) printf 'low' ;;
    *) printf 'high' ;;
  esac
}

provider_codex_valid_effort() {
  case "$1" in low|medium|high|xhigh|max) return 0 ;; *) return 1 ;; esac
}

provider_codex_model_recognized() {
  local model="$1" command output rc
  command="${CROSS_HARNESS_CODEX_MODEL_LIST_CMD:-}"
  if [[ -z "$command" ]]; then
    preflight_unavailable "$model" "CROSS_HARNESS_CODEX_MODEL_LIST_CMD"
    return 0
  fi
  set +e
  output="$(run_preflight_command "$command" 2>/dev/null)"
  rc=$?
  set -e
  if [[ "$rc" -ne 0 ]]; then
    preflight_unavailable "$model" "CROSS_HARNESS_CODEX_MODEL_LIST_CMD"
    return 0
  fi
  printf '%s' "$output" | python3 -c '
import json, sys
try:
    data = json.load(sys.stdin)
    models = data.get("models", data if isinstance(data, list) else [])
    slugs = {item.get("slug") for item in models if isinstance(item, dict)}
    raise SystemExit(0 if sys.argv[1] in slugs else 1)
except SystemExit:
    raise
except Exception:
    raise SystemExit(1)
' "$model" || model_not_recognized "$model"
}

provider_codex_home_dir() {
  printf '%s/codex-home-shared' "$guard_dir"
}

# Whether this slot runs with the isolated CODEX_HOME that carries the Stop hook.
_codex_uses_isolated_home() {
  local override_cmd="$1"
  [[ -z "$override_cmd" || "$override_cmd" != *"CODEX_HOME="* ]]
}

_codex_is_readonly_role() {
  case "$1" in reviewer|design-reviewer|diagnosis|validator) return 0 ;; *) return 1 ;; esac
}

_codex_worker_tmp_dir() {
  printf '%s/tmp-%s' "$guard_dir" "$1"
}

# provider_codex_build_command <role> <model> <effort> <guard_id> <override_cmd>
provider_codex_build_command() {
  local role="$1" model="$2" effort="$3" guard_id="$4" override_cmd="$5"
  local codex_home_dir command codex_sandbox worker_tmp_dir=""
  codex_home_dir="$(provider_codex_home_dir)"
  if _codex_is_readonly_role "$role"; then
    worker_tmp_dir="$(_codex_worker_tmp_dir "$guard_id")"
  fi

  if [[ -z "$override_cmd" ]]; then
    # Implementation workers must never block on interactive approval prompts:
    # -a never fails closed and returns the error to the model instead of prompting;
    # -s workspace-write confines writes to the checkout (reports must go to in-repo
    # paths such as outputs/, not session scratchpads outside the workspace).
    # network_access=true is required: the default workspace-write sandbox also blocks
    # the Orca IPC socket, which would prevent workers from sending worker_done.
    codex_sandbox="workspace-write"
    command="env ORCA_CROSS_HARNESS_WORKER=1 ORCA_WORKER_GUARD_ID=$(shell_quote "$guard_id") ORCA_WORKER_PROVIDER=codex CODEX_HOME=$(shell_quote "$codex_home_dir")"
    if [[ -n "$worker_tmp_dir" ]]; then
      command+=" PYTHONDONTWRITEBYTECODE=1 TMPDIR=$(shell_quote "$worker_tmp_dir")"
    fi
    command+=" codex -a never -s $codex_sandbox -c sandbox_workspace_write.network_access=true"
    if [[ -n "$worker_tmp_dir" ]]; then
      command+=" -c $(shell_quote "sandbox_workspace_write.writable_roots=[\"$worker_tmp_dir\"]")"
    fi
    [[ -n "$model" ]] && command+=" --model $(shell_quote "$model")"
    command+=" -c $(shell_quote "model_reasoning_effort=\"$effort\"")"
  else
    local env_vars=(
      "ORCA_CROSS_HARNESS_WORKER=1"
      "ORCA_WORKER_GUARD_ID=$(shell_quote "$guard_id")"
      "ORCA_WORKER_PROVIDER=codex"
    )
    if [[ "$override_cmd" != *"CODEX_HOME="* ]]; then
      env_vars+=("CODEX_HOME=$(shell_quote "$codex_home_dir")")
    fi
    if [[ -n "$worker_tmp_dir" ]]; then
      env_vars+=("PYTHONDONTWRITEBYTECODE=1" "TMPDIR=$(shell_quote "$worker_tmp_dir")")
    fi
    command="$(inject_worker_env "$override_cmd" "${env_vars[@]}")"
  fi
  if [[ -n "$cwd" && "$command" != *" -C "* && "$command" != *" --cd "* && "$command" != *" --cd="* ]]; then
    command+=" -C $(shell_quote "$cwd")"
  fi
  printf '%s' "$command"
}

provider_codex_pretrust() {
  local target_dir="$1"
  # Codex: ~/.codex/config.toml [projects."<path>"] trust_level = "trusted"
  local codex_cfg="$HOME/.codex/config.toml"
  if [[ -f "$codex_cfg" ]] && ! grep -qF "[projects.\"$target_dir\"]" "$codex_cfg"; then
    printf '\n[projects."%s"]\ntrust_level = "trusted"\n' "$target_dir" >> "$codex_cfg"
    echo "已预信任 Codex 目录: $target_dir" >&2
  fi
}

_codex_prepare_guard_home() {
  local target_home="$1"
  local stop_hook="$2"
  local trust_dir="$3"
  mkdir -p "$target_home"
  if [[ -f "$HOME/.codex/config.toml" ]]; then
    ln -sf "$HOME/.codex/config.toml" "$target_home/config.toml"
  elif [[ -n "$trust_dir" && -d "$trust_dir" ]]; then
    printf '[projects."%s"]\ntrust_level = "trusted"\n' "$trust_dir" >"$target_home/config.toml"
  fi
  if [[ -f "$HOME/.codex/auth.json" ]]; then
    ln -sf "$HOME/.codex/auth.json" "$target_home/auth.json"
  fi
  python3 - "$target_home/hooks.json" "$HOME/.codex/hooks.json" "$HOME/.orca/agent-hooks/codex-hook.sh" "$stop_hook" <<'PY'
import json, os, shlex, sys, tempfile

out_path, src_hooks_path, orca_hook_script, stop_hook_path = sys.argv[1:5]
hooks_out = {}

if os.path.isfile(src_hooks_path):
    try:
        src_data = json.load(open(src_hooks_path, encoding="utf-8"))
        for event_name, groups in (src_data.get("hooks") or {}).items():
            if not isinstance(groups, list):
                continue
            kept_groups = []
            for grp in groups:
                if not isinstance(grp, dict):
                    continue
                kept_handlers = []
                for handler in (grp.get("hooks") or []):
                    if not isinstance(handler, dict):
                        continue
                    cmd = str(handler.get("command") or "")
                    if "orca-agent-hook-form=" in cmd or "codex-hook.sh" in cmd:
                        kept_handlers.append(handler)
                if kept_handlers:
                    new_grp = dict(grp)
                    new_grp["hooks"] = kept_handlers
                    kept_groups.append(new_grp)
            if kept_groups:
                hooks_out[event_name] = kept_groups
    except Exception:
        hooks_out = {}

if not hooks_out and os.path.isfile(orca_hook_script):
    orca_cmd = f"/bin/sh {shlex.quote(orca_hook_script)} || :"
    for ev in ("PreToolUse", "PostToolUse", "PermissionRequest", "UserPromptSubmit", "SessionStart", "Stop"):
        hooks_out[ev] = [{"hooks": [{"type": "command", "command": orca_cmd, "timeout": 10}]}]

stop_entry = {
    "hooks": [
        {
            "type": "command",
            "command": f"bash {shlex.quote(stop_hook_path)}",
            "timeout": 15,
        }
    ]
}
hooks_out.setdefault("Stop", []).append(stop_entry)

rendered_bytes = (json.dumps({"hooks": hooks_out}, ensure_ascii=False, indent=2) + "\n").encode("utf-8")
existing_bytes = None
if os.path.isfile(out_path):
    try:
        with open(out_path, "rb") as fh:
            existing_bytes = fh.read()
    except OSError:
        existing_bytes = None
if existing_bytes != rendered_bytes:
    fd, tmp_path = tempfile.mkstemp(prefix=".hooks.json.", dir=os.path.dirname(out_path) or ".")
    try:
        with os.fdopen(fd, "wb") as fh:
            fh.write(rendered_bytes)
        os.chmod(tmp_path, 0o644)
        os.replace(tmp_path, out_path)
    except Exception:
        if os.path.exists(tmp_path):
            os.unlink(tmp_path)
        raise
PY
}

# provider_codex_prepare_guard <role> <guard_id> <override_cmd>
provider_codex_prepare_guard() {
  local role="$1" guard_id="$2" override_cmd="$3"
  if _codex_is_readonly_role "$role"; then
    mkdir -p "$(_codex_worker_tmp_dir "$guard_id")"
  fi
  if _codex_uses_isolated_home "$override_cmd"; then
    _codex_prepare_guard_home "$(provider_codex_home_dir)" "$worker_stop_hook" "${cwd:-$worktree_path}"
  fi
}

_codex_send_menu_choice() {
  local handle="$1" choice="$2" out_file="$3"
  orca terminal send --terminal "$handle" --text "$choice" --json >"$out_file" || true
  sleep 0.3
  orca terminal send --terminal "$handle" --enter --json >>"$out_file" || true
}

# 启动阻断串行处置（实测记录：新目录首跑按序出现 trust-workspace → update-prompt → hooks-review-prompt）：
# Orca 版本差异：旧版返回 codex-* 前缀，1.4.240 实测返回 agent-* 前缀（实测兼容），两种都要识别。
# trust-workspace 直接回车（默认选中 1.Trust and continue）；update-prompt 发 "2"+回车（Skip）；
# hooks-review 两种 UI 变体：先发 "t"（老版 Press t to trust all），仍阻断则发 "2"+回车（新版菜单 Trust all and continue）
# provider_codex_post_start <handle> <tmp_dir> <timeout_ms> <wait_json>
provider_codex_post_start() {
  local codex_handle="$1" tmp_dir="$2" timeout_ms="$3" wait_json="$4"
  local _blocked_round codex_wait_info codex_satisfied codex_blocked_reason codex_screen
  for _blocked_round in 1 2 3 4; do
    codex_wait_info="$(python3 - "$wait_json" <<'PY'
import json, sys
try:
    data = json.load(open(sys.argv[1], encoding="utf-8"))
except Exception:
    data = {}
wait = (data.get("result") or {}).get("wait") or {}
satisfied = "true" if wait.get("satisfied") else "false"
reason = wait.get("blockedReason") or ""
print(f"{satisfied}\t{reason}")
PY
)"
    codex_satisfied="${codex_wait_info%%$'\t'*}"
    codex_blocked_reason="${codex_wait_info#*$'\t'}"
    if [[ "$codex_satisfied" == "true" ]]; then
      break
    fi
    case "$codex_blocked_reason" in
      codex-update-prompt|agent-update-prompt)
        _codex_send_menu_choice "$codex_handle" "2" "$tmp_dir/codex-update-skip.json"
        orca terminal wait --terminal "$codex_handle" --for tui-idle --timeout-ms "$timeout_ms" --json >"$wait_json" || true
        ;;
      codex-trust-workspace|agent-trust-workspace)
        orca terminal send --terminal "$codex_handle" --enter --json >"$tmp_dir/codex-trust-ws.json"
        orca terminal wait --terminal "$codex_handle" --for tui-idle --timeout-ms "$timeout_ms" --json >"$wait_json" || true
        ;;
      codex-hooks-review-prompt|agent-hooks-review-prompt)
        codex_screen="$(orca terminal read --terminal "$codex_handle" --limit 25 2>/dev/null || true)"
        if [[ "$codex_screen" == *"Trust all and continue"* || "$codex_screen" == *"enter confirm"* ]]; then
          _codex_send_menu_choice "$codex_handle" "2" "$tmp_dir/codex-hooks-trust.json"
        elif [[ "$_blocked_round" -le 2 ]]; then
          orca terminal send --terminal "$codex_handle" --text "t" --json >"$tmp_dir/codex-hooks-trust.json"
        else
          _codex_send_menu_choice "$codex_handle" "2" "$tmp_dir/codex-hooks-trust.json"
        fi
        orca terminal wait --terminal "$codex_handle" --for tui-idle --timeout-ms "$timeout_ms" --json >"$wait_json" || true
        ;;
      *)
        codex_screen="$(orca terminal read --terminal "$codex_handle" --limit 25 2>/dev/null || true)"
        if [[ "$codex_screen" == *"Hooks need review"* || "$codex_screen" == *"Trust all and continue"* ]]; then
          _codex_send_menu_choice "$codex_handle" "2" "$tmp_dir/codex-hooks-trust.json"
          orca terminal wait --terminal "$codex_handle" --for tui-idle --timeout-ms "$timeout_ms" --json >"$wait_json" || true
        elif [[ "$codex_screen" == *"Update available"* || "$codex_screen" == *"2. Skip"* ]]; then
          _codex_send_menu_choice "$codex_handle" "2" "$tmp_dir/codex-update-skip.json"
          orca terminal wait --terminal "$codex_handle" --for tui-idle --timeout-ms "$timeout_ms" --json >"$wait_json" || true
        else
          break
        fi
        ;;
    esac
  done
}

provider_codex_result_extras() { printf '{}'; }
