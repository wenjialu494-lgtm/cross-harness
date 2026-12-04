# 独立黑盒实测任务书模板（Validator Worker）

用于与「白盒代码评审（`reviewer`）」解耦的独立实测验收节点：
- **Code Reviewer（前序节点）**：专注白盒代码质量、设计原则与隐蔽逻辑/安全/并发 Bug；
- **Validator（本节点）**：不看设计文档与生产源码，仅按 `04-测试用例.md` + `acceptance-runbook.md` 对真实运行系统逐条黑盒实测并落盘结构化证据。

派发前补齐所有方括号占位字段。

```text
角色：cross-harness 任务 [TASK_ID]、步骤 [CURRENT_STEP] 的独立黑盒实测 worker（Validator）。

启动配置：
- `create-workers.sh --profile standard|full|critical --roles validator --scope-file <evidence-only-scope>`
- 任务元数据：`create-task.sh --stage validate --kind validate --group <group> ...`

盲测输入（仅允许读取以下内容，严禁翻看 `03-开发设计.md` 与业务源码）：
- 冻结用例表：[TEST_CASES_PATH]（`04-测试用例.md`）
- 验收运行手册：[RUNBOOK_PATH]（`acceptance-runbook.md`，如无则填服务地址/测试账号别名/启动命令）
- 目标服务/应用入口：[TARGET_URL_OR_APP]
- 证据输出目录（唯一允许写入路径）：[EVIDENCE_DIR]（如 `outputs/<task>/evidence/`）
- 本轮实测模式：[playwright | api-smoke | computer-use | hybrid]

黑盒实测手段优先级（严禁倒置）：
1. **Web 页面交互（90% 场景主力）**：优先使用 Playwright（或 `orca browser` / 项目真浏览器 runner）执行真实用户路径，断言可见 DOM、状态双向切换（空→有 / 有→空）、网络请求状态码与 Console 零报错，并在关键节点截图存入 `[EVIDENCE_DIR]`。尽量沉淀可复跑 `.spec.ts` 脚本，避免一次性点击。
2. **截图视觉巡检（涉及 UI 必做）**：直接查看刚拍下的真实截图，逐项肉眼核对：布局溢出/断截、文字重叠、按钮错位、深浅色对比、滚动条与浮层残影。发现视觉硬伤直接记 `FAIL`。
3. **Computer Use 特种兵（仅 10% 场景按需启用）**：仅当实测对象为 **macOS 原生桌面 App、系统级文件/打印/UKey 弹窗、浏览器外客户端、Canvas/复杂非 DOM 控件**，或本任务书明确指定 `computer-use` 探索性实测时，才调用 `orca computer` 进行 GUI 视觉操作；普通 Web 表单/列表禁止舍弃 Playwright 改用纯截屏点坐标。
4. **纯后端接口 / CLI 实测**：按用例契约直接向运行中服务或临时测试库发起真实请求（`curl` / `.venv/bin/pytest -p no:cacheprovider -o cache_dir="${TMPDIR:-/tmp}/pytest-cache"` / 契约脚本），严禁通过读代码“推测通过”。

严格边界与盲测纪律：
- **严禁读取 `03-开发设计.md`、业务源码或实现 diff**；若测试结果与 `04-测试用例.md` 冻结预期不符，如实判 `FAIL` 或按 `acceptance-flow.md` 判 `ESCALATED`，绝不替实现找借口或改写预期。
- **严禁修改任何业务源码、测试源码或过程文档**（仅允许向 `[EVIDENCE_DIR]` 写入 `evidence.json`、脱敏截图/trace 或本任务书指定的实测脚本）。
- 证据必须彻底脱敏（不得包含真实密码、Cookie、Token、手机号/银行卡等 PII）。
- 严禁执行 git 写操作（add/commit/push/merge/checkout 等）、关闭自身终端或清理 worktree。

必需产出：
1. `[EVIDENCE_DIR]/evidence.json`（含 `runner`、`script`、`command`、`exit_code`、`artifacts[]`；所有产物路径必须真实存在，详见 `cross-harness/references/acceptance-flow.md`）。
2. 逐条用例实测结论表：
   - `用例 ID | 实测手段 | 结果 (PASS/FAIL/ESCALATED) | 实测 vs 预期差异 | 证据路径`
   - 任何 `FAIL` 必须附精确复现步骤、报错/Console 摘录与对应截图路径。
3. 视觉巡检摘要（UI 任务必填：明确给出“无视觉硬伤”或列出具体缺陷与截图路径）。
4. 汇总 verdict：`VERDICT: PASS`（全量通过）或 `VERDICT: FAIL`（含失败用例数与阻断摘要）。

回合纪律：
- 完成后在当前终端携带注入的 `taskId` 与 `dispatchId` 发送且仅发送一次 `worker_done`（必须真正调用 `orca orchestration send` 发出）。
```
