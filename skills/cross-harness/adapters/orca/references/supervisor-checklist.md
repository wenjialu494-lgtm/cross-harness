# Supervisor 编排核对清单

`cross-harness-orca` 紧凑门禁核对清单。完整规则定义见 `cross-harness/SKILL.md`、`cross-harness/references/acceptance-flow.md` 与 `references/worker-ops.md`。

## 派发前核对

- [ ] 查重后已回读正式需求和当前任务，逐项确认依赖与可观察的验收标准。须按 [登记核验](../../../references/registration.md) 使用受检入口，不能将 Orca Item、派工 ID 或 MCP 调用参数当作回执。

- [ ] 按核心 SKILL.md「先判断修复范围，再写代码」将规则、责任方、影响路径与正反例带入任务书。即使直接派发也要传递，诊断可待查，盲测严格隔离。

- [ ] MCP 权威任务已定位；4 行定级卡已输出且 `workflow_tier`、`complexity`（L1/L2/L3）、`impact`（I1/I2/I3）、`review_strength`（self/standard/strong）、`solution_clarity`、OUT 范围与 `<目标分支>` 来源已落档（`L1 ∧ I1` LIGHT 已退回轻量流程；`I3` 项未与 `≤I2` 混批）。
- [ ] `git status --short` 已分类；Remote Sync Gate 已完成且同步后已重载活跃文档。
- [ ] STANDARD/FULL 的 `04-测试用例.md` 已按需求 1:N 冻结预期（模糊口径已澄清）；FULL 与 `impact=I3` 或 `complexity=L3` 的 STANDARD 已通过 `design-reviewer` 对账/Fix-Plan 评审且 `gates.json.design_review.status=pass`（**严禁 `skipped`**），所有档位均已过**方案确认门**（用户确认）。
- [ ] 实测 `orca status --json` 就绪；已按阶段选择正确 profile/role（`spec` / `design-reviewer` / `diagnosis` / `implementer` / `reviewer`），未修改主会话模型。
- [ ] `RESOLUTION`（及降级/升档时的 `DOWNGRADE` / `ESCALATION`）行已记入 `06-过程记录.md`；Claude worker 确认 `permissionMode: dontAsk` 与有界 allowlist，Antigravity worker 确认全局守卫 hook `cross-harness-orca-worker` 已安装且 policy 文件已生成；**并行写时每个写 worker 必配互不相交的 `--scope-file`（同 worktree 并发写同时必加 `--no-commit`）**。
- [ ] Context packet 含 `Allowed files`、未声明 tripwire（命中即 `BLOCKED-RETIER`）、工具链/测试命令、中文 commit 要求、脏文件清单与严格写范围（并行写范围互不相交；涉及共享测试库/端口的测试步骤安排串行）。

## 实现 `worker_done` 后核对

- [ ] `taskId` / `dispatchId` 匹配；diff 严格在指派范围内，无无关或过程文件污染。
- [ ] **立即关闭已完成子终端**：每阶段收到 `worker_done` 并完成产出回收与 `--ack <deliveryId>` 后，立即执行 `orca terminal close --terminal <handle>` 关闭该 worker 终端，不把已完成子对话长期挂在工作区中。
- [ ] 行为改动具备可执行 RED→GREEN 证据（后端用栈对应 runner；DEV 与白盒 Review 不重复跑全量 Playwright，UI 真浏览器验收统一后置到独立黑盒 Validator）；**严禁 `git add -A / . / --all / -u` 与 `git commit -a`**——独立 worktree worker 仅在自身分支按精准路径提交，同 worktree 并发写（`--no-commit`）由 Supervisor 串行执行 `git add -- <files>` + `git commit --only -m "<中文>" -- <files>`。
- [ ] 涉及 `templates/**` 含渲染级测试（G1），涉及前后端 URL 含契约交叉校验（G2）；有新缺陷已记 `08-Bug修复记录.md`。
- [ ] 如遇 idle-without-worker_done，已从终端回收证据并由 Supervisor 独立复跑验证。

## 评审 `worker_done` 后核对

- [ ] 同一规则在其他入口复发或反向退化时，先复核修复范围与历史轮次。逐项核对新增问题的版本归因、上轮漏检原因和防复发证据，再决定返修或重审设计。

- [ ] 评审覆盖稳定 diff/设计，给出 P1/P2（有代码/契约锚点）、环境事实二问（`环境事实：...`）、`TIER-AUDIT` 行（无 `under-classified`；若命中计 P1 退回 TIER 重定级）与 PASS/FAIL；`I3` 强评审已由评审人自行复跑 RED/GREEN；设计评审另含覆盖矩阵摘要。
- [ ] 已确认 P1 全部转为有界修复并独立复审通过（常规 2 轮未收敛/命中 `Re-plan if` → 停旧终端、新会话执行唯一 1 次 `--escalate` → 仍不过即置 `blocked` 并交付 4 行人工决策包）；P2 记录待用户裁决。

## 阶段推进或关闭前核对

- [ ] 阶段切换已跑 `scripts/validate-stage.sh <task_dir> <target_stage>` 且 MCP 状态同步一致（转 `pending_acceptance` 时已挂齐 `update_task_deliverables`）。
- [ ] 新鲜定向/回归/构建测试全绿；FULL，或 `impact=I3` 且含 UI 行为变更的 STANDARD 已由独立盲测 worker 按 `04` + runbook 产出 `evidence.json`（已脱敏且 gitignore）；纯后端 `I3` 已跑通并发/回滚/越权/边界 RED→GREEN；同用例未超 3 轮。
- [ ] 交互改动已测双向转换路径、无未登记的手动 JS 救场；含 DDL 已跑真实 CRUD（含普通 `insert`）联合冒烟（G5）；有合并已跑合并态冒烟（G6）；推荐写入 `gates.json`。
- [ ] 运行 `skills/cross-harness/scripts/validate-gates.sh <task_dir> [--repo <repo> --base <ref>]` 无 exit 5 阻断，输出摘录进 `06-过程记录.md`。
- [ ] 变更报告已就位（STANDARD 在 `06` 末节，FULL 独立 `07-变更报告.md`）、`refs` 与环境事实清单已更新、业务意图注释已核对。
- [ ] 所有 commit（含 merge commit）使用中文；仅在用户明确授权后合并到用户选定的 `<目标分支>`（推送单独授权）。
- [ ] 验证并合并后已关闭终端并执行 `scripts/cleanup-worker.sh`（默认保留本地分支）；任何保留的 worktree 已记录原因。
