# {{TASK_ID}} {{TASK_TITLE}} 验收运行手册

本手册是验证 worker 的输入之一。只提供运行环境与数据准备事实，不描述设计方案或实现代码。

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
