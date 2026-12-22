# Diagnosis Worker 任务书（Orca 入口指针）

本文件已收口至单一事实源，派发前直接读取并套用：[../../../references/diagnosis-worker.md](../../../references/diagnosis-worker.md)。

**Orca 适配补充**：
- 使用 `create-workers.sh --profile diagnosis --roles diagnosis`（只读权限，零代码写入），完成后必须真正调用 `orca orchestration send` 发送且仅发送一次 `worker_done`。
