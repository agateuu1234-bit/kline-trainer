# WP-B5 Durable State (`wp-b5-prod-egress-ops-hardening`)

## 1. Metadata & Provenance
- **Task ID**: `wp-b5-prod-egress-ops-hardening`
- **Package**: `WP-B5` (Production Container Egress Isolation, Cloud/NAS Upgrade & Rollback Runbooks to `0011` / `1.24`, Formal Closure of `SD-R8-OPEN-Major-M1`, Automated Ops Guard Hardening)
- **Branch**: `feat/wp-b5-prod-egress-ops-hardening`
- **Base Commit (`origin/main`)**: `a8e5f119` (Merge PR #295 `WP-B4`: `CONTRACT_VERSION = "1.24"`, OpenAPI `1.9`, migrations `0008..0011`, 17 app tables + 5 sequences, P6b `332/332 PASS`, `schema.sql` md5 `cf73b3d7b73bb693eff7a17f6a96adc2`, `p6b` md5 `2f18793daf9c9573cb5e78541c5ad43c`)
- **Workflow Level**: `W2 — Standard` (`workflow-routing` V1.1.1)
- **Review Tier**: `L3 — Flagship` (`review-routing` V1.8.2; `3 soft / 6 hard` rounds per gate)
- **Current Stage**: `pr_opened`
- **User Authorization (`2026-12-16`)**: Plan Review stopped at `8/8 BLOCKED` (`review-routing` V1.8.2 §4 max limit); user explicitly approved Option A ("同意"): incorporate all 4 Round 8 items directly into implementation (Tasks 1–4), verify behaviorally on local Docker/PG 15.12 (Task 5), and verify closure via independent **L3 Pre-PR Review** (`3 soft / 6 hard` fresh budget) prior to PR push.
- **Authoritative Plan**: `docs/superpowers/plans/2026-12-16-wp-b5-prod-egress-ops-hardening.md`

## 2. Requirements & Strict Scope Boundaries
- **In Scope**:
  1. 板块 A: `backend/docker-compose.prod.yml` (`db` strictly `internal: true` + `POSTGRES_*` only; `api` + `scheduler` on `internal` + `egress` with zero host ports; `caddy` on `public` + `internal` with 80/443; all `@sha256:` pinned; fail-closed guardrails + `0008..0011` env wiring) & `backend/.env.example` audit/comment clarifications.
  2. 板块 B: `backend/DEPLOY_CLOUD.md` updated to `0011` / `1.24` / OpenAPI `1.9` / `332/332` P6b (Fresh Path A, Existing Upgrade Path B, `0011 -> 0007` rollback matrix & tokens, key rotation, Pilot Gate-1 `--reset`).
  3. 板块 C: `docs/runbooks/2026-08-24-qmt-nas-deployment.md` updated to `0011` / `1.24` / `332/332` P6b (`p6b` md5 `2f18793daf9c9573cb5e78541c5ad43c`), `0007..0011` sequential upgrade (`live-3-row` + `non-3-row`), `legacy_compat` verification, S0 3-step `&&` rollback preflight, and **formal closure of `SD-R8-OPEN-Major-M1`** with 5 objective Phase-Split Recovery Checkpoints (`RP-1`..`RP-5`).
  4. 板块 D: `backend/tests/test_compose_deployment.py`, `backend/tests/test_deployment_source_texts.py`, `backend/tests/test_prod_ops_hardening.py`.
- **Explicit Non-Goals**:
  - ZERO edits to `ios/**`, `backend/sql/schema.sql`, `backend/sql/migrations/**`, `backend/openapi.yaml`, `docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql`, or `backend/app/*.py`.
  - ZERO cloud spend, ZERO live cloud rollout (`WP-L1`), ZERO destructive operations on fnOS NAS.

## 3. Stage Checklist
- [x] Branch `feat/wp-b5-prod-egress-ops-hardening` created off `origin/main` (`a8e5f119`)
- [x] Formal Implementation Plan & Durable State created
- [ ] L3 Independent Plan Review PASS (8/8 BLOCKED; user explicitly authorized Option A to proceed directly to implementation + behavioral verification + independent L3 Pre-PR Review)
- [x] 板块 A (`docker-compose.prod.yml` & `.env.example`) completed
- [x] 板块 B (`DEPLOY_CLOUD.md`) completed
- [x] 板块 C (`2026-08-24-qmt-nas-deployment.md` & `SD-R8-OPEN-Major-M1` closure) completed
- [x] 板块 D (ops guard tests) completed
- [x] Full local verification & incremental quality checks green (`pytest`: 1542 passed, 29 macOS Linux-flock skips, 0 failed; `pilot_pg_integration.py`: 9 passed; Batch 1 PG 15.12 & Batch 2 Docker/bridge/provenance & R1/R2 behavioral rehearsals: ALL PASS; `quality-check.sh --incremental --shell`: 0 blocking/advisory; `bash -n backend/.env.example`: exit 0)
- [x] L3 Independent Pre-PR Review PASS (`Round 3` at `5887b8fc`), PR opened & CI verified

## 4. Independent Review Records (L3 — Flagship)
- **Preflight (`2026-12-16`)**:
  - `agy` `1.5.31` verified (`ro-reviewer`), `agy usage` observed `Claude and GPT models Weekly Limit Remaining 0%` -> `agy_opus_55_high` (`antigravity_ultra`) unavailable due to 0% quota remaining.
  - `omp` `19.1.1` verified (`BypassSandbox: true` required for `~/.omp/natives` read); `kimi-code/k3.1-pro` (`low,high,max`) and `openai-codex/gpt-6.2-sol` (`low..max`) confirmed in `omp models`.

### 4.1 Plan Review
- Budget: `3 soft / 6 hard` (extended `+2` rounds -> `8` total per explicit user authorization on `2026-12-16` after Round 6)
- Budget extensions: User explicitly authorized Option A (`+2` rounds, Rounds 7–8 / 8 total) on `2026-12-16` to resolve Round 6's 5 remaining Major findings via native `template0` pristine check, unified NAS/Cloud disposition & provenance, `RP-5` containment-vs-rollback separation, and bridge replacement ordering.
- Failed invocations: 1 (`kimi_k31_pro_max` via `omp` / `kimi-code/k3.1-pro` `max` timed out at `--max-time 15m`, `EXIT=1`, after 119 read/grep/glob tool calls with no verdict; not counted as substantive round; `kimi_code` pool consumed once for Round 1 selection).
- Round 1 (Draft v1):
  - Reviewer: `codex_sol_high` (`omp` CLI, `openai-codex/gpt-6.2-sol`, `effort=high`, `read,grep,glob`, exit 0, 2m8s)
  - Outcome: `CHANGES_REQUIRED` — 7 Major findings:
    1. Cloud Path B must classify baseline first and run pending-only migrations + scope `DISTINCT user_id` check to newly applied `0007` (while preserving NAS-to-Cloud transfer).
    2. Cloud Path A/B must gate `caddy` startup on `scheduler` readiness (lock acquisition + worker startup + HTTPS egress), not just `api /readyz`.
    3. Cloud §8 rollback must pair each target schema baseline with compatible app release/image, independent-session schema check, and pre-`0009` drain/export before drop.
    4. §9 Apple key rotation must define concrete retirement criteria checking 0 references in `user_identities.revocation_credentials` & `apple_revocation_outbox` (plus backup key retention).
    5. NAS runbook must scope `triage.sql` / `P8` 3-row / `P9-P11` / `P12` / `P15` to `live-3-row` and define a separate `non-3-row` full-market gate + `legacy_compat` smoke.
    6. Plan must spell out exact `RP-1`..`RP-5` boundaries/predicates/actions, restrict HEAD P6b to `AT_0011`, and verify probes/recovery behaviorally on disposable PG (recording `SD-R8-OPEN-Major-M1` provenance honestly).
    7. Add zero-spend Docker runtime verification of container network isolation (`internal: true` vs `egress`) and standalone `--env-file` compose check.
  - All 7 remediated in Plan Draft v2.
- Round 2 (Draft v2):
  - Reviewer: `codex_sol_high` (`omp` CLI, `openai-codex/gpt-6.2-sol`, `effort=high`, `read,grep,glob`, exit 0, 2m21s, 54 tool calls)
  - Outcome: `CHANGES_REQUIRED` — 8 Major findings (Apple key-retirement criterion & pending-only rule closed):
    1. Cloud Path B NAS-to-Cloud transfer must verify target `pgdata_prod` identity & emptiness before restore, quiesce all NAS source writers (incl. host B2 CLI writer), and retain NAS `.zip` upload to S3 before §3.2 audit.
    2. Stage 2 `scheduler` gate before `caddy` must verify `RestartCount == 0` across stability interval, `pg_locks`/`pg_stat_activity` ownership by the new scheduler container (`client_addr` + `backend_start >= StartedAt`), clean logs, and HTTPS reachability to `appleid.apple.com`, plus a lock-collision negative rehearsal.
    3. `0009` rollback must require active `user_identities.revocation_credentials` export/revocation or explicit abandonment authorization on BOTH outbox-drain and outbox-discard branches (not only `apple_revocation_outbox`), and require re-stopping `scheduler` before `0009/rollback.sql`.
    4. Every rollback target (`0010` `025e4fc8`, `0009` `649d7efc`, `0008` `a145a51e`, `0007` `9c6069c9`, and `0006` `506f9c80`) must be release-pinned with its target P6b SQL snapshot (`git show <sha>:...`), explicitly marking `0006` as Cloud ingress-closed archival/recovery terminal state (`local` mode only on `506f9c80` NAS).
    5. Resume/restart gates must use stage-matched P6b SQL snapshots (`git show <sha>:...p6b-schema-shape-check.sql`) rather than object counts alone, plus a same-object-count drift negative rehearsal on disposable PG.
    6. Make `RP-1`..`RP-5` mutually disjoint via explicit operator checkpoint record (`OPERATION`, `STARTING_STAGE`, `TARGET_STAGE`, `BACKUP_VERIFIED_STAGE`, `CUTOVER_OPENED`), replace 4-table `verify-backup.sh` with stage-aware backup restore verification for `AT_0007+`, and rehearse interrupted rollback below HEAD on PG.
    7. Scope `P12 #2/#4`, `P14 G3`, and `P12/P16` reopen-via-`P15` to `live-3-row`; define complete `non-3-row` full-market open AND reopen sequence without `P15`.
    8. Enforce host isolation on `internal: true` (`com.docker.network.bridge.gateway_mode_ipv4: isolated` verified on Docker 29.6.1 + firewall note for < 28.0) and verify against a known-live host/bridge IP with positive control.
  - All 8 remediated in Plan Draft v3.
- Round 3 (Draft v3):
  - Reviewer: `codex_sol_high` (`omp` CLI, `openai-codex/gpt-6.2-sol`, `effort=high`, `read,grep,glob`, exit 0, 2m56s, 68 tool calls)
  - Outcome: `CHANGES_REQUIRED` — 8 Major findings (soft budget 3/3 reached; handing back to planning model before hard rounds 4–6):
    1. PG15 `client_addr::text` includes `/32`, whereas Docker inspected IPv4 is bare -> must use `host(client_addr)` or `inet` comparison, match target DB + bigint key + container ID/StartedAt, and rehearse BOTH healthy scheduler startup AND lock collision.
    2. Cloud Path B must bind Compose project, `db` container, `pgdata_prod` volume, and both rendered DSNs (`DATABASE_URL` in `api` & `scheduler`) to the exact same database BEFORE starting/restoring, prove target ingress & writers stopped, and restore transactionally (`--single-transaction` + explicit ownership policy).
    3. `0009` outbox drain doesn't run when `APPLE_AUTH_ENABLED=false` and `auth_repo.py:2377-2383` never claims `dead_letter`; must specify enabled drain worker release/keys, bounded drain, residual-row disposition + `CONFIRM_DISCARD_UNRESOLVED_APPLE_REVOCATIONS` + active-credential disposition, and re-stopping worker before DDL.
    4. Historical Cloud compose files lacked `egress` network, and NAS `backend/docker-compose.yml` only defines `db` + `api` (no Compose `scheduler`) — pin app image independently of hardened Cloud topology, detect/stop any separately deployed NAS scheduler, fix NAS P12 scheduler conflict, distinguish normal NAS reopen (`AT_0011`) vs rollback reopen (`TARGET_STAGE`), and rehearse release startup.
    5. `non-3-row` path had P11b after open whereas `expose.sh` enforces P11b + boot-guard + watchdog BEFORE `open` -> enforce closure, loopback smoke, boot-guard, and fresh P11b `GATE PASS` strictly BEFORE `open`, then `EXPOSE_OK` + HTTPS parity after `open` (closing on failure).
    6. `RP-1`..`RP-5` still overlapped (`STARTING_STAGE == TARGET_STAGE`, stale backup markers, crash between `open` and checkpoint update); S0 must verify current stage pre-rollback & target post-DDL; aborting partial rollback must restore original verified backup (not replay empty `0011` over dropped sync tables).
    7. Stage-aware backup gate must check deterministic per-table content parity AND sequence definition/last_value parity (not just row counts & P6b), incl. explicit `PRE_0007` full-market verification + equal-count data corruption & sequence regression rehearsals.
    8. Host-isolation rehearsal must prove reachability of DB bridge gateway on a plain `internal: true` bridge first, then prove `gateway_mode_ipv4: isolated` removes host-side bridge address & blocks that path; make supported Engine or verified host firewall a hard prerequisite.
  - All 8 remediated in Plan Draft v4.
- Round 4 (Draft v4, hard round 4/6):
  - Reviewer: `codex_sol_high` (`omp` CLI, `openai-codex/gpt-6.2-sol`, `effort=high`, `read,grep,glob`, exit 0, 2m28s, 58 tool calls)
  - Outcome: `CHANGES_REQUIRED` — 6 Major findings (Round 3 #1 scheduler gate & #5 NAS pre-open ordering closed at plan level):
    1. Cloud Path B preflight split: validate Compose config without echoing live secrets & stop ingress/writers -> start/identify `db` -> verify DB binding & lock state -> verify empty restore target -> restore transactionally (`--single-transaction --no-owner --no-privileges`). Rehearse cold target + injected restore failure.
    2. `0009` rollback SQL GUCs & complete drain env: `0009/rollback.sql` reads `kline.rollback_confirm` & `kline.rollback_discard_unresolved_revocations` (not `psql -v`), drain requires `APPLE_ALLOWED_AUDIENCES`, `APPLE_TOKEN_ENCRYPTION_ACTIVE_KEY_ID`, and `SCHEDULER_MODE=reclaim_only`. Rehearse populated `0009` rollback with due, deferred, and `dead_letter` rows.
    3. Rollback release pin override (`build: !reset {}` + `pull_policy: never`, verify running image ID) & stage-specific smoke (`/sync/settled/pull` is `0010+` only). Rehearse missing-image failure + pre-sync NAS target.
    4. Cutover-attempt marker persisted BEFORE `expose.sh open`, treating interrupted attempts as `RP-5` (potentially live); rehearse `open -> write -> crash -> watchdog close -> recovery`.
    5. Sequence parity completeness: exact sequence name inventory + `pg_sequences.cache_size` + direct `SELECT last_value, is_called FROM <seq>` under quiescence + negative rehearsal changing only a sequence definition.
    6. Host-isolation fallback (require Engine >= 28 OR explicit firewall-backed compose override stripping `gateway_mode_ipv4`) & existing-stack bridge replacement verification before reopening ingress.
- Round 5 (Draft v5, hard round 5/6):
  - Reviewer: `codex_sol_high` (`omp` CLI, `openai-codex/gpt-6.2-sol`, `effort=high`, `read,grep,glob`, exit 0, 2m27s, 56 tool calls)
  - Outcome: `CHANGES_REQUIRED` — 6 Major findings (handing back to planning model before final Round 6 hard budget):
    1. Cloud Path B target emptiness must reject any user schema (`pg_namespace` other than `pg_catalog`/`information_schema`/`public`) & any non-extension object across all non-system schemas, and source stage/P6b must be classified BEFORE taking backup (+ non-`public` object rejection rehearsal).
    2. NAS `0009` drain standalone `docker run` must supply `DATABASE_URL` (`scheduler_main.py:207-210`) via protected allowlisted env, and Task 5 must run the actual outbox worker against due/deferred/`dead_letter` rows before lock release & rollback.
    3. Release pin provenance must verify release-derived image ID & existence BEFORE destructive DDL (OCI revision label / digest pinned at build, not mutable tag), smoke route is `GET /sync/state` (`sync_state_routes.py:142`), expose subcommand is `boot-guard-status` (`expose.sh:735`), and rehearse `0011` pre-open gate + historical image.
    4. `RP-4` vs `api` running before `CUTOVER_ATTEMPTED=1` crash gap: permit quiesced-or-loopback-`api` pre-marker recovery in `RP-4` (with `INGRESS_ACTIVE=false`, `CUTOVER_ATTEMPTED=0`, `CUTOVER_OPENED=0`), require `CUTOVER_ATTEMPTED=1` before `expose.sh open` on `live-3-row` P12 too, and rehearse crashes on BOTH sides of `CUTOVER_ATTEMPTED=1`.
    5. Sequence parity must also check `pg_depend` (`deptype='a'`) `OWNED BY` sequence-to-column ownership (`0009/rollback.sql:78` depends on it), with an ownership-only negative rehearsal (`ALTER SEQUENCE ... OWNED BY NONE`).
    6. Existing-stack bridge replacement must enumerate ALL containers on `kline-trainer-prod_internal` (incl. `minio` under `local-s3`), stop/remove known project containers preserving volumes, fail closed on unknown attachments, and prove live-listener isolation on the firewall-backed path too.
- Round 6 (Draft v6, hard round 6/6):
  - Reviewer: `codex_sol_high` (`omp` CLI, `openai-codex/gpt-6.2-sol`, `effort=high`, `read,grep,glob`, exit 0, 2m53s, 57 tool calls)
  - Outcome: `CHANGES_REQUIRED` — 5 Major findings (6/6 hard budget reached -> escalating to user per `review-routing` V1.8.2; `0009` sequence `OWNED BY` parity closed):
    1. Cloud restore emptiness: user-defined collation in `public` (`pg_collation`) passes checked object kinds -> compare complete pristine `template0` baseline or restore into freshly created `template0` DB + rehearse extra object inside `public`.
    2. NAS Apple drain disposition & HTTPS rehearsal: require residual-outbox AND active `user_identities.revocation_credentials` disposition on NAS too before DDL; rehearsal must set matching `APPLE_ALLOWED_ORIGIN`, matching JWKS/token/revoke URLs, and trusted test CA per `config.py:230-243,573-589` & `apple_auth_pg_integration.py:278-281,1129`.
    3. NAS release provenance: apply immutable `build: !reset null` + `image: $TARGET_IMAGE_ID` + `pull_policy: never` override and verify running container `.Image` + `org.opencontainers.image.revision` on BOTH NAS paths (`non-3-row` and `live-3-row`) before `open`; rehearse NAS command sequence through `BOOT_GUARD_OK`.
    4. `RP-5` conflation (`upgrade` cutover vs `rollback` reopen): separate "close ingress & recover current target" from "start newly authorized rollback" so rollback-reopen crash preserves post-open writes at `TARGET_STAGE` without replaying `0011/rollback.sql`.
    5. Cloud bridge replacement ordering: capture `local-s3` `minio` prior active state BEFORE stopping containers, and run one mandatory post-start `db` identity/volume/DB-user/lock/session gate on BOTH replacement and non-replacement branches.
- Round 7 (Draft v7, extended hard round 7/8):
  - Reviewer: `codex_sol_high` (`omp` CLI, `openai-codex/gpt-6.2-sol`, `effort=high`, `read,grep,glob`, exit 0, 1m47s, 42 tool calls)
  - Outcome: `CHANGES_REQUIRED` — 4 Major findings (NAS `0009` disposition/HTTPS rehearsal, both-path provenance/boot-guard, MinIO ordering & Step 2B placement closed; handing back before final Round 8/8):
    1. Cloud Path B DB swap & large objects: `DROP DATABASE` cannot run inside a PG15 transaction and leaves target missing on mid-swap crash; `pg_dump --schema-only` omits `pg_largeobject`. Check `pg_largeobject_metadata` == 0 explicitly, quarantine old DB via `RENAME TO` before renaming staging DB into place + recovery rule if interrupted at swap, and rehearse mid-swap interruption.
    2. NAS recovery full explicit `RP-1`..`RP-4` predicates/actions + `live-3-row` `RP-5B-1` vs `P15` conflict: Draft v7 compressed `RP-1`..`RP-4` predicates; restore full boolean-partitioned predicates/actions + active `OP_ID` selection + fail-closed stale/ambiguous handling; on `live-3-row` where `P15` would reset rows, keep ingress closed (`Step 5B-2` / explicit manual re-test) rather than resetting data under write-preserving `5B-1`.
    3. `0008 -> 0007` mandatory JWT safeguard: explicitly verify `AUTH_JWT_SECRET` rotated (new secret != pre-rollback secret, >= 32 bytes) when using historical `0007` (`9c6069c9`) image pin, AND rehearse that a pre-rollback managed-user JWT is rejected (`401`) on an existing protected `0007` route (e.g. `GET /training-sets/meta` under `AUTH_MODE=strict`).
    4. Cloud Step 2B DSN host/port binding: verify BOTH `api` and `scheduler` rendered `DATABASE_URL`s target exact host `db` and port `5432` (not an external host with matching DB/user names) and rehearse wrong-host rejection before backup/restore.
- Round 8 (Draft v8, final extended hard round 8/8 — BLOCKED):
  - Reviewer: `codex_sol_high` (`omp` CLI, `openai-codex/gpt-6.2-sol`, `effort=high`, `read,grep,glob`, exit 0, 2m24s, 52 tool calls)
  - Outcome: `CHANGES_REQUIRED` — 4 Major findings (8/8 maximum Plan Review budget exhausted per `review-routing` V1.8.2 §4 -> stopped as `BLOCKED`, never bypassing gates; Step 1/Step 2B `db:5432` binding closed):
    1. `0008 -> 0007` JWT rehearsal route & NAS `legacy_compat` mismatch: at `9c6069c9`, strict `GET /training-sets/meta` returns `405` before bearer check; must use protected `POST /training-sets/meta` without `count` (`401` on pre-rollback token, `422` on new-key token without reserving lease) and note NAS Compose pins `legacy_compat`.
    2. `RP-5B-1` `OP_ID` self-contradiction: creating a new `OP_ID` for same-stage reopen violates `Pre-Check 0` (rejects equal stage & multiple active records); must keep active `OP_ID` on reopen and rehearse second interruption after `CUTOVER_ATTEMPTED=1`.
    3. Cloud Path B database-level settings/ACLs & single-tx swap: `pg_dump --schema-only` omits `pg_db_role_setting`/DB ACLs; compare/preserve DB-level metadata before cleanup, confirm PG15 single-transaction `ALTER DATABASE RENAME`, and define restart after commit before cleanup.
    4. Path B Apple key preservation on populated `0009+` sources (`apple_auth.py:205-216`, `apple_outbox.py:59-74`): require preserving original `APPLE_TOKEN_ENCRYPTION_KEYS` material for every `<kid>` referenced in `user_identities.revocation_credentials` & `apple_revocation_outbox` before starting destination worker, and rehearse with populated `0009+` source.

### 4.2 Pre-PR Review
- **Reviewer (`2026-12-16`)**: `codex_sol_high` (`omp` CLI `openai-codex/gpt-6.2-sol`, `--thinking high`, `--no-tools --tools read,grep,glob`, `BypassSandbox: true`; `agy_opus_55_high` unavailable with `Claude and GPT models Weekly Limit Remaining 0%` until `2026-12-16T13:22:40Z`).
- **Budget**: `3 soft / 6 hard` fresh Pre-PR budget.
- **Round 1 (`01fa9fd6`)**:
  - Invocation audit: exit `0`, duration `3m4s`, `stderr` empty, `model=openai-codex/gpt-6.2-sol`, `thinking=present`, `74` read-only tool calls (`glob`, `grep`, `read`), no automatic substitution or terminal error; raw JSONL/stderr deleted after recording.
  - Verdict: `CHANGES_REQUIRED` — 6 Major + 2 Minor findings:
    1. `[Major]` NAS `RP-5B-1` reset cutover flags & overwrote backup fields without monotonic exposure sentinel -> fixed via monotonic `EVER_EXPOSED=0|1` & separate `POST_OPEN_BACKUP_*` fields.
    2. `[Major]` `DEPLOY_CLOUD.md §8.4` Stage 2/3 omitted `-f rollback-pin.override.yml` (`caddy` depends_on `api` could reconcile HEAD build) -> fixed via consistent `-f rollback-pin.override.yml --no-build` on Stage 1/2 + `up -d --no-deps --no-build caddy` + post-caddy image ID check on both `api` & `scheduler`.
    3. `[Major]` `DEPLOY_CLOUD.md` Path B Step 3 needed explicit NAS->Cloud `pg_db_role_setting` role mapping, metadata parity on staging + swapped DB before drop, and `DROP DATABASE IF EXISTS` resumable cleanup -> fixed.
    4. `[Major]` NAS `0009` drain cited nonexistent `app.scheduler_main --once` and lacked explicit active-credential disposition -> fixed to named bounded container `nas-apple-drain` (`timeout` + `docker stop`) + verified revocation / written abandonment gate.
    5. `[Major]` NAS `non-3-row` smoke failed to specify zero-lease-mutation `POST /training-sets/meta` `{}` (`422`) + anonymous `GET /training-set/<known_id>/download` (`200`) -> fixed.
    6. `[Major]` Full DB dumps needed `umask 077` `0700` dir & `chmod 600` check -> fixed across Cloud & NAS manuals.
    7. `[Minor]` Clarified exact `P6b GATE PASS` sentinel (`165+119+48`) & replaced fictitious `qmt_pilot_db.py gate-1 --reset` with real `qmt_pilot_db.py reset` + `check`.
    8. `[Minor]` Removed tautological/duplicate assertions in `test_prod_ops_hardening.py` & `test_compose_deployment.py` and added `EVER_EXPOSED=1` state-machine + `qmt_pilot_db` CLI checks.
- **Round 2 (`0e7fb56e`)**:
  - Preflight re-evaluation (`2026-12-16`): `agy_opus_55_high` (`antigravity_ultra`) remained unavailable (`0%` weekly quota until `2026-12-16 21:22 CST`); `codex_sol_high` (`openai-codex/gpt-6.2-sol`) was no longer present in local `omp models` (only `gpt-6.2-sol-wm` with `thinking: -` and `gpt-6.1-sol`) -> skipped without silent substitution/downgrade; verified & selected `kimi_k31_pro_max` (`kimi-code/k3.1-pro`, `--thinking max`, `kimi_code` pool, `moonshot` family).
  - Invocation audit: exit `0`, duration `7m3s`, `stderr` empty, `provider=kimi-code`, `model=k3.1-pro`, `9` thinking blocks, `68` read-only tool calls (`46` `read`, `22` `grep`), zero errors or substitutions; raw JSONL/stderr deleted after recording.
  - Verdict: `CHANGES_REQUIRED` — **2 Major findings**:
    1. `[Major]` `docs/runbooks/2026-08-24-qmt-nas-deployment.md:816` (`RP-5B-2`): omitted `BACKUP_SHA256=$POST_OPEN_BACKUP_SHA256` when creating the new rollback `OP_ID`, leaving `BACKUP_OK=false` and tripping `Pre-Check 0` #4 on recovery (`test_prod_ops_hardening.py` only tested `RP-5B-1`).
    2. `[Major]` `docs/runbooks/2026-08-24-qmt-nas-deployment.md:740` (`0009 -> 0008` drain): lacked an exact `docker run --env-file ... --network kline-trainer_default` command for `nas-apple-drain` and positive live-lock (`1110727917 == 1`) / outbox-progress evidence before accepting stop + `1110727917 == 0`.
- **Round 3 (`5887b8fc`)**:
  - Preflight re-evaluation (`2026-12-16`): `agy_opus_55_high` (`antigravity_ultra`) remained unavailable (`0%` weekly quota until `2026-12-16 21:22 CST`); `codex_sol_high` unavailable in `omp models` -> verified & selected `kimi_k31_pro_max` (`kimi-code/k3.1-pro`, `--thinking max`, `kimi_code` pool, `moonshot` family).
  - Invocation audit: exit `0`, duration `2m50s`, `stderr` empty, `provider=kimi-code`, `model=k3.1-pro`, `5` thinking blocks, `34` read-only tool calls (`23` `read`, `11` `grep`), zero errors or substitutions; raw JSONL/stderr and scratch captures deleted after recording.
  - Verdict: **`PASS`** (`3/3` soft budget) — both Round 2 Major findings (`RP-5B-2` `BACKUP_SHA256=$POST_OPEN_BACKUP_SHA256` & `nas-apple-drain` on `kline-trainer_default` with positive lock `1110727917 == 1` + `next_retry_at <= NOW()` polling) confirmed resolved and aligned with `scheduler_main.py` & `schema.sql`, zero regressions.
