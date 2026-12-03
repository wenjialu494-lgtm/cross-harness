#!/usr/bin/env bash
# url-contract.sh — Plugin Gate (G2): URL 契约测试（仅 WARN 不阻断）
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
      echo "Usage: url-contract.sh --task-dir <dir> [--repo <dir>] [--base <ref>] [--diff-file <file>] [--strict-diff 0|1] [--tier <t>] [--stage <s>] [--strict-escape 0|1] [--gates-manifest <file>]"
      exit 0 ;;
    *)
      echo "Unknown option: $1" >&2
      exit 2 ;;
  esac
done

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
  if [[ -z "$diff_files" && ${#corpus_files[@]} -gt 0 ]]; then
    diff_files="$(cat "${corpus_files[@]}" 2>/dev/null | grep -oE '[A-Za-z0-9_./-]+\.(html|java|js|ts|tsx|jsx|vue|py|go|sql|xml)' | sort -u || true)"
  fi
fi

if printf '%s\n' "$diff_files" | grep -qE '\.(html|js|vue|ts|tsx|jsx)$' \
  && printf '%s\n' "$diff_files" | grep -qE '(controller.*\.java|Controller\.java|router.*\.py|routers/.*\.py|views\.py)$'; then
  if grep_corpus '契约测试|ContractTest|契约交叉'; then
    echo "OK G2 URL 契约测试: 契约测试记录存在"
    exit 0
  else
    echo "WARN G2 URL 契约测试: diff 同含页面与 controller，请人工确认前端 URL×后端映射契约测试存在"
    exit 11
  fi
else
  echo "OK G2 URL 契约测试: N/A（diff 未同时触及页面与 controller）"
  exit 10
fi
