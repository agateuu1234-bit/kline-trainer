# iOS Non-Drawing Core Modularization (PR #225 P2 Slice 1) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Modularize `TrainingSessionCoordinator.swift`, `TrainingSetPeriodSemantics.swift`, and `ReviewArchiveWrapper.swift` to eliminate SwiftLint Errors and reduce complexity/nesting while preserving 100% behavioral equivalence, public APIs, persistence formats, concurrency invariants, and source guards.

**Architecture:** Decompose `JSONObjectScan` in `ReviewArchiveWrapper.swift` into a byte-range `JSONByteCursor` scanner preserving exact EOF, malformed-delimiter, and UTF-8 repair semantics; split `TrainingSetPeriodSemantics.validateAllCandles` into single-purpose validation stage helpers; and split `TrainingSessionCoordinator` into cohesive internal types and `@MainActor` extension files (`PendingSlotCleaner.swift`, `TrainingSessionCoordinator+Replay.swift`, `TrainingSessionCoordinator+Review.swift`) while keeping `openReader(for:)`, raw JSON codecs, and `@Observable` stored state anchored in `TrainingSessionCoordinator.swift`. Update `CoordinatorDefaultStyleSourceGuardTests.swift` and `TrainingEngineDrawingSessionTests.swift` in place without touching forbidden parallel-track directories.

**Tech Stack:** Swift 6.0 (`KlineTrainerContracts` SPM package), Swift Testing / XCTest, Mac Catalyst & iOS Simulator `xcodebuild`, Python `pytest`, `swiftlint==0.65.1`, `lizard==1.26.1` (via `./scripts/quality-check.sh --swift`).

**Requirements & Governance References:**
- User Track D specification (PR #225 baseline P2 Slice 1)
- [Engineering-Quality Baseline](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/轨道D/docs/superpowers/evidence/2026-12-03-engineering-quality-baseline.md) (§A.2, §C P2)
- [M0.5 Concurrency Contract](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/轨道D/docs/governance/m05-concurrency-contract.md)
- **Workflow Routing V1.0.0 Classification:** **W2 (Standard)** — Behavior-preserving refactoring across 3 core `KlineTrainerContracts` files with `@MainActor @Observable` state, single-writer autosave/review fences, corruption-eviction atomicity, forward-compat lossy drawing preservation, and 3 mechanical source guards. Requires Formal Implementation Plan → L2 Independent Plan Review + user confirmation → incremental implementation + per-slice tests → full verification gates → L2 Independent Pre-PR Review.

---

## Baseline Metrics & Provenance (`origin/main` @ `03d4c8f4`)

**Baseline Provenance Reconciliation:**
- Governance report `docs/superpowers/evidence/2026-12-03-engineering-quality-baseline.md` was measured at `7bc3b00e` (313 Swift production SwiftLint findings).
- Track D branches from `origin/main` @ `03d4c8f4` (after PR #223 P2a drawing tools merged; 325 Swift production SwiftLint findings).
- All before/after comparisons for Track D compare `origin/main` (`03d4c8f4`) vs branch `HEAD` using identical pinned tool versions (`swiftlint 0.65.1`, `lizard 1.26.1`) across all touched and newly created Swift files.

Measured via `QUALITY_VENV="/Users/maziming/Coding/Prj_Kline trainer/.venv" ./scripts/quality-check.sh --swift --json-dir /tmp/kline-quality-track-d-baseline`:

- **Repo Swift Production Totals (`03d4c8f4`):** SwiftLint **325** findings; Lizard **16,436 NLOC**, **1,262 functions**, **129 warnings**, **4.84% duplicate rate**.
- **`TrainingSessionCoordinator.swift` (1,556 lines):**
  - SwiftLint: **23 findings (4 Errors, 19 Warnings)** — Errors: `file_length` (1,556 > 1,000), `type_body_length` (956 > 600), `large_tuple` x2 (L56 `replayBaseline`, L254 `loaded`); Warnings: `vertical_parameter_alignment` x11, `line_length` x3, `function_body_length` x2 (`buildReviewEngine` 72, `resumePendingReplay` 89), `statement_position` x2, `cyclomatic_complexity` x1 (`resumePendingReplay` SL=11).
  - Lizard hotspots: `resumePendingReplay` CCN **24** / CogC **12** / NS **4** / NLOC **91**; `saveProgress` CCN **19** / CogC **7** / NS **4** / NLOC **57**; `buildReviewEngine` CCN **12** / CogC **8** / NS **5** / NLOC **83** / Params **11**; `autosaveReview` CCN **11** / CogC **9** / NS **2**; `finalize` CCN **10** / CogC **5** / NS **2**; `init` Params **9** (frozen public API).
- **`TrainingSetPeriodSemantics.swift` (207 lines):**
  - SwiftLint: **7 findings (1 Error, 6 Warnings)** — Error: `cyclomatic_complexity` L124 `validateAllCandles` (SL=22); Warnings: `function_body_length` L124 (77), `force_unwrapping` x5 (L15, L49, L51, L54, L62 — outside `validateAllCandles`).
  - Lizard hotspot: `validateAllCandles` CCN **41** / CogC **61** / NS **4** / NLOC **79**.
- **`ReviewArchiveWrapper.swift` (256 lines):**
  - SwiftLint: **29 findings (1 Error, 28 Warnings)** — Error: `cyclomatic_complexity` L142 `requireNoDuplicateTopLevelKeys` (SL=25); Warnings: `statement_position` x13, `optional_data_string_conversion` x7, `cyclomatic_complexity` x4 (`rawValueBytes` 14, inner `skipValue` 14, `allTopLevelPairs` 13, inner `skipValue` 14), `line_length` x3, `non_optional_string_data_conversion` x1.
  - Lizard hotspots: `requireNoDuplicateTopLevelKeys` CCN **38** / CogC **50** / NS **7** / NLOC **34**; `rawValueBytes` CCN **27** / CogC **28** / NS **3** (inner `skipValue` CCN **21** / CogC **28** / NS **7**); `allTopLevelPairs` CCN **26** / CogC **24** / NS **2** (inner `skipValue` CCN **21** / CogC **28** / NS **7**).

---

## Global Constraints

- **Strict behavioral equivalence:** Zero changes to any `public` API/signature, persistence schema, `AppError` mapping or module tags (`"E6"`, `"E6a"`, `"E6b"`, `"review"`), `CONTRACT_VERSION` (`"1.16"`), or `TRAINING_SET_SCHEMA_VERSION` (`2`).
- **M0.5 Concurrency Contract:** No new `actor` types; `TrainingSessionCoordinator` remains `@MainActor @Observable public final class`; `public private(set)` stored properties stay writable only inside `TrainingSessionCoordinator.swift` via internal helper methods; single-writer autosave (`terminating` / `autosaveTask`) and review fences (`reviewSessionToken` / `reviewRevision` / `reviewAutosaveTask`) remain intact with zero new `await` suspension points.
- **M0.4 Gate 2:** `JSONDecoder().decode` / `JSONEncoder().encode` in `TrainingSessionCoordinator` remain inside private/internal helpers (`decodePosition` / `encodePosition`), never in `public` method bodies.
- **Parallel Track Isolation (STRICTLY FORBIDDEN to modify):**
  - `TrainingEngine.swift`, `TrainingView.swift`, `RenderStateBuilder.swift`, `KLineView*.swift`, `ios/**/Drawing/**`, `ios/**/UI/Drawing*`, `Models.swift` (Track A — note: `DrawingModelP1aTests.swift` is inside `ios/**/Drawing/**` and MUST NOT be edited)
  - `backend/**` (read-only pytest execution only; Tracks B & C)
  - `docs/runbooks/**`, `scripts/quality-check.sh`, `.swiftlint.yml`, `ruff.toml`, `.github/workflows/**`
- **Source Guard Preservation:**
  - `openReader(for:)` referencing `expectedSchemaVersion: TRAINING_SET_SCHEMA_VERSION` MUST stay in `TrainingSessionCoordinator.swift` so `backend/tests/test_frozen_contract_texts.py` passes unmodified.
  - Comments in Swift files must not reintroduce forbidden "all periods strictly increasing endGlobalIndex/globalIndex" phrasing checked by `backend/tests/test_frozen_contract_texts.py`.
  - `CoordinatorDefaultStyleSourceGuardTests.swift` and `TrainingEngineDrawingSessionTests.swift` are updated in place without changing `@Test` counts; `ReviewPersistenceTests.swift` adds 1 `@Test` for direct `JSONObjectScan` edge semantics (Catalyst count `2180 -> 2181`, well within `.github/scripts/catalyst-total-baseline.txt` `2180 ± 30`, leaving Catalyst baseline files untouched).

## Review Focus

1. **Malformed/Edge JSON in `ReviewArchiveWrapper` / `JSONObjectScan`:** EOF right after `:` (`{"a":` returns `""` without trapping), junk inside primitive before comma (`{"a":true junk,"a":0}` reaches second `"a"` in `requireNoDuplicateTopLevelKeys`), nested `{}`/`[]` inside string literals containing `,}` characters, escaped top-level keys (`"dra\u0077ings"`) colliding with unescaped keys detected before `:`, invalid UTF-8 bytes repaired with U+FFFD (`String(decoding:as: UTF8.self)`), and valid-prefix + trailing garbage must match existing behavior identically.
2. **`validateAllCandles` Edge Cases:** Empty dict or all-empty arrays returning early without requiring `.m3`; non-`.m3` with non-nil `globalIndex`; duplicate calendar bucket (`periodEnd <= prevPeriodEnd`) on `.monthly`/`.weekly`/`.daily`; pre-axis ties vs in-window gaps for close-labelled vs open-labelled periods; non-finite optional indicators and negative `amount` — all throwing `AppError.persistence(.dbCorrupted)`.
3. **`TrainingSessionCoordinator` Single-Writer Fence, Activation Order & Identity Gates:** `finalize` lossy future-field/enum check MUST run BEFORE `fenceAndDrainAutosaves()`; per-mode activation order (`cache.touch(file)` before `now()`, `resetAutosaveState()` after `ReplayBaseline.capture` on Replay, Review entry dropping `autosaveTask` handle & zeroing `revision` vs `endSession` cancelling task & keeping `revision`) and `@ObservationIgnored` annotations must remain identical.
4. **Corrupt Training-Set Eviction, Reader Lifecycle & Error Tags:** `resumePending` (`"E6a"`) and `resumePendingReplay` (`"E6b"`) NEVER call `loadMeta()`, throw if `clearMatchingSlots` fails, then best-effort `try? cache.delete(file)` and return `nil`; `replay` and `buildReviewEngine` propagate non-corruption `openReader` errors verbatim and close reader + translate foreign post-open errors to `"E6a"`; non-atomic dual-slot eviction throws `AppError.internalError(module: "E6", detail: "non-atomic dual pending slot eviction")`.
5. **Source Guards & Catalyst Baseline:** `openReader(for:)` stays in `TrainingSessionCoordinator.swift`; `setDefaultStyle(` has 1 call site in `TrainingSessionCoordinator.swift` + 1 in `TrainingSessionCoordinator+Replay.swift` (=2 in coordinator, 5 total); `replayBaseline` remains `@ObservationIgnored private var replayBaseline: ReplayBaseline?` inside `TrainingSessionCoordinator.swift` behind `internal` `captureReplayBaseline(from:)` / `replayBaselineMatches(_:)`, and G3 enumerates all `.swift` files under `Sources/` via shared `evaluateReplayBaselineGuard(sourcesRoot:)` enforcing `private var replayBaseline`, zero `&...replayBaseline` `inout` writes, exact single `ReplayBaseline.capture(from: ...)` + single `nil` assignments, exact `3` `captureReplayBaseline(` call sites, and `ReplayBaseline.capture` / `ReplayBaseline.matches` binding / comparing `defaultStyle`; `setReviewLossy(` exists only in `TrainingSessionCoordinator+Review.swift` and `TrainingEngine.swift`; Catalyst total count `2181` stays within `2180 ± 30` and all `126` UIKit-gated tests pass.

---

## File Structure

| File | Action | Responsibility |
| --- | --- | --- |
| `ios/Contracts/Sources/KlineTrainerContracts/Persistence/ReviewArchiveWrapper.swift` | Modify | Replace duplicated/deep-nested loops in `JSONObjectScan` with byte-range `JSONByteCursor` preserving exact EOF, malformed-delimiter, and UTF-8 repair semantics. |
| `ios/Contracts/Tests/KlineTrainerContractsTests/ReviewPersistenceTests.swift` | Modify | Add 1 `@Test` probing `JSONObjectScan` directly on EOF, malformed-delimiter duplicates, nested string braces, escaped keys, and invalid UTF-8 repair (outside forbidden `ios/**/Drawing/**`). |
| `ios/Contracts/Sources/KlineTrainerContracts/Models/TrainingSetPeriodSemantics.swift` | Modify | Decompose `validateAllCandles` into 6 cohesive `private static` stage helpers; reduce CCN from 41 to ≤ 10 and CogC from 61 to ≤ 10. |
| `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/PendingSlotCleaner.swift` | Create | `LoadedTrainingSet`, `LoadedResumeTrainingSet`, `PendingSlotCleaner` (`isCorruptTrainingSet`, `clearMatchingSlots`, `evictCorruptFileClearingMatchingSlots`, `clearMatchingSlotsAndDeleteCorruptFile`). |
| `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator+Replay.swift` | Create | `@MainActor` `ReplayBaseline` struct + `TrainingSessionCoordinator` replay open, resume (`loadReplaySlotForResume`, `isReplaySnapshotValid`), save (`saveReplayProgress`), settlement payload, and slot queries. |
| `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator+Review.swift` | Create | `ReviewCommittedBaseline`, `ReviewSeedContext`, `ReviewSessionState` + `TrainingSessionCoordinator` review open/resume, dirty checking, commit/discard/abandon, throttled autosave, and background flush. |
| `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator.swift` | Modify | Core `@MainActor @Observable` state, `init`, Normal session lifecycle, Normal autosave/fence, narrow cross-file `internal` helpers, `openAndReadForRecord`, `loadTrainingSetForResume`, `openReader(for:)`, `#if DEBUG` hooks, and `preview()`. |
| `ios/Contracts/Tests/KlineTrainerContractsTests/CoordinatorDefaultStyleSourceGuardTests.swift` | Modify | Update G1/G3 guards to enumerate all `.swift` files under `Sources/` via shared `evaluateReplayBaselineGuard(sourcesRoot:)`, enforce `private var replayBaseline`, zero `inout` writes, 3 `captureReplayBaseline(` sites, `ReplayBaseline.capture` / `matches` `defaultStyle` binding/comparison, and exercise directory-discovery/inout/bypass mutations. |
| `ios/Contracts/Tests/KlineTrainerContractsTests/TrainingEngineDrawingSessionTests.swift` | Modify | Update `setReviewLossy(` file allowlist from `TrainingSessionCoordinator.swift` to `TrainingSessionCoordinator+Review.swift` (plus `TrainingEngine.swift`). |

*(Note: `ios/Contracts/Package.swift` uses folder-based source discovery for `Sources/KlineTrainerContracts`, and `ios/KlineTrainer/KlineTrainer.xcodeproj` consumes `KlineTrainerContracts` as a local Swift package, so adding Swift files under `Sources/KlineTrainerContracts/TrainingEngine/` requires no `Package.swift` or `.pbxproj` edits.)*

---

### Task 1: Decompose `JSONObjectScan` in `ReviewArchiveWrapper.swift`

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Persistence/ReviewArchiveWrapper.swift:1-256`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/ReviewPersistenceTests.swift` (append 1 direct `JSONObjectScan` edge-case `@Test`; do NOT touch forbidden `ios/**/Drawing/DrawingModelP1aTests.swift`)

**Interfaces:**
- Preserves internal `enum JSONObjectScan` static methods:
  - `static func unescapeKey(_ raw: String) -> String`
  - `static func rawValueBytes(_ data: Data, key: String) -> String?`
  - `static func allTopLevelPairs(_ data: Data) -> [(key: String, rawValue: String)]`
  - `static func requireNoDuplicateTopLevelKeys(_ data: Data) throws`
- Preserves `public struct ReviewArchiveWrapper` API verbatim (`UnknownTopLevelEntry`, `lossy`, `hiddenIds`, `unknownTopLevel`, `drawings`, both `init`s, `decodeColumn(_:)`, `encodedColumn()`).

- [ ] **Step 1: Run baseline tests for full host suite, `ReviewArchiveWrapperTests`, `Lossy`, and `ReviewPersistenceTests`**

Run:
```bash
swift test --package-path ios/Contracts
swift test --package-path ios/Contracts --filter ReviewArchiveWrapperTests
swift test --package-path ios/Contracts --filter Lossy
swift test --package-path ios/Contracts --filter ReviewPersistenceTests
```
Expected: All tests pass at `03d4c8f4`; record exact baseline full host test count `N` (used in Task 4 to prove `N` -> `N + 1` after adding 1 test) plus matched counts per filter.

- [ ] **Step 2: Add direct `JSONObjectScan` edge-case `@Test` in `ReviewPersistenceTests.swift`**

Append one test in `ReviewPersistenceTests` (outside `ios/**/Drawing/**`) with exact symbol & display name `@Test("JSONObjectScan edge semantics") func jsonObjectScanEdgeSemantics() throws` asserting against the untouched implementation first:
1. `JSONObjectScan.rawValueBytes(Data("{\"a\":".utf8), key: "a") == ""` (EOF after colon does not trap and returns `""`).
2. `JSONObjectScan.requireNoDuplicateTopLevelKeys(Data("{\"a\":true junk,\"a\":0}".utf8))` throws `AppError.persistence(.dbCorrupted)`.
3. `JSONObjectScan.rawValueBytes(Data("{\"a\":{\"x\":\"a,}\\\"]\"},\"b\":1}".utf8), key: "b") == "1"` and `JSONObjectScan.allTopLevelPairs(...)` preserves exact raw value bytes for `"a"` and `"b"`.
4. `JSONObjectScan.requireNoDuplicateTopLevelKeys(Data("{\"drawings\":[],\"dra\\u0077ings\":[]}".utf8))` and `JSONObjectScan.requireNoDuplicateTopLevelKeys(Data("{\"a\":1,\"a\"}".utf8))` throw `AppError.persistence(.dbCorrupted)`.
5. Invalid UTF-8 byte inside value (`Data([0x7B, 0x22, 0x61, 0x22, 0x3A, 0x22, 0xFF, 0x22, 0x7D])`): both `rawValueBytes(..., key: "a")` and `allTopLevelPairs(...)` preserve the surrounding JSON quotes and return `"\"\u{FFFD}\""` (not `nil` and not `""`).

Run:
```bash
swift test --package-path ios/Contracts --filter jsonObjectScanEdgeSemantics
```
Expected: Matches **exact 1 test** (`jsonObjectScanEdgeSemantics`) and PASSES against untouched `JSONObjectScan` (pins exact pre-refactor behavior).

- [ ] **Step 3: Implement `private struct JSONByteCursor` and refactor `JSONObjectScan` in `ReviewArchiveWrapper.swift`**

Design `private struct JSONByteCursor` with `private let bytes: [UInt8]`, `private var index = 0`, `private var isAtEnd: Bool { index >= bytes.count }`:
- `static func isWhitespace(_ byte: UInt8) -> Bool`: `0x20`, `0x09`, `0x0A`, `0x0D`.
- `mutating func skipWhitespace()`
- `mutating func enterObject() -> Bool`: skips whitespace; checks `!isAtEnd && bytes[index] == UInt8(ascii: "{")`; advances `index`; returns `true` (else `false`).
- `mutating func readNextKeyRange() -> Range<Int>?`: skips whitespace; if `isAtEnd` or `bytes[index] == UInt8(ascii: "}")` returns `nil`; requires `bytes[index] == UInt8(ascii: "\"")` else `nil`; returns `skipStringContent()`.
- `mutating func consumeColon() -> Bool`: skips whitespace; checks `!isAtEnd && bytes[index] == UInt8(ascii: ":")`; advances `index`; returns `true` (else `false`).
- `mutating func readColonAndValueRange() -> Range<Int>?`: `guard consumeColon() else { return nil }`; skips whitespace; returns `trimmedRange(skipValueRange())`.
- `mutating func consumeComma() -> Bool`: skips whitespace; if `!isAtEnd && bytes[index] == UInt8(ascii: ",")` advances `index` and returns `true`; else `false`.
- `func decodeUTF8(_ range: Range<Int>) -> String`: `String(decoding: bytes[range], as: UTF8.self)` — single centralized helper preserving exact U+FFFD UTF-8 repair semantics (no silent empty-string fallback, no new error tags).
- `private func trimmedRange(_ range: Range<Int>) -> Range<Int>`: trims leading/trailing whitespace within `range` using indices (zero String allocations).
- `private mutating func skipValueRange() -> Range<Int>`:
  - `guard !isAtEnd else { return index..<index }` (exact EOF guard: `{"a":` returns empty range → `""`, never traps!).
  - Records `let start = index`; dispatches on `bytes[index]`: `"` → `_ = skipStringContent()`, `{`/`[` → `skipComposite()`, default → `skipPrimitive()`; returns `start..<index`.
- `private mutating func skipStringContent() -> Range<Int>`: advances past `"`, scans escape/closing `"`, advances past closing `"` (or stops at EOF), returns `contentStart..<contentEnd`.
- `private mutating func skipComposite()`: scans balanced `{}`/`[]` delegating string literals to `_ = skipStringContent()` (max nesting ≤ 2, zero duplicated escape logic).
- `private mutating func skipPrimitive()`: advances until `,`, `}`, `]`, or whitespace.
- `mutating func skipToTopLevelValueEnd()`: dedicated delimiter walk for `requireNoDuplicateTopLevelKeys` ONLY (preserving exact behavior on malformed values like `{"a":true junk,"a":0}`): skips leading whitespace, loops while `!isAtEnd`: string literal → `_ = skipStringContent()`, `{`/`[` → `depth += 1; index += 1`, `}`/`]` → `if depth == 0 { return }; depth -= 1; index += 1`, `,` when `depth == 0` → `return`, else `index += 1` (max nesting = 3).

Implement `JSONObjectScan` cleanly on `JSONByteCursor`:
- `rawValueBytes(_ data: Data, key: String) -> String?`: loops `while let keyRange = cursor.readNextKeyRange()`, gets `guard let valueRange = cursor.readColonAndValueRange() else { return nil }`, checks `unescapeKey(cursor.decodeUTF8(keyRange)) == key`, materializes `cursor.decodeUTF8(valueRange)` **only on match** (zero allocations for skipped values), continues while `cursor.consumeComma()`.
- `allTopLevelPairs(_ data: Data) -> [(key: String, rawValue: String)]`: loops `readNextKeyRange()` + `readColonAndValueRange()`, appends `(cursor.decodeUTF8(keyRange), cursor.decodeUTF8(valueRange))`, continues while `cursor.consumeComma()`.
- `requireNoDuplicateTopLevelKeys(_ data: Data) throws`: loops `while let keyRange = cursor.readNextKeyRange()`, inserts `unescapeKey(cursor.decodeUTF8(keyRange))` into `seen` BEFORE `consumeColon()` (throwing `AppError.persistence(.dbCorrupted)` on duplicate), `guard cursor.consumeColon() else { return }`, `cursor.skipToTopLevelValueEnd()`, advances past `,` if present (`_ = cursor.consumeComma()`).

**Settled SwiftLint conversion strategy (no metric gaming):**
- `unescapeKey`: replace `"\"\(raw)\"".data(using: .utf8)` with `Data("\"\(raw)\"".utf8)` (eliminates `non_optional_string_data_conversion`).
- Intentionally keep `String(decoding: ..., as: UTF8.self)` at the 3 UTF-8-repair boundaries (`decodeUTF8(_:)` in `JSONByteCursor` + 2 lines in `encodedColumn()`), leaving 3 justified `optional_data_string_conversion` warnings rather than altering invalid-UTF-8 repair semantics or inventing error tags.
- Fix all `statement_position`, `line_length`, and `cyclomatic_complexity` findings.

- [ ] **Step 4: Verify tests and SwiftLint/Lizard metrics on `ReviewArchiveWrapper.swift`**

Run:
```bash
swift test --package-path ios/Contracts --filter ReviewArchiveWrapperTests
swift test --package-path ios/Contracts --filter Lossy
swift test --package-path ios/Contracts --filter ReviewPersistenceTests
QUALITY_VENV="/Users/maziming/Coding/Prj_Kline trainer/.venv" ./scripts/quality-check.sh --swift --json-dir /tmp/kline-quality-track-d-t1
```
Expected: All tests pass (`jsonObjectScanEdgeSemantics` passes); `ReviewArchiveWrapper.swift` has 0 SwiftLint Errors and ≤ 3 Warnings (the 3 intentional `optional_data_string_conversion` UTF-8 repair calls); `requireNoDuplicateTopLevelKeys` CCN ≤ 8 / CogC ≤ 8 / NS ≤ 3; all functions NS ≤ 3 and CCN ≤ 10.

- [ ] **Step 5: Commit Task 1**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/Persistence/ReviewArchiveWrapper.swift \
        ios/Contracts/Tests/KlineTrainerContractsTests/ReviewPersistenceTests.swift
git commit -m "refactor(ios): decompose JSONObjectScan into byte-range JSONByteCursor"
```

---

### Task 2: Decompose `TrainingSetPeriodSemantics.validateAllCandles`

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Models/TrainingSetPeriodSemantics.swift:123-206`
- Test: `ios/Contracts/Tests/KlineTrainerContractsTests/TrainingSetPeriodSemanticsTests.swift`

**Interfaces:**
- Preserves all `public` static properties/methods in `TrainingSetPeriodSemantics` verbatim, including `public static func validateAllCandles(_ data: [Period: [KLineCandle]]) throws`.
- Leaves `periodEnd(datetime:period:)` (`L15`, `L49`, `L51`, `L54`, `L62`) untouched for surgical scope.

- [ ] **Step 1: Run `TrainingSetPeriodSemanticsTests` to confirm baseline pass**

Run:
```bash
swift test --package-path ios/Contracts --filter TrainingSetPeriodSemanticsTests
```
Expected: All tests pass.

- [ ] **Step 2: Decompose `validateAllCandles(_ data:)` into cohesive `private static` stage helpers**

Refactor `validateAllCandles` in `TrainingSetPeriodSemantics.swift`:
```swift
public static func validateAllCandles(_ data: [Period: [KLineCandle]]) throws {
    if data.values.allSatisfy(\.isEmpty) {
        return
    }
    for (period, candles) in data {
        try validatePeriodCandles(candles, for: period)
    }
    let m3Datetimes = try validatedM3Datetimes(from: data)
    for (period, candles) in data where period != .m3 {
        try validateNonM3Coverage(candles, period: period, m3Datetimes: m3Datetimes)
    }
}
```
Extract these exact `private static` helpers inside `TrainingSetPeriodSemantics`:
1. `validatePeriodCandles(_ candles: [KLineCandle], for period: Period) throws`:
   - Tracks `prevDatetime: Int64?` and `prevPeriodEnd: Int64?`.
   - Checks `c.period == period`, `try validateOHLCV(c)`, `try validateOptionalIndicators(c)`, strictly increasing `c.datetime`, `c.endGlobalIndex >= 0`.
   - For `period != .m3`: guards `c.globalIndex == nil` and strictly increasing `periodEnd(datetime: c.datetime, period: period)`.
2. `validateOHLCV(_ candle: KLineCandle) throws` + `isValidPositivePrice(_ value: Double) -> Bool`:
   - `isValidPositivePrice`: `value.isFinite && value > 0`.
   - Guards `open`, `high`, `low`, `close` satisfy `isValidPositivePrice`, `high >= max(open, close, low)`, `low <= min(open, close, high)`, and `candle.volume >= 0` (preserving exact existing checks).
3. `validateOptionalIndicators(_ candle: KLineCandle) throws`:
   - Checks `[candle.amount, candle.ma66, candle.bollUpper, candle.bollMid, candle.bollLower, candle.macdDiff, candle.macdDea, candle.macdBar]` for `if let v = opt, !v.isFinite`, and `if let a = candle.amount, a < 0`.
4. `validatedM3Datetimes(from data: [Period: [KLineCandle]]) throws -> [Int64]`:
   - Guards `let m3Candles = data[.m3], !m3Candles.isEmpty`, checks each `(i, c)` has `let g = c.globalIndex, g == c.endGlobalIndex, g == i`, returns `m3Candles.map(\.datetime)`.
5. `validateNonM3Coverage(_ candles: [KLineCandle], period: Period, m3Datetimes: [Int64]) throws`:
   - Computes `let m3Max = m3Datetimes.count - 1`.
   - For `(i, c)` in `candles.enumerated()`, checks `c.endGlobalIndex <= m3Max`, `c.endGlobalIndex == derivedEndGlobalIndex(datetime: c.datetime, period: period, m3Datetimes: m3Datetimes)`, and `coverageLowerBound(at: i, in: candles, period: period, m3Datetimes: m3Datetimes) <= c.endGlobalIndex`.
6. `coverageLowerBound(at index: Int, in candles: [KLineCandle], period: Period, m3Datetimes: [Int64]) -> Int`:
   - Returns `(index == 0 ? 0 : m3Datetimes.partitioningIndex { $0 > candles[index - 1].datetime })` for close-labelled periods, or `m3Datetimes.partitioningIndex { $0 >= candles[index].datetime }` otherwise.

Every error path throws exact `AppError.persistence(.dbCorrupted)`.

- [ ] **Step 3: Verify tests, frozen contract guard, and SwiftLint/Lizard metrics**

Run:
```bash
swift test --package-path ios/Contracts --filter TrainingSetPeriodSemanticsTests
pytest backend/tests/test_frozen_contract_texts.py -q
QUALITY_VENV="/Users/maziming/Coding/Prj_Kline trainer/.venv" ./scripts/quality-check.sh --swift --json-dir /tmp/kline-quality-track-d-t2
```
Expected: All tests pass; `validateAllCandles` CCN ≤ 5 / CogC ≤ 5 / NS ≤ 2; all new helpers CCN ≤ 10 / CogC ≤ 10 / NS ≤ 3; SwiftLint Error count in `TrainingSetPeriodSemantics.swift` is 0.

- [ ] **Step 4: Commit Task 2**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/Models/TrainingSetPeriodSemantics.swift
git commit -m "refactor(ios): split validateAllCandles into semantic validation stages"
```

---

### Task 3: Modularize `TrainingSessionCoordinator` and Update Swift Source Guards

**Files:**
- Create: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/PendingSlotCleaner.swift`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator+Replay.swift`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator+Review.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/CoordinatorDefaultStyleSourceGuardTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/TrainingEngineDrawingSessionTests.swift:828-835`
- Test: Full `ios/Contracts` test suite + `backend/tests/test_frozen_contract_texts.py`

**Interfaces, Swift 6 Isolation & Cross-File Access Matrix:**
- Preserves `TrainingSessionCoordinator` `@MainActor @Observable public final class` and every `public` property, method signature, `CheckpointStatus` enum, `AUTOSAVE_TICK_INTERVAL`, `AUTOSAVE_MAX_INTERVAL`, and `#if DEBUG` `preview()` / test hooks.
- **Stored properties on `TrainingSessionCoordinator`:**
  - Remaining `private`: `dbFactory`, `pendingRepo`, `finalization`, `settingsDAO`, `settings`, `autosaveTask`, `autosaveDirty`, `terminating`, `ticksSinceAutosave`, `@ObservationIgnored private var replayBaseline: ReplayBaseline?` (kept file-`private` inside `TrainingSessionCoordinator.swift` so no other file can assign or pass `&replayBaseline` `inout` at compile time).
  - `@ObservationIgnored` `internal` (moved from `private`, same-module access only, zero `public` exposure): `recordRepo`, `pendingReplayRepo`, `reviewArchiveRepo`, `cache`, `slotCleaner: PendingSlotCleaner`, `activeFile: TrainingSetFile?`, `activeStartedAt: Int64?`, `replayHasPersisted: Bool`, `reviewState: ReviewSessionState`.
  - Keeping `public private(set)` and `private` `replayBaseline` writes strictly inside `TrainingSessionCoordinator.swift` via narrow `internal` helpers (zero raw `replayBaseline` setter, zero cross-file `inout` access):
    - `setActiveSessionCore(reader:engine:file:)` — sets `activeReader = reader`, `activeEngine = engine`, `activeFile = file`, and calls `cache.touch(file)`.
    - `setActiveRecord(_ record: TrainingRecord?)`
    - `setActiveSessionKey(_ key: String?)`
    - `setPendingReviewCorruptToast(_ flag: Bool)`
    - `captureReplayBaseline(from engine: TrainingEngine)` — assigns `replayBaseline = ReplayBaseline.capture(from: engine)`.
    - `replayBaselineMatches(_ engine: TrainingEngine) -> Bool` — returns `replayBaseline?.matches(engine) ?? false`.
  - Shared `internal` helpers anchored in `TrainingSessionCoordinator.swift`:
    - `openReader(for file: TrainingSetFile) throws -> TrainingSetReader` (MUST STAY HERE with `expectedSchemaVersion: TRAINING_SET_SCHEMA_VERSION` for `test_frozen_contract_texts.py`)
    - `cachedFile(filename: String) throws -> TrainingSetFile`
    - `markers(from ops: [TradeOperation]) -> [TradeMarker]`
    - `maxTick(from allCandles: [Period: [KLineCandle]]) throws -> Int`
    - `decodePosition(_ data: Data) throws -> PositionManager` & `encodePosition(_ position: PositionManager) throws -> Data` (M0.4 Gate 2 preserved)
    - `recordAutosaveError(_ error: Error)`
    - `resetAutosaveState()`
    - `fenceAndDrainAutosaves() async`
    - `openAndReadForRecord<T>(file: TrainingSetFile, read: (any TrainingSetReader) throws -> T) throws -> (reader: any TrainingSetReader, payload: T)`
    - `loadTrainingSetForResume(file: TrainingSetFile, errorModule: String) throws -> LoadedResumeTrainingSet?`
    - `buildSettlementRecord(engine: TrainingEngine, file: TrainingSetFile, meta: TrainingSetMeta) -> TrainingRecord`

**Per-Entry-Point Open / Read / Make Error & Eviction Matrix (Strict Equivalence Contract):**
1. `startNewNormalSession`: Pre-loop checks remain outside corrupt catch. Each bounded retry iteration wraps `openReader`, `loadAllCandles`, `loadMeta`, and `maxTick` inside the single retry `do`:
   - `isCorruptTrainingSet` in open OR post-open read: `openedReader?.close()` first -> `slotCleaner.evictCorruptFileClearingMatchingSlots(file)` (swallowing slot-clear errors so file + slot remain retryable) -> retry or exhaust.
   - Foreign error on open OR post-open read: `openedReader?.close()` -> wrap `.internalError(module: "E6a", ...)`.
   - Engine `TrainingEngine.make` catch: `reader.close()` -> propagate `AppError` or wrap `"E6a"`.
2. `resumePending`: Pre-open checks (`pendingRepo.loadPending()`, `cachedFile(filename: pending.trainingSetFilename)`) stay outside corrupt catch (`cachedFile` propagates verbatim). Uses `loadTrainingSetForResume(file: file, errorModule: "E6a")` (calls `openReader`, `loadAllCandles`, `maxTick`, NEVER `loadMeta`):
   - Open-phase `isCorruptTrainingSet`: `try slotCleaner.clearMatchingSlotsAndDeleteCorruptFile(file)` (slot-clear error propagates without deleting file) + `return nil`.
   - Open-phase foreign error: **propagates verbatim** (NOT wrapped in `"E6a"`).
   - Post-open `isCorruptTrainingSet`: `reader.close()` first -> `try slotCleaner.clearMatchingSlotsAndDeleteCorruptFile(file)` + `return nil`.
   - Post-open foreign error: `reader.close()` -> propagate `AppError` or wrap `"E6a"`.
   - Post-loader engine-make `do/catch` runs `decodePosition(pending.positionData)`, `pending.lossy.normalizedUniqueIds()`, and `TrainingEngine.make(...)`: on any error, `loaded.reader.close()` first -> propagate `AppError` or wrap `"E6a"` (preserving `resume_corruptPosition_throwsDbCorrupted` reader-close assertion and corrupt-file eviction precedence).
3. `resumePendingReplay(recordId:)`: Pre-open steps execute in strict order outside corrupt catch:
   - (1) `guard let info = try pendingReplayRepo.loadReplaySlotInfo(), info.recordId == recordId else { return nil }` executes **OUTSIDE** the `.dbCorrupted` catch (a metadata read failure propagates verbatim and NEVER clears the slot).
   - (2) `loadReplaySlotForResume()`: runs `pendingReplayRepo.loadReplay()` + `decodePosition(p.positionData)` inside `do/catch`; catches ONLY `AppError.persistence(.dbCorrupted)` -> `try pendingReplayRepo.clearReplay()` + `return nil` (other `AppError` propagates).
   - (3) `let (record, _, _) = try recordRepo.loadRecordBundle(id: pending.recordId)` (explicitly using `pending.recordId`, NOT the `recordId` argument; transient DB errors propagate WITHOUT clearing replay slot).
   - (4) `guard pending.trainingSetFilename == record.trainingSetFilename else { try pendingReplayRepo.clearReplay(); return nil }`.
   - (5) `cachedFile(filename: pending.trainingSetFilename)` (propagates verbatim).
   - Then `loadTrainingSetForResume(file: file, errorModule: "E6b")` (never `loadMeta`; open-phase foreign error propagates verbatim; open/post-open corrupt closes reader if open, clears matching slots + deletes file; post-open foreign closes reader + wraps `"E6b"`).
   - Then `guard isReplaySnapshotValid(pending, allCandles: loaded.allCandles, maxTick: loaded.maxTick) else { loaded.reader.close(); try pendingReplayRepo.clearReplay(); return nil }`.
   - Post-loader engine-make `do/catch` runs `pending.lossy.normalizedUniqueIds()` + `TrainingEngine.make(...)`: on any error, `loaded.reader.close()` -> propagate `AppError` or wrap `"E6b"`.
4. `replay(recordId:)` & `buildReviewEngine(recordId:context:)`: Pre-open checks stay outside corrupt catch (`recordRepo.loadRecordBundle` and `cachedFile` propagate verbatim). Both use `openAndReadForRecord(file:read:)`:
   - Open-phase `isCorruptTrainingSet`: `slotCleaner.evictCorruptFileClearingMatchingSlots(file)` + `throw AppError.persistence(.dbCorrupted)`.
   - Open-phase foreign error: **propagates verbatim** (NOT wrapped in `"E6a"`).
   - Post-open `isCorruptTrainingSet`: `reader.close()` first -> `slotCleaner.evictCorruptFileClearingMatchingSlots(file)` + `throw AppError.persistence(.dbCorrupted)`.
   - Post-open foreign error: `reader.close()` -> propagate `AppError` or wrap `"E6a"`.
   - Engine `TrainingEngine.make` (and `verifyReviewLedgerEndpoint` in `buildReviewEngine`) catch: `reader.close()` -> propagate `AppError` or wrap `"E6a"`.

- [ ] **Step 1: Create `PendingSlotCleaner.swift` with distinct loader result structs**

Create `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/PendingSlotCleaner.swift` (no `: Sendable` requirement because `CacheManager` is not constrained `Sendable` and `slotCleaner` lives inside `@MainActor` `TrainingSessionCoordinator`):
- `struct LoadedTrainingSet`: `reader: any TrainingSetReader`, `file: TrainingSetFile`, `allCandles: [Period: [KLineCandle]]`, `meta: TrainingSetMeta`, `maxTick: Int` (for `startNewNormalSession` and `replay`).
- `struct LoadedResumeTrainingSet`: `reader: any TrainingSetReader`, `file: TrainingSetFile`, `allCandles: [Period: [KLineCandle]]`, `maxTick: Int` (NO `meta`! For `resumePending` and `resumePendingReplay`).
- `struct LoadedReviewTrainingSet`: `allCandles: [Period: [KLineCandle]]`, `meta: TrainingSetMeta` (NO `maxTick`! For `buildReviewEngine`).
- `struct PendingSlotCleaner`:
  - `let pendingRepo: PendingTrainingRepository`, `let pendingReplayRepo: PendingReplayRepository`, `let cache: CacheManager`
  - `func isCorruptTrainingSet(_ error: Error) -> Bool`
  - `func clearMatchingSlots(forFilename filename: String) throws` (keeps `PendingSlotAtomicEvicting` fast-path and non-atomic dual-hit `"E6"` `"non-atomic dual pending slot eviction"` guard verbatim)
  - `func evictCorruptFileClearingMatchingSlots(_ file: TrainingSetFile)` (swallows `clearMatchingSlots` errors so file + slot remain retryable, deletes best-effort otherwise)
  - `func clearMatchingSlotsAndDeleteCorruptFile(_ file: TrainingSetFile) throws` (calls `try clearMatchingSlots(forFilename: file.filename)` then `try? cache.delete(file)` — propagates `clearMatchingSlots` failure without deleting file).

- [ ] **Step 2: Create `TrainingSessionCoordinator+Replay.swift` with `@MainActor` `ReplayBaseline` and exact activation ordering**

Create `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator+Replay.swift`:
- `struct ReplayBaseline: Equatable`: `tick: Int`, `ops: Int`, `drawingsSig: String`, `upper: Period`, `lower: Period`, `defaultStyle: DrawingDefaultStyle`:
  - `@MainActor static func capture(from engine: TrainingEngine) -> ReplayBaseline`: explicitly captures `defaultStyle: engine.drawingSession.defaultStyle`.
  - `@MainActor func matches(_ engine: TrainingEngine) -> Bool`: explicitly checks all 6 fields including `defaultStyle == engine.drawingSession.defaultStyle`.
- `extension TrainingSessionCoordinator` (inherits `@MainActor`):
  - `public func replay(recordId: Int64) async throws -> TrainingEngine`:
    - Loads `record` via `recordRepo.loadRecordBundle(id: recordId)`, resolves `file` via `cachedFile`.
    - Calls `openAndReadForRecord(file: file)` returning `(allCandles, meta, maxTick)`.
    - Constructs `.replay(fees: record.feeSnapshot, maxTick: mt)` engine; `catch { reader.close(); throw (error as? AppError) ?? .internalError(module: "E6a", detail: String(describing: error)) }`.
    - Exact activation sequence (no new `await` suspension points): `setActiveSessionCore(reader: reader, engine: engine, file: file)` → `activeStartedAt = now()` → `setActiveSessionKey(nil)` → `setActiveRecord(record)` → `captureReplayBaseline(from: engine)` → `replayHasPersisted = false` → `resetAutosaveState()`.
  - `public func resumePendingReplay(recordId: Int64) async throws -> TrainingEngine?`:
    - Decomposed with two `private` helpers so CCN ≤ 10 and body ≤ 45 lines:
      - `loadReplaySlotForResume() throws -> (pending: PendingReplay, position: PositionManager)?` (called AFTER `guard let info = try pendingReplayRepo.loadReplaySlotInfo(), info.recordId == recordId else { return nil }`, handling `loadReplay` + `decodePosition` and catching ONLY `.dbCorrupted` -> durable `clearReplay` + `nil`).
      - `isReplaySnapshotValid(_ pending: PendingReplay, allCandles: [Period: [KLineCandle]], maxTick: Int) -> Bool`
    - Calls `guard let loaded = try loadTrainingSetForResume(file: file, errorModule: "E6b") else { return nil }` (does NOT call `loadMeta()`, closes reader before evicting, propagates slot-clear failure).
    - Keeps exact `if let s = pending.drawingDefaultStyle { engine.drawingSession.setDefaultStyle(s) }` call site (1 of 2 coordinator `setDefaultStyle(` sites).
    - Exact activation sequence: `setActiveSessionCore(reader: loaded.reader, engine: engine, file: file)` → `setActiveRecord(record)` → `activeStartedAt = pending.startedAt` → `setActiveSessionKey(nil)` → `captureReplayBaseline(from: engine)` → `replayHasPersisted = true` → `resetAutosaveState()`.
  - `func saveReplayProgress(engine: TrainingEngine) throws`: checks active context, clean-skip via `if !replayHasPersisted, replayBaselineMatches(engine) { return }`, builds `PendingReplay` via `encodePosition`, persists via `pendingReplayRepo.saveReplay`, sets `replayHasPersisted = true`.
  - `public func replaySettlementPayload(engine: TrainingEngine) async throws -> TrainingRecord`: guards mode/context, `await fenceAndDrainAutosaves()`, loads `meta`, builds payload via `buildSettlementRecord(engine: engine, file: file, meta: meta)`, calls `try pendingReplayRepo.clearReplay(ifRecordId: recordId)`, returns `record`.
  - `public func hasResumableReplay(recordId: Int64) -> Bool`, `public func replaySlotRecordId() -> Int64?`, `func replaySlotRecordIdThrowing() throws -> Int64?`.

- [ ] **Step 3: Create `TrainingSessionCoordinator+Review.swift` with distinct entry vs teardown lifecycle**

Create `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator+Review.swift`:
- `struct ReviewCommittedBaseline`: `drawings: [DrawingObject]`, `hiddenIds: [DrawingID]`, `lossy: LossyDrawingArray`, `unknownTopLevel: [ReviewArchiveWrapper.UnknownTopLevelEntry]`, `static let empty`, `func isDirty(...) -> Bool`, `knownFutureFieldPayloadsEqual`, `knownFutureEnumPayloadsEqual`.
- `struct ReviewSeedContext`: `startTickOverride: Int?`, `reviewLossy: LossyDrawingArray`, `reviewHiddenIds: [DrawingID]`, `reviewUnknownTopLevel: [ReviewArchiveWrapper.UnknownTopLevelEntry]`, `committed: ReviewCommittedBaseline`, `preloadedRecordBundle: (TrainingRecord, [TradeOperation], [DrawingObject])?`.
- `struct ReviewSessionState`: `recordId: Int64?`, `committed: ReviewCommittedBaseline`, `sessionToken: UUID?`, `revision: Int`, `autosaveTask: Task<Void, Never>?`:
  - `mutating func beginSession(recordId: Int64, committed: ReviewCommittedBaseline)`: sets `recordId`, `committed`, `sessionToken = UUID()`, `autosaveTask = nil` (drops handle without cancelling), `revision = 0` (matching original `:581-588`).
  - `mutating func teardown()`: sets `sessionToken = nil`, `autosaveTask?.cancel()`, `autosaveTask = nil`, `recordId = nil`, `committed = .empty` (leaves `revision` unchanged, matching original `endSession` `:1025-1037`).
- `extension TrainingSessionCoordinator`:
  - `loadCommittedBaselineRecovering(recordId: Int64) throws -> ReviewCommittedBaseline`:
    - MUST FIRST call `setPendingReviewCorruptToast(false)` BEFORE `reviewArchiveRepo.loadSaved(recordId: recordId)` (preserving original `:468` / `:606` reset-before-read ordering).
    - Reads `baseline`: `try reviewArchiveRepo.loadSaved(recordId: recordId) ?? []` — when `loadSaved` returns `nil` (no saved row), yields empty `baseline = []` **without** calling `clearSaved` or raising `pendingReviewCorruptToast`; ONLY if `loadSaved` throws `err` with `err.isDBCorrupted` does it call `try reviewArchiveRepo.clearSaved(recordId: recordId)`, set `setPendingReviewCorruptToast(true)`, and set `baseline = []` (other errors propagate).
    - Reads `let savedLossy = try reviewArchiveRepo.loadSavedLossy(recordId: recordId)` (propagates errors).
    - Computes `let committedLossy = try savedLossy?.lossy ?? LossyDrawingArray(drawings: baseline)` (preserving exact fallback when no saved row exists).
    - Returns `ReviewCommittedBaseline(drawings: baseline, hiddenIds: savedLossy?.hiddenIds ?? [], lossy: committedLossy, unknownTopLevel: savedLossy?.unknownTopLevel ?? [])`.
  - `review(recordId: Int64) async throws -> TrainingEngine`: calls `loadCommittedBaselineRecovering(recordId: recordId)`, builds fresh `ReviewSeedContext(startTickOverride: nil, reviewLossy: committed.lossy, reviewHiddenIds: committed.hiddenIds, reviewUnknownTopLevel: committed.unknownTopLevel, committed: committed, preloadedRecordBundle: nil)`, calls `try await buildReviewEngine(recordId: recordId, context: context)`.
  - `resumePendingReview(recordId: Int64) async throws -> TrainingEngine?`:
    - Strict precheck order BEFORE touching saved review archive:
      1. `guard try reviewArchiveRepo.reviewMarker(recordId: recordId) == .inProgress else { return nil }`
      2. Loads `working = try reviewArchiveRepo.loadWorking(recordId: recordId)` (if `err.isDBCorrupted` -> `try reviewArchiveRepo.clearWorking(recordId: recordId); return nil`; other errors propagate); **`guard let w = working else { return nil }`** BEFORE reading record bundle or saved archive.
      3. Loads `bundle = try recordRepo.loadRecordBundle(id: recordId)`; `guard (0...max(0, bundle.0.finalTick)).contains(w.stepTick) else { try reviewArchiveRepo.clearWorking(recordId: recordId); return nil }` (tick-bounds rejection discards corrupt working WITHOUT reading or clearing saved review or flipping toast).
      4. Calls `let committed = try loadCommittedBaselineRecovering(recordId: recordId)`.
      5. Builds `ReviewSeedContext(startTickOverride: w.stepTick, reviewLossy: w.lossy, reviewHiddenIds: w.hiddenOriginalIds, reviewUnknownTopLevel: w.unknownTopLevel, committed: committed, preloadedRecordBundle: bundle)` (seeds directly from `w.lossy`, `w.hiddenOriginalIds`, and `w.unknownTopLevel`; `ReviewArchiveRepository` has no `loadWorkingLossy`).
      6. Calls `try await buildReviewEngine(recordId: recordId, context: workingSeedContext)` catching ONLY `err where err == Self.invalidResumeTickError` -> `return nil` (all other errors propagate).
  - `buildReviewEngine(recordId: Int64, context: ReviewSeedContext) async throws -> TrainingEngine`:
    - Validates `normalizedUniqueIds()` before opening reader.
    - Loads bundle (`context.preloadedRecordBundle ?? recordRepo.loadRecordBundle`), resolves `file` via `cachedFile`, calls `openAndReadForRecord(file: file)` reading `LoadedReviewTrainingSet(allCandles: try reader.loadAllCandles(), meta: try reader.loadMeta())` (NO `maxTick`).
    - Checks `startTickOverride` bounds (calling `clearWorking` + throwing `Self.invalidResumeTickError`), makes `.review` engine (catch closes reader + `"E6a"` wrap), verifies endpoint via `verifyReviewLedgerEndpoint(engine:record:)` (catch closes reader + `"E6a"` wrap).
    - Exact activation sequence: `setActiveSessionCore(reader: reader, engine: engine, file: file)` → `activeStartedAt = nil` → `setActiveSessionKey(nil)` → `setActiveRecord(record)` → `engine.setReviewLossy(...)` → `reviewState.beginSession(recordId: recordId, committed: context.committed)` (NO `resetAutosaveState()`).
  - All review methods: `hasReviewInProgress`, `loadReviewMarkers`, `loadReviewMarkersThrowing`, `reviewNetChanged`, `persistReviewWorkingIfChanged`, `commitReview`, `discardReviewWorking`, `autosaveReview`, `backReview`, `endReviewSave`, `endReviewDiscard`, `abandonReview`, `flushReviewForBackground`, `fenceAndDrainReviewAutosave`.

- [ ] **Step 4: Slim `TrainingSessionCoordinator.swift` and verify compilation**

Refactor `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator.swift`:
- Retain stored properties (with `@ObservationIgnored` on `slotCleaner`, `activeFile`, `activeStartedAt`, `replayBaseline` [kept `private`], `replayHasPersisted`, `reviewState`), `init` (initializing `slotCleaner` and `reviewState`), `captureReplayBaseline(from:)`, `replayBaselineMatches(_:)`, Normal session methods (`startNewNormalSession`, `resumePending`, `saveProgress`, `finalize`, `discardSession`, `endSession` [holding the sole `replayBaseline = nil`], `pendingCheckpointStatus`, `CheckpointStatus`), Normal autosave/fence (`requestAutosave`, `flushAutosave`, `fenceAndDrainAutosaves`, `recordAutosaveError`, `resetAutosaveState`), `openReader(for:)`, shared loader helpers (`openAndReadForRecord`, `loadTrainingSetForResume`), `buildSettlementRecord`, `validateFinalizeDrawingsLossy` (called BEFORE `fenceAndDrainAutosaves()` in `finalize`), `startingCapital`, `maxTick`, `cachedFile`, `decodePosition`, `encodePosition`, `markers`, `drawdownRatio`, `startYearMonth`, `#if DEBUG` hooks (including 3rd `captureReplayBaseline(from: engine)` site), and `preview()`.
- `startNewNormalSession` uses `var loaded: LoadedTrainingSet?` (eliminating the 5-tuple `large_tuple` Error) and exact activation order: `setActiveSessionCore` → `activeStartedAt = now()` → `setActiveSessionKey(makeSessionKey())` → `setActiveRecord(nil)` → `resetAutosaveState()`.
- `resumePending` uses `loadTrainingSetForResume(file: file, errorModule: "E6a")` and exact activation order: `setActiveSessionCore` → `activeStartedAt = pending.startedAt` → `setActiveSessionKey(pending.sessionKey)` → `setActiveRecord(nil)` → `resetAutosaveState()`.
- `endSession` calls `reviewState.teardown()` (distinct from `beginSession`).
- Clean up all remaining SwiftLint findings (`line_length`, `statement_position`, `vertical_parameter_alignment`, `large_tuple`, `function_body_length`, `cyclomatic_complexity`, `file_length`, `type_body_length`).

Run compile check before touching source guards:
```bash
swift build --package-path ios/Contracts
```
Expected: Compiles cleanly with zero warnings in `Sources/`.

- [ ] **Step 5: Update `CoordinatorDefaultStyleSourceGuardTests.swift` and `TrainingEngineDrawingSessionTests.swift`**

1. In `ios/Contracts/Tests/KlineTrainerContractsTests/CoordinatorDefaultStyleSourceGuardTests.swift` (keeping the exact 3 `@Test` functions):
   - `g1_setDefaultStyle_has_exactly_five_call_sites`: retain package-wide `callSiteCount("setDefaultStyle(")` (`total == 5`, `DrawingEditRouter.swift == 2`, `TrainingEngine.swift == 1`), and verify `TrainingSessionCoordinator.swift == 1` (`resumePending`) + `TrainingSessionCoordinator+Replay.swift == 1` (`resumePendingReplay`) (= 2 in coordinator).
   - `g3_replayBaseline_captures_all_include_defaultStyle`: define a shared helper `evaluateReplayBaselineGuard(sourcesRoot: URL) throws -> [String]` using recursive `FileManager.default.enumerator(at: sourcesRoot, ...)` to discover ALL `.swift` files under `sourcesRoot` (`g3_replayBaseline_captures_all_include_defaultStyle` passes `contractsDirForGuards.appendingPathComponent("Sources")`):
     - (A1) Scans every discovered `.swift` file via `scanCode(..., keepWhitespace: true)`:
       - Verifies `TrainingSessionCoordinator.swift` declares `private var replayBaseline` (else emits `"visibility-bypass: ..."`).
       - Rejects any `&` address-of `inout` reference to `replayBaseline` / `` `replayBaseline` `` (`&replayBaseline`, `&self.replayBaseline`, `&<expr>.replayBaseline`, `` &<expr>.`replayBaseline` ``) across ALL discovered `.swift` files -> emits `"inout-bypass: <relativePathOrBasename>"` identifying each offending file.
       - Token-bounded assignment matcher for both bare `replayBaseline` and backtick-escaped `` `replayBaseline` `` (with optional `self.` / `<expr>.`, single `=`, NOT `==`) across ALL discovered `.swift` files parses complete RHS expressions: must be EITHER bare `nil` (not followed by operators/chaining tokens like `?`, `.`, `(`, `[`, `!`, `=`, `&`, `|`, `+`, `-`, `*`, `/`, `as`, `is`) OR unchained `ReplayBaseline.capture(...)`; requires exact module-wide counts of `1` `ReplayBaseline.capture(...)` assignment (in `captureReplayBaseline(from:)`) and `1` bare `nil` assignment (in `endSession()`); emits `"invalid-rhs: ..."` or `"count-mismatch: ..."`.
     - (A2) Across ALL discovered `.swift` files, counts non-declaration call sites of `captureReplayBaseline(` (excluding `func captureReplayBaseline(`) and requires exact count `3` (`2` in `TrainingSessionCoordinator+Replay.swift` + `1` in `TrainingSessionCoordinator.swift`).
     - (B) Inside `ReplayBaseline.capture` (`func capture(from` ..< `func matches(` in squeezed `TrainingSessionCoordinator+Replay.swift`), body contains `defaultStyle:engine.drawingSession.defaultStyle` (blocks hardcoded/default style).
     - (C) Inside `ReplayBaseline.matches` (`func matches(` ..< `extension TrainingSessionCoordinator` in squeezed `TrainingSessionCoordinator+Replay.swift`), body contains `defaultStyle==engine.drawingSession.defaultStyle` (blocks dropping `defaultStyle` from clean-skip).
   - `g1_g3_scanners_are_not_vacuous`: keeps `setDefaultStyleZZZ(` check AND calls `evaluateReplayBaselineGuard(sourcesRoot:)` on real temporary directory trees (`FileManager.default.temporaryDirectory`, cleaned up via `defer`) exercising the exact directory-discovery path:
     1. valid temp `Sources/` tree (`TrainingEngine/TrainingSessionCoordinator.swift` + `TrainingEngine/TrainingSessionCoordinator+Replay.swift` with `private var replayBaseline`, 1 `ReplayBaseline.capture(...)`, 1 `nil`, 3 `captureReplayBaseline(` calls) -> `[]`,
     2. differently named same-module file discovery mutation (`Other/Sneaky.swift` containing `coordinator.replayBaseline = ReplayBaseline(...)`) -> caught via real directory enumeration with `"invalid-rhs"`,
     3. Two independent `inout` mutation cases (separate temp trees so cross-file detection cannot hide behind a coordinator-local hit):
        - **3a (coordinator-local `inout`):** `mutate(&replayBaseline)` injected ONLY in `TrainingSessionCoordinator.swift` (no `Other/Sneaky.swift`) -> violations contain `"inout-bypass"` and `"TrainingSessionCoordinator.swift"`;
        - **3b (cross-file `inout`):** `mutate(&coordinator.replayBaseline)` injected ONLY in `Other/Sneaky.swift` (with an untouched valid `TrainingSessionCoordinator.swift`) -> caught via real directory enumeration and violations contain `"inout-bypass"` and `"Other/Sneaky.swift"`,
     4. null-coalescing mutation replacing the sole `replayBaseline = nil` reset with `replayBaseline = nil ?? ReplayBaseline(...)` (preserving total assignment count = `2`) -> caught with `"invalid-rhs"`,
     5. backtick-escaped mutation replacing the reset with `` self.`replayBaseline` = ReplayBaseline(...) `` -> caught with `"invalid-rhs"`,
     6. visibility-widening mutation changing `private var replayBaseline` to `internal var replayBaseline` -> caught with `"visibility-bypass"`,
     7. wrong-source mutation `defaultStyle: DrawingDefaultStyle()` in `ReplayBaseline.capture` -> non-empty violation,
     8. missing-comparison mutation omitting `defaultStyle ==` in `ReplayBaseline.matches` -> non-empty violation.
2. In `ios/Contracts/Tests/KlineTrainerContractsTests/TrainingEngineDrawingSessionTests.swift:831-833`:
   - Update `setReviewLossy(` allowlist to `$0.file.hasSuffix("/TrainingEngine/TrainingSessionCoordinator+Review.swift") || $0.file.hasSuffix("/TrainingEngine/TrainingEngine.swift")`.

- [ ] **Step 6: Verify Host `swift test`, frozen contract tests, and SwiftLint/Lizard metrics**

Run:
```bash
swift test --package-path ios/Contracts
pytest backend/tests/test_frozen_contract_texts.py -q
QUALITY_VENV="/Users/maziming/Coding/Prj_Kline trainer/.venv" ./scripts/quality-check.sh --swift --json-dir /tmp/kline-quality-track-d-t3
```
Expected:
- All host Swift tests pass (0 skipped, 0 failures).
- `pytest backend/tests/test_frozen_contract_texts.py -q` passes.
- `TrainingSessionCoordinator.swift` < 500 lines and class body < 350 lines; 0 SwiftLint Errors across `TrainingSessionCoordinator*.swift` and `PendingSlotCleaner.swift`; `resumePendingReplay` CCN ≤ 10.

- [ ] **Step 7: Commit Task 3**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/PendingSlotCleaner.swift \
        ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator.swift \
        ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator+Replay.swift \
        ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator+Review.swift \
        ios/Contracts/Tests/KlineTrainerContractsTests/CoordinatorDefaultStyleSourceGuardTests.swift \
        ios/Contracts/Tests/KlineTrainerContractsTests/TrainingEngineDrawingSessionTests.swift
git commit -m "refactor(ios): modularize TrainingSessionCoordinator and update source guards"
```

---

### Task 4: Full Verification Gate, Before/After Metrics Comparison & Pre-PR Review

**Files:**
- Verify only (no production/test code edits unless fixing a verification finding)

- [ ] **Step 1: Verify branch diff stays strictly within allowed scope**

Run:
```bash
git diff --name-only origin/main...HEAD
```
Expected: Only the 6 Swift production files (3 modified + 3 created), 3 Swift test files (`CoordinatorDefaultStyleSourceGuardTests.swift`, `TrainingEngineDrawingSessionTests.swift`, `ReviewPersistenceTests.swift`), and this plan file under `docs/superpowers/plans/`. ZERO changes to `TrainingEngine.swift`, `TrainingView.swift`, `RenderStateBuilder.swift`, `KLineView*.swift`, `ios/**/Drawing/**`, `ios/**/UI/Drawing*`, `Models.swift`, `backend/**`, `docs/runbooks/**`, `scripts/quality-check.sh`, `.swiftlint.yml`, `ruff.toml`, or `.github/workflows/**`.

- [ ] **Step 2: Run Host Swift tests, Mac Catalyst gate, iOS Simulator build, and Python frozen guard**

Catalyst baseline references:
- `.github/scripts/catalyst-total-baseline.txt` = `2180` (allowed `±30`: `[2150, 2210]`; expected observed `2181` from the 1 new `JSONObjectScan` test in `ReviewPersistenceTests.swift`).
- `.github/scripts/catalyst-uikit-baseline.txt` = `126` UIKit-gated tests (must remain exact `126` passed).

Run:
```bash
swift test --package-path ios/Contracts
bash .github/scripts/catalyst-gate.test.sh
rm -rf /tmp/catalyst.xcresult /tmp/catalyst-build.log
(cd ios/Contracts && set -o pipefail && xcodebuild test \
  -scheme KlineTrainerContracts-Package \
  -destination 'platform=macOS,variant=Mac Catalyst' \
  -only-testing:KlineTrainerContractsTests \
  -derivedDataPath /tmp/derived \
  -resultBundlePath /tmp/catalyst.xcresult 2>&1 | tee /tmp/catalyst-build.log)
bash .github/scripts/catalyst-gate.sh /tmp/catalyst-build.log
xcodebuild build -project ios/KlineTrainer/KlineTrainer.xcodeproj -scheme KlineTrainer -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO
pytest backend/tests/test_frozen_contract_texts.py -q
```
Expected: Every command exits 0; full host `swift test` total count increases cleanly from baseline `N` at `03d4c8f4` to `N + 1` at `HEAD` with 0 failures and 0 skipped; Catalyst gate outputs `GATE PASS` with `2181` tests (`2150..2210` around baseline `2180`) and exact `126` UIKit-gated passes (matching `.github/scripts/catalyst-total-baseline.txt` = `2180` and `.github/scripts/catalyst-uikit-baseline.txt` = `126` lines); iOS Simulator build reports `BUILD SUCCEEDED`; `pytest` passes all tests.

- [ ] **Step 3: Capture final `./scripts/quality-check.sh --swift` metrics & compile commit-tagged Before/After table**

Run:
```bash
QUALITY_VENV="/Users/maziming/Coding/Prj_Kline trainer/.venv" ./scripts/quality-check.sh --swift --json-dir /tmp/kline-quality-track-d-after
```
Record exact `origin/main` (`03d4c8f4`) vs branch `HEAD` (commit SHA) values for CCN, CogC, Max Nesting, `file_length`, `type_body_length`, and SwiftLint findings across every touched/created Swift file.

- [ ] **Step 4: Run L2 Independent Pre-PR Review (`Review Routing V1.7.1`)**

Submit the full branch diff (`git diff origin/main...HEAD`), verification command outputs (host `swift test` count `N` -> `N + 1`, filter counts including exact 1-match `jsonObjectScanEdgeSemantics`, Catalyst counts vs `.github/scripts/catalyst-total-baseline.txt` `2180` / `.github/scripts/catalyst-uikit-baseline.txt` `126`, iOS Simulator build, pytest), and commit-tagged before/after quality metrics to an independent L2 reviewer via `omp` (`review-models.yaml`) and record the verdict (`PASS`).
