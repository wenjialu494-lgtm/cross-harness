# 验收流程规范（版本 2）

本文件定义验收结果、升级处置（`ESCALATED`）、`evidence.json`（G4）与旧结构档案的 `gates.json` 语义。

## 版本说明

新任务档案统一声明 `acceptance_flow_version: 2`（兼容旧别名 `2026-10-23`，两者等价）。未声明已识别版本号的存量老档案保留登记时的既有行为，不做追溯改造。

## 验收执行输入边界（白盒评审与黑盒实测解耦）

- **FULL，或含页面交互 / 前后端联调 / 桌面 GUI 的 STANDARD（含 `impact=I3` + UI）**：独立黑盒实测 worker（`validator`，全新派发会话）**仅允许接收** `04-测试用例.md` 与 `acceptance-runbook.md`，严禁查看 `03-开发设计.md` 或业务源码。Web 页面主力使用 Playwright 并对截图做肉眼视觉巡检；仅原生桌面 App、系统弹窗或非 DOM 控件等场景按需使用 GUI 自动化（Computer Use）。若实测结果与冻结预期不符，如实记录 `FAIL` 或 `ESCALATED`，不得擅自重解释用例预期。
- **纯单模块无页面 / 无外部联调的后端 STANDARD**（含纯后端 `impact=I3` 与常规后端 `L2·I2`）：白盒独立 `reviewer` 可合并执行代码评审与后端自动化测试复验（`I3` 仍须复跑并发/回滚/越权/边界 RED→GREEN）。

## 当前结果判定

执行结果表为**只追加（append-only）**模式。针对每个用例 ID，按文件出现顺序的最后一行即为当前结果；此前各行作为历史留痕保留。

| 当前结果 | 标记要求 | CLOSE 关闭条件 |
|---|---|---|
| `PASS` | 已记录验证证据 | 允许关闭 |
| `OBSOLETE` | 填写非空作废理由 | 允许关闭 |
| `FAIL` | 关联所属任务下的 Bug ID | 已挂 Bug ID + 用户明确决议（延期或接受风险） |
| `ESCALATED` | 记录升级触发条件 + 已耗尽的失败尝试证据 | 用户明确决议/处置方式（如延期、接受风险或放行） |

用户决议必须记录在对应执行行的备注列，或写在 `06-过程记录.md` 含该用例 ID 的记录行中。

## 交付硬门禁

以下要求适用于所有档位。主协调人须确保验收官拿到冻结用例和[验收运行手册](../templates/acceptance-runbook.md)。适用项缺少证据或未通过时，禁止判 `PASS`、进入 `CLOSE` 或标完成，上表的一般处置不豁免这些硬门禁。

- **第 0 关闭环核验**：主控按[既有规范与复用资产核对表](../SKILL.md#第-0-关既有规范与复用资产核对表)核实实际接入。新增跨端协议、公共注册中心或通用容器须在同一任务或明确闭环批次中提供至少 1 个真实业务双端贯通实测，并同步更新对应仓 `AGENTS.md`；单边预留字段无人消费不得关单。
- **UI 交付强制真机三连截图**：凡修改前端页面、样式或路由，真实启动服务，在真浏览器中从左侧菜单点击进入目标页面，并提交三类脱敏真图：
  1. **完整桌面首屏**：保留整页首屏布局，包含左侧菜单高亮、顶部多标签栏、查询区控件宽度与占位文案、主表格 / 卡片容器。
  2. **关键交互态**：按用例截图记录下拉展开、弹窗 / 抽屉及适用的空态或错误态。
  3. **窄屏 / 移动端态**：在真实浏览器渲染的窄视口或移动设备上截图，记录视口尺寸。
- **UI 视觉逐项核对**：主协调人与验收官分别打开真图肉眼核对并记录六项结果，覆盖左侧菜单高亮、顶部多标签栏、白卡容器、查询控件宽度及占位文案无截断、标题与工具栏间距对齐、空态 / 错误态文案。主协调人将脱敏真图直接呈现给用户过目。缺任一类截图或任何视觉项未过均阻断交付，严禁以单测、CSS 正则或仅提供截图路径代替视觉验收。
- **AI 对话交付强制盲测至少 3 句真实不规范大白话**：通过运行中的用户入口使用真实口语，合计覆盖不拨开关、缺字段、跨单据和错别字。按冻结预期检查 Agent 判断、HITL 或默认行为，记录原句、实际回复和脱敏的运行态工具调用及结果证据。只使用迎合实现的工整格式句不算通过。未实际成功调用对应写工具却声称「已记下」「已保存」或「后续会按此执行」，或程序直接甩必填硬报错条，一律判 `FAIL`。
- **错误透出保留可操作根因**：对照真实后端响应与前端可见文案。后端明确返回 503 功能未开启、403 无权限或缺公司归属等可操作状态时，前端须展示相应原因和可执行的处理方式（若有），吞成「加载失败，请重试」等模糊通用报错即判 `FAIL`。

## 升级处置（`ESCALATED`）

仅当自动化目标因以下原因无法完成时，才允许标为 `ESCALATED`：
1. 依赖多角色并发审批或外部真实系统数据；或
2. 已穷尽自动化造数或多会话尝试，并保留完整失败证据。

标记 `ESCALATED` 时无需提前等用户决议，但进入 `CLOSE` 关闭前必须取得用户决议。严禁把本应自动化的用例丢给 UAT 做手工测试。

## 证据清单（`evidence.json` — G4）

存放路径：`outputs/<task>/evidence/evidence.json`（或 `<task_dir>/evidence/evidence.json`）：

```json
{
  "runner": "Playwright",
  "script": "tests/acceptance/example.spec.ts",
  "command": "npx playwright test tests/acceptance/example.spec.ts",
  "exit_code": 0,
  "artifacts": ["screenshots/example.png"]
}
```

G4 机械校验 `script` 文件存在、`exit_code == 0`，且 `artifacts[]` 中每个产物文件都存在（`behavior` 类 UI 变更必须包含截图或 trace 产物）。交付硬门禁要求的三类截图均须列入 `artifacts[]`，并由主协调人与验收官核对内容。旧版纯 Markdown 证据仍兼容可读并输出 `WARN`。证据目录应加入 `.gitignore` 并完成脱敏（不得包含凭据、Cookie、Token 或个人敏感信息 PII）。

## 门禁清单（`gates.json` — G1 / G5 / G6 / 两阶段评审）

结构化门禁清单存放于 `<task_dir>/evidence/gates.json` 或 `outputs/<task>/evidence/gates.json`，填写适用于当前任务的门禁项。

```json
{
  "design_review": {
    "status": "pass",
    "reviewer_provider": "<design-reviewer-provider>",
    "reviewer_model": "<design-reviewer-model>",
    "author_provider": "<spec-provider>",
    "author_model": "<spec-model>"
  },
  "code_review": {
    "status": "pass",
    "reviewer_provider": "<reviewer-provider>",
    "reviewer_model": "<reviewer-model>",
    "author_provider": "<implementer-provider>",
    "author_model": "<implementer-model>"
  },
  "template_render": {
    "status": "pass",
    "command": "mvn test -Dtest=OrderRenderTest",
    "exit_code": 0
  },
  "ddl_crud_smoke": {
    "status": "pass",
    "command": "pytest tests/test_ddl_crud.py",
    "exit_code": 0
  },
  "merged_smoke": {
    "status": "na",
    "conflict_disposition": "none"
  }
}
```

- 对带 `task_plan.md` 的活动档案，`validate-stage.sh` 在 PLAN 及后续阶段要求 `design_review.status: "pass"`，检查双方模型与配置一致、家族互异。字段缺省时读取 `06-过程记录.md`（旧名 `05-过程记录.md`）中最后一条设计评审。历史 `skipped` 仍可阅读，用户确认须另记。
- CLOSE 还要求 `code_review.status: "pass"`，提供实际实现者的 `author_provider`、`author_model` 与实际评审者的 `reviewer_provider`、`reviewer_model`。脚本检查记录中的家族关系，主控核对实际回执与对应 diff。单文件档案由主控核验两阶段证据。
- `template_render`（G1）与 `ddl_crud_smoke`（G5）：要求 `status: "pass"`、非空 `command` 与 `exit_code: 0`。
- `merged_smoke`（G6）：变更范围内未发生合并时填 `"na"`（若 git 历史存在合并提交则会拒绝 `"na"`），否则要求 `status: "pass"` + `command` + `exit_code: 0`。

## UI 风险声明（`ui_change_type`）

在 `task_plan.md` 中声明：
- `behavior`（缺省默认值）：必须提供真浏览器执行证据，按[交付硬门禁](#交付硬门禁)核对三类截图。
- `presentation`：在档案中记录判定理由，页面或样式变更同样执行真浏览器三连截图及视觉逐项核对。
- `none`：不需要页面级证据。

若声明值与实际 diff 存在明显矛盾，校验会输出 `WARN`；仅凭文件扩展名不能单独作为“存在行为变更”的证明。
