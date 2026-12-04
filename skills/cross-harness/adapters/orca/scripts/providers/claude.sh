#!/usr/bin/env bash
# cross-harness-orca provider plugin: Claude Code CLI (Anthropic family).
#
# Sourced by create-workers.sh (never executed directly). Provider contract is
# documented in providers/README.md. Behaviour here is a verbatim port of the
# former inline Claude branch of create-workers.sh; the only addition is the
# implementer tool allowlist so Claude can also be configured as implementer.

_CLAUDE_GIT_READ="Bash(git status:*),Bash(git status),Bash(git diff:*),Bash(git diff),Bash(git show:*),Bash(git show),Bash(git log:*),Bash(git log),Bash(git rev-parse:*),Bash(git grep:*),Bash(git -C:*)"

_CLAUDE_ORCA_READ_WRITE="Bash(orca status:*),Bash(orca orchestration check:*),Bash(orca orchestration send:*),Bash(orca orchestration ask:*),Bash(orca orchestration reply:*),Bash(orca orchestration task-update:*),Bash(orca orchestration inbox:*)"

_claude_reviewer_allowed_tools() {
  printf '%s' "Read,Glob,Grep,Edit,Write,${_CLAUDE_GIT_READ},Bash(rg:*),Bash(sed:*),Bash(awk:*),Bash(ls:*),Bash(ls),Bash(wc:*),Bash(bash -n:*),Bash(./test-scripts.sh*),Bash(mvn:*),Bash(JAVA_HOME=* mvn:*),Bash(xmllint:*),Bash(ruby:*),Bash(pytest:*),Bash(python3 -m pytest:*),Bash(python -m pytest:*),Bash(.venv/bin/python -m pytest:*),Bash(.venv/bin/pytest:*),Bash(PYTHONDONTWRITEBYTECODE=1 pytest:*),Bash(PYTHONDONTWRITEBYTECODE=1 python3 -m pytest:*),Bash(PYTHONDONTWRITEBYTECODE=1 .venv/bin/pytest:*),Bash(PYTHONDONTWRITEBYTECODE=1 .venv/bin/python -m pytest:*),Bash(python3 -m unittest:*),Bash(.venv/bin/python -m unittest:*),Bash(python3 -m compileall:*),Bash(.venv/bin/python -m compileall:*),Bash(pnpm test:*),Bash(pnpm run test:*),Bash(npm test:*),Bash(npx vitest:*),${_CLAUDE_ORCA_READ_WRITE}"
}

_claude_diagnosis_allowed_tools() {
  printf '%s' "Read,Glob,Grep,Bash(git status:*),Bash(git status),Bash(git diff:*),Bash(git diff),Bash(git show:*),Bash(git show),Bash(git log:*),Bash(git log),Bash(git rev-parse:*),Bash(git grep:*),Bash(git -C:*),Bash(rg:*),Bash(ls:*),Bash(ls),Bash(wc:*),Bash(nl:*),Bash(bash -n:*),Bash(./test-scripts.sh*),Bash(mvn:*),Bash(JAVA_HOME=* mvn:*),Bash(xmllint:*),Bash(pytest:*),Bash(python3 -m pytest:*),Bash(python -m pytest:*),Bash(.venv/bin/python -m pytest:*),Bash(.venv/bin/pytest:*),Bash(PYTHONDONTWRITEBYTECODE=1 pytest:*),Bash(PYTHONDONTWRITEBYTECODE=1 python3 -m pytest:*),Bash(PYTHONDONTWRITEBYTECODE=1 .venv/bin/pytest:*),Bash(PYTHONDONTWRITEBYTECODE=1 .venv/bin/python -m pytest:*),Bash(python3 -m unittest:*),Bash(.venv/bin/python -m unittest:*),Bash(python3 -m compileall:*),Bash(.venv/bin/python -m compileall:*),Bash(pnpm test:*),Bash(pnpm run test:*),Bash(npm test:*),Bash(npx playwright test:*),Bash(npx vitest:*),${_CLAUDE_ORCA_READ_WRITE}"
}

# Implementer = reviewer toolset + local commit + common build runners. Git
# fetch/pull/merge/rebase/push/checkout stay absent (cross-harness Core #6).
_claude_implementer_allowed_tools() {
  local extra="Bash(git restore:*),Bash(git stash list:*),Bash(./mvnw:*),Bash(./gradlew:*),Bash(gradle:*),Bash(npm run:*),Bash(pnpm:*),Bash(npx tsc:*),Bash(go test:*),Bash(cargo test:*),Bash(python3:*),Bash(.venv/bin/python:*),Bash(mkdir:*),Bash(cp:*),Bash(mv:*)"
  if [[ "${no_commit:-0}" != "1" ]]; then
    extra="Bash(git add:*),Bash(git commit:*),${extra}"
  fi
  printf '%s,%s' "$(_claude_reviewer_allowed_tools)" "$extra"
}

_claude_validator_allowed_tools() {
  printf '%s,Bash(npx playwright test:*),Bash(pnpm test:dev:*),Bash(pnpm run test:dev:*),Bash(curl:*),Bash(orca browser:*),Bash(orca computer:*)' "$(_claude_reviewer_allowed_tools)"
}

# provider_claude_allowed_tools <role>: honours --claude-allowed-tools override.
provider_claude_allowed_tools() {
  local role="$1"
  if [[ -n "${claude_allowed_tools:-}" ]]; then
    printf '%s' "$claude_allowed_tools"
    return
  fi
  case "$role" in
    diagnosis) _claude_diagnosis_allowed_tools ;;
    implementer) _claude_implementer_allowed_tools ;;
    validator) _claude_validator_allowed_tools ;;
    *) _claude_reviewer_allowed_tools ;;
  esac
}

provider_claude_display() { printf 'Claude'; }

provider_claude_family() { printf 'anthropic'; }

provider_claude_default_effort() {
  case "$1" in
    critical) printf 'xhigh' ;;
    records) printf 'low' ;;
    *) printf 'high' ;;
  esac
}

provider_claude_valid_effort() {
  case "$1" in low|medium|high|xhigh|max) return 0 ;; *) return 1 ;; esac
}

provider_claude_model_recognized() {
  local model="$1" list_command probe_command output rc
  list_command="${CROSS_HARNESS_CLAUDE_MODEL_LIST_CMD:-}"
  if [[ -n "$list_command" ]]; then
    set +e
    output="$(run_preflight_command "$list_command" 2>/dev/null)"
    rc=$?
    set -e
    if [[ "$rc" -ne 0 ]]; then
      preflight_unavailable "$model" "CROSS_HARNESS_CLAUDE_MODEL_LIST_CMD"
      return 0
    fi
    printf '%s\n' "$output" | grep -Fxq "$model" || model_not_recognized "$model"
    return 0
  fi
  probe_command="${CROSS_HARNESS_CLAUDE_MODEL_PROBE_CMD:-}"
  if [[ -z "$probe_command" ]]; then
    preflight_unavailable "$model" "CROSS_HARNESS_CLAUDE_MODEL_LIST_CMD/CROSS_HARNESS_CLAUDE_MODEL_PROBE_CMD"
    return 0
  fi
  set +e
  run_preflight_command "$probe_command" cross-harness-model-probe "$model" >/dev/null 2>&1
  rc=$?
  set -e
  [[ "$rc" -eq 0 ]] || preflight_unavailable "$model" "CROSS_HARNESS_CLAUDE_MODEL_PROBE_CMD"
}

_claude_settings_file() {
  printf '%s/claude-settings-%s.json' "$guard_dir" "$1"
}

_claude_is_readonly_role() {
  case "$1" in reviewer|design-reviewer|diagnosis|validator) return 0 ;; *) return 1 ;; esac
}

_claude_worker_tmp_dir() {
  printf '%s/tmp-%s' "$guard_dir" "$1"
}

# provider_claude_build_command <role> <model> <effort> <guard_id> <override_cmd>
provider_claude_build_command() {
  local role="$1" model="$2" effort="$3" guard_id="$4" override_cmd="$5"
  local command allowed_tools settings_file worker_tmp_dir=""
  allowed_tools="$(provider_claude_allowed_tools "$role")"
  settings_file="$(_claude_settings_file "$guard_id")"
  if _claude_is_readonly_role "$role"; then
    worker_tmp_dir="$(_claude_worker_tmp_dir "$guard_id")"
  fi

  if [[ -z "$override_cmd" ]]; then
    # Model-specific launch behavior stays with the configured CLI/model; the
    # launcher does not infer behavior from model names.
    command="env ORCA_CROSS_HARNESS_WORKER=1 ORCA_WORKER_GUARD_ID=$(shell_quote "$guard_id") ORCA_WORKER_PROVIDER=claude"
    if [[ -n "$worker_tmp_dir" ]]; then
      command+=" PYTHONDONTWRITEBYTECODE=1 TMPDIR=$(shell_quote "$worker_tmp_dir")"
    fi
    [[ -n "${CROSS_HARNESS_CLAUDE_CONTEXT_WINDOW:-}" ]] && command+=" CLAUDE_CODE_AUTO_COMPACT_WINDOW=$(shell_quote "${CROSS_HARNESS_CLAUDE_CONTEXT_WINDOW}")"
    command+=" claude"
    [[ -n "$model" ]] && command+=" --model $(shell_quote "$model")"
    command+=" --effort $(shell_quote "$effort")"
    command+=" --permission-mode $(shell_quote "$claude_permission_mode")"
    command+=" --allowedTools $(shell_quote "$allowed_tools")"
    if [[ -n "$scope_file" ]]; then
      # scope 护栏：hook settings 生成在 scope 文件旁（worker 启动时 --settings 引用），并绑定 ORCA_SCOPE_FILE
      [[ -f "$scope_file" ]] || { echo "--scope-file 不存在: $scope_file" >&2; exit 2; }
      local scope_file_abs hook_settings guard
      scope_file_abs="$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$scope_file")"
      hook_settings="$(dirname "$scope_file_abs")/.orca-hooks-settings.json"
      guard="$SCRIPT_DIR/scope-guard.sh"
      python3 - "$hook_settings" "$guard" "$scope_file_abs" "$worker_stop_hook" <<'PY'
import json, shlex, sys
cmd = f"ORCA_SCOPE_FILE={shlex.quote(sys.argv[3])} {shlex.quote(sys.argv[2])}"
stop_cmd = f"bash {shlex.quote(sys.argv[4])}"
json.dump({"hooks": {
    "PreToolUse": [
        {"matcher": "Edit|Write|NotebookEdit",
         "hooks": [{"type": "command", "command": cmd}]}
    ],
    "Stop": [
        {"hooks": [{"type": "command", "command": stop_cmd, "timeout": 15}]}
    ],
}}, open(sys.argv[1], "w"), ensure_ascii=False, indent=2)
PY
      command+=" --settings $(shell_quote "$hook_settings")"
    else
      command+=" --settings $(shell_quote "$settings_file")"
    fi
  else
    local env_vars=(
      "ORCA_CROSS_HARNESS_WORKER=1"
      "ORCA_WORKER_GUARD_ID=$(shell_quote "$guard_id")"
      "ORCA_WORKER_PROVIDER=claude"
    )
    if [[ -n "$worker_tmp_dir" ]]; then
      env_vars+=("PYTHONDONTWRITEBYTECODE=1" "TMPDIR=$(shell_quote "$worker_tmp_dir")")
    fi
    command="$(inject_worker_env "$override_cmd" "${env_vars[@]}")"
    if [[ "$command" != *"--settings"* ]]; then
      command+=" --settings $(shell_quote "$settings_file")"
    fi
  fi
  if [[ -n "$cwd" && "$command" != cd\ * ]]; then
    command="cd $(shell_quote "$cwd") && $command"
  fi
  printf '%s' "$command"
}

provider_claude_pretrust() {
  local target_dir="$1"
  # Claude: ~/.claude.json projects.<path>.hasTrustDialogAccepted = true（原子写，防并发建 worker 竞态写坏）
  python3 - "$target_dir" <<'PY'
import json, os, sys, tempfile
p = os.path.expanduser("~/.claude.json")
d = {}
if os.path.exists(p):
    try:
        raw = open(p, encoding="utf-8").read().strip()
        if raw:
            d = json.loads(raw)
    except Exception as exc:
        print(f"WARN: 读取 {p} 失败，跳过 Claude 目录预信任: {exc}", file=sys.stderr)
        sys.exit(0)
proj = d.setdefault("projects", {}).setdefault(sys.argv[1], {})
if not proj.get("hasTrustDialogAccepted"):
    proj["hasTrustDialogAccepted"] = True
    proj.setdefault("allowedTools", [])
    fd, tmp_path = tempfile.mkstemp(prefix=".claude.json.", dir=os.path.dirname(p) or ".")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            json.dump(d, fh, ensure_ascii=False, indent=2)
        os.replace(tmp_path, p)
        print(f"已预信任 Claude 目录: {sys.argv[1]}", file=sys.stderr)
    except Exception:
        if os.path.exists(tmp_path):
            os.unlink(tmp_path)
        raise
PY
}

# provider_claude_prepare_guard <role> <guard_id> <override_cmd>
provider_claude_prepare_guard() {
  local role="$1" guard_id="$2"
  if _claude_is_readonly_role "$role"; then
    mkdir -p "$(_claude_worker_tmp_dir "$guard_id")"
  fi
  [[ -z "$scope_file" ]] || return 0
  local out_path
  out_path="$(_claude_settings_file "$guard_id")"
  mkdir -p "$(dirname "$out_path")"
  python3 - "$out_path" "$worker_stop_hook" <<'PY'
import json, shlex, sys
out_path, stop_hook = sys.argv[1:3]
data = {
    "hooks": {
        "Stop": [
            {
                "hooks": [
                    {
                        "type": "command",
                        "command": f"bash {shlex.quote(stop_hook)}",
                        "timeout": 15,
                    }
                ]
            }
        ]
    }
}
with open(out_path, "w", encoding="utf-8") as fh:
    json.dump(data, fh, ensure_ascii=False, indent=2)
    fh.write("\n")
PY
}

provider_claude_post_start() { return 0; }

# provider_claude_result_extras <role>: extra JSON merged into the worker record.
provider_claude_result_extras() {
  local role="$1"
  python3 - "$claude_permission_mode" "$(provider_claude_allowed_tools "$role")" <<'PY'
import json, sys
print(json.dumps({"permissionMode": sys.argv[1], "allowedTools": sys.argv[2]}, ensure_ascii=False))
PY
}
