# 本局结算页（SettlementView + SettlementContent）UI 升级实施计划

> **Goal**: 依据已定稿交互原型 `docs/superpowers/mockups/2026-12-04-settlement-redesign.html` 与用户已拍板规则，对 `SettlementContent`（纯值格式化层）与 `SettlementView`（SwiftUI Sheet 壳）进行视觉与信息架构升级，100% 仅消费既有 `TrainingRecord` 字段，不改动数据库 schema、`CONTRACT_VERSION` 或任何外部调用方签名。
>
> **Workflow Level**: W2 — Standard（`Workflow Routing V1.0.0`）
> **Required Independent Gates**: L2 Plan Review（编码前） + L2 Pre-PR Review（全分支 diff + 验证与质量证据）

---

## 1. 源约束与已拍板规则

- **交互原型**: `docs/superpowers/mockups/2026-12-04-settlement-redesign.html`
- **视觉同源**: 浅灰 / OLED 夜间双色板、等宽数字 `.monospacedDigit()`、A 股红涨绿跌语义色；通过 `@Environment(\.colorScheme)` 派生 `AppPalette.forScheme(...)`，直接消费 `AppPalette.profitRed` 与 `AppPalette.lossGreen`，不硬编码仅适配单主题的颜色，不使用 `#if canImport(UIKit)` / `UIColor`。
- **已拍板口径 1（无正负号 + 语义色/胶囊方向）**:
  - 本局盈亏金额、总收益率、最大回撤均**不显示 `+`/`-` 正负号**。
  - 本局盈亏与总收益率使用 A 股红涨绿跌语义色（盈利红 `.profit` / 亏损绿 `.loss` / 持平默认色 `.flat`）+ 收益率胶囊极简趋势箭头表达方向。
  - 最大回撤展示绝对百分比（如 `4.62%`）+ 微缩风险进度条（`0%` 灰 `.low` / 常规 `.normal` / 高回撤 `>= 10%` 琥珀警示 `.high`）。
  - 同步更新 `SettlementContentTests.swift` 中旧的带符号断言（`+2.34%` / `-8.32%` / `+0.00%`）为新无符号口径，并补齐语义方向枚举及 `-0.0` / 极小零值 / `NaN` / `Inf` 归一化单测。
- **已拍板口径 2（单按钮「确认」与签名冻结）**:
  - 保持 `SettlementView.init(record: TrainingRecord, onConfirm: @escaping () -> Void)` 签名零改动，不新增「立即复盘」按钮，零改动 `AppRootView.swift` / `AppRouter.swift` / `PendingSlotCleaner.swift`。
- **模式识别与资金语义区分**:
  - `isReplay = (record.id == nil)`：`true` 为再次训练 Replay 练习，`false` 为正常盲测结算。
  - 经核对 `PendingSlotCleaner.buildSettlementRecord`、`TrainingSessionCoordinator.finalize`、`DefaultAppDB.finalizeSession` 与 `RecordRepositoryImpl.statistics()`，无论是 Normal 还是 Replay 模式，`TrainingRecord.totalCapital` 字段持久化/传入的均为**本局起始资金（`starting`）**，而 Normal 模式结算后的权威资金由 `max(0, total_capital + profit)` 派生并写入设置表。因此：
    - Normal 模式（`id != nil`）：展示 `max(0, record.totalCapital + record.profit)`（非有限值回退 `¥ 0.00`），标签为 `"结算后总资金"`，与原型及首页权威总资金一致；
    - Replay 模式（`id == nil`）：展示 `record.totalCapital`（本局起始资金），标签为 `"本局起始资金"`；全程零改动 `PendingSlotCleaner.swift`。

## 2. 变更文件范围与并行隔离

**仅创建/修改以下 5 个文件**：
1. `docs/superpowers/mockups/2026-12-04-settlement-redesign.html`（从设计定稿同步，逐字节一致）
2. `docs/superpowers/plans/2026-12-04-settlement-ui-upgrade.md`（本实施计划与 L2 Plan Review 记录）
3. `ios/Contracts/Sources/KlineTrainerContracts/UI/SettlementContent.swift`
4. `ios/Contracts/Sources/KlineTrainerContracts/UI/SettlementView.swift`
5. `ios/Contracts/Tests/KlineTrainerContractsTests/UI/SettlementContentTests.swift`

**严禁触碰**：`backend/**`、`docs/runbooks/**`、`scripts/**`、`.github/**`、`ios/**/Drawing/**`、`ios/**/Render/**`、`TrainingView.swift`、`Models.swift`、`HomeView.swift`、`HomeContent.swift`、`SettingsPanel*.swift`、`HistoryAction*.swift`、`CacheManager.swift`、`AppRootView.swift`、`AppRouter.swift`、`PendingSlotCleaner.swift`、`CONTRACT_VERSION` 及任何 SQLite 迁移。

> **历史验收脚本与跨文件过期注释处置说明（Explicit Supersession & Deferred Notes）**：
> 1. 仓内既有 Wave 1 历史脚本 `scripts/acceptance/plan_u3_settlement_view.sh` 的 G5（`"%+.2f"` / `raw == 0`）与 G6（禁止 `Color(red:` 与盈亏色）固化的是已退役的 Wave 1 U3 D2（无盈亏色）/ D5（显式正负号）旧口径，已被本任务「已拍板口径 1」（无正负号 + A 股红涨绿跌语义色）明确替代。因 Track B 并行隔离禁区严禁修改 `scripts/**`，本分支**不修改**该历史脚本，而在本计划及 PR 描述中显式记录其 G5/G6 已过期替代（G8 的 `static func preview() -> TrainingRecord` 签名仍予以保留兼容）；该历史脚本的清理或退役留待后续独立维护处理。
> 2. `TrainingTopBarContent.swift:99` 注释中仍提及旧方法名 `SettlementContent.formatSignedRate`；因本分支隔离范围不触碰 `TrainingTopBarContent.swift`，同步记录于此及 PR 描述中，留待后续清理。

---

## 3. 详细设计：`SettlementContent`（仅 `import Foundation`）

### 3.1 公开类型与字段

```swift
public struct SettlementContent: Equatable, Sendable {
    public enum Direction: Equatable, Sendable {
        case profit
        case loss
        case flat
    }

    public enum DrawdownRiskLevel: Equatable, Sendable {
        case low     // 0.00%
        case normal  // (0%, 10%)
        case high    // >= 10%
    }

    public let isReplay: Bool
    public let modeBadgeText: String            // "再次训练练习" / "盲测揭晓"
    public let replayNoticeText: String?        // Replay: "再次训练练习不修改首页总资金，也不计入历史战绩统计" / Normal: nil

    public let stockName: String
    public let stockCode: String
    public let stock: String                    // 保留兼容字段 "name（code）"（源兼容 + 保留全角括号字面）
    public let startMonth: String               // "YYYY年MM月 起"

    public let profitDirection: Direction
    public let profitAmount: String             // "¥ 142,850.00"（无正负号）
    public let outcomeText: String              // "本局盈利" / "本局亏损" / "持平观望"
    public let returnRate: String               // "14.29%"（无正负号）
    public let returnRateDirection: Direction
    public let returnRateSubtitle: String       // "跑赢本局起始资金" / "低于本局起始资金" / "未产生净收益波动"
    public let totalCapital: String             // "¥ 1,142,850.00"（无正负号）
    public let capitalLabel: String             // "本局起始资金" / "结算后总资金"

    public let maxDrawdown: String              // "4.62%"（无正负号）
    public let drawdownBarProgress: Double      // [0.0, 1.0]，公式 min(1.0, max(0.0, absRate * 4.5))，0.00% 时为 0.0
    public let drawdownRiskLevel: DrawdownRiskLevel

    public let buyCount: String                 // "N 次"
    public let buyCountSubtitle: String         // "建仓 / 加仓成交笔数"
    public let sellCount: String                // "N 次"
    public let sellCountSubtitle: String        // "包含收盘强平结算"

    public let progressText: String             // finalTick > 0 ? "共 N 根（已全部走完）" : "共 0 根"
    public let commissionRateText: String       // "万 1" / "万 1.5" / "万 2.5"
    public let minCommissionBadgeText: String   // "最低 5 元" / "免 5"
    public let isMinCommissionExempt: Bool      // !minCommissionEnabled
}
```

### 3.2 纯函数格式化与边界归一化规则

1. **无符号金额与方向 `formatUnsignedCurrencyWithDirection(_ value: Double) -> (String, Direction)`**:
   - 若 `!value.isFinite`（`NaN` / `±Inf`），返回 `("¥ 0.00", .flat)`。
   - 取 `abs(value)`，使用 `Locale(identifier: "en_US_POSIX")` 的 `NumberFormatter`（`decimal`、`usesGroupingSeparator = true`、`,` / `.`、固定 2 位小数）格式化 `body`。
   - 若格式化结果 `body == "0.00"`（覆盖 `0.0`、`-0.0`、`-0.001`、`-1e-9` 等四舍五入后为零的值），强制归一化方向为 `.flat`，返回 `("¥ 0.00", .flat)`，保证界面永不出现绿色/红色的 `¥ 0.00`。
   - 否则返回 `("¥ \(body)", value > 0 ? .profit : .loss)`。
   - `totalCapital`（Normal：`max(0, record.totalCapital + record.profit)`；Replay：`record.totalCapital`；任一非有限时回退 `"¥ 0.00"`）复用同一无符号金额格式化逻辑。
   - **方向分工口径（相对原型单 `dir` 的精确化）**：`profitDirection` 驱动 Hero 顶部语义色条、`outcomeText` 与 `profitAmount` 语义色；`returnRateDirection` 驱动收益率趋势胶囊（箭头与颜色）及 KPI「总收益率」卡片的语义色与副标题 `returnRateSubtitle`。当某项显示已四舍五入为零时，对应项单独归入 `.flat`，避免出现绿色/红色零值。
2. **无符号百分比与方向 `formatUnsignedPercentWithDirection(_ value: Double) -> (String, Direction)`**:
   - 若 `!value.isFinite` 或 `!(abs(value) * 100).isFinite`，返回 `("0.00%", .flat)`。
   - `String(format: "%.2f", locale: posixLocale, abs(value) * 100)` 得 `body`。
   - 若 `body == "0.00"`，返回 `("0.00%", .flat)`；否则返回 `("\(body)%", value > 0 ? .profit : .loss)`。
3. **最大回撤 `formatDrawdown(_ value: Double) -> (text: String, progress: Double, level: DrawdownRiskLevel)`**:
   - 若 `!value.isFinite` 或 `!(abs(value) * 100).isFinite`，返回 `("0.00%", 0.0, .low)`。
   - `absRate = abs(value)`，`body = String(format: "%.2f", locale: posixLocale, absRate * 100)`。
   - 若 `body == "0.00"`，返回 `("0.00%", 0.0, .low)`。
   - `progress = min(1.0, max(0.0, absRate * 4.5))`（与原型 `Math.min(100, Math.round(ddAbs * 450))` 比例一致，如 `4.62% -> 0.2079`、`>= 22.23% -> 1.0`）。
   - `level: DrawdownRiskLevel = displayedPct >= 10.0 ? .high : .normal`（基于四舍五入后展示百分比 `Double(body) ?? scaled` 判定，确保显示 `"10.00%"` 时恒为 `.high`）。
4. **佣金费率 `formatCommissionRate(_ feeSnapshot: FeeSnapshot) -> String`**:
   - 先调用 `feeSnapshot.sanitizedForLegacyCorruption()` 防御负值或非有限值（回退 `AppSettings.default.commissionRate` = `0.0001`）。
   - `wan = sanitized.commissionRate * 10_000`；若 `!wan.isFinite` 回退 `"万 1"`；`-0.0` 归一为 `0.0`。
   - 用 `String(format: "%.2f", locale: posixLocale, normalizedWan)` 消除 IEEE-754 浮点尾差（如 `0.00015 * 10000 = 1.5000000000000002` → `"1.50"`），去掉末尾多余 `0` 与小数点 → `"万 1"` / `"万 1.5"` / `"万 2.5"` / `"万 1.25"` / `"万 0"`。
5. **推进进度与起始月份**:
   - `startMonth`: `"\(year)年\(String(format: "%02d", locale: posixLocale, month))月 起"`。
   - `progressText`: `finalTick > 0 ? "共 \(finalTick) 根（已全部走完）" : "共 0 根"`。

---

## 4. 详细设计：`SettlementView`（跨平台 SwiftUI Sheet）

- **平台约束**: 仅 `import SwiftUI`，禁用 `#if canImport(UIKit)` / `UIColor`。
- **外部接口**: 严格保留 `public init(record: TrainingRecord, onConfirm: @escaping () -> Void)`。
- **双色板适配**: 通过 `@Environment(\.colorScheme)` 构造 `AppPalette.forScheme(colorScheme == .dark ? .dark : .light)` 与 `SettlementTheme(isDark: palette:)`，使用纯跨平台 SwiftUI 桥接 `Color(.sRGB, red: rgba.red, green: rgba.green, blue: rgba.blue, opacity: rgba.alpha)`（`AppColorRGBA` 通道已在 `Theme.swift` 中 clamp 到 `[0, 1]`）消费 `AppPalette.profitRed` / `AppPalette.lossGreen`；浅色/OLED 深色背景、卡片底色、描边、警示琥珀、Replay 靛蓝与原型一致。
- **结构拆分为小方法与私有子视图**（保证每个方法 < 60 行、圈复杂度 <= 10、文件 < 500 行、行宽 <= 140）：
  1. `headerBar`: 「本局结算」+ 模式徽章 + 右侧起始年月胶囊（`.monospacedDigit()`）。
  2. `ScrollView` 内容区：
     - `replayNoticeBanner`（`content.replayNoticeText` 非空时显示）
     - `heroCard`：顶部 3.5pt 语义色条 + 「本局标的与起始周期已揭晓」（eye SF Symbol）+ 股票名称与等宽代码 + 盈亏结果胶囊 + 分割线 + 「本局盈亏金额」+ 超大号 32pt 粗体等宽无符号金额（`.minimumScaleFactor(0.7)`）+ 收益率趋势胶囊（SF Symbol `chart.line.uptrend.xyaxis` / `chart.line.downtrend.xyaxis` / `minus`）+ 虚线分隔的资金行（`capitalLabel` + `totalCapital`）。
     - `kpiGrid`：2×2 `LazyVGrid`（总收益率 / 最大回撤含 4pt 风险进度条——视图层采用 `max(0.04, content.drawdownBarProgress)` 保持原型最小 4% 可见进度桩，`0%` 为灰色 `.low`、`< 10%` 常规、`>= 10%` 琥珀 `.high` / 买入次数含 `buyCountSubtitle` / 卖出次数含 `sellCountSubtitle`）。
     - `executionBasisSection`：「本局执行口径」InsetGrouped 卡片（推进进度 + 适用佣金与免5/最低5元徽章）。
  3. `footerBar`: 底部固定毛玻璃背景（`.ultraThinMaterial` + 细分割线）与满宽渐变主按钮「确认」（触发 `onConfirm`）。
- **`#if DEBUG` Preview**: 保留 `fileprivate extension TrainingRecord` 下的 `static func preview() -> TrainingRecord`（返回盈利场景 fixture），并补充 `previewLoss()` / `previewFlat()` / `previewReplay()` 构造 4 组独立 `#Preview`。

---

## 5. TDD 实施步骤与验证门禁

1. **Red**: 更新并扩充 `SettlementContentTests.swift`（22–26 个 `@Test`，使 Catalyst 总数保持在 `catalyst-total-baseline.txt` `2244 ± 30` 容差区间内），运行 `swift test --package-path ios/Contracts --filter SettlementContentTests` 确认红灯。
2. **Green**: 实现 `SettlementContent.swift`，运行 `SettlementContentTests` 确认全部绿灯。
3. **UI 实现**: 升级 `SettlementView.swift` 并保持 `#Preview` 四态完整。
4. **全量验证与质量检查**:
   - `swift test --package-path ios/Contracts`
   - `bash .github/scripts/catalyst-gate.test.sh`（Catalyst 闸门自测，守护 `catalyst-uikit-baseline.txt` 与当前源码不漂移）
   - Mac Catalyst `xcodebuild test`（`-scheme KlineTrainerContracts-Package -destination 'platform=macOS,variant=Mac Catalyst' -only-testing:KlineTrainerContractsTests`）+ `bash .github/scripts/catalyst-gate.sh`（确认 `Sources/` 0 warning + `GATE PASS`）
   - iOS Simulator `xcodebuild build -project ios/KlineTrainer/KlineTrainer.xcodeproj -scheme KlineTrainer -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO`（确认 `** BUILD SUCCEEDED **`）
   - `./scripts/quality-check.sh --swift --incremental --base origin/main` 与 `./scripts/quality-check.sh --swift`（确认零新增 SwiftLint / Lizard 债务）
   - `git diff --stat origin/main`（核对仅改动计划内 5 个文件）
5. **Pre-PR Review & PR**: 提交后走 L2 Independent Pre-PR Review，拿到 PASS 后推送分支并创建 PR。

---

## 6. L2 Independent Plan Review Record

```text
Review: Plan Review / docs/superpowers/plans/2026-12-04-settlement-ui-upgrade.md (Round 2)
Tier: L2
Reviewer requested: omp / opencode-go / glm-5.3 / high (go_glm53)
Runtime observed: provider=opencode-go, model=glm-5.3, tools=[read, grep, glob], exit=0, errors=[] (effort not separately emitted in jsonl events)
Reason: W2 required independent plan review prior to Swift implementation
Outcome: PASS
Rounds: 2 / 3 / 6
Failed invocations: 0
Fallback / escalation: none
Budget extensions: none
Unresolved blockers: none (Round 1 Major on scripts/acceptance/plan_u3_settlement_view.sh G5/G6/G8 and Minors 2-5 resolved in Round 2; note SettlementTheme is a new private struct inside SettlementView.swift)
```
