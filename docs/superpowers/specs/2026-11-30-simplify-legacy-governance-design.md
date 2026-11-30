# Clean Minimal Governance Simplification Design Spec

- **Date**: 2026-11-30
- **Branch**: `chore/simplify-legacy-governance` (branched from `origin/main` @ `bcbe6a1b79b13f2dff2b82a9b643cbe70f86a41f`)
- **Risk Tier**: `L3` (modifies GitHub Ruleset `15660830`, CI workflows, `.claude/settings.json`, and security hooks)
- **Supersedes**: `chore/retire-legacy-ai-review-infra` @ `f6edaf1f5683c4dafb95ae7bbd1dd083c957a1df` (preserved untouched with its historical `BLOCKED` `8 / 8 / 8` Pre-PR record)

---

## 1. Objective & Governance Shift

Retire obsolete project-specific procedural governance (Superpowers workflow state machines, line-1 `Skill gate:` drift ledgers, local AI review attestation ledgers, paid GitHub Actions Codex review pipelines, and fragile shell-command push/merge parsers) in favor of the Clean Minimal architecture:

1. **Global Governance**: `~/.gemini/config/GEMINI.md`, Superpowers workflows, and `~/.gemini/config/skills/review-routing/` (v1.7.0 via OMP local subscription pools).
2. **Server-Side Repository Protection**: GitHub Ruleset `15660830` (`main`) and Ruleset `16543330` (`wave0-frozen-protected`), removing the administrator bypass actor from `15660830` so normal admin operations also obey PR and required CI protections while preserving solo-owner mergeability (`required_approving_review_count: 0`, `require_code_owner_review: false`).
3. **Deterministic CI**: Only genuine product build/test/schema/OpenAPI/Swift-contracts checks and offline CI-invariant + `CODEOWNERS` validation (`codeowners-config-check`).
4. **Minimal Local Secret & Destructive-Command Backstop**: Retain `.claude/hooks/guard-env-read.sh` and Category C secret/destructive/main-push rules in `.claude/settings.json` for Claude Code sessions without any workflow state machines or custom shell parsers.
5. **Cross-Agent Discoverability**: Add root `AGENTS.md` for native Antigravity discovery of project-specific invariants and simplify `CLAUDE.md` to match.

---

## 2. Prior Migration Disposition (`chore/retire-legacy-ai-review-infra@f6edaf1f`)

The prior migration attempted to delete `guard-attest-ledger.sh` while migrating H3-2 drift blocking and `gh pr merge --match-head-commit` into an 818-line custom shell parser inside `guard-git-push.sh`. It terminated as `BLOCKED` at `Rounds: 8 / 8 / 8` after `codex_astra_max` identified 6 Major, 1 Minor, and 2 Suggestion findings. This revised scope explicitly accounts for every finding without carrying over the 818-line parser:

| Prior Round 8 Finding | Affected Mechanism | Disposition Under Clean Minimal Architecture | Verification Required |
|---|---|---|---|
| Major #1 (whole-command parser escapes: `time`, `\\\n`, globs, `gh pr view` false positive) | `guard-git-push.sh` | **Retired**: `guard-git-push.sh` deleted entirely; direct push/force-push/delete on `main` blocked server-side by Ruleset `15660830` (`bypass_actors: []`). | Assert `guard-git-push.sh` absent and Ruleset `15660830` has `bypass_actors: []`. |
| Major #2 (`remote.pushDefault` vs `branch.*.remote` & `remote.*.push` precedence) | `guard-git-push.sh` | **Retired**: `guard-git-push.sh` deleted entirely. | Assert hook deleted. |
| Major #3 (config probe failure collapsed with missing key; inline `-c` / `include.path`) | `guard-git-push.sh` | **Retired**: `guard-git-push.sh` deleted entirely. | Assert hook deleted. |
| Major #4 (`gh pr -R ... merge` flag ordering skips SHA & drift checks) | `guard-git-push.sh` | **Retired**: `guard-git-push.sh` & `--match-head-commit` ledger race guard deleted; GitHub required checks bind directly to PR head SHA. | Assert hook deleted; `.claude/settings.json` retains `ask` on `gh pr merge:*`. |
| Major #5 (drift ledger `-C` path mismatch & `UnicodeDecodeError`) | `guard-git-push.sh`, `stop-response-check.sh` | **Retired**: Both hooks and all H3-2 drift tracking (`ack-drift.sh`) deleted. | Assert both hooks and `ack-drift.sh` deleted. |
| Major #6 (`codex:adversarial-review` still in live transition table / Stop hook reads retired ledger) | `skill-invoke-enforced.json`, `skill-invoke-check.sh`, `hardening_6_framework.sh` | **Retired**: Entire H6 stack (`skill-invoke-check.sh`, `skill-invoke-enforced.json`, `hardening_6_framework.sh`, `hardening_6_gate.yml`) deleted. | Assert H6 files deleted and zero references remain in live CI/hooks. |
| Minor #1 (`guard-git-push.sh` non-blank lines vs `ack-drift.sh` `wc -l`) | `guard-git-push.sh`, `ack-drift.sh` | **Retired**: Both files deleted. | Assert both files deleted. |
| Suggestion #1 (guard matrix not run in PR CI) | `.github/workflows/hardening_6_gate.yml` | **Superseded**: Push/merge/drift guard matrix is retired with the hooks; retained `guard-env-read.sh` and `settings.json` secret rules remain covered by `tests/hooks/`. | Local `pytest tests/hooks/` verified green. |
| Suggestion #2 (supply live redacted `main` ruleset snapshot) | Ruleset `15660830` | **Addressed**: Capture recoverable before/after Ruleset snapshots, exact semantic diff, and `verify-required-checks.sh --mode assert` evidence. | Verified in cutover artifacts and PR body. |

---

## 3. Classification & Scope

### 3.1 Delete — Categories A & B (53 files)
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
- **Obsolete Acceptance & Tests (24 — 23 deletions + `.gitignore` update noted below)**:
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
  - Retain ALL secret `Read`/`Edit`/`Write`/`Bash` denies, `git show`/`diff`/`grep`/`cat-file -p`/`ls-files -s`/`hash-object` secret-exfiltration denies, GitHub API write/admin denies, HTTP/shell-escape denies, destructive `ask` confirmations, static `git push origin main/master` denies, `.claude/hooks/**`/`.claude/state/**`/`.github/**`/`CLAUDE.md`/`AGENTS.md` edit denies, and `Write/Edit(~/.claude/plugins/cache/openai-codex/**)`.
  - Wire ONLY `guard-env-read.sh` on `PreToolUse` (`Read`, `Edit`, `Write`); remove `SessionStart`, `UserPromptSubmit`, `Stop`, and `Bash` hooks.
- **`.gitignore`**: Keep `.claude/state/` ignored without `.claude/state/.gitkeep`.
- **Root `AGENTS.md` & `CLAUDE.md`**: Create `AGENTS.md` for native Antigravity discovery of project-specific invariants (Chinese non-coder module acceptance checklist, explicit confirmation before destructive/memory cleanup, 3-hat PR template/signoff, frozen contracts M0.1/M0.4/M0.5, global `GEMINI.md` + `review-routing` governance); simplify `CLAUDE.md` to mirror it with zero legacy Codex/Skill-gate rules.
- **`.github/CODEOWNERS` & `.github/workflows/codeowners-config-check.yml`**:
  - Remove `/codex.pin.json` from `CODEOWNERS`, add `/AGENTS.md @agateuu1234-bit`, update header comment.
  - Keep `codeowners-config-check` running `backend/tests/test_backend_tests_workflow_runs_on_every_pr.py` and `bash tests/scripts/governance/run-all.sh` unconditionally on every PR; replace the `workflow-rules.json` dependency in the scoped `CODEOWNERS` check step with direct validation of `.github/CODEOWNERS` syntax, canonical owner `@agateuu1234-bit`, and coverage of critical governance/CI paths (`.claude/**`, `.github/**`, `/CLAUDE.md`, `/AGENTS.md`, `docs/governance/**`, `scripts/**`).
- **Active Templates & `scripts/acceptance/plan_0a_toolchain.sh`**:
  - Update `docs/governance/{adversarial-review-template,signing-rules,wave1-plan-template}.md` to reference global `review-routing` while keeping `按阶段评审策略` in `adversarial-review-template.md` (`plan_1_m0_1_db_schema.sh` checks it).
  - Update `plan_0a_toolchain.sh` lines checking retired `.claude` hooks / legacy `/branches/main/protection` to check `AGENTS.md` and `guard-env-read.sh` instead.
- **Retained Security Tests**: Simplify `tests/hooks/conftest.py`, `tests/hooks/test_settings_json_shape.py`, and `tests/settings/test-deny-final.sh` to match the retained Category C controls and assert absence of retired hooks/scripts.
- **Preserved Untouched**: All 18 product `scripts/acceptance/plan_*.sh` scripts, `scripts/governance/*`, `tests/scripts/governance/*`, `tests/scripts/test-check-p1-apperror-gate.sh`, `tools/check_spec_consistency.py`, `docs/governance/2026-*`, `docs/governance/m01-*`, `m04-*`, `m05-*`, `docs/superpowers/**`, `.github/PULL_REQUEST_TEMPLATE.md`, and product CI workflows (`app-build.yml`, `catalyst-build.yml`, `backend-tests.yml`, `openapi-smoke.yml`, `schema-smoke.yml`, `swift-contracts-smoke.yml`).

---

## 4. H6 Product Regression Coverage Verification

`scripts/acceptance/hardening_6_framework.sh` ran two product regression checks inside `hardening_6_gate.yml`:
1. `plan_1_m0_1_db_schema.sh` (`tests/test_schema.py`, `test_training_set_schema.sh`, `test_app_schema.sh`): Already covered independently on every PR by `backend-tests.yml` (which runs the full backend pytest suite including `tests/test_schema.py` without `paths:` filters) and by `schema-smoke.yml` (PostgreSQL 15 + both SQLite schema smoke tests).
2. `plan_1f_m0_1_schema_versioning.sh` (`swift test` in `ios/Contracts` + M0.1/AppError doc/file checks): `swift test` already runs in both `catalyst-build.yml` (`Mac Catalyst build-for-testing on macos-15`, required check) and `swift-contracts-smoke.yml`. Both `plan_1_*.sh` and `plan_1f_*.sh` remain intact in `scripts/acceptance/`.

No product regression coverage is lost by deleting `hardening_6_framework.sh` and `hardening_6_gate.yml`.

---

## 5. GitHub Ruleset `15660830` Cutover & Rollback

### Expected Exact Semantic Diff
- **Remove from `required_status_checks`**: `collect`, `acceptance`, `check-bootstrap-used-once`, `branch-protection-config-self-check`.
- **Retain in `required_status_checks` (all `integration_id: 15368`)**:
  - `Mac Catalyst build-for-testing on macos-15`
  - `iOS app build-for-running on macos-15`
  - `backend pytest (full suite)`
  - `codeowners-config-check`
- **Remove administrator bypass**: Change `bypass_actors` from `[{"actor_id": 5, "actor_type": "RepositoryRole", "bypass_mode": "always"}]` to `[]`.
- **Preserve untouched**:
  - `enforcement: "active"`, `conditions.ref_name.include: ["~DEFAULT_BRANCH"]`, `deletion`, `non_fast_forward`, `pull_request` (`required_approving_review_count: 0`, `require_code_owner_review: false`, `require_extra_approval_for_unattributed_changes: true`, `allowed_merge_methods: ["merge", "squash", "rebase"]`). Because `required_approving_review_count == 0` and `require_code_owner_review == false`, normal solo-owner PR merging works once the 4 required CI checks pass without requiring third-party approval.
  - Note: `scripts/governance/verify-required-checks.sh` checks `non_admin_bypass == []`, so `bypass_actors: []` passes `--mode assert`.
  - Tag Ruleset `16543330` (`wave0-frozen-protected`) remains completely untouched.

### Cutover & Rollback Procedure
1. Complete all repository edits, local tests, and L3 Pre-PR review (`VERDICT: PASS`) **before** touching Ruleset `15660830`.
2. Export recoverable raw GET backup and exact rollback PUT payload (stripping read-only keys) immediately before mutation.
3. Apply `gh api -X PUT /repos/agateuu1234-bit/kline-trainer/rulesets/15660830` with the exact desired payload.
4. Capture live after-state, run Python semantic deep-diff confirming ONLY the 4 context removals and `bypass_actors: []`, and run `bash scripts/governance/verify-required-checks.sh --mode assert`.
5. If PUT or verification fails, immediately execute `gh api -X PUT /repos/agateuu1234-bit/kline-trainer/rulesets/15660830 --input <rollback-payload>` and halt.
6. Push branch, open governance PR, confirm all 4 required checks pass green and PR is mergeable by solo owner.
7. After merge only, delete obsolete `codex-review` Environment and unused `OPENAI_API_KEY` secret.
