---
name: cross-harness
description: Use when managing module-sized requirements, splitting or resuming project tasks, implementing registered tasks, fixing module defects, or routing work between worker-routed LIGHT single-record handling and STANDARD/FULL lifecycle controls.
---

# 跨模型工程驾驭生命周期（cross-harness）

选择最轻且安全的流程，严格守住变更范围与用户既有改动，在编辑代码前先完成远端同步，并让验证证据与变更风险成比例。当变更涉及特定技术栈文件时，按目标仓库的 `.cross-harness.toml` / `.cross-harness.json`（`coding_standards`）或当前活跃技术栈加载对应编码规范 skill。在任何模块设计、功能实现、代码重构或结构评审中，统一遵循 `software-design-principles`（意图优先、语言地道、克制抽象、反过度设计）。

## 流程总览

```text
LIGHT    : 登记(task_record.md) → 远程同步 → 子 worker 实现 → 主会话定向复核 → 完成
STANDARD : [0] 登记定级 → [1] Spec(设计+用例) → [2] 用户确认(I3/L3 加 Design-Reviewer 评审)
           → [3] Implementer 实现(RED→GREEN+自测) → [4] 独立 Reviewer 白盒代码评审
           → [5] [含 UI 交互/联调/桌面 GUI 时独立 Validator 黑盒实测→evidence.json] → [6] validate-gates → CLOSE
FULL     : [0] 登记定级 → [1] Spec(01需求+04初版用例+03设计+runbook)
           → [2] Design-Reviewer 跨族对账+设计评审(≤2轮) → [3] 用户确认(设计+用例冻结)
           → [4] PLAN→DEV Implementer 实现(RED→GREEN+自测) → [5] 独立 Reviewer 白盒代码评审
           → [6] 新 Validator 盲测实测(只读 04+runbook→evidence.json) → [7] validate-gates → CLOSE
```

## 角色与 Provider

本 skill 与其 `references/`、`templates/` 中的 **Spec / Design-Reviewer / Implementer / Reviewer / Validator / Diagnosis** 均指**角色**，而非具体 agent 品牌。每个角色由哪个 provider（Codex / Claude / Antigravity / 自定义）承担由 `cross-harness-orca` 的配置决定（默认：Spec、Reviewer、Validator、Diagnosis = Claude；Design-Reviewer、Implementer = Codex；配置方式见 `cross-harness-orca` 的 Provider 配置说明与 `references/model-config.md`）。硬约束是**跨族互审**——Implementer≠Reviewer、Spec≠Design-Reviewer 必须属于不同模型族，而不是绑定某个固定品牌。

## Worker 守卫（被派发时跳过流程编排）

如果你是被 `cross-harness-orca` 或其他编排器派发的子 worker（派发任务书中已声明），**完全跳过本 skill 的流程编排机制**：不做 MCP 任务登记、不做定级、不创建过程档案、不推进生命周期状态。只执行派发范围内指派的工作；当常驻规则与派发范围约束冲突时，以派发任务书为准。

## 工作流路由

- **新需求/功能开发**（有需求文档/功能清单）→ 开发流程（Feature Workflow）
- **缺陷/异常修复**（有现象/复现步骤/报错，或不确定）→ 修复流程（Bug Fix Workflow，诊断先行）
- **只读讨论/解释/状态查询**：保持只读，不推进状态、不启动 Orca。

### 先判断修复范围，再写代码

沿用现有分级和阶段。主控在需求设计、缺陷诊断和返修时，先回答**哪条规则必须始终成立，谁负责判定，谁依赖这个结果**。在现有任务书中写明规则、责任方、依据和正反例，直接派发或自定义任务书也要带上对应角色的检查要求。诊断时允许写“待查”，实施前必须有依据。盲测仍只接收规定的用例和运行手册。

- **查全影响。** 从可复现的首个错误决定向上查输入和依据，向下查使用方。按风险检查其他入口、正常与异常出口、缓存、恢复和下一次使用。记录应改变的行为和必须保留的相反情形。功能设计从需求推导预期，再核对现有职责分布。
- **选择最小有效改动。** 规则归属清楚、只有一个实现偏离时，在该处局部修正。多个入口各判一次、各自维护状态或在下游反复补救时，先评估在责任方统一判定，列出应删除的重复逻辑和确需保留的差异。独立的权限与提交前复核仍保留。只有职责、生命周期或契约本身无法保证规则时才提结构调整，按原流程重定级、确认设计与用例后再改。不得顺手重构无关代码。
- **用反例证明。** 验证故障消失和相邻合法行为仍成立。确认测试实际经过目标判定，未到达该处的拒绝不能证明下游正确。评审要独立查找绕过路径，不能以一个入口通过代替整条规则成立。
- **同类问题复发时停止追加特例。** 同一规则换入口复发，或修好一边却破坏另一边，先回溯最早分叉、历史改动和证据，区分设计缺口、实现偏差、测试或环境问题。重新判断修复范围后再继续。沿用原缺陷与轮次记录，不因改名、换入口或拆任务重置现有熔断计数，也不把无关根因合并计数。

LIGHT 在原记录内一句话说明局部依据和验证点。STANDARD/FULL 写入已有设计或缺陷记录，附关键调用链、决策位置、修复取舍和正反例。缺证先走既有 Probe，越界按原 tripwire 停报。主控在派发实施前检查判断依据，验收时核对相反情形的证据。缺项退回原步骤补齐，无需新增表单、阶段或固定审批轮次。

### Worker 派发模式

主会话首次派发前读取 `~/.cross-harness/dispatch-mode`。文件只放一行 `serial` 或 `parallel`，适用于所有编排后端及 LIGHT 的子 worker 派发。

- `serial`：每次只运行一个本任务的 worker。收到其结果并确认执行已结束后，再派发下一个。实现、独立评审、验收、档案与升档重试都遵循此顺序。
- `parallel` 或配置文件缺失：可按任务依赖和后端的并行派发规则同时运行独立 worker。文件存在但无法读取或值无效时，提示配置问题并按 `serial` 派发。
- 用户明确指定当前任务串行或并行时，以当次指令为准。两种模式都须遵守阶段依赖与独立评审门禁。

**派发前解析角色配置，启动后核对回执**

1. 按当前生效配置、任务档位和角色解析并记录 `RESOLUTION`，确认 provider、模型、推理强度和配置来源。优先用选定的 runner 派发。通过登记核验入口调用 Orca `worker-start` 时，先用适配器的 `create-workers.sh --profile <档位> --roles <角色> --dry-run` 解析，再把结果传给 `--agent`、`--model` 和 `--effort`。运行环境 `probe` 只校验可用性，不能替代角色解析。配置无法解析时先处置报错，不套用文档示例或手填默认值。
2. 启动后对照回执核验实际 Agent、模型和推理强度。模型按运行时可核实的等价别名比较。实际配置不符时，按编排器的停止流程确认原派发已停止，再按解析结果重派同一任务。评审只采信实际配置符合要求的执行结果。

### 先路由后动手（Route First，实现/修复/评审/验证/收尾前）

1. 读取仓库规范，按[登记核验](references/registration.md)查重、关联需求并回读权威任务记录，默认使用 project-dashboard MCP。
2. 动手前按下方**定级（Route First #2）**输出 4 行定级卡并记录 `solution_clarity: clear | unclear`（一句话理由）。`unclear` 必须先跑 Probe，结论 `go` 才可实现。
3. **LIGHT** 走单文件 `task_record.md`，代码/测试仍派子 worker，不启动 Orca 生命周期。LIGHT 执行中任一 `I/L` 题答案翻转 ⇒ 停下重出卡（`templates/**` 的 LIGHT 例外仍遵守核心红线 #3）。
4. **STANDARD/FULL** 完整阅读对应生命周期文档，从任务档案恢复状态，并在首个实现动作前在任务记录里显式落档**编排后端决策门**（通过 `scripts/runner.sh` 选择编排后端）：(a) `headless`（默认零外部依赖，原生 CLI 非交互执行 + 原生 `git worktree`）；(b) `subagent`（宿主原生子 Agent 派发包）；(c) `t3code`（T3 Code 多端控制面板交接）；(d) 外部可视化插件（如 `cross-harness-orca` 的 `orca` 插件或自定义 `~/.cross-harness/runners/<name>.sh`）；或 (e) 单会话直跑及具体原因（不得以“任务小”为由绕过）。用户明确要求 Orca、T3 Code、多 Agent 或独立评审时按要求升级控制。

### 定级（Route First #2）

先答下面 7 个二元问题并引用证据，再按优先级链定档。**命中 SQL/权限/金额等字样不是定档依据；"改动很小"也不是降档依据。**

**I 题（任一"是" ⇒ I3；每个"是"须给出 `file:line` 的写路径或校验点）**
- `I-a` 是否写入/重算 资金·额度·账务·授权授予·审批状态（`INSERT/UPDATE/DELETE`、事务内计算、状态流转）？
- `I-b` 是否改动鉴权/越权校验——写操作的身份·归属·租户校验，或放宽敏感字段（账号/银行卡/薪资/证件）、跨公司的读取范围？
- `I-c` 结果是否不可逆或对外可见（支付、开票、回调、存量数据迁移/`DROP`/改类型）？
- 都为"否"：写非资金业务表、查询/导出结果、列表可见性、提交校验 ⇒ **I2**；仅展示·文案·样式（且前端值不被后端当可信输入）⇒ **I1**。

**L 题（任一"是" ⇒ L3）**
- `L-a` 新建独立业务模块，或 DDL（建表/加列/改类型/删除）？
- `L-b` 新增/改写状态机的状态集合或迁移规则？
- `L-c` 新增/改写 事务边界·锁·幂等键·扣减释放算法结构？（在既有事务内局部修正条件/顺序/边界值，且不改上述四要素 ⇒ 不算）
- `L-d` 新增外部回调/验签接口，或跨模块核心契约重构？
- 无 L3 命中时，满足任一 ⇒ **L2**：跨层（前后端/DTO/mapper↔service）；被 ≥2 个调用点/页面共用；同文件内 ≥3 个相互依赖的状态/回调需联合推演；非机械改动 >3 文件。其余 **L1**（同质机械多处替换仍算 L1）。
- **I 地板**：命中 `L-b/L-c/L-d` 时 I 不得低于 `I3`；新模块的 I 按其上线后将写/算的内容判。

**优先级链（自上而下，首个命中即止）**
1. `L3 ∧ I3` ⇒ **FULL**（唯一入口：既复杂又高影响）。
2. `I3`（无 L3）⇒ **STANDARD + I3 护栏包**（见 `references/tiering-guide.md`：1 页 Fix-Plan 经 Design-Reviewer 设计评审 PASS（不得 skipped）+ 并发/回滚/越权 RED + `strong` 评审并输出 `TIER-AUDIT`）。
3. `L3`（仅 `L-a` 可达，且不触资金/授权/状态/回调/不可逆）⇒ **STANDARD + Design-Reviewer 设计评审（`--roles design-reviewer`）+ `strong` 评审**；含 DDL 须 `ddl/`、独立 `05`、G5。
4. `I2` 或 `L2`，或任何 mapper/`.sql`/服务端模板数据绑定改动 ⇒ **STANDARD**（`standard` 常规评审）。
5. 仅 `L1 ∧ I1` ⇒ **LIGHT**（`self` 主会话复核；想加独立评审即不是 LIGHT）。

**其他规则**
- 关键词核销：命中 SQL/权限/金额/状态/事务/并发/回调/DDL 任一，卡中须写"为何不是 I3/L3"；选 FULL 须同时给出 L3 与 I3 各 ≥1 条证据。
- 批量：定级单位=一个登记任务；批内每项一行迷你卡；档位与评审强度取 max；**I3 项必须拆出独立任务**。
- 缺陷：REGISTER 出 `provisional` 卡，DIAG 后在 TIER 步出 `final` 卡；缺陷不因"UAT/既有模块"豁免 `L-a~L-d`。
- 升降级：任一阶段发现与卡不符须停下重出卡；降级须有证据 + 用户确认 + 记 `decisions`；派发任务书必须带 `Allowed files` 与 tripwire，命中即 `BLOCKED-RETIER`。
- 命中敏感面 / 拟定 STANDARD+ / 批量任务时，出卡前**必读** `references/tiering-guide.md`。

**定级卡（动手前输出；bug 在 DIAG 后复出 final）**
```text
定级：<LIGHT|STANDARD|FULL>（provisional|final）｜评审强度：<self|standard|strong>
L：<L1|L2|L3> — <命中的 L 题编号或"无"> — <file:line 证据>
I：<I1|I2|I3> — <命中的 I 题编号或"无"> — <file:line 写路径/校验点>
关键词核销：<命中词 → 为何不是 I3/L3｜无命中> ｜ clarity：<clear|unclear> — <一句话>
```

## 档位总览

| 档位 | 归档与控制 |
|---|---|
| **LIGHT** | 单文件 `task_record.md`（含 3–5 条验收要点+验证命令）；对话确认简要方案后派子 worker（新增行为走 RED→GREEN），主会话复核 diff 与验证 |
| **STANDARD** | 轻量 4~5 件套（`task_plan`、`03-开发设计`含需求/边界/步骤、`04-测试用例`、`06-过程记录`含变更总结、按需 `08`）；`impact=I3` 或 `complexity=L3` 须走 Design-Reviewer 设计评审与 `strong` 评审（`I3` 须执行 I3 护栏包）；常规由用户确认后直接实现，独立 Reviewer 专审白盒代码质量与隐蔽暗雷，**含 UI 交互/前后端联调/桌面 GUI 时另起独立 Validator 做黑盒实测**（纯单模块无页面后端可由 Reviewer 合并收口） |
| **FULL** | 完整 12 文件 + `ddl/`；强制 Design-Reviewer 跨族对账+设计评审、独立 Reviewer 白盒代码评审、新 Validator 盲测实测及全套门禁 |

> **按档位“甜点区”成本/效果策略（防过度编排，把 Token 花在刀刃上）**：
> - **`L1 · I1`（文案/样式/明确小改）**：坚决走 **LIGHT**，严禁拉起 5 阶段重流程（省 ~80% Token 与耗时）。
> - **`L2 · I2`（日常主力常规需求）**：走 **STANDARD 甜点组合**——默认**跳过 Design-Reviewer**（用户确认精简设计+用例后直进实现），聚焦 **Implementer + 1 轮跨族白盒 Code Reviewer（`--profile standard`，建议 `effort=medium`）+ [有页面/联调/桌面端则加独立黑盒 Validator] + `validate-gates.sh` 机械门禁**，以低边际成本拦住绝大部分暗雷与实测缺陷。
> - **`I3` / `L3` / `FULL`（资金、额度、并发、事务、权限、DDL）**：必须跑满 **Spec + 跨族 Design-Reviewer + TDD Implementer + 跨族白盒强评审（`--profile critical`，`high`/`max`）+ 独立黑盒 Validator + 机械门禁**，零容忍高危逃逸。

## 核心红线（Core Constraints）

1. **范围与现场**：严守需求、OUT 范围、权限/状态/数据契约与用户既有未提交改动。
2. **远端同步先行**：任务首次改代码/测试前必须完成远端同步门禁（Remote Sync Gate）并留证。
3. **测试与 RED 证据**：STANDARD/FULL 行为改动必先有可执行 RED 再最小 GREEN；LIGHT 文案/样式类跑最小定向验证，但自包含小功能（新增行为）、交互行为、`templates/**` 与 URL 契约缺陷仍须可执行 RED→GREEN。后端遵循 `references/testing-strategy.md`，禁止纯字符串 `contains` 充当行为 RED；**全量真浏览器 Playwright 与截图视觉验收统一由下游独立黑盒 Validator 节点执行，DEV 与白盒 Review 阶段不重复跑 Playwright**（仅修 UI 交互 Bug 需复现单条 RED 时例外）。
4. **两次推翻回 Probe**：因需求理解错误（非缺陷）导致设计/代码被推翻 2 次时，停工回 Probe 确认方向。
5. **三连败 BLOCKED**：同一阶段连续 3 次失败即停下输出 BLOCKED 报告（根因假设 + 已尝试 + ≥2 选项），等人工指示，严禁弱化测试/验收口径强过。
6. **Git 权限、单任务完成即提交与中文提交**：worker 仅可在被分配的 worktree 分支按任务书提交，永不 fetch/pull/merge/rebase/push/checkout；**每个任务或单个缺陷修复通过验证与评审 PASS 后，主会话必须立即将该任务对应的代码、测试与过程档案精准提交到本地当前开发分支（严格排除 `.idea/`、本地配置等无关脏文件），不得将多个已完成任务堆积为未提交改动**；跨分支合并与 `git push` 仍仅由主会话在用户授权且门禁通过后执行。**所有 git commit（含 merge commit）主题和正文必须使用中文，禁止默认英文合并模板。** `<目标分支>` 来源于任务登记/用户确认，不写死默认分支。
7. **方案确认门**：任何方案/设计/修复方向/探针结论在首个实现动作前必须获得用户会话明确确认并落档（STANDARD/FULL 的 `03-开发设计.md` 与 `04-测试用例.md` 一起确认）。评审 PASS 不能替代用户确认。
   - **UI 原型图**：新增界面、调整布局或改变关键交互时，各档位都须先产出可查看的原型图，作为方案确认的一部分。原型覆盖本次改动的关键页面、主要操作和状态（如正常、空态、异常），涉及移动端时补相应视口。LIGHT 在 `task_record.md`、STANDARD/FULL 在 `03-开发设计.md` 记录图或可打开的链接，与设计和用例一并确认后再实现。
8. **主会话编排门**：主会话只做通讯与编排（定级、定事实、写任务书、派发监督、终验复核、提交/合并、汇报）；**写代码、写测试、跑构建回归、撰写需求/设计/用例文档一律派子 worker**；**所有过程/缺陷/变更档案记录（`task_plan.md`/`task_record.md`/`00-索引`/`00-需求原文片段`/`06-过程记录.md`/`07-上线变更总结.md`/`08-Bug修复记录.md`、通过 `scripts/resolve-env-facts.sh` 定位的环境事实清单等）统一采用「主会话供核实事实 → `records` 轻量代理（`--profile records` / `group/md-records`，`effort=low`）按模板精准落盘 → 主会话提交前 `git diff` 复核」执行**，其中客观执行事实（`RESOLUTION`/异常决策、Worker 流水与 `validate-gates.sh --emit-events` 门禁结果）优先由 `<task_dir>/evidence/events.jsonl` 与可选下游 `render-metrics.sh render-log` 自动渲染，`records` 代理专注人工可读业务总结与非脚本采集字段，严禁脱离事实包自由推测或编造数字/方法名；唯一例外是用户当场明确指示“主会话直接改”。
9. **评审轮次与升档上限**：设计评审与 fix-plan 常规最多 2 轮，代码评审常规连续 2 轮同根因 P1 FAIL（或命中实现熔断）、诊断 1 轮未定根因/修后 RED 未转绿打回 DIAG 时，允许新开干净会话触发**唯一 1 次升档兜底**（`--escalate`，默认保持原模型并提思考强度至 `xhigh`）；升档轮仍不过立刻 `BLOCKED` 升级人工裁决（附 4 行决策包），不得无限循环。纯需求口径歧义或缺现场信息直接问人，不靠升档硬猜。
10. **验收先行与自动执行**：STANDARD/FULL 用例由上游 Spec worker 从需求推导并冻结预期，跨族对账不得自审（评审与作者必须不同模型族）；执行落点仅限自动 Playwright、自动 gstack/项目真浏览器 runner、或项目对应后端自动测试 runner（如 JUnit / pytest / vitest）。新档案用 `acceptance_flow_version: 2`（兼容别名 `2026-10-23`）；已执行用例只标 `OBSOLETE` 不删除。完整语义、盲测边界、`ESCALATED`、G4 `evidence.json` 与 `gates.json` 见 `references/acceptance-flow.md`。
11. **含糊口径先澄清**：遇到“不限范围”“需限制在系统选择”等模糊表述，先走 `clarify` 确认再进入 DESIGN 或冻结用例。

## 任务登记与派工前核验

- **一条需求可以拆多个任务**。主控先查重，按能独立验收的成果拆分。每项写明需求归属、范围、验收标准、直接依赖。已有同范围任务就复用；不同执行角色、重试和返修不重复建任务。轻量答疑与只读盘点不派工。
- **无有效回执不开工**。所有档位开工、续派前用 [登记核验](references/registration.md) 实时读取。主控自办也先查。Orca 工程派工必须用 `scripts/task_gate.py --worker-start` 或受检适配器，禁止直接用裸命令、换入口或切看板绕过。看板不可用、编号不符、验收缺失或依赖未完成时停止，并列明原因。只有用户明确授权的特定例外才可单列，例外不可伪造成功回执。
- **逐项追溯**。在已有清单记录每条需求规则对应的正式任务、用例、责任方、交付版本与证据。按用户原意核对正反用例，包括用户看到的结果。测试若反向固化被禁止的行为，退回修正，不能据通过数验收。未做、失败、延期、缺证要分开记，派工结束、合并或推送不改变验收结论。

## 任务事实源（按仓库选择）

以下为默认 MCP 项目。显式选用 local、github 的仓库使用各自 tracker，同样必须回读，故障时不自动切换。


project-dashboard MCP 是唯一任务事实源（状态、负责人、交付物、refs）；本地仅存过程档案，禁止读写已退役的 `project-tasks.yml` / `project.yaml`。完结只允许用 `close_task`（乐观锁 `expected_row_version`），普通 `update_task` 不得设 `done`。MCP 失败即阻断汇报，不伪造状态。

## 探针契约（Probe Contract，`solution_clarity: unclear` 时适用）

1. 实验前写明判定标准（放行 `go` / 澄清 `clarify` / 终止 `kill`），不得事后改口。
2. 列出歧义点与假设，用最小实验或向需求方确认定调；`kill` 是省成本的成功结果。
3. 探针代码一次性使用，结束即删或隔离到 `probe/`；正式实现从干净代码开始，不绕过任何门禁。

## 远端同步门禁（Remote Sync Gate）

主会话负责：检查当前分支/上游与 `git status`（保护全部脏文件，禁止 auto-stash/reset/clean）→ `git fetch --prune` → 干净且仅落后时 `git merge --ff-only @{upstream}`，分叉时显式中文 merge（不 rebase）→ 逐项核对冲突并验证 → 归档分支、前后 SHA、命令与冲突处置；存在无法安全保护的脏文件时直接阻断。

## 开发与修复流程

- **LIGHT 开发**：使用单文件 `<task_dir>/task_record.md`（参考 `templates/light-record.md`），记录 `workflow_tier`、`solution_clarity`、范围/非目标、远程同步、3–5 条验收要点与可执行验证命令；对话确认简要方案后派子 worker 实现（新增行为须 RED→GREEN），完成后由主会话复核 diff 与验证证据关闭。不建 STANDARD/FULL 档案树。
- **STANDARD / FULL 开发**（`INIT → REQ → DESIGN → REVIEW → PLAN → DEV → TEST → CLOSE`）：完整阅读 `references/standard-full-lifecycle.md`；可用或用户要求时通过 `cross-harness-orca` 执行。
- **缺陷修复**（`REGISTER → DIAG(Diagnosis 只读) → TIER → BRANCH → [FIXPLAN(Design-Reviewer)] → RED→GREEN(Implementer) → REGRESS → REVIEW(Reviewer) → MERGE → CLOSE`）：完整阅读 `references/bug-fix-lifecycle.md`。核心纪律：先诊断（先问报告人 → git log 查重 → 代码链路 → 复现兜底）并经用户确认再改代码；Supervisor 建独立修复分支；回归为“受影响用例 + 5–8 条冒烟集”，同用例 3 轮不过升级用户。

## 资源清单

- `references/tiering-guide.md`：I3 护栏包细则、金额/谓词判别式、正反例库、tripwire 与批量/重定级模板
- `references/standard-full-lifecycle.md`：STANDARD/FULL 完整阶段门禁、归档布局与评审契约
- `references/bug-fix-lifecycle.md`：缺陷修复全流程与 Bug 条目格式
- `references/acceptance-flow.md`：验收版本 2、当前结果、`ESCALATED`、`evidence.json` 与 `gates.json` 规范
- `references/model-config.md`：worker 模型配置优先级、预检与降级边界
- `references/testing-strategy.md`：跨技术栈测试底座与 RED 证据规范
- `scripts/validate-gates.sh`：Core + Plugin 分层门禁校验引擎（内建 Core：`G4/G6/G7/G8/G9` + `TIER`；可插拔 Plugin：`scripts/gates/*.sh`，内置 `template-render`、`url-contract`、`ddl-crud`、`secret-scan`、`python-pytest`；支持 `--list-gates`、`--plugins <csv|none>`、`.cross-harness.toml`/`.cross-harness.json` `gates.plugins` 配置、`--strict-escape` 与 opt-in `--emit-events` / `CROSS_HARNESS_EMIT_EVENTS=1`）
- `scripts/emit-event.sh`：零依赖并发安全结构化事件写入器（`schema_version: 1`，写入 `<task_dir>/evidence/events.jsonl` 并自动脱敏）
- `scripts/defect-escape-report.sh`：跨仓库缺陷逃逸聚合分析脚本（`--json`、`--since`/`--until`、`--repeat-threshold`、`--include-light`）
- `scripts/resolve-project-config.sh`：零依赖仓库配置 Schema v1 解析与校验器（`.cross-harness.toml` 首选 + `.cross-harness.json` 兼容回退，`--get` / `--validate` / `--json`）
- `scripts/init-project.sh`：一键多栈（Python/Java/Node/Go/Rust/混合栈/custom）项目初始化脚手架，生成 `.cross-harness.toml`（Python `<3.11` 自动降级 `.cross-harness.json`）与白名单闭环 `env-facts.md`
- `scripts/resolve-env-facts.sh`：通用环境事实清单 7 级路径发现脚本（`--file` > `CROSS_HARNESS_ENV_FACTS_FILE` > `.cross-harness.toml`/`.cross-harness.json` `env_facts_path` > 4 候选路径）
- `scripts/check-env-facts.sh`：环境事实清单防漂移只读巡检脚本（默认静态检查，显式 `--run-checks` 启用白名单只读探针）
- `scripts/tracker.sh`：统一可插拔任务看板调度入口（内置 `trackers/{mcp-dashboard,github,local}.sh` 适配器；支持 `--list-trackers`、`--tracker <type>`、`--json` 统一信封；老项目无配置自动回退 `mcp-dashboard`）
- `scripts/runner.sh`：统一可插拔编排后端调度入口（内置 `runners/{headless,t3code,subagent}.sh`，零外部编排依赖；支持 `--list-runners`、`probe`/`dispatch`/`status`、`--runner <name>`、`--runner-dir <dirs>`、`CROSS_HARNESS_RUNNER_DIR` 与 `~/.cross-harness/runners/` 外部插件扩展）
- `templates/`：`light-record.md`、`task_plan.md`、`design.md`、`test-cases.md`、`acceptance-runbook.md`、`plan.md`、`changelog.md`、`bug-log.md`、`env-facts.md`、`index.md`

## Tracker 适配器

`scripts/tracker.sh` 将任务状态与交付物同步从单一外部看板解耦为可插拔适配器（`scripts/trackers/`）：

- **解析优先级**：`--tracker <type>` > 仓库 `.cross-harness.toml`/`.cross-harness.json` 的 `tracker.type` > 默认回退 `mcp-dashboard`（无配置老项目 100% 兼容）。
- **查看可用适配器**：`scripts/tracker.sh --list-trackers [--json]`（内置 `mcp-dashboard`、`github`、`local`）。
- **配置示例（`.cross-harness.toml`）**：
  ```toml
  schema_version = 1

  [tracker]
  type = "local"         # mcp-dashboard | github | local
  path = "state/tasks"   # local 适配器状态目录（缺省 .cross-harness/tasks）
  # repo = "owner/repo"  # github 适配器目标仓库
  # workspace_id = 1     # mcp-dashboard 可选工作区提示
  ```
- **无内部看板仓库闭环**：Python/开源仓库可在 `.cross-harness.toml` 选择 `local`（纯本地 `.cross-harness/tasks/<task_id>.json` 并发原子写）或 `github`（通过 `gh` CLI 同步 GitHub Issues），并配合 `get` / `update_stage` / `attach_deliverables` / `close` 四动作及 `--json` 统一信封完成阶段同步。

## Runner 编排后端适配器（去中心化 · 零强制依赖）

`scripts/runner.sh` 将子 Agent 派发与运行态隔离从单一客户端解耦为可插拔编排后端（`scripts/runners/` + `~/.cross-harness/runners/` + `CROSS_HARNESS_RUNNER_DIR`）：

- **解析优先级**：`--runner <name>` > `CROSS_HARNESS_RUNNER` > 仓库 `.cross-harness.toml`/`.cross-harness.json` 的 `runner.type` > 默认回退 `headless`（零外部编排器依赖）。
- **支持的编排后端（全部热插拔，同协议切换）**：
  - **`orca`（可视化重编排插件 · 完整保留）**：通过依赖倒置由外部插件接入（软链至 `~/.cross-harness/runners/orca.sh` 或 `CROSS_HARNESS_RUNNER_DIR`），保留全部 Orca 终端可视化、`orca-monitor` 监控、跨族互审守卫、Stop Hook 防早停与 Watchdog 监督；本机可通过 `CROSS_HARNESS_RUNNER=orca` 或 `.cross-harness.toml` 中 `runner.type = "orca"` 设为默认。
  - **`headless`（内置默认 · 零外部依赖便携后端）**：直接调用本机原生 CLI（`codex exec --json` / `claude -p` / `agy -p`）+ 原生 `git worktree`，为只读角色自动注入隔离 `TMPDIR` 与 `PYTHONDONTWRITEBYTECODE=1`，精准采集 Token 与耗时并可选自动追加 `events.jsonl`——适合无 Orca 机器、SSH/CI 与开源用户开箱即用。
  - **`t3code`（内置）**：对接 [T3 Code](https://github.com/pingdotgg/t3code)（`t3` CLI），创建隔离 worktree 与 `.t3code-task.md` 交接包并交由 T3 Code 桌面/Web/移动端多端控制面板执行。
  - **`subagent`（内置）**：零外部 CLI 依赖，输出标准自包含派发 JSON 包，供宿主原生子 Agent 原语直接执行（自动注入盲测/只读守卫）。
  - **自定义外部插件**：任何可执行 `*.sh` 实现 `probe` / `dispatch` / `status` 三动作并放入 `~/.cross-harness/runners/` 或 `CROSS_HARNESS_RUNNER_DIR` 即可无缝接入。
- **全后端统一完成即关契约（Auto-Close on Done）与 Playwright 隔离**：
  - 所有后端（`orca` / `headless` / `t3code` / `subagent`）默认在子任务正常完成后**自动关闭/释放已完成子终端、临时沙箱目录或宿主子 Agent**（`orca` 自动 `orca terminal close`、`headless` 退出并清理只读 `TMPDIR`、`subagent` 回收产出后立即 `manage_subagents(kill)`、`t3code` 回收后关闭线程），**绝不自动删除 git worktree 与分支**（仍须等验收合并后清理）；遇到提问/阻塞/异常则保留现场；需复用终端统一传 `--keep-terminal` 或设 `CROSS_HARNESS_AUTO_CLOSE_ON_DONE=0`。
  - 所有后端同步强制角色 Playwright 隔离：DEV（`implementer`）与白盒评审（`reviewer`）禁止跑全量 Playwright/E2E，真浏览器 Playwright 仅对下游独立黑盒 `validator` 开放。
- **配置示例（`.cross-harness.toml`）**：
  ```toml
  [runner]
  type = "headless"    # headless | t3code | subagent | orca | <custom>
  worktree = true      # 派发时默认创建隔离 git worktree
  # dir = "scripts/custom-runners"  # 可选：仓库内置自定义编排插件目录
  ```
