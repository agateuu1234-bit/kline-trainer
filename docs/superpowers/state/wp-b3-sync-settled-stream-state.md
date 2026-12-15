# WP-B3 Durable State (`wp-b3-sync-settled-stream`)

## 1. Metadata & Provenance
- **Task ID**: `wp-b3-sync-settled-stream`
- **Package**: `WP-B3` (Track 2, Cross-Device Sync A-Path: Settled Immutable Incremental Stream + Cascade Tombstones + Topological Paginated Pull + O(1) Quotas + `/sync/*` 2 MiB ASGI Body Limit + `0010_sync_settled_stream`)
- **Branch**: `feat/wp-b3-sync-settled-stream`
- **Base Commit (`origin/main`)**: `649d7efc89defc43f0b10eea3e38976e5955e3d7` (`Merge pull request #292` / `WP-B2`, `CONTRACT_VERSION = "1.22"`, `0009_apple_auth_and_outbox`)
- **Workflow Level**: `W3 — Full` (`workflow-routing` V1.1.1)
- **Review Tier**: `L3 — Flagship` (`review-routing` V1.8.2; 3 soft / 6 hard rounds per gate)
- **Current Stage**: `pre_pr_review`
- **Authoritative Spec**: `docs/superpowers/specs/2026-12-15-wp-b3-sync-settled-stream-design.md` (`Draft v8` — **PASSED** Round 8 of 8)
- **Authoritative Plan**: `docs/superpowers/plans/2026-12-15-wp-b3-sync-settled-stream.md` (`Draft v7` — **PASSED** Round 7 of 8)
- **AGC Snapshot (local untracked, NEVER commit)**: `.agc/tasks/wp-b3-sync-settled-stream.json`
  - **SHA-256**: `d6b56bdcf3c8c58e6ca807f81bbdfe7eec0d239c1ab737c76220ac9465027b59`
  - **Mode**: `legacy_v1`, `STATUS: RESOLVED` (`work_class: development`, `domains: [backend, database, sync, contracts]`, `harness: agy`)

## 2. Requirements & Strict Scope Boundaries (`WP-B3`)
- **In Scope**:
  1. Database migration `0010_sync_settled_stream` (strictly 4 new `public.sync_*` tables: `sync_training_epochs`, `sync_training_records`, `sync_trade_operations`, `sync_deleted_identities`; 1 standalone `CREATE SEQUENCE public.sync_settled_seq`; 8 A-path O(1) quota/watermark columns on `public.users`).
  2. Wire DTO `payloadVersion: 1` + golden fixture `backend/tests/fixtures/sync_settled_v1.json` aligned with Swift `ReviewLedger.swift`, `PositionManager.swift`, `PendingSlotCleaner.swift`, `TrainingEngine.swift`, `EpochRepositoryImpl.swift`, `RecordRepositoryImpl.swift`, `DefaultFileSystemCacheManager.swift`: negative `maxDrawdown`, direction-specific `buy`/`sell` `totalCost` & `stampDuty`, strict canonical lowercase UUIDs, atomic record + `0..N-1` `trade_operations` bundle + server-side `ReviewLedger` fold, CAS epoch updates, atomic `epoch_rollover` & `epoch_reset_empty`, multi-tenant isolated cascade deletes + tombstones.
  3. Endpoints + OpenAPI `1.8` + `/sync/*` 2 MiB ASGI body limit + O(1) quotas under `users FOR UPDATE` + `REPEATABLE READ` topological paginated pull (`closure_deleted_identities`/`closure_epochs` separated from cursor, O(1) `[created_seq, archived_seq]` prior-active closure, `since_seq > watermark` non-rewind) + anonymous `legacy_compat` rejection (`401`) + `DELETE /auth/account` atomic cascade cleanup across all 4 tables.
  4. Full snapshot chain (`schema.sql`, `pilot_init.sh`, `qmt_pilot_db.py` `CONTRACT_VERSION="1.23"` + 14 app tables + 4 sequences + `PILOT_RESET_TABLES`, `publish_manifest.py`, `business_catalog_fingerprint.txt`, `2026-08-24-qmt-nas-p6b-schema-shape-check.sql`), `0009/rehearse.sh` & `.github/workflows/schema-smoke.yml` pinned to `649d7efc` for entire post-`0009` comparison bundle, M0.1 Solution B (`"1.22" -> "1.23"`, strictly 7 allowlisted iOS files), `.env.example` coverage, and PG 15.12 concurrency integration tests (incl. restricted `kline_pilot_app` runtime role).
- **Explicit Non-Goals (Hard Red Lines)**:
  - **NO** B-path mutable state (`sync_user_settings`, `sync_review_archives`, `sync_pending_states`, `sync_state_seq`, `state_seq_watermark`, or A-B cross-stream logic — `WP-B4`).
  - **NEVER** edit `backend/docker-compose.prod.yml`, `backend/DEPLOY_CLOUD.md`, `docs/runbooks/2026-08-24-qmt-nas-deployment.md`, or production/NAS ops sections (`WP-B5`).
  - **ZERO** new cash spend; local Docker PG 15.12 verification only.
  - **ZERO** conflict with Track 1 (`WP-A4`): **NEVER** edit iOS UI, rendering, drawing, engine, `.github/scripts/catalyst-*-baseline.txt`, or `project.pbxproj`; edit **ONLY** the 7 fixed M0.1 Solution B files on iOS.

## 3. Stage Checklist
- [x] Branch `feat/wp-b3-sync-settled-stream` off `origin/main` (`649d7efc89defc43f0b10eea3e38976e5955e3d7`), AGC snapshot persisted (`d6b56bdc`)
- [x] Write formal Design Spec (`2026-12-15-wp-b3-sync-settled-stream-design.md`) & pass L3 Spec Review (`PASS` on Draft v8, Round 8/8)
- [x] Write formal Implementation Plan (`2026-12-15-wp-b3-sync-settled-stream.md`) & pass L3 Plan Review (`PASS` on Plan v7, Round 7/8)
- [x] Implement `0010_sync_settled_stream`, snapshot chain, M0.1 Solution B, A-path sync API & PG integration suite with TDD
- [x] Run full verification (`pytest` 1487 passed / 29 skipped, FastAPI-free isolated `test_openapi.py` 22 passed, `0009/rehearse.sh` 31 assertions, `0010/rehearse.sh` PASS `SHA256=bfb467b3343fbee9a725c60b638e0577d06aa16814eee67cbc8057cc30dffbbe`, CI `kt_mig_0010_rehearsal` sequence PASS incl. `idx_tmp_invalid` & `rehearse_app_rw`/`rehearse_ro` privileges, `pilot_pg_integration.py` 9 passed, live PG 15.12 `auth_core`+`apple_auth`+`sync_settled` 20 passed / 0 skipped, `swift test` 2707 tests / 325 suites passed, `quality-check.sh --incremental --enforce-mode lint` exit 0 with `blocking=0`)
- [ ] Pass L3 Pre-PR Review & open PR with WP-B5 disclaimer + non-dev Chinese acceptance checklist

## 4. Independent Review Records (L3 — Flagship)
- **OMP Preflight (`2026-12-15`)**: `omp/19.1.1` verified at `/opt/homebrew/bin/omp`; paid API env vars all unset. Primary L3 candidate: `codex_sol_high` (`openai-codex/gpt-6.2-sol`, `effort=high`); standby fallback: `kimi_k31_pro_max`.

### 4.1 Spec Review
- Reviewer: `codex_sol_high` (`omp` CLI, `openai-codex/gpt-6.2-sol`, `effort=high`, read-only)
- Budget: `3 soft / 6 hard` (**+1 explicit user-authorized extension ("按推荐来", 2026-12-15): up to +2 substantive rounds, Rounds 7–8, hard ceiling 8 total**; justification: resolve remaining Round 6 contract boundary items #1/#3/#4/#5/#7/#8/#9 against Swift ledger/migration code; next action: Draft v7 -> Round 7 `codex_sol_high` verification, stop at 8 if not PASS).
- Rounds:
  - Round 1 (Draft v1): `CHANGES_REQUIRED` — 3 Blockers (parent closure advancing `next_seq` + rollover active-epoch ordering; open-shares / zero-balance / overflow / `total_invested` / profit-return validation in Swift fold; epoch revision vs opening capital-chain concurrency + archived-epoch late uploads) + 8 Majors (active epoch lifecycle invariants & reset retry ambiguity; tenant `user_id` predicate & `users`-first snapshot check on pull; unbounded 220k deletion tombstones in `limit=1` pull; stage-ordered error precedence & universal `no-store`; rollback sequence regeneration recovery + `0010` startup gate; pinning full post-`0009` comparison bundle in `0009/rehearse.sh` + `PILOT_RESET_TABLES`; DDL UUID/`NOT NULL`/width/`epoch_delete` `payloadVersion`/filename cache rules; Swift identity bridge ownership) + 1 Minor (normative byte/quota/watermark rules). Addressed in Draft v2.
  - Round 2 (Draft v2): `CHANGES_REQUIRED` — Verified closure of tie-break, signed proceeds, negative drawdown, filename suffix normalization, managed-user auth / user-first deletion, and `0009` comparison pin; raised 3 Blockers (competing historical bootstrap replay rules; `current_capital > 0` vs `>= 0` & terminal cash `>= 0.0` vs `-1e-6`; rollover closure when intermediate epoch `B` is soft-deleted & `A` edited) + 5 Majors (page `limit` vs rollover first-group progress & hard response bound; authoritative fold `terminal_cash` vs tolerated `profit` drift + explicit finite derived return guard; explicit DTOs/writes for `epoch_rollover` & `epoch_reset_empty`; exact 7-col/7-con/2-idx post-`0009` baseline enumeration; fresh `pilot_init.sh` grants + `_BUSINESS_CATALOG_FINGERPRINT_SQL` table list + restricted runtime role PG integration coverage). All remediated in Draft v3.
  - Round 3 (Draft v3): `CHANGES_REQUIRED` — Verified closure of fold ordering, signed proceeds, negative drawdown, finite derived returns, flat/non-negative settlement incl. zero, managed-user auth/tenant scoping, bounded root tombstones, non-rewinding cursors, rollback/startup protections, Swift identity-bridge ownership, and pinned `0009` bundle + pilot grants/fingerprint/reset/restricted-role tests; raised 2 Blockers (pull retirement against client's applied state across deletes/edits & `closure_epochs` active checks; historical bootstrap replay for later epoch `revision > 1` + equal-timestamp settlement tie-break) + 4 Majors (deriving canonical fold opening from `epoch.current_capital` instead of tolerated `record.totalCapital`; eliminating archived-history range scan + first-group progress after config changes; single explicit `epoch_create` & required-nullable `epoch_update` DTO/digest; exact `pg_get_constraintdef`/`pg_get_indexdef`/`timestamp with time zone` post-`0009` preflight definitions) + 3 Minors (explicit `10×` physical quota formulas; verbatim `.zip`/`.sqlite` persisted filename note; `{"error": ...}` scoped to error responses). All remediated in Draft v4.
  - Round 4 (Draft v4): `CHANGES_REQUIRED` — Verified closure of 6 items (canonical fold opening, `epoch_create`/`epoch_update` DTOs & retries, exact post-`0009` preflight, `10×` physical quota formulas, persisted filename note, error envelope scope); raised 2 Blockers (SQLite partial unique index conflict when omitting `active_epoch_id` across multi-page pulls vs making `active_epoch_id` mandatory when local active epoch exists or buffering until `has_more == false`; historical bootstrap ordering using `localRecordId ASC` instead of `createdAt ASC` + pre-`0011` broken-chain legacy epoch handling) + 1 Major (explicit separate closure item `<= len(records) + 2` and PK read `<= len(distinct_parent_epochs) + 4` bounds replacing `<= limit + 1`). All remediated in Draft v5.
  - Round 5 (Draft v5): `CHANGES_REQUIRED` — Verified closure of `localRecordId ASC`, closure bounds (`len(records)+2` / `len(distinct_parent_epochs)+4`), and current integration points; raised 2 Blockers (cross-snapshot buffered pull tombstone dominance & active uniqueness reconciliation; binary64 ULP-exact `max(0, canonicalOpening + record.profit)` capital transition matching `EpochRepositoryImpl.swift:249`) + 5 Majors (unmapped fresh vs non-empty local active seed handling; deterministic row-level `replay_intact` legacy exclusion without unstored flag; exact pull item schemas + parent closure for `record_create` + atomic `settings.total_capital` update; `epoch_update` `epoch_version += 1` + `epoch_rollover` JSON `status='archived'`; `TradeCalculator` fee/quote arithmetic verification) + 2 Minors (`-0.0 -> 0.0` float normalization before canonical bytes/JSONB; Unicode grapheme cluster & interior newline rules for `customName`/`note`). All remediated in Draft v6.
  - Round 6 (Draft v6): `CHANGES_REQUIRED` — Verified closure of #2 (binary64 `max(0.0, canonical_opening + record.profit)`) and #6 (`epoch_update` `epoch_version += 1`, `epoch_rollover` JSON `status='archived'` + `endedAt`) plus live baseline schema/grants/auth/account-deletion integration points; raised 1 Blocker (#1 `record_create` not advancing parent `epoch.sync_seq` causing same-key cross-snapshot balance tie + typed `(entity_type, entity_id)` tombstones) + 4 Majors (#3 pristine unmapped seed predicate via `allows_missing_total_capital == 1` & `settled_seq_watermark > 0` check; #4 carried canonical recurrence in `replay_intact`; #5 `payloadVersion: 1` on pulled item schemas; #7 quote tolerance vs `minCommission=5` + canonical quote fold + immediate per-sell `new_cash >= 0.0`) + 2 Minors (#8 explicit field-by-field JSONB readback retyping incl. `1e20`/`-0.0`; #9 deterministic trim/newline/control pipeline + non-destructive UTF-8 ceiling `512B/2048B`). Reached `6/6` hard limit; escalated to user via `enter_plan_mode`, user approved +2 extension (`6 -> 8`). All remediated in Draft v7.
  - Round 7 (Draft v7, 7/8): `CHANGES_REQUIRED` — **0 Blockers**; verified closure of #1 (parent `epoch.sync_seq` + typed tombstones + mismatch abort), #5 (`payloadVersion: 1`), #7 (`TradeCalculator` quote tolerance & per-sell nonnegative cash), #8 (JSONB readback retyping), and #9 (grapheme/UTF-8 metadata pipeline); 2 Majors remained open (#3 excluding persisted capital settings `total_capital`/`initial_capital` from pristine-seed predicate and rechecking inside `BEGIN IMMEDIATE`; #4 running full §3.2+§3.3 `replay_intact` preflight across ALL local epochs including active epoch and stopping non-destructively before first push if active fails). Both remediated in Draft v8.
  - **Round 8 (Draft v8, 8/8, Final Authorized)**: **`PASS`** — **0 Blockers, 0 Majors**, 1 minor attribution nit fixed in place (`SettingsDAOImpl.saveSettings` writes `initial_capital`, `setTotalCapital` writes `total_capital`; both keys still checked).

```text
Review: WP-B3 Design Spec (Draft v8)
Tier: L3
Reviewer requested: omp / openai-codex / gpt-6.2-sol / high (read-only)
Runtime observed: omp/19.1.1, exit 0, 47s, no fallback/retry
Reason: W3/L3 high-risk cross-device A-path sync storage, ledger invariant, and migration contract
Outcome: PASS
Rounds: 8 / 8 / 8 (initial 3 soft / 6 hard + 1 user-authorized +2 extension)
Failed invocations: 0
Fallback / escalation: none
Budget extensions: Round 6 -> 8 (+2 approved by user "按推荐来" after Round 6 identified remaining concrete contract items #1/#3/#4/#5/#7/#8/#9)
Unresolved blockers: none
```

### 4.2 Plan Review
- Reviewer: `codex_sol_high` (`omp` CLI, `openai-codex/gpt-6.2-sol`, `effort=high`, read-only)
- Budget: `3 soft / 6 hard` (**+1 explicit user-authorized extension ("批准", 2026-12-15): up to +2 substantive rounds, Rounds 7–8, hard ceiling 8 total**; justification: 0 Blockers, final 2 literal Task 3 Settlement precision fixes; next action: Plan v7 -> Round 7 `codex_sol_high` verification, stop at 8 if not PASS).
- Rounds:
  - Round 1 (Plan v1): `CHANGES_REQUIRED` — 2 Blockers (`PILOT_RESET_TABLES`, `schema-smoke.yml` fresh `0010` vs pinned `0009` + `0009/rehearse.sh` Python loaders) + 6 Majors + 1 Minor.
  - Round 2 (Plan v2): `CHANGES_REQUIRED` — 3 Blockers (`InMemory` single sync boundary, bounded pull per-index keys + `has_more`, `apple_auth_pg_integration.py` `0010` fixture) + 4 Majors + 1 Minor.
  - Round 3 (Plan v3, 3/6): `CHANGES_REQUIRED` — Verified Blocker #5, Blocker #8, Major #7/#9, Major #8, Minor #2 closed; 1 Blocker (`COUNT(*)` bound matched to `key_limit = limit + 2` + lookahead proof + PG bounded read test) + 3 Majors (`InCB=Extend` excluding `U+200C`, pre-fold `zero_opening_capital`/`capital_chain_conflict`, explicit `active_epoch_id`/`supersedes_epoch_id` closure rules & paginated test). Extended to Round 4/6; all remediated.
  - Round 4 (Plan v4, 4/6): `CHANGES_REQUIRED` — 1 Blocker (at most one surviving 2-item group per snapshot in lookahead proof + 3-stream saturation & exact fetched==counted equality & unhydrated lookahead check in PG bounded-read test) + 2 Majors (full §3.3 `(globalTick, op_index)` fold sort & buy overflow/Invariants guards in Task 3; distinct `active_epoch_id != supersedes_epoch_id` closure tests across both `epochs[]` and `closure_epochs[]`) + 1 Minor (`क्ष = 1` explicit count). Extended to Round 5/6; all remediated in Plan v5.
  - Round 5 (Plan v5, 5/6): `CHANGES_REQUIRED` — Verified Blocker R2 #6, Major Pull, and Minor R2 #4a closed; 1 Major (`verify_record_and_fold` bound verbatim to §3.3 using locked `epoch.current_capital` + full `sell` signed-proceeds & tolerance + under-lock invocation before mutation) + 1 Minor (`> limit + 2` eligible rows per stream e.g. `>= 510` at `limit=500`). Extended to Round 6/6; all remediated in Plan v6.
  - Round 6 (Plan v6, 6/6): `CHANGES_REQUIRED` — **0 Blockers**; verified Minor PG bounded-read (`>= 510` rows per stream at `limit=500`) closed; 1 literal Major remaining (`op.shares % 100 == 0` on buy + explicit `shares = remaining; cash = new_cash` on sell + locked `record_create` ordering putting `verify_record_and_fold` AFTER exact-retry check per Spec §4.2.6). Reached `6/6`; escalated via `enter_plan_mode`, user approved +2 extension (`6 -> 8`). Remediated in Plan v7.
  - **Round 7 (Plan v7, 7/8, User-Authorized)**: **`PASS`** — **0 Blockers, 0 Majors, 0 Minors**.

```text
Review: WP-B3 Implementation Plan (Plan v7)
Tier: L3
Reviewer requested: omp / openai-codex / gpt-6.2-sol / high (read-only)
Runtime observed: omp/19.1.1, exit 0, 46s, no fallback/retry
Reason: W3/L3 full TDD plan for 0010 migration, snapshot chain, M0.1 Solution B, A-path sync API & PG suites
Outcome: PASS
Rounds: 7 / 8 / 8 (initial 3 soft / 6 hard + 1 user-authorized +2 extension)
Failed invocations: 0
Fallback / escalation: none
Budget extensions: Round 3 -> 6 (coordinator for concrete closures); Round 6 -> 8 (+2 approved by user "批准" for final 2 literal Task 3 Settlement fixes)
Unresolved blockers: none
```

### 4.3 Pre-PR Review
- Reviewer: `codex_sol_high` (`omp` CLI, `openai-codex/gpt-6.2-sol`, `effort=high`, read-only `--no-tools --tools read,grep,glob`)
- Budget: `3 soft / 6 hard`
- Rounds:
  - Round 1 (commit `59e0090ce0453d64ba122dd4252c8ccf6a62b346`, 1/3 soft / 6 hard): `CHANGES_REQUIRED` — 3 Majors (canonicalize `[op_index, op_id]` digest in `sync_settled_repo.py`; replace `unicodedata` with static Unicode 16.0.0 UAX #29 property tables + full 1,093-vector UCD test; map `OverflowError`/`int_max_str_digits` `ValueError` to post-auth `422 validation_error`) + 3 Minors (`openapi.yaml` `'413'` on `/sync/settled/pull` & required `active_epoch_id`; `schema-smoke.yml` `NOT VALID` + counters-only rollback probes; PG `test_pg_04` `next_seq`/`has_more`/mixed closure/reordered `[1,0]` retry) + scope diff request. All remediated in `8261df52`.
  - Round 2 (commit `8261df52ba999e91097f04bd053492f3174f13c6`, 2/3 soft / 6 hard): `CHANGES_REQUIRED` — Closed 5 of 6 Round 1 items and confirmed 7 iOS hunks within allowlist; 1 Major (`verify_record_and_fold` seed `swift_cash` from `float(record.totalCapital)` + exact `TrainingSessionCoordinator+Review.swift` endpoint checks `abs(profit_diff) <= 1e-4` & `abs(return_rate_diff) <= 1e-7`) + 2 Minors (`sync_settled_routes.py` catch `RecursionError` on JSON decode -> `422`; `schema-smoke.yml` `kt_mig_0010_rehearsal` add `idx_tmp_invalid` preflight probe & `rehearse_app_rw`/`rehearse_ro` privilege assertions) + non-iOS base-to-target diff sign-off request. Remediated in `398041f1`.
  - Round 3 (commit `398041f1fb6fb603a0b362adefc9fe80e239e568`, 3/3 soft / 6 hard): `CHANGES_REQUIRED` — Closed Round 2 #1/#2, role checks & non-iOS scope sign-off; 1 Major (`TrainingEngine.make` `record.totalCapital + record.profit >= 0` & finite pre-check) + 2 Minors (`PositionManager.invariantsHold` `1e-9` guard on persisted `swift_avg`/`swift_invested`; explicit `pg_index.indisvalid IS FALSE` assertion in `schema-smoke.yml`). Coordinator authorized extension into Round 4 (`4 / 6 hard`).
