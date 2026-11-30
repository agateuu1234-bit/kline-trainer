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
3. **Deterministic CI**: Only genuine product build/test/schema/OpenAPI/Swift-contracts checks and offline CI-invariant + anti-shadowing `CODEOWNERS` validation (`codeowners-config-check`).
4. **Minimal Local Secret & Destructive-Command Backstop**: Retain `.claude/hooks/guard-env-read.sh` and Category C secret/destructive/main-push rules in `.claude/settings.json` for Claude Code sessions without any workflow state machines or custom shell parsers.
5. **Cross-Agent Discoverability**: Add root `AGENTS.md` for native Antigravity discovery of project-specific invariants and simplify `CLAUDE.md` to match.

---

## 2. Prior Migration Disposition (`chore/retire-legacy-ai-review-infra@f6edaf1f`)

The superseded branch `chore/retire-legacy-ai-review-infra` (HEAD `f6edaf1f5683c4dafb95ae7bbd1dd083c957a1df`, preserved untouched) attempted to delete `guard-attest-ledger.sh` while migrating H3-2 drift blocking and `gh pr merge --match-head-commit` into an 818-line custom shell parser inside `guard-git-push.sh`. It terminated cleanly as `BLOCKED` at `Rounds: 8 / 8 / 8` after `codex_astra_max` identified 6 Major, 1 Minor, and 2 Suggestion findings.

**Control-plane distinction (CI status vs. independent AI review)**: GitHub required CI status checks prove deterministic build, test, schema, and CI-configuration integrity for the PR head commit SHA on GitHub. They do **not** prove that the merged head SHA was independently AI-reviewed. Under Review Routing v1.7.0, independent Spec/Plan/Pre-PR reviews are executed locally via OMP and recorded in the PR description tied to the reviewed commit SHA (`FINAL_SHA`); at merge time, the owner must enforce an atomic server-enforced expected-head check against `FINAL_SHA` (`gh pr merge <num> --match-head-commit <FINAL_SHA>` or GitHub REST merge API with `"sha": "<FINAL_SHA>"`) so later pushes cannot silently replace the reviewed commit before merge.

| Prior Round 8 Finding | Affected Mechanism | Disposition Under Clean Minimal Architecture | Verification Required |
|---|---|---|---|
| Major #1 (whole-command parser escapes: `time`, `\\\n`, globs, `gh pr view` false positive) | `guard-git-push.sh` | **Retired**: `guard-git-push.sh` deleted entirely; direct push/force-push/delete on `main` blocked server-side by Ruleset `15660830` (`bypass_actors: []`). | Assert `guard-git-push.sh` absent and Ruleset `15660830` has `bypass_actors: []`. |
| Major #2 (`remote.pushDefault` vs `branch.*.remote` & `remote.*.push` precedence) | `guard-git-push.sh` | **Retired**: `guard-git-push.sh` deleted entirely. | Assert hook deleted. |
| Major #3 (config probe failure collapsed with missing key; inline `-c` / `include.path`) | `guard-git-push.sh` | **Retired**: `guard-git-push.sh` deleted entirely. | Assert hook deleted. |
| Major #4 (`gh pr -R ... merge` flag ordering skips SHA & drift checks) | `guard-git-push.sh` | **Retired**: `guard-git-push.sh` and local-ledger `--match-head-commit` parser deleted; server-side required checks bind to PR head SHA, `.claude/settings.json` retains `ask` on `gh pr merge:*`, PR body binds Pre-PR review to `FINAL_SHA`, and merge verifies head SHA == `FINAL_SHA`. | Assert hook deleted; `.claude/settings.json` retains `ask` on `gh pr merge:*`; PR body records `FINAL_SHA`. |
| Major #5 (drift ledger `-C` path mismatch & `UnicodeDecodeError`) | `guard-git-push.sh`, `stop-response-check.sh` | **Retired**: Both hooks and all H3-2 drift tracking (`ack-drift.sh`) deleted. | Assert both hooks and `ack-drift.sh` deleted. |
| Major #6 (`codex:adversarial-review` still in live transition table / Stop hook reads retired ledger) | `skill-invoke-enforced.json`, `skill-invoke-check.sh`, `hardening_6_framework.sh` | **Retired**: Entire H6 stack (`skill-invoke-check.sh`, `skill-invoke-enforced.json`, `hardening_6_framework.sh`, `hardening_6_gate.yml`) deleted. | Assert H6 files deleted and zero executable references remain in live CI/hooks (noting untouched `backend-tests.yml:14` retains only a non-executable historical comment mentioning `hardening_6_gate.yml`). |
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
  - Replace the `workflow-rules.json` read in the scoped `CODEOWNERS` step with a self-contained validator preserving **all 16 remaining globs from `origin/main:.claude/workflow-rules.json` plus `AGENTS.md`** (17 total: `.claude/**`, `.github/**`, `CLAUDE.md`, `AGENTS.md`, `docs/governance/**`, `docs/superpowers/specs/**`, `docs/superpowers/plans/**`, `kline_trainer_modules*.md`, `kline_trainer_plan*.md`, `modules/**`, `plan/**`, `scripts/**`, `Makefile`, `Fastfile`, `fastlane/**`, `**/*.podspec`, `**/Dockerfile`) **AND** adding an anti-shadowing check over concrete critical files (`.claude/settings.json`, `.claude/hooks/guard-env-read.sh`, `.github/CODEOWNERS`, `.github/workflows/app-build.yml`, `.github/workflows/backend-tests.yml`, `.github/workflows/catalyst-build.yml`, `.github/workflows/codeowners-config-check.yml`, `CLAUDE.md`, `AGENTS.md`, `docs/governance/signing-rules.md`, `scripts/governance/verify-required-checks.sh`) using GitHub `CODEOWNERS` last-match semantics (later rules or catch-all `*` rules that drop `@agateuu1234-bit` fail the check). Scope trigger watches `.github/CODEOWNERS` and `.github/workflows/codeowners-config-check.yml`.
- **Active Templates & Frozen Contracts**:
  - Update `docs/governance/{adversarial-review-template,signing-rules,wave1-plan-template}.md` to reference global `review-routing` while preserving `按阶段评审策略` in `adversarial-review-template.md` (asserted by `plan_1_m0_1_db_schema.sh:29`).
  - **Frozen contract archival note**: `docs/governance/m01-schema-versioning-contract.md` (`L12`, `L152`) and `docs/governance/m05-concurrency-contract.md` (`L17`, `L56`, `L145`, `L223`) contain historical procedural references to `codex:adversarial-review` / `.claude/workflow-rules.json`. Those frozen product contract files stay **physically unmodified** per milestone freeze; their procedural review-tool references are explicitly superseded by `AGENTS.md` and global `review-routing`.
- **Exception in `scripts/acceptance/plan_0a_toolchain.sh`**:
  - Replace ONLY the three obsolete checks:
    - Lines 42–46 (`enforce_admins enabled` probing legacy `/branches/main/protection` endpoint) → replace with `AGENTS.md` existence check + live Ruleset `15660830` check or offline `guard-env-read.sh` validation (avoiding broken legacy API).
    - Lines 54–56 (`guard-git-push hook exists/executable/settings.json`) → replace with `guard-env-read.sh` existence, executable bit, and `.claude/settings.json` hook check.
    - Lines 63–65 (`codex-companion pinned path in allow`) → remove (replaced by verifying `codex-companion.mjs` / `codex-attest.sh` are NOT in `permissions.allow`).
  - Explicitly preserve lines 48–52 (`Xcode project exists`, `Package.resolved committed`) and lines 59–61 & 67–69 (`gh api NOT in allow`, `push-to-main in deny list`).
  - **The remaining 17 product `scripts/acceptance/plan_*.sh` scripts** (excluding simplified `plan_0a_toolchain.sh` and deleted `hardening_6_framework.sh`) remain **completely untouched**.
- **Retained Security Tests**: Simplify `tests/hooks/conftest.py`, `tests/hooks/test_settings_json_shape.py`, and `tests/settings/test-deny-final.sh` to match the retained Category C controls (including `Edit/Write(AGENTS.md)`) and assert absence of retired hooks/scripts/lifecycle groups.
- **Preserved Untouched**: `scripts/governance/*`, `tests/scripts/governance/*`, `tests/scripts/test-check-p1-apperror-gate.sh`, `tools/check_spec_consistency.py`, `docs/governance/2026-*`, `docs/governance/m01-*`, `m04-*`, `m05-*`, `docs/superpowers/**`, `.github/PULL_REQUEST_TEMPLATE.md`, and all 6 product CI workflows (`app-build.yml`, `catalyst-build.yml`, `backend-tests.yml`, `openapi-smoke.yml`, `schema-smoke.yml`, `swift-contracts-smoke.yml`).

---

## 4. H6 Assertion-by-Assertion Coverage Mapping

Every assertion inside `scripts/acceptance/hardening_6_framework.sh` (which previously ran only when `.claude/*` / H6 files changed on `ubuntu-latest`) maps as follows:

| H6 Assertion / Nested Check | Nature | Disposition / Retained Equivalent |
|---|---|---|
| `file: config/new hook`, `gitignore: state dir/drift log`, `config: 14 skill`, `legal_next_set 13 keys`, `codex entry exists`, `settings: skill-invoke-check wired`, `rules: enforcement_mode`, `final: L1/L3`, `test_stop_response_check.py` (78), `test_skill_invoke_check.py` (32) | **Category A** (H6 state machine) | **Intentionally retired** — H6 state machine deleted. |
| `plan_1_m0_1_db_schema.sh:31`: `tests/test_schema.py` (PostgreSQL AST) | **Category D** (Runtime test) | Covered on **every PR** (no `paths:` filter) by required `backend-tests.yml` (`backend pytest (full suite)`). |
| `plan_1_m0_1_db_schema.sh:33–35`: `test_training_set_schema.sh`, `test_app_schema.sh` | **Category D** (SQLite DDL smoke) | Covered on SQL/schema PRs and `main` pushes by `schema-smoke.yml` (`sqlite-runtime-smoke`), plus standalone `plan_1_m0_1_db_schema.sh` runnable locally. **Intentionally retired from unrelated `.claude/*` hook/config PR triggers** (H6 previously ran SQLite DDL smoke on `.claude/*` edits only as an incidental side effect of nesting `plan_1`; SQL/schema PRs retain full `schema-smoke.yml` CI coverage). |
| `plan_1_m0_1_db_schema.sh:29`: `grep -q '按阶段评审策略' adversarial-review-template.md` | **Static doc check** | Heading preserved in template; standalone `plan_1_m0_1_db_schema.sh` remains runnable locally; **retired from automatic PR trigger** (alongside H6 removal). |
| `plan_1f` → `plan_1b_m0_2_rest_api.sh:28,34,42`: OpenAPI file checks, `tests/test_openapi.py` (`>=11` floor), `openapi-smoke.yml` YAML parse | **Category D** (`test_openapi.py`) + **Wrapper check** | Full `tests/test_openapi.py` (fail-on-skip) runs on **every PR** via required `backend-tests.yml` and on OpenAPI PRs via `openapi-smoke.yml`. Explicit `>=11` count grep and YAML parse in `plan_1b` remain runnable locally (**retired from H6 PR trigger**; YAML validity also checked by GitHub Actions parser & local verification). |
| `plan_1f` → `plan_1c_m0_3_swift_contracts.sh:27–35,44–58,64`: file existence (`Package.swift`, 4 sources, 3 tests, fixture, CI yaml), `swift test`, `swift-contracts-smoke.yml` YAML parse, literal 3-file `[0-9a-f]{8}` grep | **Category D** (Swift tests & `content_hash`) + **Wrapper check** | On `ubuntu-latest`, `hardening_6_gate.yml` **skipped `swift test`** (`plan_1c:46-53`). Real execution of `ModelsTests`, `AppStateTests`, `RESTDTOsTests`, `AppErrorTests` runs on **every PR** via required `catalyst-build.yml` (`Mac Catalyst build-for-testing on macos-15`), and host `swift test` runs on iOS/Contracts PRs via `swift-contracts-smoke.yml` (`macos-15`). In `content_hash` enforcement across layers: `backend/tests/test_schema.py` asserts PostgreSQL `content_hash` `CHAR(8)`, `NOT NULL`, and constraint `ck_content_hash_crc32_lowercase` (while `schema-smoke.yml` runtime-tests rejecting uppercase `'ABCDEF12'` against PostgreSQL 15), and `test_openapi.py` + `RESTDTOsTests.swift` verify the `[0-9a-f]{8}` contract on every PR. Static file-presence & cross-file grep wrappers remain runnable locally via `plan_1c` (**retired from H6 PR trigger**). |
| `plan_1f_m0_1_schema_versioning.sh:35–111`: frozen `m01`/`m04` doc section/cross-ref greps + static `AppError.swift` enum/method regex counts (`public enum AppError`, 4 Reason enums, 3 extension methods) | **Static doc/source grep** | Runtime behavior of `AppError` is tested on every PR in `catalyst-build.yml` (`AppErrorTests`). Static Markdown/regex structural greps remain runnable locally via standalone `plan_1f` (**retired from H6 PR trigger**). |

Summary: All core build, pytest, PostgreSQL AST/OpenAPI, and Mac Catalyst `KlineTrainerContractsTests` runtime suites continue to execute on **every PR** (`backend-tests.yml`, `catalyst-build.yml`), SQL/OpenAPI/Swift-host smoke workflows remain active on domain-relevant PRs (`schema-smoke.yml`, `openapi-smoke.yml`, `swift-contracts-smoke.yml`), and running SQLite DDL smoke or static doc/file greps on `.claude/*`-only changes is intentionally retired alongside H6 (all standalone `plan_1`/`1b`/`1c`/`1f` scripts stay intact on disk and run during local verification).

---

## 5. GitHub Ruleset `15660830` Cutover, Attribution Proof & State-Checked Rollback

### 5.1 Pre-PUT Observed Live Policy & Attribution Evidence
Inspected live via `gh api`:
- **Ruleset `15660830` (`rulesets/15660830` & `rules/branches/main`)**:
  - `name="main"`, `target="branch"`, `enforcement="active"`, `conditions.ref_name={"include":["~DEFAULT_BRANCH"],"exclude":[]}`.
  - Rules: `deletion`, `non_fast_forward`, `pull_request` (`required_approving_review_count: 0`, `dismiss_stale_reviews_on_push: false`, `required_reviewers: []`, `require_code_owner_review: false`, `require_last_push_approval: false`, `required_review_thread_resolution: false`, `require_extra_approval_for_unattributed_changes: true`, `allowed_merge_methods: ["merge", "squash", "rebase"]`), `required_status_checks` (`strict_required_status_checks_policy: false`, `do_not_enforce_on_create: false`, 8 checks all `integration_id: 15368`: `branch-protection-config-self-check`, `codeowners-config-check`, `check-bootstrap-used-once`, `Mac Catalyst build-for-testing on macos-15`, `acceptance`, `collect`, `iOS app build-for-running on macos-15`, `backend pytest (full suite)`).
  - Current `bypass_actors`: `[{"actor_id": 5, "actor_type": "RepositoryRole", "bypass_mode": "always"}]`.
- **Authenticated solo owner & commit attribution proof**:
  - `gh api /user` → `login: "agateuu1234-bit"`, `id: 273664855`.
  - Live PR #212 (`drawing/p1c-4-trendline`, head SHA `701aaecf6f1ced4080ebaaba8ce5bb25f4cc0cd4`): `user: "agateuu1234-bit"`, ALL 22 commits attributed via GitHub to `author_login: "agateuu1234-bit"` & `committer_login: "agateuu1234-bit"` (`agateuu1234@gmail.com`), and head SHA `701aaecf` already has `COMPLETED / SUCCESS` on all 4 retained checks (`Mac Catalyst build-for-testing on macos-15`, `iOS app build-for-running on macos-15`, `backend pytest (full suite)`, `codeowners-config-check`).
  - Local commits on `chore/simplify-legacy-governance` use that same verified email `Agate Ma <agateuu1234@gmail.com>`.

### 5.2 Exact Expected Semantic Diff & Solo-Owner Mergeability Verification
- **Remove 4 obsolete checks from `required_status_checks`**: `collect`, `acceptance`, `check-bootstrap-used-once`, `branch-protection-config-self-check`.
- **Retain 4 required checks (`integration_id: 15368`)**: `Mac Catalyst build-for-testing on macos-15`, `iOS app build-for-running on macos-15`, `backend pytest (full suite)`, `codeowners-config-check`.
- **Remove administrator bypass**: Change `bypass_actors` to `[]`.
- **Preserved untouched**: Tag Ruleset `16543330` (`wave0-frozen-protected`).
- **Pre- & Post-PUT verification sequence** (following the constraint to modify Ruleset `15660830` as late as practical before PR creation, while validating solo-owner mergeability empirically under `bypass_actors: []`):
  1. **Pre-PUT**: Confirm PR #212 head SHA equals `701aaecf6f1ced4080ebaaba8ce5bb25f4cc0cd4` with attribution + exact-head checks (if PR #212's head changes before cutover, refresh commit attribution & exact-head check-runs first), verify local `chore/simplify-legacy-governance` commits match `agateuu1234@gmail.com`, and verify `verify-required-checks.sh` passes `--mode preflight`.
  2. **PUT**: Update Ruleset `15660830` removing ONLY the 4 obsolete checks and setting `bypass_actors: []`.
  3. **Post-PUT Both-Endpoint Verification**: Re-read **both** live `rulesets/15660830` and live `rules/branches/main`; normalize `rulesets/15660830` (stripping read-only fields to `PUT_FIELDS`: `name`, `target`, `enforcement`, `conditions`, `rules`, `bypass_actors`) and verify exact equality with normalized `desired` (ONLY the 4 retired checks removed, `bypass_actors: []`, all 4 retained checks with `integration_id: 15368`, all `pull_request`/`deletion`/`non_fast_forward` parameters intact) **AND** verify `rules/branches/main` exposes the exact same 4 required checks and preserved rules. Also run `bash scripts/governance/verify-required-checks.sh --mode assert` as a supplementary canonical check (noting it checks only 3 contexts and tolerates admin bypass, so the normalized both-endpoint check is authoritative).
  4. **Post-PR & Atomic Merge Proof**: Push branch, open the governance PR, verify GitHub commit attribution (`author.login`/`committer.login` on exact PR head `FINAL_SHA`), wait for all 4 retained checks green on `FINAL_SHA`, and verify **both** the governance PR (at `FINAL_SHA`) and PR #212 (explicitly bound to `701aaecf6f1ced4080ebaaba8ce5bb25f4cc0cd4`, or refreshed head/attribution/check evidence if PR #212 moved) show `mergeable: true` / `mergeStateStatus: CLEAN` **under `bypass_actors: []`**. At merge time, the owner enforces an atomic server-enforced expected-head check (`gh pr merge <num> --match-head-commit <FINAL_SHA>` or GitHub REST merge API with `"sha": "<FINAL_SHA>"`).

### 5.3 State-Checked Recovery & Concurrent-Modification Safeguards
1. Immediately before PUT, save raw `before` GET JSON and normalized `rollback` / `desired` PUT payloads (stripped to `PUT_FIELDS`) to scratch artifacts.
2. **State-checked response to PUT error or post-PUT mismatch** (mirroring `scripts/governance/admin-configure-required-checks.sh:119–139`):
   - **Never blindly write `rollback` after an ambiguous/partial error**. First re-read both live `rulesets/15660830` and live `rules/branches/main`:
     - If **either** GET (`rulesets/15660830` or `rules/branches/main`) fails: **halt immediately without writing** and report specifically which endpoint failed so operator knows which live evidence is unavailable.
     - Normalize live `rulesets/15660830` (`PUT_FIELDS`) and compare against normalized `before` and normalized `desired`, **AND** verify effective rules on `rules/branches/main` (note: `rules/branches/main` exposes effective `deletion`/`non_fast_forward`/`pull_request`/`required_status_checks`, not `bypass_actors`, so `bypass_actors: []` is verified on `rulesets/15660830` while the effective rules and exact contexts are verified on `rules/branches/main`):
       - If normalized live `rulesets/15660830 == normalized before` AND `rules/branches/main` matches the effective 8-check `before` rules: no mutation occurred; halt cleanly and report error.
       - If normalized live `rulesets/15660830 == normalized desired` (including `bypass_actors: []`) AND `rules/branches/main` exposes the exact 4 effective required checks and preserved `pull_request`/`deletion`/`non_fast_forward` rules: PUT succeeded; proceed with verification.
       - If normalized live `rulesets/15660830` differs from both `normalized before` and `normalized desired`, OR if `rules/branches/main` disagrees with the expected effective rules (indistinguishable from partial PUT vs. concurrent modification): **halt immediately without writing**, print full normalized diff + effective-rule mismatch, and require fresh live inspection plus explicit owner-operated recovery rather than risking overwriting concurrent changes.
3. **Recovery if PUT succeeds (`bypass_actors: []`) and the cutover PR is blocked**:
   - Inspect `gh pr view --json mergeable,mergeStateStatus,headRefOid,statusCheckRollup` and commit attribution. Fix any failing CI check or commit attribution on the PR branch (and re-run review/CI if code changes), or have the owner adjust Ruleset `15660830` via GitHub Settings/API.
   - **Invariant**: Once workflow deletion commits merge to `main`, never restore `collect`, `acceptance`, `check-bootstrap-used-once`, or `branch-protection-config-self-check` into `required_status_checks` unless their producing workflows are restored first.
4. **Post-merge cleanup** (after PR merges only): delete obsolete `codex-review` Environment and unused `OPENAI_API_KEY` secret.

---

## 6. Spec Review Record (`review-routing` v1.7.0, L3)

- **Reviewed SHA**: `243b2570cb7f442ce6ffd01573085e0cd87be83a`
- **Outcome**: `VERDICT: PASS`
- **Reviewer**: `codex_sol_high` (`openai-codex/gpt-6.2-sol`, `high`, `api=openai-codex-responses`, `stopReason=stop`, `reasoningTokens=142`, `OMP_EXIT=0`, `STDERR_BYTES=0`)
- **Rounds Consumed**: `5 / 3 / 6` (evidence-based soft-limit extensions from 3 → 4 → 5 after narrowing Round 1–4 findings on solo-owner attribution/atomic merge, state-checked both-endpoint recovery, H6 assertion-by-assertion mapping, `CODEOWNERS` anti-shadowing probes, and exact `plan_0a_toolchain.sh` ranges).

