# WP-A9 自定义仓位快捷档（比例 / 金额 / 股数）实施计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use `superpowers:subagent-driven-development` or `superpowers:executing-plans` to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**目标：** 在保留默认 5 档、既有交易/佣金计算与手动确认下单路径的前提下，支持自定义「比例 / 金额 / 股数」仓位快捷档并接入设置持久化与买卖框填入。

**架构：** 在 `KlineTrainerContracts` 新增 `TradePositionPreset` / `TradePositionPresetsConfig`，扩展 `TradeCalculator`、`DisplayTextSanitizer`、`TradeBoxContent`、`TradeBoxView` 与 `SettingsPositionPresetsView`（配单飞提交状态控制）；在 `AppSettings` + `SettingsDAOImpl` 复用 `settings` 键值表持久化（`decodeTolerant` 容错、默认删键），由 `SettingsRoute` / `SettingsPanel`（拆出独立 `EntryRow` 以严守 `< 500` 行源码守卫）挂载编辑页，并在 `TrainingView` 将持久化配置注入 `TradeBoxView`。

**技术栈：** Swift 6 / SwiftUI / GRDB (`ios/Contracts` + `ios/KlineTrainer/KlineTrainer.xcodeproj`, iOS 17.6+ & Mac Catalyst)，Swift Testing / XCTest / Mac Catalyst / iOS Simulator。

**权威依据（W2 阶段，按 `workflow-routing` 不单写 Spec）：**
- [PROJECT_STATUS.md](../../../PROJECT_STATUS.md)（`WP-A9` 队列与路线 II 边界）
- [2026-12-14-master-work-package-execution-plan.md](2026-12-14-master-work-package-execution-plan.md#L177-L182)
- [parallel-roadmap.md](../parallel-roadmap.md)（`P1-2a`）
- 既有基线：`TradeCalculator.swift`、`TradeBoxContent.swift`、`TradeBoxView.swift`、`TradeActionBar.swift`、`SettingsStore.swift`、`SettingsDAOImpl.swift`、`SettingsPanel.swift`、`SettingsCommissionView.swift`、`SettingsInitialCapitalView.swift`

---

## Global Constraints

1. **平台与警告门禁：** 兼容 iOS/iPadOS 17.6+ 与 Mac Catalyst；仅项目 `Sources/`（`ios/Contracts/Sources/`）须保持 **0 编译警告**。
2. **严格范围边界：** 仅限 `WP-A9`（`$0.00` 新增支出，轨道 1 严格串行）；**禁止**修改既有 `TradeCalculator` 撮合/报价/佣金方法及 `SettingsCommissionView`、`SettingsPanelContent` 既有佣金逻辑；**禁止**新增 DB 迁移、改 `CONTRACT_VERSION`、改后端或做 `WP-A10+`；**禁止**向仓库提交永久 XCUITest 工程或自建测试工具链。
3. **交易不变量：** 保留默认 5 档（`1/5, 2/5, 3/5, 4/5, 全仓/清仓`）、`−100` / `+100` / 手动输入与 `confirm` 下单路径；**快捷填入仅填充并规范化 `qty`，绝不直接下单**；`TradeActionBar` 与 `TrainingViewShellSourceGuardTests` 交易边界守卫保持不变。
4. **A 股与安全边界：** 买入与部分卖出遵守 `100` 股整手截断，卖清仓保留 `D7` 奇数持仓例外；买不超可用现金（含 `FeeSnapshot`），卖不超当前持仓，成交前仍经 `quoteBuy` / `quoteSell` 校验证券交易印花税 + 佣金边界。
5. **皮肤、脱敏与持久化：** 适配 4 套皮肤（隐身皮肤零红绿泄露）与 `DisplayTextSanitizer` 两档脱敏；`SettingsStore.loadError != nil` 阻断写入，保存失败回滚编辑草稿；`SettingsPanel.swift` 保持 `< 500` 行且不改 `SettingsPanelDependencies` / `SettingsPanelActions` 签名。

---

## 细化设计决议（Product Precedent & Tradeoffs）

1. **档位容量（`1...5` 档，默认 5 档）与窄面板单行适配：** 默认 `[.ratio(0.2), .ratio(0.4), .ratio(0.6), .ratio(0.8), .ratio(1.0)]`（`minCount = 1, maxCount = 5`）。`TradeBoxView` 挂载于 `TrainingView` 活跃面板 `overlay(alignment: .bottom)`（含横屏双屏与 iPad 三列多宫格等窄面板）。档位行采用 `ViewThatFits(in: .horizontal)`：当 5 个不截断标签可放下时单行等宽排列；当面板过窄（如 5 个不同最长合法标签 `¥99,999,999`、`¥99,999,998`、`¥99,999,997`、`10,000,000股`、`9,999,900股`）时自动回退为**仅限该行的可辅助访问水平 `ScrollView(.horizontal, showsIndicators: false)`**（`fixedSize` 按钮完整展示精确标签，不省略成 `...`），以 `.clipped()` 限幅在面板宽度内。**单价、限额、预估与确认钮位于独立非滚动布局行；`zeroFillHint` 仅在触发时按需显示于独立非裁剪文本行，平时不预留空白占位，且出现时绝不遮挡或隐藏单价、确认钮或档位行。**
2. **金额与自定义比例计算语义（零容差精确十进制预算比较，保留旧默认路径）：**
   - **默认路径保留：** 配置等于 `.default`（或调用既有 `sharesForBuyTier` / `sharesForSellTier`）时，100% 沿用既有 `PositionTier` 计算与原标签，零改动既有 `TradeCalculator` 报价/佣金/比例方法与 `robustFloor`。
   - **自定义 `.amount(Double)` 语义：** 选定**方案 A（目标成交市值 + `maxBuyableShares` 钳位）**（相较方案 B 严格含费预算，方案 A 与既有 `sharesForBuyTier` 市值比口吻一致：`¥50,000 @ ¥10` 填入 `5,000` 股，同时经 `maxBuyableShares` 严保买不超现金）。
   - **零容差权威比较（不用任何 `ulp` 或 `1e-6` 上调窗口）：** 对自定义 `sharesForBuyPreset` / `sharesForSellPreset` 先守卫 `preset.isValid`、`price > 0 && price.isFinite` 及有限域边界（买再以 `maxLots = maxBuyableShares / 100` 限上界；非有限或超金融安全域如极小正价/极大值先经有限比率守卫返回 `0` 或卖出 `holding`）。在有限金融域内，用 Swift 最短往返转换 `Decimal(string: String(x))`（仅依赖 `Foundation.Decimal`，不引入新库，校验非 `nil` 且 `!isNaN`）构建精确十进制预算与整数手名义金额，再通过二分搜寻 `lots in 0...maxLots` 找到满足 `Decimal(lots * 100) * priceDec <= budgetDec` 的最大整手（卖出 `.ratio` 比较 `Decimal(lots * 100) <= Decimal(holding) * ratioDec`；卖出 `.amount` 先查 `Decimal(holding) * priceDec <= amountDec` 决定是否允许奇数持仓全清，否则按整手二分）。由此：**无任何向上容差**——`cash = 100_000.0.nextDown`（或 `99_999.9999`）@ `1%` / `price = 10` 严格返回 `0` 股，同时 `10_000 * 0.29` vs `1000 * 2.9` 与 `290` vs `1000 * 0.29` 等真实十进制等值精确匹配不误减手。
3. **编辑粒度、标签一致性与默认标签保留：**
   - **比例：** 编辑范围为整数 **`1% ... 100%`**（`1%` 步进，内部存 `Double(pct) / 100.0`，范围 `0.01...1.00`）。当整套配置等于 `.default` 时，`TradeBoxContent` 严格保留 `"1/5"`, `"2/5"`, `"3/5"`, `"4/5"`, `"全仓"`/`"清仓"`（中性词 `"满配"`/`"归零"`）；自定义配置下各比例按保存值精确渲染为 `"\(pct)%"`（`1.00` 仍渲染 `"全仓"`/`"清仓"` 或 `"满配"`/`"归零"`），确保展示值与保存值完全一致。
   - **金额：** 编辑范围为整数 **`100 ... 100_000_000` 元**（`1` 元整数粒度，`rounded()` 存整数元，禁用科学计数/十六进制/小数误差）。标签与保存值严格一致：整万显示 `"¥X万"`，其余整千且 `>= 10_000` 显示 `"¥X.X万"`，其余按千分位精确显示 `"¥12,345"`（不截断精度）；脱敏模式去 `"¥"`。
   - **股数：** 编辑范围为 **`100 ... 10_000_000` 股**，粒度为 **`100` 股整手**（`shares % 100 == 0`）；非整手输入在编辑器直接报错拒绝，不静默篡改；标签精确显示 `"500股"` / `"1,000股"`（脱敏 `"500份"` / `"1,000份"`）。
4. **重复项处理（明确双层规则）：**
   - **编辑提交层：** `SettingsPositionPresetsView` 校验是否存在规范化后相等的重复项；若重复则阻断保存并提示「存在重复快捷档，请修改后再保存」。
   - **持久化容错层：** `TradePositionPresetsConfig.normalized()` 与 `decodeTolerant` 对历史/外部脏 JSON 执行**保序去重**（保留首个合法规范化项），丢弃非法项后截断至 `5` 档；若为空则回退 `.default`（不误报 `dbCorrupted`）。
5. **数值安全与编辑器单飞回滚机制：**
   - `TradeCalculator` 计算前须守卫 `price > 0 && price.isFinite`、`preset.isValid` 及受控金融域（超出 `Decimal` 安全范围的极端值按有限比率上/下界提前返回 `0` 或 `holding`，绝不触发 `Decimal` 溢出或 `Int` trap）。
   - `SettingsPositionPresetsView` 复用项目既有单飞提交通道（`@MainActor @Observable` 编辑器提交控制器 + `isSubmitting` 排他锁，**同一时刻至多 1 次保存**），提交前检查 `settings.loadError == nil`（阻断态绝不触达 DAO），失败时展示错误、将草稿回滚至 `settings.settings.positionPresetsConfig`，重试可正常提交。
6. **UI 反馈：** 快捷档计算结果为 `0` 股时不禁用按钮，点击后置 `qty = 0` 并按需展示非裁剪内联提示（如 `"当前不足 1 手（100 股）"`，脱敏后 `"可用不足 100 份"`），`confirm` 保持禁用；`−100`/`+100`/键盘编辑时清除该提示。

---

## Review Focus

1. **自定义边界与零容差十进制整手精度：** 自定义预设禁用任何向上容差（含 `1e-6` 与 `8 * ulp`），改用受界校验的 `Decimal(string: String(x))` 精确预算比较 + 非法预设拒绝，覆盖 `100_000.0.nextDown` / `99_999.9999 @ 1% / ¥10 -> 0`、精确整手 `100`、十进制等值 `10_000 * 0.29 / 2.9 -> 1000`、`amount = 290 @ ¥0.29 -> 1000` 及印花税+佣金卖出边界（Task 2）。
2. **极端/非有限值防崩溃与溢出守卫：** `.nan`、`±.infinity`、`Double.greatestFiniteMagnitude`、极小正价 `Double.leastNonzeroMagnitude` 必须在转换与整手计算前安全返回 `0`（或卖出返 `holding`）（Task 2）。
3. **窄面板单行适配与无遮挡：** 在最窄支持面板（横屏双屏半屏、iPad 三列网格）下以 5 个不同最长合法标签实测水平可滚动不裁字，并在低现金买不足 1 手或小持仓（如 `holding = 50` 点 `50%`）零股态下实测 `zeroFillHint` 与单价/确认/行均可见（Task 5 & §A.4）。
4. **编辑器单飞保存失败恢复与拦截：** 经实际编辑器提交路径验证并发单飞阻断、写失败回滚草稿 + 报错 + 重载不变 + 重试成功，以及 `loadError != nil` 时不触达 DAO；`SettingsPanel.swift` 保持 `< 500` 行及 `TrainingViewShellSourceGuardTests` 全绿（Task 6）。
5. **默认标签与隐身皮肤穷举：** `.default` 100% 保留原 5 档标签与行为；4 皮肤 × 2 脱敏模式 × 3 种预设全枚举单测零红绿/敏感词泄露（Task 3）。

---

## 文件清单

- **Create:**
  - `ios/Contracts/Sources/KlineTrainerContracts/Models/TradePositionPreset.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsPositionPresetsView.swift`（含 `SettingsPositionPresetsEntryRow` 与输入校验纯函数）
  - `ios/Contracts/Tests/KlineTrainerContractsTests/Models/TradePositionPresetTests.swift`
  - `ios/Contracts/Tests/KlineTrainerPersistenceTests/SettingsDAOPositionPresetsTests.swift`
- **Modify:**
  - `ios/Contracts/Sources/KlineTrainerContracts/TradeCalculator.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/DisplayTextSanitizer.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/TradeBoxContent.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/TradeBoxView.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/AppSettings.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsRoute.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsPanel.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsPanelContent.swift`
  - `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView.swift`
  - `ios/Contracts/Sources/KlineTrainerPersistence/Internal/SettingsDAOImpl.swift`
  - `ios/Contracts/Tests/KlineTrainerContractsTests/TradeCalculatorTests.swift`
  - `ios/Contracts/Tests/KlineTrainerContractsTests/UI/DisplayTextSanitizerTests.swift`
  - `ios/Contracts/Tests/KlineTrainerContractsTests/UI/TradeBoxContentTests.swift`
  - `ios/Contracts/Tests/KlineTrainerContractsTests/UI/SettingsPanelContentTests.swift`
  - `ios/Contracts/Tests/KlineTrainerContractsTests/UI/SettingsPositionPresetsViewTests.swift`（New，测试编辑器真实提交流程、单飞排他与失败回滚）

---

### Task 1: `TradePositionPreset` 模型、去重校验与容错编解码

**Files:**
- Create: `ios/Contracts/Sources/KlineTrainerContracts/Models/TradePositionPreset.swift`
- Test: `ios/Contracts/Tests/KlineTrainerContractsTests/Models/TradePositionPresetTests.swift`

**Interfaces:**
- Produces: `TradePositionPresetKind`, `TradePositionPreset` (`.ratio(Double)`, `.amount(Double)`, `.shares(Int)`, `var isValid: Bool`), `TradePositionPresetsConfig` (`static let default`, `static let minCount = 1`, `static let maxCount = 5`, `func normalized() -> Self`, `func encodeJSONString() -> String?`, `static func decodeTolerant(from raw: String?) -> Self`)

- [ ] **Step 1: Write the failing test**
在 `TradePositionPresetTests.swift` 编写测试：
  - 验证 `.default.presets == [.ratio(0.2), .ratio(0.4), .ratio(0.6), .ratio(0.8), .ratio(1.0)]`；
  - 验证 `normalized()`：比例取整到 `1%...100%`、金额取整到 `100...100_000_000`、股数拒绝非 `100` 整数倍与越界、`NaN`/`±inf`/负数丢弃、**保序去重**、超 5 项截断、空数组回退 `.default`；
  - 验证 `decodeTolerant(from:)` 处理 `nil`、坏 JSON、未知 `kind` 与混合有效项。

- [ ] **Step 2: Run test to verify it fails**
Run: `swift test --package-path ios/Contracts --disable-sandbox --filter TradePositionPresetTests`
Expected: FAIL

- [ ] **Step 3: Implement `TradePositionPreset.swift`**
使用显式 `{ "kind": ..., "value": ... }` 编码结构实现 `TradePositionPreset`（`isValid` 校验：`.ratio` 有限且在 `0.01...1.00`、`.amount` 为 `100...100_000_000` 整数元、`.shares` 为 `100...10_000_000` 且 `100` 整手）与 `TradePositionPresetsConfig`（含 `isDefault` 判断、`normalized()` 范围归一化/非法丢弃/保序去重及截断兜底）。

- [ ] **Step 4: Run test to verify it passes**
Run: `swift test --package-path ios/Contracts --disable-sandbox --filter TradePositionPresetTests`
Expected: PASS

- [ ] **Step 5: Commit**
`git add ios/Contracts/Sources/KlineTrainerContracts/Models/TradePositionPreset.swift ios/Contracts/Tests/KlineTrainerContractsTests/Models/TradePositionPresetTests.swift`

---

### Task 2: `TradeCalculator` 快捷仓位计算与边界测试

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TradeCalculator.swift`
- Test: `ios/Contracts/Tests/KlineTrainerContractsTests/TradeCalculatorTests.swift`

**Interfaces:**
- Consumes: `TradePositionPreset`, `FeeSnapshot`, 既有 `maxBuyableShares`, `quoteBuy`, `quoteSell`, `shareLotSize`（**既有方法签名与实现——含 `robustFloor`、`sharesForBuyTier`、`sharesForSellTier`——零修改**）
- Produces:
  - `public static func sharesForBuyPreset(cash: Double, price: Double, preset: TradePositionPreset, fees: FeeSnapshot) -> Int`
  - `public static func sharesForSellPreset(holding: Int, price: Double, preset: TradePositionPreset) -> Int`

- [ ] **Step 1: Write the failing test**
在 `TradeCalculatorTests.swift` 新增测试（不弱化既有测试）：
  - `sharesForBuyPreset`：合法比例/整数金额（`>= 100`）对齐精确整手并受 `maxBuyableShares` 钳位（`cash = 1005` vs `1004.99` @ `price = 10`, `min5 = true`）；
  - **零容差边界与十进制等值：** 精确整手 `cash = 100_000, .ratio(0.01), price = 10 -> 100`、`amount = 1000, price = 10 -> 100`；十进制等值不误截断 `cash = 10_000, .ratio(0.29), price = 2.9 -> 1000`、`amount = 290, price = 0.29 -> 1000`；**严格零容差不超买**：`cash = 100_000.0.nextDown, .ratio(0.01), price = 10 -> 0`、`cash = 99_999.9999, .ratio(0.01), price = 10 -> 0`、`amount = 999, price = 10 -> 0`；
  - **拒绝非法预设：** `.ratio(0)` / `.ratio(-0.1)` / `.ratio(1.2)` / `.ratio(.nan)`、`.amount(0)` / `.amount(99)` / `.amount(999.5)` / `.amount(-100)`、`.shares(50)` / `.shares(150)` / `.shares(-100)` 均直接返回 `0`；
  - `sharesForSellPreset`：比例/金额/股数整手截断，奇股 `holding = 150` 时 `100%` / `200股` / `amount = 1500 @ ¥10` 返 `150`，而 `amount = 1499 @ ¥10` 返 `100` 不整清；
  - 极端/非有限值防 trap：`.nan`、`±.infinity`、`Double.greatestFiniteMagnitude`、`Double.leastNonzeroMagnitude` 均安全返回 `0`（或合法 `holding`）；
  - 显式 `quoteSell` 联动边界：用 `sharesForSellPreset` 输出喂给 `quoteSell`，校验 `0.05%` 印花税 + 佣金（含最低 5 元）扣减及 `cash + proceeds < 0` 拦截。

- [ ] **Step 2: Run test to verify it fails**
Run: `swift test --package-path ios/Contracts --disable-sandbox --filter TradeCalculatorTests`
Expected: FAIL

- [ ] **Step 3: Implement `sharesForBuyPreset`, `sharesForSellPreset` & bounded canonical `Decimal` helper**
新增私有辅助（`canonicalDecimal(_:)` + 整数整手二分比较 `Decimal(lots * 100) * priceDec <= budgetDec`），先守卫 `preset.isValid` 与有限域边界后再算，零容差且完全不动既有报价、`robustFloor` 与 `sharesForBuyTier`/`sharesForSellTier`。

- [ ] **Step 4: Run test to verify it passes**
Run: `swift test --package-path ios/Contracts --disable-sandbox --filter TradeCalculatorTests`
Expected: PASS

- [ ] **Step 5: Commit**
`git add ios/Contracts/Sources/KlineTrainerContracts/TradeCalculator.swift ios/Contracts/Tests/KlineTrainerContractsTests/TradeCalculatorTests.swift`

---

### Task 3: `DisplayTextSanitizer` 与 `TradeBoxContent` 脱敏、默认标签与零股反馈

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/DisplayTextSanitizer.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/TradeBoxContent.swift`
- Test: `ios/Contracts/Tests/KlineTrainerContractsTests/UI/DisplayTextSanitizerTests.swift`
- Test: `ios/Contracts/Tests/KlineTrainerContractsTests/UI/TradeBoxContentTests.swift`

**Interfaces:**
- Consumes: `TradePositionPreset`, `TradePositionPresetsConfig`, `TradeCalculator.sharesForBuyPreset/SellPreset`
- Produces:
  - `DisplayTextSanitizer.positionPresetLabel(_ preset: TradePositionPreset, isBuy: Bool, usesDefaultFractionLabels: Bool) -> String`
  - `DisplayTextSanitizer.positionPresetZeroFillHint(isBuy: Bool) -> String`
  - `TradeBoxContent.PresetFillItem: Equatable, Sendable, Identifiable`
  - `TradeBoxContent.init(..., positionPresets: TradePositionPresetsConfig = .default)`
  - `TradeBoxContent.presetItems: [PresetFillItem]`, `func fillShares(_ preset: TradePositionPreset) -> Int`, `func zeroFillHint(for item: PresetFillItem) -> String?`

- [ ] **Step 1: Write the failing test**
  - 在 `DisplayTextSanitizerTests.swift` 穷举测试 4 套皮肤 × 2 档脱敏模式 × 默认 5 档（严格保留 `"1/5"..."4/5"`、`"全仓"/"清仓"`、`"满配"/"归零"`）与自定义比例/金额/股数（如 `25%`, `¥1万`, `¥1.5万`, `¥12,345`, `500股`），断言中性模式下零 `¥`/`股`/`全仓`/`清仓`，且显示值与保存值精度一致；
  - 在 `TradeBoxContentTests.swift` 验证 `.default` 完全保留旧 `tierLabels`/`fillShares` 行为；自定义配置下 `presetItems` 计算与 `limitShares`/`confirmEnabled` 一致；`shares == 0` 返回非空提示且 `confirmEnabled == false`。

- [ ] **Step 2: Run test to verify it fails**
Run: `swift test --package-path ios/Contracts --disable-sandbox --filter "DisplayTextSanitizerTests|TradeBoxContentTests"`
Expected: FAIL

- [ ] **Step 3: Implement `DisplayTextSanitizer` & `TradeBoxContent` extensions**
`positionPresets == .default` 时 `TradeBoxContent.fillShares(_ preset:)` 与 `presetItems` 直接委托既有 `sharesForBuyTier` / `sharesForSellTier` 与 `tierLabels`，100% 保留默认路径与老标签；自定义配置走 `sharesForBuyPreset` / `sharesForSellPreset` 与决议 3 精确标签。

- [ ] **Step 4: Run test to verify it passes**
Run: `swift test --package-path ios/Contracts --disable-sandbox --filter "DisplayTextSanitizerTests|TradeBoxContentTests"`
Expected: PASS

- [ ] **Step 5: Commit**
`git add ios/Contracts/Sources/KlineTrainerContracts/UI/DisplayTextSanitizer.swift ios/Contracts/Sources/KlineTrainerContracts/UI/TradeBoxContent.swift ios/Contracts/Tests/KlineTrainerContractsTests/UI/DisplayTextSanitizerTests.swift ios/Contracts/Tests/KlineTrainerContractsTests/UI/TradeBoxContentTests.swift`

---

### Task 4: `AppSettings` 与 `SettingsDAOImpl` 持久化 Wiring

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/AppSettings.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/Internal/SettingsDAOImpl.swift`
- Create: `ios/Contracts/Tests/KlineTrainerPersistenceTests/SettingsDAOPositionPresetsTests.swift`

**Interfaces:**
- Produces: `AppSettings.positionPresetsConfig: TradePositionPresetsConfig`（默认 `.default`，`init` 调用 `.normalized()`）；`SettingsDAOImpl` 键 `"position_presets_config"`。

- [ ] **Step 1: Write the failing test**
在 `SettingsDAOPositionPresetsTests.swift` 使用真实 SQLite `AppDatabase` + `SettingsStore` 测试：缺键回退 `.default`、自定义保存与重读一致、恢复 `.default` 自动删键、脏 JSON 容错加载不抛 `dbCorrupted`、`repairAllToDefaults` 清除该键、`SettingsStore.update` 抛错时内存 `settings` 原封保留。

- [ ] **Step 2: Run test to verify it fails**
Run: `swift test --package-path ios/Contracts --disable-sandbox --filter SettingsDAOPositionPresetsTests`
Expected: FAIL

- [ ] **Step 3: Wire `AppSettings` & `SettingsDAOImpl`**
在 `AppSettings.swift` 与 `SettingsDAOImpl.swift` 接入 `positionPresetsConfig`（走既有 `saveDefaultableJSONSetting` 与 `deleteSettingsKeys`），不改迁移表与 `CONTRACT_VERSION`。

- [ ] **Step 4: Run test to verify it passes**
Run: `swift test --package-path ios/Contracts --disable-sandbox --filter SettingsDAOPositionPresetsTests`
Expected: PASS

- [ ] **Step 5: Commit**
`git add ios/Contracts/Sources/KlineTrainerContracts/AppSettings.swift ios/Contracts/Sources/KlineTrainerPersistence/Internal/SettingsDAOImpl.swift ios/Contracts/Tests/KlineTrainerPersistenceTests/SettingsDAOPositionPresetsTests.swift`

---

### Task 5: `TradeBoxView` 渲染、零股反馈与 `TrainingView` 接线

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/TradeBoxView.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView.swift`
- Test: `ios/Contracts/Tests/KlineTrainerContractsTests/UI/TradeBoxContentTests.swift`（补充连续切换填入 + 零股提示清除逻辑验证）

- [ ] **Step 1: Write the failing test**
在 `TradeBoxContentTests.swift` 补充验证：从零股提示态切换到有效快捷档或手动输入有效股数时，`zeroFillHint` 为 `nil` 且不改变 `confirm` 前的手动确认原则；验证 5 个不同最长合法标签（`¥99,999,999`、`¥99,999,998`、`¥99,999,997`、`10,000,000股`、`9,999,900股`）的 `presetItems` 生成，并在对应低资金买入态（`cash = 500, price = 10`）或小持仓卖出态（`holding = 50` 含比例档 `50%`）下验证 `zeroFillHint` 触发与可确认状态分离。

- [ ] **Step 2: Run test to verify it fails**
Run: `swift test --package-path ios/Contracts --disable-sandbox --filter TradeBoxContentTests`
Expected: FAIL

- [ ] **Step 3: Update `TradeBoxView.swift` & `TrainingView.swift`**
  - `TradeBoxView` 接入 `positionPresets: TradePositionPresetsConfig = .default`，在 `portraitBody` 与 `compactLandscapeBody` 将快捷行替换为基于 `ViewThatFits(in: .horizontal)` 的自适应单行控件：放得下时等宽单行展示 `live.presetItems`；窄面板放不下时自动切为 `ScrollView(.horizontal, showsIndicators: false)` 内单行不截断按钮（支持辅助功能横向滚达全部 5 档，`.clipped()` 限幅不撑破面板）。
  - 点击档位仅 `setQty(item.shares)` 并按需更新 `zeroFillHint`（`zeroFillHint == nil` 时不渲染占位空间），绝不调用 `onConfirm`；单价、限额、预估与确认钮布局独立保护，不因长标签或提示行隐藏。
  - `TrainingView.swift` 向 `TradeBoxView` 传入 `positionPresets: lifecycle.coordinator.settings.settings.positionPresetsConfig`；不改 `TrainingView.init`、`TradeConfirmGuard.apply` 及 `TradeActionBar.swift`。

- [ ] **Step 4: Run test to verify it passes（含 `TrainingViewShellSourceGuardTests`）**
Run: `swift test --package-path ios/Contracts --disable-sandbox --filter "TradeBoxContentTests|TrainingViewShellSourceGuardTests"`
Expected: PASS

- [ ] **Step 5: Commit**
`git add ios/Contracts/Sources/KlineTrainerContracts/UI/TradeBoxView.swift ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView.swift ios/Contracts/Tests/KlineTrainerContractsTests/UI/TradeBoxContentTests.swift`

---

### Task 6: `SettingsRoute`、`SettingsPanel` 与 `SettingsPositionPresetsView` 设置编辑及单飞回滚

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsRoute.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsPanel.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsPanelContent.swift`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsPositionPresetsView.swift`
- Test: `ios/Contracts/Tests/KlineTrainerContractsTests/UI/SettingsPanelContentTests.swift`
- Create Test: `ios/Contracts/Tests/KlineTrainerContractsTests/UI/SettingsPositionPresetsViewTests.swift`

**Interfaces:**
- Consumes: `SettingsStore.update`, `SettingsStore.loadError`, `TradePositionPresetsConfig`, `DisplayTextSanitizer`
- Produces: `SettingsRoute.positionPresets`, `SettingsPositionPresetsEntryRow`, `PositionPresetsEditorController`（单飞提交、失败回滚与 `loadError` 守卫）, `SettingsPositionPresetsView`, `SettingsPanelContent.positionPresetsSummary(for:)` 与输入校验纯函数

- [ ] **Step 1: Write the failing test**
  - 在 `SettingsPanelContentTests.swift` 增加：`positionPresetsSummary` 默认显示 `"默认 5 档"`、自定义显示 `"自定义 N 档"`；比例/金额/股数文本解析与粒度校验（`1...100` 整数 `%`、`100...100_000_000` 整数元、`100` 整手股数、拒非整手/小数/越界/科学计数）及重复档位报错。
  - 在 `SettingsPositionPresetsViewTests.swift`（采用 `LockedGatedSettingsDAO` / `StubSettingsDAO`）经**实际编辑器提交路径** `PositionPresetsEditorController` 测试：
    1. **单飞互斥：** 首笔保存门控挂起期间，重入保存被 `isSubmitting` 阻断，避免乱序覆盖更新后草稿；
    2. **确定性写失败恢复：** 初始持久化配置 `A` → 编辑草稿为 `B` → 触发实际保存且 DAO 抛错 → 断言暴露失败提示、`draft` 立即回滚为 `A`、`store.settings.positionPresetsConfig == A` 且 `try dao.loadSettings().positionPresetsConfig == A`；
    3. **失败后重试成功：** 清除 DAO 故障 → 改草稿为 `C` 并触发保存 → 断言成功、`draft == C`、`store == C`、`dao == C` 且错误清除；
    4. **阻断加载态保护：** `SettingsStore` 初始化 `loadError != nil` 时触发实际保存 → 报错提示且 `dao.saveSettings` 调用计数严格为 `0`。

- [ ] **Step 2: Run test to verify it fails**
Run: `swift test --package-path ios/Contracts --disable-sandbox --filter "SettingsPanelContentTests|SettingsPositionPresetsViewTests"`
Expected: FAIL

- [ ] **Step 3: Implement `SettingsRoute`, `SettingsPanel`, `SettingsPanelContent`, `SettingsPositionPresetsView`**
  - `SettingsRoute` 加 `case positionPresets`。
  - `SettingsPanel.swift` 仅在 `tradingAndCapitalSection` 插入 `NavigationLink(value: SettingsRoute.positionPresets) { SettingsPositionPresetsEntryRow(settings: dependencies.settings) }` 并在 `destinationView` 加 `case .positionPresets`（确保文件 `< 500` 行，不改 `Dependencies` / `Actions` 签名）。
  - `SettingsPositionPresetsView`（`< 500` 行，遵守安全 `Binding` 守卫）与 `PositionPresetsEditorController` 支持 `1...5` 档增删改与「恢复默认 5 档」；按钮提交统一走单飞 `saveDraft()` / `resetToDefault()`，保存期间禁用重复提交，`loadError != nil` 禁用写操作，失败即回滚草稿并弹错，重试可恢复。

- [ ] **Step 4: Run tests to verify pass（含全部 Settings 源码守卫）**
Run: `swift test --package-path ios/Contracts --disable-sandbox --filter "SettingsPanelContentTests|SettingsPositionPresetsViewTests|SettingsDrawingDefaultsSourceGuardTests|SettingsChartIndicatorsSourceGuardTests|SettingsServerViewSourceGuardTests"`
Expected: PASS

- [ ] **Step 5: Commit**
`git add ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsRoute.swift ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsPanel.swift ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsPanelContent.swift ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsPositionPresetsView.swift ios/Contracts/Tests/KlineTrainerContractsTests/UI/SettingsPanelContentTests.swift ios/Contracts/Tests/KlineTrainerContractsTests/UI/SettingsPositionPresetsViewTests.swift`

---

## 验证与门禁（沿用 WP-A8 范式）

### A. 开发期自动化与独立审查门禁（执行器按序运行）

1. **Host SwiftPM：** `swift test --package-path ios/Contracts --disable-sandbox`（全绿，且 `ios/Contracts/Sources/` **0 编译警告**）。
2. **冷态 Mac Catalyst + 绑定结果门禁：**
   - 在仓库根目录分配唯一绝对路径 `<catalyst-dd>`、`<catalyst-xcresult>`、`<catalyst-log>`，运行 `(cd ios/Contracts && set -o pipefail && xcodebuild test -scheme KlineTrainerContracts-Package -destination 'platform=macOS,variant=Mac Catalyst' -only-testing:KlineTrainerContractsTests -derivedDataPath "<catalyst-dd>" -resultBundlePath "<catalyst-xcresult>" 2>&1 | tee "<catalyst-log>")`。
   - 运行 `env -u CATALYST_RESULT_TESTS_SCRIPT -u UIKIT_EXPECTED_TESTS_SCRIPT -u CATALYST_TOTAL_BASELINE_FILE CATALYST_RESULT_BUNDLE="<catalyst-xcresult>" bash .github/scripts/catalyst-result-tests.sh "<catalyst-log>"` 与 `python3 .github/scripts/uikit-expected-tests.py`。
   - **若测试总数或 UIKit 数变化：** 同步更新全部 **6 个基线/夹具文件**（`.github/scripts/catalyst-gate.test.sh`、`.github/scripts/catalyst-total-baseline.txt`、`.github/scripts/catalyst-uikit-baseline.txt`、`.github/scripts/fixtures/all-passed.tests.json`、`.github/scripts/fixtures/pass-main-current.log`、`docs/superpowers/acceptance/2026-09-01-finalize-alert-truthful-exit.md`，夹具保留真实节点并脱敏机器标识）。
   - 无论计数是否变化，均分别执行实机门禁 `env -u CATALYST_RESULT_TESTS_SCRIPT -u UIKIT_EXPECTED_TESTS_SCRIPT -u CATALYST_TOTAL_BASELINE_FILE CATALYST_RESULT_BUNDLE="<catalyst-xcresult>" bash .github/scripts/catalyst-gate.sh "<catalyst-log>"`（`GATE PASS`），并在**字节一致的归档/干净环境**独立执行 `env -u CATALYST_RESULT_BUNDLE -u CATALYST_RESULT_TESTS_SCRIPT -u UIKIT_EXPECTED_TESTS_SCRIPT -u CATALYST_TOTAL_BASELINE_FILE bash .github/scripts/catalyst-gate.test.sh`（`0` failed）。
3. **增量质量与 Diff 检查：** `scripts/quality-check.sh --incremental --swift --shell --base origin/main --enforce-mode lint`、`git diff --stat origin/main`、`git diff --check origin/main`。
4. **iOS Simulator 构建与无用户数据实证：**
   - `xcodebuild build -project ios/KlineTrainer/KlineTrainer.xcodeproj -scheme KlineTrainer -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO`（`Sources/` 0 警告）。
   - 在**临时孤立 SHA 归档**内运行临时 XCUITest 与无用户隐私数据的测试夹具截屏（不在主工作区或 PR 提交任何永久 XCUITest 工程/工具）：以预算可控的**代表性路径**覆盖 iPhone 竖屏、iPhone 紧凑横屏双屏、iPad 三列多宫格/弹窗与 4 套皮肤 × 2 种脱敏模式；**必须包含最窄受支持面板宽度下 5 个不同最长合法标签（`¥99,999,999`、`¥99,999,998`、`¥99,999,997`、`10,000,000股`、`9,999,900股`）的正常填入态及低资金/小持仓（如 `holding = 50` 点 `50%`）`zeroFillHint` 态的渲染与辅助功能横向滚动实证，确认单价、确认钮与按需提示行互不遮挡/隐藏**，以及默认 5 档、自定义混合档保存与重启恢复、点击填入不成交、手动改数确认链路。
5. **强制独立门禁与合并要求：**
   - 编码前：**独立 L2 Plan Review `PASS`**；
   - 交付前：**独立 Product Experience Review（视觉与交互）`PASS`** + **独立 L2 Pre-PR Review `PASS`**；
   - PR 正文包含**非程序员可执行中文验收清单**，并满足 GitHub CI 全绿与服务端保护后合入。

### B. 最终产品真机验收清单（不可由模拟器证据替代）

- [ ] **默认回归：** 未修改设置时，买卖框仍显示 `1/5, 2/5, 3/5, 4/5, 全仓/清仓`，原有佣金、初始资金与下单确认流程无变化。
- [ ] **设置编辑、重复拦截与重启恢复：** 在「设置 → 交易与资金 → 仓位快捷档」配置比例（如 `25%`）、金额（如 `50000` 元）、股数（如 `500` 股），输入重复或非整手股数时有清晰提示；杀掉 App 重启后配置仍在。
- [ ] **快捷填入不成交与手动改数：** 局内点选快捷档仅填入数量框，不会直接成交；点击 `−100`/`+100` 或键盘修改后再点确认才下单。
- [ ] **整手、不超支与零股提示：** 金额/股数超可用资金时自动钳位；不足 1 手时点击档位显示「不足 1 手」提示且确认钮保持禁用；奇数持仓点「清仓」或足额卖出档可全清。
- [ ] **皮肤与脱敏及版面：** 隐身皮肤 + 中性术语下无 `¥`/`股`/`全仓`/`清仓` 及红绿泄露；iPhone 横竖屏双屏与 iPad 多宫格窄面板下快捷档单行完整可读（超宽时支持横向滚动），单价、确认钮与零股提示均不被遮挡。
