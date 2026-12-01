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

1. Create root `AGENTS.md` (natively discovered by Antigravity) documenting concise project-specific guidance and global governance pointers:
   - Global governance reference: `~/.gemini/config/GEMINI.md`, Superpowers workflows, and `~/.gemini/config/skills/review-routing/` (v1.7.0 via OMP, PR-description review records tied to `FINAL_SHA` with atomic `--match-head-commit`; using a generic note that any legacy procedural review-tool references inside frozen `docs/governance/m0*` milestone contracts are superseded by `AGENTS.md` and `review-routing`, without embedding retired script/channel names in `AGENTS.md`).
   - Project invariants: non-coder-executable Chinese acceptance checklist per module/phase; explicit user checkpoint confirmation before destructive/memory cleanup; 3-hat signoff convention (`.github/PULL_REQUEST_TEMPLATE.md`, `docs/governance/signing-rules.md`); frozen technical contracts (`docs/governance/m01-*`, `m04-*`, `m05-*`).
   - Retained CI checks overview (`Mac Catalyst build-for-testing on macos-15`, `iOS app build-for-running on macos-15`, `backend pytest (full suite)`, `codeowners-config-check`, plus smoke workflows).
2. Simplify `CLAUDE.md`: preserve concise coding principles and project invariants aligned with `AGENTS.md`; remove `codex:adversarial-review`, `codex:rescue`, `Skill gate:` line-1 rule, and `.claude/workflow-rules.json` references.
3. Update active templates consistently while keeping frozen `docs/governance/2026-*`, `m01-*`, `m04-*`, `m05-*`, and `docs/superpowers/**` unmodified:
   - `docs/governance/adversarial-review-template.md`: replace `codex:adversarial-review` and `.claude/workflow-rules.json` references (`L3, L14, L53, L75`) with global `review-routing` v1.7.0; align `输出格式` verdicts (`L32` `PASS` / `CHANGES_REQUIRED`) and all convergence budget rows (`L34–39`, `L53`, `L61`, `L74`) to `review-routing` v1.7.0 (`Pre-PR` local OMP review before PR, 3-round soft / 6-round hard limit, recorded in PR description tied to commit SHA, merged with atomic `--match-head-commit`); preserve exact heading `## 按阶段评审策略（来自 modules v1.4 §15.3）` (`L41`, asserted by `plan_1_m0_1_db_schema.sh:29`).
   - `docs/governance/signing-rules.md`: update `L30` from `codex:adversarial-review` to global `review-routing` Pre-PR `PASS` record; update `L34` and `L38` to require owner-executed atomic expected-head merge (`gh pr merge <PR> --match-head-commit <FINAL_SHA>` or GitHub REST merge API with `"sha": "<FINAL_SHA>"`, re-running review and CI if head changes).
   - `docs/governance/wave1-plan-template.md`: update `L7–9` from `codex:adversarial-review` and `4-5 轮` to global `review-routing` v1.7.0 (3-round soft / 6-round hard limit).

**Verification**: `grep -n '按阶段评审策略' docs/governance/adversarial-review-template.md` matches; zero matches for `codex:adversarial-review`, `codex-attest`, `needs-attention`, or `.claude/workflow-rules.json` in `AGENTS.md`, `CLAUDE.md`, and the 3 active templates; `git diff` touches zero `docs/governance/2026-*` or `docs/governance/m0*` files.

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
2. Update `.github/workflows/codeowners-config-check.yml` while preserving job context name `codeowners-config-check` and no `paths:` filter on the workflow:
   - Step 1: `actions/checkout` (`fetch-depth: 0`)
   - Step 2: `actions/setup-python` (`3.11`)
   - Step 3 (**dedicated dependency install step**): `python -m pip install --quiet pyyaml pytest`
   - Step 4 (**unconditional single-command check**): `python -m pytest backend/tests/test_backend_tests_workflow_runs_on_every_pr.py -q`
   - Step 5 (**unconditional single-command check**): `bash tests/scripts/governance/run-all.sh`
   - Step 6 (**fail-closed scope detection with `--no-renames`**): with `set -euo pipefail`, capture `changed=$(git diff --no-renames --name-only "$base" "$head")` directly (NOT in a pipeline, so `git diff` failure fails the step instead of marking `unrelated`, and renaming `.github/CODEOWNERS` away emits `.github/CODEOWNERS` so the validator runs and fails on the missing file) and match `^\.github/CODEOWNERS$|^\.github/workflows/codeowners-config-check\.yml$`.
   - Step 7 (scoped CODEOWNERS validator): self-contained Python validator enforcing:
     - Presence and non-empty valid entries of `.github/CODEOWNERS`, plus canonical owner `@agateuu1234-bit`.
     - True GitHub `CODEOWNERS` last-match semantics (NOT naive `fnmatch` where `*` crosses `/`): only a leading `/` or an interior non-trailing `/` anchors the pattern to repo root; a trailing `/` restricts the match to directories and everything inside them **without** anchoring (so `workflows/` matches `.github/workflows/app-build.yml` anywhere, whereas `/workflows/` matches only repo-root `workflows/`); patterns without any `/` (with or without trailing `/`) match at any depth; single `*` does not cross `/` while `**` crosses directories.
     - Effective ownership includes `@agateuu1234-bit` for **all 17 required globs** (`.claude/**`, `.github/**`, `CLAUDE.md`, `AGENTS.md`, `docs/governance/**`, `docs/superpowers/specs/**`, `docs/superpowers/plans/**`, `kline_trainer_modules*.md`, `kline_trainer_plan*.md`, `modules/**`, `plan/**`, `scripts/**`, `Makefile`, `Fastfile`, `fastlane/**`, `**/*.podspec`, `**/Dockerfile`) **AND** for **11 concrete anti-shadowing probes** (`.claude/settings.json`, `.claude/hooks/guard-env-read.sh`, `.github/CODEOWNERS`, `.github/workflows/app-build.yml`, `.github/workflows/backend-tests.yml`, `.github/workflows/catalyst-build.yml`, `.github/workflows/codeowners-config-check.yml`, `CLAUDE.md`, `AGENTS.md`, `docs/governance/signing-rules.md`, `scripts/governance/verify-required-checks.sh`).

**Verification**: YAML parse passes; run the extracted validator locally against `.github/CODEOWNERS` (must pass) AND run negative/semantic tests in `/tmp` verifying: (a) anchored directory shadowing `.github/workflows/ @other` fails, (b) unanchored trailing-slash directory shadowing `workflows/ @other` fails while `/workflows/ @other` does NOT shadow `.github/workflows/app-build.yml`, (c) catch-all `* @other` fails, (d) missing/renamed-away `CODEOWNERS` fails, (e) unanchored `app-build.yml` matches nested `.github/workflows/app-build.yml` whereas anchored `/app-build.yml` does not, and (f) single-star `docs/* @agateuu1234-bit` alone does NOT match nested `docs/governance/signing-rules.md`.

---

## Task 5 — Update `scripts/acceptance/plan_0a_toolchain.sh` & Retained Security Tests

1. Update `scripts/acceptance/plan_0a_toolchain.sh` exact blocks:
   - Replace lines `42–46` (`enforce_admins enabled` probing retired `/branches/main/protection`) with offline `AGENTS.md exists` (`test -f AGENTS.md`) and `AGENTS.md non-empty` (`test -s AGENTS.md`) checks (live Ruleset enforcement is tested authoritatively in Task 7 and `run-all.sh`), preserving lines `48–52` (`Xcode project exists`, `Package.resolved committed`).
   - Replace lines `54–57` (`# 4. Claude hook 验活` checking `guard-git-push` exists, executable, and referenced in `.claude/settings.json`) cleanly with `guard-env-read` checks (`test -f .claude/hooks/guard-env-read.sh`, `test -x .claude/hooks/guard-env-read.sh`, `grep -q "guard-env-read" .claude/settings.json`).
   - Replace lines `63–65` (`codex-companion pinned path in allow`) with negative check asserting `codex-companion.mjs` and `codex-attest.sh` are absent from `permissions.allow`, preserving lines `59–61` (`gh api NOT in allow`) and `67–69` (`push-to-main in deny list`).
   - Keep the remaining 17 product `scripts/acceptance/plan_*.sh` scripts untouched.
2. Update `tests/hooks/conftest.py`: keep `REPO_ROOT` and `run_hook`; simplify `temp_git_repo` to copy ONLY `.claude/hooks/guard-env-read.sh` and create a clean temp git repo without deleted scripts or `codex.pin.json` stubs.
3. Update `tests/hooks/test_settings_json_shape.py`: remove assertions for `codex-attest.sh`, `guard-attest-ledger.sh`, and `ack-drift.sh`; add explicit assertions verifying retired hooks/scripts (`codex-attest.sh`, `kimi-attest.sh`, `codex-companion.mjs`, `guard-attest-ledger.sh`, `guard-git-push.sh`, `stop-response-check.sh`, `skill-invoke-check.sh`) are absent from `permissions.allow` and `hooks`, and `SessionStart`/`UserPromptSubmit`/`Stop` keys are removed, while asserting `Edit(AGENTS.md)`, `Write(AGENTS.md)`, `guard-env-read.sh`, and all Category C secret/exfil rules remain present.
4. Update `tests/settings/test-deny-final.sh`: update `required` list to the retained Category C self-tamper rules (`Edit/Write(.claude/hooks/**)`, `Edit/Write(.claude/state/**)`, `Edit/Write(.github/workflows/**)`, `Edit/Write(.github/CODEOWNERS)`, `Edit/Write(CLAUDE.md)`, `Edit/Write(AGENTS.md)`, `Write/Edit(~/.claude/plugins/cache/openai-codex/**)`, `Bash(* >> .claude/state*)`, `Bash(* >> .claude/hooks*)`, `Bash(* >> .github/workflows*)`, `Bash(tee/sed -i/rm/chmod * .claude/*)`), removing deleted `.claude/scripts/**`, `.claude/workflow-rules.json`, `codex.pin.json`, and `bootstrap-lock.json` assertions.

**Verification**: `python -m pytest tests/hooks/ -v`, `bash tests/settings/test-deny-final.sh`, and `bash scripts/acceptance/plan_0a_toolchain.sh` all pass.

---

## Task 6 — Full Local Verification, Reference Audit, Footprint & Commit

Run with `PATH="/Users/maziming/Coding/Prj_Kline trainer/.venv/bin:$PATH"`:
1. JSON/YAML syntax validation on `.claude/settings.json` and all retained `.github/workflows/*.yml`.
2. `python -m pytest tests/hooks/ -v`
3. `python -m pytest backend/tests/test_backend_tests_workflow_runs_on_every_pr.py -v`
4. `bash tests/scripts/governance/run-all.sh`
5. `bash tests/settings/test-deny-final.sh`
6. `bash tests/scripts/test-check-p1-apperror-gate.sh`
7. Standalone `CODEOWNERS` positive test + negative/GitHub-semantics tests (`.github/workflows/ @other`, `workflows/ @other` vs `/workflows/ @other`, `* @other`, missing `CODEOWNERS` from `--no-renames`, `app-build.yml` vs `/app-build.yml`, and `docs/*` vs `docs/governance/signing-rules.md`).
8. `bash scripts/acceptance/plan_0a_toolchain.sh` (`PLAN 0A PASS`).
9. `bash scripts/acceptance/plan_1_m0_1_db_schema.sh` (`PLAN 1 PASS`) and `bash scripts/acceptance/plan_1f_m0_1_schema_versioning.sh` (`PLAN 1f PASS`).
10. Full retirement-inventory reference audit across `.github/`, `.claude/`, `scripts/`, `tools/`, `tests/`, `AGENTS.md`, `CLAUDE.md`, `docs/governance/{adversarial-review-template,signing-rules,wave1-plan-template}.md`: inspect every match for `OPENAI_API_KEY`, `codex-attest`, `kimi-attest`, `attest-ledger`, `attest-override`, `ledger-lib`, `resolve-pinned-codex`, `verify-codex-tree`, `codex-companion`, `codex.pin.json`, `kimi.pin.json`, `skill-invoke-check`, `skill-invoke-enforced`, `stop-response-check`, `pre-commit-diff-scan`, `pre-edit-trust-boundary-hint`, `pre-merge-warn`, `session-start`, `user-prompt-skill-reminder`, `hardening_6`, `workflow-rules.json`, `guard-git-push`, `guard-attest-ledger`, `ack-drift`, `check-bootstrap-used-once`, `bootstrap-lock.json`, `branch-protection-config-self-check`, `codex-review-collect`, `codex-review-verify`, `codex-review-rerun` — classify all hits and prove **zero** active executable/config/template invocations or file reads remain (only intentional absence assertions in `tests/hooks/test_settings_json_shape.py` and `scripts/acceptance/plan_0a_toolchain.sh`, plus the untouched non-executable comment in `backend-tests.yml:14`).
11. Record exact before/after code footprint (`origin/main..HEAD` + `.claude/` total lines before vs after) and commit implementation on `chore/simplify-legacy-governance` (`FINAL_SHA`).

---

## Task 7 — Mandatory L3 Pre-PR Review, State-Checked Cutover, Atomic Merge & Post-Merge Cleanup

1. Complete **L3 Pre-PR Review** via OMP (`review-routing` v1.7.0, `codex_sol_high` primary / `kimi_k31_pro_max` fallback, 3-round soft / 6-round hard limit) against full diff `origin/main..$FINAL_SHA`, live Ruleset `15660830` + `rules/branches/main` state, PR #212 attribution (`701aaecf`), preserved `f6edaf1f` record, and local verification results until valid `VERDICT: PASS`.
2. Export recoverable raw `before`, normalized `rollback-payload` (`PUT_FIELDS`), and normalized `desired-payload` (`PUT_FIELDS`) to `/Users/maziming/.gemini/antigravity-cli/brain/39482227-6c36-4826-9e1f-c14223125733/scratch/ruleset-15660830-clean-{before,rollback-payload,desired-payload}.json`.
3. **Immediate Pre-PUT Gates**:
   - Re-read live `rulesets/15660830` and `rules/branches/main`; verify normalized live `rulesets/15660830 == normalized rollback-payload` (all 8 checks with `integration_id: 15368`, exact `bypass_actors`, exact `pull_request`/`deletion`/`non_fast_forward`), AND `rules/branches/main` shows the same 8 effective checks and rules, AND `verify-required-checks.sh --mode preflight` passes.
   - Verify semantic diff `rollback-payload` → `desired-payload` removes ONLY the 4 retired checks (`collect`, `acceptance`, `check-bootstrap-used-once`, `branch-protection-config-self-check`) and changes `bypass_actors` to `[]`.
   - Verify local `chore/simplify-legacy-governance` commits match `agateuu1234@gmail.com`, and verify PR #212 head SHA (`701aaecf6f1ced4080ebaaba8ce5bb25f4cc0cd4`, or refreshed head SHA if moved) has GitHub owner attribution across **all commits** in the PR and `SUCCESS` on all 4 retained exact-head checks.
4. Execute `gh api -X PUT /repos/agateuu1234-bit/kline-trainer/rulesets/15660830 --input .../ruleset-15660830-clean-desired-payload.json` (capturing its exit code without aborting before readback).
5. **Post-PUT Both-Endpoint Verification & §5.3 Recovery (ALWAYS run even when PUT exits nonzero)**:
   - Re-read BOTH live `rulesets/15660830` (`ruleset-15660830-clean-after.json`) and live `rules/branches/main` (`rules-branches-main-clean-after.json`).
   - Apply Spec §5.3 state-checked handling explicitly:
     - **Outcome A (either GET fails)**: halt immediately without writing and report which endpoint evidence is unavailable.
     - **Outcome B (normalized live `rulesets/15660830 == normalized before` AND `rules/branches/main` matches 8-check `before` policy)**: halt cleanly without writing and report no mutation occurred.
     - **Outcome C (normalized live `rulesets/15660830 == normalized desired`, including `bypass_actors: []` & `integration_id: 15368`, AND `rules/branches/main` matches exact 4-check + preserved rules)**: PUT succeeded; run supplementary `bash scripts/governance/verify-required-checks.sh --mode assert` (must exit 0).
     - **Outcome D (any partial, divergent, or endpoint-inconsistent state)**: halt immediately without blind rollback overwrite, print normalized diff & effective-rule mismatch, and require fresh live inspection plus explicit owner-operated recovery.
6. Push `chore/simplify-legacy-governance` and create governance PR against `main` with full inventory, footprint delta, H6 coverage table, Ruleset semantic diff, `chore/retire-legacy-ai-review-infra@f6edaf1f` (`BLOCKED` 8/8) cross-reference, all 3 Spec/Plan/Pre-PR review records tied to `FINAL_SHA`, and explicit merge gate requiring `gh pr merge <PR> --match-head-commit <FINAL_SHA>`.
7. **Post-PR & Blocked-PR Guardrails**:
   - Verify all 4 required checks pass green on `FINAL_SHA`, verify GitHub commit attribution across all commits on `chore/simplify-legacy-governance` (`FINAL_SHA`), and confirm **both** the governance PR (`FINAL_SHA`) and PR #212 (all-commit attribution + all 4 exact-head checks re-verified if head moved from `701aaecf`) show `MERGEABLE` / `CLEAN` under `bypass_actors: []`.
   - If PUT succeeded and the PR cannot merge under `bypass_actors: []`, follow §5.3 item 3 (inspect `mergeable`/`mergeStateStatus`/attribution, fix PR branch & re-review or have owner adjust Ruleset in UI/API; never restore retired contexts once workflow deletions merge).
   - Verify untouched: `chore/retire-legacy-ai-review-infra@f6edaf1f`, PR #212, Ruleset `16543330`, global v1.7.0 SHA-256s, and `codex-review` Environment / `OPENAI_API_KEY`.
8. **Post-Merge Action (after owner executes `gh pr merge <PR> --match-head-commit <FINAL_SHA>`)**:
   - Do not self-merge. If the PR head changes after `FINAL_SHA`, obtain fresh L3 Pre-PR review + CI before merging. Only after merge succeeds, delete obsolete `codex-review` Environment and unused `OPENAI_API_KEY` secret once no other workflows reference them.

---

## Plan Review Record (`review-routing` v1.7.0, L3)

- **Reviewed SHA**: `24f32a414beae5cf9f63b6ed9fc2a430ba23077a`
- **Outcome**: `VERDICT: PASS`
- **Reviewer**: `codex_sol_high` (`openai-codex/gpt-6.2-sol`, `high`, `api=openai-codex-responses`, `stopReason=stop`, `reasoningTokens=78`, `OMP_EXIT=0`, `STDERR_BYTES=0`)
- **Rounds Consumed**: `4 / 3 / 6` (evidence-based soft-limit extension 3 → 4 after Rounds 1–3 resolved all Major findings down to 1 single Minor on unanchored trailing-slash `CODEOWNERS` semantics).

