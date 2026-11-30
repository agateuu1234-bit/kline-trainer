# Adversarial Review 模板

用于独立对抗性评审闸门（遵循全局 `~/.gemini/config/GEMINI.md` 与 `review-routing` v1.7.0 规范）。

## Review 维度

### 1. Spec 覆盖完整性
- 对照 plan/modules spec，逐条检查：有没有漏项？有没有超范围？

### 2. 代码正确性
- 语法、逻辑、边界条件、错误处理

### 3. 无代码经验者可执行性
- 每模块交付必须包含无代码经验者可执行的验收清单
- 操作步骤是否详细？预期现象是否明确？通过/失败判据是否清晰？

### 4. 安全 / 敏感信息
- 密码、token、.env 是否在 .gitignore
- 是否有硬编码的 secret

### 5. 内部一致性
- 文件路径、类型名、方法签名在各 task 间是否一致
- Step 编号是否连续

### 6. 与现有文件的兼容性
- 是否破坏现有 `.gitignore` / `AGENTS.md` / `CLAUDE.md` / `.claude/settings.json`

## 输出格式

每维度给：**PASS** / **CHANGES_REQUIRED** / **BLOCKED**

总判决：**PASS** 或 **CHANGES_REQUIRED**（或 **BLOCKED**）

## 闭环规则

- 在发 PR 之前通过本地 OMP（`review-routing` v1.7.0）执行独立评审：Spec -> Plan -> Pre-PR，并在 PR 描述中记录最终评审结论与被审 commit SHA
- 默认 3 轮软上限 / 6 轮自动硬上限；遇到风险升级、实质性争议或明显停滞时按 `review-routing` v1.7.0 规则升级或停止（超过硬上限需用户明确授权）
- 仓库所有者合并时使用原子期望头检查（`gh pr merge <PR> --match-head-commit <FINAL_SHA>`）；若提交有变更须重新完成 Pre-PR 评审与 CI

## 按阶段评审策略（来自 modules v1.4 §15.3）

v1.0 → v1.4 累计 4 轮对抗性评审 + 56 项修订（统计口径见 `kline_trainer_modules_v1.4.md` 文件头；§15.3 本段仅在 v1.2 时文字化过两轮 / 37 项的旧状态）。后续评审按下列三段触发，不再做 spec 全量评审。

### 阶段 1：Wave 0 局部定向评审

| | 内容 |
|---|---|
| 触发时机 | Wave 0 编码中，某个子模块契约落地时发现硬伤（编译不过 / 字段缺失 / 类型不闭合 / 与 spec 不一致） |
| Review 维度 | 仅聚焦**该子模块**的契约实现 vs spec 声明 |
| 对照基线 | `kline_trainer_modules_v1.4.md` + `kline_trainer_plan_v1.5.md` 相关 section |
| 产出 | per-module verdict：`PASS` / `CHANGES_REQUIRED` / `BLOCKED` |
| 收敛预算 | 遵循全局 `review-routing` v1.7.0（默认 3 轮软上限 / 6 轮自动硬上限） |

### 阶段 2：Wave 2 集成层评审

| | 内容 |
|---|---|
| 触发时机 | Wave 2 完成（C8 桥接 + E5/E6 编排跨模块协议落地）之后、进入 Wave 3 之前 |
| Review 维度 | 跨模块"契约声明 vs 实际实现"一致性：U → E6 → E5 → P* → B3、C8 → C1b/c、reducer action 矩阵覆盖率 |
| 对照基线 | M0.3 / M0.4 / 各模块 spec 声明 vs Wave 2 交付代码 |
| 产出 | 跨模块一致性 verdict + 未覆盖 action 清单 |
| 收敛预算 | 遵循全局 `review-routing` v1.7.0（默认 3 轮软上限 / 6 轮自动硬上限） |

### 阶段 3：Phase 5 性能评审

| | 内容 |
|---|---|
| 触发时机 | Phase 5 磨光开始前，Instruments 采集过至少一轮真机数据之后 |
| Review 维度 | 性能目标（`kline_trainer_plan_v1.5.md` §一 bitmap cache 触发阈值 4ms）对照；Core Graphics 调用次数 / bitmap cache 引入时机 / CADisplayLink 回调重载 |
| 对照基线 | Instruments Time Profiler + Core Animation 数据 |
| 产出 | 性能热点清单 + 优化建议；若 >4ms 热点无法消除 → 触发 Bitmap Cache 引入决策 |
| 收敛预算 | 遵循全局 `review-routing` v1.7.0（默认 3 轮软上限 / 6 轮自动硬上限） |

**不在本策略覆盖范围内**：spec 全量评审（v1.4 之后不再做）；governance / CI / security 变更按全局 `review-routing` v1.7.0 使用 L3 独立评审。
