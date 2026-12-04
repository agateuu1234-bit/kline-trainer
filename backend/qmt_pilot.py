# backend/qmt_pilot.py
"""Thin QMT Pilot orchestrator following Spec §§7.1 and 7.3.

Enforces the strict 12-verdict closure, dual lock acquisition
(``PILOT_SESSION_LOCK_KEY`` + ``.staging.lock`` ``LOCK_SH|LOCK_NB``),
``RUNNING`` stale-success invalidation barrier, reuse of already-valid stocks
without triggering ``ReimportBlockedError``, provenance persistence before
training-set generation, and full iOS compatibility validation.
"""
from __future__ import annotations

import argparse
import asyncio
from collections.abc import AsyncIterator, Callable
from contextlib import ExitStack, asynccontextmanager, suppress
from dataclasses import dataclass, field
from datetime import UTC, datetime
import hashlib
import json
import os
from pathlib import Path
import posixpath
import random
import sys
from typing import Any
from uuid import uuid4

from generate_training_sets import (
    IMPORT_GEN_LOCK_KEY,
    SCHEMA_VERSION,
    GenerateSkipException,
    generate_one_training_set,
    stock_lock_key,
)
from import_csv import (
    InvalidImportBundleError,
    ReimportBlockedError,
    SchemaDriftError,
    import_qmt_stock,
)
from qmt_fetch import PERIOD_DIRS
from qmt_fsroot import (
    BoundaryError,
    LockDisciplineError,
    LockFileMissingError,
    LockUnavailableError,
    PathDisciplineError,
    PathEscapeError,
    acquire_lock,
    assert_distinct_inodes,
    assert_no_path_overlap,
    atomic_write_bytes,
    atomic_write_json,
    close_fd_or_note,
    encode_json,
    normalize_abs_path,
    open_root,
)
from qmt_ingest import QmtIngestRejected
from qmt_normalize import QmtSchemaError
import qmt_pilot_db
from qmt_pilot_db import CONTRACT_VERSION, PilotDbBoundaryError
from qmt_staging import (
    COMMITTED_DIR_NAME,
    EXPORT_LOG_NAME,
    LOCK_FILE_NAME,
    CleanStagingSnapshot,
    StagingError,
    StagingIntegrityError,
    StockRecord,
    redact_smb_credentials,
    reject_raw_smb_path,
    sanitize_exception_text,
    verify_staging_clean,
)
import qmt_staging_fs
from training_set_validate import (
    PILOT_COMMIT_FILENAME,
    PILOT_LOCK_FILENAME,
    ExpectedTrainingSetSpec,
    TrainingSetValidationError,
    ValidatedTrainingSet,
    read_regular_under_fd,
    validate_training_set_zip,
)

DEFAULT_TARGET = 100
DEFAULT_FLOORS: dict[str, int] = {"SH": 30, "SZ": 40, "BJ": 8}
MARKET_ORDER: tuple[str, str, str] = ("SH", "SZ", "BJ")
REPORT_FILENAME = "pilot_report.json"

VERDICT_EXIT_CODES: dict[str, int] = {
    "FAIL_DB_BOUNDARY": 1,
    "FAIL_STAGING_INTEGRITY": 1,
    "FAIL_SOURCE_VERIFICATION": 1,
    "FAIL_SET_CARDINALITY": 1,
    "FAIL_STALE_GENERATION": 1,
    "FAIL_ARTIFACT_INVALID": 1,
    "FAIL_FLOOR_UNREACHABLE": 1,
    "FAIL_POOL_EXHAUSTED": 1,
    "FAIL_TARGET_MISMATCH": 1,
    "SUCCESS_NON_SHIPPING": 3,
    "SUCCESS_UNVERIFIED_SOURCE": 2,
    "SUCCESS": 0,
}

_UPSERT_PROVENANCE_SQL = """
INSERT INTO public.pilot_stock_source(stock_code, sha_1m, sha_daily)
VALUES($1, $2, $3)
ON CONFLICT(stock_code) DO UPDATE SET
    sha_1m = EXCLUDED.sha_1m,
    sha_daily = EXCLUDED.sha_daily
"""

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


class PilotVerdictError(Exception):
    """Internal control-flow exception carrying an exact closed-set verdict."""

    def __init__(self, verdict: str, detail: str) -> None:
        super().__init__(detail)
        self.verdict = verdict
        self.detail = detail


@dataclass(frozen=True)
class PilotOptions:
    """Configuration for a single ``qmt_pilot`` run."""

    staging_dir: str
    out_dir: str
    pilot_dsn: str | None = None
    source_dir: str | None = None
    target: int = DEFAULT_TARGET
    floors: dict[str, int] = field(default_factory=lambda: dict(DEFAULT_FLOORS))
    seed: str = "42"
    run_id: str | None = None
    allow_ephemeral_fs_for_test: bool = False
    fs_type_probe: Callable[[int | str], str] | None = None


@dataclass(frozen=True)
class PilotRunResult:
    """Outcome and report metadata for a completed or failed ``qmt_pilot`` run."""

    verdict: str
    exit_code: int
    ship_eligible: bool
    report_written: bool
    report_path: str | None
    report: dict[str, Any] | None


@dataclass
class _PilotSession:
    """Mutable per-run execution context held while both locks are active."""

    conn: Any
    options: PilotOptions
    run_id: str
    started_at: str
    norm_staging: str
    norm_out: str
    norm_source: str | None
    floors: dict[str, int]
    stg_fd: int
    out_fd: int
    src_fd: int | None = None
    committed_fd: int = -1
    snapshot: CleanStagingSnapshot | None = None
    universe_market: dict[str, str] = field(default_factory=dict)
    active: dict[str, ValidatedTrainingSet] = field(default_factory=dict)
    market_counts: dict[str, int] = field(
        default_factory=lambda: {m: 0 for m in MARKET_ORDER}
    )
    reused_count: int = 0
    generated_count: int = 0
    skipped_stocks: dict[str, str] = field(default_factory=dict)
    source_verified_complete: bool = False

    @property
    def threshold_override(self) -> bool:
        return self.options.target != DEFAULT_TARGET or self.floors != DEFAULT_FLOORS


def _resolve_source_verification(session: _PilotSession, verdict: str) -> str:
    if session.norm_source is None:
        return "partial"
    if verdict == "FAIL_SOURCE_VERIFICATION":
        return "failed"
    if session.source_verified_complete:
        return "full"
    return "pending"


def parse_floors_arg(raw: str) -> dict[str, int]:
    """Parse CLI ``--floors`` (e.g. ``SH:30,SZ:40,BJ:8``) strictly."""
    result: dict[str, int] = {}
    for part in raw.split(","):
        chunk = part.strip()
        if not chunk:
            continue
        if ":" not in chunk:
            raise ValueError(f"--floors 项缺少 ':' ({chunk!r})")
        market, count_raw = chunk.split(":", 1)
        market = market.strip().upper()
        if market not in MARKET_ORDER or market in result:
            raise ValueError(f"--floors 包含无效或重复市场 {market!r}")
        count = int(count_raw.strip())
        if count < 0:
            raise ValueError(f"--floors[{market}] 不能为负: {count}")
        result[market] = count
    if set(result.keys()) != set(MARKET_ORDER):
        raise ValueError("--floors 必须精确覆盖 SH、SZ、BJ 三层")
    return result


def _validate_options(options: PilotOptions) -> tuple[str, str, str | None, dict[str, int]]:
    if not isinstance(options.target, int) or options.target < 1:
        raise ValueError(f"target 必须是 >= 1 的整数，实得 {options.target!r}")
    if not isinstance(options.seed, str) or not options.seed:
        raise ValueError("--seed 必须是非空字符串")
    floors = {m: int(options.floors[m]) for m in MARKET_ORDER}
    if any(v < 0 for v in floors.values()):
        raise ValueError(f"floors 不能包含负数: {floors!r}")
    if sum(floors.values()) > options.target:
        raise ValueError(f"floors 之和 ({sum(floors.values())}) 超过 target ({options.target})")
    reject_raw_smb_path(options.staging_dir, label="staging_dir")
    reject_raw_smb_path(options.out_dir, label="out_dir")
    if options.source_dir is not None:
        reject_raw_smb_path(options.source_dir, label="source_dir")
    norm_staging = normalize_abs_path(options.staging_dir)
    norm_out = normalize_abs_path(options.out_dir)
    norm_source = (
        normalize_abs_path(options.source_dir) if options.source_dir is not None else None
    )
    labeled = {"staging_dir": norm_staging, "out_dir": norm_out}
    if norm_source is not None:
        labeled["source_dir"] = norm_source
    assert_no_path_overlap(labeled)
    return norm_staging, norm_out, norm_source, floors


def _utc_now_iso() -> str:
    return datetime.now(UTC).strftime("%Y-%m-%dT%H:%M:%SZ")


def _item_from_validated(v: ValidatedTrainingSet) -> dict[str, Any]:
    return {
        "relative_path": v.relative_path,
        "stock_code": v.stock_code,
        "stock_name": v.stock_name,
        "start_datetime": v.start_datetime,
        "end_datetime": v.end_datetime,
        "size_bytes": v.size_bytes,
        "sha256": v.sha256,
        "crc32": v.crc32,
    }


def _build_report_payload(
    session: _PilotSession,
    *,
    verdict: str,
    ship_eligible: bool,
    error: str | None = None,
) -> dict[str, Any]:
    items = sorted(
        (_item_from_validated(v) for v in session.active.values()),
        key=lambda item: item["relative_path"],
    )
    return {
        "contract_version": CONTRACT_VERSION,
        "run_id": session.run_id,
        "verdict": verdict,
        "exit_code": VERDICT_EXIT_CODES.get(verdict, 1),
        "ship_eligible": ship_eligible,
        "threshold_override": session.threshold_override,
        "source_verification": _resolve_source_verification(session, verdict),
        "target": session.options.target,
        "floors": session.floors,
        "default_target": DEFAULT_TARGET,
        "default_floors": dict(DEFAULT_FLOORS),
        "seed": session.options.seed,
        "staging_root": redact_smb_credentials(session.norm_staging),
        "source_dir": (
            redact_smb_credentials(session.norm_source)
            if session.norm_source is not None
            else None
        ),
        "out_dir": redact_smb_credentials(session.norm_out),
        "started_at": session.started_at,
        "finished_at": _utc_now_iso(),
        "error": redact_smb_credentials(error) if error is not None else None,
        "counts": {
            "total": len(items),
            "reused": session.reused_count,
            "generated": session.generated_count,
            "skipped": len(session.skipped_stocks),
            "markets": dict(session.market_counts),
        },
        "skipped_stocks": {
            k: redact_smb_credentials(v) for k, v in session.skipped_stocks.items()
        },
        "items": items,
    }


def _is_on_disk_running_report(out_fd: int) -> bool:
    try:
        raw = read_regular_under_fd(
            out_fd, REPORT_FILENAME, max_bytes=16 * 1024 * 1024, label="pilot_report"
        )
        obj = json.loads(raw.decode("utf-8"))
    except (
        TrainingSetValidationError,
        OSError,
        UnicodeDecodeError,
        json.JSONDecodeError,
    ):
        return False
    return (
        isinstance(obj, dict)
        and obj.get("verdict") == "RUNNING"
        and obj.get("ship_eligible") is False
    )


def _revoke_unpersisted_ship_report(
    session: _PilotSession, failed_verdict: str, write_exc: OSError
) -> None:
    if _is_on_disk_running_report(session.out_fd):
        return
    with suppress(OSError):
        os.unlink(REPORT_FILENAME, dir_fd=session.out_fd)
    fail_payload = _build_report_payload(
        session,
        verdict=failed_verdict,
        ship_eligible=False,
        error=f"最终报告刷盘失败: {write_exc}",
    )
    with suppress(OSError):
        atomic_write_json(session.out_fd, REPORT_FILENAME, fail_payload, full_sync=True)


def _write_report_result(
    session: _PilotSession,
    *,
    verdict: str,
    ship_eligible: bool,
    error: str | None = None,
) -> PilotRunResult:
    payload = _build_report_payload(
        session, verdict=verdict, ship_eligible=ship_eligible, error=error
    )
    report_bytes = encode_json(payload)
    try:
        atomic_write_bytes(
            session.out_fd, REPORT_FILENAME, report_bytes, full_sync=True
        )
        if verdict == "SUCCESS" and ship_eligible:
            commit_payload = {
                "run_id": session.run_id,
                "report_sha256": hashlib.sha256(report_bytes).hexdigest(),
            }
            atomic_write_json(
                session.out_fd, PILOT_COMMIT_FILENAME, commit_payload, full_sync=True
            )
    except OSError as exc:
        failed_verdict = (
            verdict if verdict.startswith("FAIL_") else "FAIL_STAGING_INTEGRITY"
        )
        with suppress(OSError):
            os.unlink(PILOT_COMMIT_FILENAME, dir_fd=session.out_fd)
        if not verdict.startswith("FAIL_"):
            _revoke_unpersisted_ship_report(session, failed_verdict, exc)
        return PilotRunResult(
            verdict=failed_verdict,
            exit_code=VERDICT_EXIT_CODES.get(failed_verdict, 1),
            ship_eligible=False,
            report_written=False,
            report_path=None,
            report=None,
        )
    return PilotRunResult(
        verdict=verdict,
        exit_code=VERDICT_EXIT_CODES[verdict],
        ship_eligible=ship_eligible,
        report_written=True,
        report_path=str(Path(session.norm_out) / REPORT_FILENAME),
        report=payload,
    )


def _read_staging_pair_hashes(committed_fd: int, rec: StockRecord) -> tuple[str, str]:
    stock_fd = -1
    try:
        stock_fd = os.open(
            rec.stock_code,
            os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW,
            dir_fd=committed_fd,
        )
        base_1m = posixpath.basename(rec.rel_1m)
        base_daily = posixpath.basename(rec.rel_daily)
        b_1m, s_1m = qmt_staging_fs.read_regular_file_digest(stock_fd, base_1m)
        b_daily, s_daily = qmt_staging_fs.read_regular_file_digest(stock_fd, base_daily)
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


def _verify_source_pair(
    src_fd: int | None, rec: StockRecord, sha_1m: str, sha_daily: str
) -> None:
    if src_fd is None:
        return
    src_rel_1m = f"{PERIOD_DIRS[0]}/{posixpath.basename(rec.rel_1m)}"
    src_rel_daily = f"{PERIOD_DIRS[1]}/{posixpath.basename(rec.rel_daily)}"
    try:
        src_b1, src_s1 = qmt_staging_fs.read_regular_file_digest(src_fd, src_rel_1m)
        src_bd, src_sd = qmt_staging_fs.read_regular_file_digest(src_fd, src_rel_daily)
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


def _validate_db_artifact(out_dir: str, out_fd: int, row: Any) -> ValidatedTrainingSet:
    rel_path = str(row["file_path"])
    if int(row["schema_version"]) != SCHEMA_VERSION:
        raise PilotVerdictError(
            "FAIL_ARTIFACT_INVALID",
            f"{row['stock_code']} 训练组 schema_version={row['schema_version']} "
            f"!= {SCHEMA_VERSION}",
        )
    try:
        validated = validate_training_set_zip(
            Path(out_dir) / rel_path,
            dir_fd=out_fd,
            expected=ExpectedTrainingSetSpec(
                relative_path=rel_path,
                stock_code=str(row["stock_code"]),
                stock_name=str(row["stock_name"]),
                start_datetime=int(row["start_datetime"]),
                end_datetime=int(row["end_datetime"]),
                crc32=str(row["content_hash"]),
            ),
        )
        assert not isinstance(validated, tuple)
        return validated
    except TrainingSetValidationError as exc:
        raise PilotVerdictError(
            "FAIL_ARTIFACT_INVALID",
            f"{row['stock_code']} 训练组包校验失败 ({rel_path}): {exc}",
        ) from exc


async def _audit_existing_rows(session: _PilotSession) -> None:
    assert session.snapshot is not None
    ts_rows = await session.conn.fetch(_SELECT_TRAINING_SETS_SQL)
    prov_rows = await session.conn.fetch(_SELECT_PROVENANCE_SQL)
    prov_map = {
        str(r["stock_code"]): (str(r["sha_1m"]), str(r["sha_daily"]))
        for r in prov_rows
    }

    rows_by_stock: dict[str, list[Any]] = {}
    for row in ts_rows:
        rows_by_stock.setdefault(str(row["stock_code"]), []).append(row)

    for code, code_rows in rows_by_stock.items():
        if len(code_rows) > 1:
            raise PilotVerdictError(
                "FAIL_SET_CARDINALITY",
                f"{code} 在 training_sets 存在 {len(code_rows)} 条活跃行 (>1)",
            )
        if code not in session.universe_market:
            raise PilotVerdictError(
                "FAIL_SET_CARDINALITY",
                f"{code} 不在冻结 staging 候选池中",
            )

    active: dict[str, ValidatedTrainingSet] = {}
    market_counts = {m: 0 for m in MARKET_ORDER}
    for code, code_rows in rows_by_stock.items():
        rec = session.snapshot.committed_stocks.get(code)
        if rec is None:
            raise PilotVerdictError(
                "FAIL_STALE_GENERATION",
                f"{code} 已存在 training_sets 行，但不在 staging committed 集合中",
            )
        sha_1m, sha_daily = _read_staging_pair_hashes(session.committed_fd, rec)
        _verify_source_pair(session.src_fd, rec, sha_1m, sha_daily)
        if prov_map.get(code) != (sha_1m, sha_daily):
            raise PilotVerdictError(
                "FAIL_STALE_GENERATION",
                f"{code} 缺少 pilot_stock_source 溯源或哈希与 staging 不一致",
            )
        active[code] = _validate_db_artifact(session.norm_out, session.out_fd, code_rows[0])
        market_counts[session.universe_market[code]] += 1

    session.active = active
    session.market_counts = market_counts


@asynccontextmanager
async def _stock_session_lock(conn: Any, code: str) -> AsyncIterator[None]:
    sk = stock_lock_key(code)
    locked = bool(
        await conn.fetchval(
            "SELECT pg_catalog.pg_try_advisory_lock($1, $2)",
            IMPORT_GEN_LOCK_KEY,
            sk,
        )
    )
    if not locked:
        raise PilotVerdictError("FAIL_DB_BOUNDARY", f"无法获取 {code} 按股导入会话锁")
    try:
        yield
    finally:
        await conn.fetchval(
            "SELECT pg_catalog.pg_advisory_unlock($1, $2)",
            IMPORT_GEN_LOCK_KEY,
            sk,
        )


async def _import_locked_stock(session: _PilotSession, code: str) -> str | None:
    try:
        await import_qmt_stock(
            session.conn,
            staging_dir=Path(session.norm_staging) / COMMITTED_DIR_NAME / code,
            stock_code=code,
            export_log_path=Path(session.norm_staging) / COMMITTED_DIR_NAME / EXPORT_LOG_NAME,
        )
        return None
    except (QmtIngestRejected, InvalidImportBundleError, QmtSchemaError) as exc:
        return f"import_rejected: {exc}"
    except ReimportBlockedError as exc:
        raise PilotVerdictError(
            "FAIL_SET_CARDINALITY", f"{code} 触发重导入阻断: {exc}"
        ) from exc
    except (SchemaDriftError, PilotDbBoundaryError) as exc:
        raise PilotVerdictError(
            "FAIL_DB_BOUNDARY", f"{code} 导入触发数据库边界错误: {exc}"
        ) from exc


async def _process_candidate_stock(
    session: _PilotSession, code: str, rec: StockRecord
) -> ValidatedTrainingSet | str:
    sha_1m, sha_daily = _read_staging_pair_hashes(session.committed_fd, rec)
    _verify_source_pair(session.src_fd, rec, sha_1m, sha_daily)

    async with _stock_session_lock(session.conn, code):
        skip_reason = await _import_locked_stock(session, code)
        if skip_reason is not None:
            return skip_reason

        async with session.conn.transaction():
            await session.conn.execute(_UPSERT_PROVENANCE_SQL, code, sha_1m, sha_daily)

        try:
            gts = await generate_one_training_set(
                session.conn,
                code,
                Path(session.norm_out),
                rng=random.Random(f"{session.options.seed}:{code}"),
                output_dir_fd=session.out_fd,
            )
        except GenerateSkipException as exc:
            return f"generate_skipped: {exc}"

    try:
        validated = validate_training_set_zip(
            Path(session.norm_out) / gts.rel_file_path,
            dir_fd=session.out_fd,
            expected=ExpectedTrainingSetSpec(
                relative_path=gts.rel_file_path,
                stock_code=gts.stock_code,
                stock_name=gts.stock_name,
                start_datetime=gts.start_datetime,
                end_datetime=gts.end_datetime,
                crc32=gts.content_hash,
            ),
        )
        assert not isinstance(validated, tuple)
        return validated
    except TrainingSetValidationError as exc:
        raise PilotVerdictError(
            "FAIL_ARTIFACT_INVALID", f"{code} 新生成训练组校验失败: {exc}"
        ) from exc


async def _try_next_market_candidate(
    session: _PilotSession,
    market: str,
    pool: list[str],
    cursors: dict[str, int],
) -> bool:
    assert session.snapshot is not None
    while cursors[market] < len(pool):
        code = pool[cursors[market]]
        cursors[market] += 1
        rec = session.snapshot.committed_stocks[code]
        outcome = await _process_candidate_stock(session, code, rec)
        if isinstance(outcome, str):
            session.skipped_stocks[code] = outcome
            continue
        session.active[code] = outcome
        session.market_counts[market] += 1
        session.generated_count += 1
        return True
    return False


async def _fill_market_floors(
    session: _PilotSession,
    candidates: dict[str, list[str]],
    cursors: dict[str, int],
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
                session, market, candidates[market], cursors
            ):
                raise PilotVerdictError(
                    "FAIL_FLOOR_UNREACHABLE",
                    f"市场 {market} 仅达 {session.market_counts[market]}/{floor}，候选池已耗尽",
                )


async def _fill_remaining_target(
    session: _PilotSession,
    candidates: dict[str, list[str]],
    cursors: dict[str, int],
) -> None:
    while len(session.active) < session.options.target:
        progressed = False
        for market in MARKET_ORDER:
            if len(session.active) < session.options.target and await _try_next_market_candidate(
                session, market, candidates[market], cursors
            ):
                progressed = True
        if not progressed:
            raise PilotVerdictError(
                "FAIL_POOL_EXHAUSTED",
                f"三层地板已满足，但总库存 {len(session.active)}/{session.options.target} 未达标",
            )


async def _consume_two_phase_pool(session: _PilotSession) -> None:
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
    await _fill_market_floors(session, candidates, cursors)
    await _fill_remaining_target(session, candidates, cursors)


def _verify_target_and_floors(session: _PilotSession) -> None:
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


def _resolve_success_verdict(session: _PilotSession) -> tuple[str, bool]:
    if session.threshold_override:
        return "SUCCESS_NON_SHIPPING", False
    if session.norm_source is None:
        return "SUCCESS_UNVERIFIED_SOURCE", False
    return "SUCCESS", True


def _open_or_create_out_dir(norm_out: str, stg_fd: int) -> int:
    try:
        out_fd = open_root(norm_out, create_leaf=False)
    except FileNotFoundError:
        out_fd = open_root(norm_out, create_leaf=True)
    assert_distinct_inodes({"staging": stg_fd, "out": out_fd})
    return out_fd


def _prepare_staging_and_source(session: _PilotSession, stack: ExitStack) -> None:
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

    if session.norm_source is not None:
        try:
            src_fd = open_root(session.norm_source, create_leaf=False)
            stack.callback(close_fd_or_note, src_fd, None)
            session.src_fd = src_fd
            assert_distinct_inodes(
                {"staging": session.stg_fd, "out": session.out_fd, "source": src_fd}
            )
            s_bytes, s_sha = qmt_staging_fs.read_regular_file_digest(
                src_fd, EXPORT_LOG_NAME
            )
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

    session.universe_market = {
        code: market
        for market, codes in session.snapshot.universe.items()
        for code in codes
    }


async def _run_inside_locks(session: _PilotSession, stack: ExitStack) -> PilotRunResult:
    try:
        pilot_lock_fd = acquire_lock(
            session.out_fd, PILOT_LOCK_FILENAME, exclusive=True, create=True
        )
        stack.callback(close_fd_or_note, pilot_lock_fd, None)
    except (LockUnavailableError, LockDisciplineError, OSError):
        return _prelock_fail("FAIL_STAGING_INTEGRITY")

    try:
        async with session.conn.transaction(readonly=True):
            await qmt_pilot_db.assert_pilot_db(session.conn)
    except Exception as exc:
        return _write_report_result(
            session,
            verdict="FAIL_DB_BOUNDARY",
            ship_eligible=False,
            error=sanitize_exception_text(exc),
        )

    try:
        with suppress(FileNotFoundError):
            os.unlink(PILOT_COMMIT_FILENAME, dir_fd=session.out_fd)
        atomic_write_json(
            session.out_fd,
            REPORT_FILENAME,
            _build_report_payload(session, verdict="RUNNING", ship_eligible=False),
            full_sync=True,
        )
    except OSError:
        return _prelock_fail("FAIL_STAGING_INTEGRITY")

    try:
        _prepare_staging_and_source(session, stack)
        await _audit_existing_rows(session)
        session.reused_count = len(session.active)
        await _consume_two_phase_pool(session)
        await _audit_existing_rows(session)
        session.source_verified_complete = session.norm_source is not None
        _verify_target_and_floors(session)
    except PilotVerdictError as exc:
        return _write_report_result(
            session, verdict=exc.verdict, ship_eligible=False, error=exc.detail
        )
    except Exception as exc:
        verdict = (
            "FAIL_STAGING_INTEGRITY"
            if isinstance(exc, StagingIntegrityError)
            else "FAIL_DB_BOUNDARY"
        )
        return _write_report_result(
            session,
            verdict=verdict,
            ship_eligible=False,
            error=f"执行期异常: {type(exc).__name__}: {sanitize_exception_text(exc)}",
        )

    verdict, ship_eligible = _resolve_success_verdict(session)
    return _write_report_result(session, verdict=verdict, ship_eligible=ship_eligible)


def _prelock_fail(verdict: str) -> PilotRunResult:
    return PilotRunResult(
        verdict=verdict,
        exit_code=VERDICT_EXIT_CODES[verdict],
        ship_eligible=False,
        report_written=False,
        report_path=None,
        report=None,
    )


async def _connect_and_precheck_db(
    options: PilotOptions, *, injected_conn: Any
) -> tuple[Any, bool]:
    owns_conn = injected_conn is None
    pilot_conn = injected_conn
    if owns_conn:
        dsn = qmt_pilot_db.resolve_pilot_dsn(options.pilot_dsn)
        import asyncpg

        pilot_conn = await asyncpg.connect(dsn)
    try:
        async with pilot_conn.transaction(readonly=True):
            await qmt_pilot_db.assert_pilot_db(pilot_conn)
            await qmt_pilot_db.assert_pilot_role_restricted(pilot_conn)
            await qmt_pilot_db.verify_business_catalog_fingerprint(pilot_conn)
        return pilot_conn, owns_conn
    except BaseException as exc:
        if owns_conn and pilot_conn is not None:
            try:
                await pilot_conn.close()
            except Exception as close_exc:
                exc.add_note(f"关闭预检失败连接出错: {close_exc}")
        raise


async def run_pilot(options: PilotOptions, *, conn: Any = None) -> PilotRunResult:
    """Execute one QMT Pilot run enforcing §7.1 and §7.3 guarantees."""
    norm_staging, norm_out, norm_source, floors = _validate_options(options)
    run_id = options.run_id or f"pilot-{uuid4().hex[:12]}"
    started_at = _utc_now_iso()

    stack = ExitStack()
    with stack:
        pilot_conn = None
        owns_conn = conn is None
        pending: BaseException | None = None
        try:
            try:
                pilot_conn, owns_conn = await _connect_and_precheck_db(
                    options, injected_conn=conn
                )
            except (PilotDbBoundaryError, OSError, Exception):
                return _prelock_fail("FAIL_DB_BOUNDARY")

            try:
                async with qmt_pilot_db.pilot_session_lock(pilot_conn):
                    try:
                        stg_fd = open_root(norm_staging, create_leaf=False)
                        stack.callback(close_fd_or_note, stg_fd, None)
                        stg_lock_fd, _ = qmt_staging_fs.acquire_staging_lock(
                            stg_fd, LOCK_FILE_NAME, exclusive=False, create=False
                        )
                        stack.callback(close_fd_or_note, stg_lock_fd, None)
                    except (
                        StagingError,
                        LockUnavailableError,
                        LockFileMissingError,
                        LockDisciplineError,
                        BoundaryError,
                        PathDisciplineError,
                        PathEscapeError,
                        OSError,
                    ):
                        return _prelock_fail("FAIL_STAGING_INTEGRITY")

                    try:
                        out_fd = _open_or_create_out_dir(norm_out, stg_fd)
                    except (
                        BoundaryError,
                        PathDisciplineError,
                        PathEscapeError,
                        OSError,
                    ):
                        return _prelock_fail("FAIL_STAGING_INTEGRITY")
                    stack.callback(close_fd_or_note, out_fd, None)
                    session = _PilotSession(
                        conn=pilot_conn,
                        options=options,
                        run_id=run_id,
                        started_at=started_at,
                        norm_staging=norm_staging,
                        norm_out=norm_out,
                        norm_source=norm_source,
                        floors=floors,
                        stg_fd=stg_fd,
                        out_fd=out_fd,
                    )
                    return await _run_inside_locks(session, stack)
            except PilotDbBoundaryError:
                return _prelock_fail("FAIL_DB_BOUNDARY")
        except BaseException as exc:
            pending = exc
            raise
        finally:
            if owns_conn and pilot_conn is not None:
                try:
                    await pilot_conn.close()
                except Exception as close_exc:
                    if pending is None:
                        raise
                    pending.add_note(f"关闭 Pilot DB 连接失败: {close_exc}")


def _build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="QMT Pilot 编排与出货评估")
    parser.add_argument("--staging-dir", required=True, help="已封签 staging 根目录（绝对路径）")
    parser.add_argument("--out-dir", required=True, help="Pilot 输出目录（绝对路径）")
    parser.add_argument(
        "--pilot-dsn",
        default=None,
        help="受限 Pilot PG DSN（未传时读取 PILOT_DATABASE_URL，绝不回落 DATABASE_URL）",
    )
    parser.add_argument("--source", default=None, help="可选原始 QMT 快照源目录，用于三方哈希核验")
    parser.add_argument("--target", type=int, default=DEFAULT_TARGET, help="目标训练组数量")
    parser.add_argument(
        "--floors",
        default="SH:30,SZ:40,BJ:8",
        help="分市场下限（默认 SH:30,SZ:40,BJ:8）",
    )
    parser.add_argument("--seed", default="42", help="逐股确定性随机种子前缀")
    parser.add_argument("--run-id", default=None, help="可选运行 ID")
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = _build_parser()
    args = parser.parse_args(argv)
    try:
        floors = parse_floors_arg(args.floors)
        opts = PilotOptions(
            staging_dir=args.staging_dir,
            out_dir=args.out_dir,
            pilot_dsn=args.pilot_dsn,
            source_dir=args.source,
            target=args.target,
            floors=floors,
            seed=args.seed,
            run_id=args.run_id,
        )
        _validate_options(opts)
    except (StagingError, ValueError, BoundaryError, PathDisciplineError) as exc:
        print(redact_smb_credentials(f"参数或路径边界错误: {exc}"), file=sys.stderr)
        return 1

    res = asyncio.run(run_pilot(opts))
    print(f"verdict={res.verdict} ship_eligible={res.ship_eligible} exit_code={res.exit_code}")
    return res.exit_code


if __name__ == "__main__":
    raise SystemExit(main())
