# backend/qmt_pilot_audit.py
"""Staging/source integrity verification, provenance audit, and pool consumption."""
from __future__ import annotations

from collections.abc import Awaitable, Callable
from contextlib import ExitStack
import os
from pathlib import Path
import posixpath
from typing import Any

from generate_training_sets import SCHEMA_VERSION
from qmt_fetch import PERIOD_DIRS
from qmt_fsroot import (
    BoundaryError,
    PathDisciplineError,
    PathEscapeError,
    assert_distinct_inodes,
    close_fd_or_note,
    open_root,
)
from qmt_pilot_report import MARKET_ORDER, PilotSession, PilotVerdictError
from qmt_staging import (
    COMMITTED_DIR_NAME,
    EXPORT_LOG_NAME,
    StagingError,
    StockRecord,
    read_regular_file_digest,
    verify_staging_clean,
)
from training_set_validate import (
    ExpectedTrainingSetSpec,
    TrainingSetValidationError,
    ValidatedTrainingSet,
    validate_training_set_zip,
)

_SELECT_TRAINING_SETS_SQL = """
SELECT stock_code, stock_name, start_datetime, end_datetime,
       schema_version, file_path, content_hash
FROM public.training_sets
ORDER BY stock_code, start_datetime
"""

_SELECT_PROVENANCE_SQL = """
SELECT stock_code, sha_1m, sha_daily
FROM public.pilot_stock_source
"""


def read_staging_pair_hashes(committed_fd: int, rec: StockRecord) -> tuple[str, str]:
    """Read and verify 1m/daily CSV digests under sealed staging ``committed/``."""
    stock_fd = -1
    try:
        stock_fd = os.open(
            rec.stock_code,
            os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW,
            dir_fd=committed_fd,
        )
        base_1m = posixpath.basename(rec.rel_1m)
        base_daily = posixpath.basename(rec.rel_daily)
        b_1m, s_1m = read_regular_file_digest(stock_fd, base_1m)
        b_daily, s_daily = read_regular_file_digest(stock_fd, base_daily)
    except (OSError, StagingError, PathEscapeError, BoundaryError) as exc:
        raise PilotVerdictError(
            "FAIL_STAGING_INTEGRITY",
            f"读取 staging committed/{rec.stock_code} 失败: {exc}",
        ) from exc
    finally:
        if stock_fd >= 0:
            close_fd_or_note(stock_fd, None)

    if (b_1m, s_1m) != (rec.bytes_1m, rec.sha256_1m) or (b_daily, s_daily) != (
        rec.bytes_daily,
        rec.sha256_daily,
    ):
        raise PilotVerdictError(
            "FAIL_STAGING_INTEGRITY",
            f"{rec.stock_code} committed CSV 摘要与 staging.sqlite3 不一致",
        )
    return s_1m, s_daily


def verify_source_pair(
    src_fd: int | None, rec: StockRecord, sha_1m: str, sha_daily: str
) -> None:
    """Compare raw QMT source 1m/daily CSVs against committed staging digests."""
    if src_fd is None:
        return
    src_rel_1m = f"{PERIOD_DIRS[0]}/{posixpath.basename(rec.rel_1m)}"
    src_rel_daily = f"{PERIOD_DIRS[1]}/{posixpath.basename(rec.rel_daily)}"
    try:
        src_b1, src_s1 = read_regular_file_digest(src_fd, src_rel_1m)
        src_bd, src_sd = read_regular_file_digest(src_fd, src_rel_daily)
    except StagingError as exc:
        raise PilotVerdictError(
            "FAIL_SOURCE_VERIFICATION",
            f"{rec.stock_code} 源 CSV 读取失败: {exc}",
        ) from exc
    if (src_b1, src_s1) != (rec.bytes_1m, sha_1m) or (src_bd, src_sd) != (
        rec.bytes_daily,
        sha_daily,
    ):
        raise PilotVerdictError(
            "FAIL_SOURCE_VERIFICATION",
            f"{rec.stock_code} 源 CSV 与 staging 不一致",
        )


def validate_artifact(
    out_dir: str,
    out_fd: int,
    *,
    expected: ExpectedTrainingSetSpec,
    error_prefix: str,
    schema_version: int | None = None,
) -> ValidatedTrainingSet:
    """Validate one output ``.zip`` against DB/generator metadata and iOS semantics."""
    if schema_version is not None and schema_version != SCHEMA_VERSION:
        raise PilotVerdictError(
            "FAIL_ARTIFACT_INVALID",
            f"{expected.stock_code} 训练组 schema_version={schema_version} != {SCHEMA_VERSION}",
        )
    try:
        validated = validate_training_set_zip(
            Path(out_dir) / expected.relative_path, dir_fd=out_fd, expected=expected
        )
        assert not isinstance(validated, tuple)
        return validated
    except TrainingSetValidationError as exc:
        raise PilotVerdictError(
            "FAIL_ARTIFACT_INVALID", f"{error_prefix}: {exc}"
        ) from exc


def validate_generated_artifact(
    out_dir: str, out_fd: int, code: str, gts: Any
) -> ValidatedTrainingSet:
    """Validate a freshly generated training-set ZIP returned by ``generate_one_training_set``."""
    return validate_artifact(
        out_dir,
        out_fd,
        expected=ExpectedTrainingSetSpec(
            relative_path=gts.rel_file_path,
            stock_code=gts.stock_code,
            stock_name=gts.stock_name,
            start_datetime=gts.start_datetime,
            end_datetime=gts.end_datetime,
            crc32=gts.content_hash,
        ),
        error_prefix=f"{code} 新生成训练组校验失败",
    )


def _open_and_verify_source(session: PilotSession, stack: ExitStack) -> None:
    if session.norm_source is None:
        return
    assert session.snapshot is not None
    try:
        src_fd = open_root(session.norm_source, create_leaf=False)
        stack.callback(close_fd_or_note, src_fd, None)
        session.src_fd = src_fd
        assert_distinct_inodes(
            {"staging": session.stg_fd, "out": session.out_fd, "source": src_fd}
        )
        s_bytes, s_sha = read_regular_file_digest(src_fd, EXPORT_LOG_NAME)
    except (
        OSError,
        StagingError,
        BoundaryError,
        PathDisciplineError,
        PathEscapeError,
    ) as exc:
        raise PilotVerdictError(
            "FAIL_SOURCE_VERIFICATION", f"打开或读取源目录失败: {exc}"
        ) from exc
    if (s_bytes, s_sha) != (
        session.snapshot.run.export_log_bytes,
        session.snapshot.run.export_log_sha256,
    ):
        raise PilotVerdictError(
            "FAIL_SOURCE_VERIFICATION", "源 export_log.csv 与 staging/SQLite 不一致"
        )


def _open_committed_dir(session: PilotSession, stack: ExitStack) -> None:
    try:
        committed_fd = os.open(
            COMMITTED_DIR_NAME,
            os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW,
            dir_fd=session.stg_fd,
        )
        stack.callback(close_fd_or_note, committed_fd, None)
        session.committed_fd = committed_fd
    except OSError as exc:
        raise PilotVerdictError(
            "FAIL_STAGING_INTEGRITY", f"无法打开 staging committed 目录: {exc}"
        ) from exc


def prepare_staging_and_source(session: PilotSession, stack: ExitStack) -> None:
    """Verify staging integrity, optional raw source root, and open committed/ dir fd."""
    try:
        session.snapshot = verify_staging_clean(
            session.norm_staging,
            allow_ephemeral_fs_for_test=session.options.allow_ephemeral_fs_for_test,
            fs_type_probe=session.options.fs_type_probe,
        )
    except StagingError as exc:
        raise PilotVerdictError(
            "FAIL_STAGING_INTEGRITY", f"staging 门禁校验失败: {exc}"
        ) from exc

    _open_and_verify_source(session, stack)
    _open_committed_dir(session, stack)
    assert session.snapshot is not None
    session.universe_market = {
        code: market
        for market, codes in session.snapshot.universe.items()
        for code in codes
    }


def _group_and_check_ts_rows(
    ts_rows: list[Any], universe_market: dict[str, str]
) -> dict[str, Any]:
    by_stock: dict[str, Any] = {}
    counts: dict[str, int] = {}
    for row in ts_rows:
        code = str(row["stock_code"])
        counts[code] = counts.get(code, 0) + 1
        if counts[code] > 1:
            raise PilotVerdictError(
                "FAIL_SET_CARDINALITY",
                f"{code} 在 training_sets 存在多条活跃行 (>1)",
            )
        if code not in universe_market:
            raise PilotVerdictError(
                "FAIL_SET_CARDINALITY",
                f"{code} 不在冻结 staging 候选池中",
            )
        by_stock[code] = row
    return by_stock


async def audit_existing_rows(session: PilotSession) -> None:
    """Audit all active DB rows against staging/source digests, provenance, and ZIPs."""
    assert session.snapshot is not None
    ts_rows = await session.conn.fetch(_SELECT_TRAINING_SETS_SQL)
    prov_rows = await session.conn.fetch(_SELECT_PROVENANCE_SQL)
    prov_map = {
        str(r["stock_code"]): (str(r["sha_1m"]), str(r["sha_daily"]))
        for r in prov_rows
    }
    row_by_stock = _group_and_check_ts_rows(ts_rows, session.universe_market)

    active: dict[str, ValidatedTrainingSet] = {}
    market_counts = {m: 0 for m in MARKET_ORDER}
    for code, row in row_by_stock.items():
        rec = session.snapshot.committed_stocks.get(code)
        if rec is None:
            raise PilotVerdictError(
                "FAIL_STALE_GENERATION",
                f"{code} 已存在 training_sets 行，但不在 staging committed 集合中",
            )
        sha_1m, sha_daily = read_staging_pair_hashes(session.committed_fd, rec)
        verify_source_pair(session.src_fd, rec, sha_1m, sha_daily)
        if prov_map.get(code) != (sha_1m, sha_daily):
            raise PilotVerdictError(
                "FAIL_STALE_GENERATION",
                f"{code} 缺少 pilot_stock_source 溯源或哈希与 staging 不一致",
            )
        rel_path = str(row["file_path"])
        active[code] = validate_artifact(
            session.norm_out,
            session.out_fd,
            schema_version=int(row["schema_version"]),
            expected=ExpectedTrainingSetSpec(
                relative_path=rel_path,
                stock_code=code,
                stock_name=str(row["stock_name"]),
                start_datetime=int(row["start_datetime"]),
                end_datetime=int(row["end_datetime"]),
                crc32=str(row["content_hash"]),
            ),
            error_prefix=f"{code} 训练组包校验失败 ({rel_path})",
        )
        market_counts[session.universe_market[code]] += 1

    session.active = active
    session.market_counts = market_counts


async def _try_next_market_candidate(
    session: PilotSession,
    market: str,
    pool: list[str],
    cursors: dict[str, int],
    process_candidate: Callable[
        [PilotSession, str, StockRecord], Awaitable[ValidatedTrainingSet | str]
    ],
) -> bool:
    assert session.snapshot is not None
    while cursors[market] < len(pool):
        code = pool[cursors[market]]
        cursors[market] += 1
        rec = session.snapshot.committed_stocks[code]
        outcome = await process_candidate(session, code, rec)
        if isinstance(outcome, str):
            session.skipped_stocks[code] = outcome
            continue
        session.active[code] = outcome
        session.market_counts[market] += 1
        session.generated_count += 1
        return True
    return False


async def _fill_market_floors(
    session: PilotSession,
    candidates: dict[str, list[str]],
    cursors: dict[str, int],
    process_candidate: Callable[
        [PilotSession, str, StockRecord], Awaitable[ValidatedTrainingSet | str]
    ],
) -> None:
    for market in MARKET_ORDER:
        floor = session.floors[market]
        while session.market_counts[market] < floor:
            if len(session.active) >= session.options.target:
                raise PilotVerdictError(
                    "FAIL_FLOOR_UNREACHABLE",
                    f"市场 {market} 仅达 {session.market_counts[market]}/{floor}",
                )
            if not await _try_next_market_candidate(
                session, market, candidates[market], cursors, process_candidate
            ):
                raise PilotVerdictError(
                    "FAIL_FLOOR_UNREACHABLE",
                    f"市场 {market} 仅达 {session.market_counts[market]}/{floor}，候选池已耗尽",
                )


async def _fill_remaining_target(
    session: PilotSession,
    candidates: dict[str, list[str]],
    cursors: dict[str, int],
    process_candidate: Callable[
        [PilotSession, str, StockRecord], Awaitable[ValidatedTrainingSet | str]
    ],
) -> None:
    while len(session.active) < session.options.target:
        progressed = False
        for market in MARKET_ORDER:
            if len(session.active) < session.options.target and await _try_next_market_candidate(
                session, market, candidates[market], cursors, process_candidate
            ):
                progressed = True
        if not progressed:
            raise PilotVerdictError(
                "FAIL_POOL_EXHAUSTED",
                f"三层地板已满足，但总库存 {len(session.active)}/{session.options.target} 未达标",
            )


async def consume_two_phase_pool(
    session: PilotSession,
    *,
    process_candidate: Callable[
        [PilotSession, str, StockRecord], Awaitable[ValidatedTrainingSet | str]
    ],
) -> None:
    """Fill market floors first, then round-robin across SH/SZ/BJ until target."""
    assert session.snapshot is not None
    if len(session.active) > session.options.target:
        return

    candidates: dict[str, list[str]] = {
        m: [
            code
            for code in session.snapshot.universe.get(m, [])
            if code in session.snapshot.committed_stocks and code not in session.active
        ]
        for m in MARKET_ORDER
    }
    cursors = {m: 0 for m in MARKET_ORDER}
    await _fill_market_floors(session, candidates, cursors, process_candidate)
    await _fill_remaining_target(session, candidates, cursors, process_candidate)


def verify_target_and_floors(session: PilotSession) -> None:
    """Assert exact ``target`` count and every per-market floor before verdicting."""
    if len(session.active) != session.options.target:
        raise PilotVerdictError(
            "FAIL_TARGET_MISMATCH",
            f"最终活跃训练组数量 {len(session.active)} != target {session.options.target}",
        )
    for market in MARKET_ORDER:
        if session.market_counts[market] < session.floors[market]:
            raise PilotVerdictError(
                "FAIL_FLOOR_UNREACHABLE",
                f"市场 {market} 最终数量 {session.market_counts[market]} < floor "
                f"{session.floors[market]}",
            )
