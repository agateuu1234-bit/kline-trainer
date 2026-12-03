# Engineering-Quality Verification & Baseline Assessment Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Establish lightweight, deterministic, observation-only engineering-quality verification (local + CI) for K-Line Trainer and produce an initial reproducible baseline assessment and incremental improvement plan.

**Architecture:** Use mature, pinned off-the-shelf static analyzers (`ruff`, `vulture`, `lizard`, `complexipy`, `swiftlint`, `shellcheck`) configured via project-local config files (`requirements-quality.txt`, `ruff.toml`, `.swiftlint.yml`), orchestrated by a thin POSIX/Bash runner (`scripts/quality-check.sh`) that separates Production, Tests, and Scripts scopes and distinguishes tool execution failures (non-zero exit) from observation-only findings (exit `0`). Mirror the same pinned tools in an observation-only GitHub Actions workflow (`.github/workflows/quality-check.yml`) without adding required status checks or modifying existing CI/dependency invariants.

**Tech Stack:** Python 3.11 (`ruff==0.17.6`, `vulture==2.16`, `lizard==1.26.1`, `complexipy==9.0.0`), Swift 6 / macOS (`swiftlint==0.65.1`, `lizard` Swift parser), Bash (`shellcheck==0.11.0`), GitHub Actions (`ubuntu-latest`, `macos-15`).

**Source of Truth:** User request requirements & constraints (no formal spec created for this W2 tooling + assessment task); repo invariants in `backend/tests/test_requirements_api.py`, `backend/tests/test_backend_tests_workflow_runs_on_every_pr.py`, `backend/tests/test_env_example_coverage.py`, `.github/workflows/codeowners-config-check.yml`.

## Global Constraints
- Do NOT refactor existing business code or remediate historical findings.
- Do NOT enable blocking complexity thresholds or add required GitHub status checks.
- Do NOT modify `backend/requirements*.txt`, root `requirements-dev.txt`, `.github/workflows/backend-tests.yml`, `.github/workflows/app-build.yml`, `.github/workflows/catalyst-build.yml`, `.github/workflows/codeowners-config-check.yml`, `.github/CODEOWNERS`, `scripts/governance/build-protection-put-payload.py`, `.claude/`, `docs/runbooks/`, or frozen contracts.
- Do NOT build custom static analyzers (use mature external tools only).
- Distinguish tool execution failures (non-zero exit, loud failure) from quality findings (exit `0` in observation mode with structured reporting).
- Separate deterministic tool findings from AI-assisted engineering assessment, and separate Production, Tests, Scripts/Tools, and Excluded files (`fixtures/`, `docs/`, `.venv/`, `.worktrees/`, `.dev/`, `DerivedData/`, `.build/`).
- Keep configurations, scripts, docs, and final report concise.

## Review Focus
1. **Requirements invariant (`test_requirements_api.py`):** Quality tool pins must live exclusively in `requirements-quality.txt` so `requirements-dev.txt` and `backend/requirements*.txt` stay untouched and exact-pin checks pass.
2. **`.env` consumer scanner (`test_env_example_coverage.py`):** `_LOOSE_DOTENV_RE` scans `backend/**/*.sh` and `scripts/**/*.sh` for any command-position `source`/`.` targeting `.env` or `$var`. Therefore `scripts/quality-check.sh` must contain **no command-position `source` or `.` at all** (invoke `"$VENV_BIN/ruff"` directly instead of activating a venv).
3. **Tool failure vs observation findings:** Empirically probed tool exit codes (to be pinned by Task 1 red-phase fixture tests): `ruff` (`0` clean / `1` findings / `>=2` tool error), `vulture` (`0` clean / `3` findings / `1,2` error), `lizard` (`0` clean / `1` threshold warnings, plus explicit path-exists & `0 file analyzed` guard), `complexipy --ignore-complexity` (`0` valid / `!=0` error), `swiftlint --reporter json` (`0` clean / `2` error-severity findings with valid JSON stdout / other rc or invalid JSON = tool error), `shellcheck -f json` (`0` clean / `1` findings with valid JSON stdout / `>=2` tool error). Runner must exit `0` on findings and non-zero on any missing binary, missing target, bad config, or tool crash.
4. **Scope separation & dead-code false positives:** `vulture` must not scan `tests/` or `backend/tests/` as production dead code (`test_*` and pytest fixtures), and `docs/`, `fixtures/`, `.venv/`, `.worktrees/`, `.dev/`, `artifacts/` must be excluded across all tools.
5. **CI trust-boundary & determinism (`.github/workflows/quality-check.yml`):** Read-only `permissions: contents: read`, full-SHA-pinned GitHub Actions matching existing workflows, exact Python 3.11 + pinned `requirements-quality.txt`, and exact macOS universal `portable_swiftlint.zip` (`0.65.1`, verified Mach-O `x86_64`+`arm64`, SHA-256 `c1e429b0599cf1b516f369a2d9ec04eaf0e436f3c12b637df8851fa52ff694d0`) verified via `shasum -a 256` at CI download time.

---

### Task 1: Runner Contract Tests (TDD Red Phase)

**Files:**
- Create: `tests/scripts/test-quality-check.sh`

**Interfaces:**
- Consumes: `scripts/quality-check.sh` CLI (`--all`, `--python`, `--swift`, `--shell`, `--json-dir <dir>`), `QUALITY_REPO_ROOT` (single hermetic override defaulting to repo root), `QUALITY_VENV` (defaults to `$QUALITY_REPO_ROOT/.venv`), `QUALITY_SWIFTLINT_BIN` (defaults to `swiftlint` on `PATH`), `QUALITY_SHELLCHECK_BIN` (defaults to `shellcheck` on `PATH`).
- Produces: Executable test suite asserting exit `0` on clean fixture repo, exit `0` + non-zero findings on dirty fixture repo (including `swiftlint` error-severity rc=2, `ruff` rc=1, `vulture` rc=3, `lizard` rc=1, `shellcheck` rc=1), non-zero exit on missing tool binary / invalid config / missing target, and valid `.github/workflows/quality-check.yml` structure (handling YAML 1.1 `on:` -> `True` key like `test_backend_tests_workflow_runs_on_every_pr.py`, verifying `permissions: contents: read`, pinned action SHAs, `test-quality-check.sh` invocation, and pinned SwiftLint `0.65.1` URL + SHA-256 constant consistency).

- [ ] **Step 1: Write `tests/scripts/test-quality-check.sh` covering clean, findings, failure modes, and workflow YAML checks**
- [ ] **Step 2: Run `bash tests/scripts/test-quality-check.sh` and verify it fails because `scripts/quality-check.sh` does not exist yet**

---

### Task 2: Pinned Tool Configs & Observation-Only Runner

**Files:**
- Create: `requirements-quality.txt`
- Create: `ruff.toml`
- Create: `.swiftlint.yml`
- Create: `scripts/quality-check.sh`

**Interfaces:**
- `requirements-quality.txt` pins: `ruff==0.17.6`, `vulture==2.16`, `lizard==1.26.1`, `complexipy==9.0.0`.
- `ruff.toml`: `target-version = "py311"`, selects `F, E, W, B, SIM, RET, ARG, UP, C901, PLR0911, PLR0912, PLR0913, PLR0915`; `[lint.mccabe] max-complexity = 10`; excludes `.venv`, `.worktrees`, `.dev`, `fixtures`, `docs`, `artifacts`.
- `.swiftlint.yml`: excludes `.build`, `.venv`, `.worktrees`, `.dev`, `DerivedData`, `fixtures`, `docs`, `artifacts`; configures observation-only thresholds (`cyclomatic_complexity: 10/20`, `function_body_length: 60/120`, `type_body_length: 350/600`, `file_length: 500/1000`, `nesting: type_level 2 / function_level 3`, `function_parameter_count: 6/8`, `large_tuple: 3/4`, `line_length: 140/200`) and disables noisy short-math `identifier_name` false positives while enabling `force_unwrapping`, `unused_closure_parameter`, `unused_optional_binding`, `unused_control_flow_label`, `unused_setter_value`.
- `scripts/quality-check.sh`:
  - Tool resolution order: Python tools via `$QUALITY_VENV/bin/<tool>` (when `QUALITY_VENV` is set, else `$REPO_ROOT/.venv/bin/<tool>` if present, else `PATH`); SwiftLint via `$QUALITY_SWIFTLINT_BIN` (else `swiftlint`); ShellCheck via `$QUALITY_SHELLCHECK_BIN` (else `shellcheck`). Contains zero command-position `source`/`.` invocations.
  - Separates `production` / `tests` / `scripts` scopes (and excludes `tests/` from `vulture`), supports `--all` (default), `--python`, `--swift`, `--shell`, `--json-dir <dir>`, prints tool versions + concise summary table, returns `0` in observation mode on clean or findings, returns non-zero on any tool execution/config/missing-target/parse error, passes `shellcheck` with 0 warnings.

- [ ] **Step 1: Create `requirements-quality.txt`, `ruff.toml`, `.swiftlint.yml`, and `scripts/quality-check.sh` (`chmod +x`)**
- [ ] **Step 2: Run `bash tests/scripts/test-quality-check.sh` and verify all runner contract tests pass**
- [ ] **Step 3: Run `shellcheck scripts/quality-check.sh tests/scripts/test-quality-check.sh` and `.venv/bin/python -m pytest backend/tests/test_env_example_coverage.py backend/tests/test_requirements_api.py -q` and verify 0 failures**

---

### Task 3: Observation-Only CI Workflow

**Files:**
- Create: `.github/workflows/quality-check.yml`

**Interfaces:**
- Triggers: `pull_request`, `push: branches: [main]`, `workflow_dispatch`.
- Permissions: `contents: read`.
- Jobs (neither named in `REQUIRED_CONTEXTS`, non-blocking observation-only):
  - `python-and-shell-quality` (`runs-on: ubuntu-latest`): Python `3.11`, installs `requirements-quality.txt`, runs `bash tests/scripts/test-quality-check.sh` and `./scripts/quality-check.sh --python --shell --json-dir /tmp/quality-artifacts`, writes summary to `$GITHUB_STEP_SUMMARY`.
  - `swift-quality` (`runs-on: macos-15`): downloads SwiftLint `0.65.1` `portable_swiftlint.zip` (empirically verified Mach-O universal `x86_64`+`arm64` macOS binary), verifies SHA-256 `c1e429b0599cf1b516f369a2d9ec04eaf0e436f3c12b637df8851fa52ff694d0` with `shasum -a 256 -c`, sets up Python `3.11` and installs `lizard==1.26.1` (for Swift CCN/CogC/nesting/duplication parity), runs `./scripts/quality-check.sh --swift --json-dir /tmp/quality-artifacts`, writes summary to `$GITHUB_STEP_SUMMARY`.

- [ ] **Step 1: Create `.github/workflows/quality-check.yml`**
- [ ] **Step 2: Validate workflow YAML structure, triggers (`on:`/`True`), permissions, pinned SHAs, contract-test step, and SwiftLint checksum consistency via `bash tests/scripts/test-quality-check.sh`**

---

### Task 4: Reproducible Baseline Run & Comprehensive Assessment Report

**Files:**
- Create: `docs/superpowers/evidence/2026-12-03-engineering-quality-baseline.md`

**Interfaces:**
- Consumes: deterministic JSON/text outputs from `./scripts/quality-check.sh --json-dir /tmp/kline-quality-evidence`, read-only AST Python import-cycle check (`backend/`), `Package.swift` target graph, and targeted reads of top hotspot files.
- Produces: concise reproducible baseline report separating deterministic findings vs AI assessment, Production vs Tests vs Scripts scopes, QMT essential vs accidental complexity analysis, prioritized P0–P3 improvement plan, lightweight future non-blocking-debt guard strategy, and honest tool limitations.

- [ ] **Step 1: Execute `./scripts/quality-check.sh --json-dir /tmp/kline-quality-evidence` across the worktree**
- [ ] **Step 2: Run read-only Python import-cycle / fan-out inspection (`python3 -c` AST scan) and read top hotspot files (`qmt_fetch_run.py`, `qmt_pilot_db.py`, `qmt_manifest.py`, `TrainingEngine.swift`, `TrainingSessionCoordinator.swift`, `TrainingView.swift`, `test_qmt_fetch_run.py`, etc.)**
- [ ] **Step 3: Write `docs/superpowers/evidence/2026-12-03-engineering-quality-baseline.md`**

---

### Task 5: Full Verification & Pre-PR Review

- [ ] **Step 1: Run full verification suite:**
  - `./scripts/quality-check.sh`
  - `bash tests/scripts/test-quality-check.sh`
  - `cd backend && ../.venv/bin/python -m pytest tests/ -q`
  - `.venv/bin/python -m pytest tests/hooks/ -q`
  - `bash tests/scripts/governance/run-all.sh && bash tests/settings/test-deny-final.sh`
  - `cd ios/Contracts && swift test`
  - `shellcheck scripts/quality-check.sh tests/scripts/test-quality-check.sh`
- [ ] **Step 2: Verify `git diff origin/main --stat` contains zero business-code edits and zero unintended changes**
- [ ] **Step 3: Commit on `chore/engineering-quality-verification`, pass Independent L2 Pre-PR Review via OMP, clean temp artifacts, and open PR against `main` with review record in PR description**

---

## Plan Review Record (`review-routing` L2)

```text
Review: Plan (docs/superpowers/plans/2026-12-03-engineering-quality-verification.md)
Tier: L2
Reviewer requested: omp / opencode-go / glm-5.3 / high
Runtime observed: opencode-go / glm-5.3 (OMP v19.1.1, stopReason=stop, tools=[read,grep,glob])
Reason: Cross-ecosystem tooling + CI workflow + repository guard invariants
Outcome: PASS (Round 2; Round 1 returned CHANGES_REQUIRED on M1/M2/M3, all verified closed in Round 2)
Rounds: 2 / 3 / 6
Failed invocations: 0
Fallback / escalation: none
Budget extensions: none
Unresolved blockers: none
```
