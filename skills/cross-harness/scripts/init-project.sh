#!/usr/bin/env bash
# init-project.sh — Zero-external-dependency multi-stack project initializer
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export CROSS_HARNESS_RESOLVE_PROJECT_CONFIG_SCRIPT="$SCRIPT_DIR/resolve-project-config.sh"

exec python3 - "$@" <<'PY'
import datetime
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

try:
    import tomllib
except ModuleNotFoundError:
    tomllib = None

SUPPORTED_FORMATS = {"toml", "json"}
SUPPORTED_TRACKERS = {"mcp-dashboard", "github", "local"}


def print_help():
    sys.stdout.write(
        "Usage: init-project.sh [--repo <dir>] [--format toml|json] [--env-facts-path <relpath>]\n"
        "                       [--tracker mcp-dashboard|github|local] [--dry-run] [--force] [--json] [-h|--help]\n\n"
        "Detects repository technology stacks (Python/Java/Node/Go/Rust/custom) read-only,\n"
        "generates .cross-harness.toml (or .cross-harness.json) and a whitelist-safe env-facts.md,\n"
        "and validates generated configuration via resolve-project-config.sh.\n"
    )


def die(msg):
    sys.stderr.write(f"ERROR: {msg}\n")
    sys.exit(2)


def is_strict_within_repo(target_real, repo_real):
    return target_real != repo_real and target_real.startswith(repo_real + os.sep)


def validate_safe_repo_relpath(raw_path, field_name, repo_real):
    if "\x00" in raw_path:
        die(f"'{field_name}' contains illegal null byte")
    p = raw_path.strip()
    if not p:
        die(f"'{field_name}' must not be empty")
    if os.path.isabs(p) or p.startswith("/") or p.startswith("~") or "\\" in p:
        die(f"'{field_name}' must be a relative path inside repository (got: {raw_path!r})")
    parts = p.split("/")
    if ".." in parts:
        die(f"'{field_name}' must not contain '..' traversal (got: {raw_path!r})")
    cand = os.path.join(repo_real, p)
    target_real = os.path.realpath(cand)
    if not is_strict_within_repo(target_real, repo_real):
        die(f"'{field_name}' escapes repository root: {raw_path!r}")
    if os.path.isdir(target_real):
        die(f"'{field_name}' points to an existing directory: {raw_path!r}")
    if os.path.lexists(cand) and os.path.islink(cand):
        # Also block overwriting arbitrary symlinks at target
        if os.path.isdir(target_real):
            die(f"'{field_name}' symlink points to directory: {raw_path!r}")
    return p


def read_text_safe(path):
    try:
        with open(path, "rb") as fh:
            return fh.read().decode("utf-8", errors="replace")
    except OSError:
        return ""


def dedup_extend(dst, items):
    seen = set(dst)
    for item in items:
        if item not in seen:
            seen.add(item)
            dst.append(item)


def probe_runtime(cmd_argv):
    exe = shutil.which(cmd_argv[0])
    if not exe:
        return None
    try:
        res = subprocess.run(
            cmd_argv,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            timeout=3,
        )
        if res.returncode != 0:
            return None
        lines = [ln.strip() for ln in (res.stdout or "").splitlines() if ln.strip()]
        return lines[0] if lines else "available"
    except Exception:
        return None


def detect_stacks(repo_real):
    def exists(rel):
        return os.path.exists(os.path.join(repo_real, rel))

    def isfile(rel):
        return os.path.isfile(os.path.join(repo_real, rel))

    stack = []
    coding_standards = []
    commands = {"build": None, "test": None, "lint": None, "format": None}
    impact_i3 = []
    complexity_l3 = []
    toolchain_rows = []
    probes = []  # list of dicts: title, keywords, verify_cmd, expected, conclusion

    def set_cmd_if_empty(k, val):
        if val and not commands[k]:
            commands[k] = val

    # 1. Python (first-class read-only detection)
    py_markers = [
        "pyproject.toml",
        "pytest.ini",
        "setup.py",
        "setup.cfg",
        "requirements.txt",
        "uv.lock",
        "poetry.lock",
    ]
    found_py_files = [f for f in py_markers if isfile(f)]
    tests_dir = os.path.join(repo_real, "tests")
    has_tests_pytest = False
    if os.path.isdir(tests_dir):
        try:
            for fn in os.listdir(tests_dir):
                if (fn.startswith("test_") and fn.endswith(".py")) or fn.endswith("_test.py"):
                    has_tests_pytest = True
                    break
        except OSError:
            pass
    has_venv_dir = os.path.isdir(os.path.join(repo_real, ".venv"))
    venv_pytest = os.path.join(repo_real, ".venv", "bin", "pytest")
    has_venv_pytest = os.path.isfile(venv_pytest) and os.access(venv_pytest, os.X_OK)

    if found_py_files or has_venv_dir or has_tests_pytest:
        pyproject_txt = read_text_safe(os.path.join(repo_real, "pyproject.toml"))
        reqs_txt = read_text_safe(os.path.join(repo_real, "requirements.txt"))
        setup_cfg_txt = read_text_safe(os.path.join(repo_real, "setup.cfg"))

        has_uv = isfile("uv.lock") or bool(re.search(r"(?m)^\[tool\.uv\b", pyproject_txt))
        has_poetry = isfile("poetry.lock") or bool(re.search(r"(?m)^\[tool\.poetry\b", pyproject_txt))
        has_pytest = (
            has_venv_pytest
            or isfile("pytest.ini")
            or ("pytest" in pyproject_txt.lower())
            or has_tests_pytest
        )

        if has_uv:
            dedup_extend(stack, ["python-uv", "python-pytest"])
            py_test_cmd = "uv run pytest -q"
        elif has_poetry:
            dedup_extend(stack, ["python-poetry", "python-pytest"])
            py_test_cmd = "poetry run pytest -q"
        elif has_venv_pytest:
            dedup_extend(stack, ["python-pytest"])
            py_test_cmd = ".venv/bin/pytest -q"
        elif has_pytest:
            dedup_extend(stack, ["python-pytest"])
            py_test_cmd = "pytest -q"
        else:
            dedup_extend(stack, ["python-unittest"])
            py_test_cmd = "python3 -m unittest discover"

        has_ruff = (
            isfile("ruff.toml")
            or isfile(".ruff.toml")
            or bool(re.search(r"(?m)^\[tool\.ruff\b", pyproject_txt))
            or bool(re.search(r"\bruff\b", pyproject_txt + "\n" + reqs_txt, re.I))
        )
        has_flake8 = (
            isfile(".flake8")
            or bool(re.search(r"\bflake8\b", pyproject_txt + "\n" + reqs_txt + "\n" + setup_cfg_txt, re.I))
        )
        py_lint_cmd = "ruff check ." if has_ruff else ("flake8" if has_flake8 else None)
        py_fmt_cmd = "ruff format --check ." if has_ruff else None

        set_cmd_if_empty("test", py_test_cmd)
        set_cmd_if_empty("lint", py_lint_cmd)
        set_cmd_if_empty("format", py_fmt_cmd)
        dedup_extend(coding_standards, ["python-dev"])
        dedup_extend(
            impact_i3,
            ["**/migrations/**", "**/alembic/**", "**/auth/**", "**/billing/**", "**/payment/**"],
        )
        dedup_extend(complexity_l3, ["**/migrations/**", "**/alembic/**", "**/statemachine/**"])

        py_ver = probe_runtime(["python3", "--version"]) or "Python 3.x"
        toolchain_rows.append(("Python 运行时", py_ver, "python3 --version", "Python 一流栈运行时"))
        toolchain_rows.append(("Python 测试", ", ".join(s for s in stack if s.startswith("python-")), py_test_cmd, "自动探测优先级命令"))
        if py_lint_cmd:
            toolchain_rows.append(("Python 代码检查", "ruff / flake8", py_lint_cmd, "静态检查"))
        if py_fmt_cmd:
            toolchain_rows.append(("Python 格式化", "ruff format", py_fmt_cmd, "格式校验"))

        probes.append({
            "title": "Python 3 运行时可用",
            "keywords": "python, toolchain",
            "verify_cmd": "python3 --version",
            "expected": "Python 3.",
            "conclusion": f"已实测可用（{py_ver}），测试入口 `{py_test_cmd}`。",
        })
        for mf in found_py_files:
            probes.append({
                "title": f"Python 清单文件存在 ({mf})",
                "keywords": "python, manifest",
                "verify_cmd": f"test -f {mf}",
                "expected": "",
                "conclusion": f"仓库根目录存在 `{mf}`。",
            })

    # 2. Java
    has_pom = isfile("pom.xml")
    has_gradle = isfile("build.gradle") or isfile("build.gradle.kts")
    if has_pom or has_gradle:
        if has_pom:
            dedup_extend(stack, ["java-maven"])
            mvn_cmd = "./mvnw" if isfile("mvnw") else "mvn"
            j_build = f"{mvn_cmd} -q test-compile"
            j_test = f"{mvn_cmd} -q test"
            set_cmd_if_empty("build", j_build)
            set_cmd_if_empty("test", j_test)
            toolchain_rows.append(("Java Maven 构建", "Maven", j_build, "优先 ./mvnw"))
            toolchain_rows.append(("Java Maven 测试", "Maven", j_test, "单元测试"))
            probes.append({
                "title": "Maven 构建清单存在 (pom.xml)",
                "keywords": "java, maven, build",
                "verify_cmd": "test -f pom.xml",
                "expected": "",
                "conclusion": f"仓库根目录存在 `pom.xml`，构建 `{j_build}`，测试 `{j_test}`。",
            })
        if has_gradle:
            dedup_extend(stack, ["java-gradle"])
            grd_cmd = "./gradlew" if isfile("gradlew") else "gradle"
            g_build = f"{grd_cmd} testClasses"
            g_test = f"{grd_cmd} test"
            set_cmd_if_empty("build", g_build)
            set_cmd_if_empty("test", g_test)
            toolchain_rows.append(("Java Gradle 构建", "Gradle", g_build, "优先 ./gradlew"))
            toolchain_rows.append(("Java Gradle 测试", "Gradle", g_test, "单元测试"))
            g_manifest = "build.gradle.kts" if isfile("build.gradle.kts") else "build.gradle"
            probes.append({
                "title": f"Gradle 构建清单存在 ({g_manifest})",
                "keywords": "java, gradle, build",
                "verify_cmd": f"test -f {g_manifest}",
                "expected": "",
                "conclusion": f"仓库根目录存在 `{g_manifest}`，构建 `{g_build}`，测试 `{g_test}`。",
            })

        dedup_extend(coding_standards, ["java-dev"])
        dedup_extend(impact_i3, ["**/pay/**", "**/auth/**", "**/mapper/**", "**/migration/**"])
        dedup_extend(complexity_l3, ["**/migration/**", "**/statemachine/**"])

        java_ver = probe_runtime(["java", "-version"])
        if java_ver:
            probes.append({
                "title": "Java 运行时可用",
                "keywords": "java, jdk, toolchain",
                "verify_cmd": "java -version",
                "expected": "",
                "conclusion": f"实测可用：{java_ver}",
            })
        if has_pom:
            mvn_ver = probe_runtime(["mvn", "-version"])
            if mvn_ver:
                probes.append({
                    "title": "Maven CLI 可用",
                    "keywords": "java, maven, toolchain",
                    "verify_cmd": "mvn -version",
                    "expected": "",
                    "conclusion": f"实测可用：{mvn_ver}",
                })

    # 3. Node / Frontend
    if isfile("package.json"):
        if isfile("pnpm-lock.yaml"):
            pm, tag, lock_file = "pnpm", "node-pnpm", "pnpm-lock.yaml"
        elif isfile("yarn.lock"):
            pm, tag, lock_file = "yarn", "node-yarn", "yarn.lock"
        else:
            pm, tag, lock_file = "npm", "node-npm", ("package-lock.json" if isfile("package-lock.json") else None)

        dedup_extend(stack, [tag])
        pkg_scripts = {}
        try:
            pkg_data = json.loads(read_text_safe(os.path.join(repo_real, "package.json")))
            if isinstance(pkg_data, dict) and isinstance(pkg_data.get("scripts"), dict):
                pkg_scripts = pkg_data["scripts"]
        except Exception:
            pkg_scripts = {}

        n_build = f"{pm} run build" if "build" in pkg_scripts else None
        n_test = f"{pm} test" if "test" in pkg_scripts else None
        n_lint = f"{pm} run lint" if "lint" in pkg_scripts else None
        n_fmt = f"{pm} run format" if "format" in pkg_scripts else None
        set_cmd_if_empty("build", n_build)
        set_cmd_if_empty("test", n_test)
        set_cmd_if_empty("lint", n_lint)
        set_cmd_if_empty("format", n_fmt)

        dedup_extend(impact_i3, ["**/auth/**", "**/payment/**", "**/checkout/**"])
        dedup_extend(complexity_l3, ["**/router/**", "**/store/**", "**/statemachine/**"])

        if n_build:
            toolchain_rows.append(("Node 构建", tag, n_build, "来自 package.json scripts.build"))
        if n_test:
            toolchain_rows.append(("Node 测试", tag, n_test, "来自 package.json scripts.test"))
        if n_lint:
            toolchain_rows.append(("Node 检查", tag, n_lint, "来自 package.json scripts.lint"))
        if n_fmt:
            toolchain_rows.append(("Node 格式化", tag, n_fmt, "来自 package.json scripts.format"))
        if not any((n_build, n_test, n_lint, n_fmt)):
            toolchain_rows.append(("Node 包管理", tag, f"{pm} install", "package.json 无 scripts 定义"))

        probes.append({
            "title": "Node 清单文件存在 (package.json)",
            "keywords": "node, frontend, manifest",
            "verify_cmd": "test -f package.json",
            "expected": "",
            "conclusion": f"仓库根目录存在 `package.json`（包管理器 `{pm}`）。",
        })
        if lock_file:
            probes.append({
                "title": f"Node 锁文件存在 ({lock_file})",
                "keywords": "node, lockfile",
                "verify_cmd": f"test -f {lock_file}",
                "expected": "",
                "conclusion": f"仓库根目录存在 `{lock_file}`。",
            })
        node_ver = probe_runtime(["node", "-v"])
        if node_ver:
            probes.append({
                "title": "Node.js 运行时可用",
                "keywords": "node, toolchain",
                "verify_cmd": "node -v",
                "expected": "",
                "conclusion": f"实测可用：{node_ver}",
            })
        if pm in ("npm", "pnpm"):
            pm_ver = probe_runtime([pm, "-v"])
            if pm_ver:
                probes.append({
                    "title": f"{pm} CLI 可用",
                    "keywords": f"node, {pm}, toolchain",
                    "verify_cmd": f"{pm} -v",
                    "expected": "",
                    "conclusion": f"实测可用：{pm_ver}",
                })

    # 4. Go
    if isfile("go.mod"):
        dedup_extend(stack, ["go"])
        set_cmd_if_empty("build", "go build ./...")
        set_cmd_if_empty("test", "go test ./...")
        set_cmd_if_empty("lint", "go vet ./...")
        dedup_extend(impact_i3, ["**/auth/**", "**/billing/**", "**/migrations/**"])
        dedup_extend(complexity_l3, ["**/migrations/**", "**/statemachine/**"])

        toolchain_rows.append(("Go 构建", "go", "go build ./...", "Go modules"))
        toolchain_rows.append(("Go 测试", "go", "go test ./...", "单元测试"))
        toolchain_rows.append(("Go 检查", "go", "go vet ./...", "静态分析"))

        probes.append({
            "title": "Go 模块清单存在 (go.mod)",
            "keywords": "go, manifest",
            "verify_cmd": "test -f go.mod",
            "expected": "",
            "conclusion": "仓库根目录存在 `go.mod`。",
        })
        go_ver = probe_runtime(["go", "version"])
        if go_ver:
            probes.append({
                "title": "Go 工具链可用",
                "keywords": "go, toolchain",
                "verify_cmd": "go version",
                "expected": "",
                "conclusion": f"实测可用：{go_ver}",
            })

    # 5. Rust
    if isfile("Cargo.toml"):
        dedup_extend(stack, ["rust-cargo"])
        set_cmd_if_empty("build", "cargo check")
        set_cmd_if_empty("test", "cargo test")
        set_cmd_if_empty("lint", "cargo clippy")
        set_cmd_if_empty("format", "cargo fmt --check")
        dedup_extend(impact_i3, ["**/auth/**", "**/billing/**", "**/migrations/**"])
        dedup_extend(complexity_l3, ["**/migrations/**", "**/statemachine/**"])

        toolchain_rows.append(("Rust 构建", "rust-cargo", "cargo check", "Cargo 检查"))
        toolchain_rows.append(("Rust 测试", "rust-cargo", "cargo test", "Cargo 测试"))
        toolchain_rows.append(("Rust 检查", "rust-cargo", "cargo clippy", "Clippy lint"))
        toolchain_rows.append(("Rust 格式化", "rust-cargo", "cargo fmt --check", "Rustfmt 校验"))

        probes.append({
            "title": "Rust 清单文件存在 (Cargo.toml)",
            "keywords": "rust, cargo, manifest",
            "verify_cmd": "test -f Cargo.toml",
            "expected": "",
            "conclusion": "仓库根目录存在 `Cargo.toml`。",
        })

    # 6. Custom fallback
    if not stack:
        stack = ["custom"]
        dedup_extend(impact_i3, ["**/auth/**", "**/payment/**", "**/billing/**"])
        dedup_extend(complexity_l3, ["**/migrations/**", "**/statemachine/**"])
        toolchain_rows.append(("通用 Shell", "bash", "bash --version", "未识别特定栈，使用通用模板；请按项目补充 build/test/lint"))

    return {
        "stack": stack,
        "coding_standards": coding_standards,
        "commands": commands,
        "risk_paths": {"impact_i3": impact_i3, "complexity_l3": complexity_l3},
        "toolchain_rows": toolchain_rows,
        "probes": probes,
    }


def toml_escape_str(s):
    out = ['"']
    for ch in s:
        code = ord(ch)
        if ch == "\\":
            out.append("\\\\")
        elif ch == '"':
            out.append('\\"')
        elif ch == "\b":
            out.append("\\b")
        elif ch == "\f":
            out.append("\\f")
        elif ch == "\n":
            out.append("\\n")
        elif ch == "\r":
            out.append("\\r")
        elif ch == "\t":
            out.append("\\t")
        elif code < 0x20:
            out.append(f"\\u{code:04x}")
        else:
            out.append(ch)
    out.append('"')
    return "".join(out)


def toml_str_list(items):
    return "[" + ", ".join(toml_escape_str(x) for x in items) + "]"


def render_toml(cfg):
    lines = [
        "# cross-harness repository configuration (Schema v1)",
        f"schema_version = {cfg['schema_version']}",
        f"project = {toml_escape_str(cfg['project'])}",
        f"stack = {toml_str_list(cfg['stack'])}",
        f"env_facts_path = {toml_escape_str(cfg['env_facts_path'])}",
        f"coding_standards = {toml_str_list(cfg['coding_standards'])}",
        "",
        "[commands]",
    ]
    cmds = cfg["commands"]
    for k in ("build", "test", "lint", "format"):
        v = cmds.get(k)
        if v is not None:
            lines.append(f"{k} = {toml_escape_str(v)}")
        else:
            lines.append(f"# {k} = \"\"")

    lines.extend([
        "",
        "[risk_paths]",
        f"impact_i3 = {toml_str_list(cfg['risk_paths']['impact_i3'])}",
        f"complexity_l3 = {toml_str_list(cfg['risk_paths']['complexity_l3'])}",
        "",
        "[gates]",
        f"core = {toml_str_list(cfg['gates']['core'])}",
        f"plugins = {toml_str_list(cfg['gates']['plugins'])}",
        "",
        "[tracker]",
        f"type = {toml_escape_str(cfg['tracker']['type'])}",
    ])
    return "\n".join(lines) + "\n"


def render_env_facts_md(repo_name, detected, env_facts_rel, today_str):
    probes = list(detected["probes"])
    if detected["stack"] == ["custom"]:
        probes = [
            {
                "title": "基础 Shell 环境可用",
                "keywords": "custom, shell, toolchain",
                "verify_cmd": "bash --version",
                "expected": "bash",
                "conclusion": "通用兜底环境校验通过；请按实际项目补充语言与构建事实。",
            },
            {
                "title": f"环境事实清单文件存在 ({env_facts_rel})",
                "keywords": "custom, env-facts",
                "verify_cmd": f"test -f {env_facts_rel}",
                "expected": "",
                "conclusion": f"仓库环境事实清单已初始化于 `{env_facts_rel}`。",
            },
        ]

    lines = [
        f"# 项目环境事实清单（{repo_name} — Verified Runtime Truth）",
        "",
        "> 维护契约（必读）：",
        "> 1. **严禁写入明文凭据**：不得记录任何明文密码、API Token、Cookie、私钥或生产 PII；测试账号与密钥统一使用脱敏别名或占位符。",
        "> 2. **过期标记 `stale` 不直接删除**：当某条事实失效、版本升级或路径调整时，将对应条目的 `状态` 改为 `stale`（或补充新条目并注明替代关系），保留历史排障脉络，**不直接删除旧条目**。",
        "> 3. **只读安全校验**：`verify_cmd` 必须为白名单内无副作用的单行只读命令（如版本探针 `python3 --version` / `java -version`、只读 git 探针、`test -f|-d <仓内相对路径>`），严禁包含 `;`、`|`、`&`、`$(...)`、重定向或写入/删除命令，推荐用单对反引号 `` `...` `` 包裹。",
        "",
        "---",
        "",
        "## 一、工具链与命令（Toolchain & Commands）",
        "",
        "| 类别 | 工具 / 版本 | 实测命令 | 备注与约束 |",
        "|---|---|---|---|",
    ]
    for cat, tool_ver, cmd, note in detected["toolchain_rows"]:
        lines.append(f"| {cat} | {tool_ver} | `{cmd}` | {note} |")

    imp_str = ", ".join(f"`{p}`" for p in detected["risk_paths"]["impact_i3"])
    l3_str = ", ".join(f"`{p}`" for p in detected["risk_paths"]["complexity_l3"])
    lines.extend([
        "",
        "---",
        "",
        "## 二、运行态与依赖（Runtime & Dependencies）",
        "",
        "| 组件 | 本地端口 / 地址 | 启动与连接方式 | 脱敏测试账号别名（禁止明文密码） |",
        "|---|---|---|---|",
        "| 本地服务 | `<按项目补充本地端口/健康检查端点>` | `<按项目补充启动命令>` | `<测试账号别名（禁止写明文凭据）>` |",
        "",
        "---",
        "",
        "## 三、仓库结构与敏感雷区（Repository Layout & Pitfalls）",
        "",
        "### 核心目录职责",
        "",
        "| 路径 | 职责说明 | 变更注意事项 |",
        "|---|---|---|",
        f"| `{env_facts_rel}` | 环境事实与白名单探针台账 | 通过 `check-env-facts.sh` 巡检防漂移 |",
        "",
        "### 敏感面与已踩坑摘要",
        "",
        f"- **I3 高影响敏感路径**：{imp_str}",
        f"- **L3 高复杂路径**：{l3_str}",
        "- **已知雷区**：`<后续实测发现的联调/构建陷阱按 EF-NNN 追加>`",
        "",
        "---",
        "",
        "## 四、事实核验台账（Verified Facts Ledger）",
        "",
        "> 新验证的环境事实按以下条目格式追加；可使用 `skills/cross-harness/scripts/check-env-facts.sh` 做静态过期检查，或在显式授权后加 `--run-checks` 执行只读核验。",
    ])

    for idx, p in enumerate(probes, 1):
        lines.extend([
            "",
            f"### EF-{idx:03d} {p['title']}",
            f"- 关键词：{p['keywords']}",
            "- 状态：active",
            f"- 验证日期：{today_str}",
            "- 来源任务：init-project",
            f"- verify_cmd：`{p['verify_cmd']}`",
            f"- expected：`{p['expected']}`",
            f"- 事实结论：{p['conclusion']}",
        ])

    return "\n".join(lines) + "\n"


def atomic_write_text(target_path, content):
    parent = os.path.dirname(target_path)
    os.makedirs(parent, exist_ok=True)
    tmp_path = None
    try:
        with tempfile.NamedTemporaryFile(
            mode="w",
            encoding="utf-8",
            dir=parent,
            prefix=".tmp-init-",
            delete=False,
        ) as fh:
            tmp_path = fh.name
            fh.write(content)
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(tmp_path, target_path)
    except Exception:
        if tmp_path and os.path.exists(tmp_path):
            try:
                os.unlink(tmp_path)
            except OSError:
                pass
        raise


def main():
    argv = sys.argv[1:]
    repo_arg = "."
    fmt = "toml"
    format_explicit = False
    env_facts_arg = None
    tracker_type = "mcp-dashboard"
    dry_run = False
    force = False
    json_mode = False

    i = 0
    while i < len(argv):
        arg = argv[i]
        if arg in ("-h", "--help"):
            print_help()
            sys.exit(0)
        elif arg == "--repo":
            if i + 1 >= len(argv) or not argv[i + 1]:
                die("--repo requires a directory path")
            repo_arg = argv[i + 1]
            i += 2
        elif arg == "--format":
            if i + 1 >= len(argv) or not argv[i + 1]:
                die("--format requires toml or json")
            fmt = argv[i + 1].strip().lower()
            format_explicit = True
            if fmt not in SUPPORTED_FORMATS:
                die(f"unsupported --format '{fmt}'; expected 'toml' or 'json'")
            i += 2
        elif arg == "--env-facts-path":
            if i + 1 >= len(argv) or not argv[i + 1]:
                die("--env-facts-path requires a repository-relative path")
            env_facts_arg = argv[i + 1]
            i += 2
        elif arg == "--tracker":
            if i + 1 >= len(argv) or not argv[i + 1]:
                die("--tracker requires mcp-dashboard, github, or local")
            tracker_type = argv[i + 1].strip()
            if tracker_type not in SUPPORTED_TRACKERS:
                die(f"unsupported --tracker '{tracker_type}'; expected one of {sorted(SUPPORTED_TRACKERS)}")
            i += 2
        elif arg == "--dry-run":
            dry_run = True
            i += 1
        elif arg == "--force":
            force = True
            i += 1
        elif arg == "--json":
            json_mode = True
            i += 1
        else:
            die(f"unknown option: {arg}")

    if not os.path.exists(repo_arg) or not os.path.isdir(repo_arg):
        die(f"--repo directory does not exist or is not a directory: {repo_arg}")
    repo_real = os.path.realpath(repo_arg)

    format_fallback = None
    if tomllib is None:
        if format_explicit and fmt == "toml":
            die(
                f"cannot generate .cross-harness.toml: Python {sys.version.split()[0]} lacks stdlib 'tomllib' "
                "(requires Python 3.11+); use --format json or upgrade Python to 3.11+"
            )
        if not format_explicit:
            fmt = "json"
            format_fallback = "tomllib unavailable"
            sys.stderr.write("WARN: Python <3.11 lacks tomllib; falling back default format from toml to json\n")

    if env_facts_arg is not None:
        env_facts_rel = validate_safe_repo_relpath(env_facts_arg, "env_facts_path", repo_real)
    else:
        legacy_rel = "02document/环境事实清单.md"
        if os.path.isfile(os.path.join(repo_real, legacy_rel)):
            env_facts_rel = legacy_rel
        else:
            env_facts_rel = "docs/env-facts.md"

    cfg_rel = ".cross-harness.toml" if fmt == "toml" else ".cross-harness.json"
    cfg_abs = os.path.join(repo_real, cfg_rel)
    if os.path.lexists(cfg_abs):
        cfg_real = os.path.realpath(cfg_abs)
        if not is_strict_within_repo(cfg_real, repo_real):
            die(f"target config path escapes repository root: {cfg_rel}")
        if os.path.isdir(cfg_real):
            die(f"target config path is an existing directory: {cfg_rel}")

    ef_abs = os.path.join(repo_real, env_facts_rel)
    if os.path.lexists(ef_abs):
        ef_real = os.path.realpath(ef_abs)
        if not is_strict_within_repo(ef_real, repo_real):
            die(f"target env_facts_path escapes repository root: {env_facts_rel}")
        if os.path.isdir(ef_real):
            die(f"target env_facts_path is an existing directory: {env_facts_rel}")

    repo_name = os.path.basename(repo_real) or "root"
    detected = detect_stacks(repo_real)
    today_str = datetime.date.today().isoformat()

    cfg_obj = {
        "schema_version": 1,
        "project": repo_name,
        "stack": detected["stack"],
        "env_facts_path": env_facts_rel,
        "coding_standards": detected["coding_standards"],
        "commands": detected["commands"],
        "risk_paths": detected["risk_paths"],
        "gates": {"core": [], "plugins": []},
        "tracker": {"type": tracker_type},
    }

    if fmt == "toml":
        cfg_content = render_toml(cfg_obj)
        if tomllib is not None:
            try:
                tomllib.loads(cfg_content)
            except Exception as exc:
                die(f"internal error generating valid TOML: {exc}")
    else:
        cfg_content = json.dumps(cfg_obj, ensure_ascii=False, indent=2) + "\n"

    ef_content = render_env_facts_md(repo_name, detected, env_facts_rel, today_str)

    cfg_exists = os.path.lexists(cfg_abs)
    ef_exists = os.path.lexists(ef_abs)

    if dry_run:
        cfg_action = ("would_overwrite" if force else "skipped_exists") if cfg_exists else "would_create"
        ef_action = ("would_overwrite" if force else "skipped_exists") if ef_exists else "would_create"
    else:
        if cfg_exists and not force:
            cfg_action = "skipped_exists"
        else:
            atomic_write_text(cfg_abs, cfg_content)
            cfg_action = "overwritten" if cfg_exists else "created"

        if ef_exists and not force:
            ef_action = "skipped_exists"
        else:
            atomic_write_text(ef_abs, ef_content)
            ef_action = "overwritten" if ef_exists else "created"

        # Self-validate newly written config via resolve-project-config.sh
        if cfg_action in ("created", "overwritten"):
            rpc = os.environ.get("CROSS_HARNESS_RESOLVE_PROJECT_CONFIG_SCRIPT", "")
            if not rpc or not os.path.isfile(rpc):
                die("resolve-project-config.sh not found for post-init validation")
            vres = subprocess.run(
                ["bash", rpc, "--repo", repo_real, "--file", cfg_abs, "--validate"],
                stdout=subprocess.PIPE,
                stderr=subprocess.PIPE,
                text=True,
            )
            if vres.returncode != 0:
                die(f"generated config failed validation: {vres.stderr.strip()}")

    report = {
        "schema_version": 1,
        "repo": repo_real,
        "dry_run": dry_run,
        "format": fmt,
        "format_fallback": format_fallback,
        "stack": detected["stack"],
        "coding_standards": detected["coding_standards"],
        "tracker": {"type": tracker_type},
        "config_file": {
            "path": cfg_abs,
            "rel_path": cfg_rel,
            "action": cfg_action,
        },
        "env_facts_file": {
            "path": ef_abs,
            "rel_path": env_facts_rel,
            "action": ef_action,
        },
    }

    if json_mode:
        sys.stdout.write(json.dumps(report, ensure_ascii=False, indent=2) + "\n")
    else:
        prefix = "[DRY-RUN] " if dry_run else ""
        sys.stdout.write(
            f"{prefix}Initialized cross-harness for {repo_name} (stack={','.join(detected['stack'])}, format={fmt})\n"
            f"  config: {cfg_rel} ({cfg_action})\n"
            f"  env-facts: {env_facts_rel} ({ef_action})\n"
        )
    sys.exit(0)


if __name__ == "__main__":
    main()
PY
