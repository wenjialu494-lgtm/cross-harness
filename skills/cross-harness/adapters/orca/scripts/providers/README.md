# cross-harness-orca Worker Provider 插件机制

`create-workers.sh` 本身不耦合任何具体 agent CLI。每个 worker 都运行在一个 **provider** 之上——即一个负责启动特定 agent CLI 的轻量 bash 插件。哪个角色用哪个 provider 完全由配置决定，无需修改 skill 即可把任意角色切换到任意 provider。

内置 provider：`codex`（OpenAI 家族）、`claude`（Anthropic 家族）、`antigravity`（Google 家族）。
运行 `scripts/create-workers.sh --list-providers` 可查看当前所有可发现的 provider。

## 按角色选择 Provider

解析优先级（首个命中即生效）：

1. 命令行传入 `--provider <role>=<name>`（可重复传入多个）
2. `CROSS_HARNESS_PROVIDER_<ROLE>_<PROFILE>`（例如 `CROSS_HARNESS_PROVIDER_REVIEWER_RECORDS=claude`）
3. `CROSS_HARNESS_PROVIDER_<ROLE>`（例如 `CROSS_HARNESS_PROVIDER_IMPLEMENTER=antigravity`）
4. 内置默认映射：`spec`/`requirements`/`designer`/`diagnosis`/`reviewer`/`validator` → `claude`；`design-reviewer`/`implementer` → `codex`

支持的角色名：`spec`、`requirements`、`designer`、`design-reviewer`、`diagnosis`、`implementer`、`reviewer`、`validator`（配置键中写为 `DESIGN_REVIEWER`、`VALIDATOR`）。这些键与模型键共存于同一套分层配置文件中（`$CROSS_HARNESS_CONFIG` > `./.cross-harness.env` > `~/.cross-harness/config.env` > 环境变量）。

所有 provider 的模型、降级、升档与思考强度都按 provider 与 profile 分键配置：
`CROSS_HARNESS_<PROVIDER>_MODEL_<PROFILE>`、`..._FALLBACK_MODEL_...`、`..._ESCALATION_MODEL_...`、`..._EFFORT_...`、`..._ESCALATION_EFFORT_...`。某个角色选中了某 provider 但缺少对应模型键时，会在创建终端前直接报错并提示需要补齐的精确键名。

每个 worker 启动时打印的 `RESOLUTION` 行需记录到 `06-过程记录.md`：

```text
RESOLUTION role=antigravity:implementer model=gemini-4-hydrogen-high effort=high source=config:... effort-source=default provider-source=config:... family=google
```

## 跨族互审守卫

`cross-harness` 要求独立跨模型家族互审。因此当以下评审配对的两侧解析为同一模型族时，`create-workers.sh` 会直接拒绝启动：

| 作者角色 | 评审角色 |
|---|---|
| `implementer` | `reviewer` |
| `spec` / `requirements` / `designer` | `design-reviewer` |

单独启动一侧时，脚本用另一侧的配置预检，主控仍要核对实际执行者和证据。`group/*` 路由 ID 的家族为 `unknown`。启动评审时，已解析的任一侧家族未知会阻断。作者仍可单独启动。`records` profile 保留档案记录用途。

用户明确授权同族例外时方可提供原因，例外单记：

```bash
create-workers.sh ... --allow-same-family --same-family-reason "无 Codex 额度，评审改走同族"
```

此时会打印 `SAME-FAMILY implementer=claude reviewer=claude family=anthropic reason=...`，该回执只记录例外。Provider 通过 `provider_<name>_family [model]` 映射具体模型（例如 `antigravity` 把 `claude-*` 判为 `anthropic`）。直接模型仅在有可信映射时才可用 `CROSS_HARNESS_FAMILY_<PROVIDER>` 覆盖。对组路由须核对实际底模与执行证据。

## 编写自定义 Provider 插件

将 `<name>.sh`（命名匹配 `[a-z][a-z0-9]*`）放入 `scripts/providers/` 或 `${CROSS_HARNESS_PROVIDER_DIR:-~/.cross-harness/providers}/`。`create-workers.sh` 会 `source` 该文件并调用名为 `provider_<name>_<hook>` 的函数；文件被 `source` 时不应有顶层执行副作用。

必需钩子（Required hooks）：

| Hook | 契约 |
|---|---|
| `display` | 终端标题展示名（显示为 `<Display> - <Role> Worker`）。 |
| `family [model]` | 输出供跨族守卫使用的模型族标识。 |
| `build_command <role> <model> <effort> <guard_id> <override_cmd>` | 输出启动 worker 的完整 shell 命令。必须向 worker 环境注入 `ORCA_CROSS_HARNESS_WORKER=1`、`ORCA_WORKER_GUARD_ID=<guard_id>` 与 `ORCA_WORKER_PROVIDER=<name>`（使用 `inject_worker_env` / `shell_quote`）。`override_cmd` 来自用户的 `--<name>-command`；非空时替换默认启动命令，但上述环境变量仍必须注入。 |

可选钩子（缺省时使用中性默认行为）：

| Hook | 默认行为 | 契约 |
|---|---|---|
| `default_effort <profile>` | `high` | 未配置 `CROSS_HARNESS_<P>_EFFORT_<PROFILE>` 时的默认 effort。 |
| `valid_effort <effort>` | `low\|medium\|high\|xhigh\|max` | 返回非零表示拒绝该 effort 取值。 |
| `model_recognized <model>` | 警告后继续 | 模型预检；调用 `model_not_recognized "$model"` 中止启动，调用 `preflight_unavailable` 输出警告。`--dry-run` / `--skip-preflight` 会跳过。 |
| `pretrust <dir>` | 空操作 | 提前接受 agent 的“信任此目录”提示。 |
| `prepare_guard <role> <guard_id> <override_cmd>` | 空操作 | 启动前写出单 worker 守卫文件（hooks、settings、policy）。 |
| `post_start <handle> <tmp_dir> <timeout_ms> <wait_json>` | 空操作 | 终端拉起后清理启动交互界面。 |
| `result_extras <role>` | `{}` | 合并到最终结果中该 worker 记录的额外 JSON 对象。 |

钩子内可直接使用的辅助函数与全局变量：`shell_quote`、`inject_worker_env`、`run_preflight_command`、`preflight_unavailable`、`model_not_recognized`，以及全局变量 `SCRIPT_DIR`、`guard_dir`、`worker_stop_hook`、`cwd`、`scope_file`、`worktree_path`。

**守卫是无人值守运行的安全底线。** 无论目标 agent CLI 提供何种机制（hooks、settings、沙箱参数），provider 都应为 worker 提供与内置插件等价的三条安全保证：发送 `worker_done`/`question`/`escalation` 前不能静默停止（由 `worker-stop-hook.sh` 承载催促→升级状态机）、不能越过声明范围写文件、不能执行 `git fetch/pull/merge/rebase/push/checkout`。

最小插件示例：

```bash
provider_acme_display() { printf 'Acme'; }
provider_acme_family() { printf 'acme'; }
provider_acme_build_command() {
  local role="$1" model="$2" effort="$3" guard_id="$4" override_cmd="$5"
  inject_worker_env "${override_cmd:-acme --model $(shell_quote "$model")}" \
    "ORCA_CROSS_HARNESS_WORKER=1" "ORCA_WORKER_GUARD_ID=$(shell_quote "$guard_id")" "ORCA_WORKER_PROVIDER=acme"
}
```

随后配置 `CROSS_HARNESS_ACME_MODEL_STANDARD=...` 与 `CROSS_HARNESS_PROVIDER_IMPLEMENTER=acme` 即可生效。

## Antigravity（`agy`）Provider 说明

- **守卫安装**：`agy` 不支持通过 `--settings` 加载临时 hooks，因此 `prepare_guard` 会在 `~/.gemini/config/hooks.json`（可用 `CROSS_HARNESS_AGY_HOOKS_FILE` 覆盖路径）中安装一个全局命名 hook `cross-harness-orca-worker`。写入过程原子、幂等、完整保留其他已有 hook，且遇到无法解析的配置文件会拒绝修改。两个 handler 均在 `ORCA_CROSS_HARNESS_WORKER=1` 未设置时直接空操作放行，对普通人工 `agy` 会话零影响。
- **停止守卫（`agy-stop-hook.sh`）**：将 `agy` 的 `Stop` 事件适配到 `worker-stop-hook.sh`（与 Codex / Claude 共用同一套催促→升级状态机），并从 `transcriptPath` 读取末条助手消息。
- **工具守卫（`agy-pre-tool-guard.sh`）**：按 `ORCA_AGY_POLICY_FILE` 执行单 worker 策略。按 shell 命令段逐段校验 allowlist；始终拒绝 `git push/fetch/pull/merge/rebase/checkout`（含 `git -C` 形式）；始终拒绝广撒网暂存/提交（`git add -A/. /-u/--all`、`git commit -a/--all`），并对显式 `git add` 路径校验 `ORCA_SCOPE_FILE`；启用 `--no-commit`（`ORCA_WORKER_NO_COMMIT=1`）时禁用 `git add`/`git commit`，便于同 worktree 并发写由 Supervisor 串行提交；禁止命令替换；只读角色（如 `diagnosis`）禁止写操作；禁用联网与子 agent 工具；并通过与 Claude provider 相同的 `scope-guard.sh` 强制校验 `--scope-file`。未在 allowlist 中的命令直接拒绝（fail-closed），绝不卡在审批弹窗。
- **模型与 Effort**：`agy models` 的模型 ID 通常已内置 effort 后缀（如 `gemini-4-hydrogen-high`）。仅当模型 ID 不带该后缀时才传入 `--effort`；若配置的 effort 与后缀不一致，会打印警告提示。
- **账号条款与并发边界**：仅使用本机官方登录、未经修改的 `agy`。Google 的 Antigravity Additional Terms 明确允许由外部编排 harness 调用未修改的 Antigravity 作为工具或子 Agent，并通过官方支持的 hooks/扩展进行配置；同时持续禁止在官方运行时之外抽取 OAuth 凭据、将其改造成裸模型代理，或在多用户间共享/池化/转售个人权益。按 `references/worker-ops.md` 的并发纪律支持单账号适度并发（例如 2–3 个 worker，各自配独立 `ORCA_WORKER_GUARD_ID`、policy/settings 文件与互不相交的 `--scope-file`），注意控制并发规模以符合单号共享速率与额度上限。
