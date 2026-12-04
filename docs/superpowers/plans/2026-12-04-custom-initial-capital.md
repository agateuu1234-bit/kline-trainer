# Custom Initial Capital Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Raise fresh-install default initial capital to 100 万元 (`1_000_000.0` 元), allow users to customize their initial capital (`1`~`10000` 万元) with "仅保存" or "保存并重置当前资金", and make "重置资金" restore rolling `totalCapital` to the user's configured `initialCapital` while preserving historical training records.

**Architecture:** Separate user-configured `initialCapital` (a preference stored under key `"initial_capital"` in SQLite `settings`) from rolling authoritative `totalCapital` (`"total_capital"`), strictly preserving R-plan-22-1 single-writer semantics (`saveSettings` persists `initial_capital` and never writes `total_capital`). `SettingsStore` serializes all mutations and resets through `pendingMutations`, exposes `updateInitialCapitalAndReset(to:)`, and `SettingsPanelContent` handles unit conversion (万元 ↔ 元), input validation, and dynamic formatting/copy.

**Tech Stack:** Swift 6, Swift Testing, XCTest, GRDB SQLite (`settings` KV table, no DDL changes), SwiftUI (`SettingsPanel`, `AppRootView`).

**Spec:** User-confirmed requirements on PR #2 (default `100` 万元 = `1_000_000.0` 元; input unit `万元` in `1...10000` 万元 = `10_000...100_000_000` 元; dual save actions "仅保存" and "保存并重置当前资金"; reset restores `initialCapital` and preserves history records).

## Global Constraints

- Default initial capital (`AppSettings.defaultTotalCapital`): `1_000_000` 元 (100 万元).
- Configurable range: `1...10000` 万元 (`10_000...100_000_000` 元), enforced by UI (`SettingsPanelContent.validateInitialCapitalWan`) for both "仅保存" and "保存并重置当前资金", and by `SettingsStore.updateInitialCapitalAndReset(to:)`. Persistence layer (`SettingsDAOImpl`, `InMemorySettingsDAO`) enforces `initialCapital.isFinite && initialCapital > 0` (`SettingsStore.update` stays generic for all preference fields).
- Zero SQLite DDL migration: `settings` is already a KV table (`key TEXT PRIMARY KEY, value TEXT NOT NULL`); `user_version` stays `8`.
- Do NOT modify CODEOWNERS-protected frozen spec files (`kline_trainer_modules_v1.4.md`, `kline_trainer_plan_v1.5.md`, `ios/sql/app_schema_v1.sql`).
- Preserve single-writer invariant on `total_capital` (R-plan-22-1): `saveSettings` persists `initial_capital` as a preference and MUST NOT write `total_capital`.
- Non-destructive reset copy rules: reset button/confirmation/editor messages must contain "保留" and must never contain "删除全部", "清空记录", or "不可撤销".
- Keep new Swift Testing `@Test` cases concise so Mac Catalyst total count stays within `.github/scripts/catalyst-total-baseline.txt` (`2216 ± 30`) and zero `#if canImport(UIKit)` tests added.

## Review Focus

1. Non-finite / malformed / hex / scientific / out-of-range UI input (`"NaN"`, `"Infinity"`, `"0x10"`, `"1e2"`, `"-5"`, `"0"`, `"0.99"`, `"10000.01"`) and FP rounding artifact (`"10.07"` → `100_700.0`) → Task 4 tests `SettingsPanelContentTests`.
2. Split-brain prevention in `updateInitialCapitalAndReset(to:)` when `dao.saveSettings` succeeds but `resetPort.resetAllTrainingProgress` throws (in-memory `initialCapital` stays committed matching DB while `totalCapital` stays unchanged; `loadError != nil`, out-of-range capital, or `resetPort == nil` fail-fast before touching DAO) → Task 3 tests `SettingsStoreProductionTests`.
3. Concurrent `update { $0.initialCapital = ... }` followed by `resetAllProgress()` serializes via `pendingMutations` so `resetAllProgress()` reads updated `initialCapital` inside the task chain and resets to the new value → Task 3 tests `SettingsStoreProductionTests`.
4. Corrupted `initial_capital` in SQLite (`"0"`, `"-1"`, `"NaN"`, `"Infinity"`, `"abc"`) throws `.persistence(.dbCorrupted)` on `loadSettings()` / `resetCapital()` and is repaired by `repairAllToDefaults()` → Task 2 tests `DefaultSettingsDAOTests`.
5. Upgrade compatibility & debug-seed protection: existing DBs with `total_capital` set and `initial_capital` missing keep existing `total_capital` untouched while `initial_capital` defaults to `1_000_000`; customizing only `initialCapital` blocks `AppContainer.seedDebugFixtures` → Task 2 tests `DefaultSettingsDAOTests` & `AppContainerDebugSeedTests`.

---

### Task 1: `AppSettings` Contract

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/AppState.swift:415-444`
- Test: `ios/Contracts/Tests/KlineTrainerContractsTests/AppSettingsDefaultTests.swift`

**Interfaces:**
- Produces:
  - `AppSettings.initialCapital: Double`
  - `AppSettings.init(commissionRate:minCommissionEnabled:totalCapital:displayMode:initialCapital:)` (`initialCapital` defaults to `AppSettings.defaultTotalCapital`)
  - `AppSettings.defaultTotalCapital = 1_000_000`
  - `AppSettings.minInitialCapital = 10_000`
  - `AppSettings.maxInitialCapital = 100_000_000`
  - `AppSettings.initialCapitalRange: ClosedRange<Double>`

- [ ] **Step 1: Update `AppSettings` in `AppState.swift`**

Add `public var initialCapital: Double` to `AppSettings`, add `initialCapital: Double = AppSettings.defaultTotalCapital` to `AppSettings.init`, set `static let defaultTotalCapital: Double = 1_000_000`, add `minInitialCapital = 10_000`, `maxInitialCapital = 100_000_000`, `initialCapitalRange = minInitialCapital...maxInitialCapital`, and pass `initialCapital: AppSettings.defaultTotalCapital` to `AppSettings.default`.

- [ ] **Step 2: Update `AppSettingsDefaultTests.swift` & run build/test check**

Update `AppSettingsDefaultTests.swift` (`100_000` → `AppSettings.defaultTotalCapital` / `1_000_000`, title `10 万` → `100 万`, and assert `d.initialCapital == AppSettings.defaultTotalCapital`).
Run: `cd ios/Contracts && swift test --filter AppSettingsDefaultTests`
Expected: PASS cleanly with zero warnings in `KlineTrainerContracts`.

---

### Task 2: Persistence Layer & Debug Seed Guard

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/Internal/SettingsDAOImpl.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/PreviewFakes/InMemoryFakes.swift:433-479`
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/DebugFixtures/AppContainer+DebugSeed.swift:20-32`
- Test: `ios/Contracts/Tests/KlineTrainerPersistenceTests/DefaultSettingsDAOTests.swift`
- Test: `ios/Contracts/Tests/KlineTrainerPersistenceTests/AppDB0005MigrationTests.swift:77-88`
- Test: `ios/Contracts/Tests/KlineTrainerPersistenceTests/CoordinatorCapitalIntegrationTests.swift:106-128`
- Test: `ios/Contracts/Tests/KlineTrainerPersistenceTests/DebugFixtureDataTests.swift:62-74`
- Test: `ios/Contracts/Tests/KlineTrainerPersistenceTests/AppContainerTests.swift`
- Test: `ios/Contracts/Tests/KlineTrainerPersistenceTests/AppContainerDebugSeedTests.swift`
- Test: `ios/Contracts/Tests/KlineTrainerContractsTests/InMemoryDBFakesTests.swift:126-190`

**Interfaces:**
- Consumes: `AppSettings.initialCapital`, `AppSettings.defaultTotalCapital`
- Produces: SQLite `"initial_capital"` key handling in `SettingsDAOImpl`, mirrored validation/reset in `InMemorySettingsDAO`, `settingsPristine` check including `initialCapital` in `AppContainer+DebugSeed`.

- [ ] **Step 1: Write failing persistence & fake tests**

In `DefaultSettingsDAOTests.swift`:
- Update baseline default assertions from `100_000` / `"100000.0"` / `COUNT == 3` to `1_000_000` / `"1000000.0"` / `COUNT == 4` and assert `s.initialCapital == 1_000_000`.
- Add tests:
  - `test_saveSettings_persists_initialCapital_without_touching_totalCapital`: save `initialCapital: 500_000, totalCapital: 123_456` on fresh DB → `loaded.initialCapital == 500_000`, `loaded.totalCapital == 1_000_000` (R-plan-22-1).
  - `test_loadSettings_invalid_initialCapital_throws_dbCorrupted`: `"0"`, `"-1"`, `"NaN"`, `"Infinity"`, `"abc"` in `initial_capital` all throw `.persistence(.dbCorrupted)`.
  - `test_saveSettings_invalid_initialCapital_throws_internalError`: `0`, `-1`, `.nan`, `.infinity` throw `.internalError`.
  - `test_resetCapital_uses_custom_initialCapital_and_preserves_it`: write `initial_capital = 500_000` via `saveSettings`, call `resetCapital()`, verify `totalCapital == 500_000` and `initialCapital == 500_000`; verify corrupted `initial_capital` causes `resetCapital()` to throw `.persistence(.dbCorrupted)`.
  - `test_repairAllToDefaults_repairs_corrupted_initialCapital_and_writes_all_5_keys`: corrupt `initial_capital` and `total_capital`, call `repairAllToDefaults()`, verify `loadSettings() == .default` and SQLite row count `== 5`.
- Update `AppDB0005MigrationTests.swift:84`, `CoordinatorCapitalIntegrationTests.swift:109, 125-126` (assert both `totalCapital` and `initialCapital` == `AppSettings.defaultTotalCapital`), `DebugFixtureDataTests.swift:67` (to `AppSettings.defaultTotalCapital`, keeping historical/pending fixture record chains at `100_000`), `AppContainerTests.swift:53`, and `AppContainerDebugSeedTests.swift:39,50,183` from `100_000` to `AppSettings.defaultTotalCapital` (`1_000_000`).
- Add `seed_refusesWhenOnlyInitialCapitalCustomized` in `AppContainerDebugSeedTests.swift` and `settingsStore_updateInitialCapitalAndReset_preservesHistory` in `AppContainerTests.swift`.
- Update `InMemoryDBFakesTests.swift:144-185` (`resetCapital` uses `settings.initialCapital`, rejecting `0`, `-1`, `.nan`, `.infinity` for `initialCapital`).

- [ ] **Step 2: Run tests to verify failure**

Run: `cd ios/Contracts && swift test --filter DefaultSettingsDAOTests`
Expected: FAIL because `SettingsDAOImpl` still uses `100_000` and does not persist `initial_capital`.

- [ ] **Step 3: Implement `SettingsDAOImpl`, `InMemorySettingsDAO`, and `AppContainer+DebugSeed`**

In `SettingsDAOImpl.swift`:
- Add `private static let keyInitialCapital = "initial_capital"`.
- Add `parsePositiveDouble(_ raw: String?, default def: Double) throws -> Double` (missing → `def`; non-finite or `<= 0` → `throw AppError.persistence(.dbCorrupted)`).
- `loadSettings`: read `initialCapital` via `parsePositiveDouble(dict[keyInitialCapital], default: AppSettings.defaultTotalCapital)` and construct `AppSettings(..., initialCapital: initialCapital)`.
- `saveSettings`: guard `s.initialCapital.isFinite, s.initialCapital > 0` (`AppError.internalError`), persist `(keyInitialCapital, String(s.initialCapital))` alongside the 3 existing preference keys (total 4 keys; never write `total_capital`).
- `resetCapital`: fetch `dict[keyInitialCapital]` via `parsePositiveDouble(..., default: AppSettings.defaultTotalCapital)` and upsert `(keyTotalCapital, String(target))`.
- `repairAllToDefaults`: include `(keyInitialCapital, String(d.initialCapital))` so all 5 keys write `.default`.

In `InMemoryFakes.swift`:
- Mirror `saveSettings` guards (`commissionRate >= 0`, `totalCapital >= 0`, `initialCapital > 0`, all finite) and `resetCapital` (`totalCapital: settings.initialCapital`).

In `AppContainer+DebugSeed.swift`:
- Add `&& s.initialCapital == AppSettings.defaultTotalCapital` to `settingsPristine`.

- [ ] **Step 4: Run persistence & fakes tests to verify pass**

Run: `cd ios/Contracts && swift test --filter "DefaultSettingsDAOTests|AppDB0005MigrationTests|InMemoryDBFakesTests"`
Expected: PASS.

---

### Task 3: `SettingsStore` & `AppRouter`

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Settings/SettingsStore.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/App/AppRouter.swift:219-230`
- Test: `ios/Contracts/Tests/KlineTrainerContractsTests/StubSettingsDAO.swift:32-37`
- Test: `ios/Contracts/Tests/KlineTrainerContractsTests/SettingsStoreProductionTests.swift`
- Test: `ios/Contracts/Tests/KlineTrainerContractsTests/AppRouterTests.swift:323-345`

**Interfaces:**
- Consumes: `SettingsDAO`, `TrainingResetPort`, `AppSettings.initialCapitalRange`
- Produces:
  - `SettingsStore.resetAllProgress() async throws` (resets `totalCapital` to `self.settings.initialCapital`)
  - `SettingsStore.updateInitialCapitalAndReset(to capital: Double) async throws`
  - `AppRouter.updateInitialCapitalAndResetAndReload(_ capital: Double) async throws`

- [ ] **Step 1: Write failing `SettingsStore` & `AppRouter` tests**

In `StubSettingsDAO.swift`: pass `initialCapital: 0` in `AppSettings.zero`.
In `SettingsStoreProductionTests.swift`:
- Update existing `100_000` assertions in `resetAllProgress` tests to `AppSettings.defaultTotalCapital`.
- Add 6 `@Test` cases:
  1. `resetAllProgress_usesCustomInitialCapital`: initial settings `initialCapital: 500_000, totalCapital: 120_000` → `resetAllProgress()` calls port with `500_000`, `settings.totalCapital == 500_000`, `settings.initialCapital == 500_000`.
  2. `concurrentUpdateInitialCapital_andResetAllProgress_usesUpdatedCapital`: `async let a = store.update { $0.initialCapital = 500_000 }` then `async let b = store.resetAllProgress()` → serialized order leaves `settings.totalCapital == 500_000` (if `b` runs after `a`) and final `initialCapital == 500_000`. Note: execute sequential queued tasks before awaiting (`let t1 = Task { try await store.update { $0.initialCapital = 500_000 } }; let t2 = Task { try await store.resetAllProgress() }`) or assert deterministic serialized outcome when `update` precedes `resetAllProgress`! Even cleaner: initiate `update` synchronously on `@MainActor` up to suspension or use `GatedSettingsDAO` so `update` enters `pendingMutations` first, then start `resetAllProgress()`, unblock save, await both → assert `port.resetToCapital == 500_000 && store.settings.totalCapital == 500_000`.
  3. `updateInitialCapitalAndReset_happyPath`: calls `dao.saveSettings` with `initialCapital: 2_000_000` (keeping old `totalCapital` in `saveSettings` per R-plan-22-1 / without corrupting), calls `port.resetAllTrainingProgress(toCapital: 2_000_000)`, sets both `settings.initialCapital == 2_000_000` and `settings.totalCapital == 2_000_000`.
  4. `updateInitialCapitalAndReset_failFastGuards`: `loadError`, out-of-range (`0`, `-1`, `5_000`, `200_000_000`, `.nan`, `.infinity`), and `resetPort == nil` throw before calling `dao.saveSettings` or `port`.
  5. `updateInitialCapitalAndReset_saveFails_doesNotCallPortOrMutate`: `dao.saveError = .persistence(.diskFull)` throws, `port.resetToCapital == nil`, `store.settings` unchanged.
  6. `updateInitialCapitalAndReset_portFails_keepsCommittedInitialCapitalNoSplitBrain`: `port.error = .persistence(.diskFull)` throws, `store.settings.initialCapital == 2_000_000` (matching DB `dao.savedSettings`), `store.settings.totalCapital` remains previous `totalCapital`.
In `AppRouterTests.swift`:
- Update `CapitalDAO` (to a thread-safe reference or `StubSettingsDAO`-backed) and `AppRouterTests.makeRouter` to accept `initialCapital: Double = AppSettings.defaultTotalCapital` and `settingsDAO: (any SettingsDAO)? = nil` without breaking existing `f.router` callers.
- Update & rename `resetAndReload_homeShows100kKeepsRecords` → `resetAndReload_homeShowsDefaultCapitalKeepsRecords` to expect `AppSettings.defaultTotalCapital` (`"¥ 1,000,000.00"`).
- Add 2 `@Test` cases:
  1. `resetAndReload_usesCustomInitialCapital_keepsRecords` (`initialCapital = 500_000` → `"¥ 500,000.00"`, `records.count == 2`, `port.resetToCapital == 500_000`).
  2. `updateInitialCapitalAndResetAndReload_persistsResetsAndReloads` (`updateInitialCapitalAndResetAndReload(2_000_000)` → `"¥ 2,000,000.00"`, `port.resetToCapital == 2_000_000`, `records.count == 2`, persisted `initialCapital == 2_000_000`).

- [ ] **Step 2: Run tests to verify failure**

Run: `cd ios/Contracts && swift test --filter "SettingsStoreProductionTests|AppRouterTests"`
Expected: FAIL to compile (`updateInitialCapitalAndReset` missing) or assertion mismatch on `100_000`.

- [ ] **Step 3: Implement `SettingsStore` and `AppRouter` changes**

In `SettingsStore.swift`:
- Set `initialCapital: 0` in `zeroDefault`.
- Update `resetAllProgress()`: keep `_loadError` and `guard let port = resetPort` BEFORE entering `pendingMutations` (preserving `resetAllProgress_noPort_throwsInternal` guard order even when `AppSettings.zero.initialCapital == 0`), and read `let target = self.settings.initialCapital` + `guard target.isFinite, target > 0` INSIDE the serialized task before invoking `port.resetAllTrainingProgress(toCapital: target)` and setting `self.settings.totalCapital = target`.
- Add `public func updateInitialCapitalAndReset(to capital: Double) async throws` with fail-fast `_loadError`, `AppSettings.initialCapitalRange.contains(capital)`, and `resetPort` checks, followed by serialized `dao.saveSettings(snapshot)` → commit `initialCapital` preserving authoritative `self.settings.totalCapital` → `port.resetAllTrainingProgress(toCapital: capital)` → `self.settings.totalCapital = capital`.

In `AppRouter.swift`:
- Update doc comment on `resetAllProgressAndReload()`.
- Add `public func updateInitialCapitalAndResetAndReload(_ capital: Double) async throws` calling `try await settings.updateInitialCapitalAndReset(to: capital)` and `await loadHome()`.

- [ ] **Step 4: Run tests to verify pass**

Run: `cd ios/Contracts && swift test --filter "SettingsStoreProductionTests|AppRouterTests"`
Expected: PASS.

---

### Task 4: `SettingsPanelContent` Pure Logic & Copy

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsPanelContent.swift`
- Test: `ios/Contracts/Tests/KlineTrainerContractsTests/UI/SettingsPanelContentTests.swift`

**Interfaces:**
- Produces:
  - `SettingsPanelContent.minInitialCapitalWan: Double = 1`
  - `SettingsPanelContent.maxInitialCapitalWan: Double = 10_000`
  - `SettingsPanelContent.InitialCapitalValidation` (`valid(Double)`, `empty`, `notNumber`, `outOfRange`)
  - `SettingsPanelContent.validateInitialCapitalWan(_ input: String) -> InitialCapitalValidation`
  - `SettingsPanelContent.initialCapitalErrorMessage(_ validation: InitialCapitalValidation) -> String?`
  - `SettingsPanelContent.formatInitialCapitalWan(_ yuan: Double) -> String`
  - `SettingsPanelContent.formatCapitalYuan(_ yuan: Double) -> String`
  - `SettingsPanelContent.initialCapitalButtonLabel(_ capital: Double) -> String`
  - `SettingsPanelContent.resetButtonLabel(forInitialCapital capital: Double) -> String`
  - `SettingsPanelContent.resetConfirmMessage(forInitialCapital capital: Double) -> String`
  - Static copy constants: `initialCapitalEditorTitle`, `initialCapitalPlaceholder`, `initialCapitalEditorMessage`, `initialCapitalSaveOnlyButton`, `initialCapitalSaveAndResetButton`

- [ ] **Step 1: Write failing `SettingsPanelContentTests`**

- Update `SettingsPanelContentResetCopyTests` to call `resetButtonLabel(forInitialCapital:)` & `resetConfirmMessage(forInitialCapital:)` for default `1_000_000` (`"1,000,000"`) and custom `500_000` (`"500,000"`), plus assert `initialCapitalEditorMessage` contains `"保留"` and neither reset strings nor editor copy contain `"删除全部"`, `"清空记录"`, or `"不可撤销"`.
- Add 5 `@Test` cases in `SettingsPanelContentTests`:
  1. `validateInitialCapitalWan_validAndRounding`: `"1"` → `.valid(10_000)`, `"100"` → `.valid(1_000_000)`, `"10000"` → `.valid(100_000_000)`, `" 10.5 "` → `.valid(105_000)`, `"10.07"` → `.valid(100_700)`.
  2. `validateInitialCapitalWan_invalidAndOutOfRange`: `""` / `"   "` → `.empty`; `"abc"`, `"NaN"`, `"Infinity"`, `"-Infinity"`, `"0x10"`, `"1e2"` → `.notNumber`; `"-5"`, `"0"`, `"0.99"`, `"10000.01"` → `.outOfRange`.
  3. `formatInitialCapitalWan_and_roundTrip`: `1_000_000` → `"100"`, `105_000` → `"10.5"`, `100_700` → `"10.07"`, `10_000` → `"1"`, `-1` / `.nan` → `"0"`.
  4. `formatCapitalYuan_and_buttonLabel`: `1_000_000` → `"¥1,000,000"`, `500_000` → `"¥500,000"`, `105_500` → `"¥105,500"`, `initialCapitalButtonLabel(1_000_000)` → `"初始资金：100 万元"`.
  5. `initialCapitalErrorMessage_matchesCases`: `.valid(10_000)` → `nil`, `.empty`/`.notNumber`/`.outOfRange` return expected non-empty Chinese guidance strings.

- [ ] **Step 2: Run tests to verify failure**

Run: `cd ios/Contracts && swift test --filter SettingsPanelContentTests`
Expected: FAIL to compile missing new methods and updated dynamic reset signatures.

- [ ] **Step 3: Implement `SettingsPanelContent.swift`**

Implement all Wan-unit validation (rejecting whitespace-empty, `x`/`X`/`e`/`E`, non-finite doubles, out-of-range `< 1` or `> 10000`, with `(wan * 1_000_000).rounded() / 100` exact fen rounding), formatting (`en_US_POSIX` decimal without grouping for Wan; grouped `"¥..."` for Yuan), error messages, editor copy, and dynamic `resetButtonLabel(forInitialCapital:)` / `resetConfirmMessage(forInitialCapital:)`.

- [ ] **Step 4: Run tests to verify pass**

Run: `cd ios/Contracts && swift test --filter SettingsPanelContentTests`
Expected: PASS.

---

### Task 5: `SettingsPanel` & `AppRootView` UI Wiring

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsPanel.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/App/AppRootView.swift:71-76`

**Interfaces:**
- Consumes: `SettingsStore.update`, `SettingsPanelContent` helpers, `AppRouter.updateInitialCapitalAndResetAndReload(_:)`
- Produces: `SettingsPanel.init(settings:api:cache:acceptance:onConfirmReset:onSaveAndResetInitialCapital:)` (plus `#Preview` update)

- [ ] **Step 1: Update `SettingsPanel.swift`**

- Add `private let onSaveAndResetInitialCapital: (Double) async throws -> Void` to stored properties and `init` (and `#Preview`).
- Add `@State` fields `initialCapitalInput = ""`, `showInitialCapitalEditor = false`, `initialCapitalErrorMessage = ""`.
- Add "初始资金" button row before "重置资金" button + inline `.red` caption error if `!initialCapitalErrorMessage.isEmpty`.
- Update "重置资金" button label & confirmation alert message to pass `settings.settings.initialCapital`.
- Add `.alert(SettingsPanelContent.initialCapitalEditorTitle, isPresented: $showInitialCapitalEditor)` with `TextField`, "取消", "仅保存", and "保存并重置当前资金" (destructive role), plus `SettingsPanelContent.initialCapitalEditorMessage`.
- Add `private func saveInitialCapital(andReset: Bool)`:
  - Validate `SettingsPanelContent.validateInitialCapitalWan(initialCapitalInput)`.
  - If invalid → `initialCapitalErrorMessage = SettingsPanelContent.initialCapitalErrorMessage(validation) ?? ""` and return without mutating state.
  - If valid (`yuan`):
    - When `andReset == false`: `Task` runs `do { try await settings.update { $0.initialCapital = yuan }; initialCapitalErrorMessage = "" } catch { initialCapitalErrorMessage = "保存失败：\((error as? AppError)?.userMessage ?? "未知错误")" }`.
    - When `andReset == true`: `Task` runs `do { try await onSaveAndResetInitialCapital(yuan); initialCapitalErrorMessage = ""; resetErrorMessage = "" } catch { initialCapitalErrorMessage = "保存并重置失败：\((error as? AppError)?.userMessage ?? "未知错误")" }` (so popover dismisses only on success and errors are surfaced inline matching the reset alert pattern).

- [ ] **Step 2: Update `AppRootView.swift`**

Pass `onSaveAndResetInitialCapital: { capital in try await router.updateInitialCapitalAndResetAndReload(capital); router.activeModal = nil }` into `SettingsPanel(...)`.

---

### Task 6: Full Cross-Target Audit & Verification

- [ ] **Step 1: Run `swift test` across all targets**

Run: `cd ios/Contracts && swift test`
Fix any remaining test fixtures across `KlineTrainerContractsTests` and `KlineTrainerPersistenceTests` if any fail due to `defaultTotalCapital == 1_000_000`.

- [ ] **Step 2: Run Mac Catalyst test suite & `catalyst-gate.sh`**

Run:
- `bash .github/scripts/catalyst-gate.test.sh` (expect `58 通过，0 失败`)
- `rm -rf /tmp/catalyst.xcresult /tmp/catalyst-build.log`
- `cd ios/Contracts && xcodebuild test -scheme KlineTrainerContracts-Package -destination 'platform=macOS,variant=Mac Catalyst' -only-testing:KlineTrainerContractsTests -derivedDataPath /tmp/derived -resultBundlePath /tmp/catalyst.xcresult | tee /tmp/catalyst-build.log` (expect `** TEST SUCCEEDED **`)
- `bash .github/scripts/catalyst-gate.sh /tmp/catalyst-build.log` (expect `GATE PASS`)

- [ ] **Step 3: Run Swift quality check & frozen-spec guard**

Run:
- `QUALITY_VENV="/Users/maziming/Coding/Prj_Kline trainer/.venv" bash scripts/quality-check.sh --swift` (expect exit 0)
- `git diff --stat origin/main` (verify NO CODEOWNERS frozen spec files modified)
