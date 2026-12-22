# Worker 模型配置规范

本文件是 `cross-harness-orca` worker 模型配置的唯一事实源。

## 宿主边界

主会话模型由宿主环境自行选择，不属于 worker 配置键。`create-workers.sh`、`.cross-harness.env` 与 `CROSS_HARNESS_*` 仅用于配置子 worker 角色。

## 评审强度契约

`tiering-guide.md` 决定两阶段深度。档案使用可移植的 `review_strength: self | standard | strong`，具体启动参数由 `create-workers.sh` 解析。

- `self`：用于可豁免的纯非行为文档或注释，由主控核对。
- `standard`：包含 LIGHT 和常规 STANDARD 的行为变更。方案评审使用 `--profile requirements --roles design-reviewer`，实现评审使用 `--profile standard --roles reviewer`（按角色 provider 解析模型与 effort）。任务书的范围与定级决定是轻量还是定向核对。
- `strong`：
  - 跨族设计 / Fix-Plan 评审使用 `--profile requirements --roles design-reviewer`。
  - 代码评审与强验收使用 `--profile critical --roles reviewer`（解析 reviewer 角色 provider 的 `CROSS_HARNESS_<PROVIDER>_MODEL_CRITICAL` 与 `CROSS_HARNESS_<PROVIDER>_EFFORT_CRITICAL`；仅当 `FULL` 配置与 `CRITICAL` 等强且非出账/回调/不可逆迁移时，`FULL` 基线也可用 `--profile full --roles reviewer`）。
  - **`critical` profile 表示评审强度（`strong`），与 `workflow_tier` 无关**；不要用 `--profile full` 代替强评审，避免与 `workflow_tier: FULL` 字面混淆。
- **强弱区分校验（防静默退化）**：reviewer provider 的 `CROSS_HARNESS_<PROVIDER>_MODEL_CRITICAL`（或 `EFFORT_CRITICAL`）应当**严格强于** `_STANDARD` 对应配置。若两者解析为相同模型且 `EFFORT_CRITICAL` 未高于 `EFFORT_STANDARD`，Supervisor 必须发出 `WARN` 提示“强评审未与常规评审拉开档差”，禁止静默当作强评审生效；确需同配置运行须经用户确认并按 `--allow-downgrade --downgrade-reason <reason>` 落档。
- **持久化记录**：常规任务在单份 `task_record.md` 记录 `review_strength`、`complexity`/`impact` 与派发、实际模型证据。沿用结构化档案时记录到对应阶段证据。

## 配置模式与解析优先级

支持两种配置模式（未启用 `~/.cross-harness/active-profile` 时保持传统逐键叠加模式不变）：

### 1. 独立组合模式（`~/.cross-harness/active-profile`）

当用户级指针文件 `~/.cross-harness/active-profile` 存在时启用：

- **单一配置源**：`~/.cross-harness/active-profile` 仅存放单行安全组合名（匹配 `^[A-Za-z0-9][A-Za-z0-9._-]*$` 且不含 `..` 或路径分隔符，例如 `agy-main`），运行时仅读取 `~/.cross-harness/profiles/<名字>.env` 作为唯一角色/模型配置（含模型、替补、升档、`effort`、角色→provider 映射、模型族覆盖）。
- **严格隔离**：激活模式下**不叠加** `~/.cross-harness/config.env`、当前仓库 `./.cross-harness.env` 或环境变量中的角色/模型/`effort`/族配置，同一进程重复载入切换组合时也会先清空上一轮配置键，防止切换残留。
- **临时完整文件覆盖**：显式设置 `CROSS_HARNESS_CONFIG=/path/to/file.env` 时，临时改用该完整文件作为唯一配置源，**不会修改** `~/.cross-harness/active-profile` 指针，同样不叠加其他层级。
- **CLI 显式选择优先**：`--provider <role>=<name>`、`--<provider>-model`、`--<provider>-effort` 等命令行参数仍具有最高优先级，可覆盖当前激活文件中的对应项。
- **禁止隐式默认（Fail-Closed）**：激活模式下不再回退到内置默认角色映射（`codex`/`claude`）或内置默认 `effort`。当前调用所用角色（含 `validate-stage.sh` 校验的设计作者与设计评审角色）、模型、或 `effort` 缺失时直接报错阻断；`requirements`/`designer` 未单独声明时仍合法复用 `spec`；同一文件内具体档位键（如 `CROSS_HARNESS_PROVIDER_<ROLE>_<PROFILE>`）覆盖通用键（`CROSS_HARNESS_PROVIDER_<ROLE>`）。
- **指针校验与同源审计**：`active-profile` 禁止空名、多行、路径穿越、缺失目标文件或坏链接；`RESOLUTION` 来源审计（`config:<path>` / `CLI`）与 `validate-stage.sh` 均只认当前激活文件；跨族互审约束保持不变。

### 2. 传统逐键叠加模式（未启用 `active-profile`）

当 `~/.cross-harness/active-profile` 不存在时，每个配置键独立解析，优先级从高到低依次为：

1. CLI 传入的 worker 模型参数
2. `$CROSS_HARNESS_CONFIG` 指定文件
3. 当前仓库 `./.cross-harness.env`
4. 用户级 `~/.cross-harness/config.env`
5. 当前环境已存在的 `CROSS_HARNESS_*` 环境变量
6. 若必需模型仍未解析，则直接失败阻断

配置文件按“逐键叠加”方式生效：仓库级文件若只定义了一个键，其余键仍自动沿用用户级文件与环境变量，不会整份覆盖丢弃。

## 允许的配置键

配置文件仅接受以下键名：

```text
CROSS_HARNESS_<PROVIDER>_MODEL_<PROFILE>
CROSS_HARNESS_<PROVIDER>_FALLBACK_MODEL_<PROFILE>
CROSS_HARNESS_<PROVIDER>_ESCALATION_MODEL_<PROFILE>
CROSS_HARNESS_<PROVIDER>_EFFORT_<PROFILE>
CROSS_HARNESS_<PROVIDER>_ESCALATION_EFFORT_<PROFILE>
CROSS_HARNESS_PROVIDER_<ROLE>[_<PROFILE>]        # 哪个 provider 来跑哪个角色
CROSS_HARNESS_FAMILY_<PROVIDER>                  # 覆盖 provider 声明的模型族（跨族互审用）
```

`<PROVIDER>` 是任意已注册 provider（内置 `CODEX` / `CLAUDE` / `ANTIGRAVITY`，或 `~/.cross-harness/providers/<name>.sh` 自定义插件）；`<ROLE>` 是 `SPEC`、`REQUIREMENTS`、`DESIGNER`、`DESIGN_REVIEWER`、`DIAGNOSIS`、`IMPLEMENTER`、`REVIEWER`、`VALIDATOR`。角色→provider 的解析顺序、跨族互审校验与插件契约见 `adapters/orca/scripts/providers/README.md`。默认映射：spec/requirements/designer/diagnosis/reviewer/validator=`claude`，design-reviewer/implementer=`codex`。

`PROFILE` 取值限定为 `REQUIREMENTS`、`DIAGNOSIS`、`STANDARD`、`FULL`、`CRITICAL` 或 `RECORDS`。遇到未知键名直接 fail-closed 报错。

每次派发都必须记录输出的 `RESOLUTION` 行。每个键的来源精确标注为 `CLI`、`config:<path>` 或 `env`；降级来源加前缀 `fallback:`，升档来源加前缀 `escalation:`。

## 预检、降级与升档

预检为可选步骤，超时由 `CROSS_HARNESS_PREFLIGHT_TIMEOUT` 约束。`--dry-run` 自动跳过预检；真实启动时可用 `--skip-preflight` 显式跳过。若预检命令本身不可用，仅输出警告并放行；但若可识别的模型列表中明确不包含当前配置的模型，则在创建终端前直接报错中止。

**magpie 路由组模式（2026-11-13）**：`group/<name>` 支持组内自动 failover。默认 `effort=agent` 透传启动参数的思考强度（组内无 `:<effort>` 固定值且 `levels` 暴露对应档位时）。`RESOLUTION` 记录组 ID。主控可用能对应到执行回执的 `magpie usage --csv` 或可信路由记录核实实际底模及 effort。

**两阶段家族核验**：分别对比实际方案作者与方案评审、实际实现者与实现评审。主控写方案时也声明自己的模型家族与依据。角色名、provider、会话 ID 和组名只描述路由，不能证明异族。预检和 dry-run 核对计划，交付用实际回执与可核对的模型家族映射。Orca 的 `create-workers.sh` 将 `group/*` 判为未知，启动评审时遇到已解析的未知家族会阻断。单文件与非 Orca 路径需要主控人工核验。

家族不明或相同时选用可核验的异族。额度受限或需变更已确认配置时先获用户授权。找不到合格评审者则留在对应阶段，严禁主控代签。用户显式授权的同族例外单记，不能记作跨族 PASS。

**显式降级**：仅允许通过 `--allow-downgrade --downgrade-reason <reason>` 触发（用于 magpie 组外的裸模型降级），须记录降级角色、轮次与原因。所有 provider 的降级运行均必须保持 `effort=high`。

**显式升档**：仅允许通过 `--escalate --escalation-reason <reason>` 触发（用于连续失败后的单次升档兜底），且与降级参数互斥。目标角色至少需配置 `ESCALATION_MODEL` 或 `ESCALATION_EFFORT` 之一（例如保持原模型、将 `effort` 从 `high` 提升到 `xhigh`）。输出的 `ESCALATION` 行必须记入 `06-过程记录.md`。每个阶段在升级人工介入前最多允许 1 次升档尝试。

严禁在模型配置文件中存放任何账号、凭据、Cookie、Token 或其他敏感密钥。
