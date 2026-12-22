# Review Worker 任务书（Orca 入口指针）

本文件已收口至单一事实源，派发前直接读取并套用：[../../../references/review-worker.md](../../../references/review-worker.md)。

**Orca 适配补充**：
- 方案和实现分别用 `--roles design-reviewer` 与 `--roles reviewer`，待对应方案或已验证 diff 齐备后启动。主控核实际模型家族与回执证据。
- 通信仅用 `orca orchestration check` / `orca orchestration send`，完成后必须真正发送且仅发送一次 `worker_done`。
