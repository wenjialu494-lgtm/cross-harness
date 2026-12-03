# Python 报销审批与原子预算扣减 A/B 实测基准

本目录提供一套**完全自包含、可复现**的 A/B 工程基准，用于量化对比「无 Harness 裸跑」与「使用 Cross-Harness 完整闭环」在**真实生产深水区缺陷拦截率、Token/费用、耗时与代码结构**上的差异。

## 基准组成
- `seed-repo/`：初始化种子仓库（`app/db.py`、`app/errors.py`、`app/service.py`、`tests/test_existing.py`、`REQUIREMENT.md`）。
- `blind_eval.py`：**15 项需求基线盲测用例**（在运行对照组与实验组之前冻结，双方实现均不可见）。
- `deep_adversarial_eval.py`：**6 项深水区生产对抗安全探针**（空串幂等键连提、6 线程并发同幂等键无脑裂、存量跨租户部门单据审批防误扣、存量负数金额审批防负扣款、DB 层唯一索引硬兜底、生产服务无测试后门残留）。
- `run_codex_stage.py`：非交互 headless 阶段执行与 JSONL Token 计量包装器。

## 复现步骤

```bash
# 1. 克隆两份完全一致的临时仓
cp -R seed-repo /tmp/repo-A-noskill
cp -R seed-repo /tmp/repo-B-skill
git -C /tmp/repo-A-noskill init && git -C /tmp/repo-A-noskill add . && git -C /tmp/repo-A-noskill commit -m "init"
git -C /tmp/repo-B-skill init && git -C /tmp/repo-B-skill add . && git -C /tmp/repo-B-skill commit -m "init"

# 2. 对照组 A：直接让模型按 REQUIREMENT.md 编码与补测
# 3. 实验组 B：使用 Cross-Harness（init-project.sh → Spec → 跨族 Design-Reviewer → TDD Implementer → 跨族 Code Reviewer → validate-gates.sh）

# 4. 对两套实现运行完全相同的盲测与深水区对抗探针
python3 blind_eval.py /tmp/repo-A-noskill
python3 blind_eval.py /tmp/repo-B-skill
python3 deep_adversarial_eval.py /tmp/repo-A-noskill
python3 deep_adversarial_eval.py /tmp/repo-B-skill
```

## 参考实测结果（2026-12-03）
- **需求基线盲测（15 项）**：对照组 A `15/15` vs 实验组 B `15/15`
- **深水区生产对抗（6 项）**：对照组 A `4/6`（逃逸 `ADV-01` 空串幂等键撞单 + `ADV-04` 负数存量金额审批扣成负额度）vs 实验组 B **`6/6`（0 逃逸）**
- **跨族评审投入**：两轮跨族评审合计仅 **`$0.2647`**（占总费 11.3%），提前拦下 4 个设计 P1 + 3 个代码 P1 + 2 个隐蔽逻辑坑。
