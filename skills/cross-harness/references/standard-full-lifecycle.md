# STANDARD / FULL 生命周期规范

评审深度按 `tiering-guide.md`。常规任务在单份 `task_record.md` 记录两阶段证据，主控分别在实施前、交付前核验。任务状态唯一存储在 project-dashboard MCP（或配置的 `local`/`github` tracker）。

## 精简归档布局（兼容存量老档案）

| 档位 | 必需档案（`<task_dir>/`） | 说明 |
|---|---|---|
| **LIGHT / 常规 `STANDARD`** | 单文件 `task_record.md`（参考 `templates/light-record.md`） | 记录方案、范围与正反例、两阶段结论、真实冒烟与定向测试、遗留事项。 |
| **高危 `STANDARD`（`I3` 或 `L3`）** | `task_record.md` + `03-开发设计.md` + `04-测试用例.md`（含 DDL 时加 `ddl/`） | 合并计划、过程、变更与 Bug 根因到 `task_record.md`；存量 `task_plan.md` / `06-过程记录.md` / `08-Bug修复记录.md` 档案保持只读兼容。 |
| **`FULL`（仅 `L3 ∧ I3`，如含 DDL 的资金写库或核心权限改写）** | **4 核心文件**：`task_record.md`、`03-开发设计.md`、`04-测试用例.md`、按需 `ddl/`（涉及真浏览器盲测加 `acceptance-runbook.md`） | 废除 `00-索引`、`00-需求原文片段`、`01-需求理解`、`02-边界`、`05-实施计划`、`07-变更报告`、`08-Bug修复记录` 拆分抄写；新档案默认声明 `acceptance_flow_version: 2`，按需启用 `bug_escape_schema_version: 1`（G9）。 |

## 阶段状态映射（MCP 同步）

阶段转换同步更新 MCP 状态。Orca `validate-stage.sh` 只读取旧结构的 `task_plan.md`，有看板信息才查一致性。活动任务进入 PLAN 或后续阶段须有方案 PASS，CLOSE 还查结构化实现评审 PASS，已结束档案照原样阅读。单文件路径与非 Orca 入口由主控核对真实回执、家族、改动及验证证据。
- `INIT` → `todo`；`REQ / DESIGN / REVIEW` → `design_in_progress`；`PLAN` 完成 → `design_done`；`DEV / TEST` → `in_progress`；阻塞 → `blocked`；待验收 → `pending_acceptance`（挂齐交付物）；完结仅走 `close_task` → `done`。

## 精简阶段门禁

- **第 0 关一票否决**：起草前主控核目标仓 `AGENTS.md`，方案及派工 / 评审单置顶 [第 0 关四问](../SKILL.md#第-0-关既有规范与复用资产核对表) 及答案，再贴入 [反过度防御强制注入块](review-worker.md#反过度防御强制注入块)。缺核对不派工，任一适用项未过判 `FAIL`，不得过滤为非阻断建议。
- **主控过滤与放行（方案、代码评审通用）**：先将意见分为真实阻断、操作提醒、过度防御。操作提醒转派工备忘，过度防御凭事实驳回并记录理由。当前有效异族 `PASS` 仅带非阻断建议时，过滤后直接定稿。仅因提醒或过度防御误判 `FAIL` 时，向原评审说明事实，要求同轮更正回执为 `PASS`，不退回作者返修。真实 P1（如漏租户校验、接口或口径错误）只修该阻断，定向复核至当前版 `PASS`。任何阶段放行均须当前有效异族 `PASS`，最新回执为 `FAIL` 时严禁主控代签。用户显式授权的例外按 `model-config.md` 单记，不能替代 `PASS` 或覆盖最新 `FAIL`。

### 1. INIT & DESIGN — 登记、极简设计与冻结用例
- **看板登记与环境事实**：先回读正式需求/任务 ID、状态与依赖；通过 `skills/cross-harness/scripts/resolve-env-facts.sh` 定位项目环境事实清单（兼容 `.cross-harness.toml` `env_facts_path`、`docs/env-facts.md` 等；新仓库用 `skills/cross-harness/scripts/init-project.sh` 初始化），可选跑 `skills/cross-harness/scripts/check-env-facts.sh` 巡检。
- **极简设计（Karpathy 简洁优先）**：遵循 `software-design-principles`（意图优先、克制抽象、复用已有资产）。**防御分层与状态自证**：写边界（权限/资金/写前确认/DDL）重防，只读查询与对话层从简无状态；凡新增跨轮持久化状态或 LLM 手写协议字段，必须一句话证明不可替代，否则砍掉。
- **冻结用例与覆盖矩阵**：`04-测试用例.md` 从需求推导正反例并冻结预期；`03-开发设计.md` 含精简需求覆盖矩阵与按层实施顺序（如 DDL → Model/Schema → Service → Router/UI）。
- **方案评审**：常规用一段方案列范围、依赖和正反例，由异族评审核对漏项、冲突、可复用逻辑、过度设计与验证判别力。高危走正式设计评审并核对覆盖矩阵与环境事实。评审通过后按用户已确认范围执行，涉及新增业务决策、越界或 UI 确认仍交用户。

### 复杂任务按逻辑下拆原生子任务（Subtask 分层交付）

- **何时拆（看逻辑，不看文件数）**：单个任务含多段先后依赖清晰的独立逻辑，且单次交付范围过大、不利于实现与精准评审时，开工前在同一父任务下用 `create_subtask` 拆为 2～4 个逻辑子任务。严禁按文件数或目录机械切分，也严禁硬拆紧耦合的同一段逻辑。
- **怎么拆（依具体逻辑选切法）**：业务能力可分阶段独立交付时，按业务功能闭环拆。跨端契约前后强依赖时，按契约底座 → 上下游消费拆。每个子任务必须是逻辑自洽、边界清晰、有对应冻结用例（TC 子集）且能独立跑通可执行测试的完整单元。后一子任务直接只读对照前一子任务已落地的代码，防止契约漂移。
- **独立闭环与按子任务定级**：每个子任务独立完成「实现 + 离线可执行测试/适用冒烟 → 异族代码 Review → 回填原仓 → `update_subtask(done)`」，不跨子任务累积巨型 diff。按各子任务自身风险依 `tiering-guide.md` 独立定级，命中 `L3` 或 `I3` 走强评审，其余走常规轻审。新增协议的底座与消费按明确闭环批次实施，未贯通的协议子任务只能记进度，严禁先标完成。父任务原有门禁继续适用。全部子任务完结且端到端验收通过后，再用 `close_task` 关闭父任务。
- **已定稿方案不重审业务**：父任务已完成方案评审（`design_done`）并获用户确认时，拆分只核对各仓最新基线、未提交保护清单、子任务逻辑边界与 TC 归属，不重开已拍板的业务讨论。

### 2. DEV — 最小实现与前置真实链路冒烟
- 开工前完成 Remote Sync Gate，严守 `Allowed files` 与既有脏文件。
- **行为验证**：按 `references/testing-strategy.md` 用可执行测试验证（含 `templates/**` 渲染级测试 G1、前后端 URL 契约测试 G2），禁止纯字符串 `contains` 充当行为 RED。**架构瘦身删除多余状态机时，允许同步清理绑死在旧内部实现上的假桩单测**。
- **前置真实链路冒烟（AI / 核心交互必做）**：涉及 LLM 多轮规划或核心端到端流程的改动，送正式 Review 或交付前必须先跑通 **3～5 条最日常的真实链路/真模型冒烟**并记录输入与实际表现；真链路跑不通直接修正，不白烧评审 Token。
- DEV 与白盒 Review 阶段不跑全量 Playwright，由独立实测节点或前置冒烟覆盖。

### 3. TEST — 白盒评审与实测验收
- **独立跨模型白盒评审**：实现者完成自测和适用冒烟后，异族 `reviewer` 核实际 diff、验收与证据。主控核证据后收敛。评审范围与深度按 `tiering-guide.md`。
  - **Review 真实漏洞边界铁律（第 0 关通过后适用）**：
    1. **只拦真实可触发漏洞，严禁推动防御性改写**：仅核心主流程不通、真实安全/资金/数据事故、明确违背验收标准或外部契约可判 P1 打回；假设内部函数乱调、多重理论并发窗口、要求给只读查询套状态机/缓存锁/冗余兜底、风格偏好或无锚点补测建议，一律不得判 P1，也不得要求为此改代码。
    2. **先审主流程与简洁度，再审安全底线**：评审有权直接指出「过度防御 / 建议删减」，禁止逼开发继续叠补丁。
    3. **无真实漏洞直接 PASS**：禁止靠堆叠 P2 或防御性猜测打回；允许主控与实现方凭事实直接驳回过度防御建议。
    4. **收敛复评归因**：仅复评新发现的真实主流程/错额/越权 P1 写 2 行上轮漏检归因。
- **独立黑盒实测（Validator）**：仅 `FULL` 或 `I3` 含复杂 UI/跨端联调时另起独立盲测 `validator`（只读 `04-测试用例.md` + `acceptance-runbook.md`），执行真浏览器 Playwright + 截图视觉巡检，结果落 `outputs/<task>/evidence/evidence.json`（G4）。运行实查前按 `.cross-harness.toml` `commands.build` 重建产物，测试双向状态转换；含 DDL 时跑真实 CRUD 冒烟（G5）。
- **单次升档与熔断**：方案和实现各默认 1 轮，仅真实阻断修正后按同一阶段定向核对。某阶段 2 轮实质性 P1 未收敛（诊断 1 轮未定根因）时，按既有配置仅尝试 1 次 `--escalate`，仍不过即 `BLOCKED` 交用户拍板。无可核验异族或额度受限时按 `model-config.md` 停在对应阶段，禁自签。事前评审缺失如实记录，禁止事后补造。

### 4. CLOSE — 精简收尾与机械门禁
先按第 0 关核实际接入及闭环证据。新增跨端协议 / 公共注册中心 / 通用容器须有至少 1 个真实业务双端贯通实测与对应仓 `AGENTS.md` 更新，未通过不得关单。

1. 更新 `task_record.md`（或存量 `06-过程记录.md`）记录最终改动、验证结果、评审结论与未尽事项；如发现新环境陷阱，顺手补入 `env-facts.md` 并同步 `AGENTS.md`（不另派 `records` 代理）。
2. 合并过他人提交时跑合并态冒烟（G6）。
3. **机械门禁（Core + Plugin，高危/FULL 执行）**：运行 `skills/cross-harness/scripts/validate-gates.sh <task_dir> [--repo <repo> --base <ref>] [--plugins <csv|none>] [--strict-escape] [--emit-events]`（内建 Core `G4/G6/G7/G8/G9` + Plugin `scripts/gates/*.sh`：`template-render`、`url-contract`、`ddl-crud`、`secret-scan`、`python-pytest`；`--list-gates` 查看，支持 `.cross-harness.toml` `gates.plugins`）。仅当显式启用 `--emit-events` 采集 `<task_dir>/evidence/events.jsonl` 时，可按需运行 `render-metrics.sh render-log --task-dir <task_dir>` 刷新事实表。
4. 核对 `git status`、diff 与必要中文职责/流转注释；**仅在用户明确授权后**执行本地中文提交、合并或推送，随后通过 `close_task` 完结任务。

## 失败路由与 Tracker 适配器

- 失败按最近根因回退（需求不清→`REQ`；设计过重或矛盾→`DESIGN`；实现/真冒烟/评审 P1→`DEV`），同用例连败 3 轮升级用户。
- 阶段同步与交付物可通过 `scripts/tracker.sh`（内置 `trackers/{mcp-dashboard,github,local}.sh`，`--list-trackers` 枚举）执行 `get` / `update_stage` / `attach_deliverables` / `close`（`mcp-dashboard` 仅允许 `close_task` 设 `done`）。
