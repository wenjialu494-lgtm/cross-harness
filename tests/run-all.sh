#!/usr/bin/env bash
# tests/run-all.sh — Run all self-contained Cross-Harness regression suites (0 external services required)
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CORE_SCRIPTS="$ROOT/skills/cross-harness/scripts"
ORCA_SCRIPTS="$ROOT/skills/cross-harness/adapters/orca/scripts"

echo "=== [1/2] Core Harness Suites (zero external orchestrator dependency) ==="
bash "$CORE_SCRIPTS/test-phase1.sh"
bash "$CORE_SCRIPTS/test-phase2.sh"
bash "$CORE_SCRIPTS/test-phase3a.sh"
bash "$CORE_SCRIPTS/test-phase3b.sh"
bash "$CORE_SCRIPTS/test-phase3c.sh"
bash "$CORE_SCRIPTS/test-runner.sh"
python3 "$ROOT/tests/test_registration.py"
python3 "$ROOT/tests/test_active_profile.py"
python3 "$ROOT/tests/test_stage0_reuse.py"

echo "=== [2/2] Full Provider / Guard / Validator / Orca Adapter Integration Suite ==="
bash "$ORCA_SCRIPTS/test-scripts.sh"

echo ""
echo "ALL CROSS-HARNESS TEST SUITES PASSED!"
