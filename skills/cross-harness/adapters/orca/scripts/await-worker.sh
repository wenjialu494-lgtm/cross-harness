#!/usr/bin/env bash
# await-worker.sh — worker_done 事件监听（唯一正确姿势，禁止再自写轮询/自写解析）
# 用法: await-worker.sh [--timeout-ms <n>] [--match-taskid <task_xxx>] [--match <substring>]
#   --match-taskid（首选）：按 payload 里的 taskId 精确匹配（worker subject 是自由文本，关键词不可靠）
#   --match（兜底）：subject/body 含该子串才认
# 退出码: 0=收到 worker_done/escalation/question（stdout 输出消息摘要）
#         2=超时（监听方按超时逻辑处理：重挂或巡逻）
# 2026-09-24 整改：两次事故根因——①自写轮询传 --task（check 只认 --terminal/--run）
# ②自写解析只处理单条 dict，实际返回批次列表被吞；③--json 输出是美化多行 JSON 非逐行 JSON，逐行 loads 全灭（第三次事故实证）；④未 ack 批次会反复重投唤醒监听，用 --match 过滤目标消息（第四次实证）；⑤env 前缀被管道隔断（第五次）；⑥worker 的 subject 是自由文本不含任务标题，--match 猜关键词会永久失配（第六次实证）——**唯一可靠匹配键是 payload.taskId**，优先用 --match-taskid；⑦邮箱 FIFO 最旧批次优先，不匹配批次不 ack 会永久堵队首空转（第七次实证）——未匹配退出前必须按该批次 deliveryId 显式 ack 推进（裸 --ack 不带 id 不生效，第八次实证）。
set -euo pipefail

timeout_ms=900000
match=""
match_taskid=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --timeout-ms) timeout_ms="$2"; shift 2 ;;
    --match) match="$2"; shift 2 ;;
    --match-taskid) match_taskid="$2"; shift 2 ;;
    *) shift ;;
  esac
done

set +e
OUT=$(orca orchestration check --wait --types worker_done,escalation,question --timeout-ms "$timeout_ms" --json 2>/dev/null | python3 -c "
import sys, json
MATCH = sys.argv[1] if len(sys.argv) > 1 else ''
MATCH_TASKID = sys.argv[2] if len(sys.argv) > 2 else ''

# --json 输出是美化多行 JSON（可能含多对象或 keepalive 行），用 JSONDecoder.raw_decode 顺序解包，
# 避免按字符数花括号被消息体中的代码/报错字符串截断。
raw = sys.stdin.read()
decoder = json.JSONDecoder()
objects = []
idx = 0
length = len(raw)
while idx < length:
    start = raw.find('{', idx)
    if start == -1:
        break
    try:
        obj, end = decoder.raw_decode(raw, start)
        if isinstance(obj, dict):
            objects.append(obj)
        idx = end
    except Exception:
        idx = start + 1

delivery_ids = []
for d in objects:
    if d.get('_keepalive') or not d.get('ok', True):
        continue
    r = d.get('result')
    if isinstance(r, dict) and r.get('deliveryId'):
        delivery_ids.append(r.get('deliveryId'))
    msgs = []
    if isinstance(r, list):
        msgs = r
    elif isinstance(r, dict):
        msgs = r.get('messages') or r.get('batch') or ([r] if r.get('type') else [])
    for m in msgs:
        if not isinstance(m, dict):
            continue
        if m.get('type') in ('worker_done', 'escalation', 'question'):
            if MATCH_TASKID:
                payload = m.get('payload') or {}
                try:
                    payload = json.loads(payload) if isinstance(payload, str) else payload
                except Exception:
                    payload = {}
                if not isinstance(payload, dict) or payload.get('taskId') != MATCH_TASKID:
                    continue
            elif MATCH and MATCH not in ((m.get('subject') or '') + (m.get('body') or '')):
                continue
            print('TYPE:', m.get('type'))
            print('SUBJECT:', (m.get('subject') or ''))
            print('BODY:', (m.get('body') or ''))
            payload = m.get('payload')
            p = {}
            if payload:
                try:
                    p = json.loads(payload) if isinstance(payload, str) else payload
                except Exception:
                    p = {}
            if m.get('type') == 'worker_done':
                outcome = str((p.get('outcome') if isinstance(p, dict) else '') or '').strip().lower() or 'succeeded'
                print('OUTCOME:', outcome)
            if isinstance(p, dict) and payload:
                print('REPORT:', p.get('reportPath', ''))
            sys.exit(0)
# 流结束未匹配到 = 超时/空批次：输出未匹配批次 deliveryId 供 bash 显式 ack（坑⑦修复）
for did in dict.fromkeys(delivery_ids):
    print('DELIVERY_ID:', did)
sys.exit(2)
" "$match" "$match_taskid")
RC=$?
set -e
# 坑⑦修复（2026-09-28 实证）：FIFO 最旧批次堵队首时，必须按该批次 deliveryId 显式 ack 推进；
# 裸 `check --ack` 不带 id 不生效（实证：裸 ack 后 head 不变，显式 id 后 944→948 推进）。
if [ $RC -ne 0 ]; then
  for DID in $(echo "$OUT" | sed -n 's/^DELIVERY_ID: //p'); do
    orca orchestration check --ack "$DID" --json >/dev/null 2>&1 || true
  done
fi
[ $RC -eq 0 ] && printf '%s\n' "$OUT"
exit $RC
