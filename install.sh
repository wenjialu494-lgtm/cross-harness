#!/usr/bin/env bash
# install.sh — Install Cross-Harness (2 clean skills) & register built-in Orca adapter runner
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SKILLS=("cross-harness" "software-design-principles")

TARGETS=(
  "$HOME/.agents/skills"
  "$HOME/.claude/skills"
  "$HOME/.gemini/config/skills"
)

for target in "${TARGETS[@]}"; do
  mkdir -p "$target"
  for skill in "${SKILLS[@]}"; do
    ln -sfn "$REPO_DIR/skills/$skill" "$target/$skill"
    echo "Linked $target/$skill -> $REPO_DIR/skills/$skill"
  done
done

mkdir -p "$HOME/.cross-harness/runners"
ln -sfn "$REPO_DIR/skills/cross-harness/adapters/orca/scripts/runners/orca.sh" "$HOME/.cross-harness/runners/orca.sh"
echo "Linked $HOME/.cross-harness/runners/orca.sh"

echo ""
echo "Cross-Harness installed successfully (2 skills: cross-harness, software-design-principles)!"
echo "Verify available runners: $REPO_DIR/skills/cross-harness/scripts/runner.sh --list-runners"
