---
name: cross-harness
description: Use when managing module-sized requirements, splitting or resuming project tasks, implementing registered tasks, fixing module defects, or routing work between LIGHT single-record handling and STANDARD/FULL lifecycle controls.
---

# 跨模型工程驾驭生命周期（cross-harness）

以 **Karpathy 四原则（先想后写、简洁优先、精准修改、目标驱动）** 为总纲，用最少流程和 Token 交付真实可用的代码。严守变更范围与既有未提交改动，编辑前先完成远端同步，按真实风险分层控制。变更涉及特定技术栈时，按 `.cross-harness.toml` / `.cross-harness.json`（`coding_standards`）加载对应规范；所有设计、实现与评审遵循 `software-design-principles`（意图优先、语言地道、克制抽象、反过度设计）。

## 第 0 关：既有规范与复用资产核对表

**所有档位一票否决**。主协调人起草方案或派工 Spec 前先读目标仓 `AGENTS.md`（跨仓逐仓核对），将以下四问连同每项一句答案及路径证据置顶于方案、派工 Spec、方案评审及代码评审任务书。确不适用写理由；缺清单时注明查阅结果并定位既有入口，禁止以缺清单或 Spec 漏写为由绕过规范。

> 1. **主协调人先核 `AGENTS.md`**：是否核对「全局可复用入口与架构红线清单」，把必须接入的既有协议 / 注册中心写入派工单第 1 条及评审单首项？
> 2. **禁绕开注册中心与通用协议**：新增 Agent / Tool、右侧动态工作区（如 `WorkspacePanel`）/ 渲染协议、公共组件等是否接入既有注册中心或通用协议？仅通用能力确实无法表达时按协议扩展适配，严禁在主干页面 / 编排器私开 `v-if` 或硬编码旁路。
> 3. **UI 框架组件铁律**：页面 / 弹窗 / 抽屉是否一律使用项目既定 UI 框架组件？严禁手写裸原生表单控件（`<select>` / `<fieldset>` / `<textarea>` 等，隐藏文件选择除外）。
> 4. **严禁半成品预留协议关单**：新增跨端协议、公共注册中心或通用容器是否在同一任务或明确闭环批次内实现至少 1 个真实业务双端贯通跑通（生产端与消费端，跨前后端时即前后端）并同步更新对应仓 `AGENTS.md`？严禁只建单边预留字段无人消费就标完成。鼓励为易破红线配 15～30 行简洁确定性静态防呆单测，禁止写成复杂编译器。

方案评审先核对接入方案、真实业务闭环用例及批次边界；实现评审先核实际 diff、接入路径、贯通实测和 `AGENTS.md` 更新证据。任一适用项未满足或缺证即 `FAIL`，缺核对不派工；闭环批次内可分步实施，半成品只能记进度，闭环未实测通过禁止最终实现评审 `PASS` 或关单。该门禁优先于评审真实漏洞边界及一般验收处置。

## 流程总览（留骨去肉）

```text
LIGHT / 常规 STANDARD:
  看板登记 → 单段方案 + 异族轻审 → 按确认范围实施 + 定向测试与适用冒烟
  → 异族实现轻审 → 主控核证据交付（单份 task_record.md）

高危 STANDARD（I3 或 L3）:
  看板登记 → 精简设计+验收 → 正式跨族设计评审 → 用户确认
  → 实现 + 真实链路冒烟 + RED→GREEN → 1轮跨模型白盒 Review(只拦真实漏洞) → 交付

FULL（仅 L3 ∧ I3：真正资金写库 / 权限改写 / DDL 大改）:
  看板登记 → 精简4文件(task_record + 03设计 + 04用例 + 按需ddl/) → 跨族设计评审 → 用户确认
  → 实现 + 真实链路冒烟 + RED→GREEN → 1轮跨模型强评审 → 独立黑盒实测 → validate-gates → CLOSE
```

## 角色、Worker 守卫与工作流路由

- **角色与 Provider**：按 `references/model-config.md` 核对方案作者与方案评审、实现者与实现评审两对实际模型家族。主控写方案也要声明自己的家族并核实。
- **Worker 守卫**：被派发的子 worker 完全跳过本 skill 的流程编排（不做看板登记、定级、建档或状态推进），只执行任务书指派内容。
- **主控派工注入**：用独立任务书派发方案（Spec）、方案评审、实现或代码评审时，先置顶第 0 关四问及答案，再贴入 [反过度防御强制注入块](references/review-worker.md#反过度防御强制注入块)，让子代理跳过编排时仍收到红线。
- **路由**：新需求走开发流程；缺陷走诊断先行流程（`references/bug-fix-lifecycle.md`）；只读提问/盘点直接答复，不派工。

## 核心工程红线

1. **先登记再开工**：按 [登记核验](references/registration.md) 在正式看板查重、关联需求并回读任务 ID、状态、验收标准与依赖（默认 project-dashboard MCP，或仓库配置的 `local`/`github`）。无有效回执不开工；Orca 派工走 `scripts/task_gate.py --worker-start` 或受检适配器，禁止绕过。轻量答疑与只读核对不派工。
2. **防御分层与反过度设计（最高设计红线）**：
   - **写边界重防**：权限鉴权、跨用户/跨公司隔离、资金/额度/账务写库、写前实时确认、DDL 与不可逆操作必须严格防守。
   - **只读与对话层从简**：只读查询、页面展示与对话交互默认无状态或弱状态，**严禁为了防理论并发给只读查询叠加跨轮状态机/缓存锁，更不得因此把只读任务拔高成 `FULL`**。
   - **新增状态自证红线**：凡新增跨轮持久化状态字段，或要求大模型手写内部结构化状态字段（如目标编号、版本号、覆盖声明），必须一句话证明「不加会导致真实主流程或写前安全失效」，说不清直接砍掉。
3. **行为变更默认双阶段异族评审**：
   - 主控先对齐范围、依赖及可验证正反例。方案评审核对漏项、错误、过度设计、复用与验收判别力。开发按用户已确认范围执行，重大业务决策仍交用户。
   - **AI 交互三不准与方案评审用户体验一票否决**：涉及 AI 对话 / Agent 功能，设计必须写至少 3 句真实用户大白话的端到端流转，覆盖缺字段、跨单据、错别字和不先拨开关。方案评审任务书须带入[用户体验必查项](references/review-worker.md#方案评审用户体验必查)。三不准、目标页入口和诚实说明保存能力或权限，任一项未通过即判 `FAIL`。
   - **UI 页面先原型、复用全站标准容器与样式**：新增或改版页面，方案评审前须提供可查看原型或明确声明复用既有标准查询、列表或卡片模板。按第 0 关沿用全站组件体系，禁止另起裸容器或裸表单。
   - 开发者先完成定向自测和适用的真实冒烟，异族评审者再核对实际 diff、验收与证据。只拦有触发路径和证据的真实问题。主控核实结论后收敛。
   - 主控先把方案或代码评审意见分为真实阻断、操作提醒、过度防御。操作提醒转派工备忘，过度防御凭事实驳回并记录理由。仅带非阻断建议且已获当前有效异族 `PASS`，过滤后直接定稿。
   - 因操作提醒或过度防御误判 `FAIL` 时，向原评审说明事实，要求同轮更正回执为 `PASS`，不要求作者返修。存在真实 P1 时只修该阻断，定向复核至当前版 `PASS`。任何阶段放行均须当前有效异族 `PASS`，最新回执为 `FAIL` 时严禁主控代签。用户显式授权的例外按 `model-config.md` 单记，不能替代 `PASS` 或覆盖最新 `FAIL`。
   - 深度与豁免按 `references/tiering-guide.md`，轮次和熔断按 `references/standard-full-lifecycle.md`。
4. **先判断修复范围，再写代码**：动手前明确「哪条规则必须成立、谁负责判定、上下游影响与正反例」，在责任方做最小有效改动，不靠下游叠特例补丁；同类问题复发先回溯最早分叉，停止继续加特例。底层共性缺陷即使只暴露一处，也须按[缺陷修复生命周期](references/bug-fix-lifecycle.md)先全仓只读扫描、列全命中与影响面，再由用户决定修复范围。
5. **真实链路冒烟前置 + 清理假桩债**：
   - 涉及 **LLM 多轮对话 / 核心端到端交互** 的改动，进入正式 Review 或交付前必须先跑通 **3～5 条最日常的真实链路/真模型冒烟**（跑不通直接打回，不白烧评审 Token）。
   - 行为改动用栈对应可执行测试验证（禁止纯字符串 `contains` 充当交互/模板 RED）；架构瘦身删除多余状态机时，**允许同步清理绑死在旧内部实现上的历史假桩单测**。全量真浏览器 Playwright 仅在独立 Validator 阶段执行，DEV 与白盒 Review 不重复跑。
   - **交付硬门禁**：前端页面、样式或路由改动须提交真机三连截图，主协调人与验收官逐项肉眼核对并将真图呈现给用户。AI 对话须独立于开发自测，盲测至少 3 句真实不规范口语并核实写工具和实际结果。后端返回可操作的错误根因时，前端须如实提示。适用项未通过不得判 `PASS` 或标完成，详见[交付硬门禁](references/acceptance-flow.md#交付硬门禁)。
6. **单文件精简过程记录（留价值、去文书税）**：
   - `LIGHT` 与常规 `STANDARD` 统一用单文件 `task_record.md`（见 `templates/light-record.md`）。主控在方案和交付关口核对并记录两阶段模型证据、结论与验证结果。
   - `FULL` 压为 **4 个核心文件**（`task_record.md` + `03-开发设计.md` + `04-测试用例.md` + 按需 `ddl/`），兼容存量 12 文件老档案。
   - **取消常规任务专派 `records` 归档代理**（仅在超长重型任务显式需要自动渲染 `events.jsonl` + `render-metrics.sh` 时可选启用）。
7. **方案确认门、远端同步与 Git 权限**：修改代码前先获用户确认（涉及新界面或关键交互时附可查看的 UI 原型或标准模板复用依据）并完成 Remote Sync Gate（保护全部脏文件）。worker 永不 fetch/pull/merge/push/checkout；中文提交信息；**未经用户明确指令严禁 commit / merge / push / 切分支 / 部署**。
8. **收敛与熔断**：实现与自测由同一 worker 完成。方案、实现分别默认 1 轮，仅对真实阻断定向复核。连续失败按 `references/standard-full-lifecycle.md` 处理。
9. **复杂任务按逻辑下拆子任务**：含多段独立逻辑链的大任务，开工前在同一父任务下按具体逻辑拆为 2～4 个自洽的原生子任务，严禁按文件机械切分。按 `references/tiering-guide.md` 独立定级、实现、异族评审并逐项回填销账，全部完结且端到端验收通过后关闭父任务。详见 `references/standard-full-lifecycle.md`。

## 定级（Route First）

先答 I/L 关键问题并引用 `file:line` 证据（命中敏感面/高危时读 `references/tiering-guide.md`）：

- **`I3`（任一是）**：`I-a` 写入/重算资金·额度·账务·授权·审批状态；`I-b` 改动写操作鉴权/归属/租户校验，或放宽敏感字段（账号/银行卡/薪资/证件）/跨公司读取；`I-c` 不可逆对外操作（支付/开票/回调/存量迁移/`DROP`）。否则一般业务写/查询为 `I2`，纯展示文案样式为 `I1`。
- **`L3`（任一是）**：`L-a` 新建独立业务模块或 DDL；`L-b` 改写真实业务写入状态机；`L-c` 改写事务边界·锁·幂等键·扣减算法结构；`L-d` 新增外部回调/验签或跨模块核心契约大重构。（仅改只读查询/筛选不得因自建缓存状态机抬进 `L3/I3`。）其余为 `L1/L2`。

| 命中条件 | 档位与档案 | 是否触发独立跨模型 Review |
|---|---|---|
| `L3 ∧ I3`（高危且复杂） | **FULL**（4 核心文件 + 按需 `ddl/`） | **是**（设计评审 + 1 轮强评审 + 独立实测） |
| `I3`（无 `L3`）或 `L3`（无 `I3`） | **STANDARD（高危）**（`task_record.md` + 按需 `03`/`04`） | **是**（设计评审 + 1 轮强评审） |
| 常规小功能 / 页面交互 / 只读查询 / 局部 Bug（`≤L2 ∧ ≤I2`） | **LIGHT / 常规 STANDARD**（单文件 `task_record.md`） | **是**（方案与实现各 1 轮轻审） |

**定级卡（4 行）**：
```text
定级：<LIGHT|STANDARD|FULL>（provisional|final）｜双阶段评审：<轻量|定向|正式>（定级证据）
L：<L1|L2|L3> — <命中项或无> — <file:line>
I：<I1|I2|I3> — <命中项或无> — <file:line>
防御分层与清晰度：<只读从简/写边界重防> ｜ clarity：<clear|unclear> — <一句话>
```

<a name="worker-派发模式"></a>

## 派发模式与配置解析

- 派发前读 `~/.cross-harness/dispatch-mode`（`serial` 或 `parallel`，缺省 `parallel`，异常按 `serial`；用户当次指令优先）。
- 派发前用配置或 `create-workers.sh --profile <档位> --roles <角色> --dry-run` 解析并记录 `RESOLUTION`（provider / model / effort），启动后核对回执一致；额度或余额紧张时必须先获用户明确同意。
- 编排后端通过 `scripts/runner.sh` 选择（`headless` / `subagent` / `t3code` / `orca` 插件 / 单会话直跑），任务完成默认自动关闭临时终端或沙箱（不删 worktree/分支），遇阻塞保留现场。

## 事实源、探针与资源清单

- **任务事实源**：默认 project-dashboard MCP（仅 `close_task` 设 `done`，失败即阻断不伪造）；显式配置 `local` / `github` 时走 `scripts/tracker.sh`（`trackers/{mcp-dashboard,github,local}.sh`，`--list-trackers`）同样须实时回读。
- **探针契约（`clarity: unclear`）**：先写判定标准（`go`/`clarify`/`kill`），最小实验完即清理，不带探针代码进正式实现。
- **核心文档与脚本**：
  - `references/`：`review-worker.md`（评审真实漏洞边界与顺位）、`tiering-guide.md`（评审深度与 I3 护栏）、`standard-full-lifecycle.md`（生命周期与门禁）、`bug-fix-lifecycle.md`（诊断先行修复流）、`registration.md`（看板登记与 `task_gate.py`）、`testing-strategy.md`（真实链路冒烟与跨栈底座）、`acceptance-flow.md`、`model-config.md`、`implementation-worker.md`、`diagnosis-worker.md`、`validator-worker.md`、`context-packet.md`
  - `templates/`：`light-record.md`（通用单文件 `task_record.md` 模板）、`design.md`、`test-cases.md`、`env-facts.md` 等（兼容存量模板）
  - `scripts/`：
    - `validate-gates.sh`（Core `G4/G6/G7/G8/G9` + Plugin `scripts/gates/*.sh`：`template-render`、`url-contract`、`ddl-crud`、`secret-scan`、`python-pytest`；支持 `--list-gates`、`--plugins`、`.cross-harness.toml` `gates.plugins`、`--emit-events`）
    - `resolve-project-config.sh`、`init-project.sh`、`resolve-env-facts.sh`、`check-env-facts.sh`、`emit-event.sh`、`defect-escape-report.sh`、`tracker.sh`、`runner.sh`、`task_gate.py`（可选下游指标 `render-metrics.sh`）
