# STANDARD / FULL 生命周期规范

在 `cross-harness` 将任务路由到 `STANDARD` 或 `FULL` 后阅读本文件。默认以 project-dashboard MCP 为正式看板。仓库明确指定其他 tracker 时，以该 tracker 为准。过程档案不能代替登记。

## 归档布局（按档位区分）

| 档位 | 必需档案（`<task_dir>/`） | 说明 |
|---|---|---|
| **STANDARD（轻量 4~5 件套）** | `task_plan.md`、`03-开发设计.md`、`04-测试用例.md`、`06-过程记录.md`、按需 `08-Bug修复记录.md` | 需求摘要、边界、覆盖矩阵、实施步骤可并入 `03-开发设计.md`；变更总结写在 `06-过程记录.md` 末节。存量 12 文件档案仍完全兼容。 |
| **FULL（完整 12 文件 + `ddl/`）** | `00-索引.md`、`00-需求原文片段.md`、`01-需求理解.md`、`02-边界与范围约束.md`、`03-开发设计.md`、`04-测试用例.md`、`acceptance-runbook.md`、`05-实施计划.md`、`06-过程记录.md`、`07-变更报告.md`、`08-Bug修复记录.md`、`task_plan.md`、`ddl/` | 仅 `L3 ∧ I3` 任务走完整 12 文件；`L3 ∧ I≤2`（如纯只读新模块含 DDL）的 STANDARD 须建 `ddl/` 与独立 `05-实施计划.md`，是否 12 文件由 `SKILL.md` 优先级链决定。 |

新档案统一声明 `acceptance_flow_version: 2`（兼容别名 `2026-10-23`）；存量老档案不追溯迁移，再次变更仅对改动部分补用例。

## 任务状态契约（`task_plan.md`）

```yaml
task_id: T003
workspace_id: 1
mcp_task_id: 100
task_title: 示例任务
requirement_id: R001
project_topic: 示例项目
workflow_tier: STANDARD|FULL
tier_reason: <reason>
complexity: L1|L2|L3                   # optional
impact: I1|I2|I3                       # optional
review_strength: self|standard|strong  # optional
solution_clarity: clear|unclear
clarity_reason: <one-line reason>
acceptance_flow_version: 2
bug_escape_schema_version: 1  # optional; enables G9 defect escape closure (legacy archives exempt)
ui_change_type: behavior|presentation|none  # optional; omitted means behavior
current_stage: INIT|REQ|DESIGN|REVIEW|PLAN|DEV|TEST|CLOSE
current_step: <STAGE.number|DEV.Mnumber|REVIEW.fixnumber|CLOSE.number>
status: in_progress|blocked|completed
artifacts: { ... }
steps: {}
stage_history: []
decisions: []
pending_questions: []
blocked_by: []
errors: []
```

**状态同步减负**：过程期仅在阶段边界更新 `steps`，不必每微步刷新；CLOSE 前一次性核对回填。恢复任务前必须确认已完工产物与证据仍在。

## 阶段状态映射（MCP 同步）

阶段转换必须与 `task_plan.md` 的 `stage_history` 同一动作同步 MCP 状态；`validate-stage.sh` 不一致即 `exit 4` 阻断。

| 生命周期阶段 | MCP status |
|---|---|
| `INIT`（未开工） | `todo` |
| `REQ / DESIGN / REVIEW` | `design_in_progress` |
| `PLAN` 完成（待编码批准） | `design_done` |
| `DEV / TEST` | `in_progress` |
| 阻塞（BLOCKED / UNVERIFIED-BLOCKING） | `blocked` |
| DEV/TEST 完成待验收处置 | `pending_acceptance`（须同时 `update_task_deliverables` 挂齐交付物；打回→`in_progress`） |
| `CLOSE`（`close_task`） | `done` |

## 生命周期门禁

### INIT — 登记
- **FULL 必做**：从权威需归逐字裁剪本任务章节到 `00-需求原文片段.md`（标章节与版本），作为唯一原文副本，下游引用不整段复制；整本需归只挂在需求级。**STANDARD** 可将精简需求摘要直接并入 `03-开发设计.md`。
- **环境事实浮出**：通过 `skills/cross-harness/scripts/resolve-env-facts.sh` 7 级定位项目环境事实清单（兼容 `--file` / `CROSS_HARNESS_ENV_FACTS_FILE`、仓库 `.cross-harness.toml`/`.cross-harness.json` 的 `env_facts_path`、`02document/环境事实清单.md`、`docs/环境事实清单.md`、`docs/env-facts.md`、`ENV_FACTS.md`；新仓库可通过 `skills/cross-harness/scripts/init-project.sh` 一键初始化配置与 `env-facts.md`，或基于 `templates/env-facts.md` 创建），命中当前域的条目摘要进入任务上下文包（严禁含凭据或本机信息）。
- 退出条件：MCP 任务 ID/状态/依赖已登记，边界与验收口径明确。按 [登记核验](registration.md) 回读。按需求对照所有任务，逐条标出谁负责、哪些用例验证、哪些仍缺项。一个任务可对应多条规则，同一需求的独立成果可分别定级和验收。

### REQ & DESIGN — 需求、设计与冻结用例
- 由同一个 **Spec Worker**（`--profile requirements --roles spec`，兼容旧别名 `requirements`/`designer`；配置规则见 `references/model-config.md`）完成：
  1. **需求消化**：一句话目标、关键规则、疑点假设（挂 `pending_questions`）、边界（动谁/不动谁）；遇模糊口径先走 `clarify` 确认，禁止带歧义冻结。
  2. **初版 `04-测试用例.md`**（基于 `templates/test-cases.md`）：只从需求推导，禁止读源码/选择器反推；覆盖粒度 **1:N**（每条规则/字段至少 1 条，复杂规则按场景拆多条）；预期结果列在用户确认后冻结，后续不得因实现改写。
  3. **`03-开发设计.md`**：模块边界、数据/API/UI 契约、权限/事务/并发/失败处理、DDL 与**「需求覆盖矩阵」**小节（`需归出处 | 需求规则/字段 | 设计落点 | 用例ID | 处置`——含系统带出展示列，缺行或无用例映射即 P1）。**高内聚低耦合与复用优先（前后端通用）**：设计前必先检索目标仓已有复用资产（`AGENTS.md`、`docs/环境事实清单.md` 及公共组件/Service/Helper/DTO/SQL 片段），能复用严禁重复造轮子；遵循通用 skill `software-design-principles`（意图优先、语言地道、克制抽象，引入抽象层或模式须简述「隔离了什么变化 / 当前语言地道写法 / 能否退化」并拦截模式驱动与无意义单实现接口）；凡任务引入新的公共组件体系、共享布局范式、全局交互约定或后端通用服务/工具封装，须在设计范围与实施步骤中默认纳入「沉淀/更新目标仓库 `AGENTS.md` 与 `docs/环境事实清单.md`」（目标仓尚无则主动初始化）。
  4. **执行落点与运行手册**：补齐 `04-测试用例.md`「执行落点」列（仅限自动 Playwright / gstack 或项目真浏览器 runner / 栈对应后端 runner 如 JUnit、pytest、vitest）；FULL 及涉及浏览器验收的 STANDARD 编写 `acceptance-runbook.md`（账号只用别名、不含真实凭据）。

### REVIEW — 跨族设计评审与用户确认
- Spec 在现有设计中说明关键规则、判定职责、影响路径和取舍。设计评审按 SKILL.md「先判断修复范围，再写代码」核对能否从源头解决，独立验证正反例是否能区分候选方案，并指出遗漏路径与过度重构。
- **FULL 与 `impact=I3` 或 `complexity=L3` 的 STANDARD**（定义见 `SKILL.md` 7 题优先级链与 `references/tiering-guide.md`）：必经 **Design Review Worker**（`--profile requirements --roles design-reviewer`）跨族评审与覆盖对账（`I3` 须先落 1 页 Fix-Plan/设计 6 字段），Spec 不得自审自己的用例，评审与作者须不同模型族，**严禁 `skipped`**。
  - 对账以原文/需求为准：漏行、未挂用例、从实现反推、预期含糊、OUT/偏差无理由均判 P1；评审摘要须记 `覆盖矩阵 N 行，全部映射用例 / 缺 M 行` 与环境事实二问 `环境事实：命中/无命中/新 EF/无新 EF`。
  - 发现缺口先实查代码/库/模板，区分「实现缺失（P1）」与「设计文档漂移（回写文档）」。
  - 最多 2 轮，未收敛升级用户；通过结论写入 `gates.json.design_review`（推荐）或 `06-过程记录.md`。
- **非 I3/L3 的 STANDARD**（`impact ≤ I2 ∧ complexity ≤ L2`）：可跳过设计评审，直接将 `03-开发设计.md` + `04-测试用例.md` 交用户确认（并在 `gates.json.design_review` 记 `status: "skipped", user_confirmed: true` 或在 `06-过程记录.md` 记用户确认原话）。
- **方案确认门（全档必过）**：设计 + 用例表须一起获用户会话确认后才能进入 DEV。

### PLAN — 可执行实施计划
- 按依赖排序改动层与验证命令（如 DDL → Model/Schema → Service → Router/Controller → UI → 集成验证）。
- STANDARD 可将实施步骤直接写在 `03-开发设计.md` 末节「实施步骤」；FULL 或 ≥5 文件/含 DDL 独立成档 `05-实施计划.md`。

### DEV — 开发实现
- 开工前确认远端同步完成，且作用域内无未决 `UNVERIFIED-BLOCKING` 项。
- 行为改动必须先有可执行 RED 再最小 GREEN（底座见 `references/testing-strategy.md`）。
- **G1 模板渲染门禁（Plugin `template-render`）**：改动 `templates/**` 服务端模板时，须有生产等价渲染级测试（如 `WebContext + TemplateEngine.process`），非字符串 `contains`；结果记入 `gates.json.template_render`。
- **G2 URL 契约门禁（Plugin `url-contract`）**：新增/修改前端请求 URL 或后端路由映射时，须有交叉契约校验测试（非硬编码 `contains`）。
- **DEV 阶段不跑重型真浏览器 Playwright 验收**：实现阶段聚焦后端/组件/契约单测与编译构建快速闭环（仅缺陷修复需复现交互 Bug 时可定向跑单条 RED）；全量 Playwright 真浏览器实测与截图视觉巡检统一后置到下游独立黑盒 **Validator** 节点执行，避免重复消耗 Token 与耗时。
- 重要分层完工后按需做里程碑复核。

### TEST — 白盒代码评审与黑盒实测验收
- **白盒代码评审（STANDARD / FULL 必做）**：独立 `reviewer` 专注白盒代码质量、设计原则与隐蔽逻辑/安全/并发暗雷终审，回答环境事实二问并输出 P1/P2、`TIER-AUDIT` 行与 PASS/FAIL；`impact=I3` 或 `complexity=L3` 使用 `review_strength: strong`（纯后端 `I3` 评审人须自行复跑核心后端 RED/GREEN）。**白盒评审阶段不跑 Playwright 或真浏览器实测**。
- **黑盒实测验收（Validator 独立实测节点 — 唯一真浏览器/视觉验收落点）**：
  - **FULL，或含页面交互 / 前后端联调 / 桌面 GUI 变更的 STANDARD（含 `impact=I3` + UI）**：另起独立盲测验证 worker（`validator`，不复用上游/评审会话），**严禁看 `03-开发设计.md` 与业务源码**，只读 `04-测试用例.md` + `acceptance-runbook.md` 对真实运行系统逐条实测——**统一由本节点执行 Playwright 真浏览器测试 + 截图肉眼视觉巡检**（核对布局溢出/断截、深浅色滚动条、文字黏连、`<12px` 极小字、固定列压截、浮层过渡残影与移动端换行；发现硬伤直接判 `FAIL`），原生桌面 App / 系统弹窗 / 非 DOM 控件按需采用 GUI 自动化（Computer Use），结果写入 `outputs/<task>/evidence/evidence.json`（G4）。
  - **纯单模块无页面 / 无外部联调的后端 STANDARD**（含纯后端 `I3` 与常规后端 `L2·I2`）：无需跑 Playwright，由独立 `reviewer` 合并完成代码评审与后端自动化测试复验（纯后端 `I3` 须按 `I3 护栏包` 跑通并发/回滚/越权/边界后端 runner RED→GREEN）。
- **回归口径**：修复类跑“受影响用例 + 5–8 条冒烟集”；新需求跑全量用例表；同用例连续 3 轮不过升级用户。FAIL 立即记 `08-Bug修复记录.md` 并挂用例 ID（挂不上说明用例缺口，先补用例对账）。
- **运行态实查纪律**：
  1. 实查前先同步并重建运行产物（如按 `.cross-harness.toml`/`.cross-harness.json` 的 `commands.build` 重建或重启服务），通过 `resolve-env-facts.sh` 定位环境事实清单并核对触发标签（可选运行 `skills/cross-harness/scripts/check-env-facts.sh` 做防漂移巡检）。
  2. 交互/显隐/状态类改动必测双向转换路径（空→有、有→空、折叠→展开），不得只测稳态。
  3. 冒烟中任何需手动 JS 救场的现象即缺陷信号，立即登记，不得当作准备工作。
  4. **G5 DDL×代码联合冒烟（Plugin `ddl-crud`）**：含 schema 变更时，DDL 落地测试库后必跑真实 CRUD 全路径（含普通 `insert` 全字段），结果记入 `gates.json.ddl_crud_smoke`。

### CLOSE — 交付安全收尾
1. 核对评审结论与 `04-测试用例.md` 最终结果（`PASS`/`OBSOLETE` 直接可关；`FAIL`/`ESCALATED` 语义见 `references/acceptance-flow.md`）。
2. **Refs 与交付物同步**：各阶段产物落盘即通过 MCP `update_task` 同步 `refs`（不积压到最后）；变更报告须在转 `pending_acceptance` 或 `close_task` 前就位（FULL 独立 `07-变更报告.md`，STANDARD 写在 `06-过程记录.md` 末节）。
3. **环境事实与复用规范沉淀（前后端通用，主动触发）**：通过 `skills/cross-harness/scripts/resolve-env-facts.sh` 定位目标仓环境事实清单；凡任务发现新环境/联调陷阱，或新增前后端公共组件、共享布局范式、全局交互规范与后端通用服务/工具封装，必须写入目标仓库的 `docs/环境事实清单.md` 与 `AGENTS.md`（目标仓尚无则**主动初始化**，禁止因「原仓库未维护」跳过），明确复用入口与高内聚低耦合红线，并抽查 ≤2 条旧条目（可运行 `skills/cross-harness/scripts/check-env-facts.sh` 巡检；过期标 `状态: stale` 不删除）。
4. **G6 合并态冒烟**：任务期间合并过他人提交时，在合并态重跑冒烟并注明冲突处置；无合并记 `gates.json.merged_smoke.status = "na"`（或 `无合并，N/A`）。
5. **机械校验（Core + Plugin 分层门禁）**：运行 `skills/cross-harness/scripts/validate-gates.sh <task_dir> [--repo <repo> --base <ref>] [--plugins <csv|none>] [--strict-escape] [--emit-events]`（`--list-gates` 可只读查看 Core `G4/G6/G7/G8/G9` 与 `scripts/gates/*.sh` 内置插件：`template-render`、`url-contract`、`ddl-crud`、`secret-scan`、`python-pytest`；传入 `--repo` 时读取 `.cross-harness.toml`/`.cross-harness.json` `gates.plugins`，缺省或为空自动兼容 legacy 3 插件，`["none"]` 或 `--plugins none` 显式关闭全部插件；`exit 5` 阻断，输出摘录记入 `06`；其中 G9 仅对同时声明 `acceptance_flow_version: 2` 与 `bug_escape_schema_version: 1` 的新档案生效，未声明的存量档案与既有 v2 档案永久豁免，支持 `--strict-escape` / `CROSS_HARNESS_STRICT_ESCAPE=1` 启用阻断；传 `--emit-events` 或 `CROSS_HARNESS_EMIT_EVENTS=1` 时将 `gate_checked` 含 `gates` 与 `plugins` 字典追加至 `<task_dir>/evidence/events.jsonl`）。若启用了自动事件流，收尾时可通过 `render-metrics.sh render-log --task-dir <task_dir>` 幂等刷新 `06-过程记录.md` 事实区块，让 `records` 代理专注人工可读业务总结与非脚本采集字段。
6. 核对 `git status`、diff 与业务意图注释；仅在用户明确请求后由主会话提交、合并至用户确认的 `<目标分支>`，推送需单独授权，最后通过 MCP `close_task` 关闭。

## 评审、缺陷与契约规则

- **评审记录格式**：不建 `review/` 目录，每轮摘要记 `06-过程记录.md`（优先同步写 `gates.json.design_review`）：
  - 设计评审：`- 第N轮 | 设计评审 | 评审人 <Provider>/<模型> | 作者 <Provider>/<模型> | PASS/FAIL | P1摘要→处置`（`<Provider>` 须与配置的 design-reviewer / spec provider 一致，如 Codex、Claude、Antigravity；`validate-stage.sh` 据此校验）
  - 代码评审：`- 第N轮 | 代码评审 | 评审人 <Provider>/<模型> | 作者 <Provider>/<模型> | PASS/FAIL | P1摘要→处置`（reviewer 与 implementer 的 provider 须来自配置）
  - 证据不足不得判 P1；已确认 P1 阻断，P2 记录待用户收尾裁决；降级/升档须写谁/哪轮/原因（记 `DOWNGRADE` / `ESCALATION` 行）。
- **反过度防御评审约束（Pragmatic Review Guardrails，所有设计/白盒评审必守）**：
  1. **只拦真实可触发故障，禁推过度防御**：`P1` 必须有真实、可复现或合理可触发的业务/安全/数据事故路径（资金错算、越权、敏感信息泄露、串单、核心契约破坏或崩溃）；严禁基于“假设内部函数被乱调 / 极端理论窗口”要求层层堆砌冗余校验、双重兜底或过度抽象（对齐 `software-design-principles`：只在外部边界校验，内部代码信任契约）。
  2. **禁止教条式字面扣帽**：因正向补齐边界/安全测试导致用例数多于初版计划、或文档细碎措辞差异，一律不得作为 `FAIL` 或阻断项（仅当漏测核心需求或删减基线用例时才提问题）。
  3. **最小改动建议优先**：提出修复建议时优先给出最简单、直观的一处收口方案，严禁借评审名义强推复杂状态机、多余抽象层或损害可读性的防御式嵌套。
  4. **严格区分阻断线**：只有确凿 `P1` 才判 `FAIL` 打回；非阻断 `P2/P3` 仅列为建议由主会话与用户裁决，不得靠堆叠非阻断 `P2` 将可用代码打回返工。
- **单次升档与人工介入闭环**：
  - **触发线**：出方案（`spec` / `FIXPLAN`）常规 2 轮实质性 P1 未收敛、写代码（`implementer`）常规 2 轮同根因 P1 FAIL 或命中 `Re-plan if` 熔断、诊断（`diagnosis`）常规 1 轮无确凿根因或修复后 RED 未转绿打回 DIAG 时，停掉旧 worker 终端，新开干净会话带入现状与失败证据执行**唯一 1 次 `--escalate`**（默认保持原模型升思考强度至 `xhigh`；实现升档前由 Supervisor 先判 diff 是接着修还是回退 `<base>` 重写）。纯需求口径模糊或缺现场信息直接问人，不靠升档硬猜。
  - **人工介入决策包（升档 1 轮仍不过 → 立刻 `BLOCKED`）**：同步将 `task_plan.md` 与 MCP 置 `blocked` 并填 `blocked_by`，向用户交付 4 行决策包：① 卡点阶段与含升档轮的轮次；② 未消除 P1 原话 / 报错输出 / 关键 `file:line`；③ 根因归类（口径分歧 / 模型能力触顶 / 环境数据阻塞）；④ 4 个标准选项（给拍板继续 / 授权临时换更强或异家族模型 / 拆小降范围 / 保留现场人工接管）。用户拍板后将决议写入 `task_plan.md` `decisions` 并恢复状态，不覆盖历史 FAIL。
- **Bug 流程**：所有来源缺陷统一遵循 `references/bug-fix-lifecycle.md` 并追加写入所属任务的 `08-Bug修复记录.md`（STANDARD 首次发现缺陷时创建，FULL 自 REQ 常驻）。
- **未验证契约（Unverified Contracts）**：外部/待确认契约在设计中标为 `UNVERIFIED-BLOCKING`（开工前必须确认，否则阻断）或 `UNVERIFIED-SPIKE`（DEV 限时实测验证，失败回落保守方案）；解决后原地回写答案与日期。
- **注释与提示词契约（Comment & Prompt Contract，全语言通用）**：每个新建或重构的函数/方法必须有清晰的中文文档注释说明职责（Javadoc/docstring/JSDoc/Go doc 等），状态机、审批流、工作流或编排节点与条件分支须写清流转注释（`流转：说明 → 目标`），并在 SQL 安全、事务/锁/幂等或非显而易见约束处保留意图注释，清除纯代码翻译注释；涉及 LLM 提示词时须按用途集中收口（常量/模板 + 构造器，护住 KV-Cache 静态前缀，顶层禁塞单次 Bug 特例/编码/地名）。
- **交付物登记（Deliverables）**：通过 MCP `update_task_deliverables` 登记（核心类型 `sql`/`config`/`doc`，无 SQL 省略，多 SQL 挂 `ddl/`）。

## 失败路由

| 失败类型 | 回到阶段 |
|---|---|
| 需求/任务拆分错误 | `INIT` |
| 业务规则或边界不清 | `REQ` |
| 设计矛盾或设计评审阻断 | `DESIGN / REVIEW` |
| 依赖/顺序/测试步骤缺失 | `PLAN` |
| 实现、代码评审或验收失败 | 对应 `DEV` 步骤 |
| 归档、Bug、门禁或交付物缺失 | `CLOSE` |

## Tracker 适配器与无内部看板闭环

阶段状态、交付物与关闭事实可通过 `scripts/tracker.sh`（底层加载 `scripts/trackers/{mcp-dashboard,github,local}.sh`，可用 `tracker.sh --list-trackers` 枚举）统一同步：

- **4 标准动作契约**：
  - `get --task-id <id>`：查询任务状态、阶段与交付物。
  - `update_stage --task-id <id> --stage <STAGE> [--title <t>] [--status <s>] [--note <n>]`：推进阶段（`mcp-dashboard` 沿用上表 `stage → status` 映射，且严禁将 `CLOSE` 或 `--status done` 路由到 `transition_task_status`，遵守 `close_task`-only 红线）。
  - `attach_deliverables --task-id <id> [--deliverable <d>] [--file <path>] [--ref <name=url>]`：幂等登记交付物与引用。
  - `close --task-id <id> [--expected-row-version <int>] [--deliverable <d>] [--file <path>] [--ref <name=url>] [--summary <s>]`：关闭任务（默认 `mcp-dashboard` 输出 `close_task` 桥接契约 JSON，语义与 MCP-only 流程一致）。
- **`local` / `github` 无内部看板同步示例**：
  ```bash
  # 纯本地 JSON 状态（复用 tracker.path，默认 .cross-harness/tasks）
  skills/cross-harness/scripts/tracker.sh --repo . --tracker local --json update_stage --task-id T001 --stage DEV
  skills/cross-harness/scripts/tracker.sh --repo . --tracker local --json close --task-id T001 --summary "验收通过"

  # GitHub Issues（读取 tracker.repo 或 --github-repo）
  skills/cross-harness/scripts/tracker.sh --repo . --tracker github --github-repo org/repo --json update_stage --task-id 42 --stage TEST
  ```
