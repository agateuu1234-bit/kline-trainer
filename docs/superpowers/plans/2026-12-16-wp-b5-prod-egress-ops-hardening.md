# WP-B5 Implementation Plan (Draft v8): Production Egress Isolation, Cloud/NAS Ops Runbooks & Guard Hardening

> **Historical Planning Note:** Initial implementation plan written prior to final PG 15.12 behavioral discoveries and L3 Pre-PR Review Round 1 hardening. Superseded historical details (e.g., lines 100/115/128 on initial cutover/reopen wording and `gate-1 --reset`) are governed by the hardened runbooks ([`backend/DEPLOY_CLOUD.md`](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/轨道2/backend/DEPLOY_CLOUD.md) and [`docs/runbooks/2026-08-24-qmt-nas-deployment.md`](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/轨道2/docs/runbooks/2026-08-24-qmt-nas-deployment.md)).

> **For Antigravity:** Follow `workflow-routing` (`W2 — Standard`), `review-routing` (`L3 — Flagship`, independent Plan + Pre-PR reviews), and `engineering-quality`.

**Goal:** Deliver `WP-B5` on branch `feat/wp-b5-prod-egress-ops-hardening` off `origin/main` (`a8e5f119`), hardening production container egress/host isolation and `0008..0011` config wiring, updating Cloud and NAS deployment/rollback runbooks to `0011` / `CONTRACT_VERSION = "1.24"` / OpenAPI `1.9` (`17` persistent app tables + `5` sequences total, incl. `3` sequences added in `0009..0011`), formally closing `SD-R8-OPEN-Major-M1` with 5 mutually disjoint objective Phase-Split Recovery Checkpoints (`RP-1`..`RP-5`), and adding comprehensive automated ops guard tests plus local Docker PG/network behavioral verification.

**Architecture & Non-Goals:**
- **Zero Spend:** Configuration templates, runbooks, automated tests, and local Docker verification only. No cloud resource purchases, no live public cloud deployment (`WP-L1`), no destructive operations on fnOS NAS.
- **Strict Non-Goals:** Zero modifications to `ios/**`, `backend/sql/schema.sql`, `backend/sql/migrations/**`, `backend/openapi.yaml`, `docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql`, or `backend/app/*.py`.

**Baseline Anchors (`origin/main @ a8e5f119`):**
- `CONTRACT_VERSION = "1.24"` (`backend/qmt_pilot_db.py`), OpenAPI `"1.9"` (`backend/openapi.yaml`).
- `backend/sql/schema.sql` md5: `cf73b3d7b73bb693eff7a17f6a96adc2` (`17` persistent application tables + `5` sequences total: `klines_id_seq`, `training_sets_id_seq`, `user_identities_id_seq`, `sync_settled_seq`, `sync_state_seq`; `3` sequences added in `0009..0011`).
- `docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql` md5: `2f18793daf9c9573cb5e78541c5ad43c` (`332/332 PASS`: `165 列 + 119 约束（含主键/外键）+ 48 索引`).
- `CANONICAL_BUSINESS_CATALOG_SHA256 = "0a2239030d7d55dccd2240bd576e688b33cb337059d4f06df0e2df48ab7492c5"`.
- Historical Release-Pinned Commits & Stage-Matched P6b Snapshots (verified in `origin/main` git history):
  - `AT_0011` (HEAD): `a8e5f119` (`WP-B4`, `332/332 PASS`: `165 列 + 119 约束 + 48 索引`)
  - `AT_0010`: `025e4fc8` (`WP-B3`, `277/277 PASS`: `138 列 + 98 约束 + 41 索引`)
  - `AT_0009`: `649d7efc` (`WP-B2`, `179/179 PASS`: `90 列 + 61 约束 + 28 索引`)
  - `AT_0008`: `a145a51e` (`WP-B1`, `116/116 PASS`: `62 列 + 35 约束 + 19 索引`)
  - `AT_0007`: `9c6069c9` (`P0-2`, `81/81 PASS`: `46 列 + 22 约束 + 13 索引`)
  - `PRE_0007` (`0006`): `506f9c80` (`63/63 PASS`: `38 列 + 16 约束 + 9 索引`)
- Verified Docker Engine & Compose Support (`Docker 29.6.1`, `Docker Compose v5.3.0`):
  - `internal: true` + `driver_opts: { com.docker.network.bridge.gateway_mode_ipv4: isolated }` succeeded (`Internal=true`, `gateway_mode_ipv4=isolated`).
  - Compose override syntax `build: !reset null` + `pull_policy: never` verified (`rc=0`).
- `SD-R8-OPEN-Major-M1` Provenance: Carried by the `WP-B5` task mandate (absent from pre-`WP-B5` repository docs/state files); formally closed in `docs/runbooks/2026-08-24-qmt-nas-deployment.md` and `docs/superpowers/state/wp-b5-prod-egress-ops-hardening-state.md` with objective PostgreSQL + Docker behavioral rehearsal evidence.

---

## Task 1: 板块 A — `backend/docker-compose.prod.yml` & `backend/.env.example`

**Files:**
- Modify: `backend/docker-compose.prod.yml`
- Modify: `backend/.env.example`

**Requirements & Invariants:**
1. **Least-privilege network topology & hard Docker Engine prerequisite (`backend/docker-compose.prod.yml`)**:
   - Keep `name: kline-trainer-prod`, omit `version:`, retain exact `@sha256:` digests on `db` (`postgres:15.12`), `caddy` (`caddy:2.9.1-alpine`), and `minio` (`coollabsio/minio:RELEASE.2025-04-22T22-12-26Z`).
   - Define `networks`:
     - `public` (`driver: bridge`)
     - `egress` (`driver: bridge` — outbound-capable for Apple JWKS/Token/Revoke and HTTPS S3/R2; NOT `internal: true`)
     - `internal` (`driver: bridge`, `internal: true`, `driver_opts: { com.docker.network.bridge.gateway_mode_ipv4: isolated }`, `ipam.config[0].subnet: 172.30.240.0/24`)
   - **Hard Deployment Prerequisite**: Production deployment REQUIRES **Docker Engine >= 28.0** where `docker network inspect kline-trainer-prod_internal` reports `Internal == true` AND `Options["com.docker.network.bridge.gateway_mode_ipv4"] == "isolated"`.
   - Service boundaries:
     - `db`: `networks: [internal]` only; zero `ports`; zero `env_file`; `environment` strictly `POSTGRES_USER`, `POSTGRES_PASSWORD`, `POSTGRES_DB` (`:?`).
     - `api`: `networks: [internal, egress]` (NOT `public`); zero `ports`; zero `env_file`; `--workers 1`; retain all fail-closed guardrails (`AUTH_MODE: "strict"`, `LEGACY_COMPAT_ACKNOWLEDGED: "false"`, `ALLOW_LEGACY_GET_META: "false"`, `ALLOW_LEGACY_LEASELESS_DOWNLOAD: "false"`, `STORAGE_BACKEND: "s3"`, `S3_ALLOW_INSECURE_HTTP: "false"`, `RATE_LIMIT_ENABLED: "true"`, `RATE_LIMIT_TRUSTED_PROXIES: "172.30.240.0/24"`).
     - `scheduler`: `networks: [internal, egress]` (NOT `public`); zero `ports`; zero `volumes`; zero `env_file`; `STORAGE_BACKEND: "s3"`, `SCHEDULER_MODE: "reclaim_only"`.
     - `caddy`: `networks: [public, internal]` only (NOT `egress`); `ports: ["80:80", "443:443"]`; `environment` strictly `CADDY_SITE_ADDRESS` (`:?`).
     - `minio`: unchanged (`profiles: [local-s3]`, `127.0.0.1:9000/9001`, `networks: [public, internal]`).
2. **Fail-closed `0008..0011` environment wiring (`backend/docker-compose.prod.yml`)**:
   - Wire into `api` all remaining env fields read by `backend/app/config.py`: `0008` (`AUTH_*`), `0009` (all 19 `APPLE_*`, `APPLE_AUTH_ENABLED` defaulting to `false`), `0010` (8 `SYNC_*`), `0011` (4 `SYNC_*`).
   - Wire into `scheduler` ONLY `DATABASE_URL`, `STORAGE_BACKEND`, `SCHEDULER_MODE`, `LEASE_RECLAIM_INTERVAL_SECONDS`, and the 19 `APPLE_*` variables needed by `load_apple_settings_from_env()`. Never inject `AUTH_JWT_SECRET`, `S3_*`, `SYNC_*`, or `POSTGRES_PASSWORD`.
3. **`.env.example` check**: Keep all existing safe placeholders and bash `source` compatibility; clarify comments on network/secret isolation and `SYNC_CURSOR_HMAC_SECRET` (>= 16 chars when set).

**Verification:** `docker compose -f backend/docker-compose.prod.yml --env-file <mock.env> config --quiet` and `bash -n backend/.env.example`.

---

## Task 2: 板块 B — `backend/DEPLOY_CLOUD.md`

**Files:**
- Modify: `backend/DEPLOY_CLOUD.md`

**Requirements & Invariants:**
1. Align document to `0011` (`17` app tables + `5` sequences total〔含 `0009..0011` 新增 `3` 个序列〕, `CONTRACT_VERSION = "1.24"`, OpenAPI `1.9`, HEAD P6b `332/332 PASS` = `165 列 + 119 约束（含主键/外键）+ 48 索引`, `schema.sql` md5 `cf73b3d7b73bb693eff7a17f6a96adc2`, `p6b-schema-shape-check.sql` md5 `2f18793daf9c9573cb5e78541c5ad43c`), updating Zero-Spend notice (`WP-B5`, live cloud deferred to `WP-L1`) and §1 (`gateway_mode_ipv4: isolated`, `egress`, `public`).
2. Preserve §2–§6 contracts intact (exact `§3.2` `mktemp -d` export block and Python audit script without `s3:HeadObject` or `.lstrip("/")`, §4 S3 smoke, §5 templates, §6 Caddy/rate-limit, `ast.parse`-clean inline Python, no `psql "$DATABASE_URL"`).
3. Update `§7` (Fresh Cloud Path A & Existing Cloud Upgrade / Quiesced NAS-to-Cloud Cutover Path B):
   - **Key Generation & Isolation Rules**: `AUTH_JWT_SECRET` (`openssl rand -hex 32`), independent multi-`<kid>` `APPLE_TOKEN_ENCRYPTION_KEYS` + `APPLE_TOKEN_ENCRYPTION_ACTIVE_KEY_ID` (never reusing `AUTH_JWT_SECRET`), Apple P-256 PEM `\n` escaping in `chmod 600` `.env`, optional `SYNC_CURSOR_HMAC_SECRET` (>= 16 chars).
   - **Shared 3-Stage Startup with Ingress Closed**:
     - **Stage 1 (`api`)**: `up -d --wait api` -> verify `/healthz` (`200`), `/readyz` (`200`, `"storage": "s3_configured"`), `api` outbound HTTPS to `https://appleid.apple.com/auth/keys`, and `db` attached ONLY to `kline-trainer-prod_internal` (`Internal == true`, `gateway_mode_ipv4 == "isolated"`) + zero-egress;
     - **Stage 2 (`scheduler`, while `caddy` MUST remain stopped)**: `up -d scheduler`; capture `Id`, `StartedAt`, and bare `internal` IPv4 (`docker inspect`) at `t=0`, sleep stability window (`sleep 12`), re-inspect and verify ALL 4 checks:
       1) `Id` & `StartedAt` unchanged, `State.Running == true`, `RestartCount == 0`;
       2) `pg_locks` + `pg_stat_activity` in target DB (`a.datname = current_database()`) confirms `l.locktype = 'advisory' AND l.objsubid = 1 AND l.granted = true AND ((l.classid::bigint << 32) | (l.objid::bigint & 4294967295)) = 1110727917` AND `host(a.client_addr) = '<scheduler_internal_ip>'` (or `::inet`, NEVER bare `client_addr::text`) AND `a.backend_start >= '<container_started_at>'::timestamptz`;
       3) clean `scheduler` logs with zero fatal errors;
       4) `scheduler` outbound HTTPS reachability to `https://appleid.apple.com/auth/keys`;
     - **Stage 3 (`caddy`)**: ONLY after Stage 1 AND Stage 2 pass, `up -d caddy` -> verify HTTPS endpoint and §4 S3 smoke.
   - **Path A (Fresh Cloud Install)**: Docker >= 28.0 + `compose config --quiet` -> `up -d --wait db` (verify `gateway_mode_ipv4=isolated`) -> `backend/sql/schema.sql` -> independent-session HEAD `P6b` (`332/332 PASS`) -> Object-First/Catalog-Second + §3.2 `mktemp -d` audit -> 3-Stage Startup.
   - **Path B (Existing Cloud Upgrade & Quiesced NAS-to-Cloud Cutover, built-in `db` / `pgdata_prod`, Ordered Gate)**:
     1) **Step 1 — Secret-Safe Config Validation, Built-In `db:5432` Binding, `minio` State Capture & Target Quiesce**:
        - Verify Docker >= 28.0; pipe `docker compose -f backend/docker-compose.prod.yml --env-file "$ENV_FILE" config --format json 2>/dev/null` into inline `python3` checker printing ONLY non-secret PASS/FAIL summary: verify `name == "kline-trainer-prod"`, `db` mounts `pgdata_prod`, `internal` has `gateway_mode_ipv4: isolated`, AND for **BOTH** `api` and `scheduler` rendered `DATABASE_URL`s, parse URL and assert exact **`host == "db"`**, **`port == 5432` (default 5432)**, `db_name == POSTGRES_DB`, and `username == POSTGRES_USER` (fail-closed if external host or mismatched port/db/user!).
        - **Capture prior `local-s3` `minio` active state (`MINIO_WAS_ACTIVE=0|1`) BEFORE stopping any container**, then stop `caddy api scheduler minio` (`$? -eq 0`) and confirm 0 running.
     2) **Step 2A — Conditional Bridge Replacement (ONLY if legacy `kline-trainer-prod_internal` lacks `gateway_mode_ipv4 == "isolated"`)**:
        - Enumerate ALL attached containers on `kline-trainer-prod_internal`, **fail closed** on any non-`kline-trainer-prod` container, stop & remove known project containers (`caddy api scheduler db minio`, preserving named volumes `pgdata_prod`, `minio_data`, `caddy_data`, `caddy_config` — NEVER `down -v`), remove legacy `kline-trainer-prod_internal`, and recreate via `up -d --wait db` (plus `--profile local-s3 up -d minio` ONLY if `MINIO_WAS_ACTIVE == 1`).
     3) **Step 2B — Unified Mandatory Post-Start `db` Gate (runs on BOTH replacement AND non-replacement branches BEFORE any backup/restore!)**:
        - Ensure `db` is running (`up -d --wait db`) and verify ALL 5 checks: (1) `db` project == `kline-trainer-prod` & mounted volume == `kline-trainer-prod_pgdata_prod`; (2) `db` attached ONLY to `kline-trainer-prod_internal` with `Internal == true` AND `gateway_mode_ipv4 == "isolated"`; (3) Step 1 confirmed BOTH `api` and `scheduler` `DATABASE_URL`s point to exact `db:5432` (`pg_isready` / TCP against `db` container verified) AND `SELECT current_database(), current_user` matches Step 1's `POSTGRES_DB` / `POSTGRES_USER`; (4) `pg_locks` has `0` granted locks on `1110727917`; (5) `pg_stat_activity` has `0` other non-self sessions on `current_database()`.
     4) **Step 3 — Pre-Backup Source Stage Gate + Verified Backup + Pristine `template0` Check & Quarantine Rename Swap**:
        - **Existing Cloud Upgrade**: classify `db` stage via read-only probe (`PRE_0007`..`AT_0011` / `PARTIAL_OR_DRIFT`) & pass `STARTING_STAGE`-matched P6b BEFORE backup -> take `pg_dump --no-owner --no-privileges` + stage-aware content+sequence+`OWNED BY` backup verification.
        - **Quiesced NAS-to-Cloud Cutover**: quiesce ALL NAS writers (`api`, external scheduler, Tailscale ingress, host B2 CLI writer) -> classify NAS stage & pass `STARTING_STAGE`-matched P6b BEFORE backup -> take NAS `pg_dump --no-owner --no-privileges` + stage-aware backup verification -> verify Cloud target DB is **100% pristine against `TEMPLATE template0` + zero large objects**:
          1. Assert `SELECT count(*) FROM pg_largeobject_metadata` == `0`;
          2. Create `_pristine_template0 TEMPLATE template0` and compare stripped `pg_dump --schema-only --no-owner --no-privileges` output byte-for-byte against `<target_db>`, rejecting ANY diff (extra schema, table, collation, function, type, extension);
          3. Create `<target_db>_staging TEMPLATE template0`, restore **transactionally** (`psql -v ON_ERROR_STOP=1 --single-transaction` or `pg_restore --single-transaction --no-owner --no-privileges --exit-on-error`), pass `STARTING_STAGE`-matched P6b + stage-aware backup verification on `<target_db>_staging`;
          4. Execute **quarantine-preserving rename swap** (from maintenance DB `postgres` with 0 active sessions on target/staging): `ALTER DATABASE <target_db> RENAME TO <target_db>_old_<opid>;` followed by `ALTER DATABASE <target_db>_staging RENAME TO <target_db>;` (with deterministic mid-swap recovery rule: if `<target_db>` is absent while `<target_db>_old_<opid>` and `<target_db>_staging` exist, verify P6b on `<target_db>_staging` and complete rename `-> <target_db>`, or restore `<target_db>_old_<opid> -> <target_db>` if aborting);
          5. ONLY AFTER post-swap `STARTING_STAGE`-matched P6b passes on `<target_db>`: `DROP DATABASE <target_db>_old_<opid>;` and `DROP DATABASE _pristine_template0;`;
          6. Upload NAS `.zip` artifacts to S3/R2 BEFORE `§3.2` checksum audit.
     5) **Step 4 — Pending-Only Forward Migrations & 3-Stage Startup**:
        - Run `0007/forward.sql` ONLY if `STARTING_STAGE == PRE_0007` (with `kline.legacy_tenant=${LEGACY_TENANT}`), run `SELECT DISTINCT user_id FROM public.user_training_sets` ONLY when `0007` newly applied -> apply pending `0008..0011` -> independent-session HEAD `P6b` (`332/332 PASS`) -> §3.2 audit -> 3-Stage Startup (`api` -> `scheduler` -> `caddy`) -> §4 smoke. Retain external managed PG scope note.
4. Add `§8` full reverse rollback runbook (`0011 -> 0010 -> 0009 -> 0008 -> 0007 -> 0006`):
   - **Pre-DDL Release Provenance Gate & Mandatory Quiesce**: build/verify release-derived app image from `<target_sha>` with OCI label `org.opencontainers.image.revision=<target_sha>`, record immutable `TARGET_IMAGE_ID`, verify existence + OCI revision BEFORE any rollback SQL; pin override via `build: !reset null`, `image: $TARGET_IMAGE_ID`, `pull_policy: never`, `--no-build`. Stop `caddy api scheduler`, classify stage + P6b, take pre-rollback `pg_dump` + stage-aware verification.
   - **Pre-`0009 -> 0008` Executable Drain + Residual/Dead-Letter + Active-Credential Disposition**: clarify `APPLE_AUTH_ENABLED=false` disables worker & `auth_repo.py:2377-2383` skips `dead_letter`; bounded drain with complete allowlisted env (`SCHEDULER_MODE=reclaim_only`, `APPLE_AUTH_ENABLED=true`, complete `APPLE_ALLOWED_AUDIENCES`, `APPLE_TEAM_ID`, `APPLE_KEY_ID`, `APPLE_PRIVATE_KEY_PEM`, `APPLE_TOKEN_ENCRYPTION_KEYS`, `APPLE_TOKEN_ENCRYPTION_ACTIVE_KEY_ID`, `DATABASE_URL`) -> re-stop `scheduler` & verify 0 locks -> offline `chmod 600` export/discard for residual `pending_retry` + `dead_letter` (noting BOTH `kline.rollback_confirm=ALLOW_DROP_POPULATED_APPLE_AUTH` AND `kline.rollback_discard_unresolved_revocations=CONFIRM_DISCARD_UNRESOLVED_APPLE_REVOCATIONS` `PGOPTIONS` GUCs remain required if any unresolved row exists) -> mandatory separate active-credential disposition (`public.user_identities.revocation_credentials <> '{}'::jsonb`) on BOTH branches.
   - Exact PostgreSQL `PGOPTIONS` GUC invocations (NEVER `psql -v`!), stage-matched rollback P6b, container `.Image` == `$TARGET_IMAGE_ID` check, stage-specific smoke (`GET /sync/state` `404` below `0011`; `/sync/settled/pull` `404` below `0010`; `/auth/me` `404` below `0008`; **`AT_0007` (`9c6069c9`): mandatory pre-open `AUTH_JWT_SECRET` rotation proof (`sha256(new) != sha256(old)`, `len >= 32`, OR explicit patched `P0-2` rejection build) AND verified `401 Unauthorized` rejection of a pre-rollback `usr_<32hex>` JWT on `GET /training-sets/meta` under `AUTH_MODE=strict` per `0008_auth_core/README.md` §3**; `0006`: Cloud ingress-closed terminal state).
5. Add `§9` Apple key rotation (`old_kid` + `new_kid` -> active `new_kid` -> retire `old_kid` ONLY after 0 SQL refs in both tables, retaining offline `chmod 600` backup key) and QMT Pilot Gate-1 `--reset` requirement.

---

## Task 3: 板块 C — `docs/runbooks/2026-08-24-qmt-nas-deployment.md` & Closure of `SD-R8-OPEN-Major-M1`

**Files:**
- Modify: `docs/runbooks/2026-08-24-qmt-nas-deployment.md`

**Requirements & Invariants:**
1. Strictly preserve ALL existing `test_deployment_source_texts.py` and `pilot_pg_integration.py` invariants (`"既可从 Mac scp"`, `"HOME"`, `DOCKER_CONTEXT=`, `DOCKER_CONFIG=`, bare `docker compose config`, `psql "$DATABASE_URL"`, `assert` in inline `python3`, `env -i PATH="$PATH" DOCKER_HOST="unix:///var/run/docker.sock"`, `--project-name kline-trainer --project-directory "$DIR" -f "$DIR/docker-compose.yml" --env-file "$DIR/.env"`, `P5-pre`/`P5`/`P6-RESET`/`P8`/`P12`/`P14`/`P15`).
2. **Unified NAS Release Provenance, No-Compose-Scheduler Reality, Mandatory `0008->0007` JWT Safeguard & Complete `0009` Disposition**:
   - `backend/docker-compose.yml` defines ONLY `db` and `api` (detect & stop Compose `api` plus any separately deployed NAS scheduler container/host process via `docker ps` + `pgrep -f app.scheduler_main` + PG `pg_locks` `1110727917 == 0`).
   - Apply the immutable release-pin override (`build: !reset null`, `image: $TARGET_IMAGE_ID`, `pull_policy: never`, `--no-build`, pre-DDL & pre-open OCI `org.opencontainers.image.revision == <target_sha>`, verify running `api` container `.Image == $TARGET_IMAGE_ID`) on **BOTH `non-3-row` AND `live-3-row`** NAS paths before `expose.sh open`.
   - Enforce **`AUTH_JWT_SECRET` rotation proof (`sha256(new) != sha256(old)`, `len >= 32`) + `401 Unauthorized` pre-rollback `usr_<32hex>` token check** on rollback to `AT_0007` (`9c6069c9`, strict/protected `GET /training-sets/meta`) before opening ingress.
   - For NAS `0009 -> 0008` rollback: bounded standalone `docker run --rm` (`>= 0009` image on `kline-trainer_default`) with temporary `chmod 600` allowlisted `--env-file` (`DATABASE_URL`, `STORAGE_BACKEND=local`, `SCHEDULER_MODE=reclaim_only`, `APPLE_AUTH_ENABLED=true`, full `APPLE_*`) -> remove temp env file, verify worker stopped & lock `1110727917` released -> enforce BOTH residual outbox (`pending_retry` + `dead_letter`) AND active-credential (`user_identities.revocation_credentials`) dispositions BEFORE dual-GUC `PGOPTIONS` `0009/rollback.sql`.
3. Update P4, P5-pre, P6, and P6b to `0011` (`17` app tables + `5` sequences total〔含 `0009..0011` 新增 `3` 个序列〕, `CONTRACT_VERSION = "1.24"`, HEAD P6b `332/332 PASS` = `165 列 + 119 约束 + 48 索引`, `p6b` md5 `2f18793daf9c9573cb5e78541c5ad43c`, `schema.sql` md5 `cf73b3d7b73bb693eff7a17f6a96adc2`).
4. **Unified Stage-Aware Backup Verifier** (keeping `verify-backup.sh` historical `P6-RESET` only): under quiesced writers, transactional restore into `restore_check`, `STAGE`-matched P6b on both, exact sorted `pg_tables` inventory + per-table row count & content md5, exact sorted `pg_sequences` inventory + full definitions incl. `cache_size`, direct `SELECT last_value, is_called FROM public.<seq>`, and `pg_depend` (`deptype='a'`) `OWNED BY` parity, then drop `restore_check`.
5. **Dual-Path Scoping (`live-3-row` vs `non-3-row`, `boot-guard-status`, `GET /sync/state`)**:
   - Scope `0006/triage.sql`, `P8` 3-row snapshot, `P9-P11`, `P12 #2/#4`, `P14 G3`, and `P12`/`P16` reopen-via-`P15` strictly to `live-3-row` (applying durable `OP_ID` / `CUTOVER_ATTEMPTED=1 -> open -> CUTOVER_OPENED=1` around `P12` too).
   - Complete `non-3-row` open & reopen sequence (never calling `P15`): closed (`No serve config`) -> `TARGET_STAGE`-matched P6b + immutable `TARGET_IMAGE_ID` running `.Image`/OCI check + loopback `127.0.0.1:8010` stage-specific smoke (`/health` & `/readyz` `200`, `legacy_compat` download `200` with zero lease mutation, `/auth/me` `401` at `0008+` / `404` at `0007`, `/sync/settled/pull` `401` at `0010+` / `404` at `0007..0009`, `GET /sync/state` `401` at `0011` / `404` at `0010`, plus `AUTH_JWT_SECRET` rotation check if `AT_0007`) -> `expose.sh boot-guard-status` (`BOOT_GUARD_OK`) -> fresh `P11b` `GATE PASS` -> atomically persist `CUTOVER_ATTEMPTED=1` -> `expose.sh open <secs>` -> `EXPOSE_OK` + HTTPS parity -> persist `CUTOVER_OPENED=1`.
6. **Formal Closure of `SD-R8-OPEN-Major-M1` — Explicit Disjoint `RP-1`..`RP-5` Partition, Active `OP_ID` Selection & `live-3-row` `5B-1` vs `P15` Rule**:
   - **Active `OP_ID` Selection & `Pre-Check 0` (`HARD STOP` on stale/ambiguous metadata)**: single active pointer `$OPS_DIR/checkpoints/current.env` referencing `$OPS_DIR/checkpoints/<OP_ID>.env`; completed checkpoints move to `archived/` and clear `current.env`. Fail closed (`HARD STOP`) if multiple non-archived checkpoints exist, `OP_ID` mismatches, `STARTING_STAGE == TARGET_STAGE`, direction contradicts `OPERATION`, `CUTOVER_OPENED == 1 && CUTOVER_ATTEMPTED == 0`, or post-DDL (`schema_stage != STARTING_STAGE && CUTOVER_ATTEMPTED == 0 && CUTOVER_OPENED == 0`) `BACKUP_OK == false`.
   - **Boolean State Variables**: `API_RUNNING`, `EXTERNAL_WRITERS_ACTIVE` (external scheduler, `pg_locks` `1110727917`, host B2 CLI writer), `WRITERS_ACTIVE = API_RUNNING OR EXTERNAL_WRITERS_ACTIVE`, `INGRESS_ACTIVE` (`tailscale serve status != No serve config` or unreadable -> `true`), `BACKUP_OK` (`BACKUP_VERIFIED_STAGE == STARTING_STAGE` + file exists + `sha256` match), `STAGE_P6B_OK` (`schema_stage`-matched P6b passes).
   - **Exact Disjoint Precedence (`Pre-Check 0 -> RP-5 -> RP-1 -> RP-2 -> RP-4 -> RP-3`)**:
     - **`RP-5`**: `CUTOVER_OPENED == 1 OR CUTOVER_ATTEMPTED == 1 OR (INGRESS_ACTIVE == true AND schema_stage == TARGET_STAGE)`.
       - **Step 5A (Containment & Current-Target Preservation — ZERO DDL)**: `expose.sh close` -> stop `api` & external writers -> verify live `schema_stage == TARGET_STAGE` & `TARGET_STAGE`-matched P6b -> take fresh verified post-exposure backup at live `TARGET_STAGE` (preserving post-open writes).
       - **Step 5B-1 (Write-Preserving Reopen of Current `TARGET_STAGE`)**: keep preserved `TARGET_STAGE` DB intact -> verify running `TARGET_STAGE`-pinned `.Image` + OCI label + stage loopback smoke + `expose.sh boot-guard-status` (`BOOT_GUARD_OK`) + fresh `P11b GATE PASS` -> new `OP_ID` / `CUTOVER_ATTEMPTED=1` -> `expose.sh open` -> `EXPOSE_OK` + HTTPS parity -> `CUTOVER_OPENED=1`. **`live-3-row` conflict rule**: if `live-3-row` requires `P15` destructive lease-row reset, **NEVER run `P15` under write-preserving `RP-5B-1`** — keep ingress CLOSED after Step 5A preserves the backup until operator explicitly authorizes a separate destructive re-test or `Step 5B-2` rollback.
       - **Step 5B-2 (Newly Authorized Further Rollback to `NEW_TARGET_STAGE < current_stage`)**: `S0` 3-step `&&` preflight using Step 5A's verified current-stage backup & current-stage P6b (+ pre-DDL target image provenance & `0009` disposition if crossing `0009`), archive current checkpoint, create new `OP_ID` (`OPERATION=rollback`, `STARTING_STAGE=<current_stage>`, `TARGET_STAGE=<NEW_TARGET_STAGE>`, `CUTOVER_ATTEMPTED=0`, `CUTOVER_OPENED=0`), run pending `rollback.sql`.
     - **`RP-1`**: `NOT RP-5` AND `schema_stage == STARTING_STAGE` AND `STAGE_P6B_OK` AND (`INGRESS_ACTIVE` OR `WRITERS_ACTIVE` OR `NOT BACKUP_OK`). Action: quiesce ingress & writers -> verify `STARTING_STAGE` P6b -> take `pg_dump` + stage-aware content+sequence+`OWNED BY` verification -> record `BACKUP_OK=true` (zero DDL).
     - **`RP-2`**: `NOT RP-5` AND `schema_stage == STARTING_STAGE` AND `STAGE_P6B_OK` AND `NOT INGRESS_ACTIVE` AND `NOT WRITERS_ACTIVE` AND `BACKUP_OK`. Action: run pending `OPERATION` SQL sequentially from `STARTING_STAGE`, OR abort cleanly & restart `STARTING_STAGE`-pinned release.
     - **`RP-4`**: `NOT RP-5` AND `schema_stage == TARGET_STAGE` AND `STAGE_P6B_OK` AND `NOT INGRESS_ACTIVE` AND `NOT EXTERNAL_WRITERS_ACTIVE` AND `BACKUP_OK` *(permits `API_RUNNING` false OR true during pre-marker loopback smoke)*. Action: run pre-open checks (`TARGET_IMAGE_ID`, stage smoke, `BOOT_GUARD_OK`, `P11b GATE PASS` -> `CUTOVER_ATTEMPTED=1` -> `expose.sh open` -> `CUTOVER_OPENED=1`), OR abort pre-cutover (stop `api` -> restore verified `STARTING_STAGE` backup for `rollback`, or rollback/restore for `upgrade`).
     - **`RP-3`**: `NOT RP-5` AND NOT (`RP-1` OR `RP-2` OR `RP-4`) *(intermediate stage, `PARTIAL_OR_DRIFT`, `STAGE_P6B_OK == false`, or `EXTERNAL_WRITERS_ACTIVE` at `TARGET_STAGE`)*. Action: quiesce first; Subcase 3A (clean intermediate + `NOT EXTERNAL_WRITERS_ACTIVE`): continue remaining `OPERATION` SQL, OR abort safely (`upgrade` -> rollback/restore `STARTING_STAGE`; `rollback` -> MUST restore verified `STARTING_STAGE` backup, never replay forward DDL); Subcase 3B (`PARTIAL_OR_DRIFT`, `STAGE_P6B_OK == false`, or unexpected `EXTERNAL_WRITERS_ACTIVE`): `HARD STOP` -> read-only diagnostics + restore verified `STARTING_STAGE` backup.
   - Declare **`SD-R8-OPEN-Major-M1: CLOSED`** and issue `"生产 NAS / Cloud 升级与切流许可"`.

---

## Task 4: 板块 D — Automated Ops Guard Tests

- Update `backend/tests/test_compose_deployment.py` (`SYNC_`, `egress` + `internal` `gateway_mode_ipv4: isolated`, `DEPLOY_CLOUD.md` `332/332`, `§7` before `## 8.`, staged `api -> scheduler -> caddy`).
- Update `backend/tests/test_deployment_source_texts.py` (`332/332` / `165 列 + 119 约束（含主键/外键）+ 48 索引`, `0008..0011` controlled `compose exec`, reverse order `0011..p11c`).
- Create `backend/tests/test_prod_ops_hardening.py` validating rendered Compose, immutable release-pin override, AST completeness vs `config.py`, runtime settings loaders, zero secret leakage, `@sha256:` pinning, dynamic doc-vs-code drift guards (`db:5432` binding, `template0` + `pg_largeobject_metadata` + quarantine swap, `0008->0007` JWT rotation proof, `Pre-Check 0` + `RP-5/RP-1/RP-2/RP-4/RP-3`, `boot-guard-status`, `GET /sync/state`), and `pglast.parse_sql()` probe validation.

---

## Task 5: Behavioral Rehearsals, Full Tests, Quality, L3 Pre-PR Review & PR

1. **Automated Suite & Static Checks**: Full backend `pytest` (`0 failed`, `0 skipped`, incl. real-Docker Caddy test), standalone `compose config --quiet`, `bash -n backend/.env.example`.
2. **Behavioral PG 15.12 & App Rehearsals (Local Docker, Zero Spend, Cleanup After)**:
   - Catalog probe + stage-matched P6b (`506f9c80`..`a8e5f119`), HEAD rejection of intermediate stages, same-object-count drift rejection.
   - **Cloud Path B Step 1/Step 2B & `template0`/Swap**: (a) cold target pass, (b) negative test proving wrong external host with matching `POSTGRES_DB`/`POSTGRES_USER` is rejected before backup/restore, (c) 3 pristine negative tests (`CREATE COLLATION public.rogue_coll`, `CREATE SCHEMA rogue; CREATE TABLE rogue.t`, AND **`lo_create(0)` / `pg_largeobject_metadata`**) all fail closed, (d) injected mid-dump restore error rolling back via `--single-transaction`, AND (e) **mid-swap interruption** after quarantine rename before staging rename -> deterministic recovery without data loss.
   - Stage-aware backup verifier pass (`PRE_0007` & `AT_0011`) + all 4 negative failures (equal-count data corruption, `last_value`/`is_called` regression, `cache_size` change, `OWNED BY NONE`).
   - **Real `scheduler_main` `0009` HTTPS drain + dual-GUC rollback**: mirror `apple_auth_pg_integration.py:278-281,1129` against mock HTTPS `/auth/revoke` + due/deferred/`dead_letter` + active `revocation_credentials` -> prove due row delivered, deferred & `dead_letter` retained, lock `1110727917` released, missing/single-GUC fail closed, dual-GUC rollback completes to `AT_0008` (`116/116`).
   - Populated interrupted rollback abort (`0011` backup restore vs lossy replay); `S0` preflight; `non-3-row` `legacy_compat` smoke; `pilot_pg_integration.py`.
   - **Crash recovery & `RP-1`..`RP-5`**: pre-marker `api` crash -> `RP-4`; upgrade crash after `CUTOVER_ATTEMPTED=1` -> `RP-5`; `AT_0010` rollback-reopen crash with post-open write -> `RP-5` Step 5A + 5B-1 preserves write without replaying `0011/rollback.sql`.
   - **Release provenance, `AT_0007` JWT rotation `401` proof & NAS `BOOT_GUARD_OK`**: missing image fail-closed without rebuilding; immutable `TARGET_IMAGE_ID` + OCI revision label startup for `AT_0011` (`GET /sync/state` `401`) AND **`AT_0007` (`9c6069c9`)** with rotated `AUTH_JWT_SECRET` proving a pre-rollback `usr_<32hex>` JWT returns **`401 Unauthorized` on `GET /training-sets/meta` (`AUTH_MODE=strict`)** while `/auth/me`, `/sync/settled/pull`, and `GET /sync/state` return `404`; plus end-to-end NAS pre-open sequence through `expose.sh boot-guard-status` -> `BOOT_GUARD_OK`.
3. **Behavioral Bridge Upgrade (`db` + `minio`) & Scheduler Gate Rehearsals (Local Docker, Zero Spend, Cleanup After)**:
   - Legacy plain `internal: true` bridge with populated `db` + active `local-s3` `minio` + `--network host` listener -> capture `MINIO_WAS_ACTIVE=1` BEFORE stop -> unknown attachment fail-closed -> remove `db` + `minio` keeping volumes -> recreate `gateway_mode_ipv4: isolated` bridge -> restart `db` + `minio` -> unified Step 2B gate -> prove volume intact, host listener & external routes unreachable from `db`, while `api`/`scheduler` reach `db:5432` + HTTPS endpoint.
   - Stage 2 scheduler gate on healthy scheduler (PASS) AND external lock collision (FAIL -> `caddy` stopped).
4. **Quality, Scope, L3 Pre-PR Review & PR**: incremental `quality-check.sh`, zero forbidden touches (`git diff --name-only origin/main...HEAD`), commit, L3 Pre-PR Review (`codex_sol_high`) until `PASS`, state update, push, `gh pr create`, green CI checks, and **非程序员可执行中文验收清单**.
