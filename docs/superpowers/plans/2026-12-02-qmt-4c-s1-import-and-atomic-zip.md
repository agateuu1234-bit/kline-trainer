# QMT Plan 4c-S1: `import_qmt_stock` & Atomic Zip Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Extract `import_qmt_stock` / `ImportResult` in `backend/import_csv.py` using symlink-safe `*at` / `O_NOFOLLOW` traversal, and make `assemble_from_windows` (plus `generate_one_training_set` / `generate_batch`) in `backend/generate_training_sets.py` write zips atomically via a pinned `output_dir_fd`.

**Architecture:** Both entry points accept an optional caller-pinned directory fd (`staging_dir_fd` / `output_dir_fd`). When provided, all directory walks, probes, temporary file creations, CRC32 readbacks, `os.replace`, and `fsync_dir` run strictly relative to that fd without closing it or re-resolving paths; when omitted, each function opens the root directory itself via `qmt_fsroot.open_root` (no-follow from `/`), holds it for the call, and closes it safely without masking in-flight exceptions. Existing CLI (`_amain_qmt_import`), B2/B4 (`app/scheduler.py`), and `rebuild_training_sets.py` callers keep working without signature changes (with intentional R75-F2 hardening: CLI relative `--input` and `--export-log` are lexically anchored to `Path.cwd()` without `.resolve()`, and any symlinked component along `--input` / `--export-log` fails closed with `PathEscapeError` -> `rc=2`, while `import_qmt_stock` itself resolves relative `export_log_path` inside `staging_dir`).

**Tech Stack:** Python 3.11 (`/Users/maziming/Coding/Prj_Kline trainer/.venv/bin/python`), `pytest` (9.x, CI zero-skip gate), `os.scandir(fd)` / `os.open` / `os.replace(src_dir_fd=, dst_dir_fd=)`, `qmt_fsroot` (read-only reuse), `zipfile`, `pandas`.

**Spec:**
- `docs/superpowers/specs/2026-07-27-qmt-plan4c-pilot-shipment-design.md` (§4.1, §9-1k, §9-2k; R9-F1, R19-F3, R57-F1, R60-F2, R74-F2, R75-F2, R89-F2, R90-F1)
- `docs/superpowers/specs/2026-08-21-qmt-plan4b-slice-map.md` (§1.3 items A/B/C)

---

## Workflow & Governance Context

- **Branch / Base:** `feat/qmt-4c-s1-import-and-atomic-zip` branched from `origin/main` (`ea6d42c6`).
- **Workflow Routing V1.0.0:** **W2 — Standard** (`writing-plans` → Independent L2 Plan Review → Implementation → `verification-before-completion` → Independent L3 Pre-PR Review).
- **Review Routing V1.7.1:** Plan Review = **L2**; Full-branch Pre-PR Review = **L3** (modifies production `*at`/`O_NOFOLLOW` trust boundaries and atomic replacement on core ingest/generation entry points).
- **Baseline Verification:** Targeted baseline passed (`326 passed in 20.18s`, 0 failures, 0 skips) using `/Users/maziming/Coding/Prj_Kline trainer/.venv/bin/python -m pytest tests/test_import_csv.py tests/test_generate_training_sets.py tests/test_rebuild_training_sets.py tests/test_trainingset_contract_fixture.py tests/test_qmt_fsroot.py -q -rs` from `backend/`.

## Global Constraints

- **No-follow everywhere:** Never call `.resolve()` or `os.path.realpath()` in the new `import_qmt_stock` / `assemble_from_windows` trust-boundary paths; use `qmt_fsroot.open_root` / `parent_fd_under` / `open_regular_probe` / `split_components` / `split_relative_components` / `fsync_dir`.
- **No `os.supports_dir_fd` gating (O4-F14):** Call `os.replace(tmp_name, final_name, src_dir_fd=dir_fd, dst_dir_fd=dir_fd)` directly; `os.replace in os.supports_dir_fd` is `False` on macOS even though `src_dir_fd`/`dst_dir_fd` works.
- **Symlink handling differs by role:**
  - `import_qmt_stock`: ANY symlink encountered inside `staging_dir` (directory symlink, dangling symlink, or leaf CSV / `export_log` symlink) MUST raise `qmt_fsroot.PathEscapeError` — never silently skip it as 0 matches.
  - `assemble_from_windows`: Do NOT use `qmt_fsroot.atomic_write_bytes` (which rejects an existing target symlink via `lstat`); use `os.open(tmp_name, O_CREAT | O_EXCL | O_RDWR | O_NOFOLLOW, 0o644, dir_fd=dir_fd)` + `os.replace(..., src_dir_fd=dir_fd, dst_dir_fd=dir_fd)` so a pre-planted symlink at `{code}_{start}.zip` is atomically replaced without following.
- **No circular imports (`test_no_import_cycle`):** `backend/import_csv.py` must NOT top-level import `qmt_ingest` or `generate_training_sets`.
- **Preserve caller mocks & contracts:** Keep `parse_qmt_csv(path, src_period)` 2-positional-arg call arity in `import_qmt_stock` (4 existing tests in `test_import_csv.py` monkeypatch it with 2-arg functions). Preserve `ImportResult` 3 positional fields `(counts, coverage, stock_name)` and all existing `import_qmt_stock` domain exceptions verbatim (`QmtIngestRejected`, `InvalidImportBundleError`, `ImportBusyError`, `ReimportBlockedError`, `LegacyImportBlockedError`, `QmtSchemaError`, `SchemaDriftError`).
- **Preserve deterministic zip & DB contracts:** `ZipInfo.date_time=(1980, 1, 1, 0, 0, 0)`, `ZIP_DEFLATED`, `external_attr=(stat.S_IFREG | 0o644) << 16`, member name `<code>_<start>.db`, `content_hash` = `crc32_hex(zip_bytes)`, and `GeneratedTrainingSet.path = output_dir / f"{stock_code}_{start_datetime}.zip"`.
- **Zero-skip CI:** All tests in `backend/tests/` must pass with 0 failures and 0 skips (`junitxml` check).
- **Forbidden Files (NEVER modify):**
  `backend/qmt_fsroot.py`, `backend/qmt_fetch.py`, `backend/qmt_fetch_run.py`, `backend/qmt_manifest.py`, `backend/qmt_pool.py` (and their `test_qmt_fsroot.py`, `test_qmt_fetch*.py`, `test_qmt_manifest.py`, `test_qmt_pool.py`), `backend/qmt_pilot_db.py`, `docs/governance/**`, `kline_trainer_*`, `ios/**`, `docs/runbooks/**`, `backend/rebuild_training_sets.py`, `backend/generate_rebuild_sql.py`.

## Review Focus

1. **Dangling / intermediate directory symlink in `staging_dir`:** If someone replaces a subdirectory (or plants a dangling symlink) inside `staging_dir`, `entry.is_dir(follow_symlinks=False)` is `False` — without checking `entry.is_symlink()` first, traversal would skip it and report 0 CSV matches (`QmtIngestRejected`), silently downgrading `staging_path_escape` to a per-stock skip (violating R89/R90-F1). Pinned by `test_import_qmt_stock_rejects_symlinked_subdir_and_dangling_symlink` in Task 2.
2. **`export_log_path` lexical vs `.resolve()` escape & external CLI flag:** Calling `.resolve()` on `export_log_path` follows symlinks; conversely, unconditionally requiring `export_log_path` under `staging_dir` breaks CLI `--export-log /external/export_log.csv`. With `staging_dir_fd is not None`, tree-external or `..` paths must raise `PathDisciplineError`; with `staging_dir_fd is None`, external absolute paths must open via `open_root(parent)` + `open_regular_probe` without following symlinks. Pinned by `test_import_qmt_stock_export_log_escape_and_cli_external_path` in Task 2.
3. **FIFO / socket / non-regular file DoS & fd leak in `staging_dir`:** Opening a CSV or `export_log.csv` without `O_NONBLOCK` (`open_regular_probe`) hangs indefinitely on a FIFO or leaks a bare `OSError` on a Unix socket; and failing `S_ISREG` without closing the opened fd leaks fds across pilot's ~100+ stock loop until `EMFILE`. Pinned by `test_import_qmt_stock_rejects_fifo_and_non_regular_files` (including open fd count invariance) in Task 2.
4. **Zip CRC32 computed on the created inode (`output_dir_fd` pinned):** Reading `zip_path` by path or reopening `tmp_name` by name after closing risks hashing a swapped entry or stale path after `output_dir` rename. Opening `tmp_name` with `O_CREAT | O_EXCL | O_RDWR | O_NOFOLLOW`, flushing/`os.fsync`-ing, and calling `seek(0)` + `crc32_hex(raw_fh.read())` on the exact created inode fd enforces inode continuity for the hash before `os.replace` (implemented in `_atomic_write_zip_at`, while `test_assemble_from_windows_reuses_pinned_fd_across_rename` verifies that the hash comes from the pinned directory across rename rather than a decoy at the original path).
5. **Pre-planted symlink at target `{code}_{start}.zip` + mid-write failure cleanup:** Using `qmt_fsroot.atomic_write_bytes` would reject a symlink at target (wrong behavior per spec §4.1), while `ZipFile(zip_path, "w")` follows the symlink and overwrites external files or truncates existing zips on failure. `O_CREAT|O_EXCL|O_RDWR|O_NOFOLLOW` + `os.replace(..., src_dir_fd=, dst_dir_fd=)` + exception `os.unlink(tmp_name, dir_fd=)` replaces the symlink itself without touching the external target and leaves 0 `.tmp` files / preserves existing zip bytes on mid-write failure. Pinned by `test_assemble_from_windows_replaces_target_symlink_without_following` and `test_assemble_from_windows_cleans_tmp_and_preserves_existing_on_error` in Task 3.
   - *Accepted residual (documented):* `backend/rebuild_training_sets.py` (forbidden file) only converts `GenerateSkipException` → `RebuildMismatch`; a swap race between `assert_write_target_is_safe` (`.resolve()`) and `open_root` in `assemble_from_windows` would raise `PathEscapeError` directly. All normal calls pass resolved paths and `test_rebuild_training_sets.py` remains green.

---

### Task 1: Support Named Binary Streams in `parse_qmt_csv`

**Files:**
- Modify: `backend/qmt_normalize.py:85`
- Test: `backend/tests/test_import_csv.py`

**Interfaces:**
- Produces: `parse_qmt_csv(path, src_period: str) -> QmtSource` accepts both `os.PathLike | str` AND any file-like object with a `str` `.name` attribute containing a valid QMT filename (while preserving the exact 2-positional-arg signature).

- [ ] **Step 1: Write the failing test**

Add to `backend/tests/test_import_csv.py`:
```python
def test_parse_qmt_csv_accepts_named_binary_stream_and_rejects_unnamed(tmp_path):
    import io
    from qmt_normalize import parse_qmt_csv

    fname = "000001.SZ_平安_日K线_前复权.csv"
    csv_bytes = (
        "time,open,high,low,close,volume,amount\n"
        "20240102,10.0,10.5,9.8,10.2,1000,10200.0\n"
    ).encode("utf-8")
    p = tmp_path / fname
    p.write_bytes(csv_bytes)

    from_path = parse_qmt_csv(p, "daily")
    stream = io.BytesIO(csv_bytes)
    stream.name = fname
    from_stream = parse_qmt_csv(stream, "daily")

    assert from_stream.code == from_path.code == "000001.SZ"
    assert from_stream.period == from_path.period == "daily"
    assert from_stream.df.equals(from_path.df)

    unnamed = io.BytesIO(csv_bytes)
    with pytest.raises(TypeError):
        parse_qmt_csv(unnamed, "daily")
```

- [ ] **Step 2: Run test to verify it fails**

Run from `backend/`: `"/Users/maziming/Coding/Prj_Kline trainer/.venv/bin/python" -m pytest tests/test_import_csv.py::test_parse_qmt_csv_accepts_named_binary_stream_and_rejects_unnamed -v`
Expected: FAIL with `TypeError: argument should be a str or an os.PathLike object where __fspath__ returns a str, not 'BytesIO'` at `backend/qmt_normalize.py:85`.

- [ ] **Step 3: Implement stream `.name` fallback in `backend/qmt_normalize.py:85`**

Keep `pd.read_csv(path, encoding="utf-8-sig")` unchanged. At line 85, replace `Path(path).name` with:
```python
    raw_name = getattr(path, "name", None)
    fname = Path(raw_name).name if isinstance(raw_name, str) else Path(path).name
    code, _name, period = parse_qmt_filename(fname)
```
Note: `Path` objects have `.name` as `str` (`Path(path.name).name` equals `path.name`), `os.PathLike`/`str` without `.name` fall back to `Path(path).name`, and unnamed `BytesIO` raises `TypeError` as expected.

- [ ] **Step 4: Run test to verify it passes**

Run from `backend/`: `"/Users/maziming/Coding/Prj_Kline trainer/.venv/bin/python" -m pytest tests/test_import_csv.py -v`
Expected: PASS (all tests including the new stream test).

- [ ] **Step 5: Commit**

```bash
git add backend/qmt_normalize.py backend/tests/test_import_csv.py
git commit -m "feat(qmt): allow named binary streams in parse_qmt_csv"
```

---

### Task 2: Extract `ImportResult` and `import_qmt_stock` with `*at` / `O_NOFOLLOW` Traversal

**Files:**
- Modify: `backend/import_csv.py` (around `ImportResult`, `import_qmt_stock`, `_amain_qmt_import`, plus local helper classes/functions in the `--qmt` section)
- Test: `backend/tests/test_import_csv.py`

**Interfaces:**
- Consumes:
  - `qmt_normalize.parse_qmt_csv(path, src_period: str) -> QmtSource` (Task 1)
  - `qmt_fsroot` (read-only): `open_root`, `parent_fd_under`, `open_regular_probe`, `split_components`, `split_relative_components`, `PathDisciplineError`, `PathEscapeError`, `NotARegularFileError`
- Produces:
  - `@dataclass(frozen=True) class ImportResult` with positional fields `(counts: dict[str, int], coverage: Any, stock_name: str)` and optional defaulted fields `daily_first_date: Optional[_dt.date] = None`, `daily_last_date: Optional[_dt.date] = None`, `month_count: Optional[int] = None` *(conscious backward-compatible superset of spec §4.1's 3-field dataclass so `_amain_qmt_import` can stay a pure thin shell printing the exact existing CLI stdout without accessing the raw bundle)*
  - `async def import_qmt_stock(conn, *, staging_dir: Path, stock_code: str, export_log_path: Path, staging_dir_fd: Optional[int] = None) -> ImportResult`
  - Thin shell `_amain_qmt_import(args, conn) -> int` calling `import_qmt_stock` and preserving exact CLI stdout/stderr/`rc=2` behavior (with intentional R75-F2 hardening for symlinked `--input` components).

- [ ] **Step 1: Write the failing tests in `backend/tests/test_import_csv.py`**

Add tests covering all `import_qmt_stock` contracts and Review Focus #1–#3:
1. `test_import_qmt_stock_returns_import_result_with_pinned_and_default_fd(tmp_path, monkeypatch)`:
   - Build valid QMT 1m + daily CSVs under nested `tmp_path / "sub" / "000001.SZ_平安_..."` and `tmp_path / "export_log.csv"` (using `tests._qmt_fixtures` or valid CSV rows + stubbed `write_qmt_stock` checking `conn` is forwarded and `ImportResult` has `(counts, coverage, stock_name)` plus optional summary fields).
   - Run once with `staging_dir_fd=None` (verify `ImportResult` and no fd leak by checking `/dev/fd` or `os.fstat` / `open_root` spy close).
   - Run once with `staging_dir_fd=os.open(tmp_path, os.O_RDONLY | os.O_DIRECTORY)` -> verify caller `staging_dir_fd` remains open (`os.fstat(fd)` succeeds after return) and `ImportResult` matches.
2. `test_import_qmt_stock_pinned_fd_survives_staging_dir_rename(tmp_path, monkeypatch)`:
   - Pin `fd = open_root(str(real_dir))`, rename `real_dir` to `moved_dir`, plant decoy dir with corrupt/different CSVs at original `real_dir` path, call `import_qmt_stock(..., staging_dir=real_dir, export_log_path=real_dir / "export_log.csv", staging_dir_fd=fd)` → verify it reads from `moved_dir` (original inode) and never touches decoy dir.
3. `test_import_qmt_stock_rejects_symlinked_subdir_and_dangling_symlink(tmp_path, monkeypatch)`:
   - Case A: symlinked subdirectory pointing outside `tmp_path` containing valid CSVs → raises `PathEscapeError` (NOT `QmtIngestRejected` 0 matches).
   - Case B: dangling symlink inside `tmp_path` → raises `PathEscapeError`.
   - Case C: leaf CSV symlink (`000001.SZ_平安_1分钟K线_前复权.csv` is a symlink) → raises `PathEscapeError`.
   - Case D: `export_log.csv` is a symlink → raises `PathEscapeError`.
4. `test_import_qmt_stock_export_log_escape_and_cli_external_path(tmp_path, monkeypatch)`:
   - With `staging_dir_fd` supplied: `export_log_path=outside / "export_log.csv"` and `export_log_path=tmp_path / ".." / "export_log.csv"` both raise `PathDisciplineError`; relative `export_log_path=Path("export_log.csv")` succeeds.
   - With `staging_dir_fd=None` (CLI `--export-log` external file): `export_log_path=external_dir / "custom_log.csv"` succeeds via `open_root(parent)` + `open_regular_probe`, while symlinked parent on that external path raises `PathEscapeError`.
5. `test_import_qmt_stock_rejects_fifo_and_non_regular_files(tmp_path, monkeypatch)`:
   - Record open fd count via `len(os.listdir("/dev/fd"))` before the call; replace `export_log.csv` or matched CSV with a FIFO (`os.mkfifo`) → raises `NotARegularFileError` immediately without blocking, AND `len(os.listdir("/dev/fd"))` after the call equals the before count (no fd leak).
6. `test_import_qmt_stock_preserves_domain_exceptions_and_closes_owned_fd(tmp_path, monkeypatch)`:
   - Parametrize over `[QmtIngestRejected, InvalidImportBundleError, ImportBusyError, ReimportBlockedError, LegacyImportBlockedError, QmtSchemaError, SchemaDriftError]` raised inside `build_stock_import` / `write_qmt_stock` → `import_qmt_stock` re-raises exact exception instance unchanged AND still closes self-opened `staging_dir_fd` (verify via `os.open` / `os.close` spy).
7. `test_amain_qmt_import_is_thin_shell_calling_import_qmt_stock(tmp_path, monkeypatch, capsys)`:
   - Monkeypatch `import_csv.import_qmt_stock` with an async spy returning `ImportResult(counts={"monthly": 12, "weekly": 1, "daily": 1, "60m": 1, "15m": 1, "3m": 1}, coverage=..., stock_name="平安", daily_first_date=..., daily_last_date=..., month_count=12)` → run `import_csv.main(_qmt_argv(tmp_path))` → assert `rc == 0`, spy received `conn` and `staging_dir_fd=None`, and stdout contains exact `[B1] period=... rows=...`, `[B1] dense 1m 覆盖：...`, `[B1] 日线：...，月边界数=12`, `[B1] 000001.SZ QMT 导入完成` lines.
   - Verify CLI maps `PathEscapeError` / `PathDisciplineError` / `FileNotFoundError` / `QmtIngestRejected` to `rc == 2` + `[B1] 拒绝导入：` on stderr, and verify real `--input <symlink_dir>/sub` returns `rc == 2` with `PathEscapeError` message on stderr (deliberate R75-F2 CLI no-follow hardening).

- [ ] **Step 2: Run new tests to verify they fail**

Run from `backend/`: `"/Users/maziming/Coding/Prj_Kline trainer/.venv/bin/python" -m pytest tests/test_import_csv.py -k "import_qmt_stock or thin_shell" -v`
Expected: FAIL with `ImportError: cannot import name 'ImportResult' from 'import_csv'`.

- [ ] **Step 3: Implement `ImportResult`, `import_qmt_stock`, and thin `_amain_qmt_import` in `backend/import_csv.py`**

Key implementation design (do NOT top-level import `qmt_ingest` or `generate_training_sets`):
1. Define `@dataclass(frozen=True) class ImportResult` right above `import_qmt_stock` with fields `counts: dict`, `coverage: Any`, `stock_name: str`, `daily_first_date: Optional[_dt.date] = None`, `daily_last_date: Optional[_dt.date] = None`, `month_count: Optional[int] = None`.
2. Add small cohesive local helpers in `import_csv.py`:
   - `@contextlib.contextmanager def _open_regular_stream(dir_fd: int, relpath: str, *, basename: str)`:
     - Pins the parent directory via `parent_fd, leaf = parent_fd_under(dir_fd, relpath)` so `open_regular_probe(parent_fd, leaf, flags=os.O_RDONLY)` only ever receives a single-component `leaf` (avoiding `qmt_fsroot._open_regular_probe`'s `os.stat(relpath, follow_symlinks=False)` fallback re-walking intermediate symlinks), inside `with _CloseFd(parent_fd):`.
     - Immediately checks `if not stat.S_ISREG(st.st_mode):`: closes `fd` without masking exceptions (via `_close_fd_or_note(fd, exc)`) BEFORE raising `NotARegularFileError(basename, st)`.
     - Otherwise wraps `fd` with `os.fdopen(fd, "rb")` (closing `fd` if `os.fdopen` itself fails) inside a `with` block, attaches `.name = basename` on a tiny `_NamedBinaryStream` wrapper delegating `__getattr__` and `__iter__`, and closes the stream cleanly on context-manager exit (both normal return and exception paths).
   - `_scan_qmt_csv_relpaths(root_fd: int, stock_code: str) -> tuple[list[str], list[str]]`:
     - Uses `os.scandir(cur_fd)` recursively.
     - For each entry: if `entry.is_symlink()` → immediately raise `PathEscapeError(relative_path=rel, component=entry.name, errno=errno.ELOOP)`.
     - If `entry.is_dir(follow_symlinks=False)` → open subdir with `os.open(entry.name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=cur_fd)` (mapping `ELOOP`/`ENOTDIR` to `PathEscapeError`), recurse, and close subdir fd safely (never masking pending exception).
     - Else (non-dir, non-symlink entries including FIFOs/sockets): match `fnmatch.fnmatchcase(entry.name, f"{stock_code}_*_1分钟K线_前复权.csv")` and `f"{stock_code}_*_日K线_前复权.csv"`, append sorted relative paths so `_open_regular_stream` probes them and rejects non-regular files with `NotARegularFileError`.
   - `@contextlib.contextmanager def _open_export_log_stream(root_fd: int, staging_dir: Path, export_log_path: Path, *, allow_external: bool)`:
     - If `not export_log_path.is_absolute()`: validate `split_relative_components(export_log_path.as_posix())` and yield from `_open_regular_stream(root_fd, rel, basename=export_log_path.name)`.
     - Else: compare `split_components(str(staging_dir))` and `split_components(str(export_log_path))` lexically (no `.resolve()`).
       - If strictly under `staging_dir`: `rel = "/".join(log_comps[len(stg_comps):])`, yield from `_open_regular_stream(root_fd, rel, basename=export_log_path.name)`.
       - Else if `not allow_external`: raise `PathDisciplineError(f"export_log_path {export_log_path} 落在 staging_dir {staging_dir} 之外")`.
       - Else (`staging_dir_fd is None`, CLI `--export-log`): open parent via `open_root(str(export_log_path.parent))`, yield from `_open_regular_stream(parent_fd, export_log_path.name, basename=export_log_path.name)` inside a `with _CloseFd(parent_fd):` context so `parent_fd` closes safely even if opening or parsing fails.
     - On `FileNotFoundError`: raise `FileNotFoundError(f"export_log 文件不存在：{export_log_path}（--export-log 或默认 <input>/export_log.csv）") from e` so CLI preserves exact error phrasing.
   - In `import_qmt_stock`:
     - Require `conn is not None` (`if conn is None: raise ValueError("import_qmt_stock requires non-None conn holding per-stock session lock")`).
     - Open each matched CSV and `export_log` sequentially inside `with _open_regular_stream(...)` / `with _open_export_log_stream(...)` so every file fd is closed immediately after `parse_qmt_csv(stream, period)` (2 positional args!) / `parse_export_log(log_stream)`.
     - Check missing entries (raising `QmtIngestRejected`), call `build_stock_import`, and call `await write_qmt_stock("", stock_code, stock_name, bundle, conn=conn)` (`conn` is always provided, so `dsn` is unused on this path per `write_qmt_stock` contract).
   - If `len(f_1m_matches) != 1` or `len(f_daily_matches) != 1`: raise `QmtIngestRejected(...)` with the exact existing diagnostic text.
   - Manage self-opened `staging_dir_fd` via an exception-preserving `_CloseFd` context manager (matching `qmt_fsroot._close_or_note` so closing error never replaces `PathEscapeError` or domain exceptions).
3. Refactor `_amain_qmt_import(args, conn) -> int` into a thin shell:
   - Anchor relative `args.input` and relative `args.export_log` lexically to `Path.cwd()` (`raw if raw.is_absolute() else Path.cwd() / raw`, never `.resolve()`), defaulting `export_log_path` to `input_dir / "export_log.csv"`.
   - Call `res = await import_qmt_stock(conn, staging_dir=input_dir, stock_code=args.stock, export_log_path=export_log_path)`
   - Catch `(QmtIngestRejected, InvalidImportBundleError, ImportBusyError, ReimportBlockedError, LegacyImportBlockedError, QmtSchemaError, SchemaDriftError, FileNotFoundError, IsADirectoryError, NotARegularFileError, PathEscapeError, PathDisciplineError)` → print `f"[B1] 拒绝导入：{e}"` to `sys.stderr` and return `2`.
   - Print the exact existing stdout lines using `res.counts`, `res.coverage`, `res.daily_first_date`, `res.daily_last_date`, `res.month_count` (and `args.stock`).

- [ ] **Step 4: Run all `test_import_csv.py` tests to verify pass**

Run from `backend/`: `"/Users/maziming/Coding/Prj_Kline trainer/.venv/bin/python" -m pytest tests/test_import_csv.py -v`
Expected: PASS (all existing + new tests green, 0 skipped).

- [ ] **Step 5: Commit**

```bash
git add backend/import_csv.py backend/tests/test_import_csv.py
git commit -m "feat(qmt): extract import_qmt_stock with O_NOFOLLOW scandir and open_under"
```

---

### Task 3: Atomic `*at` Zip Landing in `assemble_from_windows` and `output_dir_fd` Pass-Through

**Files:**
- Modify: `backend/generate_training_sets.py:422-477,633-765`
- Test: `backend/tests/test_generate_training_sets.py`

**Interfaces:**
- Consumes: `qmt_fsroot` (read-only): `PathDisciplineError`, `fsync_dir`, `open_root`, `split_relative_components`
- Produces:
  - `_build_zip_info(arcname: str) -> zipfile.ZipInfo` (shared by `zip_and_hash` and `assemble_from_windows`)
  - `assemble_from_windows(output_dir: Path, *, stock_code: str, stock_name: str, start_datetime: int, end_datetime: int, windows: dict[str, pd.DataFrame], output_dir_fd: Optional[int] = None) -> GeneratedTrainingSet`
  - `async def generate_one_training_set(conn, stock_code: str, output_dir: Path, rng: Optional[random.Random] = None, max_retries: int = 8, output_dir_fd: Optional[int] = None) -> GeneratedTrainingSet`
  - `async def generate_batch(conn, target_count: int, output_dir: Path, rng: Optional[random.Random] = None, output_dir_fd: Optional[int] = None) -> list`

- [ ] **Step 1: Write the failing tests in `backend/tests/test_generate_training_sets.py`**

Add tests covering `output_dir_fd` optional/passed semantics and Review Focus #4–#5:
1. `test_assemble_from_windows_reuses_pinned_fd_across_rename(tmp_path)`:
   - Pin `fd = qmt_fsroot.open_root(str(real_out))`, rename `real_out` to `moved_out`, create decoy dir at `real_out`.
   - Call `assemble_from_windows(real_out, ..., output_dir_fd=fd)`.
   - Assert `os.fstat(fd)` still works (caller fd NOT closed!), zip exists in `moved_out` with valid `content_hash`, decoy `real_out` is completely empty, and `gts.path == real_out / f"{code}_{start}.zip"`.
2. `test_assemble_from_windows_replaces_target_symlink_without_following(tmp_path)`:
   - Create `outside = tmp_path / "outside.zip"` with sentinel `b"DO-NOT-TOUCH"`.
   - In `out_dir`, pre-plant symlink `out_dir / f"{code}_{start}.zip"` -> `outside`.
   - Call `assemble_from_windows(out_dir, ...)` (both `output_dir_fd=None` and `output_dir_fd=fd`).
   - Assert `outside.read_bytes() == b"DO-NOT-TOUCH"`, target in `out_dir` is now a regular file (`not target.is_symlink()`), and `gts.content_hash == crc32_hex(target.read_bytes())`.
3. `test_assemble_from_windows_cleans_tmp_and_preserves_existing_on_error(tmp_path, monkeypatch)`:
   - Pre-write existing `final_zip` with `b"ORIGINAL-VALID-ZIP"`.
   - Monkeypatch `os.replace` (or `zipfile.ZipFile.writestr`) to raise `OSError("disk full")`.
   - Call `assemble_from_windows(tmp_path, ...)` → assert `OSError` propagates, `final_zip.read_bytes() == b"ORIGINAL-VALID-ZIP"`, and `list(tmp_path.iterdir()) == [final_zip]` (zero `.tmp` leftovers).
4. `test_assemble_from_windows_calls_fsync_dir_and_preserves_determinism(tmp_path, monkeypatch)`:
   - Spy on `generate_training_sets.fsync_dir` → assert called with the active `dir_fd`.
   - Compare bytes and `content_hash` + `ZipInfo` (`date_time == (1980, 1, 1, 0, 0, 0)`, `compress_type == ZIP_DEFLATED`, `external_attr == (S_IFREG | 0o644) << 16`, `namelist == [f"{code}_{start}.db"]`) against `zip_and_hash` output on identical db.
5. `test_assemble_from_windows_rejects_traversal_stock_code_even_with_pinned_fd(tmp_path)`:
   - Test `stock_code` in `("../evil", "/tmp/evil", "a/b", "a\\b", ".", "..", "")` with both `output_dir_fd=None` and `output_dir_fd=fd` → all raise `GenerateSkipException`.
6. `test_generate_batch_end_to_end_with_real_output_dir_fd(tmp_path)` + `test_relative_output_dir_rejected_even_with_pinned_fd(tmp_path, monkeypatch)`:
   - Run `generate_batch(..., output_dir_fd=pinned_fd)` against a renamed pinned directory + decoy directory at original path; assert decoy stays empty, zip lands in original inode, `gts.path` and registered `file_path` are canonical absolute paths matching `content_hash`, and `pinned_fd` remains open; verify relative `output_dir` raises `PathDisciplineError` even when `output_dir_fd` is supplied.

- [ ] **Step 2: Run new tests to verify they fail**

Run from `backend/`: `"/Users/maziming/Coding/Prj_Kline trainer/.venv/bin/python" -m pytest tests/test_generate_training_sets.py -k "pinned_fd or target_symlink or cleans_tmp or fsync_dir or traversal_stock_code or end_to_end_with_real_output_dir_fd" -v`
Expected: FAIL with `TypeError: assemble_from_windows() got an unexpected keyword argument 'output_dir_fd'`.

- [ ] **Step 3: Implement atomic `*at` zip write and `output_dir_fd` pass-through in `backend/generate_training_sets.py`**

1. Extract `_build_zip_info(arcname: str) -> zipfile.ZipInfo` and update `zip_and_hash` to call it (DRY: single source of `date_time`, `ZIP_DEFLATED`, `external_attr`).
2. In `assemble_from_windows(..., output_dir_fd: Optional[int] = None) -> GeneratedTrainingSet`:
   - Validate `stock_code` and `final_name = f"{fname}.zip"` lexically before any filesystem access, and enforce `Path(output_dir).is_absolute()` (raising `PathDisciplineError`) in both `assemble_from_windows` and `generate_one_training_set` regardless of whether `output_dir_fd` is provided:
     - First reject `not stock_code or stock_code in (".", "..") or "/" in stock_code or "\\" in stock_code or "\x00" in stock_code` with `GenerateSkipException(f"{stock_code}: 装配路径逃出 output_dir（拒绝写入，信任边界校验）")` (note: `".._123.zip"`-style names would pass component splitting, so explicitly rejecting `(".", "..", "")` on `stock_code` keeps the guard strict without breaking legacy test codes like `"600519"`, `"X"`, `"Y"`).
     - Also call `split_relative_components(final_name)` (converting `PathDisciplineError` → `GenerateSkipException`) and verify `len(parts) == 1`. Remove the old `.resolve()` check.
   - Build intermediate `.db` inside `tempfile.TemporaryDirectory()` via `build_training_set_sqlite` (unchanged).
   - Acquire `dir_fd`: if `output_dir_fd is None`, `dir_fd = open_root(str(output_dir))` and `owns_fd = True`; else `dir_fd = output_dir_fd`, `owns_fd = False`. Always close `dir_fd` when `owns_fd` without replacing any pending exception.
   - Write zip atomically via `dir_fd`:
     - `tmp_name = f".{final_name}.{os.getpid()}.{os.urandom(6).hex()}.tmp"`
     - `wfd = os.open(tmp_name, os.O_CREAT | os.O_EXCL | os.O_RDWR | os.O_NOFOLLOW, 0o644, dir_fd=dir_fd)`
     - Wrap `wfd` with `os.fdopen(wfd, "w+b")` (closing `wfd` if `fdopen` itself fails), write `_build_zip_info(db_path.name)` + `db_path.read_bytes()` via `zipfile.ZipFile(raw_fh, "w")`, then `raw_fh.flush()`, `os.fsync(raw_fh.fileno())`, `raw_fh.seek(0)`, and compute `content_hash = crc32_hex(raw_fh.read())` directly on the created inode before closing `raw_fh`.
     - Publish with `os.replace(tmp_name, final_name, src_dir_fd=dir_fd, dst_dir_fd=dir_fd)` (never `os.supports_dir_fd` check, never `atomic_write_bytes`).
     - On any `BaseException` before `os.replace` succeeds: `os.unlink(tmp_name, dir_fd=dir_fd)` (ignoring `FileNotFoundError` and never masking the in-flight exception).
     - After `os.replace` succeeds: call `fsync_dir(dir_fd)`.
   - Return `GeneratedTrainingSet(path=output_dir / final_name, content_hash=content_hash, ...)`.
3. Add `output_dir_fd: Optional[int] = None` to `generate_one_training_set` (passed to `assemble_from_windows`) and `generate_batch` (passed to `generate_one_training_set`).

- [ ] **Step 4: Run `test_generate_training_sets.py`, `test_b2_reconnect_integration.py`, `test_rebuild_training_sets.py`, and `test_trainingset_contract_fixture.py`**

Run from `backend/`: `"/Users/maziming/Coding/Prj_Kline trainer/.venv/bin/python" -m pytest tests/test_generate_training_sets.py tests/test_b2_reconnect_integration.py tests/test_rebuild_training_sets.py tests/test_trainingset_contract_fixture.py -v`
Expected: PASS (0 failures, 0 skips).

- [ ] **Step 5: Commit**

```bash
git add backend/generate_training_sets.py backend/tests/test_generate_training_sets.py
git commit -m "feat(qmt): make assemble_from_windows zip write atomic over output_dir_fd"
```

---

### Task 4: Fix macOS `TemporaryDirectory` Symlink Path Compatibility in Two Helper Scripts

**Files:**
- Modify: `backend/scripts/regen_trainingset_contract_fixture.py:34`
- Modify: `backend/scripts/verify_qmt_pg_chain.py:136`

**Interfaces:**
- Consumes: `tests._trainingset_contract_fixture.build_fixture`, `generate_training_sets.generate_one_training_set` (Tasks 3)

- [ ] **Step 1: Update `Path(td)` / `Path(_tmp)` to `.resolve()`**

1. In `backend/scripts/regen_trainingset_contract_fixture.py:34`:
   change `gen = build_fixture(Path(td))` to `gen = build_fixture(Path(td).resolve())`.
2. In `backend/scripts/verify_qmt_pg_chain.py:136`:
   change `out_dir = Path(_tmp)` to `out_dir = Path(_tmp).resolve()`.

- [ ] **Step 2: Verify `regen_trainingset_contract_fixture.py` runs cleanly on macOS without drifting fixture bytes**

Run from repo root:
`"/Users/maziming/Coding/Prj_Kline trainer/.venv/bin/python" backend/scripts/regen_trainingset_contract_fixture.py`
Check `git status` and `git diff -- tests/contract-fixtures/training-set/` (if sqlite version differs on local machine vs committed fixture, run `git checkout -- tests/contract-fixtures/training-set/` so we do NOT unintentionally modify the committed fixture, and confirm `regen_trainingset_contract_fixture.py` exited 0 without `PathEscapeError`).
Also run `"/Users/maziming/Coding/Prj_Kline trainer/.venv/bin/python" -m py_compile backend/scripts/verify_qmt_pg_chain.py` and re-run `test_trainingset_contract_fixture.py`.

- [ ] **Step 3: Commit**

```bash
git add backend/scripts/regen_trainingset_contract_fixture.py backend/scripts/verify_qmt_pg_chain.py
git commit -m "fix(scripts): resolve macOS temp dirs before passing to open_root"
```

---

### Task 5: Guard Mutation Verification, Full Suite CI Check, and L3 Pre-PR Review

**Files:**
- Verify only (no lingering edits after mutation checks are restored)

- [ ] **Step 1: Perform guard mutation verification (restore immediately after each check)**

Temporarily neutralize each security guard one at a time, confirm the targeted unit test fails (turns red), and restore immediately:
1. In `import_csv.py`, remove `if entry.is_symlink():` check in `_scan_qmt_csv_relpaths` → `test_import_qmt_stock_rejects_symlinked_subdir_and_dangling_symlink` must FAIL → restore.
2. In `import_csv.py`, skip the `allow_external` check in `_open_export_log_stream` → `test_import_qmt_stock_export_log_escape_and_cli_external_path` must FAIL → restore.
3. In `import_csv.py`, drop `if not stat.S_ISREG(st.st_mode):` in `_open_regular_stream` → `test_import_qmt_stock_rejects_fifo_and_non_regular_files` must FAIL → restore.
4. In `generate_training_sets.py`, replace `O_NOFOLLOW` or `os.replace` atomic write with direct `ZipFile(zip_path, "w")` → `test_assemble_from_windows_replaces_target_symlink_without_following` and `test_assemble_from_windows_cleans_tmp_and_preserves_existing_on_error` must FAIL → restore.
5. Confirm `git diff` has zero leftover mutation edits.

- [ ] **Step 2: Run full `backend` pytest suite with CI zero-skip XML guard**

Run from `backend/` (matching `.github/workflows/backend-tests.yml`):
```bash
rm -f /tmp/pytest-report-4c-s1.xml
"/Users/maziming/Coding/Prj_Kline trainer/.venv/bin/python" -m pytest tests/ -q -rs --junitxml=/tmp/pytest-report-4c-s1.xml
```
Parse `/tmp/pytest-report-4c-s1.xml` and assert `skipped == 0`, `failures == 0`, `errors == 0`, then remove `/tmp/pytest-report-4c-s1.xml`.
Also verify `git diff --name-only origin/main...HEAD` touches zero forbidden files.

- [ ] **Step 3: Run Independent Pre-PR Review (L3) via OMP (`review-routing` V1.7.1)**

- Tier: **L3** (`codex_sol_high` → fallback `kimi_k31_pro_max`, fresh independent context, `repository_read_only`).
- Review full branch diff `git diff origin/main...HEAD` against 4c spec §4.1, §9-1k, §9-2k, and this plan, plus full pytest & mutation evidence.
- Resolve any valid blocking findings, re-verify full suite after final edit, re-review until `PASS`, and record the Review Routing report in the PR description / completion summary.

---

## Plan Review Record

```text
Review: Plan Review / docs/superpowers/plans/2026-12-02-qmt-4c-s1-import-and-atomic-zip.md
Tier: L2
Reviewer requested: omp / opencode-go / glm-5.3 / high
Runtime observed: provider=opencode-go, model=glm-5.3, stopReason=stop, error=null (effort/billing not independently observable in OMP JSONL)
Reason: W2 standard Plan Review gate covering cross-module *at/O_NOFOLLOW interfaces, CLI/caller mock compatibility, and fd lifecycle contracts.
Outcome: PASS
Rounds: 2 / 3 / 6
Failed invocations: 0
Fallback / escalation: none (Round 1 opencode-go/glm-5.3 returned CHANGES_REQUIRED with 3 Major, 3 Minor, 1 Suggestion; all closed and verified in Round 2 corrective re-review by same reviewer)
Budget extensions: none
Unresolved blockers: none
```
