task_id: {{TASK_ID}}
workspace_id: {{WORKSPACE_ID}}
mcp_task_id: {{MCP_TASK_ID}}
task_title: {{TASK_TITLE}}
requirement_id: {{REQUIREMENT_ID}}
project_topic: {{PROJECT_TOPIC}}
workflow_tier: STANDARD
tier_reason: {{TIER_REASON}}
complexity: {{COMPLEXITY}}        # optional: L1|L2|L3
impact: {{IMPACT}}                # optional: I1|I2|I3
review_strength: {{REVIEW_STRENGTH}}  # 两阶段深度见 references/tiering-guide.md，既有定级键值保持兼容
# 活动结构化档案的设计与实现评审证据见 references/acceptance-flow.md。
solution_clarity: clear
clarity_reason: {{CLARITY_REASON}}
acceptance_flow_version: 2
bug_escape_schema_version: 1  # optional: omit or remove for legacy/exempt archives; set 1 to enable G9 defect escape closure
# ui_change_type: behavior|presentation|none. Omit for behavior. presentation requires a recorded rationale.
current_stage: REQ
current_step: REQ.1
status: in_progress
# Local archive status. MCP task status is separate and may be pending_acceptance during acceptance.
artifacts:
  index: 00-索引.md
  snippet: 00-需求原文片段.md
  requirement: 01-需求理解.md
  boundary: 02-边界与范围约束.md
  design: 03-开发设计.md
  test_cases: 04-测试用例.md
  acceptance_runbook: acceptance-runbook.md
  plan: 05-实施计划.md
  record: 06-过程记录.md
  report: 07-变更报告.md
  bug_log: 08-Bug修复记录.md
  ddl_dir: ddl/
steps:
  INIT.1: { status: pending, artifacts: [], verification: null, notes: [] }
  INIT.2: { status: pending, artifacts: [], verification: null, notes: [] }
  INIT.3: { status: pending, artifacts: [], verification: null, notes: [] }
  INIT.4: { status: pending, artifacts: [], verification: null, notes: [] }
  INIT.5: { status: pending, artifacts: [], verification: null, notes: [] }
  INIT.6: { status: pending, artifacts: [], verification: null, notes: [] }
  REQ.1: { status: in_progress, artifacts: [], verification: null, notes: [] }
  REQ.2: { status: pending, artifacts: [], verification: null, notes: [] }
  REQ.3: { status: pending, artifacts: [], verification: null, notes: [] }
  REQ.4: { status: pending, artifacts: [], verification: null, notes: [] }
  REQ.5: { status: pending, artifacts: [], verification: null, notes: [] }
  DESIGN.1: { status: pending, artifacts: [], verification: null, notes: [] }
  DESIGN.2: { status: pending, artifacts: [], verification: null, notes: [] }
  DESIGN.3: { status: pending, artifacts: [], verification: null, notes: [] }
  REVIEW.1: { status: pending, artifacts: [], verification: null, notes: [] }
  REVIEW.2: { status: pending, artifacts: [], verification: null, notes: [] }
  REVIEW.3: { status: pending, artifacts: [], verification: null, notes: [] }
  PLAN.1: { status: pending, artifacts: [], verification: null, notes: [] }
  PLAN.2: { status: pending, artifacts: [], verification: null, notes: [] }
  PLAN.3: { status: pending, artifacts: [], verification: null, notes: [] }
  DEV.1: { status: pending, artifacts: [], verification: null, notes: [] }
  DEV.M1: { status: pending, artifacts: [], verification: null, notes: [] }
  DEV.M2: { status: pending, artifacts: [], verification: null, notes: [] }
  DEV.M3: { status: pending, artifacts: [], verification: null, notes: [] }
  DEV.M4: { status: pending, artifacts: [], verification: null, notes: [] }
  TEST.1: { status: pending, artifacts: [], verification: null, notes: [] }
  TEST.2: { status: pending, artifacts: [], verification: null, notes: [] }
  TEST.3: { status: pending, artifacts: [], verification: null, notes: [] }
  TEST.4: { status: pending, artifacts: [], verification: null, notes: [] }
  CLOSE.1: { status: pending, artifacts: [], verification: null, notes: [] }
  CLOSE.2: { status: pending, artifacts: [], verification: null, notes: [] }
  CLOSE.3: { status: pending, artifacts: [], verification: null, notes: [] }
  CLOSE.4: { status: pending, artifacts: [], verification: null, notes: [] }
stage_history: []
decisions: []
pending_questions: []
blocked_by: []
errors: []
