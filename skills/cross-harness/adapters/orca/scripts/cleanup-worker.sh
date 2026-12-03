#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: cleanup-worker.sh --worktree <path> --merged-into <git-ref> [--reports-dest <dir>] [--allow-no-code]

Harvest outputs/ without overwriting existing files, verify that the worker
worktree is clean and merged, then remove it with `orca worktree rm`.
The local worker branch is restored at its original commit if Orca removes it.
--allow-no-code records a verified report-only task; it never bypasses dirty
files, untracked files outside outputs/, or unmerged commits.
EOF
}

keep() {
  echo "KEEP: $*" >&2
  exit 1
}

worktree=""
merged_into=""
reports_dest=""
allow_no_code=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --worktree)
      [[ $# -ge 2 ]] || { usage >&2; exit 2; }
      worktree="$2"
      shift 2
      ;;
    --merged-into)
      [[ $# -ge 2 ]] || { usage >&2; exit 2; }
      merged_into="$2"
      shift 2
      ;;
    --reports-dest)
      [[ $# -ge 2 ]] || { usage >&2; exit 2; }
      reports_dest="$2"
      shift 2
      ;;
    --allow-no-code)
      allow_no_code=true
      shift
      ;;
    --help|-h)
      usage
      exit 0
      ;;
    *)
      echo "Unknown argument: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

[[ -n "$worktree" && -n "$merged_into" ]] || { usage >&2; exit 2; }
[[ -d "$worktree" ]] || keep "worktree path does not exist: $worktree"

worktree="$(cd "$worktree" && pwd -P)"
git -C "$worktree" rev-parse --is-inside-work-tree >/dev/null 2>&1 ||
  keep "not a git worktree: $worktree"

git_dir="$(git -C "$worktree" rev-parse --absolute-git-dir)"
common_dir="$(git -C "$worktree" rev-parse --git-common-dir)"
case "$common_dir" in
  /*) ;;
  *) common_dir="$worktree/$common_dir" ;;
esac
common_dir="$(cd "$common_dir" && pwd -P)"
[[ "$git_dir" != "$common_dir" ]] ||
  keep "refusing to remove the repository's main worktree: $worktree"

tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT

if [[ -n "$reports_dest" ]]; then
  case "$reports_dest" in
    "$worktree"|"$worktree"/*)
      keep "--reports-dest must be outside the worker worktree: $reports_dest"
      ;;
  esac
  mkdir -p "$reports_dest"
  reports_dest="$(cd "$reports_dest" && pwd -P)"
  case "$reports_dest" in
    "$worktree"|"$worktree"/*)
      keep "--reports-dest must be outside the worker worktree: $reports_dest"
      ;;
  esac
fi

copy_outputs() {
  local outputs_dir="$1"
  local destination="$2"
  local file_list="$tmp_dir/outputs-files"
  local source relative target

  [[ -d "$outputs_dir" ]] || return 0
  if ! find "$outputs_dir" -mindepth 1 -print0 >"$file_list"; then
    echo "ERROR: could not enumerate $outputs_dir" >&2
    return 1
  fi
  mkdir -p "$destination"

  while IFS= read -r -d '' source; do
    relative="${source#"$outputs_dir"/}"
    target="$destination/$relative"
    if [[ -d "$source" && ! -L "$source" ]]; then
      if [[ -e "$target" && ! -d "$target" ]]; then
        echo "ERROR: cannot copy directory $relative over an existing file" >&2
        return 1
      fi
      mkdir -p "$target"
      continue
    fi
    if [[ ! -f "$source" && ! -L "$source" ]]; then
      echo "ERROR: unsupported file type in outputs: $relative" >&2
      return 1
    fi
    if [[ -d "$target" && ! -L "$target" ]]; then
      echo "ERROR: cannot copy file $relative over an existing directory" >&2
      return 1
    fi
    if [[ -L "$target" ]]; then
      if [[ -L "$source" && "$(readlink "$source")" == "$(readlink "$target")" ]]; then
        echo "SKIP identical report: $relative"
        continue
      fi
      echo "ERROR: report collision at $relative; existing symlink differs" >&2
      return 1
    fi
    if [[ -e "$target" ]]; then
      if [[ -f "$source" && -f "$target" ]] && cmp -s "$source" "$target"; then
        echo "SKIP identical report: $relative"
        continue
      fi
      echo "ERROR: report collision at $relative; existing file differs" >&2
      return 1
    fi
    mkdir -p "$(dirname "$target")"
    if ! cp -P "$source" "$target"; then
      echo "ERROR: failed to copy outputs/$relative" >&2
      return 1
    fi
    echo "COPIED report: $relative"
  done <"$file_list"
}

if [[ -n "$reports_dest" ]]; then
  copy_outputs "$worktree/outputs" "$reports_dest" ||
    keep "report harvesting failed; worktree retained"
fi

if ! git -C "$worktree" diff --quiet --; then
  keep "tracked worktree files have unstaged changes"
fi
if ! git -C "$worktree" diff --cached --quiet --; then
  keep "tracked worktree files have staged changes"
fi

untracked_list="$tmp_dir/untracked"
ignored_list="$tmp_dir/ignored"
git -C "$worktree" ls-files --others --exclude-standard -z >"$untracked_list"
git -C "$worktree" ls-files --others --ignored --exclude-standard -z >"$ignored_list"

has_untracked_outputs=false
has_orca_internal=false
while IFS= read -r -d '' path; do
  case "$path" in
    outputs/*) has_untracked_outputs=true ;;
    .orca-scope.json|.orca-hooks-settings.json) has_orca_internal=true ;;
    *) keep "untracked file is outside outputs/: $path" ;;
  esac
done <"$untracked_list"

while IFS= read -r -d '' path; do
  case "$path" in
    outputs/*) has_untracked_outputs=true ;;
    .orca-scope.json|.orca-hooks-settings.json) has_orca_internal=true ;;
    *) keep "ignored file is outside outputs/: $path" ;;
  esac
done <"$ignored_list"

if [[ "$has_untracked_outputs" == true && -z "$reports_dest" ]]; then
  keep "untracked files exist under outputs/; pass --reports-dest before cleanup"
fi

branch_ref="$(git -C "$worktree" symbolic-ref --quiet HEAD || true)"
branch_name=""
if [[ "$branch_ref" == refs/heads/* ]]; then
  branch_name="${branch_ref#refs/heads/}"
fi

case "$merged_into" in
  HEAD|@)
    keep "--merged-into must name a target ref, not $merged_into"
    ;;
esac
merged_ref="$(git -C "$worktree" rev-parse --symbolic-full-name "$merged_into" 2>/dev/null || true)"
[[ -n "$merged_ref" ]] ||
  keep "--merged-into must resolve to a named target ref: $merged_into"
if [[ -n "$branch_ref" && "$merged_ref" == "$branch_ref" ]]; then
  keep "--merged-into must not be the worker's current branch: $merged_into"
fi

merged_sha="$(git -C "$worktree" rev-parse --verify "${merged_into}^{commit}" 2>/dev/null)" ||
  keep "merged target ref does not resolve: $merged_into"
head_sha="$(git -C "$worktree" rev-parse --verify HEAD)"
if ! git -C "$worktree" merge-base --is-ancestor "$head_sha" "$merged_sha"; then
  if [[ "$allow_no_code" == true ]]; then
    keep "HEAD $head_sha is not merged into $merged_into; --allow-no-code does not bypass unmerged commits"
  fi
  keep "HEAD $head_sha is not merged into $merged_into"
fi

remove_args=(worktree rm --worktree "path:$worktree" --json)
if [[ "$has_untracked_outputs" == true || "$has_orca_internal" == true ]]; then
  remove_args+=(--force)
fi

set +e
removal_output="$(orca "${remove_args[@]}" 2>&1)"
removal_rc=$?
set -e
printf '%s\n' "$removal_output"

if [[ -n "$branch_name" ]]; then
  if git --git-dir="$common_dir" show-ref --verify --quiet "refs/heads/$branch_name"; then
    preserved_sha="$(git --git-dir="$common_dir" rev-parse "refs/heads/$branch_name")"
    if [[ "$preserved_sha" != "$head_sha" ]]; then
      echo "ERROR: branch $branch_name exists at $preserved_sha, expected $head_sha" >&2
      exit 1
    else
      echo "BRANCH: preserved $branch_name at $head_sha"
    fi
  else
    if ! git --git-dir="$common_dir" branch "$branch_name" "$head_sha"; then
      echo "ERROR: could not restore worker branch $branch_name at $head_sha" >&2
      exit 1
    fi
    echo "BRANCH: restored $branch_name at $head_sha"
  fi
fi

if [[ "$removal_rc" -ne 0 ]]; then
  keep "orca worktree rm failed; inspect the worktree and branch before retrying"
fi

mode="code"
if [[ "$allow_no_code" == true ]]; then
  mode="no-code"
fi
echo "DELETE: worker worktree removed after verification (mode=$mode, merged-into=$merged_into)"
