# Cross-Harness

> **Agent = Model + Harness** — 面向多模型家族的 AI 研发驾驭工程（Harness Engineering）微内核框架：跨模型互审、机械门禁、白盒/黑盒双独立验收、四维全热插拔（Provider × Gate × Tracker × Runner），零厂商锁定。

[![CI](https://github.com/wenjialu494-lgtm/cross-harness/actions/workflows/ci.yml/badge.svg)](https://github.com/wenjialu494-lgtm/cross-harness/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](./LICENSE)

[English README](./README.en.md) · [可复现 Python A/B 实测基准](./benchmarks/python-expense-ab/README.md) · [设计原则 Skill](./skills/software-design-principles/SKILL.md)

<p align="center">  
  <img src="./docs/architecture.svg" alt="Cross-Harness Architecture" width="100%" />  
</p>

---

## 为什么做 Cross-Harness？

市面上大多数 AI 编程 Skill 停留在“写几百行提示词希望模型自觉遵守”。一旦遇到涉资金、并发、权限隔离或复杂状态机的真实生产任务，单一模型经常写出**“全部自测通过、但线上藏着致命暗雷”**的代码。

**Cross-Harness** 把 AI 研发从“提示词自觉”升级为**确定性软件工程护栏**：

- **跨模型家族强制互审**：作者与评审必须来自不同模型家族（如 Gemini / Kimi ↔ DeepSeek / Claude / OpenAI），从物理机制打破同源盲区。
- **白盒评审与黑盒实测彻底解耦（拒绝重复跑浏览器）**：
  - **DEV 实现阶段**：聚焦快速后端/组件/契约单测与编译构建，不跑重型全量 Playwright；
  - **Code Reviewer（白盒）**：专注代码质量、设计原则与隐蔽逻辑/并发/安全暗雷，**绝不跑 Playwright**；
  - **Validator（黑盒）**：严禁阅读设计与源码，**唯一负责**按冻结用例表执行真浏览器 Playwright + 截图视觉巡检（原生桌面/系统弹窗按需调用 Computer Use）。
- **四维热插拔微内核（零外部强制依赖）**：
  - **Runner 编排后端**：同时支持**零依赖轻量后端**（`headless` 原生 CLI + `git worktree`、`subagent` 宿主原生子 Agent）与**可视化多 Agent 控制面板适配器**（`orca`、`t3code`），并支持任意自定义 `.sh` 插件扩展；
  - **Provider 模型/CLI**：内置 `codex`、`claude`、`antigravity`，支持 `~/.cross-harness/providers/*.sh` 自定义扩展；
  - **Gate 机械门禁**：内建 `G4/G6/G7/G8/G9` 核心门禁 + 可插拔 `python-pytest` / `secret-scan` / `template-render` / `url-contract` / `ddl-crud`，0 Token 阻断；
  - **Tracker 任务看板**：内置 `local`（纯本地并发安全 JSON）、`github`（GitHub Issues CLI）与 `mcp-dashboard`。
- **成本克制与反过度设计**：按 `L/I` 二维风险自动分档（`LIGHT` / `STANDARD 甜点区` / `I3·FULL`），并内置 `software-design-principles` 防止 AI 越写越套壳。
- **自带工程护城河**：64 组自包含回归测试（含零依赖隔离、并发原子锁、路径穿越防护、只读沙箱 `TMPDIR` 隔离）。

---

## 真实 A/B 实测数据（零编造 · 完整复现脚本见 `benchmarks/`）

在同一隔离 Python 报销审批与部门预算原子扣减仓库（SQLite + pytest，含并发抢预算、幂等隔离、跨租户与大额审批边界）中，使用**完全相同的实现模型**实测对比：

| 指标               | 对照组 A（无 Harness 裸跑）       | 实验组 B（Cross-Harness 完整闭环）   | 实测结论                                      |
| ---------------- | ------------------------- | --------------------------- | ----------------------------------------- |
| **15 项需求基线盲测**   | `15 / 15`                 | `15 / 15`                   | 需求清晰时主流程打平                                |
| **6 项深水区生产对抗探针** | **`4 / 6`（逃逸 2 个高危 Bug）** | **`6 / 6`（0 逃逸）**           | *A 逃逸空串幂等键撞单 + 负数金额扣成负额度；**B 全拦***      |
| **跨族评审投入与拦截**    | —                         | 仅 **`$0.2647`**（占总费 11.3%）  | 编码前拦 **4 P1** + 59 绿测试下再揪 **3 P1 + 2 隐坑** |
| **真实 API 费用**    | `$0.7023`                 | `$2.3370`（`3.33×`，净增 ¥11.8） | 90.5% 缓存命中，以极小边际成本换取 0 资金事故               |
| **自动化测试资产**      | 27 用例（315 行）              | **67 用例（726 行，+148%）**      | 含 `threading.Barrier` 真并发压测               |
| **核心业务代码行数**     | 295 行                     | **303 行（0 冗余抽象层）**          | `software-design-principles` 有效防止过度设计     |

> 完整盲测套件、种子仓与原始指标解读见 [`benchmarks/python-expense-ab/`](./benchmarks/python-expense-ab/README.md)。

---

## 30 秒快速上手
在正式实施前阅读[完整流程](skills/cross-harness/SKILL.md)。


**真实派工前请先[核验正式任务登记](skills/cross-harness/references/registration.md)。** 一个需求可分多个任务，各任务独立回读归属、状态、验收标准与依赖。下方 dry-run 只展示命令，不代表获准开工。

### 1. 安装（支持 Codex / Claude Code / Antigravity）

```bash
git clone https://github.com/wenjialu494-lgtm/cross-harness.git
cd cross-harness
./install.sh
```

### 2. 一键初始化任意仓库（支持 Python / Java / Node / Go / Rust）

```bash
# 自动探测技术栈并生成 .cross-harness.toml 与防漂移 env-facts.md
skills/cross-harness/scripts/init-project.sh --repo /path/to/your-repo --tracker local

# 只读白名单巡检环境事实是否 FRESH
skills/cross-harness/scripts/check-env-facts.sh --repo /path/to/your-repo --run-checks
```

### 3. 选择任意编排后端并运行机械门禁

```bash
# 查看所有可用编排后端（headless / t3code / subagent / orca / 自定义插件）
skills/cross-harness/scripts/runner.sh --list-runners

# 零外部依赖 headless 模式派发独立只读代码评审（自动隔离 TMPDIR + 无字节码 + 精确采集 Token）
skills/cross-harness/scripts/runner.sh --repo /path/to/your-repo --runner headless --json dispatch \
  --role reviewer --provider codex --effort medium --spec-file review-spec.md --dry-run

# 运行 Core + Plugin 机械门禁（0 Token 校验测试证据、密钥扫描、覆盖矩阵与缺陷逃逸）
skills/cross-harness/scripts/validate-gates.sh --list-gates --repo /path/to/your-repo
```

---

## 按风险档位的成本甜点区

| 风险档位                        | 适用场景               | 推荐编排策略                                                                                                   |
| --------------------------- | ------------------ | -------------------------------------------------------------------------------------------------------- |
| **LIGHT (`L1·I1`)**         | 文案、样式、单文件明确小改      | 单文件 `task_record.md` 直出，**严禁跑 5 阶段**                                                                     |
| **STANDARD 甜点区 (`L2·I2`)**  | 日常 60%+ 常规需求       | 跳过 Design Review，采用 **Implementer + 1 轮跨族白盒 Reviewer（`effort=medium`）+ [有 UI/联调加独立黑盒 Validator] + 机械门禁** |
| **I3 护栏包 / FULL (`L3·I3`)** | 资金、额度、并发、事务、权限、DDL | 拉满 **Spec + 跨族 Design-Reviewer + TDD Implementer + 强评审（`high`/`max`）+ 独立黑盒 Validator + 全套门禁**            |

---

## 本地运行全套自测（无需任何外部服务）

```bash
bash tests/run-all.sh
```

## 产出物与自动报告体系

在任意业务仓库使用 Cross-Harness 时，所有过程档案、门禁证据、事件流与运维分析报告均按确定性路径沉淀，拒绝“聊完就忘、无据可查”。

### 1. 六类核心产出物报告

| 报告类型 | 落盘位置 / 载体 | 生成与查看命令 | 核心内容 |
| --- | --- | --- | --- |
| **任务交付与变更报告** | `docs/<task_dir>/`（LIGHT 仅 `task_record.md`；STANDARD 含 `03/04/06`；FULL 另含 `07-上线变更总结.md` 与 `ddl/`） | 随生命周期阶段由 `records` 轻量代理按模板沉淀 | 风险定级卡、需求覆盖矩阵、冻结测试用例、代码评审记录、上线变更与回滚总结 |
| **自动事件流与跨模型度量报告** | `<task_dir>/evidence/events.jsonl`、`<task_dir>/06-过程记录.md` | `render-metrics.sh render-log --task-dir <task_dir>`<br>`render-metrics.sh metrics --group-by role-provider-model --json <repo>` | 幂等回填 `06-过程记录.md` 事实区；跨模型/跨角色汇总耗时、Token、门禁结果、打回与升档统计 |
| **机械门禁与黑盒实测验收报告** | `<task_dir>/evidence/gates.json`、`<task_dir>/evidence/evidence.json`（含截图/trace） | `skills/cross-harness/scripts/validate-gates.sh <task_dir> --repo <repo> --emit-events` | 白盒结构化门禁（`G4/G6/G7/G8/G9` + 插件）与黑盒 Validator 真浏览器 Playwright/视觉巡检证据（两者严格解耦） |
| **跨仓库缺陷逃逸分析报告** | 基于各任务 `08-Bug修复记录.md` 实时聚合（支持 JSON / 文本） | `skills/cross-harness/scripts/defect-escape-report.sh <repo> [--since YYYY-MM-DD] [--json]` | 按 `found_stage` 统计开发/评审/验收/线上逃逸率、高频重复根因告警、未闭合回归钩子清单 |
| **环境事实防漂移巡检报告** | `docs/env-facts.md`（7 级路径自动发现） | `skills/cross-harness/scripts/check-env-facts.sh --repo <repo> --run-checks` | 只读白名单巡检运行环境与依赖版本，输出 `FRESH` / `STALE` / `DRIFT` 状态与偏离详情 |
| **框架自测与 A/B 实测基准报告** | `tests/run-all.sh`、[`benchmarks/python-expense-ab/`](./benchmarks/python-expense-ab/README.md) | `bash tests/run-all.sh` | 98 组核心微内核单测 + 64 组集成回归套件清单，以及可复现 Python A/B 对抗实测数据 |

### 2. 常用报告一键生成示例

```bash
# 1. 将事件流自动渲染回 06-过程记录.md（幂等更新事实区块，不覆盖人工总结）
skills/cross-harness/adapters/orca/scripts/render-metrics.sh render-log --task-dir docs/T001-demo

# 2. 按「角色 × Provider × 模型」输出跨模型效能与打回率度量报告（支持 --since / --until / --json）
skills/cross-harness/adapters/orca/scripts/render-metrics.sh metrics --group-by role-provider-model /path/to/your-repo

# 3. 聚合全仓库缺陷逃逸率与未闭环回归钩子（CI 门禁可加 --json）
skills/cross-harness/scripts/defect-escape-report.sh /path/to/your-repo

# 4. 生成/校验任务级机械门禁报告并追加事件总线
skills/cross-harness/scripts/validate-gates.sh docs/T001-demo --repo /path/to/your-repo --emit-events
```

### 3. 目标仓库产出物目录布局

```text
your-project/
├── .cross-harness.toml                      # 仓库级配置 (stack / commands / gates / tracker / runner)
├── docs/
│   ├── env-facts.md                         # 运行时环境事实清单 (check-env-facts.sh 只读巡检)
│   └── T001-任务标题/                        # 任务过程档案目录 (<task_dir>)
│       ├── task_record.md                   #   LIGHT 档仅此单文件
│       ├── task_plan.md                     #   STANDARD/FULL 阶段状态与决策记录
│       ├── 03-开发设计.md                    #   定级卡 + I3 Fix-Plan + 需求覆盖矩阵
│       ├── 04-测试用例.md                    #   冻结用例表 + 追加式执行结果
│       ├── 06-过程记录.md                    #   评审记录 + 自动渲染事实区块 + 变更总结
│       ├── 07-上线变更总结.md                 #   FULL 档独立上线与回滚变更报告
│       ├── 08-Bug修复记录.md                 #   按需缺陷记录与 G9 逃逸闭合字段
│       └── evidence/
│           ├── gates.json                   #   结构化门禁证据 (design_review / python_pytest / ...)
│           ├── evidence.json                #   黑盒 Validator Playwright/截图验收清单 (G4)
│           └── events.jsonl                 #   自动脱敏事件总线 (供 render-metrics.sh 统计)
└── .cross-harness/
    ├── tasks/<task_id>.json                 # local 看板状态与交付物索引 (github/mcp 模式下不生成)
    └── runs/<run_id>.json                   # headless 每次派发的精确 Token 与耗时记录
```

## 仓库目录结构

```text
cross-harness/
├── skills/
│   ├── cross-harness/                       # 唯一主 Skill（安装即得全部能力）
│   │   ├── SKILL.md                         # 定级、硬红线、甜点区策略与资源总览
│   │   ├── references/                      # 生命周期、I3 护栏、验收规范 + 全部角色任务书模板
│   │   ├── templates/                       # 任务/设计/冻结用例/环境事实/Bug 模板
│   │   ├── scripts/                         # 零外部依赖核心微内核 (init/config/gates/tracker/runner/emit-event)
│   │   └── adapters/orca/                   # 可选 Orca 控制面板适配器 (providers/hooks/watchdog/orca.sh)
│   └── software-design-principles/          # 独立的跨语言克制抽象与反过度设计 Skill
├── benchmarks/python-expense-ab/            # 可复现 Python 实测 A/B 基准与对抗套件
├── tests/run-all.sh                         # 全套 64 组自包含回归测试入口
└── install.sh                               # 一键安装上述 2 个 Skill + 注册 orca runner
```

## License

[MIT](./LICENSE)
