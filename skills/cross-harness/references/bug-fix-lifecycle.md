# 缺陷修复生命周期（Bug Fix Lifecycle）

修复流程完整规则。无论 bug 来源（用户报告、测试发现、评审发现、生产告警、偶发发现），共用本流程。

## 阶段一览

```
REGISTER → DIAG → TIER → BRANCH → [FIXPLAN] → RED → GREEN → REGRESS → REVIEW → MERGE → CLOSE
 登记      诊断    定级   建分支    条件评审      复现   修复    回归     评审    合并    关闭
```

## REGISTER — 登记

收到缺陷描述后先建立同一条 Bug 条目：记录来源、报告人、影响对象、现象、目标分支及其来源（项目说明 / 任务档案 / 用户指定）和首次发现时间。目标分支统一记为 `<目标分支>`，由项目说明或任务登记提供，不是默认值。STANDARD/FULL 写入所属任务的 `08-Bug修复记录.md`；LIGHT 写入 `task_record.md`。登记只固化事实，不写未经证实的根因。同时按 `cross-harness/SKILL.md` 先输出 **`provisional` 定级卡**（仅允许填写 `I` 题与症状级 `L`）；`provisional=FULL` 不得直接派发实现，必须经 `DIAG` 查明根因后再定 `final` 卡。

## DIAG — 诊断（不动生产代码）

**诊断完成前，生产代码一行都不改。** Orca 只读诊断由 diagnosis 角色的 worker（默认 Claude Code + `<Diagnosis 角色模型>`，effort high）承担，使用 `dontAsk` 有界只读权限：不改生产代码、测试或档案，只向 Supervisor 回报根因、证据与可执行复现步骤。主会话收到诊断后必须先向用户汇报并取得确认，再由 implementer fix worker 写入正式 RED 测试。
- **DIAG 升档规则**：走完下列信息源顺序后，若 1 轮仍给不出带证据的根因与稳定复现路径，或按原诊断修完但 RED 未转绿被打回 DIAG，停掉旧诊断终端，新开干净会话执行**唯一 1 次 `--escalate`**（默认 `effort=xhigh`）；仍定不住则 `BLOCKED` 附 4 行决策包升级用户。**缺现场信息（报告人未说清路径/缺日志数据）先问报告人，不靠升档硬猜。**

### 诊断信息源顺序（先便宜后昂贵，2026-10-15 实证）

诊断动作按成本从低到高排序，前一步能定位就不许走下一步：

1. **先问报告人**：操作路径、现场状态（行里带出了什么/点了什么）、对照行为（手动选正常而自动带出异常这类差异）。报告人是最便宜最准的信息源，一句"自动不带手动带"就能把问题收敛成"两条路径差在哪"。**用户答不上来，才允许自己搭环境复现**——复现是兜底，不是首选。
2. **git log 近期变更查重**：共享代码库并行开发，报来的 bug 可能刚被同事修掉。`git log --oneline -10 -- <相关文件>` 一分钟排除"修别人修好的 bug"。
3. **代码链路走查**：拿到路径后 grep 调用链定位差异点，判定 bug 在**当前代码**里是否仍存在。
4. **复现（兜底）**：仅当当前代码确有缺陷、且报告人给不出现场信息时，才搭浏览器/数据环境精确复现。

反例（禁止重演）：某配置联动修复未问报告人便先行复现，浏览器+数据库+映射配置取证约 1 小时，答案早已写在近期修复提交的注释里；报告人两分钟能说清的信息（自动带出 vs 显式选择的差异）拿到时已过 5 轮无效动作。

### LIGHT 诊断（两项）
1. **复现依据**：可执行的复现步骤与现场证据；普通 LIGHT 不强制合成失败测试
2. **根因**：定位到具体文件/行/逻辑，附证据

### STANDARD/FULL 诊断（四项，缺一不可）
1. **复现依据**：明确复现步骤、现场输出或现有测试失败记录；正式 RED 测试在 RED 阶段提交
2. **根因**：定位证据（文件:行号、调用链、数据样本）
3. **同类位点扫描**：沿同一规则查不同入口、判定位置和后续使用方，列出同模式位点或说明已查范围及无同类的依据。按 SKILL.md「先判断修复范围，再写代码」说明局部修正、统一判定或结构调整的取舍。
4. **测试缺口分析**：为什么现有测试没拦住这个 bug；补测结论

### 紧急逃逸
生产 P0 可先修复，但**关闭前必须补齐**上述诊断证据。无诊断证据的 bug 不得标记完成。

### 诊断记录
写入所属任务的 `08-Bug修复记录.md`（字段见文末 Bug 条目格式）。

## TIER — 定级

`DIAG` 查明根因、调用链与同类位点后，按 `cross-harness/SKILL.md` 的 7 个二元问题与 5 级优先级链输出 **`final` 定级卡**（含 `workflow_tier`、`complexity`、`impact`、`review_strength`、`tier_reason` 与关键词核销；`LIGHT` 仅限 `L1 ∧ I1` 的文案/样式/明显单行逻辑错误且无写入/鉴权/契约影响）。

- **不豁免原则**：缺陷不因“属于 UAT 缺陷 / 既有模块修复”而豁免 `L-a ~ L-d`；命中 `L-a ~ L-d` 且 `I3`（如新增幂等键/分布式锁、补回调验签、改写状态机）⇒ **`FULL`**（作为原任务的子变更记录或新任务，由用户确认）；未命中 `L-a ~ L-d` 则最高 **`STANDARD`**（`I3` 须执行 `I3 护栏包`）并归口原任务 `08-Bug修复记录.md`。
- **定级记录**：在 MCP 任务描述和 Bug 条目中同步记录 `workflow_tier`、`complexity`、`impact`、`review_strength` 和理由。

## BRANCH — 建分支

**禁止直接改登记的目标分支。**

分支创建、切换和 worktree 准备由 Supervisor 执行；worker 不执行 `git checkout`/`git switch`，只在 Supervisor 分配的 worktree 分支内工作。

```bash
# 仅 Supervisor 在派发修复 worker 前立即执行
git fetch --prune
git checkout -b <修复分支> origin/<目标分支>
```

分支命名：`<修复分支>` 的具体命名由项目说明或任务登记提供。`<目标分支>` 来自 REGISTER 记录，不从项目名、历史习惯或工具默认值推断。

## FIXPLAN — 修复方案评审（条件门）

仅 `FULL` 或 `impact=I3` / `complexity=L3` 的 `STANDARD` 设置本节点（`I3` 遵循 `references/tiering-guide.md` 的 1 页 Fix-Plan 6 字段要求，**严禁 `skipped`**）。诊断根因与修复方向先由 Supervisor 向用户确认；fix-plan 由设计评审 worker（`--profile requirements --roles design-reviewer`）评审，产出与 PASS/FAIL 记入 `06-过程记录.md`（推荐同步写 `gates.json.design_review`）。评审轮次按 `cross-harness/SKILL.md` Core Constraints #9 执行；未通过时更新同一 Bug 条目的修复方案，不另开平行条目。

## RED — 复现测试（STANDARD/FULL 必做；LIGHT 按例外）

按 `references/testing-strategy.md` 选择该技术栈最轻的可执行测试底座。RED 必须先执行真实行为并因业务原因失败；只有环境、选择器或测试接线缺失导致的失败不算复现。

- **RED 证据**：记录项目对应技术栈的测试命令及失败断言，输出必须显示预期业务行为与实际结果不一致。
- 测试写在正式测试目录（非 probe/），修复后它会成为回归测试
- **交互行为类缺陷禁止字符串断言**：RED 必须是当前技术栈下的可执行行为测试，能因业务原因失败；字符串/文本 `contains` 只允许用于接线存在性兜底，不得作为 RED 证据。页面显隐、点击、选择、校验、状态流转、渲染和请求接线均适用。
- 普通 LIGHT 不强制合成 RED；`templates/**` 渲染缺陷与前后端 URL 契约缺陷是 LIGHT 例外。模板缺陷使用真实渲染路径，URL 契约使用真实映射交叉校验；禁止用源码 `contains` 替代，具体底座按 `references/testing-strategy.md` 选择。
- 没有可用测试底座时，先建立能执行该缺陷的最小底座，再修复 bug；不得以字符串断言或静态截图替代可执行 RED。
- **RED 升档规则**：若 `implementer` 连续 2 次写不出因真实业务原因失败的可执行 RED 测试（卡在测试底座/选择器/mock 接线），停掉旧终端，新开干净会话执行**唯一 1 次 `--escalate`**（默认 `effort=xhigh`）；仍失败即 `BLOCKED` 附 4 行决策包升级用户。

## GREEN — 最小修复

- 修复实现由 implementer 角色的 worker（默认 Codex + `<Implementer 角色模型>`）承担；不得由诊断或设计 worker 直接续做修复。
- 修复**刚好让 RED 测试转绿的最小改动**
- 不重构无关代码，不顺手改进
- 修复后同一命令跑测试转 GREEN

**若修复没让 RED 转绿**：根因判断错了 → 回到 DIAG，更新同一条 Bug 条目。**不开平行条目。**

## REGRESS — 回归验证

修复类回归固定为「受影响用例 + 5–8 条冒烟集」；新需求走全量用例表。同一用例连续 3 轮不过即升级用户，不得无限循环。

| 范围 | 要求 |
|---|---|
| 构建 | 项目对应的编译/构建命令成功 |
| 定向 | 本次修复相关测试全绿 |
| 回归 | 受影响模块的对应技术栈测试全绿 |
| 侧扫 | diff 中确认无无关文件混入 |

## REVIEW — 评审

| Tier | 评审要求 |
|---|---|
| LIGHT（`L1 ∧ I1`） | 主 agent 自审 diff + 验证证据（`review_strength: self`；想加独立评审即非 LIGHT） |
| STANDARD（`I ≤ I2 ∧ L ≤ L2`） | 独立评审 worker（跨模型，`review_strength: standard`）对 diff + 证据链终审并输出 `TIER-AUDIT` |
| STANDARD + `I3`（或仅 `L-a` 的 `L3`） | 独立评审 worker 启用强评审（`review_strength: strong` / `--profile critical`），`I3` 须**自行复跑** RED/GREEN，输出 `TIER-AUDIT`（含 UI 行为变更须另起独立盲测） |
| FULL（`L3 ∧ I3`） | 独立强评审 worker + 里程碑复核 + 新盲测验收，输出 `TIER-AUDIT` |

## MERGE — 提交 / 合并 / 发布

仅 Supervisor 在评审 PASS / closeout gate 通过后执行；worker 永不 merge、push 或删除分支。
- **单缺陷完成即本地提交**：每个缺陷修复在测试通过且独立评审 PASS 后，Supervisor 必须立即将该缺陷对应的代码、测试与档案文件精准 `git commit` 到本地当前开发分支（排除 `.idea/`、本地配置等无关改动，中文提交信息），不把多个已完成缺陷攒在工作区里长期不提交；**`git push` 与跨分支合并仍须单独获得用户授权**。
- **跨分支合并**：若使用了独立修复分支，合并目标分支由用户在合并时决定，统一使用 `<目标分支>`，不得假设具体分支存在；用户未明确授权推送时只合并、不推送。

```bash
# 仅 Supervisor 执行；合并时将 <目标分支> 替换为用户选定的分支
git checkout <目标分支>
git merge <修复分支> -m "合并：<中文说明>"
# 仅在推送获单独授权时执行
git push origin <目标分支>
```

- 合并提交的主题和正文也必须使用中文，不得使用默认英文 `Merge branch ...` 模板；worker 任务书必须显式包含同一要求。

- 合并前确认用户在合并时指定的 `<目标分支>` 已同步远程
- 合并后确认 `git log --oneline -3` 包含 fix commit
- 用户授权清理时再删除已合并的 fix 分支

## CLOSE — 关闭

1. MCP `close_task` 或更新所属任务状态
2. Bug 条目补全：修复内容、RED/GREEN 证据、回归证据、评审结论
3. 若修复引入了新表/SQL/权限变更，同步交付物登记
4. **缺陷逃逸闭环校验（新档案 opt-in `bug_escape_schema_version: 1`）**：
   - 在 `task_plan.md` 或 `08-Bug修复记录.md` 声明 `bug_escape_schema_version: 1` 的任务启用 G9 逃逸闭合门禁（未声明的存量老档案与既有 `v2` 档案永久豁免，不得追溯补标）。
   - **免填区**：`found_stage: DEV`（开发实现阶段自测随手发现并修复）不强制填写 `escape_stage` 与 `prevention_hook`（若仍手填，所填值必须合法）。
   - **必填区**：`found_stage` 为 `REVIEW / ACCEPTANCE / UAT / PROD` 的已确认缺陷，在 `CLOSE` 前必须填齐 `found_stage`、`escape_stage` 与 `prevention_hook`，且不得使用 `TODO`/`待定`/`-` 等占位符。
   - **固化优先级（防过度治理红线）**：`硬检查 > 环境事实 > 改文档`——优先固化为可执行回归/契约测试（`test:<路径>`）或静态/机械门禁（`gate:<规则>`），其次沉淀入环境事实清单（`env-fact:<关键词>`）；**仅当同类逃逸累计 ≥ 2 次，或单次 `PROD` / `I3` 级事故时，才允许新增或修订 `skill:<位置>` 文档规则**；偶发单次缺陷可显式填写 `none:<理由>`，严禁无门槛堆砌文档条款。

## Bug 条目格式

写入所属任务的 `08-Bug修复记录.md`（新档案顶部声明 `bug_escape_schema_version: 1`）：

```markdown
## BUG-YYYYMMDD-NN Bug 标题

- 关联步骤：REGISTER.N / DIAG.N / RED.N / GREEN.N / REGRESS.N / REVIEW.N
- 登记：（来源 / 报告人 / 目标分支及其来源 / 时间）
- 现象：（用户看到什么）
- 影响对象：（页面 / API / 模块 / 数据）
- 根因 / 触发条件：（文件:行号 + 调用链）
- 定位证据：（grep 结果/日志/调试输出）
- 同类位点：（列表 或 "已扫无同类"）
- 修复范围判断：（规则、责任方、首个错误决定、受影响与须保留的路径、取舍及正反例）
- 测试缺口：（为什么没拦住 + 补测结论）
- 发现阶段（found_stage）：DEV | REVIEW | ACCEPTANCE | UAT | PROD
- 逃逸环节（escape_stage）：REQ | DESIGN | DEV | TEST | REVIEW | ENV | LEGACY
- 防复发落点（prevention_hook）：test:<路径> | gate:<规则> | env-fact:<关键词> | skill:<位置> | none:<理由>
- 修复与非目标：（改动文件 + 内容摘要 + 明确未动范围）
- RED 证据：（失败测试输出关键行）
- GREEN 证据：（同一测试通过输出）
- 回归证据：（相关模块测试全绿输出）
- 评审结论：（PASS/FAIL + 评审人）
- 上线注意：（迁移/配置/兼容性提醒）
- 剩余风险：
```

## 失败路由

| 失败 | 回到 |
|---|---|
| 诊断不出根因 | DIAG（继续诊断，或升级 Tier 求助） |
| RED 测试写不出 | DIAG（可能不是 bug，或是环境问题） |
| GREEN 后 RED 仍失败 | DIAG（根因错了，更新同一条目） |
| 回归测试失败 | GREEN（修复破坏了其他功能） |
| fix-plan 评审 FAIL | FIXPLAN（同一 Bug 条目内修订方案，轮次按 Core Constraints #9） |
| 代码评审 FAIL | GREEN（按评审意见修复） |
| 连续 3 次同一阶段失败 | BLOCKED，输出根因假设+已尝试+≥2 选项，等人工指示 |

## 关键纪律

1. **不诊断不修**：没有根因的修复是猜谜
2. **不建分支不修**：直接改主分支无法回溯、无法评审
3. **不 RED 不修（S/F 及 LIGHT 模板/URL 例外）**：没有对应复现证据的修复无法证明修对了；普通 LIGHT 用最小定向验证
4. **不回归不关**：修 A 坏 B 的修复是负价值
5. **不评审不关（S/F）**：没有独立评审的修复是自我背书
