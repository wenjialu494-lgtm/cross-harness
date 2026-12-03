#!/usr/bin/env bash
# codex-exec.sh — codex exec 安全包装
# 解决：codex exec 在 stdin 为管道/终端时会等待交互输入导致卡死
# 用法: codex-exec.sh [codex exec 参数...]
# 原理: 强制 stdin 为 /dev/null，codex 确认无交互输入后直接进入一次性执行模式
set -euo pipefail

exec < /dev/null
exec codex exec "$@"
