# Worker 上下文包模板（Context Packet）

每次派发准备一份精简上下文包，优先提供精准摘录与路径指针，避免要求 worker 全量通读整个档案目录。

```text
登记回执：[工作区 / 需求 ID / 正式任务 ID / 当前状态 / 直接依赖]（盲测仅在主控侧记录）
任务：[TASK_ID] / [CURRENT_STEP]
定级与目标：[TIER]（complexity=[L1|L2|L3]，impact=[I1|I2|I3]，review_strength=[self|standard|strong]）— [一句话目标]
派发证据：phase=[PHASE] profile=[PROFILE] role=[ROLE] model=[MODEL] effort=[EFFORT] source=[RESOLUTION_SOURCE]
验收标准：[可验证的验收条目]
决策背景：[关键技术取舍原因与已批准权衡]
允许范围（Allowed files / In scope）：[精确允许修改的文件列表与模块边界]
禁止范围（Out of scope）：[明确不动的范围]
定级红线触发器（Tier tripwire，命中即停工并上报 BLOCKED-RETIER）：[未声明的 @Transactional / 锁 / 写 SQL / DDL / 状态机 / 鉴权清单]
关键契约：[边界与设计关键摘录]
修复范围判断：[规则与责任方 → 相关入口和使用方 → 取舍及正反例。诊断可待查，LIGHT 一句，盲测不传内部信息]
既有未提交改动（Existing dirty files）：[脏文件摘要]
远端同步证据：[分支、上游、同步前后 SHA、结果、留证路径]
环境事实核查：[命中的 EF 条目或无命中；新陷阱或无新 EF]
必跑验证命令：[RED / GREEN / 构建或评审验证命令]
相关源码指针：[仅列本轮真正需要阅读的文件或章节]
未决问题或已知风险：[有界条目]
Worker 写权限：[精确可写文件列表或只读]
阶段门禁校验：[确认 scripts/validate-stage.sh 针对本阶段切换已 exit 0]
```

**阶段门禁强制要求**：在编写任何实现代码之前，Supervisor 必须先运行 `scripts/validate-stage.sh <task_dir> DEV`（或对应目标阶段）并将 `exit 0` 证据写入派发上下文包。若 `validate-stage.sh` 返回非零，严禁继续派发。

**Allowed files 与 tripwire 强制要求**：每次派发都必须填齐 `Allowed files / In scope` 与 `Tier tripwire`（详见 `cross-harness/references/tiering-guide.md`）。若 worker 触及未声明的 tripwire 或必须修改 `Allowed files` 之外的文件，必须立即停工并上报 `BLOCKED-RETIER`，由 Supervisor 重定级并补齐护栏后再继续。

保持上下文包“刚好足够完成本轮派发”。仅当摘要存在遗漏风险时才附加源码指针，绝不默认把整套档案全部塞给 worker。

派发评审任务（`reviewer` / `design-reviewer`）时，**验收标准、关键契约与决策背景**三项为必填。所有评审意见都必须锚定到这些依据上；缺失这些背景的上下文包只会导致大量无锚点噪音意见和高撤回率。
