# Clean Minimal Governance Simplification Implementation Plan

- **Spec**: `docs/superpowers/specs/2026-11-30-simplify-legacy-governance-design.md` (`VERDICT: PASS` @ `243b2570cb7f442ce6ffd01573085e0cd87be83a`)
- **Branch / Worktree**: `chore/simplify-legacy-governance` in `.dev/worktree/simplify-legacy-governance` (from `origin/main` @ `bcbe6a1b79b13f2dff2b82a9b643cbe70f86a41f`)
- **Superseded Attempt**: `chore/retire-legacy-ai-review-infra` @ `f6edaf1f5683c4dafb95ae7bbd1dd083c957a1df` (preserved untouched, `BLOCKED` 8/8)

---

## Task 1 — Delete Obsolete Category A & B Infrastructure (52 files) & Clean `.gitignore`

1. `git rm` all 52 retired files matching Spec §3.1:
   - Workflows & lock (7): `.github/workflows/{codex-review-collect,codex-review-verify,codex-review-rerun,hardening_6_gate,check-bootstrap-used-once,branch-protection-config-self-check}.yml`, `.github/bootstrap-lock.json`
   - Hooks (9, preserving `.claude/hooks/guard-env-read.sh`): `.claude/hooks/{guard-attest-ledger,guard-git-push,pre-merge-warn,pre-commit-diff-scan,pre-edit-trust-boundary-hint,session-start,user-prompt-skill-reminder,stop-response-check,skill-invoke-check}.sh`
   - Scripts, configs, state placeholder & pins (13): `.claude/scripts/{ack-drift.sh,attest-override.sh,codex-attest.sh,kimi-attest.sh,kimi-review-prompt.md,ledger-lib.sh,resolve-pinned-codex.sh,verify-codex-tree.mjs}`, `.claude/config/skill-invoke-enforced.json`, `.claude/workflow-rules.json`, `.claude/state/.gitkeep`, `codex.pin.json`, `kimi.pin.json`
   - Acceptance & tests (23): `scripts/acceptance/hardening_6_framework.sh`, `tests/hooks/{test_attest_override,test_codex_attest_ledger_write,test_guard_attest_ledger,test_kimi_review_coverage,test_ledger_lib,test_stop_response_check,test_skill_invoke_check,test_ack_drift,test_pre_commit_state_block}.py`, `tests/hooks/{test-pre-commit-diff-scan,test-pre-edit-trust-boundary-hint,test-session-start,test-stop-response-check,test-user-prompt-skill-reminder}.sh`, `tests/scripts/{test-codex-attest.sh,test-resolve-pinned-codex.sh,test-verify-codex-tree.mjs}`, `tools/{test-attest-exit-codes.sh,test-verdict-extraction.sh}`, `tests/workflow-rules/{test-codeowners-coverage.sh,test-trust-boundary-coverage.sh}`, `tests/settings/test-deny-minimal.sh`.
2. Update `.gitignore`: keep `.claude/state/` ignored without `!.claude/state/.gitkeep`, ensuring any existing local `.claude/state/` files stay ignored and uncommitted.

**Verification**: `git status --short` shows clean deletions of all 52 files; `.claude/hooks/guard-env-read.sh` and `tests/hooks/test_guard_env_read.py` remain untouched; `git check-ignore -q .claude/state/test.json` exits `0`.

---

## Task 2 — Cross-Agent Project Guidance (`AGENTS.md` + `CLAUDE.md`) & Active Templates

1. Create root `AGENTS.md` (natively discovered by Antigravity) documenting only concise project-specific guidance and global governance pointers:
   - Global governance reference: `~/.gemini/config/GEMINI.md`, Superpowers workflows, and `~/.gemini/config/skills/review-routing/` (v1.7.0 via OMP, PR-description review records tied to commit SHA; explicitly superseding legacy `codex:adversarial-review` / `.claude/workflow-rules.json` references in frozen historical docs `m01`/`m05`).
   - Project invariants: non-coder-executable Chinese acceptance checklist per module/phase; explicit user checkpoint confirmation before destructive/memory cleanup; 3-hat signoff convention (`.github/PULL_REQUEST_TEMPLATE.md`, `docs/governance/signing-rules.md`); frozen technical contracts (`docs/governance/m01-*`, `m04-*`, `m05-*`).
   - Retained CI checks overview (`Mac Catalyst build-for-testing on macos-15`, `iOS app build-for-running on macos-15`, `backend pytest (full suite)`, `codeowners-config-check`, plus smoke workflows).
2. Simplify `CLAUDE.md`: preserve concise coding principles and project invariants aligned with `AGENTS.md`; remove `codex:adversarial-review`, `codex:rescue`, `Skill gate:` line-1 rule, and `.claude/workflow-rules.json` references.
3. Update active templates while keeping frozen `docs/governance/2026-*`, `m01-*`, `m04-*`, `m05-*`, and `docs/superpowers/**` unmodified:
   - `docs/governance/adversarial-review-template.md`: replace legacy `codex:adversarial-review` / `.claude/workflow-rules.json` wording with global `review-routing`, preserving the exact heading containing `按阶段评审策略` (`plan_1_m0_1_db_schema.sh:29`).
   - `docs/governance/signing-rules.md` and `docs/governance/wave1-plan-template.md`: update `codex:adversarial-review` / `codex-attest.sh` references to global `review-routing`.

**Verification**: Inspect `grep -n '按阶段评审策略' docs/governance/adversarial-review-template.md`; confirm `git diff` touches zero `docs/governance/2026-*` or `docs/governance/m0*` files.

---

## Task 3 — Simplify `.claude/settings.json`

1. `permissions.allow`: remove `Bash(node /Users/maziming/.claude/plugins/cache/openai-codex/codex/1.0.3/scripts/codex-companion.mjs:*)`, `Bash(bash .claude/scripts/codex-attest.sh:*)`, `Bash(.claude/scripts/codex-attest.sh:*)`, `Bash(bash .claude/scripts/kimi-attest.sh:*)`, `Bash(.claude/scripts/kimi-attest.sh:*)`. Retain all dev/git/gh/Write/Edit/Read allows and narrow `git show HEAD*` rules (do NOT add broad `Bash(git show:*)`).
2. `permissions.ask`: retain all 21 destructive/sensitive prompts unchanged (`git push --force`, `git reset --hard`, `rm -rf`, `gh api`, `gh pr merge`, `settings.json` edits, etc.).
3. `permissions.deny`:
   - Remove ONLY the 11 obsolete legacy rules (`Bash(node */codex-companion.mjs*)`, `Edit/Write(.claude/scripts/**)`, `Edit/Write(.claude/workflow-rules.json)`, `Edit/Write(codex.pin.json)`, `Edit/Write(kimi.pin.json)`, `Bash(*attest-override.sh*)`, `Bash(*ack-drift.sh*)`).
   - Add `Edit(AGENTS.md)` and `Write(AGENTS.md)`.
   - Retain all Category C rules verbatim: secret file `Read`/`Edit`/`Write`/`Bash` denies, `git show`/`diff`/`grep`/`cat-file -p`/`ls-files -s`/`hash-object` secret-exfiltration denies, static `git push origin main/master` denies, GitHub write/HTTP/shell-escape denies, `Edit/Write(.claude/hooks/**)`, `Edit/Write(.claude/state/**)`, `Edit/Write(.github/workflows/**)`, `Edit/Write(.github/CODEOWNERS)`, `Edit/Write(CLAUDE.md)`, `Write/Edit(~/.claude/plugins/cache/openai-codex/**)`, `Bash(* >> .claude/state*)`, `Bash(* >> .claude/hooks*)`, `Bash(* >> .github/workflows*)`, `Bash(tee/sed -i/rm/chmod * .claude/*)`, `Bash(*.claude/state*)`.
4. `hooks`: retain ONLY `PreToolUse` entries matching `Read`, `Edit`, `Write` calling `bash .claude/hooks/guard-env-read.sh` (`timeout: 3`). Remove `SessionStart`, `UserPromptSubmit`, `Stop`, and `Bash` / `pre-edit-trust-boundary-hint.sh` hooks.

**Verification**: `python -m json.tool .claude/settings.json > /dev/null` exits 0; `tests/hooks/test_settings_json_shape.py` and `tests/settings/test-deny-final.sh` pass.

---

## Task 4 — Decouple `.github/CODEOWNERS` & `.github/workflows/codeowners-config-check.yml`

1. Update `.github/CODEOWNERS`: replace the `.claude/workflow-rules.json` header note, remove `/codex.pin.json`, add `/AGENTS.md @agateuu1234-bit`, preserve all remaining paths mapped to `@agateuu1234-bit`.
2. Update `.github/workflows/codeowners-config-check.yml` while preserving:
   - Exact workflow/job context name `codeowners-config-check` (matching Ruleset `15660830`).
   - Always-run (no `paths:` filter) single-command step `python -m pytest backend/tests/test_backend_tests_workflow_runs_on_every_pr.py -q`.
   - Always-run (no `paths:` filter) single-command step `bash tests/scripts/governance/run-all.sh`.
   - Scoped check triggering on `.github/CODEOWNERS` or `.github/workflows/codeowners-config-check.yml`, using a self-contained Python validator that:
     - Checks canonical owner `@agateuu1234-bit` and `.github/CODEOWNERS` syntax.
     - Validates last-match ownership for **all 17 required globs** (`.claude/**`, `.github/**`, `CLAUDE.md`, `AGENTS.md`, `docs/governance/**`, `docs/superpowers/specs/**`, `docs/superpowers/plans/**`, `kline_trainer_modules*.md`, `kline_trainer_plan*.md`, `modules/**`, `plan/**`, `scripts/**`, `Makefile`, `Fastfile`, `fastlane/**`, `**/*.podspec`, `**/Dockerfile`).
     - Runs **anti-shadowing probes** across concrete critical files (`.claude/settings.json`, `.claude/hooks/guard-env-read.sh`, `.github/CODEOWNERS`, `.github/workflows/app-build.yml`, `.github/workflows/backend-tests.yml`, `.github/workflows/catalyst-build.yml`, `.github/workflows/codeowners-config-check.yml`, `CLAUDE.md`, `AGENTS.md`, `docs/governance/signing-rules.md`, `scripts/governance/verify-required-checks.sh`) using GitHub `CODEOWNERS` last-match rules (supporting directory/trailing-slash/glob matching) so any overriding rule that drops `@agateuu1234-bit` fails CI.

**Verification**: YAML parse passes; run the validator locally against `.github/CODEOWNERS` (passes) and against a synthetic shadowed `.github/workflows/app-build.yml` override in `/tmp` (must exit 1).

---

## Task 5 — Update `scripts/acceptance/plan_0a_toolchain.sh` & Retained Security Tests

1. Update `scripts/acceptance/plan_0a_toolchain.sh`:
   - Replace lines 42–46 (legacy `/branches/main/protection` `enforce_admins` check) with `AGENTS.md exists` + `AGENTS.md` non-empty check (preserving lines 48–52 `Xcode project exists` and `Package.resolved committed`).
   - Replace lines 54–56 (`guard-git-push` checks) with `guard-env-read.sh` exists, is executable, and is referenced in `.claude/settings.json`.
   - Remove lines 63–65 (`codex-companion.mjs` allow check) and replace with asserting `codex-companion.mjs` / `codex-attest.sh` are absent from `permissions.allow` (preserving lines 59–61 `gh api NOT in allow` and lines 67–69 `push-to-main in deny list`).
   - Keep the remaining 17 product `scripts/acceptance/plan_*.sh` scripts untouched.
2. Update `tests/hooks/conftest.py`: keep `REPO_ROOT` and `run_hook`; simplify `temp_git_repo` to copy ONLY `.claude/hooks/guard-env-read.sh` and create clean temp git repo without deleted scripts or `codex.pin.json` stubs.
3. Update `tests/hooks/test_settings_json_shape.py`: remove assertions for `codex-attest.sh`, `guard-attest-ledger.sh`, and `ack-drift.sh`; add explicit assertions verifying retired hooks/scripts are absent from `permissions.allow` and `hooks` (and `SessionStart`/`UserPromptSubmit`/`Stop` lifecycle keys are removed), while asserting `Edit(AGENTS.md)`, `Write(AGENTS.md)`, `guard-env-read.sh`, and all Category C secret/exfil rules remain present.
4. Update `tests/settings/test-deny-final.sh`: update `required` list to the retained Category C self-tamper rules plus `Edit(AGENTS.md)` and `Write(AGENTS.md)`, removing assertions for `.claude/scripts/**`, `.claude/workflow-rules.json`, `codex.pin.json`, and `bootstrap-lock.json`.

**Verification**: Run `python -m pytest tests/hooks/ -v` and `bash tests/settings/test-deny-final.sh`.

---

## Task 6 — Full Local Verification, Reference Audit, Footprint & Commit

Run with `PATH="/Users/maziming/Coding/Prj_Kline trainer/.venv/bin:$PATH"`:
1. JSON/YAML syntax validation on `.claude/settings.json` and all retained `.github/workflows/*.yml`.
2. `python -m pytest tests/hooks/ -v`
3. `python -m pytest backend/tests/test_backend_tests_workflow_runs_on_every_pr.py -v`
4. `bash tests/scripts/governance/run-all.sh`
5. `bash tests/settings/test-deny-final.sh`
6. `bash tests/scripts/test-check-p1-apperror-gate.sh`
7. Standalone `CODEOWNERS` positive + negative anti-shadowing check.
8. `bash scripts/acceptance/plan_1_m0_1_db_schema.sh` (`PLAN 1 PASS`) and `bash scripts/acceptance/plan_1f_m0_1_schema_versioning.sh` (`PLAN 1f PASS`).
9. Audit grep for retired tokens (`OPENAI_API_KEY`, `codex-attest`, `kimi-attest`, `attest-ledger`, `skill-invoke-check`, `stop-response-check`, `hardening_6`, `workflow-rules.json`, `guard-git-push`, `guard-attest-ledger`, `codex.pin.json`, `kimi.pin.json`, `ack-drift`) across `.github/`, `.claude/`, `scripts/`, `tools/`, `tests/`, `AGENTS.md`, `CLAUDE.md` — confirm zero executable references remain (only untouched historical comment in `backend-tests.yml:14`).
10. Record before/after code footprint and commit (`FINAL_SHA`).

---

## Task 7 — Mandatory L3 Pre-PR Review & Late State-Checked Cutover

1. Complete **L3 Pre-PR Review** via OMP (`review-routing` v1.7.0, 3-round soft / 6-round hard limit) against full diff `origin/main..$FINAL_SHA`, live Ruleset `15660830` + `rules/branches/main` state, PR #212 attribution (`701aaecf`), preserved `f6edaf1f` record, and local verification results until valid `VERDICT: PASS`.
2. Export recoverable `before`, normalized `rollback-payload`, and normalized `desired-payload` to scratch artifacts; verify live `rulesets/15660830`, `rules/branches/main`, `verify-required-checks.sh --mode preflight`, and PR #212 (`701aaecf`) before PUT.
3. Execute `gh api -X PUT /repos/agateuu1234-bit/kline-trainer/rulesets/15660830 --input ...`.
4. Verify **both** normalized live `rulesets/15660830 == normalized desired` (including `bypass_actors: []` and all `integration_id: 15368`) AND live `rules/branches/main` exposes the exact 4 required checks and preserved rules, plus run `bash scripts/governance/verify-required-checks.sh --mode assert`. Follow §5.3 state-checked recovery on any GET/PUT/diff mismatch (never blindly write `rollback` over unknown/divergent live state).
5. Push branch and create governance PR with complete inventory, footprint delta, H6 coverage proof, Ruleset semantic diff, `chore/retire-legacy-ai-review-infra@f6edaf1f` (`BLOCKED` 8/8) cross-reference, atomic expected-head merge instruction (`gh pr merge <num> --match-head-commit <FINAL_SHA>`), and all 3 Spec/Plan/Pre-PR review records tied to `FINAL_SHA`.
6. Verify all 4 required checks pass green on `FINAL_SHA`, commit attribution holds, BOTH the governance PR and PR #212 (`701aaecf` or refreshed evidence) show `MERGEABLE` / `CLEAN` under `bypass_actors: []`, Tag Ruleset `16543330` is untouched, global v1.7.0 SHA-256s are unchanged, and `codex-review` Environment / `OPENAI_API_KEY` remain untouched until post-merge cleanup.
