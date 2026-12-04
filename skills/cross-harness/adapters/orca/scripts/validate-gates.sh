#!/usr/bin/env bash
# Compatibility wrapper. The authoritative gate implementation lives in cross-harness.
set -euo pipefail

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec "$script_dir/../../../scripts/validate-gates.sh" "$@"
