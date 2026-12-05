# QMT Real-Source `reconcile_sources` Calibration & 100-Stock Pilot Acceptance Plan

> **For agentic workers:** Use strict TDD (write failing tests in `backend/tests/test_qmt_resample.py`, observe RED, then implement in `backend/qmt_resample.py`), followed by clean 100-stock `qmt_pilot` execution, `publish_export` verification, and L2 reviews.

**Goal:** Calibrate `reconcile_sources` in `backend/qmt_resample.py` based on empirical 180-stock real QMT data without altering `resample_intraday`, execute a clean `target=100` (`SH>=30, SZ>=40, BJ>=8`) production-path Pilot with 3-way `--source` verification (`verdict="SUCCESS"`, `ship_eligible=true`), export and verify `publish_bundle_pilot100.tar.gz` locally (NAS import deferred), and update acceptance/spec documentation.

**Architecture & Scope Constraints (Option A + A2):**
- **Only** calibrate `reconcile_sources` and private helpers in `backend/qmt_resample.py`. Do **not** modify `resample_intraday` (`09:30` first-bucket contract remains intact).
- Keep strict daily OHLC price tolerance (`price_rtol=1e-6`).
- Slice each day's 1m bars starting at the first `volume > 0` bar inside `reconcile_sources` so leading `09:30` flat-fill (`volume == 0`) bars copied from previous close do not distort `open`/`low`/`high`, while trailing `volume == 0` closing bars (e.g., `15:00` B-share close) and interior bars remain preserved.
- Calibrate volume/amount tolerances (`volume_rtol=0.01, volume_atol=10`, `amount_rtol=0.01, amount_atol=500.0`) with a qualitative zero-vs-nonzero gate (`(vol_1m == 0) == (vol_d == 0)` and `(amt_1m == 0.0) == (amt_d == 0.0)`) and finite non-negative non-bool tolerance validation (`ValueError`).
- Keep `PR11-R1` OPEN; do not run `publish_import` onto NAS (`192.168.5.229`).

**Tech Stack:** Python 3, pandas, pytest, PostgreSQL 15.12 (`docker-compose.pilot.yml`), OMP (`opencode-go/glm-5.3` L2 reviewer).

---

## Empirical Diagnosis Summary (180 Staged Real Stocks)

Pre-fix Pilot run (`pilot-real-20261205`, staged quota `SH=60, SZ=80, BJ=40`, total 180) returned `verdict=FAIL_FLOOR_UNREACHABLE`, `ship_eligible=False` (`SH` reached `20/30` before exhausting candidate pool):
- `SH`: `20/60` PASS (`33.3%`)
- `SZ`: `25/80` PASS (`31.3%`)
- `BJ`: `0/40` PASS (`0.0%`)

Three root causes identified in `reconcile_sources`:
1. **Leading `09:30` `volume==0` flat-fill:** QMT fills missing opening-auction `09:30` bars with previous day's close, causing 1m `open`/`low`/`high` mismatches on 36/40 BJ stocks (522 stock-days, max `rel=2.07%`) and 15/60 SH stocks. Dropping all `vol==0` bars fails 16 `200026.SZ` days where trailing `15:00` `vol==0` carries `daily.close`; slicing from first `volume > 0` fixes opening distortion while preserving trailing closes (SH OHLC mismatches `15 -> 0`, BJ `522 -> 5` tiny ticks).
2. **BJ integer-yuan `amount` truncation & `2025-07..09` lot diffs:** 8,380/9,624 BJ stock-days exceed `amount rel_tol=1e-6` even when volumes match (`max rel=3.04e-4`), and 2,123/9,624 BJ stock-days in `2025-07..09` have small `volume` diffs (max 264 lots / `1.11%`; `0` diffs after `2025-09-30`).
3. **`2025-08-21` single-day anomaly:** 30/60 SH and 45/80 SZ stocks fail solely because `2025-08-21` 1m summed vol/amt exceeds daily by `~0.5%–3.8%` while OHLC is identical.

Sensitivity sweep across all 180 staged stocks with leading-`vol==0` slice + `price_rtol=1e-6` + `vol(1%+10)` + `amt(1%+500.0)` projects:
- `SH: 52/60 (86.7%)`, `SZ: 65/80 (81.2%)`, `BJ: 36/40 (90.0%)` (ample margin for `target=100`, `SH>=30, SZ>=40, BJ>=8`).

---

## Step 1: L2 Plan Review (Gate Before Any Code Edit)
- Run OMP L2 (`opencode-go/glm-5.3`, effort `high`, fallback `openai-codex/gpt-6.2-sol` / `kimi-code/k3.1-pro`) read-only review of this plan alongside `backend/qmt_resample.py`, `backend/qmt_ingest.py`, and `backend/tests/test_qmt_resample.py`.
- Proceed to Step 2 only after `PASS`; append the `review-routing` §5 record to this plan.

## Step 2: TDD RED -> GREEN (`reconcile_sources` Calibration)

### 2.1 Write Failing Tests First (`backend/tests/test_qmt_resample.py`)
Add unit tests covering:
1. Leading single/multiple `volume == 0` flat-fill `09:30` bars pass when remaining bars match daily OHLCV, including when the input `1m` rows are initially unsorted by `datetime` (verifies chronological sorting happens before slicing).
2. Trailing `15:00` `volume == 0` bar carrying daily closing price is preserved (must not be dropped).
3. Interior `volume == 0` bar after first trade that corrupts daily `high`/`low` still triggers `ohlcv_mismatch`.
4. All-zero-volume day (`volume == 0` across all 241 bars matching `daily volume=0, amount=0.0`) passes.
5. Qualitative zero-vs-nonzero gate rejects `vol_1m == 0` vs `vol_d > 0` (even inside `volume_atol=10`) and `amt_1m == 0.0` vs `amt_d > 0.0` (even inside `amount_atol=500.0`).
6. Calibrated tolerance boundaries: `volume` passes within `max(volume_atol, volume_rtol * max_abs)` (e.g., `+10` on small volume, `+1%` on large volume) and fails outside; `amount` passes within `max(amount_atol, amount_rtol * max_abs)` (e.g., `+500.0` on small amount, `+1%` on large amount) and fails outside.
7. Strict `price_rtol=1e-6` still rejects `0.1%` OHLC price drift even when volume/amount match.
8. Invalid tolerance values (`bool`, `NaN`, `inf`, negative floats/ints) raise `ValueError` across all five tolerance parameters (`price_rtol`, `volume_rtol`, `volume_atol`, `amount_rtol`, `amount_atol`).
9. Update stale inline comments on `test_reconcile_fail_ohlcv_mismatch_volume` and `test_reconcile_fail_ohlcv_mismatch_amount`.

Verification (RED):
- Run `pytest backend/tests/test_qmt_resample.py -q` against uncalibrated `reconcile_sources` (68 cases total = 33 non-parametrized + 35 parametrized):
  - **Must fail (RED — 35 cases):** tests #1 (both sorted & unsorted leading `vol==0` flat-fill), #6 (calibrated volume/amount boundaries), and #8 (32 of 35 invalid-tolerance subcases — `bool`/`nan`/`inf` across all 5 params plus negative values on the 4 volume/amount params).
  - **Expected green regression pins (33 cases):** 30 existing tests & regression pins (#2 trailing `15:00` `vol==0` close, #3 interior `vol==0` corruption, #4 all-zero day, #5 qualitative zero-vs-nonzero gate, #7 strict `price_rtol=1e-6`) plus the 3 negative `price_rtol` subcases (`-1`, `-1e-6`, `-inf`) which already raise `ValueError` via `math.isclose` pre-fix.

### 2.2 Implement Calibrated `reconcile_sources` (`backend/qmt_resample.py`)
Keep existing `ReconcileResult` dataclass and existing signature prefix `(df_1m, df_daily, *, status_1m="ok", status_daily="ok", price_rtol=1e-6, ...)` backward-compatible while adding defaulted keyword parameters (`volume_rtol=_DEFAULT_VOLUME_RTOL, volume_atol=_DEFAULT_VOLUME_ATOL, amount_rtol=_DEFAULT_AMOUNT_RTOL, amount_atol=_DEFAULT_AMOUNT_ATOL`):
- Module constants:
  - `_DEFAULT_PRICE_RTOL = 1e-6`
  - `_DEFAULT_VOLUME_RTOL = 0.01`
  - `_DEFAULT_VOLUME_ATOL = 10`
  - `_DEFAULT_AMOUNT_RTOL = 0.01`
  - `_DEFAULT_AMOUNT_ATOL = 500.0`
- Helper `_validate_reconcile_tolerances(price_rtol, volume_rtol, volume_atol, amount_rtol, amount_atol)`: check every one of all five tolerance parameters (`price_rtol`, `volume_rtol`, `volume_atol`, `amount_rtol`, `amount_atol`) is `isinstance(v, (int, float)) and not isinstance(v, bool) and math.isfinite(v) and v >= 0`; otherwise raise `ValueError`. Call at the top of `reconcile_sources` before any early returns.
- Helper `_slice_from_first_trade(g: pd.DataFrame) -> pd.DataFrame`: **requires caller-pre-sorted `g` by `datetime`** (documented in docstring); find boolean mask `g["volume"] > 0`; if any positive bar exists, slice `g.iloc[first_pos:]`; otherwise return `g` untouched (preserving all-zero-volume day contract).
- Helper `_day_ohlcv_matches(g: pd.DataFrame, daily_row: pd.Series, *, price_rtol: float, volume_rtol: float, volume_atol: int | float, amount_rtol: float, amount_atol: float) -> bool`:
  - First sort `g = g.sort_values("datetime")` (preserving `qmt_resample.py:174` per-day sort semantics, because `groupby("_d")` only sorts keys) *before* calling `_slice_from_first_trade(g)` and reading `iloc[0]["open"]`/`iloc[-1]["close"]`.
  - Compute `open = g_eff.iloc[0]["open"]`, `close = g_eff.iloc[-1]["close"]`, `high = g_eff["high"].max()`, `low = g_eff["low"].min()` on `g_eff`, and `volume = int(g["volume"].sum())`, `amount = float(g["amount"].sum())` on `g`.
  - Check all 4 prices with `math.isclose(..., rel_tol=price_rtol, abs_tol=0.0)`.
  - Qualitative zero/nonzero checks: `(vol_1m == 0) == (vol_d == 0)` and `(amt_1m == 0.0) == (amt_d == 0.0)`.
  - Compare `volume` with `math.isclose(vol_1m, vol_d, rel_tol=volume_rtol, abs_tol=volume_atol)` and `amount` with `math.isclose(amt_1m, amt_d, rel_tol=amount_rtol, abs_tol=amount_atol)`.

Verification (GREEN):
- Run `pytest backend/tests/test_qmt_resample.py backend/tests/test_qmt_ingest.py -q` -> expect all pass.

## Step 3: Update D10 Spec Note & Run Full Backend/Quality Checks
- Reword the normative D10 tolerance clauses at `L92` and `§4.1` (`L133`) in `docs/superpowers/specs/2026-07-06-qmt-data-ingestion-pilot-design.md` alongside a concise dated calibration note (`2026-12-05`: strict `price_rtol=1e-6` after slicing leading `volume==0` flat-fill bars; calibrated `volume` `1%+10` & `amount` `1%+500` with zero-vs-nonzero gate) so no contradictory "量精确" statement remains.
- Run:
  - `"/Users/maziming/Coding/Prj_Kline trainer/.venv/bin/python" -m pytest backend/tests/ -q`
  - `QUALITY_VENV="/Users/maziming/Coding/Prj_Kline trainer/.venv" bash scripts/quality-check.sh --python --incremental --base 7e39d80c` (branch base commit `7e39d80c`; `origin/main` later moved to `498d1bea`)
  - `"/Users/maziming/Coding/Prj_Kline trainer/.venv/bin/python" tools/check_spec_consistency.py`

## Step 4: Clean 100-Stock Real Pilot Execution & Publish Bundle Verification
- Reset isolated Pilot PostgreSQL volume (`docker compose -f backend/docker-compose.pilot.yml down -v && docker compose -f backend/docker-compose.pilot.yml up -d --wait`) and remove old partial `/Users/maziming/qmt_pilot_real_20261205/pilot_out`.
- Reuse staged `/Users/maziming/qmt_pilot_real_20261205/staging` (`180` committed source-verified stocks) and run single-pass `backend/qmt_pilot.py` with explicit required arguments:
  ```bash
  "/Users/maziming/Coding/Prj_Kline trainer/.venv/bin/python" backend/qmt_pilot.py \
    --staging-dir /Users/maziming/qmt_pilot_real_20261205/staging \
    --out-dir /Users/maziming/qmt_pilot_real_20261205/pilot_out \
    --pilot-dsn postgresql://kline_pilot_app:pilot_local_app@127.0.0.1:5434/kline_pilot \
    --source /Users/maziming/qmt_mnt/front_ratio_cn_stocks_ab_bj \
    --target 100 \
    --floors SH:30,SZ:40,BJ:8 \
    --seed pilot-real-20261205 \
    --run-id pilot-real-20261205
  ```
- Verify `pilot_report.json`: `verdict == "SUCCESS"`, `ship_eligible is True`, `threshold_override is False`, `source_verification == "full"`, `contract_version == "1.17"`, `counts.total == 100`, `reused == 0`, `generated == 100`, `SH >= 30`, `SZ >= 40`, `BJ >= 8`, `.pilot_commit.json` SHA-256 matches `pilot_report.json`.
- Run `backend/publish_export.py --pilot-dir /Users/maziming/qmt_pilot_real_20261205/pilot_out --out /Users/maziming/qmt_pilot_real_20261205/publish_bundle_pilot100.tar.gz --bundle-id bundle-pilot-real-20261205`.
- Run independent Python tarball integrity script: verify `101` members, manifest fields (`100` items, `contract_version == "1.17"`), recompute `size_bytes`/`sha256`/`crc32` for all 100 ZIPs, and spot-check 1 SH + 1 SZ + 1 BJ inner SQLite (`PRAGMA user_version == 2`, `meta`, all 6 periods populated & finite positive OHLC).
- Query Pilot PG `training_sets` & `stock_coverage` counts, then `docker compose -f backend/docker-compose.pilot.yml stop`.

## Step 5: Acceptance Report, Spec Update, Commit & L2 Pre-PR Review
- Write `docs/acceptance/2026-12-05-qmt-real-100-pilot-acceptance.md` recording pre-fix vs post-fix stats, 100-stock Pilot results, skip breakdown, tarball verification, SQLite spot-checks, one-line residual note that pre-existing identical `+inf` price filtering remains upstream in `clean`/`_assert_values_ok`, and explicit non-claims (`publish_import` onto NAS deferred; `PR11-R1` stays `OPEN`).
- Update `docs/superpowers/specs/2026-08-14-qmt-nas-deployment-design.md` §13.1 with concise dated `2026-12-05` `W1-R2` status note reflecting that the 100-stock production-path Pilot + `publish_export` + 3-market SQLite verification passed locally while NAS `publish_import` is deferred and `PR11-R1` stays `OPEN`.
- Re-run `pytest backend/tests/ -q`, `scripts/quality-check.sh --python --incremental --base 7e39d80c`, and `tools/check_spec_consistency.py`.
- Commit cleanly on `feat/qmt-reconcile-real-pilot-100` (do NOT push or create PR).
- Run OMP L2 Pre-PR Review on full `7e39d80c..HEAD` diff + test/pilot/bundle verification evidence.

---

## L2 Plan Review Record (`review-routing` §5)

- **Workflow / Stage:** `W2` — Plan Review (before code edits)
- **Tier / Reviewer:** `L2` — `opencode-go/glm-5.3` (effort `high`, read-only `--tools read,grep,glob`)
- **Round 1 (`2026-12-05`):** `CHANGES_REQUIRED` — 4 fixes requested: (1) explicitly sort `g` by `datetime` in `_day_ohlcv_matches` prior to `_slice_from_first_trade` + document sorted precondition and add unsorted-input test; (2) refine Step 2.1 RED vs green regression pin expectations; (3) list `--staging-dir`, `--out-dir`, `--pilot-dsn` explicitly in Step 4 `qmt_pilot.py` command; (4) enumerate all five tolerance parameters in `_validate_reconcile_tolerances`.
- **Round 2 (`2026-12-05`):** `PASS` — all 4 Round 1 fixes verified resolved with 0 remaining blockers/majors/minors (note: wire `price_rtol: float = _DEFAULT_PRICE_RTOL` so the constant is referenced directly).
