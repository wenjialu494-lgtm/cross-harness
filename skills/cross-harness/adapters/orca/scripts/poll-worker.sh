#!/usr/bin/env bash
# poll-worker.sh [task_id]
# await-worker 的官方容错外壳:orca 的 check --wait 长轮询会偶发失效(立即返回空批次,
# 2026-10-22 实证,疑与 pkill 打断的等待会话有关),本循环把"立即 exit 2"和真超时统一
# 按节奏重试,直到收到 worker_done/escalation/question(exit 0)或总时长耗尽(exit 2)。
# 单 watcher 约束不变:同一终端同时只跑一个本脚本。默认入口仍是 await-worker；
# 仅在它反复立即超时时由 Supervisor 调用本脚本，不得复制或改写轮询/解析逻辑。
set -u
TASK_ID="${1:-}"
DIR="$(cd "$(dirname "$0")" && pwd)"
DEADLINE=$(( $(date +%s) + 2400 ))
while [ "$(date +%s)" -lt "$DEADLINE" ]; do
  if [ -n "$TASK_ID" ]; then
    "$DIR/await-worker.sh" --timeout-ms 300000 --match-taskid "$TASK_ID" && exit 0
  else
    "$DIR/await-worker.sh" --timeout-ms 300000 && exit 0
  fi
  sleep 45
done
echo "POLL_TIMEOUT"
exit 2
