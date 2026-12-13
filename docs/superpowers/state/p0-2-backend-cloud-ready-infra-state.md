# Durable Project State: P0-2 Backend Cloud-Ready Infrastructure

> Note: This state document tracks the P0-2 Work Package (`WP-P0-2`) in the isolated worktree `p0-2-backend-cloud-ready-infra`. It contains zero secrets, zero credentials, and zero private host/inventory details.
> `.agc/` is not listed in `.gitignore`; `.agc/tasks/p0-2-backend-cloud-ready-infra.json` is kept local/untracked and MUST NOT be committed to Git.

---

## 1. Work Package Metadata

- **Work Package ID**: `WP-P0-2`
- **Title**: P0-2 后端云就绪代码基建（多租户题库隔离 + 可插拔存储抽象 + 公网接口收口 + 生产容器编排）
- **Branch**: `feat/p0-2-backend-cloud-ready-infra`
- **Base Revision**: `origin/main` @ `506f9c808968ea72548bd12a0af1e432b9475438` (Merge PR #281)
- **Isolated Worktree Path**: `/Users/maziming/orca/workspaces/Prj_Kline trainer/p0-2-backend-cloud-ready-infra`
- **Preserved Peer Worktree (Untouched)**: `/Users/maziming/orca/workspaces/Prj_Kline trainer/轨道B` on branch `fix/device-ux-appearance-bounce-continuity` (`b484a22e`, clean)
- **Workflow Level**: **W3 — Full** (`workflow-routing` V1.1.1 — major architectural/cross-system redesign spanning DB schema, auth boundary, pluggable object storage, API hardening, and production orchestration)
- **Review Tier**: **L3 — Flagship** (`review-routing` V1.8.2 — authentication, authorization, multi-tenant data isolation, DB migration `0007`, concurrency invariants, public API hardening)
- **Current Stage**: `PRE_PR_PASS_AWAITING_USER_PUSH` (Tasks 1–8 implemented and verified; L3 Pre-PR Review `PASS` at Round 7 on `f3cce55dad2ef41d58ab65dc6a4ff000a16ee6b0`; stopped before push/PR)
- **Git / PR State**: 20 commits ahead of `origin/main@506f9c808968ea72548bd12a0af1e432b9475438` (`HEAD=f3cce55dad2ef41d58ab65dc6a4ff000a16ee6b0` before final state update); unpushed; no PR opened yet.
- **Resource & Cost Budget**: **Zero new cash spend**; local Docker / local MinIO / local PostgreSQL 15.12 only; no cloud server purchase, no real domain setup, no paid API usage/overages, no production NAS mutation.

---

## 2. Effective Original Requirements, Authorizations & Constraints (Provenance Preserved)

### 2.1 Original Request (2026-12-12, Request 1 — Core P0-2 Goals & Boundaries)
- Create a dedicated branch (`feat/p0-2-backend-cloud-ready-infra`) off latest `origin/main` to implement P0-2: multi-tenant training-set isolation + pluggable storage abstraction + public API hardening + production container orchestration (local Docker / FNOS NAS integration first; do not purchase any cloud server).
- **Zero-conflict boundary**: Strictly forbidden from modifying `ios/**` or `.github/scripts/catalyst-*-baseline.txt` (scope strictly inside `backend/**` and `docs/**`, plus explicitly authorized CI file below).
- **Governance & contract guards**: Follow repo `README.md`, global `GEMINI.md`, `workflow-routing`, `review-routing`, `engineering-quality`, and Superpowers flow (`Design/Spec -> Plan -> TDD -> Verification -> Independent Review -> PR`); never commit directly to `main`; do not break `backend/tests/test_frozen_contract_texts.py`, `test_openapi.py`, `test_env_example_coverage.py`, `test_dockerfile.py`, `test_compose_deployment.py`, or v3 training-set contracts.
- **Core pillars**:
  1. Multi-tenant isolation (`0007_multi_tenant_user_training_sets` migration + `schema.sql` + `lease_logic.py`/`lease_repo.py`/`scheduler_logic.py`, keeping read-only `training_sets`, adding `user_training_sets(user_id, training_set_id, status, leased_at, lease_expires_at, completed_at, ...)` with `UNIQUE(user_id, training_set_id)` and backward-compatible mapping for unauthenticated requests to configurable `anonymous_default` before P0-3 auth).
  2. Pluggable `StorageProvider` (`LocalStorageProvider` dev default + `S3CompatibleStorageProvider` presigned URLs with configurable TTL e.g. 300s + local self-test script/profile without cloud spend).
  3. Public API security hardening (`routes.py`, `main.py`, `openapi.yaml`: `POST` for state-mutating draw endpoint with smooth compat, lease-holder verification on download/confirm, configurable lightweight IP/user rate-limiting middleware, `/healthz` + `/readyz` probes, SHA-256 download integrity header & reserved cache anti-scraping metadata slot without breaking `.zip` format).
  4. Production container templates (`Dockerfile`, `docker-compose.prod.yml` with API + Postgres + Caddy/Nginx HTTPS reverse proxy while preserving `docker-compose.yml`, `.env.example` with Chinese comments passing `test_env_example_coverage.py`, concise `backend/DEPLOY_CLOUD.md`).
- **Verification & PR**: Full `pytest` + new unit/rehearsal tests; PR description must attach a non-programmer executable Chinese acceptance checklist.

### 2.2 Governance Recovery Directives (2026-12-12, Request 2)
- Explicit `--harness agy` resolution/recovery; use canonical skill paths; preserve sanitized AGC fault & recovery evidence for AGC project analysis; never modify AGC source/install files, `GEMINI.md`, personal governance skills, or Permission/Sandbox configuration; retain original authorization boundaries and existing review budgets.

### 2.3 Design & Scope Authorizations (2026-12-12, Request 3)
1. **Worktree Isolation**: Create dedicated branch `feat/p0-2-backend-cloud-ready-infra` and worktree off latest `origin/main`; keep `轨道B` and PR #281 clean and untouched.
2. **Schema Smoke CI (Option A Approved)**: Authorized to update `.github/workflows/schema-smoke.yml`, required schema snapshots (`docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql`, `backend/tests/fixtures/business_catalog_fingerprint.txt`, `backend/qmt_pilot_db.py`, `backend/sql/pilot_init.sh`), and directly related verification files without weakening assertions or disabling checks. Never touch `ios/**`, Catalyst files, or unrelated CI.
3. **OpenAPI & Compatibility**: Distinguish real external API contracts vs historical test baselines; do not hide new APIs behind a fixed 3-path test. Explicitly design tenant/auth boundaries, `lease_id` binding, legacy bypass prevention, and object storage access boundaries.
4. **S3 / Object Storage**: Do NOT default to hand-rolled stdlib SigV4 solely to pass the 3-package check. Objectively compare existing/mature SDK/stdlib in Spec, verify `requirements-api.txt` rule origin, and state compatibility honestly without unverified multi-cloud promises.
5. **Multi-Tenant Lease**: Finalize state machine, concurrency control, migration/rollback safety, and legacy compat via W3 Spec.

### 2.4 Approved Architectural Decisions & Spec Stop Point (2026-12-12, Request 4)
1. **StorageProvider**: `boto3` exact pin approved across `requirements-api.txt`, `requirements.txt`, `requirements-test.txt` with updated `test_requirements_api.py` (retaining `pandas-ta` ban, exact `==` pins, cross-file parity). Minimal 2-provider abstraction (`LocalStorageProvider`, `S3CompatibleStorageProvider`). Locally verify Local/NAS and local MinIO only. Incorporate all 9 security boundary rules (private bucket/least privilege, auth+lease before presign, presign bearer nature, `effective_ttl <= lease_expires_at`, `sent` retry/termination preventing infinite presign, secret/URL log redaction, 307 cross-origin `Authorization` stripping + retry + integrity, no assumption that 307 custom headers reach final S3 200 response, isolated local test creds).
2. **Authentication & OpenAPI**: `AUTH_MODE=legacy_compat | strict` + OpenAPI v1.5 approved. `strict` fail-closed; `legacy_compat` LAN-only with defense beyond naming; `PyJWT` (exact pin) instead of hand-rolled JWT; algorithm whitelist, sig/exp/sub/iss/aud/secret strength/lifecycle/errors; strict separation of missing auth vs invalid auth (invalid token NEVER falls back to anonymous); P0-2 auth boundary only (no registration/login/password/token refresh).
3. **Multi-Tenant Migration & `CONTRACT_VERSION`**: Sparse `public.user_training_sets` + non-destructive `0007` + transaction advisory lock + DB constraint defense-in-depth (honestly noting hash collision & shared-DB contention limits) + controlled cutover (no dual-write). Conditional approval to retain `CONTRACT_VERSION = "1.19"` via C1 parallel-isolation precedent ONLY AFTER verifying M0.1 rules allow it and documenting matrix, legal basis, real checks, exit conditions, and P0-3 convergence criteria without fake-green. (Superseded by Option B authorization in Request 5 below after Round 1 Major #1.)
4. **Production Infrastructure**: Single-process bounded in-memory rate limiting + Caddy HTTPS template + PostgreSQL + optional local MinIO profile + `/health`/`/healthz`/`/readyz` probes + `docker-compose.prod.yml` + `DEPLOY_CLOUD.md` + image digests. No Redis/K8s/MQ/distributed rate limit. Document multi-worker limits, bounded state, trusted-proxy CIDR boundary (beyond a bool flag), internal-only DB/API in prod template, and `/readyz` honesty (`s3_configured` vs live S3 check).
5. **Explicit Stop Point**: Complete formal W3 Design Spec + L3 Independent Spec Review (`review-routing`), then STOP and submit Spec, key acceptance criteria, residual risks, and actual review record for user confirmation BEFORE planning or coding. Zero new cash spend.

### 2.5 Spec Revision, Option B `CONTRACT_VERSION` Sync & Round 2 Review Authorization (2026-12-13, Request 5)
1. **Round 1 Verdict Accepted & Existing Gate Continued**: Accepted L3 Spec Review Round 1 findings (`CHANGES_REQUIRED`: 0 Critical, 8 Major, 3 Minor, 1 Suggestion). Authorized revising the Spec and continuing the existing Spec Review Gate to Round 2 while strictly preserving history and budget (`1 / 3 soft / 6 hard`, failed `1`) and reusing eligible `kimi_k31_pro_max`.
2. **Major #1 — Option B Approved (Limited `ios/**` Exception)**:
   - Because PR #281 is merged on `origin/main@506f9c80` (`CONTRACT_VERSION = "1.19"`), prioritize M0.1 compliance via direct top-level `CONTRACT_VERSION` synchronization alongside `0007_multi_tenant_user_training_sets` and OpenAPI `1.5`, rather than creating a new temporary governance exception.
   - Granted **strictly bounded exception to `ios/**`**: ONLY the `CONTRACT_VERSION` constant, directly related version/M0.1 matrix test assertions, and minimal Swift compatibility verification are authorized (all verified consumers across `Models.swift`, 6 Swift test files including `M01MatrixSyncGuardTests.swift`, Python scripts/tests, and M0.1/modules docs MUST stay synchronized; never update `Models.swift` alone).
   - **Still strictly forbidden**: modifying iOS UI, business logic, account system, client auth flow, download behavior, historical `0012_v1.19_trainingset_clock`, other P0-3 features, or `.github/scripts/catalyst-*-baseline.txt`.
   - Pre-verified on `origin/main@506f9c80` (`"1.19"` -> `"1.20"`) with zero file overlap in `轨道B` (`fix/device-ux-appearance-bounce-continuity`) and zero HTTP wire breakage for installed `"1.19"` NAS clients.
3. **Major #3 — Multi-Tenant Replenishment & S3/B4 Boundary**:
   - Sparse `user_training_sets`, shared `training_sets`, replenishment driven by the most-constrained tenant's effective remaining inventory (covering 0-tenant, 1-tenant, multi-tenant, and exhausted cases without building a user-activity system).
   - S3 mode strictly scoped to read-only presigned distribution with least-privilege `s3:GetObject` credentials (no cloud auto-generation/upload service in P0-2).
   - Explicit B4 (`scheduler_main.py`) separation: Local/NAS runs `rollback_expired` + `generate_batch`; S3 mode runs `reclaim_only` (`rollback_expired` without requiring `TRAINING_SETS_DIR` and fail-closed if replenishment is enabled under S3) plus lazy reclaim in `reserve_meta`.
   - Explicit offline S3 publish ordering (upload & verify S3 objects FIRST → insert `training_sets` DB rows SECOND) and missing-object failure handling.
4. **Major #2/#4/#5/#6/#7/#8 + Minor/Suggestion Directives**:
   - Consistent parameterized & validated legacy tenant across `0007/forward.sql` and `0007/rollback.sql`; fail-closed rollback before destructive DDL if any non-legacy tenant row OR any `status = 'completed'` row exists.
   - Effective rendered prod Compose verification (`docker compose config` against hostile `.env`), mandatory `https://` for non-loopback S3 endpoints in `strict` mode (HTTP only for explicitly isolated local test envs), zero secret/presigned-URL/token leaks.
   - Fix DoD empty-header wording ("missing `Authorization` header only"), bind compat vars in `docker-compose.yml` + `DefaultAPIClient.swift` replay test, 5-table Pilot catalog fingerprint (`public.user_training_sets` added), bounded saturation & malformed XFF handling + Caddy proxy edge rewrite, Compose/Caddyfile `.env` coverage extension, OpenAPI `422` + deterministic `405`, `/readyz` non-gating disclosure, and JWT `sub == DEFAULT_TENANT_ID` rejection.
5. **Stop Point Preserved**: Obtain valid `PASS` from Round 2 (within remaining budget), update state, and submit Spec + acceptance criteria + residual risks + review records for user final approval. Do NOT start planning, business code implementation, DB migration execution, or cloud/production deployment.

### 2.6 User Spec Approval & Plan Authorization (2026-12-13)

- **User Decision**: Explicit approval (`批准`) of formal Design Spec Rev 3 (`docs/superpowers/specs/2026-12-12-p0-2-backend-cloud-ready-infra-design.md`).
- **Authorized Scope**: Enter `writing-plans` to produce the formal W3 Implementation Plan (`docs/superpowers/plans/2026-12-13-p0-2-backend-cloud-ready-infra.md`), execute **L3 Independent Plan Review** (`review-routing` fresh gate, starting at primary `codex_sol_high`, budget `0 / 3 soft / 6 hard`), and **STOP** for user final Plan approval + execution mode choice (`Subagent-driven` vs `Native / executing-plans`) before touching any business code, SQL, Compose, CI, or `ios/**` files.

### 2.7 User Plan Approval & Execution Mode (2026-12-13)

- **User Decision**: Explicit approval (`批准采用subagent的方式执行`) of Implementation Plan Rev 4 (`docs/superpowers/plans/2026-12-13-p0-2-backend-cloud-ready-infra.md`).
- **Authorized Scope**: Execute Tasks 1–8 via **Subagent-Driven Development** inside `p0-2-backend-cloud-ready-infra`, pass all verification gates, complete **L3 Independent Pre-PR Review** (`0 / 3 soft / 6 hard`), and **STOP** before `git push` / `gh pr create` for user final confirmation. Zero cash spend; `轨道B` untouched.

### 2.8 Pre-PR Hard-Cap Extension Authorization (2026-12-13)

- **User Decision**: Explicit approval (`a` — Option A) after Pre-PR Review Round 6 reached the automatic hard limit (`6/6`, `VERDICT: FAIL` on `c149cf73` solely for `DEPLOY_CLOUD.md` `mktemp` failure / CWD `.tsv` gating).
- **Authorized Scope**: One-time `review-routing` §4 extension of `+2` substantive rounds (new hard limit `8`), scoped fixes strictly limited to `backend/DEPLOY_CLOUD.md`, `backend/tests/test_compose_deployment.py`, and `backend/scripts/verify_local_s3_e2e.py`, fresh verification on new `HEAD`, Round 7 independent re-review, durable state finalization, cleanup, and stop before `git push` / `gh pr create`.

---

## 3. AGC Snapshot & Sanitized Failure / Recovery Evidence

- **Active AGC Task Snapshot**: `.agc/tasks/p0-2-backend-cloud-ready-infra.json`
- **Resolution Details**: `agc resolve --harness agy --task-json '{"task_id":"p0-2-backend-cloud-ready-infra","work_class":"development","domains":["backend","infra","database","security"]}'` -> exit `0`, `status: RESOLVED`, `catalog_schema: agc-catalog/v1`, `governance_mode: legacy_v1`.
- **Sanitized Fault / Recovery Evidence (for AGC project analysis)**:
  1. **Symlink Traversal Blocked by Host Protection Rule**: Reading governance skills through `~/.gemini/config/skills/{workflow-routing,resource-routing,review-routing}/SKILL.md` failed with `Permission denied ... Matches hardcoded system protection boundary rule` because those entries are symlinks targeting outside `~/.gemini/config/` (resolving to the local skill repository under `Prj_Review/skills/`). **Recovery**: Read the AGC-returned canonical paths directly; all required skills and policy docs loaded cleanly without altering any symlink, skill, or permission rule.
  2. **Sandbox Masking Existing AGC Install as Missing Manifest**: Running `agc resolve` / `agc --help` inside Standard Terminal Sandbox returned exit `1` with `BLOCKED / MISSING_INSTALL_MANIFEST` and `MISSING_AGC_CURRENT_RELEASE` because sandbox filesystem rules deny read access to `~/.local/share/agc/`. Direct `read_file` verified `INSTALL_MANIFEST.json` (`0.5.0-config-adapter`, `pinned_merge_commit: f66e70d`) and the wrapper binary were intact. **Recovery**: Executed only the minimal `agc resolve --harness agy ...` command via native sandbox-bypass approval, returning `RESOLVED` (`exit 0`). No AGC source, install manifests, `GEMINI.md`, skills, or sandbox settings were modified.

---

## 4. Review Budget Tracker (`review-routing` V1.8.2)

- **Spec Review (Tier L3 — Flagship)**:
  - Soft Limit: `3` | Hard Limit: `6` | Consumed Substantive Rounds: `3` | Failed Invocations: `1` | Status: `PASS (User Approved 2026-12-13)`
- **Plan Review (Tier L3 — Flagship)**:
  - Soft Limit: `3` | Authorized Allowed Rounds: `4` (Soft `3` + `1` authorized extension per `review-routing` V1.8.2 §4) | Hard Limit: `6` | Consumed Substantive Rounds: `4` | Failed Invocations: `1` | Status: `PASS (User Approved 2026-12-13)`
  - **Round 4 Budget Extension Justification**:
    - *Evidence*: Single remaining material blocker `M3-1` (`backend/tests/test_scheduler.py:673`), verified by exhaustive `rg -n "TestClient\(|lifespan\(" backend/tests/` with strict monotonic convergence (`7 -> 2 -> 1` Majors, zero stagnation).
    - *Next Action*: Update Plan to Rev 4 explicitly covering `:673` (`test_main_lifespan_no_dsn_with_invalid_training_sets_dir_fails_closed`) and a module-level/shared compat-env fixture/helper covering ALL direct `TestClient` / `main.lifespan` callers in `test_scheduler.py` and `test_routes.py`.
    - *Reviewer Strategy*: Reuse `kimi_k31_pro_max` (`kimi-code/k3.1-pro`, `max`, pool `kimi_code`) for targeted corrective verification of `M3-1` closure and regression check.
    - *Remaining Hard Budget After Round 4*: `2` rounds (`4 / 6`).
- **Pre-PR Review (Tier L3 — Flagship)**:
  - Soft Limit: `3` | Authorized Allowed Rounds: `7` (automatically extended `4/6`, `5/6`, `6/6`; user-authorized `+2` hard-cap extension `6 -> 8` on 2026-12-13) | Hard Limit: `8` (`6` automatic + `2` user-authorized) | Consumed Substantive Rounds: `7` | Failed Invocations: `0` | Status: `PASS (Round 7 on HEAD f3cce55dad2ef41d58ab65dc6a4ff000a16ee6b0)`

### 4.1 Audit Log

#### Spec Review — Round 1 (`CHANGES_REQUIRED`)
- **Date**: `2026-12-12`
- **Stage / Tier**: `Spec Review` / `L3 — Flagship`
- **Scope Reviewed**: `docs/superpowers/specs/2026-12-12-p0-2-backend-cloud-ready-infra-design.md` (Rev 1) and cross-checked repository contracts (`ios/`, `backend/`, `docs/governance/`).
- **Candidate Routing & Invocation Evidence**:
  1. Primary `codex_sol_high` (`openai-codex/gpt-6.2-sol`, `high`, pool `chatgpt_codex`, `omp_review`) — **FAILED** (`exit 1`, `Codex error event: The usage limit has been reached (code=usage_limit_reached)`). Did not count as a substantive round; recorded as `1` failed invocation; `chatgpt_codex` pool exhausted for Round 1 selection.
  2. Candidate `agy_opus_55_high` (pool `antigravity_ultra`) — **SKIPPED** per `review-models.yaml` billing requirement because disabled paid overages/credits cannot be independently verified via CLI.
  3. Fallback `kimi_k31_pro_max` (`kimi-code/k3.1-pro`, `max`, pool `kimi_code`, `omp_review`, `repository_read_only`) — **SUCCEEDED** (`exit 0`, duration `11m52s`, observed `provider=kimi-code`, `model=k3.1-pro`, `tools_used=[grep, read]`, `errors=[]`, `isTerminal=True`).
- **Verdict**: **`CHANGES_REQUIRED`** (`0` Critical, `8` Major, `3` Minor, `1` Suggestion).
- **Findings & Rev 2 Dispositions**:
  - **Major #1** (`C1 precedent does not automatically authorize CONTRACT_VERSION exception`): Resolved via User Request 5 **Option B** — direct M0.1-compliant top-level bump `"1.19" -> "1.20"` synchronized across all verified Swift (`ios/Contracts/` version constant & directly related assertions only), Python, Pilot/Manifest, and M0.1/modules docs, eliminating the governance exception.
  - **Major #2** (`0007 backfill/rollback hardcoded legacy tenant & unmapped completed state`): Parameterized both `0007/forward.sql` and `0007/rollback.sql` with validated `kline.legacy_tenant` (`COALESCE(..., 'anonymous_default')`); added fail-closed `RAISE EXCEPTION` in `rollback.sql` before DDL if any non-legacy `user_id` OR `status = 'completed'` row exists; added both scenarios to `0007/rehearse.sh`.
  - **Major #3** (`Strict/S3 replenishment & B4 TRAINING_SETS_DIR boundary`): Defined exact multi-tenant `consumed(u)` & most-constrained tenant `remaining` formula (covering 0/1/multi/exhausted + 2-tenant test); explicitly separated Local/NAS `full` vs S3 `reclaim_only` B4 mode (`rollback_expired` + `reserve_meta` lazy reclaim without requiring `TRAINING_SETS_DIR`; fail-closed if `full` under S3); added offline S3 publish ordering & missing-object failure handling.
  - **Major #4** (`Prod template ${AUTH_MODE:?} allows .env downgrade & weak S3 HTTPS rule`): Hardcoded `AUTH_MODE: "strict"`, `ALLOW_LEGACY_*: "false"`, `LEGACY_COMPAT_ACKNOWLEDGED: "false"`, `RATE_LIMIT_ENABLED: "true"`, `S3_ALLOW_INSECURE_HTTP: "false"` in `docker-compose.prod.yml` with effective `docker compose config` verification against hostile `.env`; made `https://` mandatory for non-loopback S3 endpoints in `strict` mode.
  - **Major #5** (`DoD "空 token" contradiction & NAS Compose compat ambiguity`): Fixed DoD to "missing `Authorization` header only"; required empty header / empty `Bearer ` / invalid tokens to return `401`; bound explicit compat vars in `docker-compose.yml` (`127.0.0.1`); added `DefaultAPIClient.swift` HTTP sequence replay regression test.
  - **Major #6** (`Pilot fingerprint omits user_training_sets`): Added `public.user_training_sets` to `_BUSINESS_CATALOG_FINGERPRINT_SQL` (5 business tables: `stocks`, `klines`, `stock_coverage`, `training_sets`, `user_training_sets`), regenerating hash & adding child-table drift mutation tests.
  - **Major #7** (`Rate-limit saturation & malformed XFF / Caddy proxy chain`): Specified non-evicting bounded overflow buckets (`__overflow_ip__`/`__overflow_user__`), bounded/validated XFF parsing with `malformed_xff:<peer_ip>` fallback, Caddy edge XFF sanitization, and full adversarial test matrix.
  - **Major #8** (`test_env_example_coverage.py omits Compose/Caddyfile`): Extended scanner discovery to `docker-compose.yml`, `docker-compose.prod.yml`, and `Caddyfile` (`${VAR}` / `{$VAR}`) under the exact equality guard.
  - **Minor #1** (`OpenAPI omits 422 & ambiguous strict GET`): Added explicit `422` validation error schema and fixed `strict` `GET /training-sets/meta` to mounted `405` + `Allow: POST`.
  - **Minor #2** (`S3 /readyz non-gating disclosure`): Explicitly documented `/readyz` is not live S3 storage gating, added separate operational check in `DEPLOY_CLOUD.md`, and required MinIO-down behavior test.
  - **Minor #3** (`Prematurely fixed future version "1.20"`): Obsoleted as a future guess via Option B; `"1.20"` is verified against actual `origin/main@506f9c80` (`"1.19"`), and wording avoids pre-claiming future PR numbers.
  - **Suggestion #1** (`Reserve DEFAULT_TENANT_ID from JWT sub`): Added rule rejecting JWT `sub == DEFAULT_TENANT_ID` with `401 {"error": "unauthorized"}`.

#### Spec Review — Round 2 (`CHANGES_REQUIRED`)
- **Date**: `2026-12-13`
- **Stage / Tier**: `Spec Review` / `L3 — Flagship`
- **Scope Reviewed**: `docs/superpowers/specs/2026-12-12-p0-2-backend-cloud-ready-infra-design.md` (Rev 2) + Option B consumer completeness audit + cross-repo migration/runbook impact.
- **Reviewer Requested**: `omp_review` / `kimi-code` / `k3.1-pro` / `max` (`kimi_k31_pro_max`, `kimi_code` pool; reused per corrective re-review rule).
- **Runtime Observed**: `exit 0`, duration `7m34s`, `provider=kimi-code`, `model=k3.1-pro`, `tools_used=[glob, grep, read]` (`81` calls), `errors=[]`, `isTerminal=True`, stderr empty. Raw capture deleted after audit.
- **Verdict**: **`CHANGES_REQUIRED`** (`0` Critical, `3` Major, `1` Minor, `0` Suggestion).
- **Closed from Round 1**: Major #2, #3, #4, #5, #6, #7; Minor #1, #2, #3; Suggestion #1.
- **Remaining / New Findings & Rev 3 Dispositions**:
  1. **Round 1 Major #1 (PARTIAL — Option B consumer audit)**: Explicitly classified `kline_trainer_modules_v1.4.md:146,2239` live declarations and `backend/tests/test_frozen_contract_texts.py:40,311,315,433-445` updates while preserving historical C1.5 references and explicitly listing dynamic consumers & immutable historical artifacts.
  2. **Round 1 Major #8 (PARTIAL — Compose/Caddyfile scanner syntax)**: Defined exact Compose `${VAR}`/`${VAR:-...}`/`${VAR-...}`/`${VAR:?...}`/`${VAR?...}`/`${VAR:+...}`/`${VAR+...}` and Caddy `{$VAR}`/`{$VAR:default}` discovery forms, explicit exclusion of `$${...}` container-runtime escapes, and dedicated test fixtures.
  3. **New Major #1 (Legacy P15 reset & `0006` rehearsal coupling)**: Included `docs/runbooks/2026-08-24-qmt-nas-p15-reset-training-sets.sql` & `backend/generate_rebuild_sql.py` family in the `0007` cutover (dual-table lock, fail-closed on non-legacy/completed rows, child-row cleanup + `schema-smoke.yml` verification) and pinned `0006/rehearse.sh` post-0006 checks to historical `506f9c80` while `0007/rehearse.sh` advances to HEAD 5-table P6b/fingerprint.
  4. **New Minor #2 (`0 skipped` platform qualifier)**: Qualified `pytest backend/tests/` `"0 skipped"` strictly to Linux CI (`backend-tests.yml`), with local macOS permitting only verified `sys.platform != "linux"` skips (`test_nas_expose_watchdog_flock.py`).

#### Spec Review — Round 3 (`PASS`)
- **Date**: `2026-12-13`
- **Stage / Tier**: `Spec Review` / `L3 — Flagship`
- **Scope Reviewed**: `docs/superpowers/specs/2026-12-12-p0-2-backend-cloud-ready-infra-design.md` (Rev 3) — verification of Round 2 open items, Option B consumer audit (`modules`, `m01`, `test_frozen_contract_texts.py`, Swift/Python consumers), P15/`0006` cutover, Compose/Caddy `.env` syntax, and Linux vs macOS pytest skip rules.
- **Reviewer Requested**: `omp_review` / `kimi-code` / `k3.1-pro` / `max` (`kimi_k31_pro_max`, `kimi_code` pool; reused per corrective re-review rule).
- **Runtime Observed**: `exit 0`, duration `6m41s`, `provider=kimi-code`, `model=k3.1-pro`, `tools_used=[grep, read]` (`41` calls), `errors=[]`, `isTerminal=True`, stderr empty. Raw capture deleted after audit.
- **Verdict**: **`PASS`** (`0` Critical, `0` Major, `0` Minor, `0` Suggestion).
- **Resolution Summary**: All Round 2 open items (`Major #1`, `Major #8`, `New Major #1`, `New Minor #2`) verified **CLOSED** against repository files; zero regressions, unmet contracts, or newly broken dependencies identified. Total gate budget consumed: `3 / 3 soft / 6 hard`, failed invocations: `1`.

#### Plan Review — Round 1 (`CHANGES_REQUIRED`)
- **Date**: `2026-12-13`
- **Stage / Tier**: `Plan Review` / `L3 — Flagship` (fresh gate budget)
- **Scope Reviewed**: `docs/superpowers/plans/2026-12-13-p0-2-backend-cloud-ready-infra.md` (Rev 1) cross-checked against approved Spec Rev 3 (`docs/superpowers/specs/2026-12-12-p0-2-backend-cloud-ready-infra-design.md`) and live repository files.
- **Candidate Routing & Invocation Evidence**:
  1. Primary `codex_sol_high` (`openai-codex/gpt-6.2-sol`, `high`, pool `chatgpt_codex`, `omp_review`) — **FAILED** (`exit 1`, `Codex error event: The usage limit has been reached (code=usage_limit_reached)`, `duration=1065ms`). Did not consume substantive round budget; recorded as `1` failed invocation.
  2. Candidate `agy_opus_55_high` (pool `antigravity_ultra`) — **SKIPPED** per `review-models.yaml` billing requirement because disabled paid overages/credits cannot be independently verified via CLI.
  3. Fallback `kimi_k31_pro_max` (`kimi-code/k3.1-pro`, `max`, pool `kimi_code`, `omp_review`, `repository_read_only`) — **SUCCEEDED** (`exit 0`, duration `13m42s`, observed `provider=kimi-code`, `model=k3.1-pro`, `tools_used=[read: 136, grep: 104, glob: 6]` total `246` calls, `errors=[]`, `isTerminal=True`, stderr empty). Raw capture cleaned up after audit.
- **Verdict**: **`CHANGES_REQUIRED`** (`0` Critical, `7` Major, `3` Minor, `2` Suggestion items).
- **Findings Summary (Pending Rev 2 Plan Revision)**:
  1. **Major #1**: Task 2 omitted `backend/tests/test_schema.py` (exact 4-table assertion at `:40`) and fresh-schema counts `P6b GATE PASS: 38 列 + 16 约束` in `.github/workflows/schema-smoke.yml:74-78`.
  2. **Major #2**: Existing `backend/tests/test_routes.py`, `test_lease_logic.py`, `test_scheduler.py`, `test_health.py` lack explicit migration steps, and Task 6 cited invalid glob `backend/tests/test_routes_*.py`.
  3. **Major #3**: `backend/tests/publish_compose_e2e.py:496-500,563-583,636-643` queries legacy `training_sets` lease columns and starts Compose before applying schema (conflicts with fail-closed `0007` startup gate).
  4. **Major #4**: Task 3 `reserve_meta(count, now, *, user_id)` dropped `lease_id`/`expires_at` (`routes.py:85-90`), and `DownloadAuthorization` lacked explicit `file_path`, `content_hash`, `lease_expires_at` payload fields.
  5. **Major #5**: Real PostgreSQL concurrency & catalog fingerprint mutation verification must live in `backend/tests/pilot_pg_integration.py` (or dedicated PG integration runner wired into `schema-smoke.yml`) rather than `test_*.py`, to preserve Linux `backend-tests.yml` strict 0-skip gate.
  6. **Major #6**: Task 7 production Compose verification matrix omitted hardcoded `ALLOW_LEGACY_GET_META`, `ALLOW_LEGACY_LEASELESS_DOWNLOAD`, `LEGACY_COMPAT_ACKNOWLEDGED`, required `AUTH_JWT_SECRET`, Caddy `80`/`443`-only exposure, empty `trusted_proxies`, edge XFF overwrite, `RATE_LIMIT_TRUSTED_PROXIES` Docker CIDR, and single-worker check.
  7. **Major #7**: Storage security & MinIO E2E omitted separation of admin upload credentials vs prefix-scoped read-only `s3:GetObject` API credentials, retry-while-valid / post-expiry `409` / missing-object `NoSuchKey` checks, `no HeadObject` hot-path note, and explicit `DEPLOY_CLOUD.md` security checklist items.
  8. **Minor #1–#3 & Suggestions**: Make HTTP assertions explicit (`Deprecation: true`, route `401` + `WWW-Authenticate`, `/readyz` `"inmemory"` + 2s timeout, `mode=json` `Cache-Control: no-store` / omitted unavailable SHA-256); fix Task 1 subset vs equality wording + `Dockerfile:12` stale comment; add PR non-programmer Chinese acceptance checklist step to Task 8 / Execution Handoff; clean Task 8 file-map wording.

#### Plan Review — Round 2 (`CHANGES_REQUIRED`)
- **Date**: `2026-12-13`
- **Stage / Tier**: `Plan Review` / `L3 — Flagship`
- **Scope Reviewed**: `docs/superpowers/plans/2026-12-13-p0-2-backend-cloud-ready-infra.md` (Rev 2) — closure verification of Round 1 findings (`Major #1–#7`, `Minor #1–#3`, `Suggestions`) against live repository files.
- **Reviewer Requested**: `omp_review` / `kimi-code` / `k3.1-pro` / `max` (`kimi_k31_pro_max`, `kimi_code` pool; reused per corrective re-review rule).
- **Runtime Observed**: `exit 0`, duration `4m17s`, `provider=kimi-code`, `model=k3.1-pro`, `tools_used=[read: 126, grep: 60, glob: 12]` total `198` calls, `errors=[]`, `isTerminal=True`, stderr empty. Raw capture deleted after audit.
- **Verdict**: **`CHANGES_REQUIRED`** (`0` Critical, `2` Major, `1` Minor, `0` Suggestion).
- **Closed from Round 1**: Major #1, #3, #4, #5, #6, #7; Minor #1, #3; Suggestions.
- **Remaining / Regression Findings (Pending Rev 3)**:
  1. **R2-1 (Major)**: `backend/tests/test_requirements_api.py:68` normalizes parsed keys via `.lower()`, so `EXPECTED_API_PACKAGES` must contain `"pyjwt"` (not `"PyJWT"`) while keeping `PyJWT==2.10.1` in requirement files.
  2. **R2-2 (Major — Partial Round 1 Major #2)**: Direct startup/lifespan consumers (`test_routes.py:308,336,361,388` `TestClient(app)`, `test_scheduler.py:303..639` `TestClient(main.app)` / `main.lifespan`, and `_install_fake_asyncpg` schema-gate fake pool) bypass `_client()` dependency overrides, and `test_routes.py:410,463` patches `routes.read_training_set_bytes_from_root` behind `LocalStorageProvider`. Need explicit test migration for direct lifespan/auth env + fake pool `0007` probe + storage fault-injection seam, plus `test_scheduler.py` in Task 6 verification.
  3. **R2-3 (Minor)**: Update stale 3-package comments in `backend/requirements-api.txt:2,7` and `backend/tests/test_requirements_api.py:78`.

#### Plan Review — Round 3 (`CHANGES_REQUIRED`)
- **Date**: `2026-12-13`
- **Stage / Tier**: `Plan Review` / `L3 — Flagship`
- **Scope Reviewed**: `docs/superpowers/plans/2026-12-13-p0-2-backend-cloud-ready-infra.md` (Rev 3) — verification of Round 2 findings (`R2-1`, `R2-2`, `R2-3`) against live repository files.
- **Reviewer Requested**: `omp_review` / `kimi-code` / `k3.1-pro` / `max` (`kimi_k31_pro_max`, `kimi_code` pool; reused per corrective re-review rule).
- **Runtime Observed**: `exit 0`, duration `3m09s`, `provider=kimi-code`, `model=k3.1-pro`, `tools_used=[read: 50, grep: 24]` total `74` calls, `errors=[]`, `isTerminal=True`, stderr empty. Raw capture cleaned up after audit.
- **Verdict**: **`CHANGES_REQUIRED`** (`0` Critical, `1` Major, `0` Minor, `0` Suggestion).
- **Closed from Round 2**: `R2-1`, `R2-3`; Option B `ios/Contracts/` boundary verified intact.
- **Sole Remaining Finding (`R2-2` Partial -> `M3-1`)**:
  - **M3-1 (Major)**: `backend/tests/test_scheduler.py:673` (`test_main_lifespan_no_dsn_with_invalid_training_sets_dir_fails_closed` at `:649`) directly enters `TestClient(main.app)` lifespan without acknowledged `legacy_compat` settings and was missed in Rev 3's line enumeration (`:303..639`). Repository grep confirms `:673` is the sole remaining `TestClient`/`lifespan` caller across all of `backend/tests/`.
- **Soft Limit Governance Note**: Plan Review reached soft limit `3 / 3` (Hard limit `6`). Re-entering plan mode to authorize minimal Rev 4 closure (`M3-1`) + Round 4 corrective verification (`4 <= 6`).

#### Plan Review — Round 4 (`PASS`)
- **Date**: `2026-12-13`
- **Stage / Tier**: `Plan Review` / `L3 — Flagship`
- **Scope Reviewed**: `docs/superpowers/plans/2026-12-13-p0-2-backend-cloud-ready-infra.md` (Rev 4) — verification of `M3-1` closure (`test_scheduler.py:649/:673`), exhaustive `TestClient`/`lifespan` caller audit, and regression check across Tasks 1–8 & Option B `ios/Contracts/` boundaries.
- **Reviewer Requested**: `omp_review` / `kimi-code` / `k3.1-pro` / `max` (`kimi_k31_pro_max`, `kimi_code` pool; reused per corrective re-review rule).
- **Runtime Observed**: `exit 0`, duration `1m53s`, `provider=kimi-code`, `model=k3.1-pro`, `tools_used=[read: 22, grep: 18, glob: 4]` total `44` calls, `errors=[]`, `isTerminal=True`, stderr empty. Raw capture cleaned up after audit.
- **Verdict**: **`PASS`** (`0` Critical, `0` Major, `0` Minor, `0` Suggestion).
- **Resolution Summary**: `M3-1` verified **CLOSED** via exhaustive `grep` of `TestClient`/`lifespan` across `backend/tests/`; zero regressions across Tasks 1–8 and Option B boundaries (`7` authorized `ios/Contracts/` files intact). Total gate budget consumed: `4 / 4 allowed / 6 hard`, failed invocations: `1`.

#### Pre-PR Review — Rounds 1–6 (`FAIL`) & Round 7 (`PASS`)
- **Stage / Tier**: `Pre-PR Review` / `L3 — Flagship`
- **Reviewer**: `codex_sol_high` (`omp` / `openai-codex/gpt-6.2-sol` / effort `high`, read-only tools `glob`/`grep`/`read`, `0` failed calls across all 7 rounds).
- **Progression**:
  - **Round 1 (`8937a24e`, `1/3/6`)**: `FAIL` (`1` Critical, `4` Majors) -> fixed in `24e7a82b` & `6ee80203` (Caddy mandatory `CADDY_SITE_ADDRESS`, `127.0.0.1` compose binding, presign TTL drift re-clamp, auth header hardening, P15 `public.` schema qualification).
  - **Round 2 (`6ee80203`, `2/3/6`)**: `FAIL` (`0` Critical, `4` Majors, `1` Minor) -> fixed in `4fdd35da` (P10 `user_training_sets` cleanup, `generate_rebuild_sql.py` AST `EXCEPT ALL`, blank `DATABASE_URL` fail-closed, `exp` `OverflowError`, `DEPLOY_CLOUD.md` cutover paths).
  - **Round 3 (`4fdd35da`, `3/3/6`)**: `FAIL` (`0` Critical, `4` Majors, `1` Minor) -> fixed in `51031e56` (P8 dual-table snapshot `SMOKE_8COL_INVARIANT_OK` + `SMOKE_UTS_INVARIANT_OK`, `DEPLOY_CLOUD.md` `EMPTY_CATALOG` / Path A-B cutover, `_rel_label_or_none` alias reject).
  - **Round 4 (`51031e56`, `4/4/6`, auto-extended)**: `FAIL` (`0` Critical, `2` Majors, `1` Minor in `DEPLOY_CLOUD.md`) -> fixed in `953ff5a0` (`compose exec` catalog export replacing host `asyncpg`, `AUDIT_MODE=checksum` + `SOURCE_ZIP_DIR`, live unpublished-`db` check).
  - **Round 5 (`953ff5a0`, `5/5/6`, auto-extended)**: `FAIL` (`0` Critical, `1` Major, `1` Minor in `DEPLOY_CLOUD.md`) -> fixed in `c149cf73` (atomic temp export + `REPEATABLE READ READ ONLY` + `END_OF_CATALOG` integrity footer + `ADMIN_S3_*` separate export note).
  - **Round 6 (`c149cf73`, `6/6/6`, hard automatic limit)**: `FAIL` (`0` Critical, `1` Major, `1` Minor in `DEPLOY_CLOUD.md`: empty `mktemp` `.tsv` CWD fallback without `set -e` + failed-publication tests) -> stopped as `BLOCKED`; user authorized Option A (`+2` rounds, hard limit `6 -> 8`); fixed in `f3cce55d` (private `mktemp -d` + `unset CATALOG_DIR CATALOG_FILE` + `${CATALOG_FILE:?...}` shell gate + `bash` no-`-e` failed-publication unit & live `psql SELECT 1/0` E2E tests).
  - **Round 7 (`f3cce55dad2ef41d58ab65dc6a4ff000a16ee6b0`, `7/7/8`, user-extended)**: **`PASS`** (`0` Critical, `0` Major, `2` non-blocking Minors, `0` INSUFFICIENT). Runtime observed: `openai-codex/gpt-6.2-sol`, tools `['grep', 'read']`, exit `0`, stderr empty. Raw temporary `/tmp/omp-*p0-2*` captures deleted after audit.

---

## 5. Deliverables, Verification Matrix & Next Action

- **Commits Ahead of `origin/main@506f9c80` (20 commits before this final state commit)**:
  - `02b1b3da` docs(p0-2): record approved spec, plan, and state baseline
  - `c604883c` chore(deps): pin apscheduler, boto3, and PyJWT for API and scheduler runtime
  - `b5b84389` feat(schema): add 0007 multi-tenant user_training_sets migration, 5-table catalog, P15 guards, and v1.20 M0.1 sync
  - `299c930e` feat(lease,scheduler): add multi-tenant sparse lease state machine and dual-mode B4 scheduler
  - `9d76c358` feat(storage): add pluggable Local and S3Compatible StorageProvider (Task 4)
  - `b0b252de` fix(storage): isolate S3 botocore session from ambient AWS_PROFILE and config files
  - `ee270761` feat(backend): add fail-closed startup config, PyJWT validation, and TenantIdentity boundary
  - `d4720032` feat(api): harden public routes, bounded rate limiter, probes, and OpenAPI 1.5 (Task 6)
  - `8736d29c` fix(api): guard non-ASCII count param, fold duplicate XFF headers, and polish routes/lifespan
  - `ef24e991` feat(backend): add prod compose, Caddy proxy, env scanner, and cloud guide (Task 7)
  - `a707ea87` fix(backend): fix DEPLOY_CLOUD f-string syntax, scrub compose test env, and remove grep from minio healthcheck
  - `f31032e9` test(backend): add offline loopback S3 E2E and live Docker local-s3 MinIO E2E runner (Task 8)
  - `8937a24e` test(backend): verify <300s lease remainder clamp and explicit rate_limiter override (Fix Round 1)
  - `24e7a82b` fix(backend,sql): harden download presign TTL drift, JWT/auth headers, and P15 public schema qualification
  - `6ee80203` fix(p0-2): harden Caddy HTTPS-only, local compose loopback/tenant, DEPLOY_CLOUD IAM, and 0007 runbook sync
  - `4fdd35da` fix(p0-2): harden 0007 NAS runbooks, P15 AST guards, blank DATABASE_URL, DEPLOY_CLOUD cutover, and exp OverflowError
  - `51031e56` fix(ops,sql): harden P8 dual-table snapshot, cloud cutover ordering, and SQL alias guard
  - `953ff5a0` fix(ops,tests): make DEPLOY_CLOUD §3.2 host-safe via compose exec + checksum audit and verify against unpublished db
  - `c149cf73` fix(p0-2): atomic catalog export with integrity footer in deploy audit
  - `f3cce55d` fix(p0-2): use private mktemp dir and export-success gate for deploy audit
- **Final Verification Matrix**:
  - **Fresh on `HEAD=f3cce55dad2ef41d58ab65dc6a4ff000a16ee6b0`**:
    - `/tmp/p0-2-venv-test/bin/pytest backend/tests/ -q -rs`: `1288 passed, 29 skipped, 1 warning in 128.08s` (all 29 skips strictly Linux `flock/dash//proc` in `backend/tests/test_nas_expose_watchdog_flock.py`).
    - `/tmp/p0-2-venv-full/bin/python backend/scripts/verify_local_s3_e2e.py`: Exit `0` (`ALL LIVE LOCAL-S3 MINIO E2E CHECKS PASSED`, including live Caddy HTTP `308`/HTTPS/`429` XFF, unpublished-`db` §3.2 atomic export `AUDITED_ROWS=2`, failed `mktemp` & live `psql SELECT 1/0` failed-publication abort, `TRUNCATED_CATALOG`, corrupt-ZIP, missing-object).
    - `QUALITY_VENV="/Users/maziming/orca/workspaces/Prj_Kline trainer/CI/.venv" ./scripts/quality-check.sh --incremental --python --shell`: Exit `0` (`blocking=15 advisory=546 pre_existing=419 fp_filtered=0`).
    - Boundary audit: `73` changed files total vs `origin/main@506f9c80`; `ios/` & `.github/scripts/` strictly the 7 authorized `ios/Contracts/` files; `轨道B` untouched/clean; zero leftover Docker test containers.
  - **Unchanged Verified Baselines**:
    - Linux Docker zero-skip proof (`4fdd35da`, `python:3.11-slim`): `pytest backend/tests/test_nas_expose_watchdog_flock.py -q -rs` -> `31 passed, 0 skipped` in `342.76s`.
    - Swift Contracts (`4fdd35da`): `swift test --package-path ios/Contracts` -> `2649 tests in 315 suites passed` in `11.341s`.
    - Live Pilot PG + Compose E2E (`51031e56`): `pytest backend/tests/pilot_pg_integration.py backend/tests/publish_compose_e2e.py -q -rs` -> `11 passed` in `41.03s`.
    - SQL migration rehearsals (`51031e56`): `0007/rehearse.sh` -> 44/44 PASS (`full`); `0006/rehearse.sh` -> 68/68 PASS (`full`).
- **Next Action**: Branch `feat/p0-2-backend-cloud-ready-infra` is verified and L3 Pre-PR `PASS`; awaiting explicit user instruction before `git push` / `gh pr create`.
