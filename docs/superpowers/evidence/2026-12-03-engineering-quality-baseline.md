# K-Line Trainer Engineering-Quality Baseline & Assessment

**Base Revision:** `origin/main` @ `7bc3b00eb835f84283c7b45c7805353c7a31e2da`  
**Reproduction Command:** `./scripts/quality-check.sh --json-dir /tmp/kline-quality-evidence` (observation-only, exit `0`)  
**Pinned Local/CI Tool Versions:** `ruff==0.17.6`, `vulture==2.16`, `lizard==1.26.1`, `complexipy==9.0.0`, `swiftlint==0.65.1` (`portable_swiftlint.zip` SHA-256 `c1e429b0599cf1b516f369a2d9ec04eaf0e436f3c12b637df8851fa52ff694d0`), `shellcheck==0.11.0` (local Homebrew; CI uses `ubuntu-latest` runner-installed `shellcheck`).

## Scope Separation

| Scope | Included Paths | Files / Lines (with new tooling) |
| --- | --- | --- |
| **Python Production** | `backend/*.py`, `backend/app/**/*.py` | 21 files / 19,634 lines |
| **Python Tests** | `backend/tests/**/*.py`, `tests/**/*.py` | 44 files / 43,775 lines |
| **Python Scripts / Tools** | `backend/scripts/**/*.py`, `scripts/**/*.py`, `tools/**/*.py`, `.github/scripts/*.py` | 14 files / 7,607 lines |
| **Swift Production** | `ios/Contracts/Sources/**/*.swift`, `ios/KlineTrainer/KlineTrainer/**/*.swift` | 158 files / 22,738 lines |
| **Swift Tests** | `ios/Contracts/Tests/**/*.swift` | 228 files / 52,064 lines |
| **Shell Operational** | `scripts/**/*.sh`, `backend/sql/**/*.sh`, `.claude/hooks/*.sh`, `.github/scripts/*.sh` (excl. `*.test.sh`) | 38 files / 4,534 lines |
| **Shell Tests** | `tests/**/*.sh`, `.github/scripts/catalyst-gate.test.sh` | 8 files / 1,897 lines |
| **Excluded (Historical/Data/Env)** | `docs/**`, `fixtures/**`, `artifacts/**`, `.venv/**`, `.worktrees/**`, `.dev/**`, `.build/**`, `DerivedData/**` | Excluded in `ruff.toml` & `.swiftlint.yml` |

---

## Section A — Deterministic Tool Baseline

> All figures in Section A come directly from tool outputs in `./scripts/quality-check.sh --json-dir /tmp/kline-quality-evidence` and a read-only Python AST import scan (dependency cycles). Zero custom analyzers were added to the repo.

### A.1 Aggregate Summary

| Ecosystem & Tool | Scope | Key Metrics & Counts |
| --- | --- | --- |
| **Python · Ruff (`0.17.6`)** | Production | **389** findings (`E501`: 107, `C901`: 48, `UP045`: 38, `PLR0913`: 29, `PLR0912`: 28, `PLR0915`: 18, `E702`: 17, `B905`: 15, `E402`: 13, `PLR0911`: 11) |
| **Python · Ruff (`0.17.6`)** | Tests | **876** findings (`E501`: 335, `ARG001`: 214, `E402`: 54, `ARG002`: 34, `E702`: 34, `PLR0915`: 30, `C901`: 22, `F811`: 16, `F401`: 14) |
| **Python · Ruff (`0.17.6`)** | Scripts | **86** findings (`E501`: 26, `SIM105`: 10, `PLR0912`: 8, `C901`: 7, `PLR0915`: 6, `F541`: 6, `ARG001`: 5, `PLR0911`: 4) |
| **Python · Complexipy (`9.0.0`)** | Prod / Tests / Scripts | `>15` CogC: **59 / 457** prod (max **195**); **26 / 1955** tests (max **42**); **9 / 93** scripts (max **146**) |
| **Python · Lizard (`1.26.1`)** | Prod / Tests / Scripts | Prod: **12,744** NLOC, **478** funcs, **99** threshold warnings, **1.32%** dup (11 blocks); Tests: **28,972** NLOC, **72** warnings, **9.05%** dup; Scripts: **5,319** NLOC, **13** warnings, **5.17%** dup |
| **Python · Vulture (`2.16`, >=80%)** | Prod / Scripts | **14** prod findings (10 unused `exc_type`/`tb` in `__exit__` methods across 4 files; 4 unused `ancestors` vars in rebuild SQL/scripts); **1** script (`tools/check_spec_consistency.py:349` unused `import copy`). Tests excluded (`test_*` false positives). |
| **Python · AST Import Scan** | Production (21 modules) | **1 mutual import cycle:** `import_csv <-> qmt_ingest` (mitigated via local imports at `backend/import_csv.py:705,777`). Highest fan-out: `qmt_fetch_run` (6), `import_csv`/`qmt_fetch`/`qmt_ingest` (4). Highest fan-in: `qmt_normalize` (8). |
| **Swift · SwiftLint (`0.65.1`)** | Production | **313** findings (**298** Warning, **15** Error): `statement_position` (57), `force_unwrapping` (44), `line_length` (42), `vertical_parameter_alignment` (35), `comma` (19), `cyclomatic_complexity` (18), `trailing_comma` (17), `function_body_length` (11), `file_length` (6), `type_body_length` (6), `function_parameter_count` (4), `force_try` (3), `large_tuple` (2) |
| **Swift · SwiftLint (`0.65.1`)** | Tests | **786** findings (**717** Warning, **69** Error): `force_unwrapping` (297), `line_length` (141), `trailing_comma` (131), `file_length` (23), `type_body_length` (19), `large_tuple` (14), `function_body_length` (12), `force_try` (9), `cyclomatic_complexity` (4), `force_cast` (3) |
| **Swift · Lizard (`1.26.1`)** | Prod / Tests | Prod: **15,581** NLOC, **1,223** funcs, **122** warnings, **5.09%** dup (35 blocks); Tests: **40,990** NLOC, **3,426** funcs, **383** warnings, **18.89%** dup |
| **Shell · ShellCheck (`0.11.0`)** | Operational / Tests | Operational: **32** findings (**4** warning, **1** style, **27** info — `SC2016`: 15, `SC2251`: 10, `SC2164`: 4, `SC2181`: 1, `SC1091`: 1, `SC2329`: 1); Tests: **18** findings (all `info` — `SC2015`: 14, `SC2231`: 3, `SC2016`: 1). New scripts: **0** findings. |

### A.2 Top Deterministic Hotspots (Production)

#### Python Production Complexity, Size, Nesting & Parameters
| Location | CCN (Lizard/Ruff) | CogC (Complexipy/Lizard) | NLOC / Length | Params | Max Nesting |
| --- | --- | --- | --- | --- | --- |
| `backend/qmt_manifest.py:1322` `_require_no_progress_rollback` | 91 / 64 | **195** / 152 | 246 / 464 | 4 | 4 |
| `backend/qmt_fetch_run.py:3565` `_first_time_inflight_recovery` | 62 / 25 | 61 / 61 | 259 / 273 | 5 | 3 |
| `backend/qmt_fetch_run.py:4281` `_handle_copy_stock_exception` | 53 / 31 | **91** / 91 | 317 / 335 | **15** | 5 |
| `backend/qmt_fetch_run.py:1696` `_validate_inflight_recovery_state` | 50 / 30 | 59 / 59 | 133 / 150 | 1 | 3 |
| `backend/generate_rebuild_sql.py:1271` `_verify_p11b_body` | 50 / 27 | 43 / 43 | 156 / 173 | 3 | 2 |
| `backend/qmt_pilot_db.py:1554` `create_pilot_database` | 43 / 33 | 47 / 47 | 229 / 380 | **12** | 3 |
| `backend/qmt_pilot_db.py:947` `_sql_statements` | 39 | 60 | 60 / 109 | 1 | 4 |
| `backend/qmt_pilot_db.py:3229` `init_cluster_marker` | 38 | 37 | 102 / 275 | 5 | 4 |
| `backend/qmt_fetch_run.py:3203` `_run_tier2_recovery` | 36 / 31 | **73** / 73 | 170 / 197 | 5 | **7** |
| `backend/qmt_fetch_run.py:4618` `run_fetch` | 36 / 27 | 64 / 55 | **351 / 405** | **10** | 5 |
| `backend/qmt_fetch_run.py:872` `_finalize_run` | 35 | 43 | 177 / 198 | **16** | 3 |
| `backend/qmt_fetch.py:1278` `copy_stock` | 32 / 22 | 31 / 31 | 91 / 207 | **10** | 3 |

*File size concentration (Python production):* `backend/qmt_fetch_run.py` (5,022 lines; 109 Ruff findings), `backend/qmt_pilot_db.py` (3,503 lines; 47 Ruff), `backend/qmt_manifest.py` (2,394 lines; 17 Ruff), `backend/generate_rebuild_sql.py` (1,903 lines; 50 Ruff), `backend/qmt_fetch.py` (1,484 lines), `backend/qmt_fsroot.py` (1,176 lines). Together these 6 files account for 15,482 of 19,634 Python production lines (78.9%). In contrast, `backend/app/*.py` (8 FastAPI/lease/scheduler files) is concise and low-complexity.

#### Swift Production Complexity, Size, Nesting & Safety Signals
| Location | CCN (Lizard/SwiftLint) | CogC / NS (Lizard) | Size / Params / Safety (SwiftLint) |
| --- | --- | --- | --- |
| `TrainingSetPeriodSemantics.swift:124` `validateAllCandles` | **41** | **61** / 4 | 79 NLOC |
| `ReviewArchiveWrapper.swift:142` `requireNoDuplicateTopLevelKeys` | **38** | **50** / **7** | 29 file SwiftLint findings (custom JSON byte parser) |
| `TrainingEngine.swift:236` `make` | 29 / 14 | 15 / 2 | **1,836** file lines (Error), 435 type lines (Warn), **13** params, 1 `force_try` (`:197`) |
| `TrainingSessionCoordinator.swift:906` `resumePendingReplay` | 24 / 11 | 12 / 4 | **1,556** file lines (Error), **956** class lines (Error), 89-line body |
| `TrainingView.swift` | — | — | **1,005** file lines (Error), 547 struct lines (Warn), `force_unwrapping` (`:983` x3) |
| `DrawingEditRouter.swift` / `ChartContainerView.swift` | — / 22 | — / 2 | 721 / 619 file lines (Warn), 369 / 379+356 type lines (Warn) |
| `TrendLineTool.swift:19` `clipSegmentPoints` / `ChannelTool.swift:48` `visibleGeometry` | 23 / 24 (SL: 15 / 11) | 33 / 13 | 50 / 90 NLOC (body 85 lines) |
| `KLineView+Drawing.swift:16,87` / `AcceptanceJournalDAOImpl.swift:71,122` | — | — | 7–8 function parameters (SwiftLint Warn) |

*Duplication highlights:* `backend/qmt_fetch_run.py` repeats error/report construction and path/fd-cleanup sequences across recovery tiers (`:2816~2837` vs `:2876~2897`, `:4543~4613`). In Swift production, `TrainingSessionCoordinator.swift` repeats pending-slot cleanup/rollback patterns (`:294~305`, `:359~375`, `:640~650`, `:1008~1017`, `:306~326` vs `:934~954`) and `PendingTrainingRepositoryImpl.swift` / `PendingReplayRepositoryImpl.swift` share parallel boilerplate (`:1~26`, `:54~70`).

#### Test & Script Hotspots
- **Monolithic test files:** `backend/tests/test_qmt_fetch_run.py` (8,101 lines; 195 Ruff findings; max test CogC **42**), `test_qmt_pilot_db.py` (7,081 lines), `test_qmt_manifest.py` (7,048 lines); Swift `TrainingSessionPersistenceTests.swift` (1,563 lines; 1,360-line struct), `RenderStateBuilderTests.swift` (1,470 lines), `TrainingEngineDrawingSessionTests.swift` (1,412 lines).
- **Script monoliths:** `backend/scripts/verify_pilot_db_lifecycle.py` (`main` C901=105, CogC=117), `verify_pilot_two_phase_create.py` (`main` C901=77, CogC=146), `tools/check_spec_consistency.py` (`check` C901=51, CogC=119).

---

## Section B — AI-Assisted Engineering Assessment

> Observations below reflect engineering judgment grounded in inspecting the hotspot source files and test suites.

### B.1 Architecture & Coupling
- **Backend split is bifurcated:** The FastAPI serving/lease layer (`backend/app/*.py`) is small, clean, and well-decoupled (`routes` -> `lease_logic`/`lease_repo`, `scheduler` -> `scheduler_logic`). By contrast, the offline QMT ingestion, rebuild, and pilot-DB verification tooling (`backend/qmt_*.py`, `backend/generate_rebuild_sql.py`) consists of multi-thousand-line procedural files with high parameter counts (`10–16` arguments) and dense inline invariants.
- **Layered-inversion cycle (`import_csv <-> qmt_ingest`):** `backend/import_csv.py` exports low-level pure data helpers (`clean`, `compute_indicators`, `to_kline_records`) imported at module top-level by `backend/qmt_ingest.py:13`, while `import_csv.py:705,777` imports `qmt_ingest` locally inside orchestration functions to prevent circular import crashes. It works today, but constrains refactoring and blurs module ownership.
- **iOS/Swift architecture is well-layered at the package level, with feature-file growth hotspots:** `Package.swift` cleanly separates `KlineTrainerContracts` (domain, chart engine, drawing, UI) from `KlineTrainerPersistence` (GRDB/ZIPFoundation/HTTP). Inside `KlineTrainerContracts`, `TrainingEngine.swift` (1,836 lines), `TrainingSessionCoordinator.swift` (1,556 lines), and `TrainingView.swift` (1,005 lines) have accumulated cross-cutting responsibilities (session lifecycle, autosave fences, corrupt-archive cleanup, UI alert state machines).

### B.2 QMT Data Pipeline: Essential Business Complexity vs Accidental Complexity

| Category | Essential Business / Reliability Complexity (Keep) | Unnecessary / Accidental Implementation Complexity (Simplify Over Time) |
| --- | --- | --- |
| **Crash recovery & filesystem safety (`qmt_fetch_run.py`, `qmt_fsroot.py`)** | `dir_fd`-anchored `open_regular_probe`, parent-chain walking, `full_fsync` durability barriers, Tier 1/2/3 recovery state machines, symlink/escape detection, exact `committed_bytes` refund on recovery. | 5,022-line single module mixing CLI/args, recovery tiers, error-report assembly, and batch loop; 10–16 positional/keyword parameter pass-throughs (`_handle_copy_stock_exception` CCN=53/CogC=91, `_finalize_run` 16 params); repeated `RunReport` diagnostic-assembly blocks; 7-level nesting in `_run_tier2_recovery`. |
| **Manifest & rollback invariants (`qmt_manifest.py`)** | Explicit `RecoveryScope` anchoring against frozen universe, verifying atomic paired `(files, pool_order)` removal and monotonic progress guards (`_require_no_progress_rollback`). | Single 464-line validator (`_require_no_progress_rollback`, CCN=91, CogC=195) combining structural checks, recovery-scope diffing, frozen-key checks, and failure-list monotonicity into one deep function instead of composable invariant predicates. |
| **Two-phase Pilot DB & rebuild guards (`qmt_pilot_db.py`, `generate_rebuild_sql.py`)** | Pre-DDL intent logging, content-hashed SQL verification, PG advisory lock reentrancy, SQL transaction-wrapping checks via `pglast`, seven-tuple `EXCEPT ALL` identity gates in `p11b`. | Monolithic 3,503-line `qmt_pilot_db.py` (`create_pilot_database` 380 lines, 12 params); verbose procedural AST/regex checks (`_verify_p11b_body` CCN=50) without table-driven assertion helpers. |

### B.3 Test Quality & Overengineering Signals
- **High rigor, high maintenance drag:** Tests thoroughly verify failure modes (crash recovery, symlink escapes, schema drift, fail-closed CI guards) with zero skipped tests enforced in CI. However:
  1. **Test-file gigantism & fixture duplication:** `test_qmt_fetch_run.py` (8,101 lines, `9.05%` Python test duplication; `18.89%` Swift test duplication) embeds complex setup builders and assertion logic inside 200+ line test functions (`CogC` up to 42).
  2. **Proliferation of source-text guard tests:** Both ecosystems contain source-scanning tests (`test_deployment_source_texts.py`, `test_frozen_contract_texts.py`, `test_insert_schema_version_guard.py`, `SourceGuardScanner.swift`, `DrawingUndoSourceGuardTests.swift`). While some enforce hard boundary invariants (SQL schema version, `.env` coverage, required CI checks), source-text guards are brittle under harmless formatting/refactor changes unless strictly limited to contract-critical patterns.
  3. **Custom JSON byte-scanning in Swift (`ReviewArchiveWrapper.swift`, `LossyDrawingArray.swift`):** Preserving unknown top-level JSON keys and lossy drawing elements explains the custom scanner, but deep hand-rolled byte loops (`NS=7`, `CCN=38`) carry high edge-case bug risk compared to small isolated parser helpers.

---

## Section C — Prioritized Incremental Improvement Plan

| Priority | Target & Action | Rationale, Risk & Dependencies | Expected Benefit & Cost |
| --- | --- | --- | --- |
| **P0 (Low risk, quick wins)** | 1) Break `import_csv <-> qmt_ingest` cycle by extracting `clean` / `compute_indicators` / `to_kline_records` into a small pure `kline_transform.py` (re-exported by `import_csv.py` for compatibility).<br>2) Clean up trivial dead variables (`Vulture` 14 prod + `copy` import in `tools/check_spec_consistency.py`) and fix the 4 ShellCheck warning items (`SC2164`) and 1 style item (`SC2181`). | Eliminates the sole Python circular dependency with zero behavioral change; `import_csv.py` re-exports preserve existing test/caller imports. | **Benefit:** Clearer dependency DAG, safer imports.<br>**Cost:** Small (1–2h, trivial test verification). |
| **P1 (High ROI maintainability)** | Decompose top 3 Python QMT hotspots without changing behavior:<br>1) Split `_require_no_progress_rollback` (`qmt_manifest.py:1322`) into small single-invariant helpers.<br>2) Introduce typed parameter objects/contexts in `qmt_fetch_run.py` (`RunContext`, `_report_for_exception`) to eliminate 10–16 arg signatures and duplicate `RunReport` construction.<br>3) Split `qmt_fetch_run.py` into `qmt_fetch_recovery.py` + `qmt_fetch_run.py`. | **Risk:** Medium — QMT recovery invariants are safety-critical and tightly coupled to 8,101-line `test_qmt_fetch_run.py` monkeypatches.<br>**Dependency:** Must preserve module-level patch targets or update tests in lockstep. | **Benefit:** Drops max CogC from 195 -> <25, cuts file size <1,500 lines.<br>**Cost:** Medium (several small PR slices). |
| **P2 (iOS engine & UI modularization)** | 1) Extract `PendingSlotCleaner` / `AutosaveCoordinator` helpers from `TrainingSessionCoordinator.swift` (deduplicating the 10-site cleanup/rollback pattern).<br>2) Move `TrainingView` alert/dialog state into a dedicated `@Observable` presentation model and split subviews.<br>3) Decompose `validateAllCandles` and `ReviewArchiveWrapper` byte scanner into smaller documented helpers. | **Risk:** Low–Medium — `Swift` compiler + `swift test` + `xcodebuild` catch type/contract regressions immediately; watch `SourceGuardScanner` tests that inspect Swift source strings! | **Benefit:** Eliminates all 3 Swift >1,000-line file errors and `TrainingSessionCoordinator` 956-line class error.<br>**Cost:** Medium (2–3 focused PRs). |
| **P3 (Test & verification ergonomics)** | Split `test_qmt_fetch_run.py` / `test_qmt_pilot_db.py` / `test_qmt_manifest.py` by stage/tier (e.g., `test_qmt_fetch_recovery_tier2.py`) and extract shared test fixture factories; simplify `verify_pilot_*.py` scripts using a shared step-runner helper. | **Risk:** Low (test-only), but keep test discovery intact and preserve exact skip=0 CI semantics. | **Benefit:** Cuts test duplication (`9%` Python / `19%` Swift) and review time.<br>**Cost:** Low–Medium (incremental as files are touched). |

---

## Section D — Lightweight Future Regression-Prevention Strategy

To stop new or worsening complexity/smells **without** requiring upfront remediation of the historical baseline:

1. **Phase 1 (Current PR — Observation Only):** Run `.github/workflows/quality-check.yml` and `./scripts/quality-check.sh` on every PR so reviewers see deterministic counts and hotspot deltas in `$GITHUB_STEP_SUMMARY` while legacy debt stays non-blocking.
2. **Phase 2 (Git Change-Scoped Guard, No Legacy Cleanup Needed):** Once baseline familiarity is established (e.g., after P0), enforce strict checks on **newly added files** (`git diff --name-only --diff-filter=A origin/main...HEAD` passed to `ruff check`, `shellcheck -S warning`, and `swiftlint lint --strict`), and for **modified lines in legacy files**, run JSON reporters (`ruff check --output-format json`, `swiftlint lint --reporter json`, `shellcheck -f json`) on changed files (`--diff-filter=ACM`) and filter diagnostics to added/modified line ranges from `git diff -U0 origin/main...HEAD` (e.g., via `reviewdog` or a small changed-line filter; note that `ruff check --diff` outputs autofix patch diffs rather than Git change-scoped lint filtering). Pair with review-time checks (`engineering-quality` heuristic: flag any *new* function with CCN > 10 or CogC > 15 or any *existing* hotspot whose CCN/CogC increased vs `origin/main`).
3. **Phase 3 (Selective Ratchet):** After P1/P2 refactor a module below thresholds, add it to an explicit strict-lint allowlist (or raise repo-wide floors gradually) rather than flipping global blocking thresholds across untouched legacy files.

---

## Section E — Remaining Limitations & Uncovered Gaps

1. **Swift dead code & cross-file unused symbols:** `swiftlint lint` runs syntax/file-local checks without compiler type-checking (`unused_declaration` and `unused_import` require `swiftlint analyze` with an `xcodebuild` log, or `periphery`). Cross-file dead code in Swift is therefore **not** covered in this lightweight baseline.
2. **Swift cognitive complexity & duplication depth:** `lizard` computes Swift CCN, Cognitive Complexity, nesting, and token-level duplicate blocks, but lacks Swift-compiler AST resolution and flags short SwiftUI view DSL modifiers (`HomeView`/`HistoryActionSheet`/`SettlementView`) alongside real logic duplication.
3. **CI `shellcheck` version drift:** Local runs use pinned Homebrew `shellcheck==0.11.0`, whereas `.github/workflows/quality-check.yml` uses the `ubuntu-latest` runner's preinstalled `shellcheck` to avoid extra apt/binary setup. PR #225 CI Run `47043868892` verified that `ubuntu-latest` currently runs `shellcheck 0.11.0` (matching local `0.11.0`), though minor rule differences remain possible across future runner image updates.
4. **Python import-cycle check:** Executed via read-only AST inspection for this baseline (`import_csv <-> qmt_ingest` detected) rather than adding a custom analyzer script to the repo.
5. **Runtime/DB verification tests (`backend/scripts/verify_pilot_*.py`):** Analyzed statically only; live PostgreSQL/NAS execution is outside this static-analysis baseline.
