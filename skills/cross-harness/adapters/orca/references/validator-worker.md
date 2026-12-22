# Validator Worker 任务书（Orca 入口指针）

本文件已收口至单一事实源，派发前直接读取并套用：[../../../references/validator-worker.md](../../../references/validator-worker.md)。

**Orca 适配补充**：
- 仅 `FULL` 或 `I3` 含复杂页面/跨端联调时启用 `--roles validator`；盲测严禁看设计文档与业务源码。
- 完成后必须真正调用 `orca orchestration send` 发送且仅发送一次 `worker_done`。
