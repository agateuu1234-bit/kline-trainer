# Git-Aware Incremental Quality Checks (Phase 2) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Implement Phase 2 of PR #225 Section D: deterministic, Git-aware incremental engineering-quality checks integrated into `scripts/quality-check.sh` and `.github/workflows/quality-check.yml`, catching newly introduced violations and worsened complexity/coupling/duplication without penalizing unchanged legacy debt.

**Architecture:** Keep `scripts/quality-check.sh` as the single CLI entrypoint (preserving existing full-repository observation mode untouched by default) and add `--incremental` mode backed by a cohesive, stdlib-only Python 3.11 package under `scripts/quality/` (`git_diff.py`, `tool_runners.py`, `diff_analyzer.py`, `structural.py`, `incremental.py`). The incremental engine computes `merge-base`, materializes base/head snapshots via `git archive` (or working tree), runs existing pinned tools (`ruff==0.17.6`, `vulture==2.16`, `lizard==1.26.1`, `complexipy==9.0.0`, `swiftlint==0.65.1`, `shellcheck==0.11.0`), aligns diagnostics across `-U0` diff hunks (including regressions outside modified lines and worsened metrics in existing functions), separates `blocking_candidates` vs `advisory_findings` vs `pre_existing_debt` vs `false_positives_filtered`, and fails closed (exit `2`) on any tool/Git/config failure.

**Tech Stack:** POSIX Bash, Python 3.11 (stdlib only in `scripts/quality/` and `tests/scripts/test_incremental_*.py` using `unittest`), Ruff `0.17.6`, Vulture `2.16`, Lizard `1.26.1`, Complexipy `9.0.0`, SwiftLint `0.65.1`, ShellCheck `0.11.0`, GitHub Actions (`ubuntu-latest`, `macos-15`).

**Spec:** User Request (`Phase 2 of the engineering-quality improvement described in PR #225, Section D`) and [docs/superpowers/evidence/2026-12-03-engineering-quality-baseline.md](docs/superpowers/evidence/2026-12-03-engineering-quality-baseline.md) Section D.

## Global Constraints
- Do NOT modify `GEMINI.md`, global governance/skills, `review-routing`, model configs, permissions, GitHub Rulesets, `REQUIRED_CONTEXTS`, `.github/CODEOWNERS`, `backend/requirements*.txt`, root `requirements-dev.txt`, `requirements-quality.txt` pins, or unrelated business code.
- `scripts/quality-check.sh` MUST contain zero command-position `source` or `.` invocations (`backend/tests/test_env_example_coverage.py` `_LOOSE_DOTENV_RE` fails closed on `scripts/**/*.sh`).
- Preserve existing full-repository observation checks completely untouched when `--incremental` is omitted.
- Distinguish: (1) `blocking_candidates` (high-confidence deterministic lint violations), (2) `advisory_findings` (complexity, duplication, structural metrics, Vulture dead code, subjective/style lint), (3) `pre_existing_debt`, (4) `false_positives_filtered` (e.g., Python `__exit__` protocol params), and (5) unexpected tool/Git failures (always exit `2`, never clean PASS).
- Default incremental mode is observation (`--enforce-mode observe`, exit `0` unless tool/Git failure); `--enforce-mode lint` exits `1` only when `len(blocking_candidates) > 0`.
- Python tests in `tests/scripts/test_incremental_*.py` MUST use stdlib `unittest` (and stay pytest-compatible) so `.github/workflows/quality-check.yml` executes them without adding `pytest` to `requirements-quality.txt`.
- Keep our own `scripts/quality/` modules clean under all quality checks (Ruff 0 findings, Vulture 0 findings, Lizard 0 warnings / CCN <= 10, Complexipy CogC <= 15, ShellCheck 0 warnings; ~250-300 line targets are advisory).
- Default `--base origin/main` assumes the remote ref is already fetched locally (or via CI `fetch-depth: 0`); `scripts/quality-check.sh` MUST NOT perform network `git fetch` internally and must fail closed (`exit 2`) if `--base` cannot be resolved.

## Exhaustive Blocking-Candidate Policy (for `--enforce-mode lint`)

Any diagnostic not matching this table is classified as `advisory_findings` (non-blocking observation):

| Ecosystem | Scope | Blocking-Candidate Rules (`blocking_candidates`) |
| --- | --- | --- |
| `python` | `production`, `tests`, `scripts` | Ruff `F*` (Pyflakes: `F401`, `F811`, `F821`, `F841`, etc.), `E711`, `E712`, `E713`, `E714`, `E721`, `E722`, `E999`, and high-confidence Bugbear `B006`, `B007`, `B008`, `B011`, `B015`, `B018`, `B023`, `B033`, `B904`, `B905`. (Excludes complexity `C901`/`PLR*`, style `E501`/`E402`/`W*`, `SIM*`, `RET*`, `UP*`, `ARG*`, and other `B*` rules outside that explicit allowlist.) |
| `swift` | `production` | SwiftLint `force_cast`, `force_try`, `unused_closure_parameter`, `unused_optional_binding`, `unused_control_flow_label`, `unused_setter_value`, `duplicate_imports`, `identical_operands`, `unneeded_break_in_switch`, `void_return`. (Excludes `force_unwrapping`—kept advisory initially due to UIKit/SwiftUI IBOutlet/legacy patterns—plus complexity/size/style rules.) |
| `swift` | `tests` | SwiftLint `unused_closure_parameter`, `unused_optional_binding`, `unused_control_flow_label`, `unused_setter_value`, `duplicate_imports`, `identical_operands`. (`force_try`, `force_cast`, `force_unwrapping` stay advisory in XCTest.) |
| `shell` | `operational`, `tests` | ShellCheck diagnostics with `level in ("error", "warning")`. (`info` and `style` remain advisory.) |

All Lizard/Complexipy metrics, Lizard duplication, Vulture dead code, and structural file-size/AST-coupling checks are ALWAYS `advisory_findings` in Phase 2.

## Review Focus
1. **macOS `/var` vs `/private/var` symlink & relative path normalization:** Empirically verified that `ruff` outputs `/var/folders/...` while `vulture` outputs `/private/var/folders/...` on macOS temp dirs. `tool_runners.py` must `os.path.realpath` both `root_dir` and tool-reported paths before computing POSIX relative paths, or base/head matching silently drops findings.
2. **Rename + boundary transitions & pure renames:** A file renamed from an excluded path (`docs/tmp.py -> backend/app/tmp.py`) has no base-scope counterpart and must be treated as `new_file`; a file renamed to an excluded path (`backend/app/tmp.py -> docs/tmp.py`) must be ignored; a pure rename (`R100`) of a dirty legacy file must report `0` new findings and preserve its legacy findings as `pre_existing_debt`.
3. **Diagnostics outside modified lines caused by new changes:** Deleting the last use of an import or shell variable triggers `F401` or `SC2034` on an untouched declaration line; adding a branch inside a function triggers `C901`/`cyclomatic_complexity` on an untouched `def`/`func` header line or increases an already-failing metric (`CCN 12 -> 14`). Unchanged-line matching must check `(rule, base_line)` presence AND numeric metric delta (`head_metric > base_metric`).
4. **Prospective merge context (`HEAD^2`) and shallow CI clones:** GitHub `pull_request` events check out a synthetic merge commit (`HEAD^1` = base branch, `HEAD^2` = PR head); without `fetch-depth: 0`, `git merge-base` fails. `resolve_git_context` must fail closed (`exit 2`) on missing/unrelated history, and `.github/workflows/quality-check.yml` must set `fetch-depth: 0` and pass `--base HEAD^1 --head HEAD` when `HEAD^2` exists.
5. **Lizard / Complexipy empty-file & 0-function edge cases:** Empirically verified that `lizard` outputs `0 file analyzed.` (exit `0`) when given nonexistent/unparseable paths, while a valid 0-function file outputs `1 file analyzed.` (`0` warnings); `complexipy` outputs `[]` for 0-function files. Never invoke `lizard` or `complexipy` on an empty file list; still fail closed if `lizard` emits `0 file analyzed.` on a non-empty file list or writes to stderr.

---

### Task 1: Git Diff, Scope Classification & Snapshot Materialization (`scripts/quality/git_diff.py`)

**Files:**
- Create: `scripts/quality/__init__.py`
- Create: `scripts/quality/git_diff.py`
- Test: `tests/scripts/test_incremental_git_diff.py`

**Interfaces:**
- Produces:
  - `GitContextError(RuntimeError)`
  - `@dataclass(frozen=True) GitContext(repo_root: Path, base_ref: str, head_ref: str | None, effective_base: str, is_prospective_merge: bool)`
  - `@dataclass(frozen=True) ChangedFile(path: str, status: str, old_path: str | None, ecosystem: str, scope: str)`
  - `@dataclass(frozen=True) DiffHunk(old_start: int, old_count: int, new_start: int, new_count: int)`
  - `@dataclass(frozen=True) FileDiffHunks(path: str, old_path: str | None, changed_head_lines: frozenset[int], hunks: tuple[DiffHunk, ...])` with `head_to_base_line(head_line: int) -> int | None`
  - `resolve_git_context(repo_root: Path, base_ref: str, head_ref: str | None) -> GitContext`
  - `classify_path(rel_path: str) -> tuple[str | None, str | None]`
  - `collect_changed_files(repo_root: Path, ctx: GitContext) -> list[ChangedFile]`
  - `parse_diff_hunks(repo_root: Path, ctx: GitContext, changed_files: list[ChangedFile]) -> dict[str, FileDiffHunks]`
  - `materialize_files_from_rev(repo_root: Path, rev: str, rel_paths: list[str], dest_root: Path) -> None`
  - `list_scope_files_at_rev(repo_root: Path, rev: str | None, ecosystem: str, scope: str) -> list[str]`

- [ ] **Step 1: Write failing tests in `tests/scripts/test_incremental_git_diff.py`**
  Cover with real temporary Git repos:
  - `test_resolve_context_merge_base_when_main_advances`: branch commits + advancing `main` -> `effective_base` equals common ancestor, not tip of `main`.
  - `test_resolve_context_prospective_merge_commit`: simulated merge commit (`HEAD^2` exists) detects `is_prospective_merge=True` and resolves `effective_base` against `HEAD^1`.
  - `test_resolve_context_invalid_ref_raises_git_context_error`.
  - `test_classify_path_parity_and_exclusions`: checks `backend/top.py`, `backend/app/a.py`, `backend/tests/t.py`, `tests/t.py`, `scripts/a.py`, `tools/a.py`, `.github/scripts/a.py`, `ios/Contracts/Sources/A.swift`, `ios/KlineTrainer/KlineTrainer/A.swift`, `ios/Contracts/Tests/T.swift`, `scripts/a.sh`, `backend/sql/m/r.sh`, `.claude/hooks/h.sh`, `.github/scripts/a.sh`, `.github/scripts/catalyst-gate.test.sh` (`("shell", "tests")`), `tests/s.sh`, and exclusions (`docs/`, `fixtures/`, `.venv/`, `.worktrees/`, `.dev/`, `.superpowers/`, `artifacts/`, `.build/`, `DerivedData/`).
  - `test_collect_changed_files_add_modify_rename_delete_untracked_and_scope_crossing`: tests `A`, `M`, `R100`, `D`, untracked `.py` in working tree mode (`head_ref=None`), `docs/x.py -> backend/app/x.py` treated as `A`, `backend/app/y.py -> docs/y.py` treated as `D`.
  - `test_parse_diff_hunks_and_head_to_base_line`: verifies `-U0` parsing for pure additions, deletions, modifications, shifted line mapping (`head_to_base_line` returns `None` inside changed hunks and exact offset-shifted base line outside hunks), and tolerates untracked files absent from `git diff` (treating them as fully-new without mutating the Git index via `git add -N`).
  - `test_materialize_files_from_rev_and_list_scope_files`: verifies `git archive` extraction into temp dir and `list_scope_files_at_rev` parity.

- [ ] **Step 2: Run tests to verify failure**
  Run: `.venv/bin/python -m unittest tests/scripts/test_incremental_git_diff.py -v`
  Expected: FAIL (`ModuleNotFoundError: No module named 'scripts.quality'` or `git_diff`).

- [ ] **Step 3: Implement `scripts/quality/__init__.py` and `scripts/quality/git_diff.py`**
  - Keep `git_diff.py` concise (`<= 240` lines), zero external deps, explicit `subprocess.run(..., check=False)` with `GitContextError` on non-zero git exit codes, NUL-delimited `-z` parsing for `git diff` / `git ls-files` / `git ls-tree` (handles spaces/special chars safely), and safe `tarfile` extraction validating no `..`/absolute paths/escaping symlinks.

- [ ] **Step 4: Run tests to verify pass**
  Run: `.venv/bin/python -m unittest tests/scripts/test_incremental_git_diff.py -v`
  Expected: PASS (all tests green).

- [ ] **Step 5: Commit**
  ```bash
  git add scripts/quality/__init__.py scripts/quality/git_diff.py tests/scripts/test_incremental_git_diff.py
  git commit -m "feat(quality): add Git-aware diff, scope classification, and snapshot helpers"
  ```

---

### Task 2: Fail-Closed Tool Subprocess Wrappers & Parsers (`scripts/quality/tool_runners.py`)

**Files:**
- Create: `scripts/quality/tool_runners.py`
- Test: `tests/scripts/test_incremental_tool_runners.py`

**Interfaces:**
- Produces:
  - `ToolExecutionError(RuntimeError)`
  - `@dataclass(frozen=True) ToolBins(ruff: str | None = None, vulture: str | None = None, lizard: str | None = None, complexipy: str | None = None, swiftlint: str | None = None, shellcheck: str | None = None)`
  - `@dataclass(frozen=True) LintDiagnostic(tool: str, path: str, line: int, column: int | None, rule: str, severity: str, message: str, metric_value: int | None = None)`
  - `@dataclass(frozen=True) FunctionMetric(path: str, name: str, start_line: int, end_line: int, nloc: int, ccn: int, param_count: int, length: int, cogc: int | None = None, nesting: int | None = None)`
  - `@dataclass(frozen=True) DuplicateBlock(locations: tuple[tuple[str, int, int], ...])`
  - `@dataclass(frozen=True) VultureFinding(path: str, line: int, kind: str, symbol: str, confidence: int, message: str)`
  - `normalize_rel_path(path_str: str, root_dir: Path) -> str`
  - `extract_metric_value(rule: str, message: str) -> int | None`
  - `run_ruff(bin_path: str, config_path: Path, files: list[str], root_dir: Path) -> list[LintDiagnostic]`
  - `run_swiftlint(bin_path: str, config_path: Path, files: list[str], root_dir: Path) -> list[LintDiagnostic]`
  - `run_shellcheck(bin_path: str, files: list[str], root_dir: Path) -> list[LintDiagnostic]`
  - `run_lizard(bin_path: str, lang: str, files: list[str], root_dir: Path) -> tuple[list[FunctionMetric], list[DuplicateBlock]]`
  - `run_complexipy(bin_path: str, files: list[str], root_dir: Path, cache_dir: Path, out_json: Path) -> list[FunctionMetric]`
  - `run_vulture(bin_path: str, files: list[str], root_dir: Path) -> list[VultureFinding]`

- [ ] **Step 1: Write failing tests in `tests/scripts/test_incremental_tool_runners.py`**
  - Test `normalize_rel_path` resolving `/var` vs `/private/var` symlinks via `os.path.realpath`.
  - Test `extract_metric_value` on real Ruff (`C901` `"is too complex (12 > 10)"`, `PLR0911` `"(7 > 6)"`, `PLR0912` `"(14 > 12)"`, `PLR0913` `"(8 > 6)"`, `PLR0915` `"(55 > 50)"`) and SwiftLint (`cyclomatic_complexity` `"currently complexity is 14"`, `function_body_length` `"spans 75 lines"`, `type_body_length`, `file_length`, `nesting`, `function_parameter_count`, `large_tuple`) messages.
  - Test real tool invocations (when installed) and shim error invocations for all 6 tools:
    - `run_lizard` parsing function table (`NLOC CCN token PARAM length CogC NS func@start-end@path`) AND `Duplicates` block section (`Duplicate block:` / `path:start ~ end`), handling 0-function valid files cleanly, and raising `ToolExecutionError` on `0 file analyzed.`, non-empty stderr, or `rc not in (0, 1)`.
    - `run_complexipy` parsing JSON list (`complexity`, `function_name`, `line_start`, `line_end`, `path`), handling `[]`, and raising `ToolExecutionError` on `rc != 0` or invalid JSON.
    - `run_vulture` parsing `path:line: unused ... (90% confidence)` and raising `ToolExecutionError` on `rc not in (0, 3)`.
    - `run_ruff`, `run_swiftlint`, `run_shellcheck` valid outputs + `ToolExecutionError` on crash/invalid JSON/missing binary.

- [ ] **Step 2: Run tests to verify failure**
  Run: `.venv/bin/python -m unittest tests/scripts/test_incremental_tool_runners.py -v`
  Expected: FAIL.

- [ ] **Step 3: Implement `scripts/quality/tool_runners.py`**
  - Use explicit `--` or relative paths from `cwd=str(root_dir)` when invoking tools on file batches (and empty file list returns `[]` immediately without subprocess errors).
  - Parse Lizard stdout directly (`-l <lang> -C 10 -L 100 -a 6 -Ecognitive -ENS -Eduplicate`):
    - Function lines in the top function table (`NLOC CCN token PARAM length CogC NS func@start-end@path`) parsed via `line.split(None, 7)` + `location.rsplit("@", 2)`.
    - Duplicate blocks under the `Duplicates` section (`Duplicate block:` -> `--------------------------` -> `<filepath>:<start> ~ <end>` -> `^^^^^^^^^^^^^^^^^^^^^^^^^^`), verified empirically against `lizard==1.26.1`.

- [ ] **Step 4: Run tests to verify pass**
  Run: `.venv/bin/python -m unittest tests/scripts/test_incremental_tool_runners.py -v`
  Expected: PASS.

- [ ] **Step 5: Commit**
  ```bash
  git add scripts/quality/tool_runners.py tests/scripts/test_incremental_tool_runners.py
  git commit -m "feat(quality): add fail-closed static analysis runners and parsers"
  ```

---

### Task 3: Diff-Aware Finding Classification & Structural Coupling Checks (`diff_analyzer.py`, `structural.py`)

**Files:**
- Create: `scripts/quality/diff_analyzer.py`
- Create: `scripts/quality/structural.py`
- Test: `tests/scripts/test_incremental_analyzer.py`

**Interfaces:**
- Produces (`diff_analyzer.py`):
  - `@dataclass(frozen=True) QualityFinding(category: str, tool: str, ecosystem: str, scope: str, path: str, line: int | None, rule: str, message: str, change_kind: str, severity: str, detail: dict[str, object])`
  - `is_blocking_candidate(diag: LintDiagnostic, ecosystem: str, scope: str) -> bool`
  - `classify_lint_diagnostics(changed: ChangedFile, hunks: FileDiffHunks | None, base_diags: list[LintDiagnostic], head_diags: list[LintDiagnostic]) -> tuple[list[QualityFinding], list[QualityFinding], int]` (returns `(blocking_candidates, advisory_findings, pre_existing_count)`)
  - `classify_complexity_deltas(changed: ChangedFile, hunks: FileDiffHunks | None, base_lizard: list[FunctionMetric], head_lizard: list[FunctionMetric], base_cpx: list[FunctionMetric], head_cpx: list[FunctionMetric]) -> tuple[list[QualityFinding], int]`
  - `classify_duplication(changed_by_path: dict[str, ChangedFile], hunks_by_path: dict[str, FileDiffHunks], base_blocks: list[DuplicateBlock], head_blocks: list[DuplicateBlock]) -> tuple[list[QualityFinding], int]`
  - `classify_vulture(changed_by_path: dict[str, ChangedFile], hunks_by_path: dict[str, FileDiffHunks], base_findings: list[VultureFinding], head_findings: list[VultureFinding], head_lines_by_path: dict[str, list[str]]) -> tuple[list[QualityFinding], list[QualityFinding], int]` (returns `(advisory_findings, false_positives_filtered, pre_existing_count)`)
- Produces (`structural.py`):
  - `analyze_file_sizes(changed_files: list[ChangedFile], base_root: Path, head_root: Path) -> list[QualityFinding]`
  - `analyze_python_coupling(changed_files: list[ChangedFile], base_root: Path, head_root: Path, base_prod_files: list[str], head_prod_files: list[str]) -> tuple[list[QualityFinding], int]`

- [ ] **Step 1: Write failing tests in `tests/scripts/test_incremental_analyzer.py`**
  Test pure classification logic thoroughly:
  - `test_blocking_candidate_policy_python_swift_shell`: asserts against the full exhaustive Blocking-Candidate Policy table above across all ecosystem x scope combinations.
  - `test_lint_classification_added_modified_outside_lines_worsened_and_reindent`:
    - Added file reports all diagnostics (`new_file`).
    - Modified and renamed (`R*`, remapping base diagnostics `old_path -> path`) files filter unchanged legacy diagnostics (`pre_existing_count`), detect `F401` on line 1 (`outside_changed_lines`), detect `C901` complexity increase (`12 -> 14`, `worsened`), and subtract re-indented identical diagnostics in modified hunks.
  - `test_complexity_deltas_new_worsened_and_unchanged_hotspot`:
    - Unchanged function with CCN=20 filtered as pre-existing.
    - Existing function whose header is outside diff lines but CCN increases `11 -> 13` or CogC increases `16 -> 19` flagged as `worsened`.
    - New function with CCN=12 or CogC=18 flagged as `new_function`.
  - `test_duplication_new_vs_pre_existing`:
    - Block completely in unchanged files or matching base pair is `pre_existing`; block overlapping changed lines or newly added file is `new_block`.
  - `test_vulture_new_vs_exit_protocol_false_positive`:
    - `exc_type`/`exc_val`/`tb` on `def __exit__(` filtered into `false_positives_filtered`; real new unused function/import reported in `advisory_findings`.
  - `test_structural_file_size_and_python_ast_coupling`:
    - File > 500 lines growing by >= 25 lines flagged; small growth (< 25 lines) ignored.
    - Newly introduced Python import cycle (`a <-> b`) flagged as `new_cycle`; unchanged pre-existing cycle ignored (`pre_existing`).
    - Newly introduced cross-module private access (`qmt_staging._helper`) flagged as `new_private_coupling`; pre-existing private coupling ignored.
    - Fan-out exceeding 6 on new/modified module flagged.

- [ ] **Step 2: Run tests to verify failure**
  Run: `.venv/bin/python -m unittest tests/scripts/test_incremental_analyzer.py -v`
  Expected: FAIL.

- [ ] **Step 3: Implement `scripts/quality/diff_analyzer.py` and `scripts/quality/structural.py`**
  - Keep both modules clean, well-typed, with shallow functions (`CCN <= 10`, `CogC <= 15`, `<= 260` lines each).

- [ ] **Step 4: Run tests to verify pass**
  Run: `.venv/bin/python -m unittest tests/scripts/test_incremental_analyzer.py -v`
  Expected: PASS.

- [ ] **Step 5: Commit**
  ```bash
  git add scripts/quality/diff_analyzer.py scripts/quality/structural.py tests/scripts/test_incremental_analyzer.py
  git commit -m "feat(quality): add diff-aware classification and structural coupling analyzers"
  ```

---

### Task 4: Incremental Orchestrator & `scripts/quality-check.sh` Integration

**Files:**
- Create: `scripts/quality/incremental.py`
- Modify: `scripts/quality-check.sh`
- Create: `tests/scripts/test_incremental_e2e.py`
- Modify: `tests/scripts/test-quality-check.sh`

**Interfaces:**
- `scripts/quality-check.sh` CLI additions:
  - `--incremental` (enables incremental mode; default remains full-repo observation mode)
  - `--base <ref>` (defaults to `origin/main` in incremental mode)
  - `--head <ref>` (optional; omitted means working tree + index vs merge-base)
  - `--enforce-mode <observe|lint>` (defaults to `observe`)
- `scripts/quality/incremental.py` CLI:
  - `--repo-root`, `--base`, `[--head]`, `--python`, `--swift`, `--shell`, `--json-dir`, `--enforce-mode`, `--ruff-bin`, `--vulture-bin`, `--lizard-bin`, `--complexipy-bin`, `--swiftlint-bin`, `--shellcheck-bin`.
  - Outputs:
    - `<json_dir>/incremental_summary.json` (schema: `mode`, `enforce_mode`, `base_ref`, `head_ref`, `effective_base`, `is_prospective_merge`, `changed_files_total`, `analyzed_files`, `counts` (`blocking_candidates`, `advisory_findings`, `pre_existing_debt`, `false_positives_filtered`), `blocking_candidates`, `advisory_findings`, `false_positives_filtered`, `duration_seconds`)
    - `<json_dir>/incremental_summary.md` (concise GitHub Step Summary markdown)
  - Exit codes: `0` (clean or observe mode or lint mode with 0 blocking_candidates), `1` (lint mode with >0 blocking_candidates), `2` (Git/tool/CLI failure).

- [ ] **Step 1: Write failing E2E tests in `tests/scripts/test_incremental_e2e.py` and extend `tests/scripts/test-quality-check.sh`**
  `test_incremental_e2e.py` creates real temporary Git repos and runs `./scripts/quality-check.sh --incremental` end-to-end using real pinned Python/Shell tools (and SwiftLint when available, plus shims for Swift/failure modes) covering all 8 required scenarios:
  1. `test_clean_changes_pass_observe_and_lint`
  2. `test_newly_introduced_violations_observe_vs_lint_enforce`
  3. `test_unchanged_legacy_debt_ignored_and_counted_as_pre_existing`
  4. `test_worsened_complexity_in_existing_function_detected_as_advisory`
  5. `test_renamed_and_deleted_files_handled_cleanly` (pure rename = 0 findings; rename+violation = caught; delete = 0 errors)
  6. `test_diagnostics_outside_modified_lines_caused_by_changes` (`F401` on untouched import line, `C901` crossing threshold on untouched `def` line, `SC2034` on untouched shell variable line)
  7. `test_empty_and_irrelevant_changes_exit_zero` (empty diff and docs-only diff)
  8. `test_tool_and_git_execution_failures_exit_two` (bad `--base`, missing binary, crashing tool shim, invalid `--enforce-mode`)
  Plus `test-quality-check.sh` contract assertions verifying `--incremental` invalid args exit non-zero and existing full-repo mode remains unchanged.

- [ ] **Step 2: Run E2E tests to verify failure**
  Run: `.venv/bin/python -m unittest tests/scripts/test_incremental_e2e.py -v`
  Expected: FAIL.

- [ ] **Step 3: Implement `scripts/quality/incremental.py` and extend `scripts/quality-check.sh`**
  - `scripts/quality-check.sh` MUST invoke `"$DEFAULT_REPO_ROOT/scripts/quality/incremental.py"` (from its own script location) while passing `--repo-root "$REPO_ROOT"` so `QUALITY_REPO_ROOT` fixture-repo E2E tests exercise the real incremental engine against synthetic repos.
  - Update `usage()` in `scripts/quality-check.sh` to document `--incremental`, `--base`, `--head`, `--enforce-mode`, and the tri-state exit contract (`0` clean or observe findings or lint mode with 0 blocking candidates; `1` lint mode with blocking candidates; `2` tool/Git/config failure), and verify this in `tests/scripts/test-quality-check.sh`.
  - Verify `scripts/quality-check.sh` still has zero command-position `source`/`.` calls and resolves `PYTHON_BIN` via `$VENV_DIR/bin/python` or `python3`.
  - Ensure base diagnostics/metrics for renames (`R*`) are remapped `old_path -> path` before `diff_analyzer` classification.
  - Keep `incremental.py` clean and modular (helper functions for per-ecosystem execution, CCN <= 10 / CogC <= 15).
  - In `incremental.py`, for `swift` or `python` or `shell`, only materialize base files needed for changed files + scope-level checks (and only run scope-wide Vulture/Lizard-duplication/AST-coupling when an eligible file in that scope actually changed!).

- [ ] **Step 4: Run E2E & contract tests to verify pass**
  Run:
  - `.venv/bin/python -m unittest discover -s tests/scripts -p 'test_incremental_*.py' -v`
  - `bash tests/scripts/test-quality-check.sh`
  - `shellcheck scripts/quality-check.sh tests/scripts/test-quality-check.sh`
  Expected: PASS (0 failures).

- [ ] **Step 5: Commit**
  ```bash
  git add scripts/quality/incremental.py scripts/quality-check.sh tests/scripts/test_incremental_e2e.py tests/scripts/test-quality-check.sh
  git commit -m "feat(quality): wire --incremental Git-aware mode into scripts/quality-check.sh"
  ```

---

### Task 5: CI Workflow Integration (`.github/workflows/quality-check.yml`)

**Files:**
- Modify: `.github/workflows/quality-check.yml`
- Modify: `tests/scripts/test-quality-check.sh`

**Interfaces:**
- `.github/workflows/quality-check.yml`:
  - `actions/checkout@11bd71901bbe5b1630ceea73d27597364c9af683` with `with: fetch-depth: 0` in both jobs.
  - **`python-and-shell-quality` (`ubuntu-latest`):** keeps `pip install -r requirements-quality.txt`, runs `bash tests/scripts/test-quality-check.sh` AND `python -m unittest discover -s tests/scripts -p 'test_incremental_*.py' -v` (shim-based Swift tests run everywhere; real `swiftlint` smoke tests skip only when `swiftlint` is absent on `ubuntu-latest`), keeps full-repo observation step, and adds `--incremental --python --shell --enforce-mode observe`.
  - **`swift-quality` (`macos-15`):** installs `requirements-quality.txt` (in addition to verified `swiftlint==0.65.1`) and runs `python -m unittest discover -s tests/scripts -p 'test_incremental_*.py' -v` with `QUALITY_SWIFTLINT_BIN=/tmp/swiftlint-bin/swiftlint` (fail-closed verification of real SwiftLint incremental paths on macOS!), keeps full-repo `--swift` observation step, and adds `--incremental --swift --enforce-mode observe`.
  - Incremental base/head resolution in both jobs (via `env:` vars, never `${{ }}` inside `run:`): `pull_request` (`HEAD^1..HEAD` if `HEAD^2` exists, else `$PR_BASE_SHA..HEAD`), `push` (`$BEFORE_SHA..HEAD` if non-zero & ancestor exists, else `HEAD~1..HEAD`), `workflow_dispatch` (`HEAD~1..HEAD` if `HEAD~1` exists).
  - Append `incremental_summary.md` + baseline `summary.json` to `$GITHUB_STEP_SUMMARY`.
  - Remains non-blocking (`permissions: contents: read`, NOT in `REQUIRED_CONTEXTS`).

- [ ] **Step 1: Add workflow YAML assertions in `tests/scripts/test-quality-check.sh` for `fetch-depth: 0`, `requirements-quality.txt` + `unittest` discovery in both jobs, and `--incremental` steps**

- [ ] **Step 2: Run `bash tests/scripts/test-quality-check.sh` and confirm new workflow assertions fail**

- [ ] **Step 3: Update `.github/workflows/quality-check.yml`**
  (Carefully avoid any untrusted `${{ ... }}` interpolation in `run:` by passing GitHub event refs via `env:` variables!).

- [ ] **Step 4: Run `bash tests/scripts/test-quality-check.sh` and `shellcheck` to verify pass**

- [ ] **Step 5: Commit**
  ```bash
  git add .github/workflows/quality-check.yml tests/scripts/test-quality-check.sh
  git commit -m "ci(quality): run Git-aware incremental observation checks in quality-check workflow"
  ```

---

### Task 6: Verification, Self-Quality Audit, Historical Validation & Pre-PR Review

- [ ] **Step 1: Run full verification suite:**
  - `.venv/bin/python -m unittest discover -s tests/scripts -p 'test_incremental_*.py' -v`
  - `bash tests/scripts/test-quality-check.sh`
  - `shellcheck scripts/quality-check.sh tests/scripts/test-quality-check.sh`
  - `.venv/bin/python -m pytest backend/tests/test_env_example_coverage.py backend/tests/test_requirements_api.py backend/tests/test_backend_tests_workflow_runs_on_every_pr.py -q`
  - `bash tests/scripts/governance/run-all.sh`
- [ ] **Step 2: Self-quality check of our branch (`origin/main..HEAD`) in both `observe` and `--enforce-mode lint`:**
  - `./scripts/quality-check.sh --incremental --base origin/main --python --shell --enforce-mode lint --json-dir /tmp/quality-self-check`
  - Verify `0` blocking candidates, `0` complexity/Vulture/ShellCheck regressions; fix any findings in our code before Pre-PR review.
- [ ] **Step 3: Historical validation & timing benchmark:**
  - Measure full-repo baseline time (`./scripts/quality-check.sh --python --shell` and `--swift`).
  - Run against PR #230 (`eaeb896e..cc5a79fa`) and QMT P1 PR #232 (`cc5a79fa..9e73650b`), plus negative-control/remediation PRs (#236 `2c2cebdf~1..2c2cebdf`, #237 `97b6f7fc~1..97b6f7fc`, #233 `6b669078~1..6b669078`), measuring execution time, detected regressions, false positives, and missed findings.
- [ ] **Step 4: Pass Independent L2 Pre-PR Review via OMP (`review-routing`), record review block in PR description, push branch, open PR via `gh pr create`, and inspect CI run (`gh pr checks`). Leave PR open.**

---

## Plan Review Record (`review-routing` L2)

```text
Review: Plan (docs/superpowers/plans/2026-12-04-incremental-quality-checks.md)
Tier: L2
Reviewer requested: opencode-go / glm-5.3 / high
Runtime observed: opencode-go / glm-5.3 (OMP v19.1.1, stopReason=stop, tools=[glob, grep, read])
Reason: Cross-ecosystem tooling + Git diff/hunk engine + CI workflow + repository guard invariants
Outcome: PASS (Round 2; Round 1 returned CHANGES_REQUIRED on M-1/M-2/M-3 and m-1..m-5, all verified resolved in Round 2)
Rounds: 2 / 3 / 6
Failed invocations: 0
Fallback / escalation: none
Budget extensions: none
Unresolved blockers: none
```

