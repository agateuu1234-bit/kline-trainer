# WP-A8 Implementation Plan: Deterministic Finite-Precision VPVR Replacement & Preset Chip Narrow-Width Fix

> **For Implementer:** Execute this plan step-by-step using `superpowers:executing-plans`.

- **Goal:** Replace heuristic error-interval ranking and guarded Value Area (VA) cutoff machinery in `VpvrCalculator.swift` with the approved Option A deterministic finite-precision chart model, and resolve the preexisting narrow-width preset-chip line-wrapping defect inside `ChartIndicatorsVpvrSection.swift`.
- **Architecture:**
  1. **Numerical Replacement (W3 Core):** Keep canonical `(barLow, barHigh, close, open, volume)` sorting and clean 106-bit `DoubleDouble` arithmetic (`VpvrCalculator.swift`), remove all heuristic error tracking (`nbErr`, `upErr`, `downErr`, `bucketErr`, `shareErr`, `ovErr`, `ovSubErr`, `subGuard`, `pairTol`, `neighborTol`, `accErr`, `lhsTol`, `0x1p104` cutoff, unreachable `clampedBuckets == 1` branch), store `totalVolume: Double` directly on `VpvrBucket` (preserving default-nil source compatibility in `VpvrBucket.init`), and enforce measurable observable ULP conservation and strict POC/VA comparisons.
  2. **Preexisting A8 UI Regression Fix (Isolated):** Confined solely to `ChartIndicatorsVpvrSection.swift` layout so all four preset chips (`16`, `24`, `36`, `48`) and the separate `"分档数：..."` bin-count label render single-line, intact, and untruncated in the reproduced `402pt` iPhone 17 Pro portrait configuration at default text size across both quick-sheet and global-settings cards' actual measured widths (measured from screenshots; no guessed width and no unbounded width claim), without modifying global styles or `IndicatorCandidateChipButton`.
- **Tech Stack:** Swift 6, SwiftPM (`ios/Contracts`), Swift Testing, SwiftUI, UIKit, XCUITest, Mac Catalyst, iOS Simulator (`IPHONEOS_DEPLOYMENT_TARGET = 17.6`, zero external dependencies).
- **Authoritative Spec:** [2026-12-18-wp-a8-deterministic-vpvr-design.md](../specs/2026-12-18-wp-a8-deterministic-vpvr-design.md) (Technical Coordinator approved; Independent L3 Spec Review `PASS` R3 @ `a8a728c8`).
- **Global Constraints:**
  - `$0.00` new cash spend; `ios/**` strictly serial track behind `origin/main @ 431956e1` (`CONTRACT_VERSION = "1.24"`).
  - Prior R1–R8 Pre-PR gate (`7ef16600`, `8/8`) remains permanently sealed; never reset or reuse prior rounds.
  - Zero edits to `backend/**`, `CONTRACT_VERSION`, `Models.swift`, `AppDBMigrations*`, UI/config/theme/render-wiring outside `ChartIndicatorsVpvrSection.swift`, new caching layers (`VpvrCache` excluded), or locked legacy test files (`ModelsTests.swift`, `RenderStateBuilderTests.swift`, `StealthSkinTests.swift`, `ChartIndicatorConfigTests.swift`).
  - Zero compiler warnings in `ios/Contracts/Sources/`.

---

## Dependency Graph & Commit Checkpoints

1. **Task 1 (`VpvrCalculatorTests.swift`)** -> Failing TDD tests for W3 replacement & all §4 regressions (applying Spec §3.3 repeating-fraction bounds while retaining exact contract tie assertions, asserting R8.1b `51`/`61` bucket totals + POC `4`, and confirming red on R8.1a, R8.1b(a), R8.2, and R8.3).
2. **Task 2 (`VpvrCalculator.swift`)** -> Deterministic finite-precision replacement; resolve repeating-fraction bounds per §3.3 before confirming 100% green -> **Commit 1:** `refactor(wp-a8): replace VPVR error-interval ranking with deterministic finite-precision model`.
3. **Task 3 (`ChartIndicatorsVpvrSection.swift` + XCUITest evidence)** -> Narrow-width preset-chip fix verified on `402pt` iPhone 17 Pro portrait simulator (default text size) with rendered screenshots measuring both cards' actual widths and confirming single-line untruncated chips + bin-count label -> **Commit 2:** `fix(wp-a8): prevent preset chip line wrapping in ChartIndicatorsVpvrSection at narrow widths`.
4. **Task 4 (Perf validation, full verification matrix & baseline sync if counts change)** -> Optimized 240-bar benchmark, isolated-DerivedData Mac Catalyst run with saved `.xcresult`, baseline sync across all 6 files if either total or UIKit count changes, unconditional execution of both `catalyst-gate.sh` and `catalyst-gate.test.sh`, iOS Simulator build, `quality-check.sh`, and `git diff --stat` + `git diff --check` -> **Commit 3 (only if baseline files changed):** `chore(wp-a8): sync Catalyst baselines for deterministic VPVR tests`.
5. **Task 5 (W3/L3 Independent Experience Review, Pre-PR Review & Sanitized Public PR)** -> `5.1` sanitized export to `feat/wp-a8-deterministic-vpvr` -> `5.2` full Task 4 re-verification on public SHA + executor visual evidence + independent Experience Review -> `5.3` independent L3 Pre-PR Review on same public SHA -> `5.4` push, PR, CI, and merge.

---

## Task 1: TDD Red Phase — Update & Strengthen `VpvrCalculatorTests.swift`

**Files:**
- Modify: `ios/Contracts/Tests/KlineTrainerContractsTests/Render/VpvrCalculatorTests.swift`

- [ ] **1.1** Inspect existing test functions in `VpvrCalculatorTests.swift` and augment existing functions in-place where practical (avoiding unnecessary `@Test` count inflation while keeping full assertion visibility; only add new `@Test` functions where distinct isolation is needed).
- [ ] **1.2** Preserve all existing §4 invariants without weakening any passing assertion:
  - Empty/zero-volume/non-finite rejection (`nil`), `8...72` clamping, zero future leakage (`<= currentTick` via `RenderStateBuilder.make`), intraday/disabled gating (`nil`).
  - R2 (`[3, 75] + [49, 53] @ 24` -> `pocIndex == 15`), R3 (`10.125`, `0.25..0.5`, `49..53.001`), R4 (`base = 2^52`, `1e12` vs `1e12 + 1` POC & VA), R5 (`[-8, 8] + [-0.3, 0.3]`, `[1, 16385] + [8193 ± 2^-30]`), R6 (`[0, 0.3] + [0.1, 0.2] @ 24` -> `pocIndex == 9`, `±greatestFiniteMagnitude` guard `nil`, flat `greatestFiniteMagnitude` finite output, `[±1e300] + [±Double.leastNonzeroMagnitude]`, `[0, 1e300] + [least, 2*least]`), R7 (`[10.01..10.17] @ 16` -> `pocIndex == 15`, flat `1 + 2^53 + 1`, VA `0.8`/`0.68`/`0.7999999`/`0.8.nextUp`).
- [ ] **1.3** Add/strengthen explicit §3.2 & §4 checks (red against `7ef16600` where R8 bugs exist):
  - **R8.1a:** `16` bins `[(6.84, 8.28, 16), (6.84, 6.84, 2), (6.93, 7.93, 2), (7.19, 8.19, 2), (8.28, 8.28, 2)]` (`1/5070602400912913102387185451008` lead) -> `#expect(state.pocIndex == 15)`.
  - **R8.1b (both cases):** (a) `[-1e300, +1e300]` (`vol 8`) + `[-Double.leastNonzeroMagnitude, +Double.leastNonzeroMagnitude]` (`vol 100`) + flat `(0, 0, 10)` @ `8` bins -> explicitly assert `#expect(state.buckets[3].totalVolume == 51.0)`, `#expect(state.buckets[4].totalVolume == 61.0)`, and `#expect(state.pocIndex == 4)` (reserving `51`/`61` for case (a)); (b) retain origin-shift companion `[1, 16385]` (`vol 8`) + `[8193 - 2^-30, 8193 + 2^-30]` (`vol 100`) + flat `(0, 0, 10)` @ `8` bins (expected green on the old implementation): central boundary is `8192.5`, so the narrow bar lands wholly in bucket `4`; assert `#expect(state.buckets[3].totalVolume == 1.00006103515625)`, `#expect(state.buckets[4].totalVolume == 101.00006103515625)`, and `#expect(state.pocIndex == 4)`.
  - **R8.2:** Split flat `up = (1 << 53) + 1, down = 1` -> `#expect(state.buckets[0].totalVolume == Double((1 << 53) + 2))` alongside `state.totalVolume` and `state.maxBucketVolume`.
  - **R8.3:** `d = 10^16` (`d/4 + 1` vs `d/4` @ `valueAreaRatio = 0.5000000000000001`) -> VA expands to `[0...7]`.
  - **Observable conservation helper (§3.2(1)–(3)):** Write a reusable test assertion helper in `VpvrCalculatorTests.swift` verifying across **all** non-nil test fixtures (unsplit, R8.2, split mixed-direction, permutations, extreme-scale):
    1. `state.totalVolume` vs `Double(V_exact)` (`0 ulp` when integer sum fits 106 bits, `<= 1 ulp` otherwise; exact on flat cases including R8.2).
    2. Fixed ascending-index `Double` sum of `bucket.totalVolume` vs `state.totalVolume` within `<= n * ulp(state.totalVolume)`.
    3. Separate directional sums: ascending-index `sum(bucket.upVolume)` vs `Double(U_exact)` within `<= n * ulp(Double(U_exact))` (`0.0` exact if `U_exact == 0`), `sum(bucket.downVolume)` vs `Double(D_exact)` within `<= n * ulp(Double(D_exact))` (`0.0` exact if `D_exact == 0`), `sum(up) + sum(down)` vs `state.totalVolume` within `<= 2 * n * ulp(state.totalVolume)`, and per-bucket `abs((upVolume + downVolume) - bucket.totalVolume) <= 2 * ulp(bucket.totalVolume)`.
  - **Dedicated `n = 8` mixed-direction split fixture (§4):** Over `[0.0, 8.0]` with `(o:0.5,h:4.0,l:0.0,c:3.5,v:400)`, `(o:5.5,h:6.0,l:2.0,c:2.5,v:800)`, `(o:6.25,h:8.0,l:6.0,c:7.75,v:60)`, `(o:3.75,h:3.75,l:3.25,c:3.25,v:50)` asserting exact per-bucket `(up, down, total)`—`0..1: (100,0,100)`, `2: (100,200,300)`, `3: (100,250,350)`, `4..5: (0,200,200)`, `6..7: (30,0,30)`—plus `U_exact = 460`, `D_exact = 850`, `totalVolume = 1310`, `pocIndex = 3`.
  - **Signed-zero & permutation invariance + non-finite ratio fallback:** Permutations with `-0.0` vs `+0.0` coordinates yield `lhs == rhs` numerically; `valueAreaRatio = .nan / .infinity / -.infinity` falls back to `0.70`; `VpvrBucket` default `init` compatibility check (`totalVolume == upVolume + downVolume` when omitted).
  - **Repeating fractions (`1/3`, `1/7`, `1/13`) & contract ties:** Retain exact tie assertions wherever the contract requires them (`R2` `[3,75]+[49,53]`, `R3` `10.125`, `R5` `[-8,8]` and `8193±2^-30`, `R6` `[0,0.3]+[0.1,0.2]`, `±1e300+±least`, and `VA` neighbor tie). For `1/3`, `1/7`, and `1/13`, retain existing fixtures and permutation checks (`forward == reversed == interleaved`); apply Spec §3.3 bounded deterministic tie semantics before the green checkpoint (keep `pocIndex == 0` / `2.0` where strict 106-bit evaluation still produces `0`, otherwise bind `pocIndex` to the tied flat-topped range `0...3` / `0...7` / `0...13`).
- [ ] **1.4** Run `swift test --package-path ios/Contracts --disable-sandbox --filter VpvrCalculatorTests` and confirm expected failures on R8.1a, R8.1b(a) (`51`/`61` + POC `4`), R8.2, and R8.3 (while noting R8.1b(b) origin-shift companion is expected green on the old implementation) before touching `VpvrCalculator.swift`.

---

## Task 2: Replace Heuristic Machinery in `VpvrCalculator.swift`

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/Render/VpvrCalculator.swift`

- [ ] **2.1** Update `VpvrBucket`: store `public let totalVolume: Double` directly and provide `init(index: Int, lowPrice: Double, highPrice: Double, upVolume: Double, downVolume: Double, totalVolume: Double? = nil)` defaulting `self.totalVolume = totalVolume ?? (upVolume + downVolume)`.
- [ ] **2.2** Strip all heuristic error-interval and tolerance-cutoff machinery from `VpvrCalculator.swift`:
  - Remove `addWithError`, `subWithError`, `nbErr`, `upErr`, `downErr`, `bucketErr`, `shareErr`, `ovErr`, `ovSubErr`, `subGuard`, `pairTol`, `neighborTol`, `accErr`, `exactMul` (`0x1p104` cutoff), `lhsTol`, and `1.0 + 0x1p-40` scaling.
  - Remove dead `clampedBuckets == 1` condition on the fast path (`bucketCount` is clamped to `8...72`), leaving only `rawSpan.isFinite && rawSpan <= epsilon`.
- [ ] **2.3** Implement clean deterministic finite-precision policy per Spec §3.1–§3.3:
  - Canonical sort by `(barLow, barHigh, close, open, volume)`; overflow-safe `midpoint` (`sum.isFinite ? sum * 0.5 : a * 0.5 + b * 0.5`); `max(|minLow|, |maxHigh|) <= 1e300` multi-bucket domain guard.
  - Unscaled `nb[k]` boundaries in 106-bit `DoubleDouble`; zero-width `close` clamped into `[minLow, maxHigh]`; full-containment direct assignment; narrow/skip non-overlapping buckets on monotonic `nb` where appropriate without introducing any error/tolerance heuristic.
  - Store `bucketTotalsDD[idx].toDouble` into `VpvrBucket.totalVolume`; set `maxBucketVolume = pocVolDD.toDouble`.
  - Strict `DoubleDouble.compare` for POC (`> 0`, lower index wins ties), VA loop termination (`< 0` on `acc * den` vs `total * num` with `parseDecimalRatio` and `!isFinite -> 0.70`), and VA neighbor selection (`>= 0`, `upper + 1` wins ties).
- [ ] **2.4** Run `swift test --package-path ios/Contracts --disable-sandbox --filter Vpvr`; resolve any repeating-fraction `pocIndex` expectations strictly per Spec §3.3 bounded deterministic tie semantics before the green checkpoint (keeping `pocIndex == 0` if passing, and retaining all exact contract tie assertions elsewhere without weakening conservation or permutation checks).
- [ ] **2.5** Re-run `swift test --package-path ios/Contracts --disable-sandbox --filter Vpvr` and confirm 100% pass (including R8.1b `51`/`61` + POC `4` and all §4 invariants) and `0` `Sources/` warnings.
- [ ] **2.6** **Commit 1:** Commit `VpvrCalculator.swift` and `VpvrCalculatorTests.swift` (`refactor(wp-a8): replace VPVR error-interval ranking with deterministic finite-precision model`).

---

## Task 3: Preexisting A8 UI Regression — Fix Preset Chip Wrapping in `ChartIndicatorsVpvrSection.swift`

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/ChartIndicatorsVpvrSection.swift`
- Verify (read-only / existing tests + temporary XCUITest): `ios/Contracts/Tests/KlineTrainerContractsTests/Render/VpvrUIKitRenderTests.swift`

- [ ] **3.1** Fix narrow-width wrapping strictly inside `ChartIndicatorsVpvrSection.swift` (no changes to `IndicatorCandidateChipButton` or global styles; preserve toggle binding, skin tinting, `resolvedCopy`, and `DisplayTextSanitizer`):
  - Reorganize the preset-chip row (`"分档数：\(count)"` and `VPVRConfig.presetBucketCounts`) cleanly within `ChartIndicatorsVpvrSection` so all four chips (`16`, `24`, `36`, `48`) and the `"分档数：..."` label render single-line, intact, and untruncated on the reproduced `402pt` iPhone 17 Pro portrait configuration at default text size across both quick-sheet and global-settings cards' actual measured widths (without making unbounded width claims).
- [ ] **3.2** Run `swift test --package-path ios/Contracts --disable-sandbox --filter Vpvr` (host SwiftPM) and Mac Catalyst `xcodebuild test -scheme KlineTrainerContracts-Package -destination 'platform=macOS,variant=Mac Catalyst' -only-testing:KlineTrainerContractsTests/VpvrUIKitRenderTests` (`#if canImport(UIKit)`).
- [ ] **3.3** Re-run temporary XCUITest and capture rendered screenshots on the **402pt iPhone 17 Pro portrait simulator** (default text size) for both **In-Session Quick Sheet** and **Global Settings**:
  - Because `IndicatorCandidateChipButton` supplies a sanitized accessibility label independently of its rendered `Text`, do not rely on accessibility labels or button height alone: measure and record both cards' actual rendered widths from screenshots (no guessed width), and verify visually in captured screenshots (alongside temporary XCUITest checks) that all four chip digits (`16`, `24`, `36`, `48`) and the separate `"分档数：..."` bin-count label are visible, single-line, intact, and untruncated.
  - Clean up any temporary XCUITest files after capturing evidence so `git status` stays clean.
- [ ] **3.4** **Commit 2:** Commit `ChartIndicatorsVpvrSection.swift` (`fix(wp-a8): prevent preset chip line wrapping in ChartIndicatorsVpvrSection at narrow widths`).

---

## Task 4: Optimized Performance Validation, Full Verification Matrix & Baseline Sync

**Files (only if test counts changed):**
- Check/Modify only if either derived total or UIKit count changes (always run both gate scripts even when counts are unchanged): `.github/scripts/catalyst-gate.test.sh`, `.github/scripts/catalyst-total-baseline.txt`, `.github/scripts/catalyst-uikit-baseline.txt`, `.github/scripts/fixtures/all-passed.tests.json`, `.github/scripts/fixtures/pass-main-current.log`, `docs/superpowers/acceptance/2026-09-01-finalize-alert-truthful-exit.md`

- [ ] **4.1** **Optimized/Release Performance Validation (§6):** Run an optimized Release benchmark comparing `VpvrCalculator.compute` at `240` visible bars with `24` and `72` buckets (`swift test --package-path ios/Contracts --disable-sandbox -c release ...` or release XCTest/Swift Testing measure) and record actual observed timings without guessing or adding unrequested hard gates. Ensure any temporary benchmark harness is not left dirty if unretained.
- [ ] **4.2** **Host SwiftPM:** `swift test --package-path ios/Contracts --disable-sandbox` (confirm `0` failures, `0` `Sources/` warnings).
- [ ] **4.3** **Cold Mac Catalyst (Canonical CI Procedure — Isolated DerivedData + Bound Result Bundle):** Allocate unique fresh absolute paths `<catalyst-dd>`, `<catalyst-xcresult>`, and `<catalyst-log>` (matching `.github/workflows/catalyst-build.yml` lines 62–70 with only those fresh absolute path substitutions). Start this subshell at the repo root. It enters `ios/Contracts` with `set -o pipefail`: `(cd ios/Contracts && set -o pipefail && xcodebuild test -scheme KlineTrainerContracts-Package -destination 'platform=macOS,variant=Mac Catalyst' -only-testing:KlineTrainerContractsTests -derivedDataPath "<catalyst-dd>" -resultBundlePath "<catalyst-xcresult>" 2>&1 | tee "<catalyst-log>")`. Require pipeline exit `0` before consuming artifacts. Then from the repo root, bind `CATALYST_RESULT_BUNDLE` to extract actual total/UIKit counts and test nodes from that fresh bundle with overrides unset: `env -u CATALYST_RESULT_TESTS_SCRIPT -u UIKIT_EXPECTED_TESTS_SCRIPT -u CATALYST_TOTAL_BASELINE_FILE CATALYST_RESULT_BUNDLE="<catalyst-xcresult>" bash .github/scripts/catalyst-result-tests.sh "<catalyst-log>"` and `python3 .github/scripts/uikit-expected-tests.py`.
- [ ] **4.4** **Catalyst Baseline Sync, Real Gate & Separate Fixture Self-Test (Repo Root):** If either derived total or UIKit count changes, synchronize all 6 baseline/fixture files from Task 4.3's `<catalyst-xcresult>` and `<catalyst-log>` (retaining actual test nodes and diagnostics while sanitizing machine identifiers); otherwise leave baselines unchanged. **Always** run from the repo root even when counts are unchanged: first run the real gate bound separately to the fresh bundle with all gate overrides unset (`env -u CATALYST_RESULT_TESTS_SCRIPT -u UIKIT_EXPECTED_TESTS_SCRIPT -u CATALYST_TOTAL_BASELINE_FILE CATALYST_RESULT_BUNDLE="<catalyst-xcresult>" bash .github/scripts/catalyst-gate.sh "<catalyst-log>"` -> `GATE PASS`); then run the self-test **separately** in its fixture context without live bundle/override env (`env -u CATALYST_RESULT_BUNDLE -u CATALYST_RESULT_TESTS_SCRIPT -u UIKIT_EXPECTED_TESTS_SCRIPT -u CATALYST_TOTAL_BASELINE_FILE bash .github/scripts/catalyst-gate.test.sh` -> `0` failed).
- [ ] **4.5** **iOS Simulator Build:** `xcodebuild build -project ios/KlineTrainer/KlineTrainer.xcodeproj -scheme KlineTrainer -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO` (`** BUILD SUCCEEDED **`, `0` `Sources/` warnings).
- [ ] **4.6** **Incremental Quality & Diff Hygiene (Working Tree + Committed):** Run `scripts/quality-check.sh --incremental --swift --shell --base origin/main --enforce-mode lint` (`blocking=0`), `git diff --stat origin/main` (covering both committed changes and uncommitted Task 4.4 baseline edits, verifying zero edits to `backend/**`, `CONTRACT_VERSION`, `Models.swift`, `AppDBMigrations*`, locked legacy tests, global styles, or other WP scopes), and `git diff --check origin/main` (zero whitespace/conflict-marker errors); if Task 4.7 commits synced baselines, re-run `git diff --stat origin/main..HEAD` and `git diff --check origin/main..HEAD` after Commit 3.
- [ ] **4.7** **Commit 3 (if baselines updated):** Commit synced baseline files (`chore(wp-a8): sync Catalyst baselines for deterministic VPVR tests`).

---

## Task 5: Sanitized Public Export, Independent W3/L3 Reviews & PR Merge

- [ ] **5.1** **Sanitized Public Export (Pre-Review):** Preserve `feat/wp-a8-vpvr` and audit records locally. From verified latest `origin/main`, export final source tree without private branch history to `feat/wp-a8-deterministic-vpvr`. Exclude owner verbatim/private metadata, sanitize machine identifiers in fixtures while retaining actual test nodes and diagnostics, and verify source/test parity plus `bash .github/scripts/catalyst-gate.test.sh`.
- [ ] **5.2** **Public SHA Verification-Only & Experience Review:** On `feat/wp-a8-deterministic-vpvr`, record and pin the public `HEAD` SHA and assert a clean working tree (`git status --short` empty) before starting, after verification, and continuously through review and push. Re-execute Task 4.1–4.6 checks strictly in **verification-only** mode (explicitly overriding Task 4.4 baseline sync: forbid modifying baselines, fixtures, source, `HEAD`, or any tracked files) using fresh unique absolute paths (`<public-catalyst-dd>`, `<public-catalyst-xcresult>`, `<public-catalyst-log>`) plus committed-tree diff checks (`git diff --stat origin/main..HEAD` and `git diff --check origin/main..HEAD`). Fail immediately on any baseline/count mismatch, tracked/untracked drift, or SHA change; if any correction is required, fix separately, commit a new SHA, and re-run fresh full verification and impacted reviews without resetting review budgets. Capture executor rendered screenshots on the `402pt` iPhone 17 Pro portrait simulator (default text size) measuring both quick-sheet and global-settings cards' actual rendered widths and confirming single-line untruncated chip digits (`16`, `24`, `36`, `48`) and `"分档数：..."` label alongside 4-skin/intraday checks, then pass a separate independent Product Experience Review.
- [ ] **5.3** **Independent L3 Pre-PR Review:** Submit `origin/main..HEAD` on the same public SHA against the spec for fresh L3 Pre-PR Review (no old gate reset).
- [ ] **5.4** **Push, PR, CI & Merge:** Push ONLY reviewed `feat/wp-a8-deterministic-vpvr`, open PR, confirm CI green, and merge per standing authorization.

---

## Risks & Mitigations
1. **Repeating-fraction test assertions:** Legacy `orderInvarianceAndRepeatingFractionTies` asserted `pocIndex == 0` under heuristic error tolerances. *Mitigation:* Retain existing fixtures and permutation checks; preserve `pocIndex == 0` if it passes cleanly, otherwise bind assertions to §3.3 deterministic tied-set bounds without weakening conservation or permutation checks.
2. **Catalyst baseline drift:** Adding new `@Test` functions shifts Catalyst total counts and fails `catalyst-gate.sh` until all 6 baseline/fixture files are synchronized. *Mitigation:* Prefer augmenting existing `VpvrCalculatorTests` functions where clean, and re-run Cold Catalyst + `catalyst-gate.sh` + `catalyst-gate.test.sh` immediately on any count change.
3. **UI regression scope creep:** Fixing `'24'` wrapping by editing `IndicatorCandidateChipButton` could alter other indicator sections. *Mitigation:* Confine edits strictly to `ChartIndicatorsVpvrSection.swift` and verify via `402pt` iPhone 17 Pro portrait rendered screenshots (measuring both cards' actual widths) + temporary XCUITest + `VpvrSkinAndCopyTests`.
4. **Linked worktree git writes:** Standard sandbox blocks `git add`/`git commit` writes to the shared `.git/worktrees/` metadata dir; run git commit steps cleanly per workspace rules with zero scratch residue.
