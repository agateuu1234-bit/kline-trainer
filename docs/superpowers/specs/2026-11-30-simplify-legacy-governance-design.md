# Clean Minimal Governance Simplification Design Spec

- **Date**: 2026-11-30
- **Branch**: `chore/simplify-legacy-governance` (branched from `origin/main` @ `bcbe6a1b79b13f2dff2b82a9b643cbe70f86a41f`)
- **Risk Tier**: `L3` (modifies GitHub Ruleset `15660830`, CI workflows, `.claude/settings.json`, and security hooks)
- **Supersedes**: `chore/retire-legacy-ai-review-infra` @ `f6edaf1f5683c4dafb95ae7bbd1dd083c957a1df` (preserved untouched with its historical `BLOCKED` `8 / 8 / 8` Pre-PR record after Round 8 `codex_astra_max` review)

---

## 1. Objective & Governance Shift

Retire obsolete project-specific procedural governance (Superpowers workflow state machines, line-1 `Skill gate:` drift ledgers, local AI review attestation ledgers, paid GitHub Actions Codex review pipelines, and fragile shell-command push/merge parsers) in favor of the Clean Minimal architecture:

1. **Global Governance**: `~/.gemini/config/GEMINI.md`, Superpowers workflows, and `~/.gemini/config/skills/review-routing/` (v1.7.0 via OMP local subscription pools).
2. **Server-Side Repository Protection**: GitHub Ruleset `15660830` (`main`) and Ruleset `16543330` (`wave0-frozen-protected`), removing the administrator bypass actor from `15660830` (`bypass_actors: []`) so normal admin operations also obey PR and required CI protections while preserving solo-owner mergeability.
3. **Deterministic CI**: Only genuine product build/test/schema/OpenAPI/Swift-contracts checks and offline CI-invariant + full `CODEOWNERS` validation (`codeowners-config-check`).
4. **Minimal Local Secret & Destructive-Command Backstop**: Retain `.claude/hooks/guard-env-read.sh` and Category C secret/destructive/main-push rules in `.claude/settings.json` for Claude Code sessions without any workflow state machines or custom shell parsers.
5. **Cross-Agent Discoverability**: Add root `AGENTS.md` for native Antigravity discovery of project-specific invariants and simplify `CLAUDE.md` to match.

---

## 2. Prior Migration Disposition (`chore/retire-legacy-ai-review-infra@f6edaf1f`)

The superseded branch `chore/retire-legacy-ai-review-infra` (HEAD `f6edaf1f5683c4dafb95ae7bbd1dd083c957a1df`, preserved untouched) attempted to delete `guard-attest-ledger.sh` while migrating H3-2 drift blocking and `gh pr merge --match-head-commit` into an 818-line custom shell parser inside `guard-git-push.sh`. It terminated cleanly as `BLOCKED` at `Rounds: 8 / 8 / 8` after `codex_astra_max` identified 6 Major, 1 Minor, and 2 Suggestion findings.

**Control-plane distinction (CI status vs. independent AI review)**: GitHub required CI status checks prove deterministic build, test, schema, and CI-configuration integrity for the PR head commit SHA on GitHub. They do **not** establish that the merged commit was independently AI-reviewed. Under Review Routing v1.7.0, independent Spec/Plan/Pre-PR reviews are executed locally via OMP and explicitly recorded in the PR description tied to the reviewed commit SHA (`FINAL_SHA`), verified by the repository owner prior to merging—replacing local ledger files and brittle shell hooks without conflating CI status with review provenance.

| Prior Round 8 Finding | Affected Mechanism | Disposition Under Clean Minimal Architecture | Verification Required |
|---|---|---|---|
| Major #1 (whole-command parser escapes: `time`, `\\\n`, globs, `gh pr view` false positive) | `guard-git-push.sh` | **Retired**: `guard-git-push.sh` deleted entirely; direct push/force-push/delete on `main` blocked server-side by Ruleset `15660830` (`bypass_actors: []`). | Assert `guard-git-push.sh` absent and Ruleset `15660830` has `bypass_actors: []`. |
| Major #2 (`remote.pushDefault` vs `branch.*.remote` & `remote.*.push` precedence) | `guard-git-push.sh` | **Retired**: `guard-git-push.sh` deleted entirely. | Assert hook deleted. |
| Major #3 (config probe failure collapsed with missing key; inline `-c` / `include.path`) | `guard-git-push.sh` | **Retired**: `guard-git-push.sh` deleted entirely. | Assert hook deleted. |
| Major #4 (`gh pr -R ... merge` flag ordering skips SHA & drift checks) | `guard-git-push.sh` | **Retired**: `guard-git-push.sh` and local-ledger `--match-head-commit` parser deleted; server-side required checks bind to PR head SHA, `.claude/settings.json` retains `ask` on `gh pr merge:*`, and Pre-PR review SHA is recorded in PR body. | Assert hook deleted; `.claude/settings.json` retains `ask` on `gh pr merge:*`; PR body binds Pre-PR review to `FINAL_SHA`. |
| Major #5 (drift ledger `-C` path mismatch & `UnicodeDecodeError`) | `guard-git-push.sh`, `stop-response-check.sh` | **Retired**: Both hooks and all H3-2 drift tracking (`ack-drift.sh`) deleted. | Assert both hooks and `ack-drift.sh` deleted. |
| Major #6 (`codex:adversarial-review` still in live transition table / Stop hook reads retired ledger) | `skill-invoke-enforced.json`, `skill-invoke-check.sh`, `hardening_6_framework.sh` | **Retired**: Entire H6 stack (`skill-invoke-check.sh`, `skill-invoke-enforced.json`, `hardening_6_framework.sh`, `hardening_6_gate.yml`) deleted. | Assert H6 files deleted and zero references remain in live CI/hooks. |
| Minor #1 (`guard-git-push.sh` non-blank lines vs `ack-drift.sh` `wc -l`) | `guard-git-push.sh`, `ack-drift.sh` | **Retired**: Both files deleted. | Assert both files deleted. |
| Suggestion #1 (guard matrix not run in PR CI) | `.github/workflows/hardening_6_gate.yml` | **Superseded**: Push/merge/drift guard matrix is retired with the hooks; retained `guard-env-read.sh` and `settings.json` secret rules remain covered by `tests/hooks/`. | Local `pytest tests/hooks/` verified green. |
| Suggestion #2 (supply live redacted `main` ruleset snapshot) | Ruleset `15660830` | **Addressed**: Pre-cutover live `rules/branches/main` + `rulesets/15660830` inspected (§5) and exact before/after snapshots + semantic diff captured during cutover. | Verified in cutover artifacts and PR body. |

---

## 3. Classification & File Inventory

### 3.1 Delete — Categories A & B (52 files)
- **GitHub Workflows & Lock (7)**:
  - `.github/workflows/codex-review-collect.yml`
  - `.github/workflows/codex-review-verify.yml`
  - `.github/workflows/codex-review-rerun.yml`
  - `.github/workflows/hardening_6_gate.yml`
  - `.github/workflows/check-bootstrap-used-once.yml`
  - `.github/workflows/branch-protection-config-self-check.yml`
  - `.github/bootstrap-lock.json`
- **Legacy / Procedural Hooks (9)**:
  - `.claude/hooks/guard-attest-ledger.sh`, `guard-git-push.sh`, `pre-merge-warn.sh`, `pre-commit-diff-scan.sh`, `pre-edit-trust-boundary-hint.sh`, `session-start.sh`, `user-prompt-skill-reminder.sh`, `stop-response-check.sh`, `skill-invoke-check.sh`
- **Legacy Scripts, Configs, State Placeholder & Pins (13)**:
  - `.claude/scripts/*` (`ack-drift.sh`, `attest-override.sh`, `codex-attest.sh`, `kimi-attest.sh`, `kimi-review-prompt.md`, `ledger-lib.sh`, `resolve-pinned-codex.sh`, `verify-codex-tree.mjs`)
  - `.claude/config/skill-invoke-enforced.json`, `.claude/workflow-rules.json`, `.claude/state/.gitkeep`, `codex.pin.json`, `kimi.pin.json`
- **Obsolete Acceptance & Tests (23)**:
  - `scripts/acceptance/hardening_6_framework.sh`
  - `tests/hooks/{test_attest_override,test_codex_attest_ledger_write,test_guard_attest_ledger,test_kimi_review_coverage,test_ledger_lib,test_stop_response_check,test_skill_invoke_check,test_ack_drift,test_pre_commit_state_block}.py`
  - `tests/hooks/{test-pre-commit-diff-scan,test-pre-edit-trust-boundary-hint,test-session-start,test-stop-response-check,test-user-prompt-skill-reminder}.sh`
  - `tests/scripts/{test-codex-attest.sh,test-resolve-pinned-codex.sh,test-verify-codex-tree.mjs}`
  - `tools/{test-attest-exit-codes.sh,test-verdict-extraction.sh}`
  - `tests/workflow-rules/{test-codeowners-coverage.sh,test-trust-boundary-coverage.sh}`
  - `tests/settings/test-deny-minimal.sh`

### 3.2 Retain & Simplify — Categories C & D
- **`.claude/hooks/guard-env-read.sh` + `tests/hooks/test_guard_env_read.py`**: Retained unchanged for fail-closed `.env*` secret protection (allowing `.env.example`/`.sample`/`.template`/`.dist`).
- **`.claude/settings.json`**:
  - Remove legacy allows (`codex-companion.mjs`, `codex-attest.sh`, `kimi-attest.sh`) and legacy denies (`codex-companion.mjs`, `.claude/scripts/**`, `.claude/workflow-rules.json`, `codex.pin.json`, `kimi.pin.json`, `*attest-override.sh*`, `*ack-drift.sh*`).
  - **Retain existing Category C rules**: secret `Read`/`Edit`/`Write`/`Bash` denies, `git show`/`diff`/`grep`/`cat-file -p`/`ls-files -s`/`hash-object` secret-exfiltration denies, GitHub API write/admin/HTTP/shell-escape denies, destructive `ask` confirmations, static `git push origin main/master` denies, existing self-tamper denies (`Edit/Write(.claude/hooks/**)`, `Edit/Write(.claude/state/**)`, `Edit/Write(.github/workflows/**)`, `Edit/Write(.github/CODEOWNERS)`, `Edit/Write(CLAUDE.md)`, `Write/Edit(~/.claude/plugins/cache/openai-codex/**)`, `Bash(* >> .claude/state*)`, `Bash(* >> .claude/hooks*)`, `Bash(* >> .github/workflows*)`, `Bash(tee/sed -i/rm/chmod * .claude/*)`, `Bash(*.claude/state*)`).
  - **Add new self-tamper denies**: `Edit(AGENTS.md)` and `Write(AGENTS.md)` (asserted in both `tests/settings/test-deny-final.sh` and `tests/hooks/test_settings_json_shape.py`).
  - Wire ONLY `guard-env-read.sh` on `PreToolUse` (`Read`, `Edit`, `Write`); remove `SessionStart`, `UserPromptSubmit`, `Stop`, and `Bash`/`pre-edit-trust-boundary-hint.sh` hooks.
- **`.gitignore`**: Keep `.claude/state/` ignored (`# Preserve local Claude state ignored` + `.claude/state/`) without `.claude/state/.gitkeep`.
- **Root `AGENTS.md` & `CLAUDE.md`**: Create `AGENTS.md` for native Antigravity discovery of project-specific invariants (Chinese non-coder module acceptance checklist, explicit confirmation before destructive/memory cleanup, 3-hat PR template/signoff, frozen contracts M0.1/M0.4/M0.5, global `GEMINI.md` + `review-routing` governance); simplify `CLAUDE.md` to mirror it with zero legacy Codex/Skill-gate rules.
- **`.github/CODEOWNERS` & `.github/workflows/codeowners-config-check.yml`**:
  - Update `.github/CODEOWNERS`: remove `/codex.pin.json`, add `/AGENTS.md @agateuu1234-bit`, update header comment (removing `.claude/workflow-rules.json`).
  - Keep `codeowners-config-check` running `backend/tests/test_backend_tests_workflow_runs_on_every_pr.py` and `bash tests/scripts/governance/run-all.sh` unconditionally as two separate single-command steps on every PR.
  - Replace the `workflow-rules.json` read in the scoped `CODEOWNERS` step with a self-contained required-glob list preserving **all 16 remaining globs from `origin/main:.claude/workflow-rules.json` plus `AGENTS.md`** (17 total: `.claude/**`, `.github/**`, `CLAUDE.md`, `AGENTS.md`, `docs/governance/**`, `docs/superpowers/specs/**`, `docs/superpowers/plans/**`, `kline_trainer_modules*.md`, `kline_trainer_plan*.md`, `modules/**`, `plan/**`, `scripts/**`, `Makefile`, `Fastfile`, `fastlane/**`, `**/*.podspec`, `**/Dockerfile`) so zero `CODEOWNERS` coverage is lost. Scope trigger watches `.github/CODEOWNERS` and `.github/workflows/codeowners-config-check.yml`.
- **Active Templates**:
  - Update `docs/governance/{adversarial-review-template,signing-rules,wave1-plan-template}.md` to reference global `review-routing` while preserving `按阶段评审策略` in `adversarial-review-template.md` (asserted by `plan_1_m0_1_db_schema.sh:29`).
- **Exception in `scripts/acceptance/plan_0a_toolchain.sh`**:
  - Simplify lines 43–68 to remove checks for the retired `/branches/main/protection` endpoint, deleted `guard-git-push.sh`, and removed `codex-companion.mjs` allow rule; replace them with checks for `AGENTS.md`, `guard-env-read.sh` existence/executable/settings wiring, and retained `gh api NOT in allow` / `push-to-main in deny` controls.
  - Note: **The remaining 17 product `scripts/acceptance/plan_*.sh` scripts** (excluding simplified `plan_0a_toolchain.sh` and deleted `hardening_6_framework.sh`) remain **completely untouched**.
- **Retained Security Tests**: Simplify `tests/hooks/conftest.py`, `tests/hooks/test_settings_json_shape.py`, and `tests/settings/test-deny-final.sh` to match the retained Category C controls (including `Edit/Write(AGENTS.md)`) and assert absence of retired hooks/scripts/hooks lifecycle groups.
- **Preserved Untouched**: `scripts/governance/*`, `tests/scripts/governance/*`, `tests/scripts/test-check-p1-apperror-gate.sh`, `tools/check_spec_consistency.py`, `docs/governance/2026-*`, `docs/governance/m01-*`, `m04-*`, `m05-*`, `docs/superpowers/**`, `.github/PULL_REQUEST_TEMPLATE.md`, and all 6 product CI workflows (`app-build.yml`, `catalyst-build.yml`, `backend-tests.yml`, `openapi-smoke.yml`, `schema-smoke.yml`, `swift-contracts-smoke.yml`).

---

## 4. H6 Assertion-by-Assertion Coverage Mapping

Every assertion inside `scripts/acceptance/hardening_6_framework.sh` (triggered only when H6/hook/settings/workflow-rules files changed on `ubuntu-latest`) maps as follows:

| H6 Assertion / Sub-Check | Nature | Retained Equivalent in Clean Minimal Architecture |
|---|---|---|
| `file: config/new hook`, `gitignore: state dir/drift log`, `config: 14 skill`, `legal_next_set 13 keys`, `codex entry exists`, `settings: skill-invoke-check wired`, `rules: enforcement_mode`, `final: L1/L3`, `test_stop_response_check.py` (78), `test_skill_invoke_check.py` (32) | **Category A** (procedural H6 state machine) | **Intentionally retired** — no procedural hook state machine remains. |
| `plan_1_m0_1_db_schema.sh`: `tests/test_schema.py` (PostgreSQL AST) | **Category D** (Product DB schema) | Covered on **every PR** (no `paths:` filter) by required `backend-tests.yml` (`backend pytest (full suite)`), which runs full `backend/tests/` including `test_schema.py`. |
| `plan_1_m0_1_db_schema.sh`: `test_training_set_schema.sh`, `test_app_schema.sh` | **Category D** (SQLite DDL smoke) | Covered on SQL/schema PRs and `main` pushes by `schema-smoke.yml` (`sqlite-runtime-smoke`), plus standalone `plan_1_m0_1_db_schema.sh` retained intact in `scripts/acceptance/` and executed in local verification. |
| `plan_1_m0_1_db_schema.sh`: `grep -q '按阶段评审策略' docs/governance/adversarial-review-template.md` | **Doc check** | Template heading preserved; standalone `plan_1_m0_1_db_schema.sh` remains runnable. |
| `plan_1f_m0_1_schema_versioning.sh` -> `plan_1b_m0_2_rest_api.sh` (`tests/test_openapi.py` >= 11 invariants) | **Category D** (OpenAPI contract) | Covered on **every PR** by required `backend-tests.yml` (`backend pytest (full suite)`) AND on OpenAPI PRs by `openapi-smoke.yml`. |
| `plan_1f_m0_1_schema_versioning.sh` -> `plan_1c_m0_3_swift_contracts.sh` (`swift test` + `ModelsTests`/`AppStateTests`/`RESTDTOsTests`/`AppErrorTests` + `content_hash` alignment) | **Category D** (Swift contracts) | Note: `hardening_6_gate.yml` ran on `ubuntu-latest`, where `plan_1c` **skipped `swift test`** (`uname -s != Darwin`). Real execution runs on **every PR** via required `catalyst-build.yml` (`Mac Catalyst build-for-testing on macos-15`, running `xcodebuild test` against `KlineTrainerContractsTests` including `AppErrorTests` and `RESTDTOsTests`), plus host `swift test` in `swift-contracts-smoke.yml` (`macos-15`) when `ios/**` changes, plus `backend/tests/test_schema.py` & `test_openapi.py` checking `content_hash` on every PR. |
| `plan_1f_m0_1_schema_versioning.sh`: frozen `m01-schema-versioning-contract.md` H2/table grep & `m04-apperror-translation-gate.md` `Plan 3 P1` grep | **Static frozen-doc grep** | Non-CI milestone doc invariants previously triggered only when `.claude/*` changed (never on doc edits). Both `m01-*`/`m04-*` docs and standalone `plan_1f_m0_1_schema_versioning.sh` remain intact in `scripts/acceptance/` and run during local verification. |

Result: **Zero live product CI test coverage is lost**; every genuine Python, SQL, OpenAPI, and Swift contract invariant remains covered by `backend-tests.yml`, `catalyst-build.yml`, `schema-smoke.yml`, `openapi-smoke.yml`, and `swift-contracts-smoke.yml`.

---

## 5. GitHub Ruleset `15660830` Cutover, Solo-Owner Mergeability & State-Checked Rollback

### 5.1 Pre-PUT Observed Live Policy Evidence
Inspected live via `gh api /repos/agateuu1234-bit/kline-trainer/rulesets/15660830` and `/repos/agateuu1234-bit/kline-trainer/rules/branches/main`:
- Ruleset `15660830`: `name="main"`, `target="branch"`, `enforcement="active"`, `conditions.ref_name={"include":["~DEFAULT_BRANCH"],"exclude":[]}`.
- Rules present: `deletion`, `non_fast_forward`, `pull_request`, `required_status_checks`.
- `pull_request` parameters: `required_approving_review_count: 0`, `dismiss_stale_reviews_on_push: false`, `required_reviewers: []`, `require_code_owner_review: false`, `require_last_push_approval: false`, `required_review_thread_resolution: false`, `require_extra_approval_for_unattributed_changes: true`, `allowed_merge_methods: ["merge", "squash", "rebase"]`.
- Current `bypass_actors`: `[{"actor_id": 5, "actor_type": "RepositoryRole", "bypass_mode": "always"}]`.
- Current `required_status_checks` (`strict_required_status_checks_policy: false`, `do_not_enforce_on_create: false`, 8 checks all with `integration_id: 15368`): `branch-protection-config-self-check`, `codeowners-config-check`, `check-bootstrap-used-once`, `Mac Catalyst build-for-testing on macos-15`, `acceptance`, `collect`, `iOS app build-for-running on macos-15`, `backend pytest (full suite)`.
- Live in-flight PR #212 (`OPEN`, `drawing/p1c-4-trendline`): `mergeable: MERGEABLE`, `mergeStateStatus: CLEAN`, with `SUCCESS` on all 4 retained checks (`backend pytest (full suite)`, `Mac Catalyst build-for-testing on macos-15`, `iOS app build-for-running on macos-15`, `codeowners-config-check`) and `swift test on macos-15`.

### 5.2 Exact Expected Semantic Diff & Solo-Owner Mergeability
- **Remove 4 obsolete checks from `required_status_checks`**: `collect`, `acceptance`, `check-bootstrap-used-once`, `branch-protection-config-self-check`.
- **Retain 4 required checks (`integration_id: 15368`)**:
  - `Mac Catalyst build-for-testing on macos-15`
  - `iOS app build-for-running on macos-15`
  - `backend pytest (full suite)`
  - `codeowners-config-check`
  *(Includes all 3 canonical contexts verified by `scripts/governance/verify-required-checks.sh` plus `codeowners-config-check`.)*
- **Remove administrator bypass**: Change `bypass_actors` to `[]`.
- **Why solo-owner mergeability holds without third-party approvals**:
  - `required_approving_review_count` is `0`, `require_code_owner_review` is `false`, `require_last_push_approval` is `false`, and `required_reviewers` is `[]`.
  - `require_extra_approval_for_unattributed_changes` (`true`) only requires PR commits to be attributed to the GitHub user account (`user.email` matching `@agateuu1234-bit`), which is standard for commits pushed from the owner's configured environment.
  - Because `verify-required-checks.sh` enforces `non_admin_bypass == []`, `bypass_actors: []` passes `verify-required-checks.sh --mode assert`.
  - In-flight PR #212 already produces all 4 retained checks, so removing the 4 retired checks does not stall PR #212.
- **Preserved untouched**: Tag Ruleset `16543330` (`wave0-frozen-protected`).

### 5.3 Pre-PUT Checks, Cutover & State-Checked Recovery
1. Complete all repo edits, local verification, and L3 Pre-PR review (`VERDICT: PASS`) **before** touching Ruleset `15660830`.
2. Immediately before PUT, re-fetch `rulesets/15660830` and `rules/branches/main`, assert live state matches the expected 8 checks + 1 admin bypass actor + all `pull_request` approval parameters, and write recoverable `before`, normalized `rollback`, and `desired` PUT payloads to scratch artifacts.
3. Execute `gh api -X PUT /repos/agateuu1234-bit/kline-trainer/rulesets/15660830 --input <desired-payload>`.
4. Re-read live `rulesets/15660830` + `rules/branches/main`, run Python semantic deep-diff confirming ONLY the 4 context removals and `bypass_actors: []`, and run `bash scripts/governance/verify-required-checks.sh --mode assert`.
5. **State-checked rollback on PUT failure or post-PUT drift** (mirroring `scripts/governance/admin-configure-required-checks.sh`):
   - Before any rollback write, re-read live `rulesets/15660830`:
     - If live state already matches `desired` unexpectedly or matches `before` unchanged: do not blindly overwrite; verify/report cleanly.
     - If unexpected concurrent modification occurred (unknown rules, checks, or `bypass_actors` outside `{before, desired}`): **abort without writing** and alert owner for manual UI recovery rather than clobbering concurrent changes.
     - Only if live state is a partial/corrupted mutation caused by this PUT (`actual != desired` and no external concurrent change) does owner-operated rollback apply `<rollback-payload>`.
6. **Recovery if PUT succeeds (`bypass_actors: []`) and the cutover PR is blocked**:
   - Inspect `gh pr view --json mergeable,mergeStateStatus,statusCheckRollup`. If blocked by a failing retained check or commit attribution (`require_extra_approval_for_unattributed_changes`), fix the check or amend commit author attribution on the PR branch and re-run review/CI; if GitHub configuration itself blocks solo-owner merge unexpectedly, the repository owner adjusts `pull_request` parameters or `bypass_actors` directly in GitHub Settings → Rules.
   - **Invariant**: If workflow deletion commits have already merged to `main`, never restore `collect`, `acceptance`, `check-bootstrap-used-once`, or `branch-protection-config-self-check` into `required_status_checks` unless their producing workflows are restored first.
7. Push branch, open PR with full review records tied to `FINAL_SHA`, confirm all 4 required checks pass green and PR is `MERGEABLE` / `CLEAN`.
8. After merge only, delete obsolete `codex-review` Environment and unused `OPENAI_API_KEY` secret.
