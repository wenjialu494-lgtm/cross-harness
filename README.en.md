# Cross-Harness

> **Agent = Model + Harness** — A pluggable, zero-vendor-lock-in **Harness Engineering** microkernel for AI coding agents: cross-model review, deterministic mechanical gates, whitebox/blackbox verification split, and 4 pluggable axes (**Provider × Gate × Tracker × Runner**).

[![CI](https://github.com/wenjialu494-lgtm/cross-harness/actions/workflows/ci.yml/badge.svg)](https://github.com/wenjialu494-lgtm/cross-harness/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](./LICENSE)

[中文 README](./README.md) · [Reproducible Python A/B Benchmark](./benchmarks/python-expense-ab/README.md)

<p align="center">
  <img src="./docs/architecture.svg" alt="Cross-Harness Architecture" width="100%" />
</p>

---

## Why Cross-Harness?

Most AI coding skills are prompt checklists that rely on a single LLM policing itself. On high-stakes production tasks (money/quota accounting, concurrency, tenant isolation, state machines), a single model routinely ships code where **all self-written unit tests pass while critical production bugs escape**.

**Cross-Harness** turns AI coding into a deterministic engineering system:

- **Enforced Cross-Model Family Review**: Author and reviewer roles resolve to distinct model families, breaking single-model blind spots.
- **Whitebox Review ↔ Blackbox Validation Split (Playwright Only in Blackbox Stage)**:
  - **DEV (Implementer)** focuses on fast unit/contract/build checks without repeating heavy browser suites.
  - **Code Reviewer (Whitebox)** audits code quality, design discipline, race conditions, and security/data-integrity invariants — **never runs Playwright**.
  - **Validator (Blackbox)** never reads design docs or source code; it is the **single owner** of real-browser Playwright + visual screenshot inspection (and on-demand Computer Use only for native GUI/OS dialogs).
- **4 Pluggable Axes (Zero Forced External Dependencies)**:
  - **Runners (`runner.sh`)**: Supports both **zero-dependency lightweight backends** (`headless` native CLI + `git worktree`, `subagent` host-native packet) and **visual multi-agent control-panel adapters** (`orca`, `t3code`), plus custom `.sh` plugins via Dependency Inversion.
  - **Providers**: Built-in `codex`, `claude`, `antigravity`, plus user plugins in `~/.cross-harness/providers/*.sh`.
  - **Mechanical Gates (`validate-gates.sh`)**: Core `G4/G6/G7/G8/G9` + pluggable `python-pytest`, `secret-scan`, `template-render`, `url-contract`, `ddl-crud` (0 LLM tokens).
  - **Trackers (`tracker.sh`)**: `local` (atomic JSON), `github` (`gh` CLI), and `mcp-dashboard`.
- **Cost-Aware Tiering & Anti-Overengineering**: 7-question `L/I` risk classification (`LIGHT` / `STANDARD` sweet spot / `I3` Guardrail Pack / `FULL`) paired with `software-design-principles`.
- **Self-Tested Harness**: 64 self-contained regression test suites verifying zero reverse dependency, concurrent atomic locks, path-traversal defense, and read-only sandbox `TMPDIR` isolation.

---

## Real A/B Benchmark Results (Same Model · Reproducible)

Evaluated on an isolated Python expense-approval & atomic budget-deduction service (SQLite + pytest) using the **exact same implementation model** for both arms:

| Metric | Control A (No Harness) | Experiment B (Cross-Harness) | Takeaway |
|---|---:|---:|---|
| **15 Requirement Baseline Blind Tests** | `15 / 15` | `15 / 15` | Strong models handle clear specs well |
| **6 Deep Adversarial Production Probes** | **`4 / 6` (2 escapes)** | **`6 / 6` (0 escapes)** | A leaked empty-string idempotency collision & negative-amount approval |
| **Cross-Family Review Spend & Catches** | — | **`$0.2647`** (11.3% of cost) | Caught **4 design P1s** pre-code + **3 code P1s** under 59 passing tests |
| **Total Real API Cost** | `$0.7023` | `$2.3370` (`3.33×`) | 90.5% prompt cache hit; `+$1.63` buys 0 production escapes |
| **Automated Test Assets** | 27 tests (315 LOC) | **67 tests (726 LOC, +148%)** | Includes `threading.Barrier` concurrency stress tests |
| **Core Service LOC** | 295 LOC | **303 LOC (0 bloat)** | Zero unnecessary DAO/Factory wrappers |

See [`benchmarks/python-expense-ab/README.md`](./benchmarks/python-expense-ab/README.md) to reproduce locally.

---

## Quick Start
Read the [full lifecycle](skills/cross-harness/SKILL.md) before implementation.


Before dispatch, [verify task registration](skills/cross-harness/references/registration.md). A requirement can have several independently testable tasks. Live dispatch checks the task, its parent requirement, status, acceptance criteria and dependencies. A dry run only previews the command.

```bash
git clone https://github.com/wenjialu494-lgtm/cross-harness.git
cd cross-harness
./install.sh

# 1. Auto-detect stack (Python/Java/Node/Go/Rust) and generate .cross-harness.toml + env-facts.md
skills/cross-harness/scripts/init-project.sh --repo /path/to/repo --tracker local

# 2. Verify runtime environment facts (read-only whitelist)
skills/cross-harness/scripts/check-env-facts.sh --repo /path/to/repo --run-checks

# 3. Inspect available runners & gates
skills/cross-harness/scripts/runner.sh --list-runners
skills/cross-harness/scripts/validate-gates.sh --list-gates --repo /path/to/repo

# 4. Run full self-contained test suite (zero external services required)
bash tests/run-all.sh
```

---

## Deliverables & Automated Reports

Cross-Harness persists deterministic engineering records, verification evidence, and operational analytics reports inside every target repository:

| Report Type | Artifact Location | Command | What It Captures |
| --- | --- | --- | --- |
| **Task Delivery & Change Report** | `docs/<task_dir>/` (`task_record.md` for LIGHT; `03/04/06` for STANDARD; plus `07-上线变更总结.md` & `ddl/` for FULL) | Maintained per stage via lightweight `records` worker | `L/I` risk tiering card, requirement coverage matrix, frozen test cases, review log, release/rollback summary |
| **Event Bus & Cross-Model Metrics Report** | `<task_dir>/evidence/events.jsonl`, `<task_dir>/06-过程记录.md` | `render-metrics.sh render-log --task-dir <task_dir>`<br>`render-metrics.sh metrics --group-by role-provider-model --json <repo>` | Idempotent factual log rendering; cross-model latency, token usage, gate outcomes, rejection & escalation stats |
| **Mechanical Gate & Blackbox Evidence Report** | `<task_dir>/evidence/gates.json`, `<task_dir>/evidence/evidence.json` (screenshots/traces) | `skills/cross-harness/scripts/validate-gates.sh <task_dir> --repo <repo> --emit-events` | Decoupled whitebox gate checks (`G4/G6/G7/G8/G9` + plugins) and blind Validator Playwright/visual evidence |
| **Defect Escape Analytics Report** | Aggregated from `08-Bug修复记录.md` across the repo | `skills/cross-harness/scripts/defect-escape-report.sh <repo> [--json]` | Escape rate by `found_stage` (`DEV/REVIEW/ACCEPTANCE/UAT/PROD`), repeated root-cause alerts, unclosed regression hooks |
| **Environment Drift Report** | `docs/env-facts.md` (7-level auto-discovery) | `skills/cross-harness/scripts/check-env-facts.sh --repo <repo> --run-checks` | Read-only whitelisted runtime checks reporting `FRESH`, `STALE`, or `DRIFT` |
| **Self-Test & A/B Benchmark Reports** | `tests/run-all.sh`, [`benchmarks/python-expense-ab/`](./benchmarks/python-expense-ab/README.md) | `bash tests/run-all.sh` | 98 standalone microkernel tests + 64 integration suites + reproducible Python A/B adversarial benchmark |

```text
your-project/
├── .cross-harness.toml                      # Repo config (stack / commands / gates / tracker / runner)
├── docs/
│   ├── env-facts.md                         # Runtime environment facts (checked via check-env-facts.sh)
│   └── T001-task-title/                     # Per-task archive (<task_dir>)
│       ├── task_record.md                   #   LIGHT tier single-file record
│       ├── task_plan.md                     #   STANDARD/FULL stage state & decisions
│       ├── 03-开发设计.md                    #   Tiering card + I3 Fix-Plan + coverage matrix
│       ├── 04-测试用例.md                    #   Frozen test cases + append-only execution log
│       ├── 06-过程记录.md                    #   Reviews + auto-rendered event block + change summary
│       ├── 07-上线变更总结.md                 #   FULL tier release & rollback change report
│       ├── 08-Bug修复记录.md                 #   Defect records + G9 escape-closure fields
│       └── evidence/
│           ├── gates.json                   #   Structured whitebox gate evidence
│           ├── evidence.json                #   Blackbox Validator Playwright/screenshot manifest (G4)
│           └── events.jsonl                 #   Auto-redacted event bus for render-metrics.sh
└── .cross-harness/
    ├── tasks/<task_id>.json                 # Local tracker state & deliverables (omitted for github/mcp)
    └── runs/<run_id>.json                   # Headless dispatch token & timing records
```

## License

[MIT](./LICENSE)
