# Implementation Worker 任务书（Orca 入口指针）

本文件已收口至单一事实源，派发前直接读取并套用：[../../../references/implementation-worker.md](../../../references/implementation-worker.md)。

**Orca 适配补充**：
- 同 worktree 并发写须配互不相交 `--scope-file` + `--no-commit`；严禁关闭自身终端或清理 worktree。
- 完成后必须真正调用 `orca orchestration send` 发送且仅发送一次 `worker_done`。
