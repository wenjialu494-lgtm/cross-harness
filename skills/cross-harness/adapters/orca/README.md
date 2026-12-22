---
name: cross-harness-orca
description: Supervise registered cross-harness work through Orca orchestration with configured workers for implementation, risk-based cross-model review, and validation.
---

# Cross-Harness Orca 编排层（精简版）

面向 `cross-harness` 的 Orca 调度层。任务事实唯一存于正式看板（project-dashboard MCP / 配置 tracker）与精简 `task_record.md`；Orca 仅负责隔离工作区与代理通信。严禁让 `cross-harness` 反向依赖 Orca。

## 入口与路由纪律

1. 先读 `cross-harness`（双阶段评审、防御分层与真实漏洞边界）、`orchestration` 与 `software-design-principles`；按仓库 `.cross-harness.toml`（`coding_standards`）加载对应技术栈规范。
2. **常规开发从简**：同一工作区实现、自测，方案和实现各一轮轻量或定向异族评审。主控在单份 `task_record.md` 记录结果。
3. **宿主边界**：主会话模型由宿主决定，不由 `create-workers.sh` 或 `CROSS_HARNESS_*` 覆盖。

## 角色契约（按需启用，不跑满全套）

| 角色 | 启动参数 (`create-workers.sh`) | 职责与启用条件 |
|---|---|---|
| **Supervisor（主会话）** | — | 看板查重登记、范围对齐、派工监督、顺手维护 `task_record.md` 事实摘要、终验复核与用户授权后的提交/合并/推送。 |
| **Implementer** | `--profile standard\|full\|critical --roles implementer` | 单会话闭环实现 + 真实链路冒烟 + 定向测试（瘦身时可同步删旧假桩单测）；严守 `Allowed files`，永不 fetch/merge/push/checkout。 |
| **Diagnosis Worker** | `--profile diagnosis --roles diagnosis` | 缺陷只读根因诊断（先问报告人/查日志 → git log → 代码链路 → 复现兜底），不改代码。 |
| **Reviewer** | `--profile standard\|critical --roles reviewer` | 自测与适用冒烟后启动，按定级核实际 diff、验收和证据，阻断须有真实触发路径。 |
| **Spec / Design Reviewer** | `--profile requirements --roles spec\|design-reviewer` | 主控可写常规单段方案；异族评审核漏项、冲突、复用与验收判别力，高危按正式深度。 |
| **Validator（盲测实测）** | `--profile standard\|full\|critical --roles validator` | 仅 `FULL` 或 `I3` 含复杂 UI/跨端联调时启用，独立黑盒跑 Playwright + 视觉巡检并产出 `evidence.json`。 |
| **Records（可选）** | `--profile records --roles reviewer` | **常规任务停用**（主控直接写 `task_record.md`）。仅超长重型任务显式启用 `--task-dir` / `CROSS_HARNESS_TASK_DIR` 事件流时，配合 `scripts/render-metrics.sh render-log` / `metrics` 自动渲染事实表，不再手工抄录。 |

## Provider 配置与受检派工入口

- 角色映射通过 `CROSS_HARNESS_PROVIDER_<ROLE>[_<PROFILE>]=<provider>` 配置（支持 `codex` / `claude` / `antigravity` 及自定义插件，见 `scripts/providers/README.md`）。两阶段分别核实作者与评审者的实际家族。
- 配置优先级见 `../../references/model-config.md`；支持 `group/<name>` 路由组。常规 2 轮真 P1 未收敛（诊断 1 轮未定根因）允许唯一 1 次 `--escalate`，仍不过即 `BLOCKED` 交人工拍板；额度紧张必须先获用户明确同意。
- **严禁裸跑 `orca orchestration worker-start`**：必须走 [任务登记核验](../../references/registration.md) 入口（`scripts/task_gate.py --worker-start` 或 `scripts/create-workers.sh` / `scripts/dispatch-task.sh`），启动前自动校验正式任务 ID、需求归属与验收标准。
- **环境事实门**：派工前用 `resolve-project-config.sh` 与 `resolve-env-facts.sh` 定位项目环境事实清单（可选 `check-env-facts.sh` 巡检），仅摘录命中当前任务的条目写入上下文包。
- **任务书单一事实源**：各角色任务书统一以 `../../references/{context-packet,diagnosis-worker,implementation-worker,review-worker,validator-worker}.md` 为准（`references/` 下保留指针）。

## 派发监控与收尾

- 派发串联 `scripts/create-task.sh` → `scripts/dispatch-task.sh` → `scripts/dispatch-watch.sh`（自动关闭已完成子终端但不删 worktree；Stop Hook 防静默早停；`--scope-file` 物理隔离写范围）。严禁裸用不带 `<delivery_id>` 的 `orca orchestration check --ack`。
- 主控按 `references/supervisor-checklist.md` 核对两阶段证据。旧结构档案用 `validate-stage.sh`，单文件由主控核验。高危/FULL 跑 `validate-gates.sh`。仅在用户明确授权后提交、合并或推送。
