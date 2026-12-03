# 任务定级详规（Tiering Guide）

本文件为 `cross-harness/SKILL.md` 定级规则的按需细则。**命中敏感面（SQL/权限/金额/状态/事务/并发/回调/DDL）、拟定 STANDARD 及以上、或为批量任务时，出卡前必读。**

## 1. I3 护栏包（`impact=I3` 且非 `FULL` 时统一执行）

凡 `impact=I3` 但未同时命中 `L3` 的任务（`L1` 与 `L2` 不再区分），一律归入 `STANDARD` 并强制执行以下 6 项护栏：

1. **1 页 Fix-Plan / 设计**（写入 `03-开发设计.md` 或 `08-Bug修复记录.md` 对应条目），必含 6 项字段：
   - **不变量**：资金守恒 / 幂等键 / 授权边界
   - **失败与回滚路径**：事务回滚、补偿或失败返回语义
   - **并发 / 重入场景**：重复点击、并发请求、重试下的行为
   - **同类位点扫描结果**：全仓同模式位点清单或“已扫无同类”
   - **存量脏数据处置**：历史异常记录是否受影响及处理策略
   - **上线与回滚注意**：配置、数据或发布顺序依赖
2. **跨族设计 / Fix-Plan 评审（不得 `skipped`）**：经 `design-reviewer`（`--profile requirements --roles design-reviewer`）≥1 轮（≤2 轮）`PASS`，写入 `gates.json.design_review.status = "pass"`，随后获得用户方案确认（Core Constraints #7）。（注：`L3 ∧ I≤2` 的“加设计评审”同样使用 `--roles design-reviewer` 并写 `gates.json.design_review`，与本条等价。）
3. **必备可执行 RED 清单**（按适用项覆盖，后端runner执行，禁止纯字符串 `contains` 断言）：
   - 并发 / 重复提交幂等（验证不会重复扣减/重复入账）
   - 事务中途异常无半写回滚（验证主从表/额度状态同步回退）
   - 越权主体被拒（含跨用户/跨公司/无权限主体的负向断言）
   - 边界值（`0`、负数、超额、临界值）
4. **强评审（`review_strength: strong`）**：独立 `reviewer` 使用强评审 profile（见 `references/model-config.md`），且评审人必须**自行复跑** RED/GREEN 命令并输出 `TIER-AUDIT` 行。
5. **盲测边界**：纯后端 `I3` 任务完成上述后端并发/回滚/越权 RED 即可，免独立 UI 盲测；`impact=I3` 且含 UI 行为变更时，须新起独立会话做盲测验收并产出 `evidence.json`。
6. **中途升档熔断**：护栏包任一步骤发现实现需要改动 `L-a ~ L-d`（如改写事务边界、加锁、改状态集合或建表 DDL），立即停止并上报 `BLOCKED-RETIER`，重出卡升级为 `FULL`。

## 2. 边界判别式（消除关键词反射）

### 2.1 金额判别式（是否被后端信任）
- **纯展示格式**（千分位、小数位、前端显示文案，且不参与提交/落库）⇒ `I1`
- **前端默认值 / 前端校验改动，但后端重算或服务端校验兜底**（前端值不被后端当作可信落库或扣减依据）⇒ `I2`
- **前端金额值被后端直接当作可信输入落库、计入额度或进入支付/开票/对账** ⇒ `I3`

### 2.2 谓词方向判别式（收紧 vs 放宽）
- **收紧可见范围**（修正列表/查询过度暴露）⇒ `I2`
- **放宽可见范围**（如新增 `OR EXISTS …` 授权过滤）：
  - 一般业务单据列表/详情放宽 ⇒ `I2` + **强制负向 RED**（验证“不该看见的人仍看不见”）
  - 放宽范围涉及**敏感字段**或**跨公司 / 跨租户**数据隔离 ⇒ `I3`

### 2.3 非资金表写 SQL
- `INSERT / UPDATE / DELETE` 写入非资金、非额度、非授权授予、非审批流转的普通业务表（如备注、草稿、打印次数）⇒ 至少 `I2`（不得因含 `UPDATE` 自动判 `I3`，也不得因“只改一个字段”降到 `I1`）。
- 任何 `*Mapper.xml`、`.sql` 或服务端模板数据绑定改动 ⇒ 至少 `STANDARD`。

### 2.4 敏感字段与下游财务输入
- **敏感字段清单**：账号、银行卡号、薪资、身份证件号、认证凭据；放宽其读取范围或跨公司/租户越权暴露属于不可逆信息泄漏 ⇒ `I3`。
- **查询 / 导出结果直接作为入账、支付、开票或财务对账输入** ⇒ `I3`。

### 2.5 L2 结构判据与新模块 I 判定
- 无 `L3` 命中时，满足以下任一信号即 `L2`：① 跨层（前后端 / DTO / mapper↔service）；② 改动的函数或全局状态被 ≥2 个调用点或页面共用（`rg` 可查）；③ 同文件内 ≥3 个相互依赖的状态变量或回调需联合推演（须在定级卡列出）；④ 非机械改动 >3 个文件。
- **同质机械多处替换**（如多页面同一文案、同一 CSS 类名批量替换，且前端值不被后端当可信输入）无论涉及多少文件仍算 `L1`。
- **新建业务模块（`L-a`）的 `I` 判定**：按其**上线后将写入、重算或暴露的内容**判定，不得以“目前尚未上线/暂无真实用户数据”为由压低 `I`。

## 3. 正反例回放库（Worked Replay Examples）

| 场景 | L / I 判定 | 最终档位与强度 | 关键词核销与关键要求 |
|---|---|---|---|
| **Batch A（后端 SQL 批，如 `CASE-01/05/06/10/19`）**：含 `CASE-01` `OR EXISTS` 放宽候选查询 + `CASE-06` 导出 N+1 改 `IN` 批量 | `L2 · I2` | `STANDARD`（`standard`） | 命中 SQL/权限词：`CASE-01` 为只读列表谓词放宽且不泄敏感字段/不跨公司，须补“不该看见的人仍看不见”负向 RED；`CASE-06` 只读批量改写跨 mapper↔service |
| **Batch B（前端+共享 JS 批，如 `CASE-02/03/07/14/15`）**：含 `CASE-03` 单链路默认金额写入 `row.totalAmount` | 视 `CASE-03` 后端是否信任 | 后端重算 ⇒ `STANDARD`（`L2·I2`）；前端落库 ⇒ **拆出 `CASE-03`** | 按金额判别式先核查后端：`row.totalAmount` 若由后端重算/校验兜底则全批共享 JS（≥2 页）为 `L2·I2`；若前端值被后端直接信任落库/占额度，则 `CASE-03` 为 `I3`，**必须拆出独立任务**走 `STANDARD + I3 护栏包` |
| **3 行扣款条件/边界值局部修正**（在既有事务内改条件/边界，不改事务边界、锁、幂等键、状态集合、扣减算法结构） | `L1/L2 · I3` | `STANDARD + I3 护栏包`（`strong`） | 命中 `I-a`；适用 `L-c` 局部修正豁免不升 `L3`；须 1 页 Fix-Plan 经 `design-reviewer` PASS + 并发/回滚/边界 RED + 强评审复跑 |
| **新增幂等键 / 分布式锁修重复扣款**（即使属于 UAT 缺陷或既有模块） | `L3 · I3` | `FULL`（`strong`） | 命中 `L-c` 且触发 `I` 地板（`I ≥ I3`）；缺陷不因 UAT/既有模块豁免 `L-a~L-d` |
| **多页文案 / 纯 CSS 样式批量替换**（同质机械替换，无后端可信输入改动） | `L1 · I1` | `LIGHT`（`self`） | 无敏感写路径；同质机械多处替换保持 `L1`，不因文件数多误升 `STANDARD` |
| **只读 `SELECT` 补 2 个展示列**（改 mapper + DTO + 页面展示） | `L2 · I2` | `STANDARD`（`standard`） | 命中 SQL 词：只读非资金查询且跨 mapper↔service DTO，为 `L2·I2`，不升 `FULL` |
| **新建只读报表模块（含新表 DDL）**（不触资金/授权/状态/回调/不可逆） | `L3 · I2` | `STANDARD + 设计评审 + strong` | 仅命中 `L-a`；强制 `design-reviewer`（`--roles design-reviewer`）+ `strong` 评审 + `ddl/` + 独立 `05` + G5 |

## 4. Tripwire 清单与 `BLOCKED-RETIER`

派发任务书（`context-packet.md` / `implementation-worker.md`）必须明确列出 `Allowed files` 与相关 tripwire。实现或修复中若发现必须触及**未在定级卡中声明**的任一 tripwire，**立即停工**并上报 `BLOCKED-RETIER`，不得擅自修改后事后补记：

- `@Transactional`（新增或修改传播行为/事务边界）
- `FOR UPDATE` / 悲观锁语句
- `synchronized` / 分布式锁（如 Redisson / Redis 锁）
- `<insert` / `<update` / `<delete`（MyBatis XML 或注解写 SQL）
- `ALTER TABLE` / `CREATE TABLE` / `DROP` 等 DDL
- 状态枚举定义或状态迁移分支
- 鉴权注解 / 拦截器 / 权限校验切面

### Re-tier 记录模板（写入 `task_plan.md` `decisions` 与 `06-过程记录.md`）

```text
- RETIER | 原定级：<tier (L?/I?/strength)> → 新定级：<tier (L?/I?/strength)> | 触发：<file:line / tripwire> | 处置：<补齐 Fix-Plan/设计评审/升级 FULL> | 确认：<用户确认原话或 BLOCKED-RETIER>
```

## 5. 批量任务定级规则与迷你卡模板

- **定级单位**：一个登记任务 / 一次派发 + 一次本地提交。
- **汇总规则**：批的 `workflow_tier` 与 `review_strength` 取批内各项 `max`；批内各项共享同一文件或 ≥2 页共享 JS 时，批复杂度至少 `L2`；批 ≥5 项且跨层时，登记须说明为何不拆。
- **强制拆单**：**同批禁止混装 `I3` 与 `≤I2` 项**；任何 `I3` 项必须拆出为独立登记任务（独立 Fix-Plan、独立评审、独立提交）。

```markdown
| 项 | L（命中题/证据） | I（命中题/证据） | 关键词核销 | 归属 |
|---|---|---|---|---|
| CASE-01 | L1 — 无（单条查询）— `Mapper.xml:42` | I2 — 放宽列表谓词 — `Mapper.xml:48` | 权限/SQL：只读列表放宽，无敏感字段，须负向 RED | 同批 |
| CASE-03 | L2 — 共享 JS — `multi-link.js:88` | I3 — 前端金额信任落库 — `Service.java:115` | 命中 I-a：前端金额参与额度/落库 | **拆出独立任务** |
```

## 6. Reviewer `TIER-AUDIT` 检查清单

所有 `STANDARD` 及以上任务的独立 `reviewer` 必须在评审报告末尾输出一行：

```text
TIER-AUDIT: L?/I? (aligned | under-classified | over-classified) — <file:line 依据>
```

- `aligned`：定级卡证据、`complexity`/`impact`、`review_strength` 与实际 diff 一致，所需护栏均已兑现。
- `under-classified`（**计为 P1 阻断**）：实际 diff 写入资金/额度/授权/审批、放宽敏感字段或跨公司读取、或触及 `L-a~L-d` 却未按对应级别与护栏执行；必须退回 `TIER` 重定级、补齐 Fix-Plan/跨族设计评审/并发回滚 RED 或升档 `FULL`。
- `over-classified`（**计为 P2 提示**）：例如纯只读展示列或非事务局部改动被过高定级；记录供用户裁决或校准，不阻塞已通过验证的交付。
