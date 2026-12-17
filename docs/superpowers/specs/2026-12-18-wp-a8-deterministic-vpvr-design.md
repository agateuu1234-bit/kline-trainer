# WP-A8 W3 Design Specification: Deterministic Finite-Precision VPVR Calculator

- **Target Path:** `docs/superpowers/specs/2026-12-18-wp-a8-deterministic-vpvr-design.md`
- **Work Package / Tier:** `WP-A8` (`P1-1b`) — `W3 / L3` (substantial policy replacement under owner-approved Option A and Coordinator technical delegation)
- **Prior Gate Status:** Pre-PR Review R1–R8 (`dc0f28e5..7ef16600`) permanently sealed `BLOCKED` (`8/8`); never reset or reused
- **Base / Contract:** `origin/main` `431956e1` (`CONTRACT_VERSION = "1.24"`); `$0.00` spend, zero external dependencies, `ios/**` serial track

---

## 1. Intent, Scope & Hard Boundaries

### Intent & Why
Rounds R1–R8 failed to converge because `VpvrCalculator.swift` attempted to guarantee exact algebraic ties on repeating binary fractions (`1/3`, `1/7`, `1/13`) simultaneously with arbitrary 1-ULP discrimination by layering heuristic error-interval bounds (`shareErr`, `bucketErr`, `subGuard`, `pairTol`, `neighborTol`) and guarded VA tolerances (`0x1p104` cutoff, `lhsTol`). In R8, those error-interval heuristics swallowed genuine leads and halted VA expansion prematurely.

This W3 specification defines a **genuine policy replacement** of bucket volume allocation, ranking, and Value Area (VA) comparison semantics under approved Option A—replacing error-interval inference with a simpler deterministic finite-precision chart model.

### Scope & Hard Boundaries
- **In scope (numerical calculator only):** `VpvrCalculator.swift` (`VpvrBucket`, `VpvrRenderState`, `VpvrCalculator.compute`) and corresponding unit/regression coverage in `VpvrCalculatorTests.swift`.
- **Preserved unchanged:** All existing UI (`ChartIndicatorsVpvrSection.swift`, `ChartIndicatorsOverviewView.swift`, `DisplayTextSanitizer.swift`), config (`ChartIndicatorConfig*.swift`), theme (`Theme*.swift`), render wiring (`KLineView+VPVR.swift`, `KLineView.swift`, `KLineRenderState.swift`, `RenderStateBuilder+*.swift`), and `VpvrUIKitRenderTests.swift`.
- **Explicit exclusions:** No new caching layers, no UI changes, no edits to `backend/**`, `CONTRACT_VERSION`, `Models.swift`, `AppDBMigrations*`, or locked legacy test files (`ModelsTests.swift`, `RenderStateBuilderTests.swift`, `StealthSkinTests.swift`, `ChartIndicatorConfigTests.swift`).

---

## 2. Approaches Evaluated

| Approach | Policy Model | Tradeoff | Decision |
|---|---|---|---|
| **Option A: Deterministic Finite-Precision Chart Model** | Canonical candle ordering + extended fixed-precision (106-bit) arithmetic, strict comparisons, and decimal-rational VA cross-multiplication without error intervals. | Repeating-fraction algebraic ties follow deterministic finite-precision rounding; permutation invariance, binary64 boundaries, and real leads hold cleanly with minimal code. | **Selected** (Owner-approved; Coordinator-delegated) |
| **Option B: Bounded Rational / `BigInt` Arithmetic** | Arbitrary-precision exact numerator/denominator accumulation and comparison. | Achieves exact algebraic repeating-fraction ties, at the cost of `BigInt` machinery and allocation/CPU overhead disproportionate to a 24-bin UI overlay. | **Rejected** |
| **Option C: Heuristic Error-Interval Ranking (`7ef16600`)** | Per-bucket floating-point error bounds (`0x1p-102`, `subGuard`) + `0x1p104` VA cutoff. | Structurally brittle: error intervals invert real leads (`R8.1a`, `R8.1b`) and cutoff thresholds halt VA early (`R8.3`). | **Abandoned** |

---

## 3. Replacement Policy & Mathematical Model

### 3.1 Input Filtering, Guard Rails & Canonical Ordering
- **Valid candle domain:** Retain only candles with `volume > 0` and finite `open`, `high`, `low`, `close` (matching `KLineCandle` IEEE-754 binary64 + `Int64` and PostgreSQL/QMT `DOUBLE PRECISION` + `BIGINT` contracts). Normalize per-bar `[barLow, barHigh] = [min(low, high), max(low, high)]`; direction is up when `close >= open`, down otherwise. Return `nil` if no valid candles exist.
- **Bucket clamping:** Clamp `bucketCount` to `[VPVRConfig.minBuckets, VPVRConfig.maxBuckets]` (`8...72`).
- **Canonical ordering:** Sort valid candles deterministically by `(barLow, barHigh, close, open, volume)` prior to accumulation so any permutation of identical candle values executes in identical order. Equal inputs (including `-0.0` vs `+0.0` under IEEE-754 numerical equality) yield numerically equivalent `VpvrRenderState` outputs (`lhs == rhs`).
- **Near-flat single-bucket fast path:** Because `bucketCount` clamps to `8...72`, `clampedBuckets == 1` is unreachable and omitted. Only `rawSpan.isFinite && rawSpan <= 1e-9` (where `rawSpan = maxHigh - minLow`) takes the single-bucket path, accumulating `Int64` volumes in extended precision across finite prices up to `Double.greatestFiniteMagnitude`, with `pocIndex = 0`, `vaLowerIndex = 0`, `vaUpperIndex = 0`, `valPrice = minLow`, `vahPrice = maxHigh`, and `pocPrice = safeMidpoint(minLow, maxHigh)`.
- **Multi-bucket domain guard:** Multi-bucket partitioning requires `rawSpan.isFinite && max(abs(minLow), abs(maxHigh)) <= 1e300`, returning `nil` outside that domain to prevent `inf`/`NaN` in `72 * price` boundary expressions.

### 3.2 Boundary Geometry & Volume Allocation Policy
- **Unscaled IEEE-754 binary64 boundaries:** Define bucket boundaries in extended finite precision via exact unscaled interpolation `nb[k] = (n - k) * minLow + k * maxHigh` for `k in 0...n`, avoiding coordinate translation, `1/256` span scaling, or snap tolerances. Bucket display edges satisfy `lowPrice(0) = minLow`, `highPrice(n - 1) = maxHigh`, and `nb[k] / n` rounded to `Double` for interior edges. All output prices and volumes must be finite, using overflow-safe `safeMidpoint(a, b)` (falling back to `a * 0.5 + b * 0.5` when `a + b` overflows).
- **Zero-width bars:** When `barHigh - barLow` is non-positive, clamp `close` into `[minLow, maxHigh]` and assign 100% of the candle's `Int64` volume to the single bucket `k` containing `clampedClose` (`n * clampedClose >= nb[k]`, upper-clamped to `n - 1`).
- **Spanning bars:**
  - Full containment inside a single bucket assigns 100% of the candle's `Int64` volume directly without division.
  - Multi-bucket overlap allocates `volume * (overlap / barSpan)` in extended finite precision across intersected buckets.
- **Volume accounting & conservation:** Authoritative totals are the canonical-order 106-bit accumulations projected directly to `VpvrRenderState.totalVolume` and stored `VpvrBucket.totalVolume` (never computed as `upVolume + downVolume`); `VpvrBucket.init(..., totalVolume: Double? = nil)` defaults to `upVolume + downVolume` for source compatibility. Strict 106-bit POC/VA ranking uses no tolerances or extra heuristics. Supersede old rounded equality at all scales—including fractional shares below `2^53`—with observable §4 checks against independent exact `Int64`/extended source sums (`V_exact`, directional `U_exact`/`D_exact`) using fixed ascending-index `Double` summation and explicit binary64 ULP budgets: (1) `state.totalVolume` matches `Double(V_exact)` (`0 ulp` for unsplit/integer sums fitting 106 bits, `<= 1 ulp` otherwise; flat cases exact, including R8.2 `up = 2^53 + 1, down = 1` where `buckets[0].totalVolume == state.totalVolume == state.maxBucketVolume == Double((1 << 53) + 2)`); (2) across `n <= 72` buckets, `sum(bucket.totalVolume)` matches `state.totalVolume` within `<= n * ulp(state.totalVolume)`; (3) `sum(bucket.upVolume)` and `sum(bucket.downVolume)` match `U_exact`/`D_exact` within `<= n * ulp` on every applicable case (§4), `sum(up) + sum(down)` matches `state.totalVolume` within `<= 2 * n * ulp(state.totalVolume)`, and per-bucket `abs((upVolume + downVolume) - bucket.totalVolume) <= 2 * ulp(bucket.totalVolume)`. Verify unsplit, R8.2, split mixed-direction, permutation (`1/3`, `1/7`, `1/13`), and extreme-scale fixtures (`> 2^53`, `1e12` vs `1e12 + 1`, `±1e300 + ±least`); underflow and repeating fractions follow finite rounding.

### 3.3 Ranking, Tie Semantics & Value Area Policy
- **Strict POC ranking:** Select `pocIndex` maximizing extended-precision bucket volume using strict `>` comparison (ties resolve to the lower bucket index). Set `maxBucketVolume` to the rounded `Double` total of `pocIndex` (consistent with `buckets[pocIndex].totalVolume`), and `pocPrice = safeMidpoint(buckets[pocIndex].lowPrice, buckets[pocIndex].highPrice)`.
- **Bounded repeating-fraction tie semantics:** Algebraic ties involving repeating binary fractions (`1/3`, `1/7`, `1/13`) are governed by canonical sort order and deterministic finite-precision rounding rather than error-interval equality enforcement. Retaining current `1/3`, `1/7`, and `1/13` fixtures must verify numerical permutation invariance (`forward == reversed == interleaved`) and conservation within rounding tolerance, while requiring `pocIndex` to resolve deterministically within the tied flat-topped bucket range without asserting `pocIndex == 0`.
- **Value Area (`VA`) policy:**
  - Non-finite `valueAreaRatio` falls back to `0.70`; finite values clamp to `[0.1, 1.0]`.
  - Convert effective ratio to reduced decimal rational `(num, den)` for ratios with `<= 18` fractional digits (falling back to `(effectiveRatio, 1)` otherwise).
  - Expand outward from `[pocIndex, pocIndex]` while `lower > 0 || upper < buckets.count - 1` and extended-precision cross-multiplication satisfies `acc * den < totalVolume * num` strictly—removing `accErr`, `lhsTol`, and the `0x1p104` cutoff completely.
  - Neighbor choice compares `bucket[upper + 1]` against `bucket[lower - 1]` with strict `>=` (ties expand upward to `upper + 1`), guaranteeing `valPrice <= pocPrice <= vahPrice` and `valPrice = buckets[lower].lowPrice`, `vahPrice = buckets[upper].highPrice`.

---

## 4. Required Regression & Invariant Test Matrix

All historical cases below must be implemented and verified as explicit automated tests in `VpvrCalculatorTests.swift` (not assumed passing prior to implementation):

- **Preserved core & boundary invariants:** Empty/zero-volume/non-finite rejection (`nil`); bucket clamping (`8...72`); zero future leakage (`<= currentTick` via `RenderStateBuilder.make`); intraday and disabled gating (`nil`); R2 `[3, 75] + [49, 53] @ 24` (`pocIndex == 15`); R3 `[10, 11] + [10.125, 10.25] @ 24` (`pocIndex == 3`), `[0, 0.75] + [0.25, 0.5] @ 24` (`pocIndex == 8`), `[3, 75] + [49, 53.001]` (`pocIndex == 16`); R4 `base = 2^52` and `1e12` vs `1e12 + 1` (POC & VA); R5 `[-8, 8] + [-0.3, 0.3] @ 8` (`pocIndex == 3`) and `[1, 16385] + [8193 ± 2^-30] @ 8` (`pocIndex == 3`); R6 `[0, 0.3] + [0.1, 0.2] @ 24` binary64 semantics (`pocIndex == 9`), `±greatestFiniteMagnitude` guard (`nil`), flat `greatestFiniteMagnitude` finite output, `[±1e300] + [±Double.leastNonzeroMagnitude] @ 8` (`pocIndex == 3`), `[0, 1e300] + [least, 2*least] @ 8` (`pocIndex == 0`); R7 `[10.01..10.17] @ 16` (`pocIndex == 15`), flat `1 + 2^53 + 1`, VA `0.8` / `0.68` / `0.7999999` / `0.8.nextUp`, and non-finite `valueAreaRatio` fallback to `0.70`.
- **Signed-zero & permutation invariance:** Numerical equality (`==`) under shuffled/reversed/interleaved permutations including `-0.0` vs `+0.0` coordinates, plus retained `1/3`, `1/7`, `1/13` fixtures verifying permutation equality and bounded deterministic POC placement.
- **Mandatory all-case directional conservation (§3.2(3)):** §3.2(3) separate directional checks (`sum(bucket.upVolume)` vs `Double(U_exact)` within `<= n * ulp(Double(U_exact))`, and `sum(bucket.downVolume)` vs `Double(D_exact)` within `<= n * ulp(Double(D_exact))`, requiring exact `0.0` whenever `U_exact == 0` or `D_exact == 0`) are mandatory across all §4 cases, including multi-bucket splits. Include a dedicated `n = 8` mixed-direction split fixture over `[0.0, 8.0]` with valid OHLC candles `(o:0.5,h:4.0,l:0.0,c:3.5,v:400)`, `(o:5.5,h:6.0,l:2.0,c:2.5,v:800)`, `(o:6.25,h:8.0,l:6.0,c:7.75,v:60)`, and `(o:3.75,h:3.75,l:3.25,c:3.25,v:50)`, verifying exact unequal per-bucket `(up, down, total)` values—bins `0..1`: `(100,0,100)`, `2`: `(100,200,300)`, `3`: `(100,250,350)`, `4..5`: `(0,200,200)`, `6..7`: `(30,0,30)`—and exact aggregates `U_exact = 460`, `D_exact = 850`, `totalVolume = 1310`, `pocIndex = 3`.
- **R8.1a:** `16` bins `[(6.84, 8.28, 16), (6.84, 6.84, 2), (6.93, 7.93, 2), (7.19, 8.19, 2), (8.28, 8.28, 2)]` (exact lead `1/5070602400912913102387185451008`) must select `pocIndex == 15`.
- **R8.1b (corrected attribution) & origin-shift pair:**
  1. `[-1e300, +1e300]` (vol `8`) + `[-Double.leastNonzeroMagnitude, +Double.leastNonzeroMagnitude]` (vol `100`) + flat `(0, 0, 10)` @ `8` bins (`51` vs `61`) must select `pocIndex == 4` (previously mis-selected `3` via `subGuard`).
  2. Retain `[1, 16385]` (vol `8`) + `[8193 - 2^-30, 8193 + 2^-30]` (vol `100`) + flat `(0, 0, 10)` @ `8` bins (which shifts origin to `0` and selects `pocIndex == 4`).
- **R8.2:** Split flat `up = 2^53 + 1, down = 1` must produce `buckets[0].totalVolume == state.totalVolume == state.maxBucketVolume == Double((1 << 53) + 2)`.
- **R8.3:** `d = 10^16` (`d/4 + 1` vs `d/4` @ `valueAreaRatio = 0.5000000000000001`) must expand VA to `[0...7]` rather than stopping at `[0...0]`.

---

## 5. Limitations
1. **Finite 106-bit precision:** Calculations are finite-precision, not universally exact `BigInt` rationals; underflow on extreme dynamic ranges, rounding on repeating binary fractions, and VA cross-products exceeding ~106 bits resolve deterministically per canonical order.
2. **Binary64 price input semantics:** `Double` inputs preserve IEEE-754 representation artifacts rather than decimal tick quantization.
3. **Domain & ratio bounds:** Multi-bucket computation returns `nil` when `!rawSpan.isFinite` or `max(|minLow|, |maxHigh|) > 1e300`; ratios with `> 18` fractional digits fall back to binary64 `Double` ratio.
4. **No new caching:** With caching excluded from scope, callers such as `setCrosshair` invoke `VpvrCalculator.compute` per build; visible slices remain bounded by chart zoom limits.
5. **Visible-range model:** Uniformly distributes each visible bar across `[low, high]`; turnover-decay `CYQ` remains deferred (`WP-C4`).

---

## 6. Required Verification Evidence & Gate Ownership
- **Calculator & UIKit suites:** Passing `VpvrCalculatorTests` (all Section 4 invariants/regressions) and unchanged `VpvrUIKitRenderTests` (4 skins, stealth zero red/green leakage, `.inkPaper` grayscale, intraday/compact gating).
- **Performance validation:** Optimized/Release benchmark comparing `VpvrCalculator.compute` at `240` visible bars with `24` and `72` buckets (without asserting unverified hardcoded millisecond gates).
- **Full repository gates:** Host `swift test`, Cold Mac Catalyst `xcodebuild test` (with synced Catalyst baselines if test counts change), `catalyst-gate.sh`, `catalyst-gate.test.sh`, iOS Simulator `xcodebuild build` (`0` `Sources/` warnings), `quality-check.sh --incremental --swift --shell --base origin/main --enforce-mode lint` (`blocking=0`), and diff-hygiene check.
- **Coordinator-owned W3/L3 gates:** Spec Review -> Implementation Plan + Plan Review -> TDD Implementation -> Full Verification & Quality Check -> Independent Runtime/UI Experience Review -> Independent Full-Branch Pre-PR Review -> PR & CI Green -> Merge.
