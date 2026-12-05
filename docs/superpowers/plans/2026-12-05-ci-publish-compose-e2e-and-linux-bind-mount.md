# Implementation Plan: Wire `publish_compose_e2e.py` and Real Linux `mount --bind` Tests into CI

**Date**: 2026-12-05  
**Branch**: `ci/qmt-e2e-and-linux-bind-mount` (from `origin/main` @ `42de6c54`, includes PR #250)  
**Workflow Level**: W2 — Standard (`workflow-routing`), L2 Plan Review & L2 Full-Branch Pre-PR Review (`review-routing`)  
**Sources of Truth**:
- User task: `publish_compose_e2e.py 接入 CI + Linux mount - │ 重构遗留 │ 补齐 PR #250`
- PR #250 (`42de6c54`): `.github/workflows/schema-smoke.yml` (`pilot-pg-integration` pattern)
- QMT P1 refactoring plan (`docs/superpowers/plans/2026-12-04-qmt-p1-engineering-quality-refactoring.md` §3.1/§4): host-level Linux kernel `mount --bind` verification gap on macOS

---

## 1. Goal, Scope & Invariant Boundaries

### 1.1 Goal
Close the two remaining QMT CI / host-level verification gaps after PR #250:
1. Wire `backend/tests/publish_compose_e2e.py` (real Pilot PG 15.12 + full Docker Compose `db` + `api` E2E roundtrip) into `.github/workflows/schema-smoke.yml` as sibling job `publish-compose-e2e` (`Publish Compose E2E`) with 0-skip JUnit XML gate.
2. Add real Linux kernel `mount --bind` integration tests in `backend/tests/linux_bind_mount_integration.py` exercising `/proc/self/fdinfo/<fd>` `mnt_id` boundary enforcement in `backend/qmt_staging_fs.py` and `backend/qmt_staging.py`, and wire them into `.github/workflows/schema-smoke.yml` as sibling job `linux-bind-mount-integration` (`Linux bind-mount fence integration`) running under `sudo unshare --mount --propagation private` with 0-skip JUnit XML gate.
3. Expand `schema-smoke.yml` `on.pull_request.paths` and add regression guards in `backend/tests/test_qmt_pilot_db.py` while keeping all changed Python test code clean under Ruff, Lizard, Complexipy, and Vulture.

### 1.2 Files Changed vs. Untouched Invariant Boundaries
**Files to create / modify**:
- `docs/superpowers/plans/2026-12-05-ci-publish-compose-e2e-and-linux-bind-mount.md` (this plan + §3.1 verification evidence + §4 independent review records)
- `backend/tests/linux_bind_mount_integration.py` (new, intentionally without `test_` prefix)
- `.github/workflows/schema-smoke.yml` (add `publish-compose-e2e` and `linux-bind-mount-integration` jobs + expand `on.pull_request.paths`)
- `backend/tests/publish_compose_e2e.py` (update top docstring lines 1-10 to document CI wiring in `schema-smoke.yml`)
- `backend/tests/test_qmt_pilot_db.py` (refactor workflow guard helpers and add `test_schema_smoke_wires_publish_compose_e2e` and `test_schema_smoke_wires_linux_bind_mount_integration`)

**Untouched Invariant Boundaries**:
- `.github/workflows/backend-tests.yml` — **NEVER modify** (pinned byte-for-byte by `backend/tests/test_backend_tests_workflow_runs_on_every_pr.py`).
- `backend/docker-compose.yml`, `backend/docker-compose.pilot.yml`, `backend/Dockerfile` — untouched.
- `backend/qmt_staging_fs.py`, `backend/qmt_staging.py`, `backend/qmt_fsroot.py` — untouched production boundary code (tested as-is).
- No `pytest.skip()` anywhere in `publish_compose_e2e.py` or `linux_bind_mount_integration.py` (fail closed with `pytest.fail(...)` on missing prerequisites).
- No `.ruff_cache` or root-owned files left in the workspace.

---

## 2. Detailed Implementation Design

### 2.1 `backend/tests/linux_bind_mount_integration.py`
Intentionally named without `test_*.py` so offline 0-skip `Backend Tests` excludes it.
- **Precondition guard `_require_linux_bind_mount_env() -> tuple[str, str]`**:
  - Uses `pytest.fail(...)` (never `pytest.skip`) if `not sys.platform.startswith("linux")`, `/proc/self/fdinfo` is absent, `mount`/`umount` cannot be resolved (`shutil.which` with `/usr/bin:/bin:/usr/sbin:/sbin` fallback), or `os.geteuid() != 0`.
- **Mount helper `_bind_mount(source: Path, target: Path)`**:
  - Runs `mount --bind <source> <target>` (`check=True`) and always unmounts in `finally` (`umount <target>`). On `umount` failure: raises `RuntimeError` if no primary exception is active, or calls `exc.add_note(...)` if a primary exception is active.
- **Kernel-state proof helper `_assert_same_dev_bind_mount_kernel_state(parent_fd: int, child_fd: int)`**:
  - Proves `os.fstat(parent_fd).st_dev == os.fstat(child_fd).st_dev` (same device), `".."` under `child_fd` matches `(parent_st.st_dev, parent_st.st_ino)`, and `qmt_staging_fs._read_linux_mount_id(parent_fd) != qmt_staging_fs._read_linux_mount_id(child_fd)` — demonstrating that `st_dev` and `..` alone cannot catch Linux same-device `mount --bind` and real kernel `mnt_id` does.
- **Real Linux staging helpers**:
  - `_write_minimal_source_tree(base: Path) -> Path`: creates minimal valid `1分钟K线_前复权/`, `日K线_前复权/`, and `export_log.csv` (`600000.SH`, `000001.SZ`).
  - `_staging_opts(src: Path, stg: Path) -> qmt_staging.StagingOptions`: `allow_ephemeral_fs_for_test=True`, `fs_type_probe=None` (exercises real Linux `statfs`/`fstatfs`).
  - `_create_sealed_staging(tmp_path: Path) -> tuple[Path, Path]`: opens real `open_staging_session`, seals `status="completed", source_verified=1`, closes session, and asserts `verify_staging_clean` passes before mounting.
- **4 test cases**:
  1. `test_real_linux_bind_mount_clean_dir_contents_blocks_and_preserves_target`: bind-mounts `external` onto `parent/bind_sub`; verifies `_assert_same_dev_bind_mount_kernel_state`; asserts `assert_child_dir_same_dev` and `clean_dir_contents` both raise `StagingBoundaryError` (`mount_id`); confirms `external/precious.csv` is preserved; then after unmount verifies positive control `clean_dir_contents` cleans a normal subdir.
  2. `test_real_linux_self_bind_mount_blocks_even_same_inode`: self-bind-mounts `sub` onto `sub` (same `st_dev`, same `st_ino`, same `..`, only `mnt_id` differs); asserts `clean_dir_contents` raises `StagingBoundaryError` (`mount_id`) and preserves `sub/precious.csv`.
  3. `test_real_linux_bind_mount_on_staging_tmp_and_nested_tmp_blocks_session_open`: bind-mounts `external_tmp` onto `stg/tmp` (asserts `open_staging_session` and `verify_staging_clean` raise `StagingBoundaryError` matching `"mount_id"`, data intact); unmounts, `mkdir`s `stg/tmp/nested_bind`, then bind-mounts `external_nested` onto `stg/tmp/nested_bind` (asserts `open_staging_session` hits `clean_dir_contents` and raises `StagingBoundaryError` matching `"mount_id"`, data intact).
  4. `test_real_linux_bind_mount_on_staging_committed_blocks_open_and_verify`: bind-mounts `external_committed` onto `stg/committed`; asserts `open_staging_session` and `verify_staging_clean` both raise `StagingBoundaryError` matching `"mount_id"` and preserve `precious_committed.csv`.

### 2.2 `.github/workflows/schema-smoke.yml` & `publish_compose_e2e.py` Docstring
- Preserve `permissions: {contents: read}`, `on.push.branches: [main]`, and existing jobs `postgres-runtime-smoke`, `sqlite-runtime-smoke`, `pilot-pg-integration`.
- Update `on.pull_request.paths` to cover:
  - `'backend/*.py'` (replaces single-file `'backend/qmt_pilot_db.py'` so all backend root modules are covered)
  - `'backend/app/**'`
  - `'backend/sql/**'`
  - `'backend/Dockerfile'`
  - `'backend/docker-compose.yml'`
  - `'backend/docker-compose.pilot.yml'`
  - `'backend/requirements.txt'`
  - `'backend/requirements-api.txt'`
  - `'backend/requirements-test.txt'`
  - `'backend/tests/pilot_pg_integration.py'`
  - `'backend/tests/publish_compose_e2e.py'`
  - `'backend/tests/linux_bind_mount_integration.py'`
  - `'backend/tests/_qmt_fixtures.py'`
  - `'backend/tests/test_schema.py'`
  - existing runbooks, `'ios/sql/**'`, `'.github/workflows/schema-smoke.yml'`
- Add sibling job `publish-compose-e2e` (`name: Publish Compose E2E`, `runs-on: ubuntu-latest`, `timeout-minutes: 20`):
  - Pinned checkout + Python 3.11; installs pinned `pytest==`, `pandas==`, `numpy==` from `backend/requirements-test.txt` and `asyncpg==` from `backend/requirements.txt` (`set -euo pipefail`).
  - Starts Pilot PG (`docker compose -f backend/docker-compose.pilot.yml up -d --wait`), runs `python -m pytest backend/tests/publish_compose_e2e.py -q -rs --junitxml="${RUNNER_TEMP:-/tmp}/publish-compose-e2e-pytest.xml" || rc=$?` with JUnit XML verification (`tests > 0`, `skipped == 0`, `failures == 0`, `errors == 0`, `exit $rc`), dumps logs on `failure()`, tears down `down -v` on `always()`.
- Add sibling job `linux-bind-mount-integration` (`name: Linux bind-mount fence integration`, `runs-on: ubuntu-latest`, `timeout-minutes: 10`):
  - Pinned checkout + Python 3.11; installs pinned `pytest==`, `pandas==`, `numpy==` from `backend/requirements-test.txt` (`set -euo pipefail`).
  - Captures `py_bin=$(command -v python)` and `junit_xml="${RUNNER_TEMP:-/tmp}/linux-bind-mount-pytest.xml"`, pre-creates `"$junit_xml"` so runner retains ownership, runs `sudo unshare --mount --propagation private -- "$py_bin" -B -m pytest backend/tests/linux_bind_mount_integration.py -q -rs -p no:cacheprovider --junitxml="$junit_xml" || rc=$?`, verifies JUnit XML (`tests > 0`, `skipped == 0`, `failures == 0`, `errors == 0`), and `exit $rc`.
- Update `backend/tests/publish_compose_e2e.py` lines 1-10 docstring to document CI wiring in `.github/workflows/schema-smoke.yml` (`publish-compose-e2e`).

### 2.3 Regression Guards in `backend/tests/test_qmt_pilot_db.py`
Refactor the workflow guard section into small, low-complexity helpers (`CCN <= 10`, `CogC <= 15`) and cover all three `schema-smoke.yml` integration jobs:
- `test_schema_smoke_wires_pilot_pg_integration` (updated to assert `backend/qmt_pilot_db.py` is matched by `on.pull_request.paths` via `'backend/*.py'`)
- `test_schema_smoke_wires_publish_compose_e2e`
- `test_schema_smoke_wires_linux_bind_mount_integration`
Verifying `permissions`, `on.push.branches`, concrete path matching against `on.pull_request.paths`, pinned action SHAs, Python 3.11, exact pip dependency extractions, compose lifecycle steps (`up -d --wait`, `logs` on `failure()`, `down -v` on `always()`), `sudo unshare --mount --propagation private` + `-B` + `-p no:cacheprovider`, and the JUnit XML 0-skip gate.

---

## 3. Verification Strategy & Evidence

### 3.1 Verification Ledger (Populated After Execution)
| Check | Scope | Result |
| --- | --- | --- |
| Offline targeted suite | `test_qmt_pilot_db.py`, `test_backend_tests_workflow_runs_on_every_pr.py`, `test_insert_schema_version_guard.py`, `test_schema.py`, `test_qmt_staging.py` | `82 passed in 2.18s` (0 skipped) |
| Collection check (non-`test_*` suites) | `pilot_pg_integration.py`, `publish_compose_e2e.py`, `linux_bind_mount_integration.py` | `9 tests collected in 0.21s` (3 + 2 + 4, 0 errors) |
| Governance offline suite | `bash tests/scripts/governance/run-all.sh` | `ALL GREEN` (15 pytest + verify-required-checks + admin-runbook) |
| Spec consistency | `python3 tools/check_spec_consistency.py` | `✅ 一致性检查全过` |
| Static quality (changed Python files) | `ruff check`, `lizard`, `complexipy`, `vulture` on `linux_bind_mount_integration.py`, `publish_compose_e2e.py`, `test_qmt_pilot_db.py` | Ruff `All checks passed!`; Lizard 0 warnings / `0.00%` dup on new module; Complexipy all <= 7 (max 15); Vulture 0 findings |
| Real local Docker Pilot PG + Compose E2E | `pilot_pg_integration.py` + `publish_compose_e2e.py` (0-skip JUnit XML) | `5 passed in 22.61s` (`tests=5 skipped=0 failures=0 errors=0`), `down -v` cleaned |
| Real Linux kernel `mount --bind` (privileged Linux Docker `:ro`) | `linux_bind_mount_integration.py` under `unshare --mount --propagation private` (0-skip JUnit XML) | `4 passed in 0.19s` (`tests=4 skipped=0 failures=0 errors=0`) |
| Full offline backend suite | `backend/tests` (`pytest`) | `978 passed, 29 skipped in 66.38s` (all 29 skipped in `test_nas_expose_watchdog_flock.py` on macOS; non-`test_*` suites excluded) |
| Incremental quality checks | `./scripts/quality-check.sh --incremental --python --shell --base origin/main --head HEAD` | `blocking=0 advisory=0 pre_existing=0 fp_filtered=0 (0.455s)` |
| Live GitHub Actions PR CI | PR checks for `schema-smoke` jobs + `backend pytest (full suite)` + `codeowners-config-check` + `quality-check` | _pending PR_ |

---

## 4. Independent Review Records (`review-routing` §5)

```text
Review: Plan Review — docs/superpowers/plans/2026-12-05-ci-publish-compose-e2e-and-linux-bind-mount.md
Tier: L2
Reviewer requested: omp_review / opencode-go / glm-5.3 / high (repository_read_only)
Runtime observed: opencode-go / glm-5.3 (39 read-only tool calls: read, grep; exit=0; stderr empty)
Reason: CI workflow expansion, real Docker Compose E2E wiring, and privileged mount-namespace Linux mount --bind integration design
Outcome: PASS
Rounds: 1 / 3 / 6
Failed invocations: none
Fallback / escalation: none
Budget extensions: none
Unresolved blockers: none (4 Minor refinements applied: glob matching note for backend/qmt_pilot_db.py under backend/*.py, explicit mkdir for stg/tmp/nested_bind, timeout-minutes 20 for publish-compose-e2e, and pre-created runner-owned JUnit XML path before sudo)
```

```text
Review: Full-Branch Pre-PR Review — ci/qmt-e2e-and-linux-bind-mount @ 7aeef55b2d52bdde6a0a27effbc1c2d353c00a7d (base origin/main @ 42de6c54b4ccbd31e4373e8b1f18a3ba6fa06bb0)
Tier: L2
Reviewer requested: omp_review / opencode-go / glm-5.3 / high (repository_read_only)
Runtime observed: opencode-go / glm-5.3 (28 read-only tool calls: read, grep; exit=0; stderr empty)
Reason: Full-branch Pre-PR review for schema-smoke CI expansion, Docker Compose E2E, Linux mount --bind tests, and workflow guard tests
Outcome: PASS
Rounds: 1 / 3 / 6
Failed invocations: none
Fallback / escalation: none
Budget extensions: none
Unresolved blockers: none (1 Minor note on fnmatch segment semantics in _single_pattern_matches; 1 Suggestion)
```
