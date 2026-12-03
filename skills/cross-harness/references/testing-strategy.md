# 跨技术栈测试策略

在选择 RED 证据、定向验证或回归覆盖方案时查阅本文件。核心原则：**测试底座必须在缺陷真实发生的交互面或运行层执行该行为。**

## 核心规则

1. **页面级行为默认使用 Playwright。** 渲染、点击、显隐、表单校验、选择联动、路由跳转、跨页流转与请求接线均须在真浏览器中用 Playwright 验证。这是 Thymeleaf、Vue、React 及原生 Web 前端的通用行为基线。
2. **组件测试与 DOM 测试仅为可选补充。** Vitest/Jest + Testing Library 与 jsdom 可提供快速细粒度反馈，但**严禁替代页面级 RED**。
3. **可执行行为测试先行。** RED 测试必须真正执行受影响行为，并因本次要修复的业务原因失败。仅因命令不存在、导入报错、选择器缺失或 fixture 未接通导致的失败不能证明缺陷存在。
4. **交互类缺陷禁止使用源码字符串断言。** 涉及点击、显隐、状态流转、校验、选择、渲染、路由或请求接线时，`contains` / 文本搜索断言不能作为 RED 证据；只有在行为级证据确认缺陷后，才可用于辅助证明某接线点存在。
5. **缺少测试底座不是豁免理由。** 若当前仓库尚无可执行该缺陷的测试底座，必须先补齐对应技术栈的最小稳定底座再复现缺陷，不得用字符串断言敷衍替代。
6. **证据必须可复现。** 完整记录 Playwright 脚本路径、精确执行命令、运行输出或截图/trace 路径、失败断言、观测到的业务级偏差，以及修复后转 GREEN 的命令与输出。

## 技术栈底座对照表

| 技术栈 / 缺陷发生面 | 默认或可选测试底座 | 典型适用场景 |
|---|---|---|
| Web 页面 / 交互（Thymeleaf、Vue、React、原生） | **Playwright（默认，跨栈通用）** | 渲染、点击、显隐、校验、选择、路由、跨页流转与请求接线 |
| 纯组件库单元测试 | Vitest 或 Jest + Testing Library（可选） | 不涉及页面级行为的孤立组件状态与事件派发 |
| DOM / 插件内部细节 | jsdom（可选；非通用——仅在页面级 Playwright 覆盖后再作为细粒度补充） | 插件初始化、DOM 变更、事件绑定与组件内部状态 |
| JVM / Spring | JUnit + Mock（Mockito） | Service/Controller 逻辑、校验、事务、映射与异常路径 |
| Python / FastAPI | pytest（+ Fake LLM / TestClient） | Service/Graph/Router 逻辑、Schema 校验、重试与失败路径 |
| Node / TypeScript 后端 | Vitest 或 Jest | API 处理器、领域逻辑、序列化与异常路径 |
| HTTP / API 契约 | Mock Server 或基于反射的契约交叉校验 | 请求/响应契约、状态码、载荷结构与前端 URL ↔ 后端映射 |

上表按缺陷发生面给出默认底座。不得因为仓库里已经装了低一层级的测试框架，就把页面级任务降级到 jsdom。

**jsdom 已知局限**：无真实布局与尺寸、无真实事件时序、无网络栈——页面上出现过的塌陷/时序/远程搜索类缺陷它都测不出来（2026-10-22 行 18 grid 塌陷、行 14 远程搜索连环三轮为实证）。

## 各类场景的 RED 形式

- **页面行为**：用 Playwright 在真实浏览器中走通用户操作路径，断言可见输出、显隐变化、路由跳转与可观测的网络请求结果。
- **纯组件库单元**：带上必需 Provider 渲染真实组件，通过 Testing Library 触发交互并断言可见状态与派发事件（可选，不能替代页面级 RED）。
- **DOM / 插件内部细节**：仅在页面级 Playwright 覆盖后，于 jsdom 中初始化真实插件包并断言 DOM/状态结果，而非源码字符串。
- **JVM / Spring 行为**：直接执行 Service 或 Controller，断言业务结果、抛出异常、持久化状态或对外契约。
- **API 契约**：调用 Mock Server 或交叉校验真实路由注册表，断言契约值与实际可达行为。

服务端渲染模板与前后端 URL 不匹配问题遵循同一规则：走真实渲染路径或真实路由注册表校验，禁止原始 `contains` 检查。

## Playwright 证据必备项

每条页面级 RED/GREEN 记录必须包含：

1. Playwright 脚本路径。
2. 精确运行环境与执行命令（例如 `npx playwright test tests/e2e/order.spec.ts`）。
3. 运行输出，以及截图或 trace 文件路径引用。
4. 失败时给出“预期行为 vs 实测行为”的业务级差异，而不仅仅是堆栈信息。

当该记录同时作为验收证据时，写入 `outputs/<task>/evidence/evidence.json`（含 `runner`、`script`、`command`、`exit_code` 与 `artifacts[]`），并确保每个产物路径真实存在；详见 `references/acceptance-flow.md`。

## 反模式清单（禁止）

- 仅用 `content.includes("expected text")` 作为交互或模板正常工作的唯一证明。
- RED 测试失败的原因只是测试底座、选择器或 fixture 从未接通。
- 把缺陷真实发生的集成边界直接 mock 掉。
- 用 jsdom 或组件单测冒充页面级 RED，或作为页面行为正常的证明。
- 仅凭静态 diff、无 Playwright 断言的孤立截图、或源码全文搜索就宣称 RED 完成。
