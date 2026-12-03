#!/usr/bin/env bash
# secret-scan.sh — Plugin Gate: 只读扫描 --base...HEAD diff 新增文本行高置信度敏感凭据
# Exit codes: 0=OK, 10=N/A, 11=WARN, 5=FAIL, 2=usage error
set -euo pipefail

task_dir=""
repo=""
base=""
diff_file=""
strict_diff="0"
tier=""
stage=""
strict_escape="0"
gates_manifest=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --task-dir) task_dir="${2:-}"; shift 2 ;;
    --repo) repo="${2:-}"; shift 2 ;;
    --base) base="${2:-}"; shift 2 ;;
    --diff-file) diff_file="${2:-}"; shift 2 ;;
    --strict-diff) strict_diff="${2:-0}"; shift 2 ;;
    --tier) tier="${2:-}"; shift 2 ;;
    --stage) stage="${2:-}"; shift 2 ;;
    --strict-escape) strict_escape="${2:-0}"; shift 2 ;;
    --gates-manifest) gates_manifest="${2:-}"; shift 2 ;;
    -h|--help)
      echo "Usage: secret-scan.sh [--task-dir <dir>] [--repo <dir>] [--base <ref>] [--diff-file <file>] [--strict-diff 0|1] [--tier <t>] [--stage <s>] [--strict-escape 0|1] [--gates-manifest <file>]"
      exit 0 ;;
    *)
      echo "Unknown option: $1" >&2
      exit 2 ;;
  esac
done

if [[ -z "$repo" || -z "$base" ]] || ! git -C "$repo" rev-parse --git-dir >/dev/null 2>&1; then
  echo "OK secret-scan 敏感信息扫描: N/A（未提供 --repo/--base）"
  exit 10
fi

if ! git -C "$repo" rev-parse --verify "${base}^{commit}" >/dev/null 2>&1; then
  echo "FAIL secret-scan 敏感信息扫描: 无效基线 git ref (${base})"
  exit 5
fi

exec python3 - "$repo" "$base" <<'PY'
import collections
import math
import re
import subprocess
import sys

repo, base = sys.argv[1], sys.argv[2]

res = subprocess.run(
    ["git", "-C", repo, "diff", "-U0", "--no-color", "--diff-filter=AM", f"{base}...HEAD"],
    stdout=subprocess.PIPE,
    stderr=subprocess.PIPE,
)
if res.returncode != 0:
    sys.stdout.write("FAIL secret-scan 敏感信息扫描: git diff 执行失败（fail-closed）\n")
    sys.exit(5)

diff_text = res.stdout.decode("utf-8", errors="replace")

RE_HUNK = re.compile(r"^@@\s+-\d+(?:,\d+)?\s+\+(\d+)(?:,\d+)?\s+@@")
RE_INLINE_IGNORE = re.compile(r"(?:#|//|/\*|<!--)\s*secret-scan:\s*ignore\b")

PREFIX_RULES = [
    ("private-key", re.compile(r"-----BEGIN (?:RSA |EC |DSA |OPENSSH |PGP )?PRIVATE KEY-----")),
    ("github-pat", re.compile(r"\b(?:ghp_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,})\b")),
    ("aws-access-key", re.compile(r"(?<![A-Z0-9])AKIA[0-9A-Z]{16}(?![A-Z0-9])")),
    ("provider-sk-key", re.compile(r"\bsk-[A-Za-z0-9_-]{20,}\b")),
    ("slack-token", re.compile(r"\bxox[baprs]-[A-Za-z0-9-]{10,}\b")),
]

RE_ASSIGN = re.compile(
    r"""(?i)\b(?:api_key|apikey|api_secret|client_secret|access_token|auth_token|secret_key|private_key|db_password|password)\b\s*[:=]\s*["']([^"'\s]{12,})["']"""
)

ENV_TEMPLATE_MARKERS = ("$", "${", "{{", "os.environ", "os.getenv", "process.env")
PLACEHOLDER_MARKERS = (
    "example",
    "placeholder",
    "changeme",
    "your_",
    "your-",
    "dummy",
    "fake",
    "mock",
    "sample",
    "test_only",
    "redacted",
    "***",
)


def shannon_entropy(s):
    if not s:
        return 0.0
    counts = collections.Counter(s)
    n = len(s)
    return -sum((c / n) * math.log2(c / n) for c in counts.values())


def char_class_count(s):
    classes = 0
    if re.search(r"[a-z]", s):
        classes += 1
    if re.search(r"[A-Z]", s):
        classes += 1
    if re.search(r"[0-9]", s):
        classes += 1
    if re.search(r"[^A-Za-z0-9]", s):
        classes += 1
    return classes


def is_high_entropy_secret_value(val):
    if len(val) < 12:
        return False
    if any(tok in val for tok in ENV_TEMPLATE_MARKERS):
        return False
    low = val.lower()
    if any(tok in low for tok in PLACEHOLDER_MARKERS):
        return False
    if char_class_count(val) < 2:
        return False
    return shannon_entropy(val) >= 3.0


current_file = None
new_lineno = 0
in_binary = False
added_text_lines = 0
findings = []

for raw_line in diff_text.splitlines():
    if raw_line.startswith("diff --git "):
        current_file = None
        new_lineno = 0
        in_binary = False
        continue
    if raw_line.startswith("Binary files ") or raw_line == "GIT binary patch":
        in_binary = True
        continue
    if raw_line.startswith("+++ "):
        if raw_line == "+++ /dev/null":
            current_file = None
        elif raw_line.startswith("+++ b/"):
            current_file = raw_line[6:]
        else:
            current_file = raw_line[4:]
        continue
    if raw_line.startswith("--- "):
        continue
    if raw_line.startswith("@@ "):
        m = RE_HUNK.match(raw_line)
        new_lineno = int(m.group(1)) if m else 1
        continue
    if in_binary or current_file is None:
        continue
    if raw_line.startswith("+"):
        content = raw_line[1:]
        added_text_lines += 1
        if not RE_INLINE_IGNORE.search(content):
            matched_rule = None
            for rule_name, rx in PREFIX_RULES:
                if rx.search(content):
                    matched_rule = rule_name
                    break
            if matched_rule is None:
                for m in RE_ASSIGN.finditer(content):
                    if is_high_entropy_secret_value(m.group(1)):
                        matched_rule = "hardcoded-secret-assign"
                        break
            if matched_rule is not None:
                findings.append((current_file, new_lineno, matched_rule))
        new_lineno += 1
    elif raw_line.startswith(" "):
        new_lineno += 1
    # '-' lines do not increment new_lineno and are intentionally skipped

if added_text_lines == 0:
    sys.stdout.write("OK secret-scan 敏感信息扫描: N/A（diff 无新增文本行）\n")
    sys.exit(10)

if findings:
    preview = ", ".join(f"{f}:{ln} [rule={rule}]" for f, ln, rule in findings[:5])
    if len(findings) > 5:
        preview += f" 等共 {len(findings)} 处"
    sys.stdout.write(
        f"FAIL secret-scan 敏感信息扫描: 检出疑似敏感凭据泄露：{preview} (secret=[REDACTED])\n"
    )
    sys.exit(5)

sys.stdout.write("OK secret-scan 敏感信息扫描: diff 新增文本行未检出高置信度凭据泄露\n")
sys.exit(0)
PY
