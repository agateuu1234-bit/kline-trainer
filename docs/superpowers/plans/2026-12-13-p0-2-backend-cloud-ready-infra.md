# P0-2 Backend Cloud-Ready Infrastructure Implementation Plan

> **Revision:** Rev 4 · 2026-12-13 (Closes L3 Plan Review Round 3 finding `M3-1`)
>
> **Goal:** Implement P0-2 multi-tenant lease isolation (`user_training_sets` + SQL `0007`), pluggable `StorageProvider` (`local` / `s3` presigned), fail-closed PyJWT + `POST`-hardened OpenAPI `1.5` public API with bounded rate limiting & `/healthz` + `/readyz` probes, production Compose/Caddy orchestration, and M0.1 Option B `CONTRACT_VERSION = "1.20"` synchronization — validated strictly via local Docker / PostgreSQL 15.12 / local MinIO with zero cloud spend.
>
> **Architecture:** Keep `public.training_sets` as a shared read-only catalog and isolate per-tenant state (`reserved` / `sent` / `completed`) in sparse `public.user_training_sets` keyed by `(user_id, training_set_id)` with single-cutover schema gating (no dual writes). Route all download targets through `StorageProvider` (`LocalStorageProvider` streaming vs `S3CompatibleStorageProvider` short-TTL `s3v4` `307`/`mode=json` read-only presigned URLs after tenant + lease authorization), enforce fail-closed startup & `PyJWT` auth in `strict` mode while keeping `legacy_compat` explicitly quarantined to local NAS Docker Compose, and split B4 scheduler into `full` (local) vs `reclaim_only` (S3).
>
> **Tech Stack:** Python `3.11.14`, FastAPI `0.115.12`, `uvicorn==0.34.2`, `asyncpg==0.30.0`, `apscheduler==3.10.4`, `boto3==1.37.38`, `PyJWT==2.10.1`, PostgreSQL `15.12`, Docker Compose, Caddy v2 (digest-pinned), MinIO (`local-s3` profile, digest-pinned), Swift Contracts (`CONTRACT_VERSION` Option B only), `pytest`.
>
> **Spec:** [`docs/superpowers/specs/2026-12-12-p0-2-backend-cloud-ready-infra-design.md`](../specs/2026-12-12-p0-2-backend-cloud-ready-infra-design.md) (Rev 3 · L3 Spec Review `PASS` · User Approved 2026-12-13)
>
> **Global Constraints:**
> - **Workspace & Peer Isolation:** Work strictly in worktree `p0-2-backend-cloud-ready-infra` on branch `feat/p0-2-backend-cloud-ready-infra`; never touch `轨道B` (`fix/device-ux-appearance-bounce-continuity`), production NAS, or `.agc/` remote tracking.
> - **Option B `ios/**` Exception Boundary:** Modify ONLY the 7 explicitly authorized files in `ios/Contracts/` solely to bump `CONTRACT_VERSION` (`"1.19"` → `"1.20"`) and migration ID (`0007_multi_tenant_user_training_sets`); NEVER modify iOS UI, business logic, `DefaultAPIClient.swift`, accounts, `0012_v1.19_trainingset_clock`, or `.github/scripts/catalyst-*-baseline.txt`.
> - **Zero Cloud Spend & CI Zero-Skip Compliance:** Do not purchase cloud hosts/buckets/domains or invoke paid APIs; keep regular `backend/tests/test_*.py` 100% DB/Docker-free so Linux CI (`backend-tests.yml`) runs with **0 failures and 0 skipped**, keep real PG/Compose/MinIO integration suites in dedicated non-`test_*` modules or scripts wired into `schema-smoke.yml` / local Docker verification, and permit only existing `sys.platform != "linux"` skips (`test_nas_expose_watchdog_flock.py`) on macOS.
>
> **Review Focus (Top 5 High-Risk Failure Modes Pinned to Owning Tasks & Tests):**
> 1. *Public anonymous fallback / `sub == DEFAULT_TENANT_ID` collision / malformed `Authorization` downgrade* → Pinned to **Task 5** (`backend/tests/test_auth_config_and_jwt.py`) & **Task 7** (`backend/tests/test_compose_deployment.py` rendered hostile `.env` test).
> 2. *S3 presigned URL re-issuance after `sent`, TTL overflow past lease expiry, non-loopback HTTP in `strict`, or Bearer leak across `307`* → Pinned to **Task 4** (`backend/tests/test_storage_provider.py`), **Task 6** (`backend/tests/test_api_routes_hardening.py`), & **Task 8** (`backend/tests/test_minio_s3_e2e.py`, `backend/scripts/verify_local_s3_e2e.py`).
> 3. *`0007` rollback / `P15` silent deletion of non-legacy tenants or `completed` rows, or Pilot 5-table catalog drift* → Pinned to **Task 2** (`0007/rehearse.sh` 5 scenarios, `test_schema.py`, `test_generate_rebuild_sql.py`, `pilot_pg_integration.py` tamper test, `.github/workflows/schema-smoke.yml`).
> 4. *S3 `SCHEDULER_MODE=full` cloud drift or high-frequency tenant starvation in `count_unsent`* → Pinned to **Task 3** (`backend/tests/test_multi_tenant_leases.py`, `backend/tests/test_scheduler_modes.py`, `backend/tests/pilot_pg_integration.py`).
> 5. *Rate-limit OOM / bucket-eviction reset / malformed `X-Forwarded-For` / `Caddyfile` spoofing / unscanned Compose `.env` variables* → Pinned to **Task 6** (`backend/tests/test_rate_limit_and_probes.py`) & **Task 7** (`backend/tests/test_env_example_coverage.py`, `backend/tests/test_compose_deployment.py`).

---

## File Structure Map

### Create
- `backend/sql/migrations/0007_multi_tenant_user_training_sets/forward.sql` — DDL for `public.user_training_sets` + validated `kline.legacy_tenant` lossless backfill
- `backend/sql/migrations/0007_multi_tenant_user_training_sets/rollback.sql` — fail-closed pre-DDL guard (`user_id <> legacy_tenant` or `status = 'completed'`) + writeback & `DROP TABLE`
- `backend/sql/migrations/0007_multi_tenant_user_training_sets/rehearse.sh` — 5-scenario PostgreSQL `15.12` migration/rollback rehearsal + post-0007 P6b & 5-table SHA verify
- `backend/sql/migrations/0007_multi_tenant_user_training_sets/README.md` — parameterized `kline.legacy_tenant` & non-dual-write cutover contract
- `backend/app/config.py` — `AppSettings` fail-closed env loader (auth, JWT, storage, rate limit, scheduler mode, schema check flags)
- `backend/app/auth.py` — `TenantIdentity`, `PyJWT` `HS256` validator, fail-closed `Authorization` handling, sanitized auth audit logging
- `backend/app/storage.py` — `StorageProvider` ABC, `LocalStorageProvider`, `S3CompatibleStorageProvider` (`boto3` `s3v4`), `LocalFileTarget` / `PresignedUrlTarget`
- `backend/app/rate_limit.py` — `BoundedSlidingWindowRateLimiter` (overflow buckets, `RATE_LIMIT_TRUSTED_PROXIES` CIDR stripping, malformed XFF fallback)
- `backend/docker-compose.prod.yml` — hardcoded `strict` API, `postgres:15.12`, `caddy`, `scheduler` (`reclaim_only`), internal proxy bridge CIDR, optional `local-s3` MinIO profile (`127.0.0.1` only)
- `backend/Caddyfile` — reverse proxy with empty `trusted_proxies`, edge `X-Forwarded-For` strip/overwrite, routing to `api:8000`
- `backend/DEPLOY_CLOUD.md` — env-driven cloud deployment guide, private-bucket/IAM policy, S3 read-only & Object-First->Catalog-Second runbook, independent S3 smoke check, NAS->Cloud cutover checklist, non-spending disclaimer
- `backend/tests/test_multi_tenant_leases.py` — DB-free multi-tenant isolation, per-user state transitions, `authorize_download`, `count_unsent` 4 edge cases
- `backend/tests/test_scheduler_modes.py` — B4 `full` vs `reclaim_only` mode separation & `s3 + full` startup fail-closed
- `backend/tests/test_storage_provider.py` — offline verification of all 9 Spec §3.2 storage & security invariants (strictly `generate_presigned_url('get_object', ...)` only, zero hot-path `head_object`)
- `backend/tests/test_auth_config_and_jwt.py` — startup config matrix, JWT claim/algo/collision rejection, compat vs strict boundary
- `backend/tests/test_rate_limit_and_probes.py` — `429`, bucket saturation/no-eviction, XFF CIDR/malformed bounds, `/health`, `/healthz`, `/readyz` (`"inmemory"` + 2s timeout)
- `backend/tests/test_api_routes_hardening.py` — `POST`/`GET /training-sets/meta` (`Deprecation: true`), `mode=stream|json` (`Cache-Control: no-store`, omitted unavailable `sha256`), route `401` + `WWW-Authenticate`, `405`, `422`, `DefaultAPIClient.swift` HTTP replay, log redaction
- `backend/tests/test_minio_s3_e2e.py` — deterministic offline loopback HTTP test double verifying `307` cross-origin redirect, `Authorization` strip, byte hash parity, post-`confirm` `409`, unreachable-endpoint handling (`pytest backend/tests/` 0-skip compliant)
- `backend/scripts/verify_local_s3_e2e.py` — real Docker `local-s3` MinIO + PostgreSQL 15.12 verification runner with admin vs prefix-scoped `s3:GetObject`-only IAM credential separation

### Modify
- `backend/requirements-api.txt`, `backend/requirements.txt`, `backend/requirements-test.txt` — exact `==` pins (`apscheduler==3.10.4`, `boto3==1.37.38`, `PyJWT==2.10.1` added per manifest role), plus `backend/Dockerfile` (`:12` stale comment update only)
- `backend/tests/test_requirements_api.py` — update `EXPECTED_API_PACKAGES` & comments accurately (subset `requirements-api <= requirements`, shared-pin equality, `pandas-ta` banned in API, `uvicorn`/`asyncpg` intentionally absent from `requirements-test.txt`)
- `backend/sql/schema.sql`, `backend/sql/pilot_init.sh`, `docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql` — 5-table `user_training_sets` DDL, grants & shape checks
- `backend/tests/test_schema.py` — update 4-table set (`:40`) to 5 tables + add `user_training_sets` column, PK, FK, CHECK, and index AST checks
- `backend/qmt_pilot_db.py`, `backend/tests/fixtures/business_catalog_fingerprint.txt`, `backend/publish_manifest.py` — `CONTRACT_VERSION = "1.20"`, 5-table Pilot/Reset lists & recomputed PG `15.12` SHA
- `docs/runbooks/2026-08-24-qmt-nas-p15-reset-training-sets.sql`, `backend/generate_rebuild_sql.py`, `backend/tests/test_generate_rebuild_sql.py` — `0007`-aware two-table lock + fail-closed multi-tenant/`completed` guard + updated P15 AST assertions
- `backend/sql/migrations/0006_training_sets_relative_file_path/rehearse.sh`, `.github/workflows/schema-smoke.yml` — `506f9c80` historical anchor for `0006`, updated HEAD P6b counts at `:74-78`, new `0007` rehearsal, extended `kt_p11_p15_smoke`, PG integration steps
- `backend/tests/pilot_pg_integration.py` — update `_disposable_pilot_db` grants (`user_training_sets`) & reset assertions; add real PG 5-table fingerprint tamper mutation tests & concurrent `reserve_meta` / `pg_advisory_xact_lock` / `rollback_expired` serialization tests
- `backend/tests/publish_compose_e2e.py` — query `public.user_training_sets` for `anonymous_default` joined to `public.training_sets`; start `db` & apply `schema.sql` before starting `api` to satisfy fail-closed `0007` startup gate
- `docs/governance/m01-schema-versioning-contract.md`, `kline_trainer_modules_v1.4.md` — M0.1 matrix & live `CONTRACT_VERSION = "1.20"` / `0007` declarations (preserving C1.5 context & `v3` count = 3)
- `backend/tests/test_frozen_contract_texts.py`, `backend/tests/test_publish_bundle.py`, `backend/tests/test_migrations.py`, `backend/tests/test_qmt_pilot_db.py` — Option B `"1.20"` / `0007` sync (keeping all `test_*.py` DB-free)
- `ios/Contracts/Sources/KlineTrainerContracts/Models/Models.swift` & 6 authorized test files (`ModelsTests.swift`, `CycleFibTimeRulerIntegrationTests.swift`, `RenderStateBuilderTests.swift`, `GoldenWavePersistenceRoundtripTests.swift`, `PolylinePersistenceRoundtripTests.swift`, `M01MatrixSyncGuardTests.swift`) — Option B `"1.20"` / `0007` constant sync ONLY
- `backend/app/lease_logic.py`, `backend/app/lease_repo.py`, `backend/app/scheduler.py`, `backend/app/scheduler_main.py` — tenant-scoped lease machine, `pg_advisory_xact_lock`, 4-case `count_unsent`, `SCHEDULER_MODE`
- `backend/tests/test_lease_logic.py`, `backend/tests/test_scheduler.py` — migrate repository calls to tenant-aware signatures/per-user state & extend schema-qualification AST guard to `public.user_training_sets`
- `backend/app/routes.py`, `backend/app/main.py` — auth/rate-limit/storage/probe wiring, `0007` startup gate, `RequestValidationError` -> `422`
- `backend/tests/test_routes.py`, `backend/tests/test_health.py` — update `_client()`, direct `TestClient(app)` root-identity tamper tests (`:308,336,361,388`), and storage fault-injection patches (`:410,463` -> `storage.read_training_set_bytes_from_root`) with explicit acknowledged `legacy_compat` test settings; preserve `/health` parity (note: `test_scheduler.py` direct lifespan/fake-pool migration also verified in Task 6)
- `backend/openapi.yaml`, `backend/tests/test_openapi.py` — OpenAPI `1.5` paths, Bearer security, status codes, full `ErrorResponse` enum, frozen fixture preservation
- `backend/docker-compose.yml`, `backend/.env.example`, `backend/tests/test_env_example_coverage.py`, `backend/tests/test_compose_deployment.py`, `backend/tests/test_dockerfile.py` — explicit NAS compat bindings, expanded Compose/Caddy `.env` scanner, hostile rendered prod config security tests

---

## Task 1: Dependency Pinning & Package Guard Synchronization

**Files:**
- Modify: `backend/requirements-api.txt`, `backend/requirements.txt`, `backend/requirements-test.txt`, `backend/Dockerfile` (`:12` comment only)
- Modify: `backend/tests/test_requirements_api.py`

**Interfaces:**
- *Consumes:* Existing guard rules in `test_requirements_api.py` (`requirements-api.txt <= requirements.txt` subset rule, exact `==` version equality across shared packages in `requirements-api.txt` / `requirements.txt` / `requirements-test.txt` / `requirements-dev.txt`, `pandas-ta` prohibited in API, and `requirements-test.txt` retaining its intentional exclusion of `uvicorn` and `asyncpg`).
- *Produces:* Six exact API packages (`fastapi==0.115.12`, `uvicorn==0.34.2`, `asyncpg==0.30.0`, `apscheduler==3.10.4`, `boto3==1.37.38`, `PyJWT==2.10.1`) so `backend/Dockerfile` builds both `api` and `scheduler` without `pandas-ta`, while adding `boto3==1.37.38` and `PyJWT==2.10.1` to `requirements.txt` and `requirements-test.txt` alongside existing `apscheduler==3.10.4`.

- [ ] **Step 1:** Update `backend/tests/test_requirements_api.py` first (`EXPECTED_API_PACKAGES = {"fastapi", "uvicorn", "asyncpg", "apscheduler", "boto3", "pyjwt"}` using lowercase `"pyjwt"` to match `.lower()` parser normalization at `:68`; update stale `"包集合恰好三项"` docstring at `:78` and explanatory module docstring referencing P0-2 S3/JWT/scheduler runtime needs; retain strict `pandas-ta` exclusion, no version ranges, subset rule, and shared-pin cross-file equality checks).
- [ ] **Step 2:** Run `pytest backend/tests/test_requirements_api.py -v` inside the Python 3.11 test venv and confirm the package-set assertion fails against the pre-edit 3-package `requirements-api.txt`.
- [ ] **Step 3:** Add exact pinned entries `apscheduler==3.10.4`, `boto3==1.37.38`, `PyJWT==2.10.1` to `backend/requirements-api.txt` and update its stale three-package header comments at `:2` (`"恰好三项"`) and `:7` (`"下面三行…这三个直接依赖"`) to reflect six direct API dependencies; add `boto3==1.37.38`, `PyJWT==2.10.1` to `backend/requirements.txt` and `backend/requirements-test.txt`; update the stale `"三个直接依赖"` comment in `backend/Dockerfile:12` without changing `pip install` behavior. Install updated `requirements-test.txt` into the local Python 3.11 venv.
- [ ] **Step 4:** Verify `pytest backend/tests/test_requirements_api.py backend/tests/test_dockerfile.py -v` passes with `0` failures and `python -c "import jwt, boto3, apscheduler; print(jwt.__version__, boto3.__version__)"` prints `2.10.1 1.37.38`.

---

## Task 2: SQL `0007` Migration, `test_schema.py`, Pilot 5-Table Catalog, P15/0006 Baseline Anchor & M0.1 Option B (`"1.20"`)

**Files:**
- Create: `backend/sql/migrations/0007_multi_tenant_user_training_sets/{forward.sql,rollback.sql,rehearse.sh,README.md}`
- Modify: `backend/sql/schema.sql`, `backend/sql/pilot_init.sh`, `docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql`, `backend/tests/test_schema.py`
- Modify: `backend/qmt_pilot_db.py`, `backend/tests/fixtures/business_catalog_fingerprint.txt`, `backend/publish_manifest.py`
- Modify: `docs/runbooks/2026-08-24-qmt-nas-p15-reset-training-sets.sql`, `backend/generate_rebuild_sql.py`, `backend/tests/test_generate_rebuild_sql.py`
- Modify: `backend/sql/migrations/0006_training_sets_relative_file_path/rehearse.sh`, `.github/workflows/schema-smoke.yml`, `backend/tests/pilot_pg_integration.py`
- Modify: `docs/governance/m01-schema-versioning-contract.md`, `kline_trainer_modules_v1.4.md`
- Modify: `backend/tests/test_frozen_contract_texts.py`, `backend/tests/test_publish_bundle.py`, `backend/tests/test_migrations.py`, `backend/tests/test_qmt_pilot_db.py`
- Modify (**Option B Strict Scope ONLY**): `ios/Contracts/Sources/KlineTrainerContracts/Models/Models.swift`, `ios/Contracts/Tests/KlineTrainerContractsTests/{ModelsTests.swift,Drawing/CycleFibTimeRulerIntegrationTests.swift,Render/RenderStateBuilderTests.swift}`, `ios/Contracts/Tests/KlineTrainerPersistenceTests/{GoldenWavePersistenceRoundtripTests.swift,PolylinePersistenceRoundtripTests.swift,M01MatrixSyncGuardTests.swift}`

**Interfaces:**
- *Consumes:* Baseline PostgreSQL 15.12 `schema.sql` (`origin/main@506f9c80`), `CONTRACT_VERSION = "1.19"`, M0.1 Bump Rule A.
- *Produces:*
  - Table `public.user_training_sets(user_id TEXT, training_set_id INTEGER, status VARCHAR(16), lease_id UUID, leased_at TIMESTAMPTZ, lease_expires_at TIMESTAMPTZ, completed_at TIMESTAMPTZ, updated_at TIMESTAMPTZ)` with `PK (user_id, training_set_id)`, `FK (training_set_id) REFERENCES public.training_sets(id) ON DELETE RESTRICT`, `CHECK` constraints (`ck_user_training_sets_user_id` regex `^[A-Za-z0-9._:@-]{1,128}$`, `ck_user_training_sets_status`, `ck_user_training_sets_time_order`, `ck_user_training_sets_state_invariant`), and 3 indexes (`idx_user_training_sets_lease_expire` partial `WHERE status = 'reserved'`, `idx_user_training_sets_user_status`, `idx_user_training_sets_training_set_id`).
  - Recomputed 5-table `CANONICAL_BUSINESS_CATALOG_SHA256` covering `stocks`, `klines`, `stock_coverage`, `training_sets`, `user_training_sets`.
  - Synchronized `CONTRACT_VERSION = "1.20"` across Swift, Python, `m01`, and `modules`.

- [ ] **Step 1:** Write/update failing schema, contract, and migration guard tests first:
  - In `backend/tests/test_schema.py`: update the expected table set at `:40` to 5 tables (`{"stocks", "klines", "training_sets", "stock_coverage", "user_training_sets"}`) and add AST assertions for `user_training_sets` columns, PK, FK `ON DELETE RESTRICT`, all 4 `CHECK` constraints, and all 3 indexes (keeping `test_schema.py` 100% DB-free via `pglast`).
  - In `backend/tests/test_qmt_pilot_db.py`: expect `CONTRACT_VERSION == "1.20"`, `user_training_sets` in `PILOT_REQUIRED_TABLES`, and `user_training_sets` before `training_sets` in `PILOT_RESET_TABLES` (DB-free).
  - In `backend/tests/pilot_pg_integration.py` (DB integration test, 0-skip under `schema-smoke.yml`): update `_disposable_pilot_db` role grants to include `public.user_training_sets`, update reset verification to assert `user_training_sets` is emptied alongside `training_sets`, and add real PostgreSQL 5-table fingerprint tamper mutation tests (altering column type, dropping CHECK, dropping PK, or dropping an index on `user_training_sets` changes `_BUSINESS_CATALOG_FINGERPRINT_SQL` output hash & triggers fail-closed mismatch).
  - In `backend/tests/test_frozen_contract_texts.py`, `test_publish_bundle.py`, and `test_migrations.py`: expect `"1.20"` & `0007_multi_tenant_user_training_sets` (preserving `0012_v1.19_trainingset_clock`, `v3` count = 3 at `:146`, and C1.5 historical assertions).
  - In `backend/tests/test_generate_rebuild_sql.py`: add assertions for P15 2-table `LOCK TABLE` (`training_sets, user_training_sets`), `kline.legacy_tenant` validation, `RAISE EXCEPTION` on `user_id <> legacy_tenant` or `status = 'completed'`, and child-row cleanup before parent reset.
- [ ] **Step 2:** Run `pytest backend/tests/test_schema.py backend/tests/test_qmt_pilot_db.py backend/tests/test_frozen_contract_texts.py backend/tests/test_generate_rebuild_sql.py -v` and confirm failures against pre-edit baseline.
- [ ] **Step 3:** Implement PostgreSQL DDL, migration `0007`, P15/0006 alignment, and Pilot updates:
  - Add `public.user_training_sets` + constraints + indexes + comments to `backend/sql/schema.sql`, `backend/sql/pilot_init.sh` (explicit `SELECT, INSERT, UPDATE, DELETE` grant), and `docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql` (table, columns, PK, FK `ON DELETE RESTRICT`, 4 CHECKs, 3 indexes); update `.github/workflows/schema-smoke.yml:74-78` fresh-schema P6b expected count summary to the new verified HEAD counts.
  - Author `0007/forward.sql` (no `IF NOT EXISTS`; `DO $$` resolves & regex-validates `kline.legacy_tenant` defaulting to `'anonymous_default'`, creates `public.user_training_sets`, backfills `public.training_sets` `WHERE status IN ('reserved', 'sent')` with `leased_at = COALESCE(reserved_at, NOW())`).
  - Author `0007/rollback.sql` (`DO $$` validates `kline.legacy_tenant`, aborts with `RAISE EXCEPTION` before any writeback or `DROP TABLE` if `EXISTS (SELECT 1 FROM public.user_training_sets WHERE user_id <> legacy_tenant)` OR `EXISTS (SELECT 1 FROM public.user_training_sets WHERE status = 'completed')`, otherwise restores `public.training_sets` lease columns and clears remaining rows, then `DROP TABLE public.user_training_sets`).
  - Author `0007/rehearse.sh` (`${VAR}` braces for `test_migrations.py` compliance) testing all 5 Spec §5.4 scenarios on `postgres:15.12`.
  - Update `backend/qmt_pilot_db.py` (`CONTRACT_VERSION = "1.20"`, 5-table `PILOT_REQUIRED_TABLES` / `PILOT_RESET_TABLES`, 5-table `_BUSINESS_CATALOG_FINGERPRINT_SQL`), recompute canonical SHA on real `postgres:15.12` into `CANONICAL_BUSINESS_CATALOG_SHA256` & `backend/tests/fixtures/business_catalog_fingerprint.txt`, and update `backend/publish_manifest.py` docstring note.
  - Update `docs/runbooks/2026-08-24-qmt-nas-p15-reset-training-sets.sql` and `backend/generate_rebuild_sql.py` (including `_verify_p15_body` AST checks) to lock & guard `user_training_sets` when `to_regclass('public.user_training_sets') IS NOT NULL` while preserving `0006` compatibility.
  - Anchor `backend/sql/migrations/0006_training_sets_relative_file_path/rehearse.sh` post-0006 P6b (`63`-item) & 4-table fingerprint check to `git show 506f9c80:...`; update `.github/workflows/schema-smoke.yml` (`0006` baseline job, new `0007` rehearsal step, `kt_p11_p15_smoke` covering `user_training_sets` cleanup and multi-tenant/`completed` abort, and `pilot-pg-integration` job).
- [ ] **Step 4:** Synchronize M0.1 docs (`m01-schema-versioning-contract.md`, `kline_trainer_modules_v1.4.md` lines `:144-146` and `:2239` cleanly preserving `v3` count = 3) and the 7 bounded `ios/Contracts/` Option B files (`Models.swift` + 6 test files updating `"1.19"` → `"1.20"` and `0007_multi_tenant_user_training_sets` in `M01MatrixSyncGuardTests.swift`). Verify `git diff ios/` touches zero other files and leaves `0012_v1.19_trainingset_clock` untouched.
- [ ] **Step 5:** Verify locally:
  - `bash backend/sql/migrations/0007_multi_tenant_user_training_sets/rehearse.sh`
  - `bash backend/sql/migrations/0006_training_sets_relative_file_path/rehearse.sh`
  - `pytest backend/tests/test_schema.py backend/tests/test_migrations.py backend/tests/test_qmt_pilot_db.py backend/tests/test_generate_rebuild_sql.py backend/tests/test_frozen_contract_texts.py backend/tests/test_publish_bundle.py -v`
  - `pytest backend/tests/pilot_pg_integration.py -q -rs` (against local Pilot PG `15.12` container)
  - `swift test --package-path ios/Contracts`

---

## Task 3: Multi-Tenant Lease Logic, Repository & Dual-Mode B4 Scheduler

**Files:**
- Modify: `backend/app/lease_logic.py`, `backend/app/lease_repo.py`, `backend/app/scheduler.py`, `backend/app/scheduler_main.py`
- Modify: `backend/tests/test_lease_logic.py`, `backend/tests/test_scheduler.py`, `backend/tests/pilot_pg_integration.py`
- Create: `backend/tests/test_multi_tenant_leases.py`, `backend/tests/test_scheduler_modes.py`

**Interfaces:**
- *Consumes:* Task 2 `public.user_training_sets` schema & indexes, `scheduler_logic.is_expired_reserved` / `compute_replenish_deficit`.
- *Produces:*
  - `DownloadOutcome(str, Enum): NOT_FOUND, LEASE_INVALID, AUTHORIZED` and `DownloadAuthorization(outcome: DownloadOutcome, file_path: Optional[str] = None, content_hash: Optional[str] = None, lease_expires_at: Optional[datetime] = None, lease_id: Optional[UUID] = None, status: Optional[str] = None)` in `lease_logic.py` / `lease_repo.py`.
  - Exact backward-compatible tenant-scoped `LeaseRepository` ABC signatures:
    - `reserve_meta(count: int, lease_id: UUID, expires_at: datetime, now: datetime, *, user_id: str = DEFAULT_TENANT_ID) -> list[dict]` (preserving route-generated `lease_id` & `expires_at` contract at `routes.py:85-90`)
    - `confirm(training_set_id: int, lease_id: UUID, now: datetime, *, user_id: str = DEFAULT_TENANT_ID) -> ConfirmOutcome`
    - `authorize_download(training_set_id: int, *, lease_id: Optional[UUID], user_id: str = DEFAULT_TENANT_ID, allow_leaseless: bool = False, now: datetime) -> DownloadAuthorization`
    - `AsyncpgLeaseRepository.count_unsent(now: Optional[datetime] = None, *, include_default_tenant: bool = False, default_tenant_id: str = DEFAULT_TENANT_ID) -> int`
    - `AsyncpgLeaseRepository.rollback_expired(now: Optional[datetime] = None) -> list[int]` (deleting expired `status = 'reserved' AND lease_expires_at < $1` rows across all tenants and returning affected `training_set_id` values)
  - `SCHEDULER_MODE` (`full` | `reclaim_only`) enforcement in `scheduler_main.py` + `build_reclaim_scheduler` in `scheduler.py`.

- [ ] **Step 1:** Update existing unit test suites (`test_lease_logic.py`, `test_scheduler.py`) and write new failing DB-free tests (`test_multi_tenant_leases.py`, `test_scheduler_modes.py`) + PG concurrency integration tests (`pilot_pg_integration.py`):
  - Update `test_lease_logic.py`: migrate `InMemoryLeaseRepository` per-user `user_training_sets` state assertions (preserving `reserve_meta(count, lease_id, expires_at, now)` defaults for `DEFAULT_TENANT_ID`), keep `authorize_download` / compat `get_file_path` coverage explicit, and extend the AST SQL guard (`test_runtime_training_sets_sql_explicitly_qualifies_public_schema`) to require explicit `public.` qualification on `user_training_sets` as well as `training_sets`.
  - Update `test_scheduler.py`: align `InMemoryLeaseRepository` per-user lease state expectations with sparse `user_training_sets` semantics (`rollback_expired` deleting expired `reserved` rows across tenants so `count_unsent` returns `5`), plus updated `scheduler_main` startup mode defaults.
  - Create `test_multi_tenant_leases.py` (DB-free `InMemoryLeaseRepository` & SQL-AST / mock-pool assertions): two users (`user_a`, `user_b`) independently reserving the same catalog item, cross-tenant `lease_id` returning `LEASE_INVALID`, same-user `confirm` `IDEMPOTENT_OK` even after expiry, `authorize_download` blocking `sent`/`completed` for leased calls while permitting controlled leaseless compat only for `DEFAULT_TENANT_ID` non-completed rows, and all 4 `count_unsent` cases (0 tenants -> `T`, 1 tenant, tightest-tenant triggers replenishment `<= 40`, two-tenant exhaustion -> `remaining = 0` & `deficit = 100`) excluding expired `reserved` rows.
  - Create `test_scheduler_modes.py`: verify `STORAGE_BACKEND=s3` + `SCHEDULER_MODE=full` fails closed at startup, and `SCHEDULER_MODE=reclaim_only` runs startup + periodic `rollback_expired` without requiring `TRAINING_SETS_DIR` or invoking `generate_batch`.
  - Add real PG `15.12` concurrency tests to `backend/tests/pilot_pg_integration.py` (wired in `schema-smoke.yml`, zero skips in `backend-tests.yml`): concurrent same-user `reserve_meta` serialized by `pg_advisory_xact_lock(hashtextextended('uts:' || $1, 0))` without over-issuing `count`, and concurrent `reserve_meta` expiry overwrite vs `rollback_expired` preserving `sent` commits.
- [ ] **Step 2:** Run `pytest backend/tests/test_lease_logic.py backend/tests/test_scheduler.py backend/tests/test_multi_tenant_leases.py backend/tests/test_scheduler_modes.py -v` and confirm failure.
- [ ] **Step 3:** Implement `lease_logic.py`, `lease_repo.py`, `scheduler.py`, `scheduler_main.py`:
  - Implement sparse tenant state on `InMemoryLeaseRepository` & `AsyncpgLeaseRepository` (`reserve_meta` with `pg_advisory_xact_lock(hashtextextended('uts:' || $1, 0))` + `INSERT ... ON CONFLICT (user_id, training_set_id) DO UPDATE WHERE status = 'reserved' AND lease_expires_at <= $now`, `confirm` with `SELECT ... FROM public.user_training_sets ... FOR UPDATE` + catalog check, `authorize_download`, 4-case `count_unsent`, and global `rollback_expired`), keeping all `user_training_sets` references explicitly schema-qualified (`public.user_training_sets`).
  - Update `scheduler.py` & `scheduler_main.py` (`SCHEDULER_MODE`, fail-closed `s3 + full`, optional `output_dir: Optional[str]` in `reclaim_only`, `LEASE_RECLAIM_INTERVAL_SECONDS`, startup schema gate `to_regclass('public.user_training_sets') IS NOT NULL`).
- [ ] **Step 4:** Verify `pytest backend/tests/test_lease_logic.py backend/tests/test_scheduler.py backend/tests/test_multi_tenant_leases.py backend/tests/test_scheduler_modes.py -v` passes with zero failures, and execute `pytest backend/tests/pilot_pg_integration.py -q -rs` against local PG `15.12`.

---

## Task 4: Pluggable `StorageProvider` (`LocalStorageProvider` & `S3CompatibleStorageProvider`)

**Files:**
- Create: `backend/app/storage.py`
- Create: `backend/tests/test_storage_provider.py`

**Interfaces:**
- *Consumes:* `training_set_paths.validate_relative_file_path` / `verify_training_sets_root` / `check_root_identity`, `boto3==1.37.38` + `botocore.config.Config`, Task 3 `DownloadAuthorization.lease_expires_at`.
- *Produces:*
  - `LocalFileTarget(data: bytes, content_md5_b64: str, sha256_hex: str, cache_policy: str)`
  - `PresignedUrlTarget(url: str, expires_in: int, expires_at: datetime, content_hash: str, cache_policy: str, sha256_hex: Optional[str] = None)`
  - `StorageProvider` ABC (`resolve_download(file_path, *, content_hash, lease_expires_at, now) -> LocalFileTarget | PresignedUrlTarget`, `check_readiness() -> tuple[bool, str]`), `compute_effective_presign_ttl`, and `redact_url_for_log`; `LocalStorageProvider` invokes module-level `read_training_set_bytes_from_root` (imported from `app.training_set_paths`) as the explicit fault-injection seam for `OSError` / `FileNotFoundError` tests.

- [ ] **Step 1:** Write failing unit tests in `backend/tests/test_storage_provider.py` verifying all 9 Spec §3.2 invariants offline:
  - Env-cleared credential isolation (`monkeypatch` clearing `AWS_ACCESS_KEY_ID`/`AWS_SECRET_ACCESS_KEY`/`AWS_SESSION_TOKEN`/`AWS_PROFILE` + invalidating `AWS_SHARED_CREDENTIALS_FILE` so zero host credentials load); fail closed when explicit static S3 credentials are empty/missing.
  - `LocalStorageProvider` valid read, SHA-256 hex digest, `Content-MD5`, `X-Training-Set-Cache-Policy`, directory traversal rejection, and `root_identity` readiness failure.
  - `S3CompatibleStorageProvider`: `S3_PRESIGN_TTL_SECONDS` bounds (`30..900`), `strict` non-loopback `http://` fail-closed vs loopback `127.0.0.1`/`localhost` HTTP allowed locally, `S3_KEY_PREFIX` + `validate_relative_file_path` normalization, `s3v4` + `addressing_style` + `when_required` checksum Config passed to `boto3.client`, `effective_ttl = min(S3_PRESIGN_TTL_SECONDS, floor(lease_expires_at - now))`, expired/sub-1s lease refusal, **strict assertion that `resolve_download` invokes ONLY `generate_presigned_url('get_object', ...)` with zero hot-path `head_object` / `list_objects*` / write calls**, and log/exception redaction stripping `X-Amz-Signature`, `X-Amz-Credential`, `X-Amz-Security-Token`, and Secret keys.
- [ ] **Step 2:** Run `pytest backend/tests/test_storage_provider.py -v` and confirm failure.
- [ ] **Step 3:** Implement `backend/app/storage.py` (`LocalStorageProvider`, `S3CompatibleStorageProvider`, `compute_effective_presign_ttl`, `redact_url_for_log`).
- [ ] **Step 4:** Verify `pytest backend/tests/test_storage_provider.py -v` passes offline with zero real network calls.

---

## Task 5: Startup Configuration, `PyJWT` Validation & `TenantIdentity` Boundary

**Files:**
- Create: `backend/app/config.py`, `backend/app/auth.py`
- Create: `backend/tests/test_auth_config_and_jwt.py`

**Interfaces:**
- *Consumes:* Env vars (`AUTH_MODE`, `LEGACY_COMPAT_ACKNOWLEDGED`, `ALLOW_LEGACY_GET_META`, `ALLOW_LEGACY_LEASELESS_DOWNLOAD`, `DEFAULT_TENANT_ID`, `AUTH_JWT_SECRET`, `AUTH_JWT_ISSUER`, `AUTH_JWT_AUDIENCE`, `AUTH_JWT_LEEWAY_SECONDS`, `STORAGE_BACKEND`, S3 vars, `RATE_LIMIT_*`, `SCHEDULER_*`, `TRAINING_SET_CACHE_POLICY`), `PyJWT==2.10.1`.
- *Produces:*
  - `AppSettings`, `load_settings_from_env()` with fail-closed validation.
  - `TenantIdentity(user_id: str, is_anonymous_compat: bool)`.
  - `resolve_tenant_identity(authorization_header: Optional[str], settings: AppSettings) -> TenantIdentity` raising controlled `AuthError` (`401 {"error": "unauthorized"}`, `WWW-Authenticate: Bearer`) with sanitized audit logs (`auth_missing` vs `auth_invalid_<reason>`).

- [ ] **Step 1:** Write failing unit tests in `backend/tests/test_auth_config_and_jwt.py`:
  - Startup fail-closed checks: `legacy_compat` without `LEGACY_COMPAT_ACKNOWLEDGED=true`; `strict` with any `ALLOW_LEGACY_*` or `LEGACY_COMPAT_ACKNOWLEDGED=true`; short/weak `AUTH_JWT_SECRET` (`< 32` UTF-8 bytes or blacklist placeholder `changeme`/`secret`/`dev-secret`); invalid `AUTH_JWT_LEEWAY_SECONDS` (`< 0` or `> 120`); invalid `DEFAULT_TENANT_ID`; `strict` + non-loopback `http://` S3 endpoint without explicit local flag.
  - JWT rejection matrix (`401`): missing header (`strict`), empty header `""` (both `strict` & `legacy_compat`), `Basic ...`, empty `Bearer `, wrong signature, `alg=none`, `RS256`, missing `exp`, expired beyond leeway, missing/blank/invalid-regex `sub`, **`sub == DEFAULT_TENANT_ID` reserved namespace collision**, wrong/missing `iss` or `aud` when configured.
  - Valid `HS256` token accepted (`is_anonymous_compat=False`); missing `Authorization` header allowed ONLY in acknowledged `legacy_compat` (`is_anonymous_compat=True` with warning log); zero secrets or raw JWTs in `caplog`.
- [ ] **Step 2:** Run `pytest backend/tests/test_auth_config_and_jwt.py -v` and confirm failure.
- [ ] **Step 3:** Implement `backend/app/config.py` and `backend/app/auth.py` (`algorithms=["HS256"]`, `options={"require": ["exp", "sub"]}`, strict header presence `authorization_header is None`).
- [ ] **Step 4:** Verify `pytest backend/tests/test_auth_config_and_jwt.py -v` passes cleanly.

---

## Task 6: Public API Route Hardening, Bounded Rate Limiter, Probes, Legacy Test Migration & OpenAPI `1.5`

**Files:**
- Create: `backend/app/rate_limit.py`
- Modify: `backend/app/routes.py`, `backend/app/main.py`, `backend/openapi.yaml`, `backend/tests/test_openapi.py`
- Modify: `backend/tests/test_routes.py`, `backend/tests/test_health.py`, `backend/tests/test_scheduler.py`
- Create: `backend/tests/test_rate_limit_and_probes.py`, `backend/tests/test_api_routes_hardening.py`

**Interfaces:**
- *Consumes:* Task 3 (`LeaseRepository` + `DownloadAuthorization`), Task 4 (`StorageProvider`), Task 5 (`AppSettings`, `resolve_tenant_identity`, `TenantIdentity`).
- *Produces:*
  - `BoundedSlidingWindowRateLimiter` (`MAX_RATE_LIMIT_BUCKETS` default `10000`, overflow buckets `__overflow_ip__`/`__overflow_user__`, `RATE_LIMIT_TRUSTED_PROXIES` CIDR parser, XFF `<= 2048` bytes / `<= 32` hops, `malformed_xff:<peer_ip>`, probe exemptions).
  - Routes: `POST /training-sets/meta`, conditional `GET /training-sets/meta` (`Deprecation: true` vs `405` + `Allow: POST`), `GET /training-set/{id}/download` (`mode=stream|json`, `307` vs `200`, `Content-MD5` + `X-Content-SHA256` + `X-Training-Set-Cache-Policy`), `POST /training-set/{id}/confirm`, `GET /health` (unchanged), `GET /healthz`, `GET /readyz`.
  - Uniform `422 {"error": "validation_error"}` via `RequestValidationError` handler, `0007` schema gate at `lifespan` startup, OpenAPI `1.5`.

- [ ] **Step 1:** Update existing tests (`test_openapi.py`, `test_routes.py`, `test_health.py`, `test_scheduler.py`) and write failing hardening/probe tests (`test_rate_limit_and_probes.py`, `test_api_routes_hardening.py`):
  - Update `backend/tests/test_openapi.py`: upgrade path matrix & `ErrorResponse` enum (`lease_expired`, `not_found`, `unauthorized`, `validation_error`, `rate_limited`, `method_not_allowed`, `internal_error`) to OpenAPI `1.5`, preserving 100% of existing `tests/contract-fixtures/*.json` & `^[0-9a-f]{8}$` assertions.
  - Update `backend/tests/test_routes.py`: configure `_client()` with an explicit acknowledged `legacy_compat` `AppSettings` test dependency override (`app.dependency_overrides[routes.get_settings]`), add a shared acknowledged `legacy_compat` env helper covering ALL direct `TestClient(app)` lifespan root-identity tamper tests (`:308,336,361,388`), and relocate `monkeypatch.setattr(routes, "read_training_set_bytes_from_root", ...)` (`:410,463`) to `app.storage.read_training_set_bytes_from_root` matching `LocalStorageProvider` (keeping fail-closed strict production defaults untouched); verify `test_health.py` `/health` contract parity.
  - Update `backend/tests/test_scheduler.py` startup/lifespan tests: add a module-scoped/shared compat-env fixture or helper covering ALL direct `TestClient(main.app)` and `main.lifespan(main.app)` callers (`:303,360,391,402,420,496,542,593,614,639,673` — explicitly including `test_main_lifespan_no_dsn_with_invalid_training_sets_dir_fails_closed` at `:649/:673` so startup config validation succeeds before testing `TrainingSetRootError` or other lifespan paths), and update `_install_fake_asyncpg` (`:307-342`) with `schema_ready: bool = True` so `_FakeConn.fetchval` returns `"public.user_training_sets"` (or `None` to test fail-closed missing-`0007` startup refusal) for `to_regclass('public.user_training_sets')` queries while preserving `lock_result` for `pg_try_advisory_lock`.
  - Create `backend/tests/test_rate_limit_and_probes.py`: `429` + `Retry-After`, bucket saturation without evicting active buckets (new keys use `__overflow_ip__`/`__overflow_user__`), untrusted peer ignores spoofed `X-Forwarded-For`, trusted CIDR strips hops, oversized (`> 2048B` / `> 32` hops) or malformed XFF routes to `malformed_xff:<peer_ip>`, probe exemptions; `/healthz` `200`, `/readyz` `"database": "inmemory"` when DB unconfigured, bounded `2s` DB timeout on asyncpg probe failure (`503`), S3 `"s3_configured"` readiness without live `HeadBucket`.
  - Create `backend/tests/test_api_routes_hardening.py`: `POST /training-sets/meta` partial-200; `legacy_compat` `GET /training-sets/meta` returns `Deprecation: true`; `strict` `GET /training-sets/meta` returns `405` + `Allow: POST`; route-level `401 {"error": "unauthorized"}` includes `WWW-Authenticate: Bearer`; invalid query/UUID returns `422 {"error": "validation_error"}`; cross-tenant `lease_id` returns `409`; post-confirm `/download` returns `409 lease_expired`; S3 `307` response sets `Cache-Control: no-store` + `Vary: Authorization`; `mode=json` returns `Cache-Control: no-store` and omits `sha256` cleanly when unavailable on S3; `DefaultAPIClient.swift` HTTP sequence replay (`/health` -> `GET /training-sets/meta` -> leaseless `/download` -> `POST /confirm`) passes in acknowledged `legacy_compat` while rejecting leaseless `/download` for JWT users.
- [ ] **Step 2:** Run `pytest backend/tests/test_openapi.py backend/tests/test_routes.py backend/tests/test_health.py backend/tests/test_scheduler.py backend/tests/test_rate_limit_and_probes.py backend/tests/test_api_routes_hardening.py -v` and confirm failure.
- [ ] **Step 3:** Implement `backend/app/rate_limit.py`, upgrade `backend/app/routes.py` & `backend/app/main.py` (preserving InMemory + Local defaults cleanly for isolated `app.dependency_overrides` tests), and upgrade `backend/openapi.yaml` to `version: "1.5"`.
- [ ] **Step 4:** Verify `pytest backend/tests/test_openapi.py backend/tests/test_routes.py backend/tests/test_health.py backend/tests/test_scheduler.py backend/tests/test_rate_limit_and_probes.py backend/tests/test_api_routes_hardening.py -v` passes cleanly with `0` failures.

---

## Task 7: Production Compose, Caddy Proxy, `publish_compose_e2e.py`, `.env` Scanner & `DEPLOY_CLOUD.md`

**Files:**
- Modify: `backend/docker-compose.yml`, `backend/.env.example`, `backend/tests/publish_compose_e2e.py`
- Create: `backend/docker-compose.prod.yml`, `backend/Caddyfile`, `backend/DEPLOY_CLOUD.md`
- Modify: `backend/tests/test_env_example_coverage.py`, `backend/tests/test_compose_deployment.py`

**Interfaces:**
- *Consumes:* Task 5 `AppSettings` env vars & defaults, Task 6 `rate_limit` / `Caddy` edge header expectations.
- *Produces:*
  - Digest-pinned `docker-compose.prod.yml` (`name: kline-trainer-prod`), internal bridge IPAM subnet matching `api` `RATE_LIMIT_TRUSTED_PROXIES`, hardcoded fail-closed env settings, single-worker `api`, `scheduler` (`reclaim_only`), optional `local-s3` MinIO profile (`127.0.0.1` only).
  - Updated `publish_compose_e2e.py` querying `public.user_training_sets` + schema-before-API boot ordering.
  - Extended `test_env_example_coverage.py` scanner + full `backend/.env.example` + complete `backend/DEPLOY_CLOUD.md`.

- [ ] **Step 1:** Update `backend/tests/test_env_example_coverage.py` and `backend/tests/test_compose_deployment.py` first:
  - In `test_env_example_coverage.py`: add unit test fixtures proving Compose/Caddy extraction scans `docker-compose.yml`, `docker-compose.prod.yml`, and `Caddyfile` across `${VAR}`, `${VAR:-d}`, `${VAR-d}`, `${VAR:?e}`, `${VAR?e}`, `${VAR:+a}`, `${VAR+a}`, bare `$VAR`, `{$VAR}`, `{$VAR:d}`, catches `DB_BIND_HOST`/`API_BIND_HOST`/`DATABASE_URL`/`TRAINING_SETS_HOST_DIR` and Caddy defaults, while ignoring `$${POSTGRES_USER}` / `$${POSTGRES_DB}` runtime escapes.
  - In `test_compose_deployment.py`: assert `docker-compose.yml` binds compat vars & `127.0.0.1`; assert `docker-compose.prod.yml` pins digests (no `:latest`), has zero host `ports:` on `db`/`api`/`scheduler` (only `caddy` `80`/`443`), configures an explicit internal bridge subnet matching `api`'s `RATE_LIMIT_TRUSTED_PROXIES`, verifies `Caddyfile` sets empty `trusted_proxies` & overwrites untrusted `X-Forwarded-For`, checks single-worker uvicorn invocation, fails `docker compose -f backend/docker-compose.prod.yml config` when `AUTH_JWT_SECRET` is absent/empty, and runs `docker compose -f backend/docker-compose.prod.yml config` with a hostile `.env` (`AUTH_MODE=legacy_compat`, `ALLOW_LEGACY_GET_META=true`, `ALLOW_LEGACY_LEASELESS_DOWNLOAD=true`, `LEGACY_COMPAT_ACKNOWLEDGED=true`, `RATE_LIMIT_ENABLED=false`, `S3_ALLOW_INSECURE_HTTP=true`) proving rendered `api` env remains strictly locked down.
- [ ] **Step 2:** Run `pytest backend/tests/test_env_example_coverage.py backend/tests/test_compose_deployment.py -v` and confirm failure.
- [ ] **Step 3:** Resolve exact verified multi-arch manifest-list `@sha256:` digests for official `caddy:2.9.1-alpine` and `minio/minio` release tag via `docker manifest inspect` (reusing `postgres:15.12@sha256:8f6fbd24...`), then update/author:
  - `backend/docker-compose.yml` (explicit `legacy_compat` bindings + `127.0.0.1`), `backend/Caddyfile`, `backend/docker-compose.prod.yml`, and `backend/.env.example` (Chinese comments for all new vars);
  - `backend/tests/publish_compose_e2e.py`: update `_read_lease_state` (`:496-505`) to read `public.user_training_sets` for `anonymous_default` joined to `public.training_sets` (`content_hash`), retain replay-preservation assertions, and update `test_live_publish_export_import_and_compose_api_roundtrip` (`:639-643`) to start `db` first (`up -d --wait db`), run `_wait_and_apply_schema`, and then start `api` (`up -d --build --wait api`);
  - `backend/DEPLOY_CLOUD.md`: explicitly cover (1) non-deployment-authorization & zero-spend notice, (2) private bucket + prefix-scoped `s3:GetObject`-only IAM policy + transferable/irrevocable presigned URL warning + zero hot-path `HeadObject` disclosure, (3) Object-First -> Catalog-Second publish order & missing-object catalog reconciliation runbook, (4) independent operational S3 connectivity & sample-fetch smoke verification command, (5) non-MinIO standard S3v4 templates labeled `"pending P0-4 live verification"`, (6) single-worker rate-limit scaling boundary, and (7) NAS -> Cloud cutover checklist with matching `kline.legacy_tenant`.
- [ ] **Step 4:** Verify `pytest backend/tests/test_env_example_coverage.py backend/tests/test_compose_deployment.py backend/tests/test_dockerfile.py -v` passes, and execute `pytest backend/tests/publish_compose_e2e.py -q -rs` (local Docker Compose E2E).

---

## Task 8: Local `local-s3` MinIO E2E Runner, Full Verification Gates & PR Acceptance Checklist

**Files:**
- Create: `backend/tests/test_minio_s3_e2e.py` (offline loopback HTTP test double; Linux CI 0-skip compliant)
- Create: `backend/scripts/verify_local_s3_e2e.py` (real Docker `local-s3` MinIO + PG 15.12 runner)

**Interfaces:**
- *Consumes:* Tasks 1–7 runtime API, `docker-compose.prod.yml` `local-s3` profile + isolated local test override (`http://minio:9000` test isolation only without mutating prod template).
- *Produces:* Deterministic CI-safe `307` redirect verification + full real Docker MinIO IAM-separated end-to-end report + non-programmer Chinese PR acceptance checklist draft.

- [ ] **Step 1:** Author `backend/tests/test_minio_s3_e2e.py` (pure Python loopback HTTP servers + FastAPI `TestClient`, zero Docker dependency so `backend-tests.yml` maintains 0 skips): verify `307` cross-origin redirect preserves `GET`, strips `Authorization: Bearer ...` on cross-origin redirect, matches `.zip` bytes & CRC32 `content_hash`, handles `POST /confirm` -> post-`sent` `409 lease_expired`, and handles unreachable-S3 endpoint cleanly alongside `/readyz` `"s3_configured"`.
- [ ] **Step 2:** Author `backend/scripts/verify_local_s3_e2e.py` targeting live Docker PG `15.12` + `local-s3` MinIO (`127.0.0.1` loopback test instance):
  - Use isolated admin credentials strictly to create a private bucket (no public-read), upload verified `.zip` objects **before** inserting catalog rows (Object-First -> Catalog-Second), and provision a dedicated **prefix-scoped `s3:GetObject`-only** policy/user for the API container.
  - Assert anonymous HTTP `GET` against the MinIO bucket returns `403`, and assert the API credentials fail `PutObject` / `DeleteObject` with `403`.
  - Exercise `POST /training-sets/meta` -> `307` redirect download (verifying Bearer header stripping, CRC32/SHA-256 parity) -> `mode=json` check -> retry download while lease remains valid (asserting TTL `<= lease_expires_at - now`) -> simulated expiry returning `409 lease_expired` -> second lease `POST /confirm` -> post-`sent` `409 lease_expired`.
  - Exercise missing-object (`NoSuchKey`) DB catalog entry: API signs URL without hot-path `HeadObject`, MinIO returns `404 NoSuchKey`, client skips `/confirm`, and B4 `reclaim_only` reclaims expired lease cleanly.
  - Stop MinIO container and verify `/readyz` honestly reports `"storage": "s3_configured"` while object download fails cleanly; tear down temporary containers afterwards.
- [ ] **Step 3:** Run full verification suite after all final code/SQL/Compose/docs edits:
  - `pytest backend/tests/` (Linux CI target: `0` failed, `0` skipped; macOS workspace target: `0` failed, skipped strictly confined to `sys.platform != "linux"` in `test_nas_expose_watchdog_flock.py`)
  - `bash backend/sql/migrations/0007_multi_tenant_user_training_sets/rehearse.sh`
  - `bash backend/sql/migrations/0006_training_sets_relative_file_path/rehearse.sh`
  - `pytest backend/tests/pilot_pg_integration.py -q -rs`
  - `pytest backend/tests/publish_compose_e2e.py -q -rs`
  - `python backend/scripts/verify_local_s3_e2e.py`
  - `swift test --package-path ios/Contracts`
  - `./scripts/quality-check.sh --incremental --python --shell`
  - `git diff --name-only origin/main...HEAD` (verify zero `轨道B` / Catalyst / UI leakage)
- [ ] **Step 4:** Draft the **non-programmer executable Chinese PR acceptance checklist** (`Spec §8.2 #5` requirement: local Docker one-command boot, single-user duplicate-draw prevention, two-user tenant isolation check, and Local vs S3 env switch check) ready for Pre-PR Review & PR body.

---

## Plan Self-Review (Rev 4)

1. **Spec & Round 1–3 Finding Closure:** Resolves all 7 Round 1 Major items (`test_schema.py` & `schema-smoke.yml:74-78`; `test_routes.py`/`test_lease_logic.py`/`test_scheduler.py`/`test_health.py` migrations & exact paths; `publish_compose_e2e.py` lease source & boot order; `reserve_meta`/`DownloadAuthorization` full signatures & payloads; `pilot_pg_integration.py` home for real PG concurrency & fingerprint mutation preserving CI 0-skip; complete prod Compose downgrade/Caddy/CIDR/single-worker assertions; IAM-separated MinIO E2E + `NoSuchKey`/retry/expiry + full `DEPLOY_CLOUD.md` checklist), all 3 Round 1 Minor items & Suggestions, all Round 2 findings (`R2-1`, `R2-2`, `R2-3`), and Round 3 finding `M3-1` (explicitly covering `test_scheduler.py:649/:673` and a shared compat-env fixture/helper across all `TestClient`/`lifespan` callers verified via `rg`).
2. **Placeholders & Ordering:** Zero "TBD"/fabricated digests (`caddy` & `minio` digests verified via `docker manifest inspect` in Task 7); clean Task 1 -> Task 8 dependency chain; strictly DB-free unit suite vs dedicated PG/Compose/MinIO integration runners.
3. **Scope Discipline:** Zero unrequested cloud deployments, Redis/K8s/multi-cloud subclasses, or P0-3 account CRUD; strictly bounded Option B `ios/Contracts/` synchronization.

---

## Execution Handoff
> Upon user Plan approval (`批准`), confirm execution mode (**Subagent-driven development** vs **Native inline `executing-plans`**), execute Tasks 1–8 cleanly, pass all local Docker / PG / MinIO / pytest / Swift gates, attach the non-programmer Chinese acceptance checklist, and complete L3 Independent Pre-PR Review before opening any PR.
