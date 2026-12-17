# WP-A9 自定义仓位快捷档（比例 / 金额 / 股数）实施计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use `superpowers:subagent-driven-development` or `superpowers:executing-plans` to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**目标：** 在保留默认 5 档、既有交易/佣金计算与手动确认下单路径的前提下，支持自定义「比例 / 金额 / 股数」仓位快捷档并接入设置持久化与买卖框填入。

**架构：** 在 `KlineTrainerContracts` 新增 `TradePositionPreset` / `TradePositionPresetsConfig`，扩展 `TradeCalculator`、`DisplayTextSanitizer`、`TradeBoxContent`、`TradeBoxView` 与 `SettingsPositionPresetsView`；在 `AppSettings` + `SettingsDAOImpl` 复用 `settings` 键值表持久化（`decodeTolerant` 容错、默认删键），由 `SettingsRoute` / `SettingsPanel`（拆出独立 `EntryRow` 以严守 `< 500` 行源码守卫）挂载编辑页，并在 `TrainingView` 将持久化配置注入 `TradeBoxView`。

**技术栈：** Swift 6 / SwiftUI / GRDB (`ios/Contracts` + `ios/KlineTrainer.xcodeproj`, iOS 17.6+ & Mac Catalyst)，Swift Testing / XCTest / Mac Catalyst / iOS Simulator。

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

1. **档位容量（`1...5` 档，默认 5 档）：** 备选 A 为无限横向滚动，备选 B 为 `1...5` 档单行按钮条。选定 B（`minCount = 1, maxCount = 5`），确保 iPhone 竖屏与 `compactLandscapeBody` 单行不增高、不遮图；默认值为 `[.ratio(0.2), .ratio(0.4), .ratio(0.6), .ratio(0.8), .ratio(1.0)]`。
2. **金额档位（`.amount(Double)`）语义：**
   - **方案 A（目标成交市值 + `maxBuyableShares` 钳位）：** 买入以 `amount / price` 向下取 `100` 股整手，再钳位至 `maxBuyableShares(cash: cash, price: price, fees: fees)`。
   - **方案 B（严格含费预算）：** `maxBuyableShares(cash: min(amount, cash), price: price, fees: fees)`。
   - **选定方案 A：** 与既有 `sharesForBuyTier`（`cash * ratio / price` 整手截断 + `limitShares` 钳位）口径一致，`¥50,000 @ ¥10.00` 填入 `5,000` 股而非因 ¥5 佣金缩水至 `4,900` 股，同时 `maxBuyableShares` 保证可用现金临界时绝不超支。卖出按 `amount / price` 向下取整手并钳位至 `holding`（若 `amount / price >= Double(holding)` 且 `holding > 0` 则返 `holding` 允许清仓）。
3. **编辑粒度、标签一致性与默认标签保留：**
   - **比例：** 编辑范围为整数 **`1% ... 100%`**（`1%` 步进，内部存 `Double(pct) / 100.0`，范围 `0.01...1.00`）。当整套配置等于 `.default` 时，`TradeBoxContent` 严格保留 `"1/5"`, `"2/5"`, `"3/5"`, `"4/5"`, `"全仓"`/`"清仓"`（中性词 `"满配"`/`"归零"`）；自定义配置下各比例按保存值精确渲染为 `"\(pct)%"`（`1.00` 仍渲染 `"全仓"`/`"清仓"` 或 `"满配"`/`"归零"`），确保展示值与保存值完全一致。
   - **金额：** 编辑范围为整数 **`100 ... 100_000_000` 元**（`1` 元整数粒度，`rounded()` 存整数元，禁用科学计数/十六进制/小数误差）。标签与保存值严格一致：整万显示 `"¥X万"`，其余整千且 `>= 10_000` 显示 `"¥X.X万"`，其余按千分位精确显示 `"¥12,345"`（不截断精度）；脱敏模式去 `"¥"`。
   - **股数：** 编辑范围为 **`100 ... 10_000_000` 股**，粒度为 **`100` 股整手**（`shares % 100 == 0`）；非整手输入在编辑器直接报错拒绝，不静默篡改；标签精确显示 `"500股"` / `"1,000股"`（脱敏 `"500份"` / `"1,000份"`）。
4. **重复项处理（明确双层规则）：**
   - **编辑提交层：** `SettingsPositionPresetsView` 校验是否存在规范化后相等的重复项；若重复则阻断保存并提示「存在重复快捷档，请修改后再保存」。
   - **持久化容错层：** `TradePositionPresetsConfig.normalized()` 与 `decodeTolerant` 对历史/外部脏 JSON 执行**保序去重**（保留首个合法规范化项），丢弃非法项后截断至 `5` 档；若为空则回退 `.default`（不误报 `dbCorrupted`）。
5. **数值安全（`robustFloor` 前置防 Trap 守卫）：** `TradeCalculator` 计算 `quotient` 后，调用 `robustFloor` 前必须先校验 `price > 0 && price.isFinite`、`quotient.isFinite && quotient >= 0 && quotient < Double(Int.max)`（卖出若 `quotient >= Double(holding)` 直接返 `holding`，绕开无谓大数转 `Int` trap）。
6. **UI 反馈：** 快捷档计算结果为 `0` 股时不禁用按钮，点击后置 `qty = 0` 并展示内联轻量提示（如 `"当前不足 1 手（100 股）"`，脱敏后 `"可用不足 100 份"`），`confirm` 保持禁用；`−100`/`+100`/键盘编辑时清除该提示。

---

## Review Focus

1. **卖出印花税 + 佣金边界与整手阈值精度：** 高费率/最低 5 元佣金 + `0.05%` 印花税下，`quoteSell` 净现金负值拦截；`999.99 / 10.00 -> 0` vs `1000.00 / 10.00 -> 100` 及浮点下溢（如 `3000.0 / 3.0`）整手精度（Task 2）。
2. **`robustFloor` 极端/非有限值防崩溃：** `.nan`、`±.infinity`、`Double.greatestFiniteMagnitude`、极小正价 `Double.leastNonzeroMagnitude` 必须在转 `Int` 前安全返回 `0`（或卖出返 `holding`）（Task 2）。
3. **编辑粒度、标签一致与重复/脏数据：** 保存值与标签无精度丢失、默认 5 档原标签保留、编辑重复拦截 vs `decodeTolerant` 保序去重与空列表兜底（Task 1, Task 3, Task 6）。
4. **设置保存失败回滚与源码守卫：** `SettingsStore.update` 抛错或 `loadError != nil` 时草稿回滚且内存不污染；`SettingsPanel.swift` 保持 `< 500` 行及 `TrainingViewShellSourceGuardTests` 全绿（Task 4, Task 5, Task 6）。
5. **隐身皮肤与脱敏穷举：** 4 皮肤 × 2 脱敏模式 × 3 种预设全枚举纯单测，确保零红绿泄露、零 `¥`/`股`/`全仓`/`清仓` 泄露（Task 3）。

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

---

### Task 1: `TradePositionPreset` 模型、去重校验与容错编解码

**Files:**
- Create: `ios/Contracts/Sources/KlineTrainerContracts/Models/TradePositionPreset.swift`
- Test: `ios/Contracts/Tests/KlineTrainerContractsTests/Models/TradePositionPresetTests.swift`

**Interfaces:**
- Produces: `TradePositionPresetKind`, `TradePositionPreset` (`.ratio(Double)`, `.amount(Double)`, `.shares(Int)`), `TradePositionPresetsConfig` (`static let default`, `static let minCount = 1`, `static let maxCount = 5`, `func normalized() -> Self`, `func encodeJSONString() -> String?`, `static func decodeTolerant(from raw: String?) -> Self`)

- [ ] **Step 1: Write the failing test**
在 `TradePositionPresetTests.swift` 编写测试：
  - 验证 `.default.presets == [.ratio(0.2), .ratio(0.4), .ratio(0.6), .ratio(0.8), .ratio(1.0)]`；
  - 验证 `normalized()`：比例取整到 `1%...100%`、金额取整到 `100...100_000_000`、股数拒绝非 `100` 整数倍与越界、`NaN`/`±inf`/负数丢弃、**保序去重**、超 5 项截断、空数组回退 `.default`；
  - 验证 `decodeTolerant(from:)` 处理 `nil`、坏 JSON、未知 `kind` 与混合有效项。

- [ ] **Step 2: Run test to verify it fails**
Run: `swift test --package-path ios/Contracts --disable-sandbox --filter TradePositionPresetTests`
Expected: FAIL

- [ ] **Step 3: Implement `TradePositionPreset.swift`**
使用显式 `{ "kind": ..., "value": ... }` 编码结构实现 `TradePositionPreset` 与 `TradePositionPresetsConfig`（含 `isDefault` 判断、`normalized()` 保序去重及范围归一化）。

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
- Consumes: `TradePositionPreset`, `FeeSnapshot`, 既有 `maxBuyableShares`, `quoteBuy`, `quoteSell`, `robustFloor`, `shareLotSize`（**既有方法签名与实现零修改**）
- Produces:
  - `public static func sharesForBuyPreset(cash: Double, price: Double, preset: TradePositionPreset, fees: FeeSnapshot) -> Int`
  - `public static func sharesForSellPreset(holding: Int, price: Double, preset: TradePositionPreset) -> Int`

- [ ] **Step 1: Write the failing test**
在 `TradeCalculatorTests.swift` 新增测试（不弱化既有测试）：
  - `sharesForBuyPreset`：比例与既有 `sharesForBuyTier` 对齐且受 `maxBuyableShares` 钳位；金额方案 A 整手截断与买费临界钳位（`cash = 1005` vs `1004.99` @ `price = 10`, `min5 = true`）；整手阈值精度（`999.99 / 10.0 -> 0`、`1000.00 / 10.0 -> 100`、FP 下溢 `robustFloor` 边界）；
  - `sharesForSellPreset`：比例/金额/股数整手截断，奇股 `holding = 150` 时 `100%` / `200股` / 超持仓金额返 `150`；
  - 极端/非有限值防 trap：`.nan`、`±.infinity`、`Double.greatestFiniteMagnitude`、`Double.leastNonzeroMagnitude` 入 `sharesForBuyPreset`/`sharesForSellPreset` 均安全返回 `0`（或合法上限 `holding`），不崩溃；
  - 显式 `quoteSell` 联动边界：用 `sharesForSellPreset` 输出喂给 `quoteSell`，校验 `0.05%` 印花税 + 佣金（含最低 5 元触发）扣减，以及极低持仓市值导致 `cash + proceeds < 0` 时 `quoteSell` 返回 `.failure(.insufficientCash)`。

- [ ] **Step 2: Run test to verify it fails**
Run: `swift test --package-path ios/Contracts --disable-sandbox --filter TradeCalculatorTests`
Expected: FAIL

- [ ] **Step 3: Implement `sharesForBuyPreset` & `sharesForSellPreset`**
严格前置守卫 `isFinite` 与 `< Double(Int.max)` 后再调用 `robustFloor`，复用 `maxBuyableShares` 保证零超支；不动任何既有方法。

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
保留原 `fillShares(_ tier:)` / `tierLabels` 兼容调用；按决议 3 实现精确且与保存值一致的格式化与中性词映射。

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
在 `TradeBoxContentTests.swift` 补充验证：从零股提示态切换到有效快捷档或手动输入有效股数时，`zeroFillHint` 为 `nil` 且不改变 `confirm` 前的手动确认原则。

- [ ] **Step 2: Run test to verify it fails**
Run: `swift test --package-path ios/Contracts --disable-sandbox --filter TradeBoxContentTests`
Expected: FAIL

- [ ] **Step 3: Update `TradeBoxView.swift` & `TrainingView.swift`**
  - `TradeBoxView` 接入 `positionPresets: TradePositionPresetsConfig = .default`，将 `portraitBody` 与 `compactLandscapeBody` 快捷行切换为 `live.presetItems`（保留单行紧凑排版与皮肤 `tint`），点击仅 `setQty(item.shares)` 并更新 `zeroFillHint`，绝不调用 `onConfirm`；手动增减或输入时清除 `zeroFillHint`。
  - `TrainingView.swift` 向 `TradeBoxView` 传入 `positionPresets: lifecycle.coordinator.settings.settings.positionPresetsConfig`；不改 `TrainingView.init`、`TradeConfirmGuard.apply` 及 `TradeActionBar.swift`。

- [ ] **Step 4: Run test to verify it passes（含 `TrainingViewShellSourceGuardTests`）**
Run: `swift test --package-path ios/Contracts --disable-sandbox --filter "TradeBoxContentTests|TrainingViewShellSourceGuardTests"`
Expected: PASS

- [ ] **Step 5: Commit**
`git add ios/Contracts/Sources/KlineTrainerContracts/UI/TradeBoxView.swift ios/Contracts/Sources/KlineTrainerContracts/UI/TrainingView.swift ios/Contracts/Tests/KlineTrainerContractsTests/UI/TradeBoxContentTests.swift`

---

### Task 6: `SettingsRoute`、`SettingsPanel` 与 `SettingsPositionPresetsView` 设置编辑及回滚

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsRoute.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsPanel.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsPanelContent.swift`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsPositionPresetsView.swift`
- Test: `ios/Contracts/Tests/KlineTrainerContractsTests/UI/SettingsPanelContentTests.swift`

**Interfaces:**
- Consumes: `SettingsStore.update`, `SettingsStore.loadError`, `TradePositionPresetsConfig`, `DisplayTextSanitizer`
- Produces: `SettingsRoute.positionPresets`, `SettingsPositionPresetsEntryRow`, `SettingsPositionPresetsView`, `SettingsPanelContent.positionPresetsSummary(for:)` 与输入校验纯函数

- [ ] **Step 1: Write the failing test**
在 `SettingsPanelContentTests.swift` 增加：
  - `positionPresetsSummary` 默认显示 `"默认 5 档"`，自定义显示 `"自定义 N 档"`；
  - 比例/金额/股数文本输入解析与粒度校验（`1...100` 整数 `%`、`100...100_000_000` 整数元、`100` 整手股数、拒非整手/小数/越界/科学计数）、重复档位检测返回明确报错且阻断保存。

- [ ] **Step 2: Run test to verify it fails**
Run: `swift test --package-path ios/Contracts --disable-sandbox --filter SettingsPanelContentTests`
Expected: FAIL

- [ ] **Step 3: Implement `SettingsRoute`, `SettingsPanel`, `SettingsPanelContent`, `SettingsPositionPresetsView`**
  - `SettingsRoute` 加 `case positionPresets`。
  - `SettingsPanel.swift` 仅在 `tradingAndCapitalSection` 插入 `NavigationLink(value: SettingsRoute.positionPresets) { SettingsPositionPresetsEntryRow(settings: dependencies.settings) }` 并在 `destinationView` 加 `case .positionPresets`（确保文件仍 `< 500` 行，不改 `Dependencies` / `Actions` 签名）。
  - `SettingsPositionPresetsView`（`< 500` 行，遵守安全 `Binding` 守卫规范）支持 `1...5` 档增删改与「恢复默认 5 档」；保存前校验粒度与无重复；若 `settings.loadError != nil` 或 `settings.update` 抛错，**将编辑草稿回滚至 `settings.settings.positionPresetsConfig`** 并提示错误 Toast。

- [ ] **Step 4: Run tests to verify pass（含全部 Settings 源码守卫）**
Run: `swift test --package-path ios/Contracts --disable-sandbox --filter "SettingsPanelContentTests|SettingsDrawingDefaultsSourceGuardTests|SettingsChartIndicatorsSourceGuardTests|SettingsServerViewSourceGuardTests"`
Expected: PASS

- [ ] **Step 5: Commit**
`git add ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsRoute.swift ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsPanel.swift ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsPanelContent.swift ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsPositionPresetsView.swift ios/Contracts/Tests/KlineTrainerContractsTests/UI/SettingsPanelContentTests.swift`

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
   - 在**临时孤立 SHA 归档**内运行临时 XCUITest 与无用户隐私数据的测试夹具截屏（不在主工作区或 PR 提交任何永久 XCUITest 工程/工具）：以预算可控的**代表性路径**覆盖 iPhone 竖屏、iPhone 紧凑横屏、iPad 弹窗与 4 套皮肤 × 2 种脱敏模式（默认 5 档、自定义混合档保存与重启恢复、点击填入不成交、手动改数确认、不足 1 手提示）。
5. **强制独立门禁与合并要求：**
   - 编码前：**独立 L2 Plan Review `PASS`**；
   - 交付前：**独立 Product Experience Review（视觉与交互）`PASS`** + **独立 L2 Pre-PR Review `PASS`**；
   - PR 正文包含**非程序员可执行中文验收清单**，并满足 GitHub CI 全绿与服务端保护后合入。

### B. 最终产品真机验收清单（不可由模拟器证据替代）

- [ ] **默认回归：** 未修改设置时，买卖框仍显示 `1/5, 2/5, 3/5, 4/5, 全仓/清仓`，原有佣金、初始资金与下单确认流程无变化。
- [ ] **设置编辑、重复拦截与重启恢复：** 在「设置 → 交易与资金 → 仓位快捷档」配置比例（如 `25%`）、金额（如 `50000` 元）、股数（如 `500` 股），输入重复或非整手股数时有清晰提示；杀掉 App 重启后配置仍在。
- [ ] **快捷填入不成交与手动改数：** 局内点选快捷档仅填入数量框，不会直接成交；点击 `−100`/`+100` 或键盘修改后再点确认才下单。
- [ ] **整手、不超支与零股提示：** 金额/股数超可用资金时自动钳位；不足 1 手时点击档位显示「不足 1 手」提示且确认钮保持禁用；奇数持仓点「清仓」或足额卖出档可全清。
- [ ] **皮肤与脱敏及版面：** 隐身皮肤 + 中性术语下无 `¥`/`股`/`全仓`/`清仓` 及红绿泄露；iPhone 横竖屏与 iPad 弹窗单行显示完整、无遮挡。
