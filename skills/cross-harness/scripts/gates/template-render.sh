#!/usr/bin/env bash
# template-render.sh — Plugin Gate (G1): 模板渲染测试校验
# Exit codes: 0=OK, 10=N/A, 11=WARN, 5=FAIL, 2=usage error
set -euo pipefail

task_dir=""
repo=""
base=""
diff_file=""
strict_diff="0"
tier=""
stage=""
strict_escape="0"
gates_manifest=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --task-dir) task_dir="${2:-}"; shift 2 ;;
    --repo) repo="${2:-}"; shift 2 ;;
    --base) base="${2:-}"; shift 2 ;;
    --diff-file) diff_file="${2:-}"; shift 2 ;;
    --strict-diff) strict_diff="${2:-0}"; shift 2 ;;
    --tier) tier="${2:-}"; shift 2 ;;
    --stage) stage="${2:-}"; shift 2 ;;
    --strict-escape) strict_escape="${2:-0}"; shift 2 ;;
    --gates-manifest) gates_manifest="${2:-}"; shift 2 ;;
    -h|--help)
      echo "Usage: template-render.sh --task-dir <dir> [--repo <dir>] [--base <ref>] [--diff-file <file>] [--strict-diff 0|1] [--tier <t>] [--stage <s>] [--strict-escape 0|1] [--gates-manifest <file>]"
      exit 0 ;;
    *)
      echo "Unknown option: $1" >&2
      exit 2 ;;
  esac
done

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

corpus_files=()
if [[ -n "$task_dir" && -f "$task_dir/task_plan.md" ]]; then
  corpus_files+=("$task_dir/task_plan.md")
fi
if [[ -n "$task_dir" ]]; then
  record_file="$task_dir/06-过程记录.md"
  [[ -f "$record_file" ]] || record_file="$task_dir/05-过程记录.md"
  if [[ -f "$record_file" ]]; then
    corpus_files+=("$record_file")
  fi
fi

grep_corpus() {
  [[ ${#corpus_files[@]} -gt 0 ]] || return 1
  cat "${corpus_files[@]}" 2>/dev/null | grep -Eq "$1"
}

diff_files=""
if [[ -n "$diff_file" && -f "$diff_file" ]]; then
  diff_files="$(cat "$diff_file")"
else
  if [[ -n "$repo" && -n "$base" ]]; then
    diff_files="$(git -C "$repo" diff --name-only "$base"...HEAD 2>/dev/null || true)"
  fi
  if [[ -n "$diff_files" ]]; then
    strict_diff="1"
  else
    strict_diff="0"
    if [[ ${#corpus_files[@]} -gt 0 ]]; then
      diff_files="$(cat "${corpus_files[@]}" 2>/dev/null | grep -oE '[A-Za-z0-9_./-]+\.(html|java|js|ts|tsx|jsx|vue|py|go|sql|xml)' | sort -u || true)"
    fi
  fi
fi

if [[ -z "$gates_manifest" && -n "$task_dir" && -f "$task_dir/task_plan.md" ]]; then
  task_id="$(yaml_scalar task_id "$task_dir/task_plan.md")"
  for candidate in \
    "$task_dir/evidence/gates.json" \
    "${task_id:+$task_dir/outputs/$task_id/evidence/gates.json}" \
    "${repo:+${task_id:+$repo/outputs/$task_id/evidence/gates.json}}" \
    "${task_id:+$PWD/outputs/$task_id/evidence/gates.json}"; do
    if [[ -n "$candidate" && -f "$candidate" ]]; then
      gates_manifest="$candidate"
      break
    fi
  done
fi

tpl_hit=0
if [[ "$strict_diff" == "1" ]]; then
  if printf '%s\n' "$diff_files" | grep -q 'templates/.*\.html'; then
    tpl_hit=1
  fi
else
  if printf '%s\n' "$diff_files" | grep -q '\.html'; then
    tpl_hit=1
  fi
fi

if [[ "$tpl_hit" -eq 0 ]]; then
  echo "OK G1 模板渲染测试: N/A（diff 未触及 templates/**）"
  exit 10
fi

gates_json_has() {
  local key="$1"
  [[ -n "$gates_manifest" && -f "$gates_manifest" ]] && jq -e --arg k "$key" '.[$k] | type == "object"' "$gates_manifest" >/dev/null 2>&1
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

if gates_json_has "template_render"; then
  g1_err="$(gates_json_pass_error "template_render")"
  if [[ -z "$g1_err" ]]; then
    echo "OK G1 模板渲染测试: gates.json template_render 校验通过"
    exit 0
  else
    echo "FAIL G1 模板渲染测试: gates.json template_render 校验失败：${g1_err}"
    exit 5
  fi
elif grep_corpus '渲染级|WebContext|TemplateEngine|RenderTest|ParseTest|渲染测试'; then
  echo "OK G1 模板渲染测试: 渲染级测试记录存在（旧 Markdown 文本匹配）"
  exit 0
else
  echo "FAIL G1 模板渲染测试: diff 触及 templates/**.html，但无 gates.json.template_render 或渲染级测试证据（纯字符串断言不构成证据）"
  exit 5
fi
