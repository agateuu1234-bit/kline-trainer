# backend/qmt_pilot_report.py
"""CLI options, verdict dataclasses, and atomic report/lock persistence for QMT Pilot."""
from __future__ import annotations

from collections.abc import Callable
from contextlib import suppress
from dataclasses import dataclass, field
from datetime import UTC, datetime
import hashlib
import json
import os
from pathlib import Path
import sys
from typing import Any

from publish_manifest import PILOT_COMMIT_FILENAME, PILOT_LOCK_FILENAME
from qmt_fsroot import (
    acquire_lock,
    assert_no_path_overlap,
    atomic_write_bytes,
    atomic_write_json,
    encode_json,
    normalize_abs_path,
)
from qmt_pilot_db import CONTRACT_VERSION
from qmt_staging import CleanStagingSnapshot, redact_smb_credentials, reject_raw_smb_path
from training_set_validate import (
    TrainingSetValidationError,
    ValidatedTrainingSet,
    read_regular_under_fd,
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


class PilotVerdictError(Exception):
    """Internal control-flow exception carrying an exact closed-set verdict."""

    def __init__(self, verdict: str, detail: str) -> None:
        super().__init__(detail)
        self.verdict = verdict
        self.detail = detail


def _default_floors_factory() -> dict[str, int]:
    facade = sys.modules.get("qmt_pilot")
    if facade is None:
        return dict(DEFAULT_FLOORS)
    return dict(getattr(facade, "DEFAULT_FLOORS", DEFAULT_FLOORS))


@dataclass(frozen=True)
class PilotOptions:
    """Configuration for a single ``qmt_pilot`` run."""

    staging_dir: str
    out_dir: str
    pilot_dsn: str | None = None
    source_dir: str | None = None
    target: int = DEFAULT_TARGET
    floors: dict[str, int] = field(default_factory=_default_floors_factory)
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
class PilotSession:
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
    default_target: int = DEFAULT_TARGET
    default_floors: dict[str, int] = field(default_factory=lambda: dict(DEFAULT_FLOORS))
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
    audit_completed: bool = False
    source_verified_complete: bool = False

    @property
    def threshold_override(self) -> bool:
        return (
            self.options.target != self.default_target
            or self.floors != self.default_floors
        )


def resolve_source_verification(session: PilotSession, verdict: str) -> str:
    """Compute closed-set ``source_verification`` field for the pilot report."""
    if verdict == "FAIL_SOURCE_VERIFICATION":
        return "failed"
    if verdict == "RUNNING" or (verdict.startswith("FAIL_") and not session.audit_completed):
        return "pending"
    if session.norm_source is None:
        return "partial"
    if session.source_verified_complete:
        return "full"
    return "pending"


def resolve_success_verdict(session: PilotSession) -> tuple[str, bool]:
    """Resolve success verdict and ``ship_eligible`` flag from options."""
    if session.threshold_override:
        return "SUCCESS_NON_SHIPPING", False
    if session.norm_source is None:
        return "SUCCESS_UNVERIFIED_SOURCE", False
    return "SUCCESS", True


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


def _validate_option_paths(options: PilotOptions) -> tuple[str, str, str | None]:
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
    return norm_staging, norm_out, norm_source


def _resolve_floors(options: PilotOptions) -> dict[str, int]:
    floors = {m: int(options.floors[m]) for m in MARKET_ORDER}
    if any(v < 0 for v in floors.values()):
        raise ValueError(f"floors 不能包含负数: {floors!r}")
    if sum(floors.values()) > options.target:
        raise ValueError(
            f"floors 之和 ({sum(floors.values())}) 超过 target ({options.target})"
        )
    return floors


def validate_options(options: PilotOptions) -> tuple[str, str, str | None, dict[str, int]]:
    """Validate CLI/API options and return normalized non-overlapping root paths."""
    if not isinstance(options.target, int) or options.target < 1:
        raise ValueError(f"target 必须是 >= 1 的整数，实得 {options.target!r}")
    if not isinstance(options.seed, str) or not options.seed:
        raise ValueError("--seed 必须是非空字符串")
    floors = _resolve_floors(options)
    norm_staging, norm_out, norm_source = _validate_option_paths(options)
    return norm_staging, norm_out, norm_source, floors


def utc_now_iso() -> str:
    """Format current UTC timestamp in ``%Y-%m-%dT%H:%M:%SZ`` ISO form."""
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


def build_report_payload(
    session: PilotSession,
    *,
    verdict: str,
    ship_eligible: bool,
    error: str | None = None,
) -> dict[str, Any]:
    """Assemble redacted ``pilot_report.json`` payload from session state."""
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
        "source_verification": resolve_source_verification(session, verdict),
        "target": session.options.target,
        "floors": session.floors,
        "default_target": session.default_target,
        "default_floors": dict(session.default_floors),
        "seed": session.options.seed,
        "staging_root": redact_smb_credentials(session.norm_staging),
        "source_dir": (
            redact_smb_credentials(session.norm_source)
            if session.norm_source is not None
            else None
        ),
        "out_dir": redact_smb_credentials(session.norm_out),
        "started_at": session.started_at,
        "finished_at": utc_now_iso(),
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
    session: PilotSession, failed_verdict: str, write_exc: OSError
) -> None:
    if _is_on_disk_running_report(session.out_fd):
        return
    with suppress(OSError):
        os.unlink(REPORT_FILENAME, dir_fd=session.out_fd)
    fail_payload = build_report_payload(
        session,
        verdict=failed_verdict,
        ship_eligible=False,
        error=f"最终报告刷盘失败: {write_exc}",
    )
    with suppress(OSError):
        atomic_write_json(session.out_fd, REPORT_FILENAME, fail_payload, full_sync=True)


def write_report_result(
    session: PilotSession,
    *,
    verdict: str,
    ship_eligible: bool,
    error: str | None = None,
    write_bytes_fn: Callable[..., Any] = atomic_write_bytes,
) -> PilotRunResult:
    """Persist ``pilot_report.json`` (and ``.pilot_commit.json`` when ``SUCCESS``)."""
    payload = build_report_payload(
        session, verdict=verdict, ship_eligible=ship_eligible, error=error
    )
    report_bytes = encode_json(payload)
    try:
        write_bytes_fn(session.out_fd, REPORT_FILENAME, report_bytes, full_sync=True)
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


def acquire_pilot_output_lock(out_fd: int) -> int:
    """Acquire exclusive non-blocking ``.pilot.lock`` on the pilot output dir."""
    return acquire_lock(out_fd, PILOT_LOCK_FILENAME, exclusive=True, create=True)


def write_running_barrier(session: PilotSession) -> None:
    """Invalidate stale ``.pilot_commit.json`` and flush ``RUNNING`` report barrier."""
    with suppress(FileNotFoundError):
        os.unlink(PILOT_COMMIT_FILENAME, dir_fd=session.out_fd)
    atomic_write_json(
        session.out_fd,
        REPORT_FILENAME,
        build_report_payload(session, verdict="RUNNING", ship_eligible=False),
        full_sync=True,
    )


def prelock_fail(verdict: str) -> PilotRunResult:
    """Return closed-set failure result when failing before out-dir lock acquisition."""
    return PilotRunResult(
        verdict=verdict,
        exit_code=VERDICT_EXIT_CODES[verdict],
        ship_eligible=False,
        report_written=False,
        report_path=None,
        report=None,
    )
