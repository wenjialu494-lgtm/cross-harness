# {{TASK_ID}} {{TASK_TITLE}} 验收运行手册

本手册是验收官的输入之一。记录运行环境、数据准备与实测取证步骤。用例及预期仍以冻结用例表为准。

| 字段 | 内容 |
|---|---|
| `base_url` | {{BASE_URL}} |
| `start_command` | `{{START_COMMAND}}` |
| `auth_method` | {{AUTH_METHOD}} |
| `test_accounts` | {{TEST_ACCOUNT_ALIASES_AND_REDACTED_NOTES}} |
| `seed_command` | `{{SEED_COMMAND}}` |
| `reset_command` | `{{RESET_COMMAND}}` |
| `browser_runner` | {{BROWSER_RUNNER}} |
| `evidence_dir` | `outputs/<task>/evidence/` |
| `service_logs` | {{SERVICE_LOG_LOCATIONS}} |

## 证据约定

- 运行 `evidence.json` 必须包含 `runner`、`script`、`command`、`exit_code`、`artifacts[]`。
- 证据目录默认写入项目 `.gitignore`。
- 截图、trace、网络日志和测试输出必须脱敏，禁止保留凭据、Cookie、Token 或个人敏感信息。
- 账号只写别名与脱敏说明，不写真实账号、密码或令牌。

## 启动与重置

1. 按 `start_command` 启动与日常实例隔离的验证环境。
2. 按 `auth_method` 建立测试态；所需账号仅通过 `test_accounts` 的别名引用。
3. 按 `seed_command` 准备数据，按 `reset_command` 恢复用例前置状态。
4. 服务异常时从 `service_logs` 指定位置取证；日志落档前先脱敏。

## 交付硬门禁取证

按[验收流程](../references/acceptance-flow.md#交付硬门禁)执行适用项。缺证据或任一适用项未过，禁止判 `PASS` 或标完成。

- **UI 三连截图**（改页面、样式或路由必填）：真实启动服务，从真浏览器左侧菜单点击进入。填写菜单路径、目标页、关键交互用例、视口尺寸和截图落点，三类真图列入 `artifacts[]`。

| 截图 | 必须可见 | 操作与证据路径 |
|---|---|---|
| 完整桌面首屏 | 左侧菜单高亮、顶部多标签栏、查询控件宽度与占位文案、主表格 / 卡片容器 | |
| 关键交互态 | 用例中的下拉展开、弹窗 / 抽屉、空态或错误态 | |
| 窄屏 / 移动端态 | 真实窄视口下的布局与控件 | |

- **视觉核对**：主协调人与验收官各自打开真图，逐项回填左侧菜单高亮、顶部多标签栏、白卡容器、控件宽度及占位文案无截断、标题与工具栏间距对齐、空态 / 错误态文案的核对结果。主协调人将脱敏真图直接呈现给用户。单测或 CSS 正则不能代替此项。
- **AI 口语盲测**（AI 对话必填）：填写用户入口、运行态工具调用与结果的脱敏取证位置。通过真系统实测至少 3 句真实不规范大白话，合计覆盖不先拨开关、缺字段、跨单据和错别字。在证据中逐句记录用例 ID、口语原句、回复、调用及结果和证据路径。仅测工整句、无成功写入却承诺「已记下」等持久化结果、程序直接甩必填硬报错条，均判 `FAIL`。
- **错误透出**（适用时必填）：填写 503 功能未开启、403 无权限或缺公司归属等状态的触发方式及用例 ID。取证比对后端状态与根因、前端可见文案和可执行的处理方式（若有）。只显示模糊通用报错时判 `FAIL`。
