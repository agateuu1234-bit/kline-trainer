# Wave 3 运行时验收矩阵 runbook（device/sim 手动，中文非-coder 可执行）

**性质**：device/simulator **手动**验收，非编码者可执行。CI 仅 `Mac Catalyst build-for-testing on macos-15` 编译守护（验 build + 链接），**不执行**手势/动画/触觉/Toast/路由/像素重渲染等运行时行为。本矩阵汇总各 per-anchor 运行时 runbook 为单一矩阵（含顺位 11 bounce，#117/#120 已上线），经 §C fixture（`KLINE_SEED_FIXTURE=1`）在真 composition root 执行。

**用法**：照「前置」启动 app 后，逐行照「详细 runbook 指针」打开对应 per-anchor runbook 执行细节步骤，把 device 实测结果填进本表的「device pass/fail」列（留空 = 未跑）。本矩阵是顺位 13 正式关闭 + freeze tag 硬前提的**合取项 ①**（per outline §三.3 三连合取：① 本矩阵 + ② Wave 2 两 runbook + ③ Instruments 帧预算，见下方「关闭前其余硬门」节）；**仅**回填本矩阵不满足硬门，三者皆 device 实测回填后，Wave 3 方可正式关闭（见 `docs/governance/2026-06-14-wave3-completion.md` §二/§五）。

---

## 前置（关键）：经 §C fixture seed 启动可玩状态

1. 用 Xcode 打开 `ios/KlineTrainer/KlineTrainer.xcodeproj`，选 `KlineTrainer` app target + iPhone/iPad device 或 simulator（Debug config）。
2. 在 scheme：**Product → Scheme → Edit Scheme → Run → Arguments → Environment Variables**，新增一行 `KLINE_SEED_FIXTURE` = `1`。
3. 运行 app target。`#if DEBUG` 下读 env `KLINE_SEED_FIXTURE=1` → 经 §C fixture seed 在真 composition root 自动 provision：缓存训练组（全 6 周期）+ 历史记录 + pending（in-flight）+ 设置默认，使下列交互可达（机制见 `ios/KlineTrainer/KlineTrainer/KlineTrainerApp.swift:19-27`）。
4. 首页应见非空历史 + 统计（非「空局」），可进一局 Normal 训练以观察图表交互。

**幂等 + 安全**：seed 仅在 store 全空时写（不破坏真实数据）；Release 二进制无 seed 代码（`#if DEBUG` 编译期排除）。若需重置 seed → 删 app 重装（`app.sqlite` 为 singleton，per §C reset 故事）。

---

## device happy-path 矩阵（8 项：6 数据交互 + 顺位 2 竖屏/窗口 + 顺位 11 bounce）

| 顺位 | 交互 | 经 §C fixture 可达性 | 详细 runbook 指针 | device pass/fail |
|---|---|---|---|---|
| 2 | 竖屏锁 + iPad 全屏窗口（Portrait lock / Split View / Stage Manager 不泄漏） | app 启动即可（不强依赖 seed 数据；iPad 多任务须 iPadOS 16+ Stage Manager device/sim） | `docs/runbooks/2026-06-10-wave3-orientation-runtime-acceptance.md` | ☐ |
| 3 | Pinch 缩放（聚焦 / clamp 20-240） | seed 缓存训练组（足够蜡烛可缩放）进一局 Normal | `docs/acceptance/2026-06-13-wave3-pr3-pinch-zoom.md` | ☐ |
| 4 | 水平线绘制 + 跨缩放还原 | 同上一局 Normal，开画线模式绘水平线后缩放 | `docs/acceptance/2026-06-13-wave3-pr4-drawing-mvp.md` | ☐ |
| 5 | 十字光标吸附 / HUD（跨周期 snap） | 同上一局 Normal，长按图表起十字光标 + 切周期 | `docs/acceptance/2026-06-13-wave3-pr5-crosshair-snap-hud.md` | ☐ |
| 7 | 手动强平 + 交易反馈（仓位 X/5 + Toast/触觉） | seed 缓存训练组进一局 Normal，建仓后手动强平 | `docs/runbooks/2026-06-13-wave3-pr7-trade-ui-runtime-acceptance.md` | ☐ |
| 8 | Replay 结算窗（不入账） | seed 历史记录 → 首页对一条记录选「再来一次」进 Replay 局 | `docs/runbooks/2026-06-13-wave3-pr8-replay-settlement-runtime-acceptance.md` | ☐ |
| 9 | 主题切换视觉（白天/夜间/跟随系统） | 设置面板「显示模式」分段选择器 + 已缓存训练组观察图表 | `docs/runbooks/2026-06-14-wave3-pr9-night-mode-runtime-acceptance.md` | ☐ |
| 11 | 边缘 bounce（甩动到最老边 → 弹簧 overscroll+回弹可见 / 拖过最老边 → 跟手橡皮筋+松手回弹；最新边无给；满屏不动） | seed 缓存训练组进一局 Normal，最老边甩动 + 拖过边松手 | `docs/superpowers/acceptance/2026-06-16-w3-11-r1b-wire-acceptance.md`（#117 甩动 bounce）+ `docs/superpowers/acceptance/2026-06-16-w3-11-r1b-drag-acceptance.md` §六.11（#120 drag 橡皮筋） | ☐ |

---

## §C fixture 端到端附加行

| 端到端路径 | 经 §C fixture 可达性 | 步骤要点 | device pass/fail |
|---|---|---|---|
| save-resume | seed pending（in-flight） | 进一局 Normal 推几 tick → 杀 app → 重启 → 经 pending resume 恢复该局现场 | ☐ |
| 复盘（review） | seed 历史记录 | 首页对一条历史记录选「复盘」→ 进 Review 局回放既有 record | ☐ |
| replay（再来一次 + 结算） | seed 历史记录 | 首页对一条历史记录选「再来一次」→ 进 Replay 局 → 局终见结算窗（不入账，统计不变） | ☐ |

---

## 顺位 11 bounce：reconciliation（W3-11-R1 CLOSED #117/#120 → 已列入上方 device 矩阵）

边缘 bounce（顺位 11）的 live 接线在 13c 当时为 residual `W3-11-R1` **OPEN**（真 app 无可见回弹，顺位 11 acceptance `docs/superpowers/acceptance/2026-06-11-pr-wave3-11-edge-bounce.md:1-3` 头部明文「无实时可见运行时接线」），故 13c runbook 曾**排除**出 device 矩阵（彼时列入即 overclaim）。

**reconciliation（本收尾 PR，2026-06-16）**：#117（R1b-wire）已接 bounce live 接线（甩动到最老边 → 弹簧 overscroll+回弹可见）+ #120（R1b-drag）补 drag 跟手橡皮筋 → 真 app 现有可见回弹运行时 → `W3-11-R1` **CLOSED** → bounce **已列为上方 device happy-path 矩阵第 8 行（顺位 11）**，device 实测待用户回填。组件层物理（`EdgeBounceModel` / `DecelerationModel` boundary-aware 推进 / `DecelerationAnimator` bounce 启动面）仍由确定性单测闭合。**不回改已冻结 spec §E.2 散文**；ledger 见 `docs/governance/2026-06-14-wave3-completion.md` §二/§三/§五。

---

## §B toast 覆盖归属澄清

**autosave 失败 toast / 下载失败 toast 不在 device happy-path 矩阵**。§C seed 仅 provision **有效**数据（无 fault injection：不模拟磁盘满 / 不强制下载 reject），故 device happy-path 矩阵**无法**经 seeded 交互触发这两条 toast。

其自动化证明归 **§B host 测**（13a PR #108 的 Toast 测试）：注入 autosave 失败 → 断言信号字段置位 + toast 文案 = `userMessage` + session 不 teardown + endSession 后清零；下载 batch 部分 rejected → 断言失败原因 distinct userMessage 经 toast。**非** device 矩阵项（device happy-path seed 无 fault injection，无法触发）。

---

## 关闭前其余硬门（§三.3 同列，非本矩阵）

outline §三.3 的关闭/freeze 阻塞依赖是**三连合取**：①本 Wave 3 运行时矩阵（上表，经 §C fixture）+ **②Wave 2 两份 runbook device/sim 实测已记录 + ③Instruments 帧预算实测数值已回填**。本矩阵仅覆盖合取项 ①（Wave 3 新交互）；合取项 ②③ 由各自既有 runbook 承载、实测同样 pending——**跑完本矩阵 ≠ 满足硬门**，须连同下列一并回填：

| 合取项 | runbook 指针 | 内容 | device pass/fail |
|---|---|---|---|
| ② Wave 2 减速/帧预算 | `docs/runbooks/2026-06-07-c8b-runtime-acceptance.md` | 惯性衰减 / 减速中点交易立停 / 帧 < 4ms / 后台前台无跳帧 | ☐ |
| ② Wave 2 手势 | `docs/runbooks/2026-06-07-u2-gesture-runtime-acceptance.md` | 单指 pan / 两指周期切换 / 长按十字光标 / 模式交易行为 / 局终自动 | ☐ |
| ③ Instruments 帧预算（顺位 12） | `docs/runbooks/2026-06-14-wave3-pr12-frame-budget.md` | Instruments Time Profiler 录制各交互**单帧 `RenderStateBuilder.make` + `KLineView.draw(_:)` 合并峰值 < 4ms**（`____` ms 占位待回填）+ Equatable 短路验证。**测量精度限制见下方 caveat** | ☐ |

> **帧预算 device 测量精度 — 已知限制（codex review R8，accept residual + override；根治超 13c doc-only scope）**：
> - **R8-H1 采样 ≠ 帧相关**：Time Profiler 是**采样器**，分别过滤 `make` / `draw` 取峰值相加**不等于**同一显示帧的真实合并耗时——`make`（`ChartContainerView.updateUIView`）调度 draw 延后、且屏上有**上/下两个图表实例**各自 make/draw，一帧可含多个未配对调用。**严谨**的单帧合并测量需 `os_signpost` 把每个上/下 make/draw 关联到 display frame、取最坏完整帧——属**生产代码 instrumentation**（顺位 12 #104 代码），超 13c doc-only scope → **accept residual**（fast-follow 性能 instrumentation PR）。当前 runbook 的合并峰值 = **指示性上界**（保守），<4ms 有裕量时可作初判，临界值（接近 4ms）须以 signpost 实测复核。
> **【机制交付 2026-06-16，13c-R1 fast-follow】** os_signpost 帧相关 instrumentation 已 ship（`com.klinetrainer.render` subsystem 的 make/draw per-panel 区间 + crosshair 独立名）+ 帧预算 runbook（`2026-06-14-wave3-pr12-frame-budget.md`）已重写为「最坏完整帧归并」法，替换峰值相加近似。**device 最坏帧 <4ms 实测仍 OPEN**（本节 ③ 的 device 回填职责）——本 PR 交付**机制**，不产出 device 数值。
> - **R8-H2 fixture 欠载**：§C seed 各周期蜡烛数按 span 聚合（`.m60`=12 / `.daily`=6，= fresh-session 默认面），**少于** `RenderStateBuilder` 目标 **80-visible-candle** 渲染负载 → 经 §C fixture 的帧预算测的是**欠载图表**，<4ms 不代表满载达标。**满载**测量需各 profiled 周期 ≥80 蜡烛的 perf fixture（13b `DebugFixtureData` 代码增强），超 13c doc-only scope → **accept residual**（fast-follow perf-fixture PR）。**回填帧预算时须同时记录所测周期 + 实际渲染蜡烛数**；蜡烛数 < 80 的测量标「欠载（非满载达标）」，不得作满载 PASS。
> **【RESOLVED 2026-06-15，Wave 3 13c-R2 fast-follow】** perf-fixture 代码增强已 ship：`DebugFixtureData.fullLoadM3Count`(=9600) 经 `AppContainer.seedDebugFixtures` 使用 → §C seed 各周期 ≥ `defaultVisibleCount`(80)、make 默认面板 `.m60`(=480)/`.daily`(=240) ≥ `maxVisibleCount`(240)。**经 §C seed 剖析默认面板现为满载（非欠载）。** 回填仍须记录「所测周期 + 实际渲染蜡烛数」；蜡烛数 ≥80 即**视为满载测量（非欠载）**——但是否 <4ms PASS 仍须按上方 **R8-H1 caveat**（采样≠帧相关，OPEN）复核，满载测量本身**不等于** 4ms 达标。仅当人为切到行数 <80 的极端构造（非 §C 默认）才标欠载。

> **§C seed（Debug）↔ 帧预算 runbook（Release）衔接 + 已知 fragility（codex review R5-Med / R6-High）**：§C fixture seed 是 **Debug-only**（`#if DEBUG`，Release 编译期剔除），而 Instruments 帧预算 runbook 要求 **Release（优化）包**（Debug 未优化虚高单帧耗时，不可用作 <4ms 判据）。**衔接路径**：①先以 Debug 包 + `KLINE_SEED_FIXTURE=1` 启动一次 seed，②**不删 app**，直接对同 bundle id 构建并 Profile（⌘I）**Release 包**——Release 不再 seed 但**读取**已 seed 的数据。
> **存储位置精确（R6-High 纠正前文「非 Caches-only」误述）**：`KlineTrainerApp.swift:16-17` 实际把 `app.sqlite`（history/pending/settings）放 **Application Support（持久）**，但**训练组缓存 `cacheRootDir` 放 `.cachesDirectory`（iOS 可单独清除！）**。
> **已知 fragility（OPEN 限制，关联 13b-R1）**：iOS 若在 Debug-seed 与 Release-profile 之间清除 Caches，则训练组缓存丢失、而 `app.sqlite` 的 history/pending/settings 仍在 → **全空 guard 拒绝重 seed**（非全空）、Release 又无 seed 代码 → Release run **无训练组数据**、帧预算落空局/错误路径。根治需把训练组缓存移 Application Support 或加 Release-兼容 provisioning（超 13c doc-only scope）。
> **强制 pre-profile 自检（R6-High）**：采集任何计时**前**，须先确认首页见非空缓存训练组 + 能进一局见蜡烛渲染（= 缓存未被清）。**若缓存已被清**（首页空局/无缓存）→ 删 app → Debug-seed → **立即**（不留 app 闲置）Release-profile 重试；仍不可达则该 device 帧预算 = **OPEN（未测）记录于回填表，禁以 Debug 虚高数值或空局假 PASS**。

---

## 回填说明

- device 跑完逐行填上方矩阵 + 端到端表 + 「关闭前其余硬门」表的 pass/fail。
- **关闭判据 = 全部 PASS，非「仅回填」（codex review R3-Med）**：顺位 13 正式关闭 + freeze tag 的硬前提 = 上述全部行（本 Wave 3 矩阵 ① + 端到端 + Wave 2 两份 runbook ② + Instruments 帧预算 ③）**每行显式 PASS**——**任一行留空 / 标 FAIL / 帧预算实测 ≥ 4ms = 关闭前提未满足**（记录到一个 FAIL = 运行时 build 已知坏，**禁**据此正式关闭/freeze）。**仅**跑完本矩阵 ① 不满足硬门；三连合取**全部 PASS** 后，Wave 3 方可从「功能交付确认」转「正式关闭」（见 `docs/governance/2026-06-14-wave3-completion.md` §二/§五）。
- PR11-R1（生产 backendBaseURL）= OPEN（NAS ship 门），**W1-R2（真实样本数据）已于 2026-12-05 正式关闭（CLOSED，100 股实源 Bundle 已导入 NAS 并完成 iPhone 真机验收，见 `docs/acceptance/2026-12-05-nas-100-bundle-import-and-device-acceptance.md`）**，均不在本矩阵 device 验收范围（见 completion doc §三/§四）。**W3-11-R1（bounce live 接线）已解（#117 live 接线 + #120 drag 橡皮筋，2026-06-16），现列上方 device 矩阵第 8 行（顺位 11）。****13a-R2（跨 lease cache data-loss）已由本 PR 解决（2026-06-15，lease-aware ownership-guard），不再是关闭前缺陷门。**
