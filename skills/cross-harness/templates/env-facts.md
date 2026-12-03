# 项目环境事实清单（Verified Runtime Truth）

> 维护契约（必读）：
> 1. **严禁写入明文凭据**：不得记录任何明文密码、API Token、Cookie、私钥或生产 PII；测试账号与密钥统一使用脱敏别名或占位符。
> 2. **过期标记 `stale` 不直接删除**：当某条事实失效、版本升级或路径调整时，将对应条目的 `状态` 改为 `stale`（或补充新条目并注明替代关系），保留历史排障脉络，**不直接删除旧条目**。
> 3. **只读安全校验**：`verify_cmd` 必须为白名单内无副作用的单行只读命令（如版本探针 `python3 --version` / `java -version`、只读 git 探针、`test -f|-d <仓内相对路径>`），严禁包含 `;`、`|`、`&`、`$(...)`、重定向或写入/删除命令，推荐用单对反引号 `` `...` `` 包裹。

---

## 一、工具链与命令（Toolchain & Commands）

| 类别 | 工具 / 版本 | 实测命令 | 备注与约束 |
|---|---|---|---|
| 运行时 / 编译器 | `<例如 Python 3.11 / JDK 17 / Node 20>` | `<例如 python3 --version>` | `<环境路径或版本要求>` |
| 构建 / 编译 | `<例如 Maven / pnpm / cargo>` | `<例如 mvn -q test-compile>` | `<必传参数或前置条件>` |
| 单元测试 | `<例如 pytest / JUnit / vitest>` | `<例如 pytest -q>` | `<隔离库/mock 说明>` |
| 集成 / E2E | `<例如 Playwright>` | `<例如 npx playwright test>` | `<前置服务或端口要求>` |
| 代码检查 | `<例如 ruff / eslint>` | `<例如 ruff check .>` | `<作用域限制>` |

---

## 二、运行态与依赖（Runtime & Dependencies）

| 组件 | 本地端口 / 地址 | 启动与连接方式 | 脱敏测试账号别名（禁止明文密码） |
|---|---|---|---|
| Web / API 服务 | `<例如 http://127.0.0.1:8080>` | `<启动命令或健康检查端点>` | `<例如 test-admin（凭据见本地 .env.local）>` |
| 数据库 / 缓存 | `<例如 MySQL 8.0 :3306 / Redis :6379>` | `<连接配置键名或本地容器名>` | `<仅记录库名与测试专用账号别名>` |
| 外部依赖 / Mock | `<例如本地 mock server>` | `<触发开关或环境变量名>` | `<无外网直连约束说明>` |

---

## 三、仓库结构与敏感雷区（Repository Layout & Pitfalls）

### 核心目录职责

| 路径 | 职责说明 | 变更注意事项 |
|---|---|---|
| `<例如 src/core/>` | `<核心领域逻辑>` | `<契约或并发约束>` |
| `<例如 migrations/>` | `<数据库 DDL 变更>` | `<需同步 G5 联合冒烟>` |

### 敏感面与已踩坑摘要

- **敏感面路径**：`<例如 鉴权 / 支付 / 状态机 / 迁移目录>`
- **已知雷区**：`<记录已实测踩坑的隐性前提、编码差异、缓存/热重载陷阱>`

---

## 四、事实核验台账（Verified Facts Ledger）

> 新验证的环境事实按以下条目格式追加；可使用 `skills/cross-harness/scripts/check-env-facts.sh` 做静态过期检查，或在显式授权后加 `--run-checks` 执行只读核验。

### EF-001 <一句话事实标题，例如 Python 3 运行时可用>
- 关键词：python, toolchain
- 状态：active
- 验证日期：YYYY-MM-DD
- 来源任务：<TASK_ID>
- verify_cmd：`python3 --version`
- expected：`Python 3.`
- 事实结论：<经实测验证的结论与规避约束>
