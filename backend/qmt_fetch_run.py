# backend/qmt_fetch_run.py
"""QMT 4b Slice S4b orchestrator core & crash-recoverable fetch runner."""
from __future__ import annotations

import copy
import errno
import hashlib
import io
import json
import os
import re
import stat
from collections import deque
from collections.abc import Callable, Iterable, Mapping, Sequence
from dataclasses import dataclass, field, replace
from datetime import datetime, timezone
from typing import Any, Literal

import qmt_fetch
import qmt_fsroot
import qmt_ingest
import qmt_manifest
import qmt_normalize
import qmt_pool
import qmt_source_boundary
from qmt_fsroot import (
    BoundaryError,
    LockDisciplineError,
    MarkerInvalidError,
    NotARegularFileError,
    PathEscapeError,
)
from qmt_manifest import (
    MANIFEST_NAME,
    FinalOutcome,
    ManifestInvalidError,
    ManifestVersionError,
    RecoveryScope,
    RunLedger,
)
from qmt_source_boundary import (
    UNSET_MOUNT_ID,
    MountProbeUnavailableError,
    SourceBoundaryError,
    SourceMountCrossedError,
    SourceMountForkedError,
    SourceMountProof,
)

__all__ = [
    "run_fetch",
    "validate_resume_manifest_read_only",
    "RunReport",
    "DEFAULT_MAX_BYTES",
    "STAGING_OWNER_MARKER",
    "STAGING_LOCK_NAME",
]

DEFAULT_MAX_BYTES = 3 * 1024 * 1024 * 1024  # 3 GiB (§2.1 / spec §4.4)
STAGING_OWNER_MARKER = ".staging_owner.json"
STAGING_LOCK_NAME = ".staging.lock"
PERIOD_DIRS = ("1分钟K线_前复权", "日K线_前复权")

_MANIFEST_MAX_BYTES = 64 * 1024 * 1024
_READ_CHUNK_BYTES = 1 << 20
_UNSET = object()

VALID_STATUSES = frozenset({
    "completed",
    "completed_with_retained_fatal",
    "max_bytes",
    "source_path_escape",
    "staging_path_escape",
    "staging_recheck_failed",
    "source_changed_mid_run",
    "source_file_vanished",
    "source_verification_failed",
    "rollback_incomplete",
    "post_marker_error",
    "post_commit_cleanup_error",
    "tracked_target_corrupted",
    "tracked_target_repair_failed",
    "source_ambiguous",
    "os_error",
    "boundary_lost",
    "startup_rejected",
})


@dataclass(frozen=True)
class RunReport:
    """Isolated snapshot report emitted by ``run_fetch`` (§2.2)."""

    exit_code: int
    status: str
    manifest: dict | None
    stopped_reason: str | None
    stopped_reason_secondary: str | None
    fetch_fatal_error: dict | None
    current_escape: dict | None
    batch_added: tuple[str, ...]
    batch_skipped: tuple[str, ...]
    batch_failed: tuple[dict, ...]
    inflight_recovered: dict | None
    committed_bytes: int
    error_type: str | None
    error_message: str | None
    rollback_errors: tuple[str, ...]
    notes: tuple[str, ...]
    failure_code: str | None = None


@dataclass(frozen=True)
class ExceptionDiagnostics:
    """Unified BFS diagnostics extracted across chained and rollback exceptions."""

    error_type: str
    error_message: str
    rollback_errors: tuple[str, ...]
    notes: tuple[str, ...]
    current_escape: dict[str, str] | None
    escapes: tuple[tuple[PathEscapeError, str], ...] = ()
    has_boundary_error: bool = False
    has_mount_crossed: bool = False
    has_probe_unavailable: bool = False


@dataclass(frozen=True)
class _ValidatedRunArgs:
    norm_stg_abs: str
    norm_src_abs: str | None
    seed: str
    source_mount: dict[str, Any]
    canonical_device: str
    quota: dict[str, int]
    max_bytes: int | None
    skip_existing_verify: bool
    snapshot_gmt_token: str | None = None
    confirm_no_export_window: bool = False
    mount_proof: SourceMountProof | None = None
    expected_mode: Literal["baseline", "comparison"] | None = None
    expected_manifest_digest: str | None = None
    expected_export_log_sha256: str | None = None


def _manifest_committed_bytes(manifest: dict | None) -> int:
    """Return ``manifest['committed_bytes']`` (or ``0`` when ``manifest is None``)."""
    if manifest is None:
        return 0
    return manifest["committed_bytes"]


def _dedupe_notes(items: Iterable[str]) -> tuple[str, ...]:
    seen: set[str] = set()
    ordered: list[str] = []
    for item in items:
        if isinstance(item, str) and item not in seen:
            seen.add(item)
            ordered.append(item)
    return tuple(ordered)


def _escape_errno_name(err_int: int) -> str:
    """Convert PathEscapeError.errno strictly to 'ELOOP' or 'ENOTDIR'."""
    if isinstance(err_int, bool) or not isinstance(err_int, int):
        raise ValueError(
            f"PathEscapeError.errno must be int (ELOOP/ENOTDIR), got {err_int!r}"
        )
    if err_int == errno.ELOOP:
        return "ELOOP"
    if err_int == errno.ENOTDIR:
        return "ENOTDIR"
    raise ValueError(
        f"PathEscapeError.errno must be ELOOP ({errno.ELOOP}) or "
        f"ENOTDIR ({errno.ENOTDIR}), got {err_int!r}"
    )


def _escape_to_dict(pe: PathEscapeError, kind: str) -> dict[str, str]:
    return {
        "kind": kind,
        "relative_path": pe.relative_path,
        "component": pe.component,
        "errno": _escape_errno_name(pe.errno),
    }


def _iter_exception_children(
    obj: BaseException,
) -> tuple[list[BaseException], list[BaseException]]:
    """Return (direct_linked_excs, rollback_container_excs) for BFS traversal."""
    direct: list[BaseException] = []
    for attr in ("original", "__cause__", "__context__"):
        child = getattr(obj, attr, None)
        if isinstance(child, BaseException):
            direct.append(child)

    rollback: list[BaseException] = []
    for attr in ("errors", "__rollback_errors__"):
        container = getattr(obj, attr, None)
        if isinstance(container, (tuple, list)):
            for item in container:
                if isinstance(item, BaseException):
                    rollback.append(item)
    return direct, rollback


def _collect_diagnostics_many(roots: Sequence[BaseException]) -> ExceptionDiagnostics:
    """Collect merged BFS diagnostics across one or more root exceptions."""
    if not roots:
        raise ValueError("roots must contain at least one exception")

    primary = roots[0]
    queue: deque[tuple[BaseException, bool]] = deque((r, False) for r in roots)
    seen: set[int] = set()
    notes: list[str] = []
    seen_notes: set[str] = set()
    rollback_errors: list[str] = []
    seen_rb_ids: set[int] = set()
    escapes: list[tuple[PathEscapeError, str]] = []
    seen_escape_ids: set[int] = set()
    has_boundary_error = False
    has_mount_crossed = False
    has_probe_unavailable = False

    while queue:
        obj, from_rollback = queue.popleft()
        oid = id(obj)
        if oid in seen:
            continue
        seen.add(oid)

        for note in getattr(obj, "__notes__", ()) or ():
            if isinstance(note, str) and note not in seen_notes:
                seen_notes.add(note)
                notes.append(note)

        if isinstance(obj, SourceMountCrossedError):
            has_mount_crossed = True
            has_boundary_error = True
        elif isinstance(obj, MountProbeUnavailableError):
            has_probe_unavailable = True
            has_boundary_error = True
        elif isinstance(obj, (BoundaryError, LockDisciplineError)):
            has_boundary_error = True

        if isinstance(obj, PathEscapeError) and oid not in seen_escape_ids:
            seen_escape_ids.add(oid)
            kind = getattr(obj, "escape_kind", None)
            if kind is None:
                kind = "staging_path_escape"
            elif from_rollback and kind not in ("source_path_escape", "staging_path_escape"):
                kind = "staging_path_escape"
            escapes.append((obj, kind))

        direct, rollback = _iter_exception_children(obj)
        for child in direct:
            if id(child) not in seen:
                queue.append((child, False))
        for rb in rollback:
            rid = id(rb)
            if rid not in seen_rb_ids:
                seen_rb_ids.add(rid)
                rollback_errors.append(f"{type(rb).__name__}: {rb}")
            if rid not in seen:
                queue.append((rb, True))

    selected_escape: dict[str, str] | None = None
    for pe, kind in escapes:
        if kind == "staging_path_escape":
            selected_escape = _escape_to_dict(pe, "staging_path_escape")
            break
    if selected_escape is None and escapes:
        pe, kind = escapes[0]
        selected_escape = _escape_to_dict(pe, kind)

    return ExceptionDiagnostics(
        error_type=type(primary).__name__,
        error_message=str(primary),
        rollback_errors=tuple(rollback_errors),
        notes=tuple(notes),
        current_escape=selected_escape,
        escapes=tuple(escapes),
        has_boundary_error=has_boundary_error,
        has_mount_crossed=has_mount_crossed,
        has_probe_unavailable=has_probe_unavailable,
    )


def _outer_boundary_failure_code(exc: BaseException) -> str | None:
    """Return ``'mount_table_unavailable'`` iff outer boundary check failed on probe loss."""
    if isinstance(exc, MountProbeUnavailableError):
        return "mount_table_unavailable"
    if _collect_exception_diagnostics(exc).has_probe_unavailable:
        return "mount_table_unavailable"
    return None


def _copy_stock_boundary_failure_code(diag: ExceptionDiagnostics) -> str | None:
    """Priority order for boundary failure_code in copy_stock/copy_one exception graph."""
    if diag.has_mount_crossed:
        return "source_mount_crossed"
    if diag.has_probe_unavailable:
        return "mount_table_unavailable"
    return None


def _collect_exception_diagnostics(root_exc: BaseException) -> ExceptionDiagnostics:
    """BFS diagnostic extraction with cycle protection and staging-escape priority."""
    return _collect_diagnostics_many((root_exc,))


def _tag_manifest_escape(exc: BaseException, rel: str = MANIFEST_NAME) -> None:
    """Tag untagged PathEscapeError nodes in ``exc`` with staging_path_escape."""
    queue: deque[BaseException] = deque([exc])
    seen: set[int] = set()
    while queue:
        obj = queue.popleft()
        oid = id(obj)
        if oid in seen:
            continue
        seen.add(oid)

        if isinstance(obj, PathEscapeError) and getattr(obj, "escape_kind", None) is None:
            obj.escape_kind = "staging_path_escape"
            cur_rel = getattr(obj, "relative_path", None)
            if not cur_rel or (cur_rel == getattr(obj, "component", None) and "/" in rel):
                obj.relative_path = rel

        direct, rollback = _iter_exception_children(obj)
        for child in (*direct, *rollback):
            if id(child) not in seen:
                queue.append(child)


def _build_run_report(
    *,
    status: str,
    manifest: dict | None = None,
    stopped_reason: Any = _UNSET,
    stopped_reason_secondary: Any = _UNSET,
    fetch_fatal_error: Any = _UNSET,
    current_escape: Mapping[str, object] | None = None,
    batch_added: Sequence[str] = (),
    batch_skipped: Sequence[str] = (),
    batch_failed: Sequence[dict] = (),
    inflight_recovered: dict | None = None,
    committed_bytes: Any = _UNSET,
    diagnostics: ExceptionDiagnostics | None = None,
    error_type: str | None = None,
    error_message: str | None = None,
    rollback_errors: Sequence[str] = (),
    extra_notes: Sequence[str] = (),
    failure_code: str | None = None,
) -> RunReport:
    """Construct an isolated ``RunReport`` snapshot with deep-copied mutable payloads."""
    if status not in VALID_STATUSES:
        raise ValueError(f"Unknown RunReport status {status!r}")

    manifest_snap = copy.deepcopy(manifest) if manifest is not None else None
    resolved_stopped = (
        (manifest_snap.get("stopped_reason") if manifest_snap is not None else None)
        if stopped_reason is _UNSET
        else stopped_reason
    )
    resolved_secondary = (
        (
            manifest_snap.get("stopped_reason_secondary")
            if manifest_snap is not None
            else None
        )
        if stopped_reason_secondary is _UNSET
        else stopped_reason_secondary
    )
    raw_fatal = (
        (manifest_snap.get("fetch_fatal_error") if manifest_snap is not None else None)
        if fetch_fatal_error is _UNSET
        else fetch_fatal_error
    )
    resolved_fatal = copy.deepcopy(raw_fatal) if raw_fatal is not None else None
    resolved_committed = (
        _manifest_committed_bytes(manifest_snap)
        if committed_bytes is _UNSET
        else committed_bytes
    )

    if status == "completed" and (
        resolved_fatal is not None or resolved_stopped is not None
    ):
        raise ValueError(
            "status='completed' is invalid when fetch_fatal_error or stopped_reason is set"
        )

    exit_code = 0 if status == "completed" else 1

    if current_escape is not None:
        resolved_escape: dict | None = copy.deepcopy(dict(current_escape))
    elif diagnostics is not None and diagnostics.current_escape is not None:
        resolved_escape = copy.deepcopy(diagnostics.current_escape)
    else:
        resolved_escape = None

    resolved_err_type = (
        error_type
        if error_type is not None
        else (diagnostics.error_type if diagnostics is not None else None)
    )
    resolved_err_msg = (
        error_message
        if error_message is not None
        else (diagnostics.error_message if diagnostics is not None else None)
    )
    resolved_rb = (
        tuple(rollback_errors)
        if rollback_errors
        else (diagnostics.rollback_errors if diagnostics is not None else ())
    )
    merged_notes = _dedupe_notes(
        (
            *(diagnostics.notes if diagnostics is not None else ()),
            *extra_notes,
        )
    )

    return RunReport(
        exit_code=exit_code,
        status=status,
        manifest=manifest_snap,
        stopped_reason=resolved_stopped,
        stopped_reason_secondary=resolved_secondary,
        fetch_fatal_error=resolved_fatal,
        current_escape=resolved_escape,
        batch_added=tuple(batch_added),
        batch_skipped=tuple(batch_skipped),
        batch_failed=tuple(copy.deepcopy(item) for item in batch_failed),
        inflight_recovered=(
            copy.deepcopy(inflight_recovered)
            if inflight_recovered is not None
            else None
        ),
        committed_bytes=resolved_committed,
        error_type=resolved_err_type,
        error_message=resolved_err_msg,
        rollback_errors=resolved_rb,
        notes=merged_notes,
        failure_code=failure_code,
    )


def _require_nonneg_int_fd(val: object, name: str) -> int:
    if isinstance(val, bool) or not isinstance(val, int):
        raise TypeError(f"{name} must be an int file descriptor, got {val!r}")
    if val < 0:
        raise ValueError(f"{name} must be a non-negative int, got {val!r}")
    return val


def _validate_optional_sha256_arg(val: object, name: str) -> str | None:
    if val is None:
        return None
    if not isinstance(val, str):
        raise TypeError(f"{name} must be str or None, got {type(val).__name__}")
    if _SHA256_RE.match(val) is None:
        raise ValueError(f"{name} must be a 64-char lowercase hex sha256")
    return val


def _validate_scalar_run_args(
    src_fd: int,
    stg_fd: int,
    *,
    lock_fd: int,
    stg_abs_path: str,
    seed: str,
    source_mount: Mapping[str, object],
    quota: Mapping[str, int] | None = None,
    max_bytes: int | None = DEFAULT_MAX_BYTES,
    skip_existing_verify: bool = False,
    src_abs_path: str | None = None,
    snapshot_gmt_token: str | None = None,
    confirm_no_export_window: bool = False,
    mount_proof: SourceMountProof | None = None,
    expected_mode: Literal["baseline", "comparison"] | None = None,
    expected_manifest_digest: str | None = None,
    expected_export_log_sha256: str | None = None,
) -> _ValidatedRunArgs:
    """Tier A pure scalar parameter validation before touching fd probes or disk (§1, D-S5-3)."""
    _require_nonneg_int_fd(src_fd, "src_fd")
    _require_nonneg_int_fd(stg_fd, "stg_fd")
    _require_nonneg_int_fd(lock_fd, "lock_fd")

    if not isinstance(stg_abs_path, str):
        raise TypeError(f"stg_abs_path must be str, got {type(stg_abs_path).__name__}")
    norm_stg_abs = qmt_fsroot.normalize_abs_path(stg_abs_path)

    norm_src_abs: str | None = None
    if src_abs_path is not None:
        if not isinstance(src_abs_path, str):
            raise TypeError(
                f"src_abs_path must be str or None, got {type(src_abs_path).__name__}"
            )
        if not src_abs_path:
            raise ValueError("src_abs_path must be non-empty when provided")
        norm_src_abs = qmt_fsroot.normalize_abs_path(src_abs_path)

    if not isinstance(seed, str):
        raise TypeError(f"seed must be str, got {type(seed).__name__}")
    if not seed:
        raise ValueError("seed must be a non-empty string")

    if max_bytes is not None:
        if isinstance(max_bytes, bool) or not isinstance(max_bytes, int):
            raise TypeError(f"max_bytes must be int or None, got {max_bytes!r}")
        if max_bytes < 0:
            raise ValueError(f"max_bytes must be non-negative, got {max_bytes!r}")

    if not isinstance(skip_existing_verify, bool):
        raise TypeError(
            f"skip_existing_verify must be bool, got {skip_existing_verify!r}"
        )

    if not isinstance(confirm_no_export_window, bool):
        raise TypeError(
            "confirm_no_export_window must be bool, "
            f"got {type(confirm_no_export_window).__name__}"
        )

    if snapshot_gmt_token is not None:
        if not isinstance(snapshot_gmt_token, str):
            raise TypeError(
                "snapshot_gmt_token must be str or None, "
                f"got {type(snapshot_gmt_token).__name__}"
            )
        if qmt_manifest._GMT_TOKEN_RE.match(snapshot_gmt_token) is None:
            raise ValueError(
                "snapshot_gmt_token must match @GMT-YYYY.MM.DD-HH.MM.SS"
            )

    if snapshot_gmt_token is not None and confirm_no_export_window:
        raise ValueError(
            "snapshot_gmt_token and confirm_no_export_window are mutually exclusive"
        )
    if skip_existing_verify and (
        snapshot_gmt_token is not None or confirm_no_export_window
    ):
        raise ValueError(
            "skip_existing_verify cannot be combined with snapshot_gmt_token or confirm_no_export_window"
        )

    if quota is not None and not isinstance(quota, Mapping):
        raise TypeError(f"quota must be a Mapping or None, got {type(quota).__name__}")
    resolved_quota = qmt_pool.resolve_quota(quota)

    if not isinstance(source_mount, Mapping):
        raise TypeError(
            f"source_mount must be a Mapping, got {type(source_mount).__name__}"
        )
    for req_key in ("fstype", "device", "source_root_relative"):
        if req_key not in source_mount:
            raise ValueError(f"source_mount is missing required key {req_key!r}")

    fstype_val = source_mount["fstype"]
    if not isinstance(fstype_val, str):
        raise TypeError(f"source_mount['fstype'] must be str, got {fstype_val!r}")
    if not fstype_val:
        raise ValueError("source_mount['fstype'] must be non-empty")

    raw_device = source_mount["device"]
    canonical_device, safe_device_reason = qmt_manifest.check_smb_device(
        raw_device, label="source_mount.device"
    )
    if canonical_device is None:
        assert safe_device_reason is not None
        if not isinstance(raw_device, str):
            raise TypeError(safe_device_reason)
        raise ValueError(safe_device_reason)

    rel_val = source_mount["source_root_relative"]
    if not isinstance(rel_val, str):
        raise TypeError(
            f"source_mount['source_root_relative'] must be str, got {rel_val!r}"
        )

    if "gmt_token" in source_mount:
        sm_tok = source_mount["gmt_token"]
        if not isinstance(sm_tok, str):
            raise TypeError("source_mount['gmt_token'] must be str when present")
        if qmt_manifest._GMT_TOKEN_RE.match(sm_tok) is None:
            raise ValueError(
                "source_mount['gmt_token'] must match @GMT-YYYY.MM.DD-HH.MM.SS"
            )

    if expected_mode is not None:
        if not isinstance(expected_mode, str):
            raise TypeError(
                f"expected_mode must be str or None, got {type(expected_mode).__name__}"
            )
        if expected_mode not in ("baseline", "comparison"):
            raise ValueError(
                f"expected_mode must be 'baseline', 'comparison', or None, got {expected_mode!r}"
            )

    norm_exp_digest = _validate_optional_sha256_arg(
        expected_manifest_digest, "expected_manifest_digest"
    )
    if expected_mode == "baseline" and norm_exp_digest is not None:
        raise ValueError(
            "expected_manifest_digest must be None when expected_mode == 'baseline'"
        )
    norm_exp_log_sha = _validate_optional_sha256_arg(
        expected_export_log_sha256, "expected_export_log_sha256"
    )

    if (snapshot_gmt_token is not None or confirm_no_export_window) and mount_proof is None:
        raise ValueError(
            "mount_proof is required whenever snapshot_gmt_token or confirm_no_export_window is set"
        )
    if mount_proof is not None and not isinstance(mount_proof, SourceMountProof):
        raise ValueError(
            f"mount_proof must be SourceMountProof or None, got {type(mount_proof).__name__}"
        )

    if (
        snapshot_gmt_token is not None
        and "gmt_token" in source_mount
        and source_mount["gmt_token"] != snapshot_gmt_token
    ):
        raise ValueError(
            "source_mount['gmt_token'] does not match snapshot_gmt_token"
        )
    if expected_mode == "baseline" and (
        ("gmt_token" in source_mount) != (snapshot_gmt_token is not None)
    ):
        raise ValueError(
            "baseline mode requires source_mount 'gmt_token' presence to match snapshot_gmt_token"
        )

    mount_copy = copy.deepcopy(dict(source_mount))

    return _ValidatedRunArgs(
        norm_stg_abs=norm_stg_abs,
        norm_src_abs=norm_src_abs,
        seed=seed,
        source_mount=mount_copy,
        canonical_device=canonical_device,
        quota=resolved_quota,
        max_bytes=max_bytes,
        skip_existing_verify=skip_existing_verify,
        snapshot_gmt_token=snapshot_gmt_token,
        confirm_no_export_window=confirm_no_export_window,
        mount_proof=mount_proof,
        expected_mode=expected_mode,
        expected_manifest_digest=norm_exp_digest,
        expected_export_log_sha256=norm_exp_log_sha,
    )


_validate_run_args = _validate_scalar_run_args


def _verify_startup_mount_proof(
    src_fd: int,
    args: _ValidatedRunArgs,
    *,
    fd_mount_id_reader: Callable[[int], int | None] | None = None,
    allow_test_proof: bool = False,
) -> tuple[int | None, RunReport | None]:
    """Tier A read-only fd/probe verification strictly prior to ``begin_run``."""
    try:
        if args.mount_proof is not None:
            pinned = qmt_source_boundary.verify_mount_proof(
                args.mount_proof,
                src_fd,
                expected_canonical_device=args.canonical_device,
                expected_source_root_relative=args.source_mount["source_root_relative"],
                expected_gmt_token=args.snapshot_gmt_token,
                require_snapshot=(args.snapshot_gmt_token is not None),
                fd_mount_id_reader=fd_mount_id_reader,
                allow_test_proof=allow_test_proof,
            )
            return pinned, None

        reader = (
            qmt_source_boundary.default_fd_mount_id_reader
            if fd_mount_id_reader is None
            else fd_mount_id_reader
        )
        return reader(src_fd), None
    except MountProbeUnavailableError as exc:
        return None, _build_run_report(
            status="boundary_lost",
            failure_code="mount_table_unavailable",
            manifest=None,
            diagnostics=_collect_exception_diagnostics(exc),
        )


def _assert_boundary(
    norm_stg_abs: str,
    stg_fd: int,
    lock_fd: int,
    norm_src_abs: str | None = None,
    src_fd: int | None = None,
    *,
    expected_src_mount_id: int | None | object = None,
    fd_mount_id_reader: Callable[[int], int | None] | None = None,
    wrap_oserror: bool = False,
) -> None:
    """Re-verify pinned dir fds (mount-aware for --source) and exclusive staging lock."""
    exp_mnt_id = None if expected_src_mount_id is UNSET_MOUNT_ID else expected_src_mount_id
    try:
        qmt_fsroot.assert_fd_still_at(norm_stg_abs, stg_fd, label="--dest/--staging")
        if norm_src_abs is not None:
            if src_fd is None:
                raise ValueError("src_fd is required when norm_src_abs is provided")
            qmt_source_boundary.assert_source_fd_still_at(
                norm_src_abs,
                src_fd,
                expected_mount_id=exp_mnt_id,  # type: ignore[arg-type]
                fd_mount_id_reader=fd_mount_id_reader,
                label="--source",
            )
        qmt_fsroot.assert_lock_still_held(stg_fd, STAGING_LOCK_NAME, lock_fd)
    except SourceBoundaryError as exc:
        if exc.error_code == "mount_table_unavailable":
            raise MountProbeUnavailableError(str(exc)) from exc
        raise BoundaryError(str(exc)) from exc
    except (LockDisciplineError, BoundaryError):
        raise
    except OSError as exc:
        if wrap_oserror:
            raise BoundaryError(str(exc)) from exc
        raise


def _check_startup_boundary(
    norm_stg_abs: str,
    stg_fd: int,
    lock_fd: int,
    seed: str,
    norm_src_abs: str | None = None,
    src_fd: int | None = None,
    *,
    expected_src_mount_id: int | None | object = None,
    fd_mount_id_reader: Callable[[int], int | None] | None = None,
) -> tuple[dict, RunReport | None]:
    """Read-only startup identity/lock/ownership gate prior to ``begin_run`` (§2.1)."""
    try:
        _assert_boundary(
            norm_stg_abs,
            stg_fd,
            lock_fd,
            norm_src_abs=norm_src_abs,
            src_fd=src_fd,
            expected_src_mount_id=expected_src_mount_id,
            fd_mount_id_reader=fd_mount_id_reader,
        )
    except (LockDisciplineError, BoundaryError, OSError) as exc:
        return {}, _build_run_report(
            status="boundary_lost",
            failure_code=_outer_boundary_failure_code(exc),
            manifest=None,
            diagnostics=_collect_exception_diagnostics(exc),
        )

    try:
        owner = qmt_fsroot.verify_owner_marker(
            stg_fd,
            STAGING_OWNER_MARKER,
            expect_tool="qmt_fetch",
            self_field="dest",
            self_value=norm_stg_abs,
        )
    except PathEscapeError as exc:
        _tag_manifest_escape(exc, rel=STAGING_OWNER_MARKER)
        return {}, _build_run_report(
            status="staging_path_escape",
            manifest=None,
            diagnostics=_collect_exception_diagnostics(exc),
        )
    except (MarkerInvalidError, NotARegularFileError, RecursionError) as exc:
        return {}, _build_run_report(
            status="startup_rejected",
            failure_code="owner_marker_invalid",
            manifest=None,
            diagnostics=_collect_exception_diagnostics(exc),
        )
    except OSError as exc:
        return {}, _build_run_report(
            status="os_error",
            manifest=None,
            diagnostics=_collect_exception_diagnostics(exc),
        )

    if owner.get("seed") != seed:
        err = MarkerInvalidError(
            f"归属标记 {STAGING_OWNER_MARKER!r} 的 seed 为 {owner.get('seed')!r}，"
            f"与期望的 {seed!r} 不符——拒绝在此 staging 上继续。"
        )
        return {}, _build_run_report(
            status="startup_rejected",
            failure_code="seed_mismatch",
            manifest=None,
            diagnostics=_collect_exception_diagnostics(err),
        )

    return owner, None


def _read_manifest_with_digest(stg_fd: int) -> tuple[dict, str] | None:
    """Safely stream-read and validate ``fetch_manifest.json`` along with its sha256."""
    try:
        fd, st = qmt_fsroot.open_regular_probe(
            stg_fd, MANIFEST_NAME, flags=os.O_RDONLY
        )
    except FileNotFoundError:
        return None
    except NotARegularFileError as exc:
        raise ManifestInvalidError(
            f"{MANIFEST_NAME} 存在但不是普通文件——拒绝。"
        ) from exc
    except PathEscapeError as exc:
        _tag_manifest_escape(exc, rel=MANIFEST_NAME)
        raise

    pending: BaseException | None = None
    try:
        if not stat.S_ISREG(st.st_mode):
            raise ManifestInvalidError(
                f"{MANIFEST_NAME} 存在但不是普通文件——拒绝。"
            )
        chunks: list[bytes] = []
        total = 0
        while True:
            to_read = min(_READ_CHUNK_BYTES, _MANIFEST_MAX_BYTES + 1 - total)
            block = os.read(fd, to_read)
            if not block:
                break
            total += len(block)
            if total > _MANIFEST_MAX_BYTES:
                raise ManifestInvalidError(
                    f"{MANIFEST_NAME} 过大（读取过程中超过上限 "
                    f"{_MANIFEST_MAX_BYTES} 字节）——拒绝。"
                )
            chunks.append(block)
    except BaseException as exc:
        pending = exc
        raise
    finally:
        qmt_fetch._close_or_note(fd, pending)

    data = b"".join(chunks)
    if not data:
        raise ManifestInvalidError(f"{MANIFEST_NAME} 是空文件")

    try:
        payload = json.loads(data.decode("utf-8"))
    except (UnicodeDecodeError, ValueError, RecursionError) as exc:
        raise ManifestInvalidError(
            f"{MANIFEST_NAME} 不是合法 JSON：{exc}。"
        ) from exc

    return qmt_manifest.validate_manifest(payload), hashlib.sha256(data).hexdigest()


def _single_reread_manifest(
    stg_fd: int,
) -> tuple[tuple[dict, str] | None, BaseException | None]:
    """Perform the single allowed read-only manifest reread after commit failure."""
    try:
        return _read_manifest_with_digest(stg_fd), None
    except Exception as exc:
        return None, exc


def _classify_reread_durability(
    reread_result: tuple[dict, str] | None,
    reread_exc: BaseException | None,
    *,
    pre_digest: str | None,
    fallback_manifest: dict | None,
    prefix: str,
) -> tuple[dict | None, str]:
    """Compare single diagnostic reread against pre-commit digest."""
    if pre_digest is None:
        if reread_exc is not None:
            return None, f"{prefix}=uncertain; disk_state=unverified"
        if reread_result is None:
            return None, f"{prefix}=not_published_or_unchanged; disk_matches_ledger=true"
        return reread_result[0], f"{prefix}=uncertain; disk_changed=true"

    if reread_exc is not None or reread_result is None:
        return fallback_manifest, f"{prefix}=uncertain; disk_state=unverified"
    if reread_result[1] == pre_digest:
        return (
            fallback_manifest,
            f"{prefix}=not_published_or_unchanged; disk_matches_ledger=true",
        )
    return reread_result[0], f"{prefix}=uncertain; disk_changed=true"


def _merge_failure_notes(
    *,
    primary_exc: BaseException | None,
    commit_exc: BaseException,
    commit_label: str,
    reread_result: tuple[dict, str] | None,
    reread_exc: BaseException | None,
    durability_note: str,
    extra_notes: Sequence[str],
    primary_stop_tag: str | None = None,
) -> tuple[ExceptionDiagnostics, list[str]]:
    excs: list[BaseException] = [
        e for e in (primary_exc, commit_exc, reread_exc) if e is not None
    ]
    diag = _collect_diagnostics_many(excs)
    notes: list[str] = []
    if primary_exc is not None:
        notes.append(f"{commit_label}={type(commit_exc).__name__}: {commit_exc}")
    if reread_exc is not None:
        notes.append(f"reread_error={type(reread_exc).__name__}: {reread_exc}")
    elif reread_result is None:
        notes.append("reread_manifest_missing=true")
    if primary_stop_tag is not None:
        notes.append(primary_stop_tag)
    notes.append(durability_note)
    notes.extend(extra_notes)
    return diag, notes


def _commit_stock_checked(
    stg_fd: int,
    payload: dict,
    *,
    ledger: RunLedger,
    last_committed_manifest: dict | None,
    norm_stg_abs: str,
    lock_fd: int,
    norm_src_abs: str | None = None,
    src_fd: int | None = None,
    expected_src_mount_id: int | None | object = None,
    fd_mount_id_reader: Callable[[int], int | None] | None = None,
    recovery: RecoveryScope | None = None,
    preflight: Callable[[], RunReport | None] | None = None,
    batch_added: Sequence[str] = (),
    batch_skipped: Sequence[str] = (),
    batch_failed: Sequence[dict] = (),
    inflight_recovered: dict | None = None,
    extra_notes: Sequence[str] = (),
) -> dict | RunReport:
    """Checked standalone ``commit_stock`` wrapper with single-reread failure reporting."""
    payload_to_write = copy.deepcopy(payload)

    if preflight is not None:
        try:
            preflight_report = preflight()
        except PathEscapeError as exc:
            _tag_manifest_escape(exc, rel=MANIFEST_NAME)
            diag = _collect_exception_diagnostics(exc)
            esc_kind = (
                diag.current_escape["kind"]
                if diag.current_escape is not None
                else "staging_path_escape"
            )
            return _build_run_report(
                status=esc_kind,
                manifest=last_committed_manifest,
                batch_added=batch_added,
                batch_skipped=batch_skipped,
                batch_failed=batch_failed,
                inflight_recovered=inflight_recovered,
                diagnostics=diag,
                extra_notes=extra_notes,
            )
        except (ManifestInvalidError, ManifestVersionError) as exc:
            fc = (
                "manifest_version_mismatch"
                if isinstance(exc, ManifestVersionError)
                else "manifest_invalid"
            )
            return _build_run_report(
                status="startup_rejected",
                failure_code=fc,
                manifest=last_committed_manifest,
                batch_added=batch_added,
                batch_skipped=batch_skipped,
                batch_failed=batch_failed,
                inflight_recovered=inflight_recovered,
                diagnostics=_collect_exception_diagnostics(exc),
                extra_notes=extra_notes,
            )
        except (LockDisciplineError, BoundaryError, OSError) as exc:
            return _build_run_report(
                status="boundary_lost",
                failure_code=_outer_boundary_failure_code(exc),
                manifest=last_committed_manifest,
                batch_added=batch_added,
                batch_skipped=batch_skipped,
                batch_failed=batch_failed,
                inflight_recovered=inflight_recovered,
                diagnostics=_collect_exception_diagnostics(exc),
                extra_notes=extra_notes,
            )
        if isinstance(preflight_report, RunReport):
            return preflight_report
    else:
        try:
            _assert_boundary(
                norm_stg_abs,
                stg_fd,
                lock_fd,
                norm_src_abs=norm_src_abs,
                src_fd=src_fd,
                expected_src_mount_id=expected_src_mount_id,
                fd_mount_id_reader=fd_mount_id_reader,
            )
        except (LockDisciplineError, BoundaryError, OSError) as exc:
            return _build_run_report(
                status="boundary_lost",
                failure_code=_outer_boundary_failure_code(exc),
                manifest=last_committed_manifest,
                batch_added=batch_added,
                batch_skipped=batch_skipped,
                batch_failed=batch_failed,
                inflight_recovered=inflight_recovered,
                diagnostics=_collect_exception_diagnostics(exc),
                extra_notes=extra_notes,
            )

    pre_commit_digest = ledger.digest if ledger.existed else None
    try:
        return qmt_manifest.commit_stock(
            stg_fd, payload_to_write, ledger=ledger, recovery=recovery
        )
    except Exception as commit_exc:
        reread_result, reread_exc = _single_reread_manifest(stg_fd)
        _tag_manifest_escape(commit_exc, rel=MANIFEST_NAME)
        if reread_exc is not None:
            _tag_manifest_escape(reread_exc, rel=MANIFEST_NAME)

        report_manifest, durability_note = _classify_reread_durability(
            reread_result,
            reread_exc,
            pre_digest=pre_commit_digest,
            fallback_manifest=last_committed_manifest,
            prefix="commit_durability",
        )

        diag, notes = _merge_failure_notes(
            primary_exc=None,
            commit_exc=commit_exc,
            commit_label="commit_error",
            reread_result=reread_result,
            reread_exc=reread_exc,
            durability_note=durability_note,
            extra_notes=extra_notes,
        )

        if diag.current_escape is not None:
            status = diag.current_escape["kind"]
        elif diag.has_boundary_error:
            status = "boundary_lost"
        else:
            status = "os_error"

        return _build_run_report(
            status=status,
            manifest=report_manifest,
            current_escape=diag.current_escape,
            batch_added=batch_added,
            batch_skipped=batch_skipped,
            batch_failed=batch_failed,
            inflight_recovered=inflight_recovered,
            diagnostics=diag,
            extra_notes=notes,
        )


def _outcome_primary_status(outcome: FinalOutcome) -> str | None:
    if outcome.kind == "max_bytes":
        return "max_bytes"
    if outcome.kind == "escape" and outcome.escape is not None:
        return str(outcome.escape["kind"])
    if outcome.kind == "clean" and outcome.staging_recheck == "failed":
        return "staging_recheck_failed"
    return None


def _finalize_run(
    stg_fd: int,
    last_committed_manifest: dict | None,
    *,
    outcome: FinalOutcome,
    ledger: RunLedger,
    norm_stg_abs: str,
    lock_fd: int,
    norm_src_abs: str | None = None,
    src_fd: int | None = None,
    expected_src_mount_id: int | None | object = None,
    fd_mount_id_reader: Callable[[int], int | None] | None = None,
    recheck_verdict: Literal["passed", "failed"] | None = None,
    source_verification: str = "partial",
    source_verification_evidence: Mapping[str, Any] | None = None,
    operator_attestation: Mapping[str, Any] | None = None,
    batch_added: Sequence[str] = (),
    batch_skipped: Sequence[str] = (),
    batch_failed: Sequence[dict] = (),
    inflight_recovered: dict | None = None,
    primary_exc: BaseException | None = None,
    current_escape: Mapping[str, object] | None = None,
    extra_notes: Sequence[str] = (),
) -> RunReport:
    """Shared finalization gate enforcing D-S4b-1/D-S5-3 priority table and single-reread rules."""
    if current_escape is not None:
        effective_escape: dict | None = copy.deepcopy(dict(current_escape))
    elif outcome.kind == "escape" and outcome.escape is not None:
        effective_escape = dict(outcome.escape)
    else:
        effective_escape = None

    if last_committed_manifest is None:
        raise ValueError(
            "last_committed_manifest must not be None when calling commit_final"
        )

    payload = copy.deepcopy(last_committed_manifest)
    payload["source_verification"] = source_verification
    payload["source_verification_evidence"] = (
        copy.deepcopy(dict(source_verification_evidence))
        if source_verification_evidence is not None
        else {"level": "partial", "passes": []}
    )
    if source_verification != "full":
        payload.pop("operator_attestation", None)
    elif operator_attestation is not None:
        payload["operator_attestation"] = copy.deepcopy(dict(operator_attestation))

    pre_final_digest = ledger.digest
    primary_status = _outcome_primary_status(outcome)
    primary_stop_tag = (
        f"primary_stop_outcome={primary_status}"
        if primary_status is not None
        else None
    )

    try:
        _assert_boundary(
            norm_stg_abs,
            stg_fd,
            lock_fd,
            norm_src_abs=norm_src_abs,
            src_fd=src_fd,
            expected_src_mount_id=expected_src_mount_id,
            fd_mount_id_reader=fd_mount_id_reader,
        )
    except (LockDisciplineError, BoundaryError, OSError) as boundary_exc:
        excs = [e for e in (primary_exc, boundary_exc) if e is not None]
        diag = _collect_diagnostics_many(excs)
        notes: list[str] = []
        if primary_exc is not None:
            notes.append(f"boundary_error={type(boundary_exc).__name__}: {boundary_exc}")
        if primary_stop_tag is not None:
            notes.append(primary_stop_tag)
        notes.extend(extra_notes)
        return _build_run_report(
            status="boundary_lost",
            failure_code=_outer_boundary_failure_code(boundary_exc),
            manifest=last_committed_manifest,
            current_escape=effective_escape,
            batch_added=batch_added,
            batch_skipped=batch_skipped,
            batch_failed=batch_failed,
            inflight_recovered=inflight_recovered,
            diagnostics=diag,
            extra_notes=notes,
        )

    try:
        committed = qmt_manifest.commit_final(
            stg_fd, payload, outcome=outcome, ledger=ledger
        )
    except Exception as fin_exc:
        reread_result, reread_exc = _single_reread_manifest(stg_fd)
        _tag_manifest_escape(fin_exc, rel=MANIFEST_NAME)
        if reread_exc is not None:
            _tag_manifest_escape(reread_exc, rel=MANIFEST_NAME)

        fin_excs = [e for e in (fin_exc, reread_exc) if e is not None]
        fin_diag = _collect_diagnostics_many(fin_excs)

        # D-S4b-1 unique top-down priority table:
        # 1. staging_path_escape in [fin_exc, reread_exc]
        # 2. non-clean primary stop (max_bytes / source_path_escape / staging_path_escape / staging_recheck_failed)
        # 3. source_path_escape in [fin_exc, reread_exc] (when primary is clean_finish)
        # 4. os_error
        staging_escape_dict: dict[str, str] | None = None
        source_escape_dict: dict[str, str] | None = None
        for pe, kind in fin_diag.escapes:
            if kind == "staging_path_escape" and staging_escape_dict is None:
                staging_escape_dict = _escape_to_dict(pe, "staging_path_escape")
            elif kind == "source_path_escape" and source_escape_dict is None:
                source_escape_dict = _escape_to_dict(pe, "source_path_escape")

        if staging_escape_dict is not None:
            status = "staging_path_escape"
            final_escape: dict | None = staging_escape_dict
        elif primary_status is not None:
            status = primary_status
            final_escape = (
                effective_escape if effective_escape is not None else source_escape_dict
            )
        elif source_escape_dict is not None:
            status = "source_path_escape"
            final_escape = source_escape_dict
        else:
            status = "os_error"
            final_escape = effective_escape

        report_manifest, durability_note = _classify_reread_durability(
            reread_result,
            reread_exc,
            pre_digest=pre_final_digest,
            fallback_manifest=last_committed_manifest,
            prefix="final_commit_durability",
        )

        merged_diag, notes = _merge_failure_notes(
            primary_exc=primary_exc,
            commit_exc=fin_exc,
            commit_label="finalize_error",
            reread_result=reread_result,
            reread_exc=reread_exc,
            durability_note=durability_note,
            extra_notes=extra_notes,
            primary_stop_tag=primary_stop_tag,
        )

        return _build_run_report(
            status=status,
            manifest=report_manifest,
            current_escape=final_escape,
            batch_added=batch_added,
            batch_skipped=batch_skipped,
            batch_failed=batch_failed,
            inflight_recovered=inflight_recovered,
            diagnostics=merged_diag,
            extra_notes=notes,
        )

    if primary_status is not None:
        final_status = primary_status
    elif committed.get("fetch_fatal_error") is not None:
        final_status = "completed_with_retained_fatal"
    else:
        final_status = "completed"

    diag = (
        _collect_exception_diagnostics(primary_exc)
        if primary_exc is not None
        else None
    )
    return _build_run_report(
        status=final_status,
        manifest=committed,
        current_escape=effective_escape,
        batch_added=batch_added,
        batch_skipped=batch_skipped,
        batch_failed=batch_failed,
        inflight_recovered=inflight_recovered,
        diagnostics=diag,
        extra_notes=extra_notes,
    )


# ── Task 3: Startup Sequence, Bootstrap Guard & Sweep,
#           Resume Validation & P2-F3 Staging Recheck (D-S4b-1) ──

_SHA256_RE = re.compile(r"^[0-9a-f]{64}\Z")
_INFLIGHT_RECOVERY_STATE_KEYS = frozenset({
    "marker_digest",
    "phase",
    "tier",
    "pre_refund_cursor",
    "code",
    "market",
    "universe_idx",
})
_SYSTEM_ADMISSION_FILES = frozenset({
    STAGING_OWNER_MARKER,
    STAGING_LOCK_NAME,
    f"{STAGING_LOCK_NAME}.holder",
})
_BOOTSTRAP_ROOT_EXACT_SWEEP = frozenset({
    "export_log.csv",
    "export_log.csv.part",
    qmt_fetch.INFLIGHT,
})
_BOOTSTRAP_WRITER_TMP_PATTERNS = (
    re.compile(r"^export_log\.csv\.part\.\d+\.[0-9a-f]{12}\.tmp\Z", re.ASCII),
    re.compile(r"^fetch_manifest\.json\.\d+\.[0-9a-f]{12}\.tmp\Z", re.ASCII),
    re.compile(r"^\.staging\.lock\.holder\.\d+\.[0-9a-f]{12}\.tmp\Z", re.ASCII),
    re.compile(r"^\.staging_owner\.json\.\d+\.[0-9a-f]{12}\.tmp\Z", re.ASCII),
)


class _BootstrapRejectedError(ValueError):
    """Internal marker when bootstrap guard or sweep rejects unexpected contents."""


class _FileVerifyMismatch(ValueError):
    """Internal marker when a probed file size, relative_path, or sha256 mismatches."""


@dataclass
class _StartupState:
    """Validated startup context handed to recovery and run loop."""

    args: _ValidatedRunArgs
    manifest: dict
    last_committed_manifest: dict
    ledger: RunLedger
    budget: qmt_fetch.ByteBudget
    recheck_verdict: Literal["passed", "failed"] | None
    resumed: bool = False
    expected_src_mount_id: int | None = None


def _is_nonbool_int(val: object) -> bool:
    return isinstance(val, int) and not isinstance(val, bool)


def _utc_iso_now() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def _is_bootstrap_root_sweepable(name: str) -> bool:
    return (
        name in _BOOTSTRAP_ROOT_EXACT_SWEEP
        or name.endswith(qmt_fetch.PART)
        or any(p.match(name) is not None for p in _BOOTSTRAP_WRITER_TMP_PATTERNS)
    )


def _new_staging_escape(relpath: str, component: str, err_int: int) -> PathEscapeError:
    exc = PathEscapeError(relative_path=relpath, component=component, errno=err_int)
    exc.escape_kind = "staging_path_escape"
    return exc


def _open_parent_if_nested(root_fd: int, relpath: str) -> tuple[int, str, bool]:
    """Return ``(parent_fd, leaf, close_parent)`` for ``relpath`` under ``root_fd``."""
    if "/" not in relpath:
        return root_fd, relpath, False
    pfd, leaf = qmt_fsroot.parent_fd_under(root_fd, relpath)
    return pfd, leaf, True


def _stream_hash_open_fd(
    fd: int,
    relpath: str,
    *,
    expected_bytes: int | None = None,
    expected_sha256: str | None = None,
    return_bytes: bool = False,
) -> tuple[bytes | None, str]:
    """Stream-read an open regular fd, check exact bytes/sha256, and return ``(raw, digest)``."""
    hasher = hashlib.sha256()
    chunks: list[bytes] = []
    total = 0
    while True:
        if expected_bytes is not None:
            remaining = expected_bytes + 1 - total
            if remaining <= 0:
                break
            to_read = min(_READ_CHUNK_BYTES, remaining)
        else:
            to_read = _READ_CHUNK_BYTES
        block = os.read(fd, to_read)
        if not block:
            break
        total += len(block)
        if expected_bytes is not None and total > expected_bytes:
            raise _FileVerifyMismatch(
                f"{relpath} 实际字节数超过预期 {expected_bytes}。"
            )
        hasher.update(block)
        if return_bytes:
            chunks.append(block)

    if expected_bytes is not None and total != expected_bytes:
        raise _FileVerifyMismatch(
            f"{relpath} 字节数 {total} 与预期 {expected_bytes} 不符。"
        )
    digest = hasher.hexdigest()
    if expected_sha256 is not None and digest != expected_sha256:
        raise _FileVerifyMismatch(
            f"{relpath} sha256 {digest} 与预期 {expected_sha256} 不符。"
        )
    return (b"".join(chunks) if return_bytes else None), digest


def _stream_verify_regular(
    root_fd: int,
    relpath: str,
    *,
    escape_kind: str,
    expected_bytes: int | None = None,
    expected_sha256: str | None = None,
    check_st_size: bool = False,
    return_bytes: bool = False,
) -> bytes | None:
    """Probe ``relpath`` safely with O_NOFOLLOW + O_NONBLOCK and stream-verify bytes/sha256."""
    try:
        pfd, leaf, close_pfd = _open_parent_if_nested(root_fd, relpath)
    except PathEscapeError as exc:
        exc.escape_kind = escape_kind
        exc.relative_path = relpath
        raise

    pending_pfd: BaseException | None = None
    try:
        try:
            fd, st = qmt_fsroot.open_regular_probe(pfd, leaf, flags=os.O_RDONLY)
        except PathEscapeError as exc:
            exc.escape_kind = escape_kind
            exc.relative_path = relpath
            raise

        pending_fd: BaseException | None = None
        try:
            if not stat.S_ISREG(st.st_mode):
                raise NotARegularFileError(relpath, st)
            if check_st_size and expected_bytes is not None and st.st_size != expected_bytes:
                raise _FileVerifyMismatch(
                    f"{relpath} 大小 {st.st_size} 与账本预期 {expected_bytes} 不符。"
                )

            raw, _digest = _stream_hash_open_fd(
                fd,
                relpath,
                expected_bytes=expected_bytes,
                expected_sha256=expected_sha256,
                return_bytes=return_bytes,
            )
            return raw
        except BaseException as exc:
            pending_fd = exc
            raise
        finally:
            qmt_fetch._close_or_note(fd, pending_fd)
    except BaseException as exc:
        pending_pfd = exc
        raise
    finally:
        if close_pfd:
            qmt_fetch._close_or_note(pfd, pending_pfd)


def _verify_confined_source_file(
    src_fd: int,
    relpath: str,
    *,
    expected_dev: int | None = None,
    expected_mount_id: int | None | object = UNSET_MOUNT_ID,
    fd_mount_id_reader: Callable[[int], int | None] | None = None,
    expected_bytes: int | None = None,
    expected_sha256: str | None = None,
) -> str:
    """Open ``relpath`` under ``src_fd`` via ``open_source_confined`` and stream-verify."""
    fd, st = qmt_source_boundary.open_source_confined(
        src_fd,
        relpath,
        expected_dev=expected_dev,
        expected_mount_id=expected_mount_id,
        fd_mount_id_reader=fd_mount_id_reader,
        is_dir=False,
    )
    pending: BaseException | None = None
    try:
        if not stat.S_ISREG(st.st_mode):
            raise NotARegularFileError(relpath, st)
        if expected_bytes is not None and st.st_size != expected_bytes:
            raise _FileVerifyMismatch(
                f"{relpath} 大小 {st.st_size} 与账本预期 {expected_bytes} 不符。"
            )
        _, digest = _stream_hash_open_fd(
            fd,
            relpath,
            expected_bytes=expected_bytes,
            expected_sha256=expected_sha256,
            return_bytes=False,
        )
        return digest
    except BaseException as exc:
        pending = exc
        raise
    finally:
        qmt_fetch._close_or_note(fd, pending)


def _report_for_escape(
    exc: PathEscapeError,
    *,
    escape_kind: str,
    fallback_rel: str,
    stg_fd: int | None = None,
    ledger: RunLedger | None = None,
    last_committed_manifest: dict | None = None,
    manifest: dict | None = None,
    norm_stg_abs: str | None = None,
    lock_fd: int | None = None,
    norm_src_abs: str | None = None,
    src_fd: int | None = None,
    expected_src_mount_id: int | None | object = None,
    fd_mount_id_reader: Callable[[int], int | None] | None = None,
    recheck_verdict: Literal["passed", "failed"] | None = None,
    batch_added: Sequence[str] = (),
    batch_skipped: Sequence[str] = (),
    batch_failed: Sequence[dict] = (),
    inflight_recovered: dict | None = None,
    extra_notes: Sequence[str] = (),
) -> RunReport:
    """Normalize ``PathEscapeError`` and route via ``_finalize_run`` when resuming."""
    exc.escape_kind = escape_kind
    cur_rel = getattr(exc, "relative_path", None)
    if not cur_rel or (cur_rel == getattr(exc, "component", None) and "/" in fallback_rel):
        exc.relative_path = fallback_rel
    rel = exc.relative_path
    comp = exc.component or rel.rsplit("/", 1)[-1] or rel

    if (
        ledger is not None
        and stg_fd is not None
        and norm_stg_abs is not None
        and lock_fd is not None
    ):
        target_manifest = (
            last_committed_manifest if last_committed_manifest is not None else manifest
        )
        return _finalize_run(
            stg_fd,
            target_manifest,
            outcome=qmt_manifest.escape_stop(
                kind=escape_kind,
                relative_path=rel,
                component=comp,
                errno=_escape_errno_name(exc.errno),
            ),
            ledger=ledger,
            norm_stg_abs=norm_stg_abs,
            lock_fd=lock_fd,
            norm_src_abs=norm_src_abs,
            src_fd=src_fd,
            expected_src_mount_id=expected_src_mount_id,
            fd_mount_id_reader=fd_mount_id_reader,
            recheck_verdict=recheck_verdict,
            batch_added=batch_added,
            batch_skipped=batch_skipped,
            batch_failed=batch_failed,
            inflight_recovered=inflight_recovered,
            primary_exc=exc,
            extra_notes=extra_notes,
        )
    return _build_run_report(
        status=escape_kind,
        manifest=(last_committed_manifest if last_committed_manifest is not None else manifest),
        batch_added=batch_added,
        batch_skipped=batch_skipped,
        batch_failed=batch_failed,
        inflight_recovered=inflight_recovered,
        diagnostics=_collect_exception_diagnostics(exc),
        extra_notes=extra_notes,
    )


def _scan_bootstrap_dir(
    cur_fd: int,
    prefix: str | None,
    *,
    stg_fd: int,
    sweep_targets: list[tuple[str | None, str]],
) -> None:
    """Recursively validate bootstrap staging tree before any deletion (D-S4b-1 step 2)."""
    with os.scandir(cur_fd) as entries:
        for entry in entries:
            rel = entry.name if prefix is None else f"{prefix}/{entry.name}"
            if entry.is_symlink():
                raise _new_staging_escape(rel, entry.name, errno.ELOOP)
            if entry.is_dir(follow_symlinks=False):
                if prefix is not None:
                    raise _BootstrapRejectedError(
                        f"引导态周期目录 {prefix!r} 内出现嵌套子目录 {rel!r}，拒绝清理。"
                    )
                if entry.name not in PERIOD_DIRS:
                    raise _BootstrapRejectedError(
                        f"引导态根目录出现未知子目录 {rel!r}，拒绝清理。"
                    )
                try:
                    sub_fd = qmt_fsroot.open_under(
                        stg_fd,
                        entry.name,
                        flags=os.O_RDONLY | os.O_DIRECTORY,
                        create_dirs=False,
                    )
                except PathEscapeError as exc:
                    _tag_manifest_escape(exc, rel=rel)
                    raise
                pending: BaseException | None = None
                try:
                    _scan_bootstrap_dir(
                        sub_fd,
                        entry.name,
                        stg_fd=stg_fd,
                        sweep_targets=sweep_targets,
                    )
                except BaseException as exc:
                    pending = exc
                    raise
                finally:
                    qmt_fetch._close_or_note(sub_fd, pending)
                continue

            st = os.stat(entry.name, dir_fd=cur_fd, follow_symlinks=False)
            if stat.S_ISLNK(st.st_mode):
                raise _new_staging_escape(rel, entry.name, errno.ELOOP)
            if stat.S_ISDIR(st.st_mode):
                raise _BootstrapRejectedError(
                    f"引导态目录中出现未预期子目录 {rel!r}，拒绝清理。"
                )
            if not stat.S_ISREG(st.st_mode):
                raise _BootstrapRejectedError(
                    f"引导态路径 {rel!r} 不是普通文件（st_mode={oct(st.st_mode)}），拒绝清理。"
                )

            try:
                qmt_normalize.parse_qmt_filename(entry.name)
            except qmt_normalize.QmtSchemaError:
                pass
            else:
                raise _BootstrapRejectedError(
                    f"引导态目录中出现完整 QMT K线 CSV {rel!r}，拒绝清理。"
                )

            if prefix is None:
                if entry.name in _SYSTEM_ADMISSION_FILES:
                    continue
                if _is_bootstrap_root_sweepable(entry.name):
                    sweep_targets.append((None, entry.name))
                else:
                    raise _BootstrapRejectedError(
                        f"引导态根目录出现未知文件 {rel!r}，拒绝清理。"
                    )
            else:
                if entry.name.endswith(qmt_fetch.PART):
                    sweep_targets.append((prefix, entry.name))
                else:
                    raise _BootstrapRejectedError(
                        f"引导态周期目录出现未知文件 {rel!r}，拒绝清理。"
                    )


def _sweep_bootstrap_targets(
    stg_fd: int, sweep_targets: Sequence[tuple[str | None, str]]
) -> None:
    """Remove only whitelisted regular files after verifying ``lstat`` S_ISREG."""
    grouped: dict[str | None, list[str]] = {}
    for subdir, name in sweep_targets:
        grouped.setdefault(subdir, []).append(name)

    for subdir, names in grouped.items():
        if subdir is None:
            pfd = stg_fd
            close_pfd = False
        else:
            try:
                pfd = qmt_fsroot.open_under(
                    stg_fd,
                    subdir,
                    flags=os.O_RDONLY | os.O_DIRECTORY,
                    create_dirs=False,
                )
            except FileNotFoundError:
                continue
            except PathEscapeError as exc:
                _tag_manifest_escape(exc, rel=subdir)
                raise
            close_pfd = True

        pending: BaseException | None = None
        try:
            for name in names:
                rel = name if subdir is None else f"{subdir}/{name}"
                try:
                    st = os.stat(name, dir_fd=pfd, follow_symlinks=False)
                except FileNotFoundError:
                    continue
                if stat.S_ISLNK(st.st_mode):
                    raise _new_staging_escape(rel, name, errno.ELOOP)
                if not stat.S_ISREG(st.st_mode):
                    raise _BootstrapRejectedError(
                        f"引导态清理目标 {rel!r} 不是普通文件，拒绝清理。"
                    )
                try:
                    os.unlink(name, dir_fd=pfd)
                except FileNotFoundError:
                    pass
        except BaseException as exc:
            pending = exc
            raise
        finally:
            if close_pfd:
                qmt_fetch._close_or_note(pfd, pending)


def _assert_boundary_or_report(
    norm_stg_abs: str,
    stg_fd: int,
    lock_fd: int,
    norm_src_abs: str | None = None,
    src_fd: int | None = None,
    *,
    expected_src_mount_id: int | None | object = None,
    fd_mount_id_reader: Callable[[int], int | None] | None = None,
    manifest: dict | None = None,
    batch_added: Sequence[str] = (),
    batch_skipped: Sequence[str] = (),
    batch_failed: Sequence[dict] = (),
    inflight_recovered: dict | None = None,
) -> RunReport | None:
    """Re-verify boundary locks/fds and return a ``boundary_lost`` RunReport on failure."""
    try:
        _assert_boundary(
            norm_stg_abs,
            stg_fd,
            lock_fd,
            norm_src_abs=norm_src_abs,
            src_fd=src_fd,
            expected_src_mount_id=expected_src_mount_id,
            fd_mount_id_reader=fd_mount_id_reader,
        )
        return None
    except (LockDisciplineError, BoundaryError, OSError) as exc:
        return _build_run_report(
            status="boundary_lost",
            failure_code=_outer_boundary_failure_code(exc),
            manifest=manifest,
            batch_added=batch_added,
            batch_skipped=batch_skipped,
            batch_failed=batch_failed,
            inflight_recovered=inflight_recovered,
            diagnostics=_collect_exception_diagnostics(exc),
        )


def _cleanup_bootstrap_export_log_part(stg_fd: int) -> RunReport | None:
    """Safely unlink ``export_log.csv.part`` on bootstrap expected-sha mismatch."""
    try:
        st = os.stat("export_log.csv.part", dir_fd=stg_fd, follow_symlinks=False)
    except FileNotFoundError:
        return None
    except OSError as exc:
        return _build_run_report(
            status="os_error",
            manifest=None,
            diagnostics=_collect_exception_diagnostics(exc),
        )
    if stat.S_ISLNK(st.st_mode):
        pe = _new_staging_escape(
            "export_log.csv.part", "export_log.csv.part", errno.ELOOP
        )
        return _build_run_report(
            status="staging_path_escape",
            manifest=None,
            diagnostics=_collect_exception_diagnostics(pe),
        )
    if stat.S_ISREG(st.st_mode):
        try:
            os.unlink("export_log.csv.part", dir_fd=stg_fd)
        except FileNotFoundError:
            pass
        except OSError as exc:
            return _build_run_report(
                status="rollback_incomplete",
                manifest=None,
                diagnostics=_collect_exception_diagnostics(exc),
            )
    return None


def _bootstrap_staging(
    src_fd: int,
    stg_fd: int,
    *,
    ledger: RunLedger,
    norm_stg_abs: str,
    lock_fd: int,
    seed: str,
    source_mount: Mapping[str, object],
    quota: Mapping[str, int] | None = None,
    max_bytes: int | None = DEFAULT_MAX_BYTES,
    norm_src_abs: str | None = None,
    expected_src_mount_id: int | None | object = UNSET_MOUNT_ID,
    fd_mount_id_reader: Callable[[int], int | None] | None = None,
    snapshot_gmt_token: str | None = None,
    expected_export_log_sha256: str | None = None,
) -> tuple[dict, RunLedger, qmt_fetch.ByteBudget] | RunReport:
    """Execute D-S4b-1/D-S5-3 bootstrap: guard, whitelist sweep, atomic export_log, initial commit."""
    resolved_quota = qmt_pool.resolve_quota(quota)
    mount_copy = copy.deepcopy(dict(source_mount))
    if snapshot_gmt_token is not None:
        mount_copy["gmt_token"] = snapshot_gmt_token
    else:
        mount_copy.pop("gmt_token", None)

    # 1. Recursive layout & QMT CSV guard (zero deletions if rejected) + whitelist sweep
    sweep_targets: list[tuple[str | None, str]] = []
    try:
        _scan_bootstrap_dir(stg_fd, None, stg_fd=stg_fd, sweep_targets=sweep_targets)
        boundary_rep = _assert_boundary_or_report(
            norm_stg_abs,
            stg_fd,
            lock_fd,
            norm_src_abs,
            src_fd,
            expected_src_mount_id=expected_src_mount_id,
            fd_mount_id_reader=fd_mount_id_reader,
        )
        if boundary_rep is not None:
            return boundary_rep
        _sweep_bootstrap_targets(stg_fd, sweep_targets)
    except PathEscapeError as exc:
        _tag_manifest_escape(exc)
        return _build_run_report(
            status="staging_path_escape",
            manifest=None,
            diagnostics=_collect_exception_diagnostics(exc),
        )
    except _BootstrapRejectedError as exc:
        return _build_run_report(
            status="startup_rejected",
            manifest=None,
            diagnostics=_collect_exception_diagnostics(exc),
        )
    except OSError as exc:
        return _build_run_report(
            status="os_error",
            manifest=None,
            diagnostics=_collect_exception_diagnostics(exc),
        )

    # 2. Copy source export_log.csv to .part atomically with budget & mount confinement
    boundary_rep = _assert_boundary_or_report(
        norm_stg_abs,
        stg_fd,
        lock_fd,
        norm_src_abs,
        src_fd,
        expected_src_mount_id=expected_src_mount_id,
        fd_mount_id_reader=fd_mount_id_reader,
    )
    if boundary_rep is not None:
        return boundary_rep

    budget = qmt_fetch.ByteBudget(limit=max_bytes, used=0)
    try:
        if expected_src_mount_id is UNSET_MOUNT_ID and fd_mount_id_reader is None:
            log_res = qmt_fetch.copy_one(src_fd, stg_fd, "export_log.csv", budget)
        else:
            log_res = qmt_fetch.copy_one(
                src_fd,
                stg_fd,
                "export_log.csv",
                budget,
                expected_src_mount_id=expected_src_mount_id,
                _fd_mount_id_reader=fd_mount_id_reader,
            )
    except Exception as exc:
        diag = _collect_exception_diagnostics(exc)
        if any(kind == "staging_path_escape" for _, kind in diag.escapes):
            return _build_run_report(
                status="staging_path_escape", manifest=None, diagnostics=diag
            )
        if diag.has_boundary_error:
            return _build_run_report(
                status="boundary_lost",
                failure_code=_copy_stock_boundary_failure_code(diag),
                manifest=None,
                diagnostics=diag,
            )
        if diag.current_escape is not None:
            return _build_run_report(
                status=diag.current_escape["kind"],
                manifest=None,
                diagnostics=diag,
            )
        if isinstance(exc, qmt_fetch.MaxBytesExhausted):
            return _build_run_report(
                status="rollback_incomplete" if diag.rollback_errors else "max_bytes",
                manifest=None,
                diagnostics=diag,
            )
        if isinstance(exc, qmt_fetch.StockCopyFailed):
            fc = (
                "source_export_log_invalid"
                if exc.reason == "fetch_missing_file"
                else "staged_export_log_invalid"
            )
            return _build_run_report(
                status="startup_rejected",
                failure_code=fc,
                manifest=None,
                diagnostics=diag,
            )
        if isinstance(exc, qmt_fetch.SourceChangedMidRun):
            return _build_run_report(
                status="source_changed_mid_run", manifest=None, diagnostics=diag
            )
        if isinstance(exc, qmt_fetch.RollbackIncomplete):
            return _build_run_report(
                status="rollback_incomplete", manifest=None, diagnostics=diag
            )
        if isinstance(exc, OSError):
            return _build_run_report(
                status="os_error", manifest=None, diagnostics=diag
            )
        raise

    # 3. Check expected_export_log_sha256 BEFORE os.replace, then replace + fsync_dir
    boundary_rep = _assert_boundary_or_report(
        norm_stg_abs,
        stg_fd,
        lock_fd,
        norm_src_abs,
        src_fd,
        expected_src_mount_id=expected_src_mount_id,
        fd_mount_id_reader=fd_mount_id_reader,
    )
    if boundary_rep is not None:
        return boundary_rep

    if (
        expected_export_log_sha256 is not None
        and log_res.sha256 != expected_export_log_sha256
    ):
        cleanup_rep = _cleanup_bootstrap_export_log_part(stg_fd)
        budget.refund(log_res.n_bytes)
        if cleanup_rep is not None:
            return cleanup_rep
        mid_exc = qmt_fetch.SourceChangedMidRun(
            f"源 export_log.csv 在引导拷贝期间发生变化"
            f"（expected={expected_export_log_sha256}, actual={log_res.sha256}）。"
        )
        return _build_run_report(
            status="source_changed_mid_run",
            failure_code="export_log_changed_mid_run",
            manifest=None,
            diagnostics=_collect_exception_diagnostics(mid_exc),
        )

    try:
        os.replace(
            "export_log.csv.part",
            "export_log.csv",
            src_dir_fd=stg_fd,
            dst_dir_fd=stg_fd,
        )
        qmt_fsroot.fsync_dir(stg_fd)
    except OSError as exc:
        return _build_run_report(
            status="os_error",
            manifest=None,
            diagnostics=_collect_exception_diagnostics(exc),
        )

    # 5. Same-bytes proof + parse/prefilter/freeze_universe
    try:
        raw = _stream_verify_regular(
            stg_fd,
            "export_log.csv",
            escape_kind="staging_path_escape",
            expected_bytes=log_res.n_bytes,
            expected_sha256=log_res.sha256,
            check_st_size=False,
            return_bytes=True,
        )
        assert raw is not None
    except PathEscapeError as exc:
        return _build_run_report(
            status="staging_path_escape",
            manifest=None,
            diagnostics=_collect_exception_diagnostics(exc),
        )
    except (FileNotFoundError, NotARegularFileError, _FileVerifyMismatch) as exc:
        return _build_run_report(
            status="startup_rejected",
            failure_code="staged_export_log_invalid",
            manifest=None,
            diagnostics=_collect_exception_diagnostics(exc),
        )
    except OSError as exc:
        return _build_run_report(
            status="os_error",
            manifest=None,
            diagnostics=_collect_exception_diagnostics(exc),
        )

    try:
        entries = qmt_ingest.parse_export_log(io.BytesIO(raw))
        codes, prefilter_stats = qmt_pool.prefilter(entries)
    except (qmt_normalize.QmtSchemaError, UnicodeDecodeError) as exc:
        return _build_run_report(
            status="startup_rejected",
            failure_code="export_log_schema_error",
            manifest=None,
            diagnostics=_collect_exception_diagnostics(exc),
        )

    try:
        universe = qmt_pool.freeze_universe(codes, seed=seed)
    except (qmt_normalize.QmtSchemaError, ValueError) as exc:
        return _build_run_report(
            status="startup_rejected",
            failure_code="bootstrap_universe_invalid",
            manifest=None,
            diagnostics=_collect_exception_diagnostics(exc),
        )

    # 6. Build and commit initial manifest prior to any stock copy
    source_snapshot: dict[str, Any] = {
        "export_log_sha256": log_res.sha256,
        "universe": universe,
    }
    if snapshot_gmt_token is not None:
        source_snapshot["gmt_token"] = snapshot_gmt_token

    init_manifest = {
        "manifest_version": qmt_manifest.MANIFEST_VERSION,
        "seed": seed,
        "source_snapshot": source_snapshot,
        "source_mount": mount_copy,
        "pool_order": {mk: [] for mk in qmt_manifest.MARKETS},
        "cursor": {mk: 0 for mk in qmt_manifest.MARKETS},
        "files": [],
        "staged_export_log": {
            "relative_path": "export_log.csv",
            "bytes": log_res.n_bytes,
            "sha256": log_res.sha256,
        },
        "source_verification": "partial",
        "source_verification_evidence": {"level": "partial", "passes": []},
        "committed_bytes": log_res.n_bytes,
        "prefilter_stats": prefilter_stats.as_manifest_field(),
        "quota": resolved_quota,
        "failures": [],
        "batches": [],
        "inflight_rollbacks": {},
    }

    committed = _commit_stock_checked(
        stg_fd,
        init_manifest,
        ledger=ledger,
        last_committed_manifest=None,
        norm_stg_abs=norm_stg_abs,
        lock_fd=lock_fd,
        norm_src_abs=norm_src_abs,
        src_fd=src_fd,
        expected_src_mount_id=expected_src_mount_id,
        fd_mount_id_reader=fd_mount_id_reader,
    )
    if isinstance(committed, RunReport):
        return committed
    return committed, ledger, budget


def _validate_inflight_recovery_state(manifest: dict) -> None:
    """Validate ``manifest['inflight_recovery_state']`` schema, baseline & reachability."""
    state = manifest.get("inflight_recovery_state")
    if state is None:
        return

    if not isinstance(state, dict) or set(state.keys()) != _INFLIGHT_RECOVERY_STATE_KEYS:
        raise ManifestInvalidError(
            "inflight_recovery_state 必须是包含精确 7 个键的对象，"
            f"实际键为 {sorted(state) if isinstance(state, dict) else type(state).__name__}。"
        )

    md = state["marker_digest"]
    if not isinstance(md, str) or _SHA256_RE.match(md) is None:
        raise ManifestInvalidError(
            f"inflight_recovery_state.marker_digest 必须是 64 位小写 hex，收到 {md!r}。"
        )

    phase = state["phase"]
    if not isinstance(phase, str) or phase not in ("refunded", "completed"):
        raise ManifestInvalidError(
            f"inflight_recovery_state.phase 必须是 'refunded' 或 'completed'，收到 {phase!r}。"
        )

    tier = state["tier"]
    if not _is_nonbool_int(tier) or tier not in (1, 3):
        raise ManifestInvalidError(
            f"inflight_recovery_state.tier 必须是 1 或 3，收到 {tier!r}。"
        )

    market = state["market"]
    if not isinstance(market, str) or market not in qmt_manifest.MARKETS:
        raise ManifestInvalidError(
            f"inflight_recovery_state.market 非法：{market!r}。"
        )

    qmt_manifest._validate_committed_bytes(manifest, where="inflight_recovery_state")

    universe = manifest.get("source_snapshot", {}).get("universe")
    if not isinstance(universe, dict) or not isinstance(universe.get(market), list):
        raise ManifestInvalidError(
            f"source_snapshot.universe[{market!r}] 缺失或不是列表。"
        )
    layer = universe[market]

    idx = state["universe_idx"]
    if not _is_nonbool_int(idx) or not (0 <= idx < len(layer)):
        raise ManifestInvalidError(
            f"inflight_recovery_state.universe_idx={idx!r} 越界（长度 {len(layer)}）。"
        )

    code = state["code"]
    if not isinstance(code, str) or code != layer[idx]:
        raise ManifestInvalidError(
            f"inflight_recovery_state.code={code!r} 与 universe[{market}][{idx}]={layer[idx]!r} 不符。"
        )

    pre_cur = state["pre_refund_cursor"]
    if not _is_nonbool_int(pre_cur) or not (0 <= pre_cur <= len(layer)):
        raise ManifestInvalidError(
            f"inflight_recovery_state.pre_refund_cursor={pre_cur!r} 越界（0..{len(layer)}）。"
        )

    for rec in manifest.get("files", []):
        if isinstance(rec, dict) and rec.get("stock_code") == code:
            raise ManifestInvalidError(
                f"inflight_recovery_state 指向的 {code!r} 仍存在于 files 中，状态自相矛盾。"
            )
    pool_order = manifest.get("pool_order", {})
    for mk in qmt_manifest.MARKETS:
        for item in pool_order.get(mk, []):
            if isinstance(item, dict) and item.get("code") == code:
                raise ManifestInvalidError(
                    f"inflight_recovery_state 指向的 {code!r} 仍存在于 pool_order[{mk}] 中，状态自相矛盾。"
                )

    rb_key = f"{market}:{idx}"
    rb_map = manifest.get("inflight_rollbacks")
    if not isinstance(rb_map, dict):
        raise ManifestInvalidError(
            "非空 inflight_recovery_state 要求 inflight_rollbacks 必须是对象。"
        )
    rb_count = rb_map.get(rb_key)
    if not _is_nonbool_int(rb_count) or rb_count < 1:
        raise ManifestInvalidError(
            f"inflight_rollbacks[{rb_key!r}]={rb_count!r} 不合法（须为 >= 1 的整数）。"
        )

    cur_cursor = manifest.get("cursor", {}).get(market)
    if not _is_nonbool_int(cur_cursor):
        raise ManifestInvalidError(f"cursor[{market!r}] 非法：{cur_cursor!r}。")

    if phase == "refunded":
        if tier != 3:
            raise ManifestInvalidError(
                f"phase='refunded' 仅允许 tier=3，收到 tier={tier!r}。"
            )
        if rb_count < 3:
            raise ManifestInvalidError(
                f"phase='refunded' 要求 inflight_rollbacks[{rb_key!r}] >= 3，实际为 {rb_count}。"
            )
        want_cursor = min(pre_cur, idx)
        if cur_cursor != want_cursor:
            raise ManifestInvalidError(
                f"phase='refunded' 下 cursor[{market}]={cur_cursor} 与预期 min({pre_cur}, {idx})={want_cursor} 不符。"
            )
        return

    # phase == "completed"
    if rb_count >= 3:
        failures = manifest.get("failures")
        if not isinstance(failures, list):
            raise ManifestInvalidError(
                "phase='completed' 且 rollbacks >= 3 时 failures 必须是列表。"
            )
        has_entry = any(
            isinstance(f, dict)
            and f.get("stock_code") == code
            and f.get("reason") == "fetch_interrupted_rollback"
            and _is_nonbool_int(f.get("attempts"))
            and f["attempts"] >= 1
            for f in failures
        )
        if not has_entry:
            raise ManifestInvalidError(
                f"phase='completed' 且 rollbacks >= 3 时 failures 缺少 {code!r} "
                "的 reason='fetch_interrupted_rollback' 记录。"
            )
        want_cursor = max(pre_cur, idx + 1)
        if cur_cursor != want_cursor:
            raise ManifestInvalidError(
                f"phase='completed' 且 rollbacks >= 3 下 cursor[{market}]={cur_cursor} "
                f"与预期 max({pre_cur}, {idx + 1})={want_cursor} 不符。"
            )
    else:
        want_cursor = pre_cur if tier == 1 else min(pre_cur, idx)
        if cur_cursor != want_cursor:
            raise ManifestInvalidError(
                f"phase='completed'（tier={tier}, rb={rb_count}）下 "
                f"cursor[{market}]={cur_cursor} 与预期 {want_cursor} 不符。"
            )


def validate_resume_manifest_read_only(manifest: Mapping[str, object]) -> None:
    """Read-only resume validation of schema, universe uniqueness, extensions, and recovery state."""
    manifest_obj = (
        manifest
        if isinstance(manifest, dict)
        else (dict(manifest) if isinstance(manifest, Mapping) else manifest)
    )
    qmt_manifest.validate_manifest(manifest_obj)
    assert isinstance(manifest_obj, dict)

    universe = manifest_obj["source_snapshot"]["universe"]
    seen_codes: set[str] = set()
    for mk in qmt_manifest.MARKETS:
        for code in universe[mk]:
            if code in seen_codes:
                raise ManifestInvalidError(
                    f"source_snapshot.universe 存在重复股票代码 {code!r}（同层或跨层重复），拒绝启动。"
                )
            seen_codes.add(code)

    if "failures" in manifest_obj:
        failures = manifest_obj["failures"]
        if not isinstance(failures, list):
            raise ManifestInvalidError(
                f"failures 必须是列表，收到 {type(failures).__name__}。"
            )
        validated = qmt_pool._validated_failures(universe, failures)
        seen_failure_codes: set[str] = set()
        for slot, _attempts in validated:
            if slot.code in seen_failure_codes:
                raise ManifestInvalidError(
                    f"failures 中存在重复股票代码 {slot.code!r}，拒绝启动。"
                )
            seen_failure_codes.add(slot.code)

    if "inflight_rollbacks" in manifest_obj:
        rb = manifest_obj["inflight_rollbacks"]
        if not isinstance(rb, dict):
            raise ManifestInvalidError(
                f"inflight_rollbacks 必须是对象，收到 {type(rb).__name__}。"
            )
        for k, v in rb.items():
            if not isinstance(k, str):
                raise ManifestInvalidError(
                    f"inflight_rollbacks 键必须是字符串，收到 {k!r}。"
                )
            if not _is_nonbool_int(v) or v < 0:
                raise ManifestInvalidError(
                    f"inflight_rollbacks[{k!r}] 必须是非负整数，收到 {v!r}。"
                )

    if "batches" in manifest_obj and not isinstance(manifest_obj["batches"], list):
        raise ManifestInvalidError(
            f"batches 必须是列表，收到 {type(manifest_obj['batches']).__name__}。"
        )

    _validate_inflight_recovery_state(manifest_obj)


_validate_resume_manifest = validate_resume_manifest_read_only


def _verify_source_export_log(
    src_fd: int,
    manifest: dict,
    *,
    stg_fd: int | None = None,
    ledger: RunLedger | None = None,
    last_committed_manifest: dict | None = None,
    norm_stg_abs: str | None = None,
    lock_fd: int | None = None,
    norm_src_abs: str | None = None,
    expected_src_mount_id: int | None | object = UNSET_MOUNT_ID,
    fd_mount_id_reader: Callable[[int], int | None] | None = None,
    recheck_verdict: Literal["passed", "failed"] | None = None,
) -> RunReport | None:
    """Verify source ``export_log.csv`` matches ``source_snapshot.export_log_sha256`` (R2-F2, D-S5-3)."""
    report_manifest = (
        last_committed_manifest if last_committed_manifest is not None else manifest
    )
    expected_sha = manifest["source_snapshot"]["export_log_sha256"]
    try:
        _verify_confined_source_file(
            src_fd,
            "export_log.csv",
            expected_mount_id=expected_src_mount_id,
            fd_mount_id_reader=fd_mount_id_reader,
            expected_bytes=None,
            expected_sha256=expected_sha,
        )
        return None
    except MountProbeUnavailableError as exc:
        return _build_run_report(
            status="boundary_lost",
            failure_code="mount_table_unavailable",
            manifest=report_manifest,
            diagnostics=_collect_exception_diagnostics(exc),
        )
    except SourceMountCrossedError as exc:
        return _build_run_report(
            status="boundary_lost",
            failure_code="source_mount_crossed",
            manifest=report_manifest,
            diagnostics=_collect_exception_diagnostics(exc),
        )
    except PathEscapeError as exc:
        return _report_for_escape(
            exc,
            escape_kind="source_path_escape",
            fallback_rel="export_log.csv",
            stg_fd=stg_fd,
            ledger=ledger,
            last_committed_manifest=last_committed_manifest,
            manifest=manifest,
            norm_stg_abs=norm_stg_abs,
            lock_fd=lock_fd,
            norm_src_abs=norm_src_abs,
            src_fd=src_fd,
            expected_src_mount_id=expected_src_mount_id,
            fd_mount_id_reader=fd_mount_id_reader,
            recheck_verdict=recheck_verdict,
        )
    except (FileNotFoundError, NotARegularFileError, IsADirectoryError, _FileVerifyMismatch) as exc:
        return _build_run_report(
            status="startup_rejected",
            failure_code="source_export_log_invalid",
            manifest=report_manifest,
            diagnostics=_collect_exception_diagnostics(exc),
        )
    except OSError as exc:
        return _build_run_report(
            status="os_error",
            manifest=report_manifest,
            diagnostics=_collect_exception_diagnostics(exc),
        )


def _verify_staged_export_log_no_recheck(
    stg_fd: int,
    manifest: dict,
    *,
    ledger: RunLedger | None = None,
    last_committed_manifest: dict | None = None,
    norm_stg_abs: str | None = None,
    lock_fd: int | None = None,
    norm_src_abs: str | None = None,
    src_fd: int | None = None,
    expected_src_mount_id: int | None | object = None,
    fd_mount_id_reader: Callable[[int], int | None] | None = None,
    recheck_verdict: Literal["passed", "failed"] | None = None,
) -> RunReport | None:
    """Verify staged ``export_log.csv`` when ``not ledger.owes_staging_recheck`` (true no-op)."""
    report_manifest = (
        last_committed_manifest if last_committed_manifest is not None else manifest
    )
    sel = manifest["staged_export_log"]
    if sel.get("relative_path") != "export_log.csv":
        err = ManifestInvalidError(
            f"staged_export_log.relative_path 必须为 'export_log.csv'，实际为 {sel.get('relative_path')!r}。"
        )
        return _build_run_report(
            status="startup_rejected",
            failure_code="staged_export_log_invalid",
            manifest=report_manifest,
            diagnostics=_collect_exception_diagnostics(err),
        )

    try:
        _stream_verify_regular(
            stg_fd,
            "export_log.csv",
            escape_kind="staging_path_escape",
            expected_bytes=sel["bytes"],
            expected_sha256=sel["sha256"],
            check_st_size=True,
            return_bytes=False,
        )
        return None
    except PathEscapeError as exc:
        return _report_for_escape(
            exc,
            escape_kind="staging_path_escape",
            fallback_rel="export_log.csv",
            stg_fd=stg_fd,
            ledger=ledger,
            last_committed_manifest=last_committed_manifest,
            manifest=manifest,
            norm_stg_abs=norm_stg_abs,
            lock_fd=lock_fd,
            norm_src_abs=norm_src_abs,
            src_fd=src_fd,
            expected_src_mount_id=expected_src_mount_id,
            fd_mount_id_reader=fd_mount_id_reader,
            recheck_verdict=recheck_verdict,
        )
    except (FileNotFoundError, NotARegularFileError, IsADirectoryError, _FileVerifyMismatch) as exc:
        return _build_run_report(
            status="startup_rejected",
            failure_code="staged_export_log_invalid",
            manifest=report_manifest,
            diagnostics=_collect_exception_diagnostics(exc),
        )
    except OSError as exc:
        return _build_run_report(
            status="os_error",
            manifest=report_manifest,
            diagnostics=_collect_exception_diagnostics(exc),
        )


def _run_staging_recheck(
    stg_fd: int,
    manifest: dict,
    *,
    ledger: RunLedger,
    last_committed_manifest: dict | None = None,
    norm_stg_abs: str | None = None,
    lock_fd: int | None = None,
    norm_src_abs: str | None = None,
    src_fd: int | None = None,
    expected_src_mount_id: int | None | object = None,
    fd_mount_id_reader: Callable[[int], int | None] | None = None,
) -> tuple[bool, RunReport | None]:
    """Run P2-F3 full staging recheck: canonical ``export_log.csv`` first, then ``files``."""
    report_manifest = (
        last_committed_manifest if last_committed_manifest is not None else manifest
    )
    sel = manifest["staged_export_log"]

    def _fail_recheck(exc: BaseException) -> tuple[bool, RunReport]:
        qmt_manifest.attest_staging_recheck(ledger, passed=False)
        if norm_stg_abs is not None and lock_fd is not None:
            rep = _finalize_run(
                stg_fd,
                report_manifest,
                outcome=qmt_manifest.clean_finish(
                    revisited_fatal_path=False, staging_recheck="failed"
                ),
                ledger=ledger,
                norm_stg_abs=norm_stg_abs,
                lock_fd=lock_fd,
                norm_src_abs=norm_src_abs,
                src_fd=src_fd,
                expected_src_mount_id=expected_src_mount_id,
                fd_mount_id_reader=fd_mount_id_reader,
                recheck_verdict="failed",
                primary_exc=exc,
            )
            return False, rep
        return False, _build_run_report(
            status="staging_recheck_failed",
            manifest=report_manifest,
            diagnostics=_collect_exception_diagnostics(exc),
        )

    if sel.get("relative_path") != "export_log.csv":
        return _fail_recheck(
            _FileVerifyMismatch(
                f"staged_export_log.relative_path={sel.get('relative_path')!r} 非规范路径 'export_log.csv'。"
            )
        )

    checks: list[tuple[str, int, str]] = [
        ("export_log.csv", sel["bytes"], sel["sha256"]),
        *(
            (rec["relative_path"], rec["bytes"], rec["sha256"])
            for rec in manifest["files"]
        ),
    ]

    for relpath, exp_bytes, exp_sha in checks:
        try:
            _stream_verify_regular(
                stg_fd,
                relpath,
                escape_kind="staging_path_escape",
                expected_bytes=exp_bytes,
                expected_sha256=exp_sha,
                check_st_size=True,
                return_bytes=False,
            )
        except PathEscapeError as exc:
            return False, _report_for_escape(
                exc,
                escape_kind="staging_path_escape",
                fallback_rel=relpath,
                stg_fd=stg_fd,
                ledger=ledger,
                last_committed_manifest=report_manifest,
                manifest=manifest,
                norm_stg_abs=norm_stg_abs,
                lock_fd=lock_fd,
                norm_src_abs=norm_src_abs,
                src_fd=src_fd,
                expected_src_mount_id=expected_src_mount_id,
                fd_mount_id_reader=fd_mount_id_reader,
                recheck_verdict=None,
            )
        except (FileNotFoundError, NotARegularFileError, IsADirectoryError, _FileVerifyMismatch) as exc:
            return _fail_recheck(exc)
        except OSError as exc:
            return False, _build_run_report(
                status="os_error",
                manifest=report_manifest,
                diagnostics=_collect_exception_diagnostics(exc),
            )

    qmt_manifest.attest_staging_recheck(ledger, passed=True)
    return True, None


def _bind_resume_mount_and_proof(
    src_fd: int,
    args: _ValidatedRunArgs,
    manifest: dict,
    last_committed_manifest: dict,
    *,
    pinned_src_mount_id: int | None,
    fd_mount_id_reader: Callable[[int], int | None] | None,
    allow_test_proof: bool,
) -> tuple[int | None, RunReport | None]:
    """Bind caller ``source_mount`` & ``mount_proof`` to frozen manifest prior to cleanup/recovery."""
    frozen_sm = manifest["source_mount"]
    frozen_ss = manifest["source_snapshot"]
    frozen_canonical = qmt_manifest.validate_and_canonicalize_smb_device(
        frozen_sm["device"]
    )
    frozen_rel = frozen_sm["source_root_relative"]
    frozen_fstype = frozen_sm["fstype"]
    has_frozen_tok = "gmt_token" in frozen_ss
    frozen_tok = frozen_ss.get("gmt_token")

    if (
        args.source_mount["fstype"] != frozen_fstype
        or args.canonical_device != frozen_canonical
        or args.source_mount["source_root_relative"] != frozen_rel
    ):
        err = ValueError(
            "当前挂载身份与已冻结 manifest.source_mount 不匹配"
            f"（expected=({frozen_fstype!r}, {frozen_canonical!r}, {frozen_rel!r}), "
            f"got=({args.source_mount['fstype']!r}, {args.canonical_device!r}, "
            f"{args.source_mount['source_root_relative']!r})）"
        )
        return None, _build_run_report(
            status="startup_rejected",
            failure_code="mount_identity_mismatch",
            manifest=last_committed_manifest,
            diagnostics=_collect_exception_diagnostics(err),
        )

    has_caller_tok = "gmt_token" in args.source_mount
    caller_tok = args.source_mount.get("gmt_token")
    if (
        has_caller_tok != has_frozen_tok
        or (has_frozen_tok and caller_tok != frozen_tok)
        or (
            args.snapshot_gmt_token is not None
            and (not has_frozen_tok or frozen_tok != args.snapshot_gmt_token)
        )
    ):
        err = ValueError(
            "caller source_mount.gmt_token / snapshot_gmt_token 与已冻结快照 token 不一致"
        )
        return None, _build_run_report(
            status="startup_rejected",
            failure_code="snapshot_token_mismatch",
            manifest=last_committed_manifest,
            diagnostics=_collect_exception_diagnostics(err),
        )

    if has_frozen_tok and args.mount_proof is None:
        err = ValueError(
            "复用已冻结 snapshot 账本必须持有经过 verify_mount_proof 核验的 mount_proof"
        )
        return None, _build_run_report(
            status="startup_rejected",
            failure_code="snapshot_token_mismatch",
            manifest=last_committed_manifest,
            diagnostics=_collect_exception_diagnostics(err),
        )

    if args.mount_proof is not None:
        try:
            pinned = qmt_source_boundary.verify_mount_proof(
                args.mount_proof,
                src_fd,
                expected_canonical_device=frozen_canonical,
                expected_source_root_relative=frozen_rel,
                expected_gmt_token=frozen_tok,
                require_snapshot=(args.snapshot_gmt_token is not None),
                fd_mount_id_reader=fd_mount_id_reader,
                allow_test_proof=allow_test_proof,
            )
            return pinned, None
        except MountProbeUnavailableError as exc:
            return None, _build_run_report(
                status="boundary_lost",
                failure_code="mount_table_unavailable",
                manifest=last_committed_manifest,
                diagnostics=_collect_exception_diagnostics(exc),
            )
        except qmt_source_boundary.SnapshotTokenMismatchError as exc:
            return None, _build_run_report(
                status="startup_rejected",
                failure_code="snapshot_token_mismatch",
                manifest=last_committed_manifest,
                diagnostics=_collect_exception_diagnostics(exc),
            )
        except (qmt_source_boundary.MountIdentityMismatchError, ValueError) as exc:
            return None, _build_run_report(
                status="startup_rejected",
                failure_code="mount_identity_mismatch",
                manifest=last_committed_manifest,
                diagnostics=_collect_exception_diagnostics(exc),
            )

    return pinned_src_mount_id, None


def _run_startup(
    src_fd: int,
    stg_fd: int,
    *,
    lock_fd: int,
    stg_abs_path: str,
    seed: str,
    source_mount: Mapping[str, object],
    quota: Mapping[str, int] | None = None,
    max_bytes: int | None = DEFAULT_MAX_BYTES,
    skip_existing_verify: bool = False,
    src_abs_path: str | None = None,
    snapshot_gmt_token: str | None = None,
    confirm_no_export_window: bool = False,
    mount_proof: SourceMountProof | None = None,
    expected_mode: Literal["baseline", "comparison"] | None = None,
    expected_manifest_digest: str | None = None,
    expected_export_log_sha256: str | None = None,
    _validated_args: _ValidatedRunArgs | None = None,
    _pinned_src_mount_id: int | None | object = _UNSET,
    _fd_mount_id_reader: Callable[[int], int | None] | None = None,
    _allow_test_proof: bool = False,
) -> _StartupState | RunReport:
    """Execute D-S4b-1 / D-S5-3 startup from arg/proof checks through P2-F3 recheck."""
    args = (
        _validated_args
        if _validated_args is not None
        else _validate_scalar_run_args(
            src_fd,
            stg_fd,
            lock_fd=lock_fd,
            stg_abs_path=stg_abs_path,
            seed=seed,
            source_mount=source_mount,
            quota=quota,
            max_bytes=max_bytes,
            skip_existing_verify=skip_existing_verify,
            src_abs_path=src_abs_path,
            snapshot_gmt_token=snapshot_gmt_token,
            confirm_no_export_window=confirm_no_export_window,
            mount_proof=mount_proof,
            expected_mode=expected_mode,
            expected_manifest_digest=expected_manifest_digest,
            expected_export_log_sha256=expected_export_log_sha256,
        )
    )

    if _pinned_src_mount_id is _UNSET:
        expected_src_mount_id, proof_report = _verify_startup_mount_proof(
            src_fd,
            args,
            fd_mount_id_reader=_fd_mount_id_reader,
            allow_test_proof=_allow_test_proof,
        )
        if proof_report is not None:
            return proof_report
    else:
        expected_src_mount_id = _pinned_src_mount_id  # type: ignore[assignment]

    _owner, boundary_report = _check_startup_boundary(
        args.norm_stg_abs,
        stg_fd,
        lock_fd,
        args.seed,
        norm_src_abs=args.norm_src_abs,
        src_fd=src_fd,
        expected_src_mount_id=expected_src_mount_id,
        fd_mount_id_reader=_fd_mount_id_reader,
    )
    if boundary_report is not None:
        return boundary_report

    # First state/ledger call: qmt_manifest.begin_run
    try:
        ledger = qmt_manifest.begin_run(
            stg_fd, skip_existing_verify=args.skip_existing_verify
        )
    except PathEscapeError as exc:
        _tag_manifest_escape(exc, rel=MANIFEST_NAME)
        return _build_run_report(
            status="staging_path_escape",
            manifest=None,
            diagnostics=_collect_exception_diagnostics(exc),
        )
    except qmt_manifest.SkipVerifyWithEscapeError as exc:
        return _build_run_report(
            status="startup_rejected",
            failure_code="skip_verify_with_escape",
            manifest=None,
            diagnostics=_collect_exception_diagnostics(exc),
        )
    except ManifestVersionError as exc:
        return _build_run_report(
            status="startup_rejected",
            failure_code="manifest_version_mismatch",
            manifest=None,
            diagnostics=_collect_exception_diagnostics(exc),
        )
    except ManifestInvalidError as exc:
        return _build_run_report(
            status="startup_rejected",
            failure_code="manifest_invalid",
            manifest=None,
            diagnostics=_collect_exception_diagnostics(exc),
        )
    except OSError as exc:
        return _build_run_report(
            status="startup_rejected",
            manifest=None,
            diagnostics=_collect_exception_diagnostics(exc),
        )

    if args.expected_mode is not None:
        if (args.expected_mode == "baseline" and ledger.existed) or (
            args.expected_mode == "comparison" and not ledger.existed
        ):
            err = ManifestInvalidError(
                f"磁盘账本存在状态（existed={ledger.existed}）与预期模式 "
                f"{args.expected_mode!r} 不符——拒绝启动。"
            )
            return _build_run_report(
                status="startup_rejected",
                failure_code="manifest_state_changed",
                manifest=None,
                diagnostics=_collect_exception_diagnostics(err),
            )
    if args.expected_manifest_digest is not None and (
        not ledger.existed or ledger.digest != args.expected_manifest_digest
    ):
        err = ManifestInvalidError(
            f"{MANIFEST_NAME} 在启动预判后发生变更"
            f"（expected={args.expected_manifest_digest}, actual={ledger.digest}）——拒绝启动。"
        )
        return _build_run_report(
            status="startup_rejected",
            failure_code="manifest_state_changed",
            manifest=None,
            diagnostics=_collect_exception_diagnostics(err),
        )

    if not ledger.existed:
        # Tier B bootstrap token symmetry check before any sweep/write
        has_sm_tok = "gmt_token" in args.source_mount
        if has_sm_tok != (args.snapshot_gmt_token is not None) or (
            args.snapshot_gmt_token is not None
            and args.source_mount.get("gmt_token") != args.snapshot_gmt_token
        ):
            err_tok = ValueError(
                "引导态 source_mount.gmt_token 与 snapshot_gmt_token 不一致或存在性不对称"
            )
            return _build_run_report(
                status="startup_rejected",
                failure_code="snapshot_token_mismatch",
                manifest=None,
                diagnostics=_collect_exception_diagnostics(err_tok),
            )

        boot = _bootstrap_staging(
            src_fd,
            stg_fd,
            ledger=ledger,
            norm_stg_abs=args.norm_stg_abs,
            lock_fd=lock_fd,
            seed=args.seed,
            source_mount=args.source_mount,
            quota=args.quota,
            max_bytes=args.max_bytes,
            norm_src_abs=args.norm_src_abs,
            expected_src_mount_id=expected_src_mount_id,
            fd_mount_id_reader=_fd_mount_id_reader,
            snapshot_gmt_token=args.snapshot_gmt_token,
            expected_export_log_sha256=args.expected_export_log_sha256,
        )
        if isinstance(boot, RunReport):
            return boot
        manifest, ledger, budget = boot
        return _StartupState(
            args=args,
            manifest=manifest,
            last_committed_manifest=copy.deepcopy(manifest),
            ledger=ledger,
            budget=budget,
            recheck_verdict=None,
            resumed=False,
            expected_src_mount_id=expected_src_mount_id,
        )

    # Resume path (ledger.existed)
    try:
        seen = _read_manifest_with_digest(stg_fd)
    except PathEscapeError as exc:
        _tag_manifest_escape(exc, rel=MANIFEST_NAME)
        return _build_run_report(
            status="staging_path_escape",
            manifest=None,
            diagnostics=_collect_exception_diagnostics(exc),
        )
    except ManifestVersionError as exc:
        return _build_run_report(
            status="startup_rejected",
            failure_code="manifest_version_mismatch",
            manifest=None,
            diagnostics=_collect_exception_diagnostics(exc),
        )
    except ManifestInvalidError as exc:
        return _build_run_report(
            status="startup_rejected",
            failure_code="manifest_invalid",
            manifest=None,
            diagnostics=_collect_exception_diagnostics(exc),
        )
    except OSError as exc:
        return _build_run_report(
            status="os_error",
            manifest=None,
            diagnostics=_collect_exception_diagnostics(exc),
        )

    if seen is None:
        err = ManifestInvalidError(
            f"begin_run() 读到 {MANIFEST_NAME}，但随后重读却消失——拒绝启动。"
        )
        return _build_run_report(
            status="startup_rejected",
            failure_code="manifest_state_changed",
            manifest=None,
            diagnostics=_collect_exception_diagnostics(err),
        )

    manifest, snap_digest = seen
    if snap_digest != ledger.digest or (
        args.expected_manifest_digest is not None
        and snap_digest != args.expected_manifest_digest
    ):
        err = ManifestInvalidError(
            f"{MANIFEST_NAME} 在 begin_run() 之后摘要发生变化"
            f"（期望 {args.expected_manifest_digest or ledger.digest}，实际 {snap_digest}）——拒绝启动。"
        )
        return _build_run_report(
            status="startup_rejected",
            failure_code="manifest_state_changed",
            manifest=None,
            diagnostics=_collect_exception_diagnostics(err),
        )

    last_committed_manifest = copy.deepcopy(manifest)

    if manifest.get("seed") != args.seed:
        err = ManifestInvalidError(
            f"{MANIFEST_NAME} 的 seed 为 {manifest.get('seed')!r}，"
            f"与本次 seed {args.seed!r} 不符——拒绝启动。"
        )
        return _build_run_report(
            status="startup_rejected",
            failure_code="seed_mismatch",
            manifest=last_committed_manifest,
            diagnostics=_collect_exception_diagnostics(err),
        )

    try:
        validate_resume_manifest_read_only(manifest)
    except ManifestVersionError as exc:
        return _build_run_report(
            status="startup_rejected",
            failure_code="manifest_version_mismatch",
            manifest=last_committed_manifest,
            diagnostics=_collect_exception_diagnostics(exc),
        )
    except ManifestInvalidError as exc:
        return _build_run_report(
            status="startup_rejected",
            failure_code="manifest_invalid",
            manifest=last_committed_manifest,
            diagnostics=_collect_exception_diagnostics(exc),
        )

    expected_src_mount_id, bind_report = _bind_resume_mount_and_proof(
        src_fd,
        args,
        manifest,
        last_committed_manifest,
        pinned_src_mount_id=expected_src_mount_id,
        fd_mount_id_reader=_fd_mount_id_reader,
        allow_test_proof=_allow_test_proof,
    )
    if bind_report is not None:
        return bind_report

    init_committed = manifest["committed_bytes"]
    budget = qmt_fetch.ByteBudget(limit=args.max_bytes, used=init_committed)

    src_report = _verify_source_export_log(
        src_fd,
        manifest,
        stg_fd=stg_fd,
        ledger=ledger,
        last_committed_manifest=last_committed_manifest,
        norm_stg_abs=args.norm_stg_abs,
        lock_fd=lock_fd,
        norm_src_abs=args.norm_src_abs,
        expected_src_mount_id=expected_src_mount_id,
        fd_mount_id_reader=_fd_mount_id_reader,
        recheck_verdict=None,
    )
    if src_report is not None:
        return src_report

    recheck_verdict: Literal["passed", "failed"] | None = None
    if ledger.owes_staging_recheck:
        passed, recheck_report = _run_staging_recheck(
            stg_fd,
            manifest,
            ledger=ledger,
            last_committed_manifest=last_committed_manifest,
            norm_stg_abs=args.norm_stg_abs,
            lock_fd=lock_fd,
            norm_src_abs=args.norm_src_abs,
            src_fd=src_fd,
            expected_src_mount_id=expected_src_mount_id,
            fd_mount_id_reader=_fd_mount_id_reader,
        )
        if not passed:
            assert recheck_report is not None
            return recheck_report
        recheck_verdict = "passed"
    else:
        stg_report = _verify_staged_export_log_no_recheck(
            stg_fd,
            manifest,
            ledger=ledger,
            last_committed_manifest=last_committed_manifest,
            norm_stg_abs=args.norm_stg_abs,
            lock_fd=lock_fd,
            norm_src_abs=args.norm_src_abs,
            src_fd=src_fd,
            expected_src_mount_id=expected_src_mount_id,
            fd_mount_id_reader=_fd_mount_id_reader,
            recheck_verdict=None,
        )
        if stg_report is not None:
            return stg_report

    return _StartupState(
        args=args,
        manifest=manifest,
        last_committed_manifest=last_committed_manifest,
        ledger=ledger,
        budget=budget,
        recheck_verdict=recheck_verdict,
        resumed=True,
        expected_src_mount_id=expected_src_mount_id,
    )


# ── Task 4: Crash Recovery Engine (D-S4b-2) ──────────────────────


class _RecoveryAbortError(Exception):
    """Internal control-flow wrapper carrying a boundary/preflight RunReport."""

    def __init__(self, report: RunReport) -> None:
        super().__init__(report.error_message or report.status)
        self.report = report


def _merge_abort_notes(abort: _RecoveryAbortError) -> RunReport:
    extra = tuple(getattr(abort, "__notes__", ()) or ())
    if not extra:
        return abort.report
    return replace(
        abort.report,
        notes=_dedupe_notes((*abort.report.notes, *extra)),
    )


def _close_fds_or_note(fds: Sequence[int], pending: BaseException | None) -> None:
    """Close each fd in ``fds`` without masking ``pending`` (Review Focus #2)."""
    first_exc: Exception | None = None
    for fd in fds:
        try:
            qmt_fetch._close_or_note(fd, pending if pending is not None else first_exc)
        except Exception as exc:
            first_exc = exc
    if first_exc is not None:
        raise first_exc


@dataclass
class _RecoveryContext:
    """Mutable orchestration state and uniform failure/commit handlers for D-S4b-2."""

    stg_fd: int
    ledger: RunLedger
    norm_stg_abs: str
    lock_fd: int
    norm_src_abs: str | None
    src_fd: int | None
    recheck_verdict: Literal["passed", "failed"] | None
    cur_manifest: dict
    last_committed: dict
    state: _StartupState | None
    inflight_recovered: dict | None = None
    batch_failed: list[dict] = field(default_factory=list)
    expected_src_mount_id: int | None | object = UNSET_MOUNT_ID
    fd_mount_id_reader: Callable[[int], int | None] | None = None

    def boundary(self, expected_marker_digest: str | None) -> RunReport | None:
        return _assert_recovery_boundary(
            self.stg_fd,
            self.lock_fd,
            self.norm_stg_abs,
            expected_manifest_digest=self.ledger.digest,
            expected_marker_digest=expected_marker_digest,
            norm_src_abs=self.norm_src_abs,
            src_fd=self.src_fd,
            expected_src_mount_id=self.expected_src_mount_id,
            fd_mount_id_reader=self.fd_mount_id_reader,
            manifest=self.last_committed,
            ledger=self.ledger,
            batch_failed=self.batch_failed,
            inflight_recovered=self.inflight_recovered,
            recheck_verdict=self.recheck_verdict,
        )

    def escape_report(self, exc: PathEscapeError, fallback_rel: str) -> RunReport:
        return _report_for_escape(
            exc,
            escape_kind="staging_path_escape",
            fallback_rel=fallback_rel,
            stg_fd=self.stg_fd,
            ledger=self.ledger,
            last_committed_manifest=self.last_committed,
            manifest=self.cur_manifest,
            norm_stg_abs=self.norm_stg_abs,
            lock_fd=self.lock_fd,
            norm_src_abs=self.norm_src_abs,
            src_fd=self.src_fd,
            expected_src_mount_id=self.expected_src_mount_id,
            fd_mount_id_reader=self.fd_mount_id_reader,
            recheck_verdict=self.recheck_verdict,
            batch_failed=self.batch_failed,
            inflight_recovered=self.inflight_recovered,
        )

    def reject_report(
        self, exc: BaseException, *, failure_code: str | None = None
    ) -> RunReport:
        if failure_code is None:
            if isinstance(exc, ManifestVersionError):
                failure_code = "manifest_version_mismatch"
            elif isinstance(exc, ManifestInvalidError):
                failure_code = "manifest_invalid"
            elif isinstance(
                exc, (MarkerInvalidError, NotARegularFileError, _FileVerifyMismatch)
            ):
                failure_code = "inflight_invalid"
        return _build_run_report(
            status="startup_rejected",
            failure_code=failure_code,
            manifest=self.last_committed,
            batch_failed=self.batch_failed,
            inflight_recovered=self.inflight_recovered,
            diagnostics=_collect_exception_diagnostics(exc),
        )

    def os_error_report(self, exc: BaseException) -> RunReport:
        return _build_run_report(
            status="os_error",
            manifest=self.last_committed,
            batch_failed=self.batch_failed,
            inflight_recovered=self.inflight_recovered,
            diagnostics=_collect_exception_diagnostics(exc),
        )

    def classify_exc(self, exc: BaseException, *, fallback_rel: str) -> RunReport:
        if isinstance(exc, _RecoveryAbortError):
            return _merge_abort_notes(exc)
        if isinstance(exc, PathEscapeError):
            return self.escape_report(exc, fallback_rel)
        if isinstance(
            exc,
            (
                MarkerInvalidError,
                NotARegularFileError,
                ManifestInvalidError,
                ManifestVersionError,
                _FileVerifyMismatch,
            ),
        ):
            return self.reject_report(exc)
        if isinstance(exc, OSError):
            return self.os_error_report(exc)
        raise exc

    def commit(
        self,
        payload: dict,
        *,
        recovery: RecoveryScope | None,
        expected_marker_digest: str | None,
    ) -> RunReport | None:
        exp_manifest_digest = self.ledger.digest
        res = _commit_stock_checked(
            self.stg_fd,
            payload,
            ledger=self.ledger,
            last_committed_manifest=self.last_committed,
            norm_stg_abs=self.norm_stg_abs,
            lock_fd=self.lock_fd,
            norm_src_abs=self.norm_src_abs,
            src_fd=self.src_fd,
            expected_src_mount_id=self.expected_src_mount_id,
            fd_mount_id_reader=self.fd_mount_id_reader,
            recovery=recovery,
            preflight=lambda: _assert_recovery_boundary(
                self.stg_fd,
                self.lock_fd,
                self.norm_stg_abs,
                expected_manifest_digest=exp_manifest_digest,
                expected_marker_digest=expected_marker_digest,
                norm_src_abs=self.norm_src_abs,
                src_fd=self.src_fd,
                expected_src_mount_id=self.expected_src_mount_id,
                fd_mount_id_reader=self.fd_mount_id_reader,
                manifest=self.last_committed,
                ledger=self.ledger,
                batch_failed=self.batch_failed,
                inflight_recovered=self.inflight_recovered,
                recheck_verdict=self.recheck_verdict,
            ),
            batch_failed=self.batch_failed,
            inflight_recovered=self.inflight_recovered,
        )
        if isinstance(res, RunReport):
            return res
        self.cur_manifest = res
        self.last_committed = copy.deepcopy(res)
        if self.state is not None:
            self.state.manifest = copy.deepcopy(res)
            self.state.last_committed_manifest = copy.deepcopy(res)
        return None

    def fence_marker(self, marker_digest: str) -> RunReport | None:
        try:
            _fence_inflight_marker_durable(self.stg_fd, marker_digest)
        except Exception as exc:
            return self.classify_exc(exc, fallback_rel=qmt_fetch.INFLIGHT)
        return None

    def finish_marker_delete_and_clear(self, marker_digest: str) -> RunReport | None:
        rep_pre_del = self.boundary(marker_digest)
        if rep_pre_del is not None:
            return rep_pre_del

        try:
            qmt_fetch.remove_inflight_marker(self.stg_fd, full_sync=True)
        except Exception as exc:
            return self.classify_exc(exc, fallback_rel=qmt_fetch.INFLIGHT)

        clear_payload = copy.deepcopy(self.cur_manifest)
        clear_payload["inflight_recovery_state"] = None
        return self.commit(
            clear_payload, recovery=None, expected_marker_digest=None
        )


def _read_inflight_marker_bytes(
    stg_fd: int,
    *,
    expected_digest: str | None = None,
    sync_marker_fd: bool = False,
) -> tuple[bytes, str]:
    """Stream-read ``.inflight.json`` up to ``INFLIGHT_MAX_BYTES + 1`` with optional full_fsync."""
    try:
        fd, st = qmt_fsroot.open_regular_probe(
            stg_fd, qmt_fetch.INFLIGHT, flags=os.O_RDONLY
        )
    except PathEscapeError as exc:
        exc.relative_path = qmt_fetch.INFLIGHT
        exc.escape_kind = "staging_path_escape"
        raise
    except IsADirectoryError as exc:
        raise MarkerInvalidError(
            f"{qmt_fetch.INFLIGHT} 是目录而非普通文件——拒绝。"
        ) from exc

    pending: BaseException | None = None
    try:
        if not stat.S_ISREG(st.st_mode):
            raise NotARegularFileError(qmt_fetch.INFLIGHT, st)
        chunks: list[bytes] = []
        total = 0
        while True:
            remaining = qmt_fetch.INFLIGHT_MAX_BYTES + 1 - total
            if remaining <= 0:
                break
            block = os.read(fd, min(_READ_CHUNK_BYTES, remaining))
            if not block:
                break
            total += len(block)
            if total > qmt_fetch.INFLIGHT_MAX_BYTES:
                raise MarkerInvalidError(
                    f"{qmt_fetch.INFLIGHT} 超过上限 {qmt_fetch.INFLIGHT_MAX_BYTES} 字节——拒绝。"
                )
            chunks.append(block)
        raw = b"".join(chunks)
        digest = hashlib.sha256(raw).hexdigest()
        if expected_digest is not None and digest != expected_digest:
            raise MarkerInvalidError(
                f"{qmt_fetch.INFLIGHT} 摘要发生变化（期望 {expected_digest}，实际 {digest}）。"
            )
        if sync_marker_fd:
            qmt_fsroot.full_fsync(fd)
        return raw, digest
    except BaseException as exc:
        pending = exc
        raise
    finally:
        qmt_fetch._close_or_note(fd, pending)


def _validate_inflight_marker_shape(marker: object, manifest: dict) -> dict:
    """Validate single-source `.inflight.json` schema and universe anchor (D-S4b-2)."""
    if not isinstance(marker, dict) or set(marker.keys()) != set(qmt_fetch.INFLIGHT_FIELDS):
        raise MarkerInvalidError(
            f"{qmt_fetch.INFLIGHT} 键集合必须为 {qmt_fetch.INFLIGHT_FIELDS}，"
            f"实际为 {sorted(marker) if isinstance(marker, dict) else type(marker).__name__}。"
        )

    code = marker["code"]
    if not isinstance(code, str) or qmt_manifest.STOCK_CODE_RE.match(code) is None:
        raise MarkerInvalidError(f"{qmt_fetch.INFLIGHT}.code 非法：{code!r}。")

    market = code.rsplit(".", 1)[1]
    if market not in qmt_manifest.MARKETS:
        raise MarkerInvalidError(f"{qmt_fetch.INFLIGHT}.code 市场非法：{code!r}。")

    idx = marker["universe_idx"]
    if not _is_nonbool_int(idx):
        raise MarkerInvalidError(
            f"{qmt_fetch.INFLIGHT}.universe_idx 必须是非负整数，收到 {idx!r}。"
        )

    universe = manifest.get("source_snapshot", {}).get("universe")
    if not isinstance(universe, dict) or not isinstance(universe.get(market), list):
        raise MarkerInvalidError(f"manifest 缺少 source_snapshot.universe[{market!r}]。")
    layer = universe[market]
    if not (0 <= idx < len(layer)) or layer[idx] != code:
        raise MarkerInvalidError(
            f"{qmt_fetch.INFLIGHT} 锚点 ({code!r}, {idx}) 与 universe[{market!r}] 不匹配。"
        )

    started_at = marker["started_at"]
    if not isinstance(started_at, str) or not started_at.strip():
        raise MarkerInvalidError(f"{qmt_fetch.INFLIGHT}.started_at 必须是非空字符串。")

    targets = marker["targets"]
    parts = marker["parts"]
    if (
        not isinstance(targets, list)
        or len(targets) != 2
        or not isinstance(parts, list)
        or len(parts) != 2
    ):
        raise MarkerInvalidError(f"{qmt_fetch.INFLIGHT} 的 targets 与 parts 必须各含 2 条路径。")

    for t, exp_period in zip(targets, qmt_manifest.PERIODS):
        if not isinstance(t, str):
            raise MarkerInvalidError(f"{qmt_fetch.INFLIGHT}.targets 元素必须是字符串：{t!r}。")
        try:
            comps = qmt_fsroot.split_relative_components(t)
            p_code, _name, period = qmt_normalize.parse_qmt_filename(comps[-1])
        except (qmt_fsroot.PathDisciplineError, qmt_normalize.QmtSchemaError) as exc:
            raise MarkerInvalidError(
                f"{qmt_fetch.INFLIGHT}.targets 元素 {t!r} 不合法：{exc}"
            ) from exc
        if p_code != code or period != exp_period:
            raise MarkerInvalidError(
                f"{qmt_fetch.INFLIGHT}.targets 元素 {t!r} 解析为 ({p_code!r}, {period!r})，"
                f"预期 ({code!r}, {exp_period!r})。"
            )

    for p, t in zip(parts, targets):
        if not isinstance(p, str):
            raise MarkerInvalidError(f"{qmt_fetch.INFLIGHT}.parts 元素必须是字符串：{p!r}。")
        try:
            qmt_fsroot.split_relative_components(p)
        except qmt_fsroot.PathDisciplineError as exc:
            raise MarkerInvalidError(
                f"{qmt_fetch.INFLIGHT}.parts 元素 {p!r} 不合法：{exc}"
            ) from exc
        if p != t + qmt_fetch.PART:
            raise MarkerInvalidError(
                f"{qmt_fetch.INFLIGHT}.parts 元素 {p!r} 与 {t + qmt_fetch.PART!r} 不符。"
            )

    return marker


def _read_and_validate_inflight_marker(
    stg_fd: int,
    manifest: dict,
    *,
    ledger: RunLedger | None = None,
    last_committed_manifest: dict | None = None,
    norm_stg_abs: str | None = None,
    lock_fd: int | None = None,
    norm_src_abs: str | None = None,
    src_fd: int | None = None,
    expected_src_mount_id: int | None | object = None,
    fd_mount_id_reader: Callable[[int], int | None] | None = None,
    recheck_verdict: Literal["passed", "failed"] | None = None,
) -> tuple[dict | None, str | None, RunReport | None]:
    """Read and validate `.inflight.json` distinguishing missing / rejected / escape / os_error."""
    report_manifest = (
        last_committed_manifest if last_committed_manifest is not None else manifest
    )
    try:
        raw, marker_digest = _read_inflight_marker_bytes(stg_fd)
    except FileNotFoundError:
        return None, None, None
    except PathEscapeError as exc:
        return (
            None,
            None,
            _report_for_escape(
                exc,
                escape_kind="staging_path_escape",
                fallback_rel=qmt_fetch.INFLIGHT,
                stg_fd=stg_fd,
                ledger=ledger,
                last_committed_manifest=report_manifest,
                manifest=manifest,
                norm_stg_abs=norm_stg_abs,
                lock_fd=lock_fd,
                norm_src_abs=norm_src_abs,
                src_fd=src_fd,
                expected_src_mount_id=expected_src_mount_id,
                fd_mount_id_reader=fd_mount_id_reader,
                recheck_verdict=recheck_verdict,
            ),
        )
    except (MarkerInvalidError, NotARegularFileError) as exc:
        return (
            None,
            None,
            _build_run_report(
                status="startup_rejected",
                failure_code="inflight_invalid",
                manifest=report_manifest,
                diagnostics=_collect_exception_diagnostics(exc),
            ),
        )
    except OSError as exc:
        return (
            None,
            None,
            _build_run_report(
                status="os_error",
                manifest=report_manifest,
                diagnostics=_collect_exception_diagnostics(exc),
            ),
        )

    try:
        parsed = json.loads(raw.decode("utf-8"))
        validated = _validate_inflight_marker_shape(parsed, manifest)
    except (UnicodeDecodeError, ValueError, RecursionError, MarkerInvalidError) as exc:
        return (
            None,
            None,
            _build_run_report(
                status="startup_rejected",
                failure_code="inflight_invalid",
                manifest=report_manifest,
                diagnostics=_collect_exception_diagnostics(exc),
            ),
        )

    return validated, marker_digest, None


def _fence_inflight_marker_durable(stg_fd: int, expected_marker_digest: str) -> None:
    """Persist ``.inflight.json`` file & root directory entry before any target deletion."""
    try:
        _read_inflight_marker_bytes(
            stg_fd, expected_digest=expected_marker_digest, sync_marker_fd=True
        )
    except FileNotFoundError as exc:
        raise MarkerInvalidError(
            f"{qmt_fetch.INFLIGHT} 在预删耐久屏障处缺失——拒绝删除任何文件。"
        ) from exc
    qmt_fsroot.full_fsync(stg_fd)


def _assert_recovery_boundary(
    stg_fd: int,
    lock_fd: int,
    norm_stg_abs: str,
    *,
    expected_manifest_digest: str,
    expected_marker_digest: str | None,
    norm_src_abs: str | None = None,
    src_fd: int | None = None,
    expected_src_mount_id: int | None | object = None,
    fd_mount_id_reader: Callable[[int], int | None] | None = None,
    manifest: dict | None = None,
    ledger: RunLedger | None = None,
    batch_added: Sequence[str] = (),
    batch_skipped: Sequence[str] = (),
    batch_failed: Sequence[dict] = (),
    inflight_recovered: dict | None = None,
    recheck_verdict: Literal["passed", "failed"] | None = None,
    extra_notes: Sequence[str] = (),
) -> RunReport | None:
    """Verify lock/fd identity, manifest digest, and marker digest or absence (D-S4b-2)."""
    try:
        _assert_boundary(
            norm_stg_abs,
            stg_fd,
            lock_fd,
            norm_src_abs=norm_src_abs,
            src_fd=src_fd,
            expected_src_mount_id=expected_src_mount_id,
            fd_mount_id_reader=fd_mount_id_reader,
        )
    except (LockDisciplineError, BoundaryError, OSError) as exc:
        return _build_run_report(
            status="boundary_lost",
            failure_code=_outer_boundary_failure_code(exc),
            manifest=manifest,
            batch_added=batch_added,
            batch_skipped=batch_skipped,
            batch_failed=batch_failed,
            inflight_recovered=inflight_recovered,
            diagnostics=_collect_exception_diagnostics(exc),
            extra_notes=extra_notes,
        )

    try:
        seen = _read_manifest_with_digest(stg_fd)
    except PathEscapeError as exc:
        return _report_for_escape(
            exc,
            escape_kind="staging_path_escape",
            fallback_rel=MANIFEST_NAME,
            stg_fd=stg_fd,
            ledger=ledger,
            last_committed_manifest=manifest,
            manifest=manifest,
            norm_stg_abs=norm_stg_abs,
            lock_fd=lock_fd,
            norm_src_abs=norm_src_abs,
            src_fd=src_fd,
            expected_src_mount_id=expected_src_mount_id,
            fd_mount_id_reader=fd_mount_id_reader,
            recheck_verdict=recheck_verdict,
            batch_failed=batch_failed,
            inflight_recovered=inflight_recovered,
            extra_notes=extra_notes,
        )
    except (ManifestInvalidError, ManifestVersionError) as exc:
        fc = (
            "manifest_version_mismatch"
            if isinstance(exc, ManifestVersionError)
            else "manifest_invalid"
        )
        return _build_run_report(
            status="startup_rejected",
            failure_code=fc,
            manifest=manifest,
            batch_added=batch_added,
            batch_skipped=batch_skipped,
            batch_failed=batch_failed,
            inflight_recovered=inflight_recovered,
            diagnostics=_collect_exception_diagnostics(exc),
            extra_notes=extra_notes,
        )
    except OSError as exc:
        return _build_run_report(
            status="os_error",
            manifest=manifest,
            batch_added=batch_added,
            batch_skipped=batch_skipped,
            batch_failed=batch_failed,
            inflight_recovered=inflight_recovered,
            diagnostics=_collect_exception_diagnostics(exc),
            extra_notes=extra_notes,
        )

    if seen is None or seen[1] != expected_manifest_digest:
        err = ManifestInvalidError(
            f"{MANIFEST_NAME} 在恢复边界处缺失或摘要已变更"
            f"（期望 {expected_manifest_digest}，实际 {seen[1] if seen is not None else None}）。"
        )
        return _build_run_report(
            status="startup_rejected",
            failure_code="manifest_state_changed",
            manifest=manifest,
            batch_added=batch_added,
            batch_skipped=batch_skipped,
            batch_failed=batch_failed,
            inflight_recovered=inflight_recovered,
            diagnostics=_collect_exception_diagnostics(err),
            extra_notes=extra_notes,
        )

    if expected_marker_digest is not None:
        try:
            _read_inflight_marker_bytes(stg_fd, expected_digest=expected_marker_digest)
        except PathEscapeError as exc:
            return _report_for_escape(
                exc,
                escape_kind="staging_path_escape",
                fallback_rel=qmt_fetch.INFLIGHT,
                stg_fd=stg_fd,
                ledger=ledger,
                last_committed_manifest=manifest,
                manifest=manifest,
                norm_stg_abs=norm_stg_abs,
                lock_fd=lock_fd,
                norm_src_abs=norm_src_abs,
                src_fd=src_fd,
                expected_src_mount_id=expected_src_mount_id,
                fd_mount_id_reader=fd_mount_id_reader,
                recheck_verdict=recheck_verdict,
                batch_failed=batch_failed,
                inflight_recovered=inflight_recovered,
                extra_notes=extra_notes,
            )
        except (FileNotFoundError, MarkerInvalidError, NotARegularFileError) as exc:
            return _build_run_report(
                status="startup_rejected",
                failure_code="inflight_invalid",
                manifest=manifest,
                batch_added=batch_added,
                batch_skipped=batch_skipped,
                batch_failed=batch_failed,
                inflight_recovered=inflight_recovered,
                diagnostics=_collect_exception_diagnostics(exc),
                extra_notes=extra_notes,
            )
        except OSError as exc:
            return _build_run_report(
                status="os_error",
                manifest=manifest,
                batch_added=batch_added,
                batch_skipped=batch_skipped,
                batch_failed=batch_failed,
                inflight_recovered=inflight_recovered,
                diagnostics=_collect_exception_diagnostics(exc),
                extra_notes=extra_notes,
            )
        return None

    probe, probe_exc = qmt_fetch.probe_inflight_marker(stg_fd)
    if probe != "absent":
        msg = (
            f"{qmt_fetch.INFLIGHT} 在预期缺席边界处重新出现（probe={probe!r}）"
            if probe_exc is None
            else f"{qmt_fetch.INFLIGHT} 缺席探针失败（probe={probe!r}）：{probe_exc}"
        )
        err = MarkerInvalidError(msg)
        notes_list = list(extra_notes)
        if probe_exc is not None:
            err.__cause__ = probe_exc
            notes_list.append(f"inflight_probe_error={type(probe_exc).__name__}: {probe_exc}")
        return _build_run_report(
            status="startup_rejected",
            failure_code="inflight_invalid",
            manifest=manifest,
            batch_added=batch_added,
            batch_skipped=batch_skipped,
            batch_failed=batch_failed,
            inflight_recovered=inflight_recovered,
            diagnostics=_collect_exception_diagnostics(err),
            extra_notes=notes_list,
        )

    return None


def _walk_parent_chain_for_recovery(
    stg_fd: int, relpath: str
) -> tuple[list[int], str, bool]:
    """Walk all ancestor dirs of ``relpath`` without following symlinks.

    Returns ``(chain, leaf, complete)`` where ``chain[0] == stg_fd`` and caller owns
    and must close ``chain[1:]`` (never ``stg_fd``). Converts ``ELOOP``/``ENOTDIR``
    to ``PathEscapeError(relative_path=relpath, component=..., errno=..., escape_kind="staging_path_escape")``.
    """
    comps = qmt_fsroot.split_relative_components(relpath)
    dirs, leaf = comps[:-1], comps[-1]
    chain: list[int] = [stg_fd]
    try:
        for d in dirs:
            try:
                nxt = os.open(
                    d, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=chain[-1]
                )
            except FileNotFoundError:
                return chain, leaf, False
            except OSError as exc:
                if exc.errno in (errno.ELOOP, errno.ENOTDIR):
                    raise _new_staging_escape(relpath, d, exc.errno) from exc
                raise
            chain.append(nxt)
    except BaseException as exc:
        _close_fds_or_note(list(reversed(chain[1:])), exc)
        raise
    return chain, leaf, True


def _sync_target_absence_barrier(
    stg_fd: int,
    target_rel: str,
    *,
    do_unlink: bool,
    assert_before_unlink: Callable[[], object] | None,
) -> None:
    """Optionally unlink ``target_rel`` after pre-unlink check, then full_fsync all surviving ancestors."""
    chain, leaf, complete = _walk_parent_chain_for_recovery(stg_fd, target_rel)
    pending: BaseException | None = None
    try:
        if complete and do_unlink:
            try:
                st_leaf = os.stat(leaf, dir_fd=chain[-1], follow_symlinks=False)
            except FileNotFoundError:
                st_leaf = None
            if st_leaf is not None:
                if stat.S_ISLNK(st_leaf.st_mode):
                    raise _new_staging_escape(target_rel, leaf, errno.ELOOP)
                if not stat.S_ISREG(st_leaf.st_mode):
                    raise MarkerInvalidError(
                        f"恢复清理目标 {target_rel!r} 不是普通文件——拒绝删除。"
                    )
            if assert_before_unlink is not None:
                res = assert_before_unlink()
                if isinstance(res, RunReport):
                    raise _RecoveryAbortError(res)
            try:
                os.unlink(leaf, dir_fd=chain[-1])
            except FileNotFoundError:
                pass
        for dir_fd in reversed(chain):
            qmt_fsroot.full_fsync(dir_fd)
    except BaseException as exc:
        pending = exc
        raise
    finally:
        _close_fds_or_note(list(reversed(chain[1:])), pending)


def _build_reconcile_batch_entry(
    manifest: dict,
    reconciled_codes: Sequence[str],
    resolved_quota: Mapping[str, int],
) -> dict:
    hist_quota = manifest.get("quota")
    valid_hist = (
        isinstance(hist_quota, Mapping)
        and set(hist_quota.keys()) == set(qmt_manifest.MARKETS)
        and all(
            _is_nonbool_int(hist_quota[mk]) and hist_quota[mk] >= 0
            for mk in qmt_manifest.MARKETS
        )
    )
    if valid_hist:
        return {
            "seed": manifest["seed"],
            "quota": {mk: hist_quota[mk] for mk in qmt_manifest.MARKETS},
            "added": list(reconciled_codes),
            "reconciled": True,
        }
    return {
        "seed": manifest["seed"],
        "quota": dict(resolved_quota),
        "quota_source": "current_run",
        "added": list(reconciled_codes),
        "reconciled": True,
    }


def _upsert_failure_entry(
    failures: Sequence[dict],
    *,
    code: str,
    market: str,
    universe_idx: int,
    reason: str,
) -> tuple[list[dict], dict]:
    updated: list[dict] = []
    target_entry: dict | None = None
    for item in failures:
        if isinstance(item, dict) and item.get("stock_code") == code:
            prev_att = item.get("attempts", 0)
            new_att = (prev_att + 1) if _is_nonbool_int(prev_att) else 1
            target_entry = {
                "stock_code": code,
                "market": market,
                "universe_idx": universe_idx,
                "reason": reason,
                "attempts": new_att,
            }
            updated.append(target_entry)
        else:
            updated.append(copy.deepcopy(item))
    if target_entry is None:
        target_entry = {
            "stock_code": code,
            "market": market,
            "universe_idx": universe_idx,
            "reason": reason,
            "attempts": 1,
        }
        updated.append(target_entry)
    return updated, target_entry


def _upsert_rollback_failure(
    failures: Sequence[dict],
    *,
    code: str,
    market: str,
    universe_idx: int,
) -> tuple[list[dict], dict]:
    return _upsert_failure_entry(
        failures,
        code=code,
        market=market,
        universe_idx=universe_idx,
        reason="fetch_interrupted_rollback",
    )


def _precheck_recovery_paths(
    ctx: _RecoveryContext,
    paths: Sequence[str],
    *,
    reject_existing_targets: Sequence[str] = (),
) -> RunReport | None:
    """Pre-check all 4 paths (targets + parts) before any fence or deletion."""
    reject_set = set(reject_existing_targets)
    for rel in paths:
        try:
            pfd, leaf = qmt_fsroot.parent_fd_under(ctx.stg_fd, rel)
        except FileNotFoundError:
            continue
        except Exception as exc:
            return ctx.classify_exc(exc, fallback_rel=rel)

        try:
            pending: BaseException | None = None
            try:
                try:
                    st = os.stat(leaf, dir_fd=pfd, follow_symlinks=False)
                except FileNotFoundError:
                    continue
                if stat.S_ISLNK(st.st_mode):
                    raise _new_staging_escape(rel, leaf, errno.ELOOP)
                if not stat.S_ISREG(st.st_mode):
                    raise MarkerInvalidError(
                        f"恢复预检发现非普通文件对象 {rel!r}（st_mode={oct(st.st_mode)}）——拒绝。"
                    )
                if rel in reject_set:
                    raise MarkerInvalidError(
                        f"重放恢复阶段检测到已应缺席的终文件 {rel!r} 重新出现——拒绝删除。"
                    )
            except BaseException as exc:
                pending = exc
                raise
            finally:
                qmt_fetch._close_or_note(pfd, pending)
        except Exception as exc:
            return ctx.classify_exc(exc, fallback_rel=rel)
    return None


def _cleanup_recovery_parts(
    ctx: _RecoveryContext,
    parts: Sequence[str],
    *,
    marker_digest: str,
) -> RunReport | None:
    """Clean residual `.part` files with per-file pre-unlink boundary checks (dir fsync exempt)."""
    for part_rel in parts:
        try:
            pfd, leaf = qmt_fsroot.parent_fd_under(ctx.stg_fd, part_rel)
        except FileNotFoundError:
            continue
        except Exception as exc:
            return ctx.classify_exc(exc, fallback_rel=part_rel)

        try:
            pending: BaseException | None = None
            try:
                try:
                    st = os.stat(leaf, dir_fd=pfd, follow_symlinks=False)
                except FileNotFoundError:
                    continue
                if stat.S_ISLNK(st.st_mode):
                    raise _new_staging_escape(part_rel, leaf, errno.ELOOP)
                if not stat.S_ISREG(st.st_mode):
                    raise MarkerInvalidError(
                        f"清理残留 {part_rel!r} 时发现非普通对象——拒绝。"
                    )

                rep = ctx.boundary(marker_digest)
                if rep is not None:
                    raise _RecoveryAbortError(rep)

                try:
                    os.unlink(leaf, dir_fd=pfd)
                except FileNotFoundError:
                    pass
            except BaseException as exc:
                pending = exc
                raise
            finally:
                qmt_fetch._close_or_note(pfd, pending)
        except Exception as exc:
            return ctx.classify_exc(exc, fallback_rel=part_rel)
    return None


def _stream_verify_open_fd(
    fd: int,
    relpath: str,
    *,
    expected_bytes: int,
    expected_sha256: str,
) -> None:
    """Stream-verify exact bytes and sha256 from an already-opened regular file fd."""
    # Keep exact wrapper for S4b direct unit tests & Tier 2 recovery monkeypatches
    _stream_hash_open_fd(
        fd,
        relpath,
        expected_bytes=expected_bytes,
        expected_sha256=expected_sha256,
        return_bytes=False,
    )


def _run_tier2_recovery(
    ctx: _RecoveryContext,
    *,
    targets: Sequence[str],
    rec_1m: dict,
    rec_daily: dict,
    marker_digest: str,
) -> tuple[Literal["ok", "fallback_tier3", "report"], RunReport | None]:
    """Execute Tier ② recovery keeping parent chains & file fds open through marker removal."""
    pairs_in = ((targets[0], rec_1m), (targets[1], rec_daily))
    opened_dir_fds: list[int] = []
    opened_file_fds: list[int] = []
    held: list[tuple[str, dict, list[int], str, int, os.stat_result]] = []

    def _close_all(pending: BaseException | None) -> None:
        _close_fds_or_note(
            [*reversed(opened_file_fds), *reversed(opened_dir_fds)],
            pending,
        )

    # Steps 1-5 under single controlled fd context so BaseException never leaks fds
    fallback_tier3 = False
    current_rel = targets[0]
    pending_outer: BaseException | None = None
    try:
        try:
            # Steps 1 & 2: walk chains, open regular probes, verify initial bytes & sha256
            for target_i, rec_i in pairs_in:
                current_rel = target_i
                chain_i, leaf_i, complete_i = _walk_parent_chain_for_recovery(
                    ctx.stg_fd, target_i
                )
                opened_dir_fds.extend(chain_i[1:])
                if not complete_i:
                    fallback_tier3 = True
                    break

                try:
                    file_fd_i, st_i = qmt_fsroot.open_regular_probe(
                        chain_i[-1], leaf_i, flags=os.O_RDONLY
                    )
                except PathEscapeError as exc:
                    exc.relative_path = target_i
                    exc.escape_kind = "staging_path_escape"
                    raise
                except (FileNotFoundError, IsADirectoryError, NotARegularFileError):
                    fallback_tier3 = True
                    break

                opened_file_fds.append(file_fd_i)
                try:
                    if not stat.S_ISREG(st_i.st_mode):
                        raise _FileVerifyMismatch(f"{target_i} 非普通文件。")
                    _stream_verify_open_fd(
                        file_fd_i,
                        target_i,
                        expected_bytes=rec_i["bytes"],
                        expected_sha256=rec_i["sha256"],
                    )
                except _FileVerifyMismatch:
                    fallback_tier3 = True
                    break

                held.append((target_i, rec_i, chain_i, leaf_i, file_fd_i, st_i))

            if not fallback_tier3:
                # Step 3: boundary -> full_fsync(file_fd) -> lseek/rehash/lstat -> parent chain full_fsync
                for target_i, rec_i, chain_i, leaf_i, file_fd_i, st_i in held:
                    current_rel = target_i
                    rep_b = ctx.boundary(marker_digest)
                    if rep_b is not None:
                        raise _RecoveryAbortError(rep_b)

                    qmt_fsroot.full_fsync(file_fd_i)
                    os.lseek(file_fd_i, 0, os.SEEK_SET)
                    st_cur = os.fstat(file_fd_i)
                    if not stat.S_ISREG(st_cur.st_mode):
                        raise MarkerInvalidError(
                            f"{target_i} 在 full_fsync 后不再是普通文件。"
                        )
                    _stream_verify_open_fd(
                        file_fd_i,
                        target_i,
                        expected_bytes=rec_i["bytes"],
                        expected_sha256=rec_i["sha256"],
                    )

                    try:
                        st_after = os.stat(
                            leaf_i, dir_fd=chain_i[-1], follow_symlinks=False
                        )
                    except PathEscapeError as exc:
                        exc.relative_path = target_i
                        exc.escape_kind = "staging_path_escape"
                        raise
                    except FileNotFoundError as exc:
                        raise MarkerInvalidError(
                            f"{target_i} 在档 ② 耐久检查后从目录消失。"
                        ) from exc

                    if stat.S_ISLNK(st_after.st_mode):
                        raise _new_staging_escape(target_i, leaf_i, errno.ELOOP)
                    if not stat.S_ISREG(st_after.st_mode) or (
                        st_after.st_dev,
                        st_after.st_ino,
                    ) != (st_i.st_dev, st_i.st_ino):
                        raise MarkerInvalidError(
                            f"{target_i} 在档 ② 耐久检查期间被替换或不再指向原 inode。"
                        )

                    for dir_fd in reversed(chain_i):
                        qmt_fsroot.full_fsync(dir_fd)

                # Step 4.1: Recompute hashes on still-open fds (catches same-inode overwrites)
                for target_i, rec_i, _chain_i, _leaf_i, file_fd_i, _st_i in held:
                    current_rel = target_i
                    os.lseek(file_fd_i, 0, os.SEEK_SET)
                    st_cur = os.fstat(file_fd_i)
                    if not stat.S_ISREG(st_cur.st_mode):
                        raise MarkerInvalidError(
                            f"{target_i} 在终门重算时不再是普通文件。"
                        )
                    _stream_verify_open_fd(
                        file_fd_i,
                        target_i,
                        expected_bytes=rec_i["bytes"],
                        expected_sha256=rec_i["sha256"],
                    )

                # Step 4.2: Full rewalk from stg_fd verifying every ancestor dir & leaf identity
                for target_i, _rec_i, chain_i, _leaf_i, _file_fd_i, st_i in held:
                    current_rel = target_i
                    fresh_chain, fresh_leaf, fresh_complete = (
                        _walk_parent_chain_for_recovery(ctx.stg_fd, target_i)
                    )
                    pending_fresh: BaseException | None = None
                    try:
                        if not fresh_complete or len(fresh_chain) != len(chain_i):
                            raise MarkerInvalidError(
                                f"{target_i} 在终门重走时父目录链长度或存在性发生变化。"
                            )
                        for old_dfd, new_dfd in zip(chain_i, fresh_chain):
                            old_st = os.fstat(old_dfd)
                            new_st = os.fstat(new_dfd)
                            if (old_st.st_dev, old_st.st_ino) != (
                                new_st.st_dev,
                                new_st.st_ino,
                            ):
                                raise MarkerInvalidError(
                                    f"{target_i} 的祖先目录在恢复期间被替换。"
                                )
                        try:
                            st_rewalk = os.stat(
                                fresh_leaf, dir_fd=fresh_chain[-1], follow_symlinks=False
                            )
                        except FileNotFoundError as exc:
                            raise MarkerInvalidError(
                                f"{target_i} 在终门重走时已从目录消失。"
                            ) from exc
                        if stat.S_ISLNK(st_rewalk.st_mode):
                            raise _new_staging_escape(target_i, fresh_leaf, errno.ELOOP)
                        if not stat.S_ISREG(st_rewalk.st_mode) or (
                            st_rewalk.st_dev,
                            st_rewalk.st_ino,
                        ) != (st_i.st_dev, st_i.st_ino):
                            raise MarkerInvalidError(
                                f"{target_i} 在终门重走时 inode 身份不匹配。"
                            )
                    except BaseException as exc:
                        pending_fresh = exc
                        raise
                    finally:
                        _close_fds_or_note(
                            list(reversed(fresh_chain[1:])), pending_fresh
                        )

                current_rel = qmt_fetch.INFLIGHT
                # Step 4.3: Final boundary gate immediately prior to remove_inflight_marker
                rep_final_gate = ctx.boundary(marker_digest)
                if rep_final_gate is not None:
                    raise _RecoveryAbortError(rep_final_gate)

                # Step 5: Remove marker while all file & parent chain fds remain open
                qmt_fetch.remove_inflight_marker(ctx.stg_fd, full_sync=True)
        except BaseException as exc:
            pending_outer = exc
            raise
        finally:
            _close_all(pending_outer)
    except Exception as exc:
        return "report", ctx.classify_exc(
            exc, fallback_rel=getattr(exc, "relative_path", None) or current_rel
        )

    if fallback_tier3:
        return "fallback_tier3", None
    return "ok", None


def _sync_targets_list(
    ctx: _RecoveryContext,
    targets: Sequence[str],
    *,
    do_unlink: bool,
    marker_digest: str | None,
) -> RunReport | None:
    """Run ``_sync_target_absence_barrier`` sequentially for each target."""
    for target_rel in targets:
        try:
            _sync_target_absence_barrier(
                ctx.stg_fd,
                target_rel,
                do_unlink=do_unlink,
                assert_before_unlink=(
                    (lambda: ctx.boundary(marker_digest)) if do_unlink else None
                ),
            )
        except Exception as exc:
            return ctx.classify_exc(exc, fallback_rel=target_rel)
    return None


def _replay_inflight_recovery(
    ctx: _RecoveryContext,
    rec_state: dict,
    marker: dict | None,
    marker_digest: str | None,
) -> tuple[set[tuple[str, int]], RunReport | None]:
    """Handle all replay cells in the D-S4b-2 3x3 matrix."""
    excluded: set[tuple[str, int]] = set()
    phase = rec_state["phase"]
    rb_key = f"{rec_state['market']}:{rec_state['universe_idx']}"
    rb_count = ctx.cur_manifest["inflight_rollbacks"][rb_key]

    if marker is None:
        if phase == "refunded":
            return excluded, ctx.reject_report(
                ManifestInvalidError(
                    f"inflight_recovery_state.phase='refunded' 但 {qmt_fetch.INFLIGHT} 缺失——矛盾态拒绝恢复。"
                )
            )

        if rb_count >= 3:
            excluded.add((rec_state["market"], rec_state["universe_idx"]))
        completed_clear_rec = {
            "code": rec_state["code"],
            "market": rec_state["market"],
            "universe_idx": rec_state["universe_idx"],
            "tier": rec_state["tier"],
            "action": "replayed_completed_state_clear",
            "rollback_count": rb_count,
            "converted_to_failure": (rb_count >= 3),
        }

        rep_b = ctx.boundary(None)
        if rep_b is not None:
            return excluded, rep_b
        try:
            qmt_fsroot.full_fsync(ctx.stg_fd)
        except OSError as exc:
            return excluded, ctx.os_error_report(exc)

        clear_payload = copy.deepcopy(ctx.cur_manifest)
        clear_payload["inflight_recovery_state"] = None
        clr_rep = ctx.commit(
            clear_payload, recovery=None, expected_marker_digest=None
        )
        if clr_rep is not None:
            return excluded, clr_rep
        ctx.inflight_recovered = completed_clear_rec
        return excluded, None

    assert marker_digest is not None
    if marker_digest != rec_state["marker_digest"]:
        return excluded, ctx.reject_report(
            ManifestInvalidError(
                f"{qmt_fetch.INFLIGHT} 摘要 {marker_digest} 与 inflight_recovery_state.marker_digest "
                f"{rec_state['marker_digest']} 不符——拒绝恢复。"
            )
        )

    marker_code = marker["code"]
    marker_market = marker_code.rsplit(".", 1)[1]
    marker_idx = marker["universe_idx"]
    if (
        rec_state["code"] != marker_code
        or rec_state["market"] != marker_market
        or rec_state["universe_idx"] != marker_idx
    ):
        return excluded, ctx.reject_report(
            MarkerInvalidError(
                f"inflight_recovery_state ({rec_state['code']}, {rec_state['market']}, {rec_state['universe_idx']}) "
                f"与 {qmt_fetch.INFLIGHT} ({marker_code}, {marker_market}, {marker_idx}) 不一致。"
            )
        )

    if phase == "refunded" or rb_count >= 3:
        excluded.add((rec_state["market"], rec_state["universe_idx"]))

    replay_rec = {
        "code": rec_state["code"],
        "market": rec_state["market"],
        "universe_idx": rec_state["universe_idx"],
        "tier": (3 if phase == "refunded" else rec_state["tier"]),
        "action": (
            "replayed_refunded_to_failure"
            if phase == "refunded"
            else "replayed_completed_cleanup"
        ),
        "rollback_count": rb_count,
        "converted_to_failure": (True if phase == "refunded" else (rb_count >= 3)),
    }

    targets, parts = marker["targets"], marker["parts"]
    for step in (
        lambda: ctx.boundary(marker_digest),
        lambda: _precheck_recovery_paths(
            ctx, (*targets, *parts), reject_existing_targets=targets
        ),
        lambda: ctx.boundary(marker_digest),
        lambda: ctx.fence_marker(marker_digest),
        lambda: _cleanup_recovery_parts(ctx, parts, marker_digest=marker_digest),
        lambda: _sync_targets_list(
            ctx, targets, do_unlink=False, marker_digest=marker_digest
        ),
    ):
        rep = step()
        if rep is not None:
            return excluded, rep

    if phase == "refunded":
        c2_payload = copy.deepcopy(ctx.cur_manifest)
        new_failures, f_entry = _upsert_rollback_failure(
            c2_payload.get("failures", []),
            code=rec_state["code"],
            market=rec_state["market"],
            universe_idx=rec_state["universe_idx"],
        )
        c2_payload["failures"] = new_failures
        c2_payload["cursor"][rec_state["market"]] = max(
            rec_state["pre_refund_cursor"], rec_state["universe_idx"] + 1
        )
        c2_payload["inflight_recovery_state"] = {
            **rec_state,
            "phase": "completed",
            "tier": 3,
        }
        c2_rep = ctx.commit(
            c2_payload, recovery=None, expected_marker_digest=marker_digest
        )
        if c2_rep is not None:
            return excluded, c2_rep
        ctx.inflight_recovered = replay_rec
        ctx.batch_failed.append(copy.deepcopy(f_entry))

    fin_rep = ctx.finish_marker_delete_and_clear(marker_digest)
    if fin_rep is not None:
        return excluded, fin_rep
    ctx.inflight_recovered = replay_rec
    return excluded, None


def _first_time_inflight_recovery(
    ctx: _RecoveryContext,
    marker: dict,
    marker_digest: str,
    budget: qmt_fetch.ByteBudget,
    eff_quota: Mapping[str, int],
) -> tuple[set[tuple[str, int]], RunReport | None]:
    """Handle first-time Tier ①/②/③ crash recovery when ``inflight_recovery_state`` is None."""
    excluded: set[tuple[str, int]] = set()
    code = marker["code"]
    market = code.rsplit(".", 1)[1]
    idx = marker["universe_idx"]
    targets, parts = marker["targets"], marker["parts"]

    code_records = [
        f
        for f in ctx.cur_manifest.get("files", [])
        if isinstance(f, dict) and f.get("stock_code") == code
    ]
    rec_1m = next((f for f in code_records if f.get("period") == "1m"), None)
    rec_daily = next((f for f in code_records if f.get("period") == "daily"), None)
    pool_hits = [
        (mk, item)
        for mk in qmt_manifest.MARKETS
        for item in ctx.cur_manifest.get("pool_order", {}).get(mk, [])
        if isinstance(item, dict) and item.get("code") == code
    ]

    if len(code_records) == 2 and rec_1m is not None and rec_daily is not None:
        if [rec_1m.get("relative_path"), rec_daily.get("relative_path")] != targets:
            return excluded, ctx.reject_report(
                MarkerInvalidError(
                    f"{qmt_fetch.INFLIGHT} 的 targets={targets!r} 与 manifest.files 记录路径不符。"
                )
            )
        if pool_hits != [(market, {"code": code, "universe_idx": idx})]:
            return excluded, ctx.reject_report(
                MarkerInvalidError(
                    f"{qmt_fetch.INFLIGHT} 的入池锚点 ({market}, {idx}) 与 pool_order={pool_hits!r} 不符。"
                )
            )
        is_tracked = True
    elif len(code_records) == 0:
        if pool_hits:
            return excluded, ctx.reject_report(
                MarkerInvalidError(
                    f"无 files 记录的 {code!r} 却出现在 pool_order={pool_hits!r} 中——拒绝恢复。"
                )
            )
        t0_comps = qmt_fsroot.split_relative_components(targets[0])
        t1_comps = qmt_fsroot.split_relative_components(targets[1])
        if (
            len(t0_comps) != 2
            or t0_comps[0] != PERIOD_DIRS[0]
            or len(t1_comps) != 2
            or t1_comps[0] != PERIOD_DIRS[1]
        ):
            return excluded, ctx.reject_report(
                MarkerInvalidError(
                    f"未入池股 {code!r} 的 {qmt_fetch.INFLIGHT}.targets={targets!r} 非规范两分量周期路径——拒绝恢复。"
                )
            )
        is_tracked = False
    else:
        return excluded, ctx.reject_report(
            MarkerInvalidError(
                f"{code!r} 在 manifest.files 中存在异常记录数（{len(code_records)}）——拒绝恢复。"
            )
        )

    if is_tracked:
        assert rec_1m is not None and rec_daily is not None
        tier2_rec = {
            "code": code,
            "market": market,
            "universe_idx": idx,
            "tier": 2,
            "action": "kept_committed",
            "rollback_count": None,
            "converted_to_failure": False,
        }
        t2_verdict, t2_rep = _run_tier2_recovery(
            ctx,
            targets=targets,
            rec_1m=rec_1m,
            rec_daily=rec_daily,
            marker_digest=marker_digest,
        )
        if t2_verdict == "ok":
            ctx.inflight_recovered = tier2_rec
            return excluded, None
        if t2_verdict == "report":
            assert t2_rep is not None
            return excluded, t2_rep

    tier = 3 if is_tracked else 1
    if tier == 3 and "committed_bytes" not in ctx.cur_manifest:
        return excluded, ctx.reject_report(
            ManifestInvalidError(
                f"档 ③ 崩溃恢复要求 manifest 必须包含 committed_bytes 基线（{code!r}）。"
            )
        )

    b_pre = ctx.boundary(marker_digest)
    if b_pre is not None:
        return excluded, b_pre

    pre_rep = _precheck_recovery_paths(ctx, (*targets, *parts))
    if pre_rep is not None:
        return excluded, pre_rep

    if tier == 3 and any(
        isinstance(f, dict) and f.get("stock_code") == code
        for f in ctx.cur_manifest.get("failures", [])
    ):
        reconcile_payload = copy.deepcopy(ctx.cur_manifest)
        reconcile_payload["failures"] = [
            f
            for f in reconcile_payload.get("failures", [])
            if not (isinstance(f, dict) and f.get("stock_code") == code)
        ]
        already_in_batches = any(
            isinstance(b, dict)
            and isinstance(b.get("added"), list)
            and code in b["added"]
            for b in reconcile_payload.get("batches", [])
        )
        if not already_in_batches:
            batches = list(reconcile_payload.get("batches", []))
            batches.append(
                _build_reconcile_batch_entry(reconcile_payload, [code], eff_quota)
            )
            reconcile_payload["batches"] = batches
        rec_rep = ctx.commit(
            reconcile_payload, recovery=None, expected_marker_digest=marker_digest
        )
        if rec_rep is not None:
            return excluded, rec_rep

    for step in (
        lambda: ctx.boundary(marker_digest),
        lambda: ctx.fence_marker(marker_digest),
        lambda: ctx.boundary(marker_digest),
        lambda: _sync_targets_list(
            ctx, targets, do_unlink=True, marker_digest=marker_digest
        ),
        lambda: _cleanup_recovery_parts(ctx, parts, marker_digest=marker_digest),
    ):
        rep = step()
        if rep is not None:
            return excluded, rep

    rb_key = f"{market}:{idx}"
    rollbacks = dict(ctx.cur_manifest.get("inflight_rollbacks", {}))
    new_count = rollbacks.get(rb_key, 0) + 1
    rollbacks[rb_key] = new_count
    old_cursor = ctx.cur_manifest["cursor"][market]

    if tier == 1:
        t1_rec = {
            "code": code,
            "market": market,
            "universe_idx": idx,
            "tier": 1,
            "action": ("converted_to_failure" if new_count >= 3 else "cleaned_uncommitted"),
            "rollback_count": new_count,
            "converted_to_failure": (new_count >= 3),
        }
        t1_payload = copy.deepcopy(ctx.cur_manifest)
        t1_payload["inflight_rollbacks"] = rollbacks
        t1_payload["inflight_recovery_state"] = {
            "marker_digest": marker_digest,
            "phase": "completed",
            "tier": 1,
            "pre_refund_cursor": old_cursor,
            "code": code,
            "market": market,
            "universe_idx": idx,
        }
        pending_failure_entry: dict | None = None
        if new_count >= 3:
            new_failures, pending_failure_entry = _upsert_rollback_failure(
                t1_payload.get("failures", []),
                code=code,
                market=market,
                universe_idx=idx,
            )
            t1_payload["failures"] = new_failures
            t1_payload["cursor"][market] = max(old_cursor, idx + 1)
            excluded.add((market, idx))
        t1_rep = ctx.commit(
            t1_payload, recovery=None, expected_marker_digest=marker_digest
        )
        if t1_rep is not None:
            return excluded, t1_rep
        ctx.inflight_recovered = t1_rec
        if pending_failure_entry is not None:
            ctx.batch_failed.append(copy.deepcopy(pending_failure_entry))
    else:
        assert rec_1m is not None and rec_daily is not None
        removed_bytes = rec_1m["bytes"] + rec_daily["bytes"]
        ob = ctx.cur_manifest["committed_bytes"]
        t3_rec = {
            "code": code,
            "market": market,
            "universe_idx": idx,
            "tier": 3,
            "action": (
                "rolled_back_and_failed" if new_count >= 3 else "rolled_back_committed"
            ),
            "rollback_count": new_count,
            "converted_to_failure": (new_count >= 3),
        }
        refund_payload = copy.deepcopy(ctx.cur_manifest)
        refund_payload["files"] = [
            f for f in refund_payload["files"] if f.get("stock_code") != code
        ]
        refund_payload["pool_order"][market] = [
            item
            for item in refund_payload["pool_order"][market]
            if not (isinstance(item, dict) and item.get("code") == code)
        ]
        refund_payload["cursor"][market] = min(old_cursor, idx)
        refund_payload["committed_bytes"] = ob - removed_bytes
        refund_payload["inflight_rollbacks"] = rollbacks
        refund_payload["inflight_recovery_state"] = {
            "marker_digest": marker_digest,
            "phase": "refunded" if new_count >= 3 else "completed",
            "tier": 3,
            "pre_refund_cursor": old_cursor,
            "code": code,
            "market": market,
            "universe_idx": idx,
        }
        refund_rep = ctx.commit(
            refund_payload,
            recovery=RecoveryScope(code, market, idx),
            expected_marker_digest=marker_digest,
        )
        if refund_rep is not None:
            return excluded, refund_rep
        budget.refund(removed_bytes)

        if new_count >= 3:
            excluded.add((market, idx))
            c2_payload = copy.deepcopy(ctx.cur_manifest)
            new_failures, f_entry = _upsert_rollback_failure(
                c2_payload.get("failures", []),
                code=code,
                market=market,
                universe_idx=idx,
            )
            c2_payload["failures"] = new_failures
            c2_payload["cursor"][market] = max(old_cursor, idx + 1)
            c2_payload["inflight_recovery_state"] = {
                "marker_digest": marker_digest,
                "phase": "completed",
                "tier": 3,
                "pre_refund_cursor": old_cursor,
                "code": code,
                "market": market,
                "universe_idx": idx,
            }
            c2_rep = ctx.commit(
                c2_payload, recovery=None, expected_marker_digest=marker_digest
            )
            if c2_rep is not None:
                return excluded, c2_rep
            ctx.batch_failed.append(copy.deepcopy(f_entry))

        ctx.inflight_recovered = t3_rec

    return excluded, ctx.finish_marker_delete_and_clear(marker_digest)


def _recover_inflight(
    stg_fd: int,
    manifest: dict,
    *,
    ledger: RunLedger,
    budget: qmt_fetch.ByteBudget,
    norm_stg_abs: str,
    lock_fd: int,
    norm_src_abs: str | None = None,
    src_fd: int | None = None,
    expected_src_mount_id: int | None | object = UNSET_MOUNT_ID,
    fd_mount_id_reader: Callable[[int], int | None] | None = None,
    last_committed_manifest: dict | None = None,
    recheck_verdict: Literal["passed", "failed"] | None = None,
    resolved_quota: Mapping[str, int] | None = None,
    state: _StartupState | None = None,
    batch_failed_out: list[dict] | None = None,
) -> tuple[dict, dict | None, set[tuple[str, int]], RunReport | None]:
    """Execute D-S4b-2 3x3 idempotent crash recovery and 3-tier recovery engine."""
    cur_manifest = copy.deepcopy(state.manifest if state is not None else manifest)
    last_committed = copy.deepcopy(
        last_committed_manifest
        if last_committed_manifest is not None
        else (state.last_committed_manifest if state is not None else cur_manifest)
    )
    eff_recheck = (
        recheck_verdict
        if recheck_verdict is not None
        else (state.recheck_verdict if state is not None else None)
    )
    eff_quota = (
        dict(resolved_quota)
        if resolved_quota is not None
        else (
            dict(state.args.quota)
            if state is not None
            else qmt_pool.resolve_quota(None)
        )
    )
    eff_mount_id = (
        state.expected_src_mount_id
        if expected_src_mount_id is UNSET_MOUNT_ID and state is not None
        else expected_src_mount_id
    )

    ctx = _RecoveryContext(
        stg_fd=stg_fd,
        ledger=ledger,
        norm_stg_abs=norm_stg_abs,
        lock_fd=lock_fd,
        norm_src_abs=norm_src_abs,
        src_fd=src_fd,
        recheck_verdict=eff_recheck,
        cur_manifest=cur_manifest,
        last_committed=last_committed,
        state=state,
        expected_src_mount_id=eff_mount_id,
        fd_mount_id_reader=fd_mount_id_reader,
    )

    # Read disk .inflight.json first before consulting inflight_recovery_state
    marker, marker_digest, marker_report = _read_and_validate_inflight_marker(
        stg_fd,
        ctx.cur_manifest,
        ledger=ledger,
        last_committed_manifest=ctx.last_committed,
        norm_stg_abs=norm_stg_abs,
        lock_fd=lock_fd,
        norm_src_abs=norm_src_abs,
        src_fd=src_fd,
        expected_src_mount_id=eff_mount_id,
        fd_mount_id_reader=fd_mount_id_reader,
        recheck_verdict=eff_recheck,
    )
    if marker_report is not None:
        return ctx.cur_manifest, None, set(), marker_report

    try:
        _validate_inflight_recovery_state(ctx.cur_manifest)
    except ManifestInvalidError as exc:
        return ctx.cur_manifest, None, set(), ctx.reject_report(exc)

    rec_state = ctx.cur_manifest.get("inflight_recovery_state")
    if rec_state is None and marker is None:
        return ctx.cur_manifest, None, set(), None

    if rec_state is not None:
        excluded, rep = _replay_inflight_recovery(ctx, rec_state, marker, marker_digest)
        if rep is None and batch_failed_out is not None:
            batch_failed_out.extend(copy.deepcopy(ctx.batch_failed))
        return ctx.cur_manifest, ctx.inflight_recovered, excluded, rep

    assert marker is not None and marker_digest is not None
    excluded, rep = _first_time_inflight_recovery(
        ctx, marker, marker_digest, budget, eff_quota
    )
    if rep is None and batch_failed_out is not None:
        batch_failed_out.extend(copy.deepcopy(ctx.batch_failed))
    return ctx.cur_manifest, ctx.inflight_recovered, excluded, rep


# ── Task 5: Source Index, Reconciliation, Scheduler, D6 Gate & run_fetch ──

_PART_TMP_LEAF_RE = re.compile(r"^.+?\.part\.\d+\.[0-9a-f]{12}\.tmp\Z", re.ASCII)


class _SourceAmbiguousError(ValueError):
    """Internal marker when a stock has >1 source files in the same period."""


def _reconcile_pool_and_failures(
    stg_fd: int,
    manifest: dict,
    *,
    ledger: RunLedger,
    last_committed_manifest: dict,
    norm_stg_abs: str,
    lock_fd: int,
    resolved_quota: Mapping[str, int],
    norm_src_abs: str | None = None,
    src_fd: int | None = None,
    expected_src_mount_id: int | None | object = UNSET_MOUNT_ID,
    fd_mount_id_reader: Callable[[int], int | None] | None = None,
    batch_failed: Sequence[dict] = (),
    inflight_recovered: dict | None = None,
) -> tuple[dict, dict, RunReport | None]:
    """Remove self-proved pooled stocks from ``failures`` and record ``batches`` (D-S4b-4 step 1)."""
    failures = manifest.get("failures", [])
    if not failures:
        return manifest, last_committed_manifest, None

    file_counts: dict[str, int] = {}
    for rec in manifest.get("files", []):
        if isinstance(rec, dict) and isinstance(rec.get("stock_code"), str):
            sc = rec["stock_code"]
            file_counts[sc] = file_counts.get(sc, 0) + 1

    pooled_by_market: dict[str, set[str]] = {}
    for mk in qmt_manifest.MARKETS:
        pooled_by_market[mk] = {
            item["code"]
            for item in manifest.get("pool_order", {}).get(mk, [])
            if isinstance(item, dict) and isinstance(item.get("code"), str)
        }

    reconciled_codes: list[str] = []
    for f in failures:
        if not isinstance(f, dict):
            continue
        code = f.get("stock_code")
        market = f.get("market")
        if (
            isinstance(code, str)
            and isinstance(market, str)
            and market in pooled_by_market
            and code in pooled_by_market[market]
            and file_counts.get(code, 0) == 2
        ):
            reconciled_codes.append(code)

    if not reconciled_codes:
        return manifest, last_committed_manifest, None

    reconciled_set = set(reconciled_codes)
    payload = copy.deepcopy(manifest)
    payload["failures"] = [
        f
        for f in payload.get("failures", [])
        if not (isinstance(f, dict) and f.get("stock_code") in reconciled_set)
    ]

    already_in_batches = {
        c
        for b in payload.get("batches", [])
        if isinstance(b, dict) and isinstance(b.get("added"), list)
        for c in b["added"]
        if isinstance(c, str)
    }
    codes_to_add = [c for c in reconciled_codes if c not in already_in_batches]
    if codes_to_add:
        batches = list(payload.get("batches", []))
        batches.append(_build_reconcile_batch_entry(payload, codes_to_add, resolved_quota))
        payload["batches"] = batches

    committed = _commit_stock_checked(
        stg_fd,
        payload,
        ledger=ledger,
        last_committed_manifest=last_committed_manifest,
        norm_stg_abs=norm_stg_abs,
        lock_fd=lock_fd,
        norm_src_abs=norm_src_abs,
        src_fd=src_fd,
        expected_src_mount_id=expected_src_mount_id,
        fd_mount_id_reader=fd_mount_id_reader,
        batch_failed=batch_failed,
        inflight_recovered=inflight_recovered,
    )
    if isinstance(committed, RunReport):
        return manifest, last_committed_manifest, committed
    return committed, copy.deepcopy(committed), None


def _build_source_index(
    src_fd: int,
    stg_fd: int,
    manifest: dict,
    *,
    ledger: RunLedger,
    last_committed_manifest: dict,
    norm_stg_abs: str,
    lock_fd: int,
    norm_src_abs: str | None = None,
    expected_src_mount_id: int | None | object = UNSET_MOUNT_ID,
    fd_mount_id_reader: Callable[[int], int | None] | None = None,
    recheck_verdict: Literal["passed", "failed"] | None = None,
    batch_failed: Sequence[dict] = (),
    inflight_recovered: dict | None = None,
) -> tuple[dict[tuple[str, str], list[str]], RunReport | None]:
    """Scan fixed source period directories once preserving ``src_fd`` ownership (D-S4b-3)."""
    index: dict[tuple[str, str], list[str]] = {}
    for period_dir, expected_period in zip(PERIOD_DIRS, qmt_manifest.PERIODS):
        try:
            dir_fd, _dir_st = qmt_source_boundary.open_source_confined(
                src_fd,
                period_dir,
                expected_mount_id=expected_src_mount_id,  # type: ignore[arg-type]
                fd_mount_id_reader=fd_mount_id_reader,
                is_dir=True,
            )
        except FileNotFoundError:
            continue
        except MountProbeUnavailableError as exc:
            return {}, _build_run_report(
                status="boundary_lost",
                failure_code="mount_table_unavailable",
                manifest=last_committed_manifest,
                batch_failed=batch_failed,
                inflight_recovered=inflight_recovered,
                diagnostics=_collect_exception_diagnostics(exc),
            )
        except SourceMountCrossedError as exc:
            return {}, _build_run_report(
                status="boundary_lost",
                failure_code="source_mount_crossed",
                manifest=last_committed_manifest,
                batch_failed=batch_failed,
                inflight_recovered=inflight_recovered,
                diagnostics=_collect_exception_diagnostics(exc),
            )
        except PathEscapeError as exc:
            return {}, _report_for_escape(
                exc,
                escape_kind="source_path_escape",
                fallback_rel=period_dir,
                stg_fd=stg_fd,
                ledger=ledger,
                last_committed_manifest=last_committed_manifest,
                manifest=manifest,
                norm_stg_abs=norm_stg_abs,
                lock_fd=lock_fd,
                norm_src_abs=norm_src_abs,
                src_fd=src_fd,
                expected_src_mount_id=expected_src_mount_id,
                fd_mount_id_reader=fd_mount_id_reader,
                recheck_verdict=recheck_verdict,
                batch_failed=batch_failed,
                inflight_recovered=inflight_recovered,
            )
        except OSError as exc:
            return {}, _build_run_report(
                status="os_error",
                manifest=last_committed_manifest,
                batch_failed=batch_failed,
                inflight_recovered=inflight_recovered,
                diagnostics=_collect_exception_diagnostics(exc),
            )

        try:
            pending: BaseException | None = None
            try:
                with os.scandir(dir_fd) as entries:
                    for entry in entries:
                        try:
                            code, _name, period = qmt_normalize.parse_qmt_filename(
                                entry.name
                            )
                        except qmt_normalize.QmtSchemaError:
                            continue
                        if period != expected_period:
                            continue
                        rel = f"{period_dir}/{entry.name}"
                        qmt_fsroot.split_relative_components(rel)
                        index.setdefault((code, period), []).append(rel)
            except BaseException as exc:
                pending = exc
                raise
            finally:
                qmt_fetch._close_or_note(dir_fd, pending)
        except OSError as exc:
            return {}, _build_run_report(
                status="os_error",
                manifest=last_committed_manifest,
                batch_failed=batch_failed,
                inflight_recovered=inflight_recovered,
                diagnostics=_collect_exception_diagnostics(exc),
            )

    for paths in index.values():
        paths.sort()
    return index, None


def _resolve_slot_paths(
    slot: qmt_pool.Slot,
    manifest: dict,
    source_index: Mapping[tuple[str, str], Sequence[str]],
) -> tuple[
    Literal["paths", "missing", "ambiguous"],
    tuple[str, str] | tuple[list[str], list[str]],
]:
    """Resolve ``(rel_1m, rel_daily)`` reusing manifest paths for tracked stocks (D-S4b-3)."""
    by_period: dict[str, dict] = {}
    for rec in manifest.get("files", []):
        if isinstance(rec, dict) and rec.get("stock_code") == slot.code:
            period = rec.get("period")
            if isinstance(period, str):
                by_period[period] = rec
    rec_1m = by_period.get("1m")
    rec_daily = by_period.get("daily")
    if rec_1m is not None and rec_daily is not None:
        return "paths", (rec_1m["relative_path"], rec_daily["relative_path"])

    hits_1m = list(source_index.get((slot.code, "1m"), ()))
    hits_daily = list(source_index.get((slot.code, "daily"), ()))
    if len(hits_1m) > 1 or len(hits_daily) > 1:
        return "ambiguous", (hits_1m, hits_daily)
    if len(hits_1m) == 0 or len(hits_daily) == 0:
        return "missing", (hits_1m, hits_daily)
    return "paths", (hits_1m[0], hits_daily[0])


def _schedule_worklist(
    manifest: dict,
    resolved_quota: Mapping[str, int],
    *,
    excluded_slots: set[tuple[str, int]] | frozenset[tuple[str, int]] = frozenset(),
) -> tuple[list[qmt_pool.Slot], list[qmt_pool.Slot], list[qmt_pool.Slot], dict[str, set[int]]]:
    """Split ``plan_batch`` into Stage 1 retries and Stage 2 slots with reduced-quota deferral."""
    universe = manifest["source_snapshot"]["universe"]
    cursor = manifest["cursor"]
    failures = manifest.get("failures", [])
    raw = qmt_pool.plan_batch(
        universe, cursor, dict(resolved_quota), failures=failures
    )
    filtered = [
        s for s in raw if (s.market, s.universe_idx) not in excluded_slots
    ]

    exhausted_idxs: dict[str, set[int]] = {mk: set() for mk in qmt_manifest.MARKETS}
    for f in failures:
        if (
            isinstance(f, dict)
            and isinstance(f.get("market"), str)
            and f["market"] in exhausted_idxs
            and _is_nonbool_int(f.get("universe_idx"))
            and _is_nonbool_int(f.get("attempts"))
            and f["attempts"] >= qmt_pool.RETRY_LIMIT
        ):
            exhausted_idxs[f["market"]].add(f["universe_idx"])

    stage1 = [s for s in filtered if s.universe_idx < cursor[s.market]]
    stage2_dispatchable: list[qmt_pool.Slot] = []
    deferred: list[qmt_pool.Slot] = []

    for mk in qmt_manifest.MARKETS:
        stage2_mk = sorted(
            (s for s in filtered if s.market == mk and s.universe_idx >= cursor[mk]),
            key=lambda s: s.universe_idx,
        )
        sim_cur = cursor[mk]
        for idx_pos, slot in enumerate(stage2_mk):
            if slot.universe_idx > sim_cur and any(
                j not in exhausted_idxs[mk] for j in range(sim_cur, slot.universe_idx)
            ):
                deferred.extend(stage2_mk[idx_pos:])
                break
            stage2_dispatchable.append(slot)
            sim_cur = max(sim_cur, slot.universe_idx + 1)

    return stage1, stage2_dispatchable, deferred, exhausted_idxs


def _check_revisited_fatal_path(
    src_fd: int,
    stg_fd: int,
    ledger: RunLedger,
    *,
    expected_src_mount_id: int | None | object = UNSET_MOUNT_ID,
    fd_mount_id_reader: Callable[[int], int | None] | None = None,
) -> bool:
    """Evaluate O2-F7 default-False ``revisited_fatal_path`` truth table (D-S4b-4 step 4)."""
    fatal = ledger.lifecycle.get("fetch_fatal_error")
    if fatal is None:
        return False

    fatal_kind = fatal["kind"]
    relpath = fatal["relative_path"]
    comps = qmt_fsroot.split_relative_components(relpath)
    leaf = comps[-1]

    if fatal_kind == "source_path_escape":
        is_dir_target = leaf in PERIOD_DIRS
        try:
            fd, st = qmt_source_boundary.open_source_confined(
                src_fd,
                relpath,
                expected_mount_id=expected_src_mount_id,  # type: ignore[arg-type]
                fd_mount_id_reader=fd_mount_id_reader,
                is_dir=is_dir_target,
            )
        except (FileNotFoundError, NotARegularFileError, IsADirectoryError):
            return False
        except PathEscapeError as exc:
            if getattr(exc, "escape_kind", None) is None:
                exc.escape_kind = "source_path_escape"
            raise
        qmt_fetch._close_or_note(fd, None)
        if is_dir_target:
            return stat.S_ISDIR(st.st_mode)
        return stat.S_ISREG(st.st_mode)

    root_fd = stg_fd
    cur_fd = root_fd
    opened: list[int] = []
    pending: BaseException | None = None
    try:
        for d in comps[:-1]:
            try:
                nxt = os.open(
                    d,
                    os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW,
                    dir_fd=cur_fd,
                )
            except FileNotFoundError:
                return False
            except OSError as exc:
                if exc.errno in (errno.ELOOP, errno.ENOTDIR):
                    pe = PathEscapeError(
                        relative_path=relpath, component=d, errno=exc.errno
                    )
                    pe.escape_kind = fatal_kind
                    raise pe from exc
                raise
            opened.append(nxt)
            cur_fd = nxt

        leaf = comps[-1]
        if leaf in PERIOD_DIRS:
            try:
                leaf_fd = os.open(
                    leaf,
                    os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW,
                    dir_fd=cur_fd,
                )
            except FileNotFoundError:
                return False
            except OSError as exc:
                if exc.errno in (errno.ELOOP, errno.ENOTDIR):
                    pe = PathEscapeError(
                        relative_path=relpath, component=leaf, errno=exc.errno
                    )
                    pe.escape_kind = fatal_kind
                    raise pe from exc
                raise
            qmt_fetch._close_or_note(leaf_fd, None)
            return True

        try:
            st = os.stat(leaf, dir_fd=cur_fd, follow_symlinks=False)
        except FileNotFoundError:
            is_approved_transient = fatal_kind == "staging_path_escape" and (
                relpath == qmt_fetch.INFLIGHT
                or leaf.endswith(qmt_fetch.PART)
                or _PART_TMP_LEAF_RE.match(leaf) is not None
            )
            return is_approved_transient

        if stat.S_ISLNK(st.st_mode):
            pe = PathEscapeError(
                relative_path=relpath, component=leaf, errno=errno.ELOOP
            )
            pe.escape_kind = fatal_kind
            raise pe
        if stat.S_ISREG(st.st_mode):
            return True
        return False
    except BaseException as exc:
        pending = exc
        raise
    finally:
        _close_fds_or_note(list(reversed(opened)), pending)


def _handle_copy_stock_exception(
    exc: BaseException,
    *,
    slot: qmt_pool.Slot,
    src_fd: int,
    stg_fd: int,
    lock_fd: int,
    args: _ValidatedRunArgs,
    ledger: RunLedger,
    manifest: dict,
    last_committed_manifest: dict,
    pre_call_digest: str,
    recheck_verdict: Literal["passed", "failed"] | None,
    batch_added: Sequence[str],
    batch_skipped: Sequence[str],
    batch_failed: Sequence[dict],
    inflight_recovered: dict | None,
    expected_src_mount_id: int | None | object = UNSET_MOUNT_ID,
    fd_mount_id_reader: Callable[[int], int | None] | None = None,
) -> tuple[Literal["halt"], RunReport] | tuple[Literal["continue"], dict, dict, dict]:
    """Route ``copy_stock`` exceptions in priority order: staging_escape > boundary > source_escape > D6 > 3."""
    diag = _collect_exception_diagnostics(exc)
    staging_escape = next(
        ((pe, k) for pe, k in diag.escapes if k == "staging_path_escape"), None
    )

    def _finalize_selected_escape(
        selected_pe: PathEscapeError, selected_kind: str
    ) -> RunReport:
        target_manifest = last_committed_manifest
        extra_notes_s1: list[str] = []
        if ledger.digest != pre_call_digest:
            reread_result, reread_exc = _single_reread_manifest(stg_fd)
            if reread_result is not None and reread_result[1] == ledger.digest:
                target_manifest = copy.deepcopy(reread_result[0])
            elif reread_exc is not None:
                extra_notes_s1.append(
                    f"reread_error={type(reread_exc).__name__}: {reread_exc}"
                )
        comp = (
            selected_pe.component
            or selected_pe.relative_path.rsplit("/", 1)[-1]
            or selected_pe.relative_path
        )
        return _finalize_run(
            stg_fd,
            target_manifest,
            outcome=qmt_manifest.escape_stop(
                kind=selected_kind,
                relative_path=selected_pe.relative_path,
                component=comp,
                errno=_escape_errno_name(selected_pe.errno),
            ),
            ledger=ledger,
            norm_stg_abs=args.norm_stg_abs,
            lock_fd=lock_fd,
            norm_src_abs=args.norm_src_abs,
            src_fd=src_fd,
            expected_src_mount_id=expected_src_mount_id,
            fd_mount_id_reader=fd_mount_id_reader,
            recheck_verdict=recheck_verdict,
            batch_added=batch_added,
            batch_skipped=batch_skipped,
            batch_failed=batch_failed,
            inflight_recovered=inflight_recovered,
            primary_exc=exc,
            current_escape=diag.current_escape,
            extra_notes=extra_notes_s1,
        )

    # Step 1a: staging_path_escape takes precedence over everything else
    if staging_escape is not None:
        return "halt", _finalize_selected_escape(*staging_escape)

    # Step 1b: Boundary / lock / mount loss takes precedence over source_path_escape
    if diag.has_boundary_error:
        report_manifest = last_committed_manifest
        extra_notes: list[str] = []
        excs: list[BaseException] = [exc]
        if ledger.digest != pre_call_digest:
            reread_result, reread_exc = _single_reread_manifest(stg_fd)
            if reread_exc is not None:
                excs.append(reread_exc)
                extra_notes.append(
                    f"reread_error={type(reread_exc).__name__}: {reread_exc}"
                )
                extra_notes.append(
                    "commit_durability=durable_at_ledger_digest; disk_state=unverified"
                )
            elif reread_result is None:
                extra_notes.append("reread_manifest_missing=true")
                extra_notes.append(
                    "commit_durability=durable_at_ledger_digest; disk_state=unverified"
                )
            elif reread_result[1] == ledger.digest:
                report_manifest = reread_result[0]
                extra_notes.append(
                    "commit_durability=durable_at_ledger_digest; disk_matches_ledger=true"
                )
            else:
                extra_notes.append(
                    "commit_durability=durable_at_ledger_digest; disk_state=diverged_from_ledger"
                )
        merged_boundary_diag = _collect_diagnostics_many(excs)
        return "halt", _build_run_report(
            status="boundary_lost",
            failure_code=_copy_stock_boundary_failure_code(merged_boundary_diag),
            manifest=report_manifest,
            batch_added=batch_added,
            batch_skipped=batch_skipped,
            batch_failed=batch_failed,
            inflight_recovered=inflight_recovered,
            diagnostics=merged_boundary_diag,
            extra_notes=extra_notes,
        )

    # Step 1c: Remaining escape scan (source_path_escape)
    if diag.escapes:
        return "halt", _finalize_selected_escape(*diag.escapes[0])

    # Step 2: D6 position gate (bypassed only on proven pre-write InflightMarkerTooLargeError)
    is_prewrite_marker_too_large = ledger.digest == pre_call_digest and (
        isinstance(exc, qmt_fetch.InflightMarkerTooLargeError)
        or (
            isinstance(exc, qmt_fetch.RollbackIncomplete)
            and isinstance(exc.original, qmt_fetch.InflightMarkerTooLargeError)
        )
    )
    if not is_prewrite_marker_too_large:
        probe, probe_exc = qmt_fetch.probe_inflight_marker(stg_fd)
        if probe != "absent" or ledger.digest != pre_call_digest:
            reread_result, reread_exc = _single_reread_manifest(stg_fd)
            d6_notes: list[str] = []
            if probe_exc is not None:
                _tag_manifest_escape(probe_exc, rel=qmt_fetch.INFLIGHT)
                d6_notes.append(
                    f"inflight_probe_error={type(probe_exc).__name__}: {probe_exc}"
                )
            if reread_exc is not None:
                _tag_manifest_escape(reread_exc, rel=MANIFEST_NAME)
                d6_notes.append(
                    f"reread_error={type(reread_exc).__name__}: {reread_exc}"
                )
            elif reread_result is None:
                d6_notes.append("reread_manifest_missing=true")

            if ledger.digest == pre_call_digest:
                marker_state = "pending" if probe == "present" else "probe_unavailable"
                default_status = "post_marker_error"
                if reread_result is not None and reread_exc is None:
                    if reread_result[1] == pre_call_digest:
                        d6_manifest = last_committed_manifest
                        durability_note = (
                            "manifest_changed=false; "
                            f"manifest_durability=pre_commit_or_unchanged; marker_cleanup={marker_state}"
                        )
                    else:
                        d6_manifest = reread_result[0]
                        durability_note = (
                            "manifest_changed=true; "
                            f"manifest_durability=uncertain; marker_cleanup={marker_state}"
                        )
                else:
                    d6_manifest = last_committed_manifest
                    durability_note = (
                        "disk_state=unverified; "
                        f"manifest_durability=uncertain; marker_cleanup={marker_state}"
                    )
            else:
                if probe == "present":
                    marker_state = "failed_marker_retained"
                    default_status = "post_marker_error"
                elif probe == "probe_error":
                    marker_state = "probe_unavailable"
                    default_status = "post_marker_error"
                else:
                    marker_state = "unlinked_dir_sync_uncertain"
                    default_status = "post_commit_cleanup_error"

                if reread_result is not None and reread_exc is None:
                    if reread_result[1] == ledger.digest:
                        d6_manifest = reread_result[0]
                        durability_note = (
                            "commit_durability=durable_at_ledger_digest; "
                            f"disk_matches_ledger=true; marker_cleanup={marker_state}"
                        )
                    else:
                        d6_manifest = last_committed_manifest
                        durability_note = (
                            "commit_durability=durable_at_ledger_digest; "
                            f"disk_state=diverged_from_ledger; marker_cleanup={marker_state}"
                        )
                else:
                    d6_manifest = last_committed_manifest
                    durability_note = (
                        "commit_durability=durable_at_ledger_digest; "
                        f"disk_state=unverified; marker_cleanup={marker_state}"
                    )

            d6_notes.append(durability_note)
            merged_diag = _collect_diagnostics_many(
                [e for e in (exc, probe_exc, reread_exc) if e is not None]
            )
            status = (
                merged_diag.current_escape["kind"]
                if merged_diag.current_escape is not None
                else default_status
            )
            return "halt", _build_run_report(
                status=status,
                manifest=d6_manifest,
                current_escape=merged_diag.current_escape,
                batch_added=batch_added,
                batch_skipped=batch_skipped,
                batch_failed=batch_failed,
                inflight_recovered=inflight_recovered,
                diagnostics=merged_diag,
                extra_notes=d6_notes,
            )

    # Step 3: Confirmed pre-marker failure routing
    if isinstance(exc, qmt_fetch.StockCopyFailed):
        in_pool = any(
            isinstance(item, dict) and item.get("code") == slot.code
            for mk in qmt_manifest.MARKETS
            for item in manifest.get("pool_order", {}).get(mk, [])
        )
        in_files = any(
            isinstance(f, dict) and f.get("stock_code") == slot.code
            for f in manifest.get("files", [])
        )
        if in_pool or in_files:
            status_2a = (
                "tracked_target_corrupted"
                if exc.reason == "untracked_target_file"
                else "tracked_target_repair_failed"
            )
            return "halt", _build_run_report(
                status=status_2a,
                manifest=last_committed_manifest,
                batch_added=batch_added,
                batch_skipped=batch_skipped,
                batch_failed=batch_failed,
                inflight_recovered=inflight_recovered,
                diagnostics=diag,
            )

        fail_payload = copy.deepcopy(manifest)
        new_failures, f_entry = _upsert_failure_entry(
            fail_payload.get("failures", []),
            code=slot.code,
            market=slot.market,
            universe_idx=slot.universe_idx,
            reason=exc.reason,
        )
        fail_payload["failures"] = new_failures
        fail_payload["cursor"][slot.market] = max(
            fail_payload["cursor"][slot.market], slot.universe_idx + 1
        )
        committed_fail = _commit_stock_checked(
            stg_fd,
            fail_payload,
            ledger=ledger,
            last_committed_manifest=last_committed_manifest,
            norm_stg_abs=args.norm_stg_abs,
            lock_fd=lock_fd,
            norm_src_abs=args.norm_src_abs,
            src_fd=src_fd,
            expected_src_mount_id=expected_src_mount_id,
            fd_mount_id_reader=fd_mount_id_reader,
            batch_added=batch_added,
            batch_skipped=batch_skipped,
            batch_failed=batch_failed,
            inflight_recovered=inflight_recovered,
        )
        if isinstance(committed_fail, RunReport):
            return "halt", committed_fail
        return "continue", committed_fail, copy.deepcopy(committed_fail), f_entry

    if isinstance(exc, qmt_fetch.SourceChangedMidRun):
        return "halt", _build_run_report(
            status="source_changed_mid_run",
            manifest=last_committed_manifest,
            batch_added=batch_added,
            batch_skipped=batch_skipped,
            batch_failed=batch_failed,
            inflight_recovered=inflight_recovered,
            diagnostics=diag,
        )

    if isinstance(exc, qmt_fetch.MaxBytesExhausted):
        if diag.rollback_errors:
            return "halt", _build_run_report(
                status="rollback_incomplete",
                manifest=last_committed_manifest,
                batch_added=batch_added,
                batch_skipped=batch_skipped,
                batch_failed=batch_failed,
                inflight_recovered=inflight_recovered,
                diagnostics=diag,
            )
        return "halt", _finalize_run(
            stg_fd,
            last_committed_manifest,
            outcome=qmt_manifest.max_bytes_stop(),
            ledger=ledger,
            norm_stg_abs=args.norm_stg_abs,
            lock_fd=lock_fd,
            norm_src_abs=args.norm_src_abs,
            src_fd=src_fd,
            expected_src_mount_id=expected_src_mount_id,
            fd_mount_id_reader=fd_mount_id_reader,
            recheck_verdict=recheck_verdict,
            batch_added=batch_added,
            batch_skipped=batch_skipped,
            batch_failed=batch_failed,
            inflight_recovered=inflight_recovered,
            primary_exc=exc,
        )

    if isinstance(exc, qmt_fetch.RollbackIncomplete):
        return "halt", _build_run_report(
            status="rollback_incomplete",
            manifest=last_committed_manifest,
            batch_added=batch_added,
            batch_skipped=batch_skipped,
            batch_failed=batch_failed,
            inflight_recovered=inflight_recovered,
            diagnostics=diag,
        )

    if isinstance(exc, (qmt_fetch.InflightMarkerTooLargeError, ValueError)):
        return "halt", _build_run_report(
            status="startup_rejected",
            failure_code=(
                "inflight_invalid"
                if isinstance(exc, qmt_fetch.InflightMarkerTooLargeError)
                else None
            ),
            manifest=last_committed_manifest,
            batch_added=batch_added,
            batch_skipped=batch_skipped,
            batch_failed=batch_failed,
            inflight_recovered=inflight_recovered,
            diagnostics=diag,
        )

    if isinstance(exc, OSError):
        return "halt", _build_run_report(
            status="os_error",
            manifest=last_committed_manifest,
            batch_added=batch_added,
            batch_skipped=batch_skipped,
            batch_failed=batch_failed,
            inflight_recovered=inflight_recovered,
            diagnostics=diag,
        )

    raise exc


def _verify_source_file_list(
    src_fd: int,
    stg_fd: int,
    lock_fd: int,
    args: _ValidatedRunArgs,
    manifest: dict,
    last_committed_manifest: dict,
    *,
    file_records: Sequence[tuple[str, int, str]],
    expected_src_mount_id: int | None | object,
    fd_mount_id_reader: Callable[[int], int | None] | None,
    ledger: RunLedger,
    check_pass_boundary: bool,
    recheck_verdict: Literal["passed", "failed"] | None = None,
    batch_added: Sequence[str] = (),
    batch_skipped: Sequence[str] = (),
    batch_failed: Sequence[dict] = (),
    inflight_recovered: dict | None = None,
) -> tuple[tuple[str, str] | None, RunReport | None]:
    """Run one confined source verification pass over ``file_records``."""

    def _outer_boundary_report(exc: BaseException) -> RunReport:
        return _build_run_report(
            status="boundary_lost",
            failure_code=_outer_boundary_failure_code(exc),
            manifest=last_committed_manifest,
            batch_added=batch_added,
            batch_skipped=batch_skipped,
            batch_failed=batch_failed,
            inflight_recovered=inflight_recovered,
            diagnostics=_collect_exception_diagnostics(exc),
        )

    if check_pass_boundary:
        try:
            _assert_boundary(
                args.norm_stg_abs,
                stg_fd,
                lock_fd,
                norm_src_abs=args.norm_src_abs,
                src_fd=src_fd,
                expected_src_mount_id=expected_src_mount_id,
                fd_mount_id_reader=fd_mount_id_reader,
            )
        except (LockDisciplineError, BoundaryError, OSError) as exc:
            return None, _outer_boundary_report(exc)

    observed_members: list[tuple[str, str]] = []
    for relpath, exp_bytes, exp_sha in file_records:
        try:
            _assert_boundary(
                args.norm_stg_abs,
                stg_fd,
                lock_fd,
                norm_src_abs=args.norm_src_abs,
                src_fd=src_fd,
                expected_src_mount_id=expected_src_mount_id,
                fd_mount_id_reader=fd_mount_id_reader,
            )
        except (LockDisciplineError, BoundaryError, OSError) as exc:
            return None, _outer_boundary_report(exc)

        try:
            actual_sha = _verify_confined_source_file(
                src_fd,
                relpath,
                expected_mount_id=expected_src_mount_id,
                fd_mount_id_reader=fd_mount_id_reader,
                expected_bytes=exp_bytes,
                expected_sha256=exp_sha,
            )
        except MountProbeUnavailableError as exc:
            return None, _build_run_report(
                status="boundary_lost",
                failure_code="mount_table_unavailable",
                manifest=last_committed_manifest,
                batch_added=batch_added,
                batch_skipped=batch_skipped,
                batch_failed=batch_failed,
                inflight_recovered=inflight_recovered,
                diagnostics=_collect_exception_diagnostics(exc),
            )
        except SourceMountCrossedError as exc:
            return None, _build_run_report(
                status="boundary_lost",
                failure_code="source_mount_crossed",
                manifest=last_committed_manifest,
                batch_added=batch_added,
                batch_skipped=batch_skipped,
                batch_failed=batch_failed,
                inflight_recovered=inflight_recovered,
                diagnostics=_collect_exception_diagnostics(exc),
            )
        except PathEscapeError as exc:
            return None, _report_for_escape(
                exc,
                escape_kind="source_path_escape",
                fallback_rel=relpath,
                stg_fd=stg_fd,
                ledger=ledger,
                last_committed_manifest=last_committed_manifest,
                manifest=manifest,
                norm_stg_abs=args.norm_stg_abs,
                lock_fd=lock_fd,
                norm_src_abs=args.norm_src_abs,
                src_fd=src_fd,
                expected_src_mount_id=expected_src_mount_id,
                fd_mount_id_reader=fd_mount_id_reader,
                recheck_verdict=recheck_verdict,
                batch_added=batch_added,
                batch_skipped=batch_skipped,
                batch_failed=batch_failed,
                inflight_recovered=inflight_recovered,
            )
        except FileNotFoundError as exc:
            return None, _build_run_report(
                status="source_file_vanished",
                manifest=last_committed_manifest,
                batch_added=batch_added,
                batch_skipped=batch_skipped,
                batch_failed=batch_failed,
                inflight_recovered=inflight_recovered,
                diagnostics=_collect_exception_diagnostics(exc),
            )
        except (NotARegularFileError, IsADirectoryError, _FileVerifyMismatch) as exc:
            return None, _build_run_report(
                status="source_verification_failed",
                manifest=last_committed_manifest,
                batch_added=batch_added,
                batch_skipped=batch_skipped,
                batch_failed=batch_failed,
                inflight_recovered=inflight_recovered,
                diagnostics=_collect_exception_diagnostics(exc),
            )
        except OSError as exc:
            return None, _build_run_report(
                status="os_error",
                manifest=last_committed_manifest,
                batch_added=batch_added,
                batch_skipped=batch_skipped,
                batch_failed=batch_failed,
                inflight_recovered=inflight_recovered,
                diagnostics=_collect_exception_diagnostics(exc),
            )

        observed_members.append((relpath, actual_sha))

    if check_pass_boundary:
        try:
            _assert_boundary(
                args.norm_stg_abs,
                stg_fd,
                lock_fd,
                norm_src_abs=args.norm_src_abs,
                src_fd=src_fd,
                expected_src_mount_id=expected_src_mount_id,
                fd_mount_id_reader=fd_mount_id_reader,
            )
        except (LockDisciplineError, BoundaryError, OSError) as exc:
            return None, _outer_boundary_report(exc)

    return (qmt_manifest.aggregate_sha256(observed_members), _utc_iso_now()), None


def _run_fetch_impl(
    src_fd: int,
    stg_fd: int,
    *,
    lock_fd: int,
    stg_abs_path: str,
    seed: str,
    source_mount: Mapping[str, object],
    quota: Mapping[str, int] | None = None,
    max_bytes: int | None = DEFAULT_MAX_BYTES,
    skip_existing_verify: bool = False,
    src_abs_path: str | None = None,
    snapshot_gmt_token: str | None = None,
    confirm_no_export_window: bool = False,
    mount_proof: SourceMountProof | None = None,
    expected_mode: Literal["baseline", "comparison"] | None = None,
    expected_manifest_digest: str | None = None,
    expected_export_log_sha256: str | None = None,
    _fd_mount_id_reader: Callable[[int], int | None] | None = None,
    _allow_test_proof: bool = False,
) -> RunReport:
    """Execute full S4b/S5 fetch orchestration from boundary gate to finalization."""
    args = _validate_scalar_run_args(
        src_fd,
        stg_fd,
        lock_fd=lock_fd,
        stg_abs_path=stg_abs_path,
        seed=seed,
        source_mount=source_mount,
        quota=quota,
        max_bytes=max_bytes,
        skip_existing_verify=skip_existing_verify,
        src_abs_path=src_abs_path,
        snapshot_gmt_token=snapshot_gmt_token,
        confirm_no_export_window=confirm_no_export_window,
        mount_proof=mount_proof,
        expected_mode=expected_mode,
        expected_manifest_digest=expected_manifest_digest,
        expected_export_log_sha256=expected_export_log_sha256,
    )

    state: _StartupState | None = None
    last_committed_manifest: dict | None = None
    batch_added: list[str] = []
    batch_skipped: list[str] = []
    batch_failed: list[dict] = []
    inflight_recovered: dict | None = None

    try:
        expected_src_mount_id, proof_report = _verify_startup_mount_proof(
            src_fd,
            args,
            fd_mount_id_reader=_fd_mount_id_reader,
            allow_test_proof=_allow_test_proof,
        )
        if proof_report is not None:
            return proof_report

        startup_res = _run_startup(
            src_fd,
            stg_fd,
            lock_fd=lock_fd,
            stg_abs_path=stg_abs_path,
            seed=seed,
            source_mount=source_mount,
            quota=quota,
            max_bytes=max_bytes,
            skip_existing_verify=skip_existing_verify,
            src_abs_path=src_abs_path,
            snapshot_gmt_token=snapshot_gmt_token,
            confirm_no_export_window=confirm_no_export_window,
            mount_proof=mount_proof,
            expected_mode=expected_mode,
            expected_manifest_digest=expected_manifest_digest,
            expected_export_log_sha256=expected_export_log_sha256,
            _validated_args=args,
            _pinned_src_mount_id=expected_src_mount_id,
            _fd_mount_id_reader=_fd_mount_id_reader,
            _allow_test_proof=_allow_test_proof,
        )
        if isinstance(startup_res, RunReport):
            return startup_res
        state = startup_res
        expected_src_mount_id = state.expected_src_mount_id
        manifest = state.manifest
        last_committed_manifest = state.last_committed_manifest
        ledger = state.ledger
        budget = state.budget

        if state.resumed and not args.skip_existing_verify and manifest["files"]:
            pre_records = [
                (rec["relative_path"], rec["bytes"], rec["sha256"])
                for rec in manifest["files"]
            ]
            _pre_res, pre_report = _verify_source_file_list(
                src_fd,
                stg_fd,
                lock_fd,
                args,
                manifest,
                last_committed_manifest,
                file_records=pre_records,
                expected_src_mount_id=expected_src_mount_id,
                fd_mount_id_reader=_fd_mount_id_reader,
                ledger=ledger,
                check_pass_boundary=False,
                recheck_verdict=state.recheck_verdict,
                batch_added=batch_added,
                batch_skipped=batch_skipped,
                batch_failed=batch_failed,
                inflight_recovered=inflight_recovered,
            )
            if pre_report is not None:
                return pre_report

        recovered_manifest, inflight_recovered, excluded_slots, rec_report = (
            _recover_inflight(
                stg_fd,
                manifest,
                ledger=ledger,
                budget=budget,
                norm_stg_abs=args.norm_stg_abs,
                lock_fd=lock_fd,
                norm_src_abs=args.norm_src_abs,
                src_fd=src_fd,
                expected_src_mount_id=expected_src_mount_id,
                fd_mount_id_reader=_fd_mount_id_reader,
                last_committed_manifest=last_committed_manifest,
                recheck_verdict=state.recheck_verdict,
                resolved_quota=args.quota,
                state=state,
                batch_failed_out=batch_failed,
            )
        )
        if rec_report is not None:
            return rec_report
        manifest = recovered_manifest
        last_committed_manifest = state.last_committed_manifest

        manifest, last_committed_manifest, reconcile_report = (
            _reconcile_pool_and_failures(
                stg_fd,
                manifest,
                ledger=ledger,
                last_committed_manifest=last_committed_manifest,
                norm_stg_abs=args.norm_stg_abs,
                lock_fd=lock_fd,
                resolved_quota=args.quota,
                norm_src_abs=args.norm_src_abs,
                src_fd=src_fd,
                expected_src_mount_id=expected_src_mount_id,
                fd_mount_id_reader=_fd_mount_id_reader,
                batch_failed=batch_failed,
                inflight_recovered=inflight_recovered,
            )
        )
        if reconcile_report is not None:
            return reconcile_report
        state.manifest = manifest
        state.last_committed_manifest = last_committed_manifest

        source_index, index_report = _build_source_index(
            src_fd,
            stg_fd,
            manifest,
            ledger=ledger,
            last_committed_manifest=last_committed_manifest,
            norm_stg_abs=args.norm_stg_abs,
            lock_fd=lock_fd,
            norm_src_abs=args.norm_src_abs,
            expected_src_mount_id=expected_src_mount_id,
            fd_mount_id_reader=_fd_mount_id_reader,
            recheck_verdict=state.recheck_verdict,
            batch_failed=batch_failed,
            inflight_recovered=inflight_recovered,
        )
        if index_report is not None:
            return index_report

        stage1_slots, stage2_slots, _deferred_slots, exhausted_idxs = (
            _schedule_worklist(manifest, args.quota, excluded_slots=excluded_slots)
        )
        executable_worklist = [*stage1_slots, *stage2_slots]

        if executable_worklist and args.max_bytes is not None and budget.used > args.max_bytes:
            return _finalize_run(
                stg_fd,
                last_committed_manifest,
                outcome=qmt_manifest.max_bytes_stop(),
                ledger=ledger,
                norm_stg_abs=args.norm_stg_abs,
                lock_fd=lock_fd,
                norm_src_abs=args.norm_src_abs,
                src_fd=src_fd,
                expected_src_mount_id=expected_src_mount_id,
                fd_mount_id_reader=_fd_mount_id_reader,
                recheck_verdict=state.recheck_verdict,
                batch_added=batch_added,
                batch_skipped=batch_skipped,
                batch_failed=batch_failed,
                inflight_recovered=inflight_recovered,
            )

        def _checkpoint_cb(_stage: str) -> None:
            _assert_boundary(
                args.norm_stg_abs,
                stg_fd,
                lock_fd,
                norm_src_abs=args.norm_src_abs,
                src_fd=src_fd,
                expected_src_mount_id=expected_src_mount_id,
                fd_mount_id_reader=_fd_mount_id_reader,
                wrap_oserror=True,
            )

        deferred_markets: set[str] = set()
        for slot in executable_worklist:
            is_stage2 = slot.universe_idx >= manifest["cursor"][slot.market]
            if is_stage2:
                if slot.market in deferred_markets:
                    continue
                cur_mk = manifest["cursor"][slot.market]
                if slot.universe_idx > cur_mk and any(
                    j not in exhausted_idxs[slot.market]
                    for j in range(cur_mk, slot.universe_idx)
                ):
                    deferred_markets.add(slot.market)
                    continue

            resolved_kind, resolved_val = _resolve_slot_paths(
                slot, manifest, source_index
            )
            if resolved_kind == "ambiguous":
                err_amb = _SourceAmbiguousError(
                    f"源目录中 {slot.code!r} 同一周期存在多个文件：{resolved_val!r}"
                )
                return _build_run_report(
                    status="source_ambiguous",
                    manifest=last_committed_manifest,
                    batch_added=batch_added,
                    batch_skipped=batch_skipped,
                    batch_failed=batch_failed,
                    inflight_recovered=inflight_recovered,
                    diagnostics=_collect_exception_diagnostics(err_amb),
                )
            if resolved_kind == "missing":
                miss_payload = copy.deepcopy(manifest)
                new_failures, f_entry = _upsert_failure_entry(
                    miss_payload.get("failures", []),
                    code=slot.code,
                    market=slot.market,
                    universe_idx=slot.universe_idx,
                    reason="fetch_missing_file",
                )
                miss_payload["failures"] = new_failures
                miss_payload["cursor"][slot.market] = max(
                    miss_payload["cursor"][slot.market], slot.universe_idx + 1
                )
                committed_miss = _commit_stock_checked(
                    stg_fd,
                    miss_payload,
                    ledger=ledger,
                    last_committed_manifest=last_committed_manifest,
                    norm_stg_abs=args.norm_stg_abs,
                    lock_fd=lock_fd,
                    norm_src_abs=args.norm_src_abs,
                    src_fd=src_fd,
                    expected_src_mount_id=expected_src_mount_id,
                    fd_mount_id_reader=_fd_mount_id_reader,
                    batch_added=batch_added,
                    batch_skipped=batch_skipped,
                    batch_failed=batch_failed,
                    inflight_recovered=inflight_recovered,
                )
                if isinstance(committed_miss, RunReport):
                    return committed_miss
                manifest = committed_miss
                last_committed_manifest = copy.deepcopy(committed_miss)
                state.manifest = manifest
                state.last_committed_manifest = last_committed_manifest
                batch_failed.append(copy.deepcopy(f_entry))
                continue

            rel_1m, rel_daily = resolved_val  # type: ignore[misc]
            boundary_rep = _assert_boundary_or_report(
                args.norm_stg_abs,
                stg_fd,
                lock_fd,
                norm_src_abs=args.norm_src_abs,
                src_fd=src_fd,
                expected_src_mount_id=expected_src_mount_id,
                fd_mount_id_reader=_fd_mount_id_reader,
                manifest=last_committed_manifest,
                batch_added=batch_added,
                batch_skipped=batch_skipped,
                batch_failed=batch_failed,
                inflight_recovered=inflight_recovered,
            )
            if boundary_rep is not None:
                return boundary_rep

            pre_call_digest = ledger.digest
            was_in_pool = any(
                isinstance(item, dict) and item.get("code") == slot.code
                for item in manifest["pool_order"][slot.market]
            )
            call_manifest = copy.deepcopy(manifest)

            def _prepare_commit(
                new_manifest: dict,
                newly_pooled: bool,
                *,
                _code: str = slot.code,
            ) -> dict:
                out = copy.deepcopy(new_manifest)
                if newly_pooled:
                    batches = list(out.get("batches", []))
                    batches.append(
                        {
                            "seed": args.seed,
                            "quota": dict(args.quota),
                            "added": [_code],
                        }
                    )
                    out["batches"] = batches
                failures_cur = out.get("failures")
                if isinstance(failures_cur, list) and any(
                    isinstance(f, dict) and f.get("stock_code") == _code
                    for f in failures_cur
                ):
                    out["failures"] = [
                        f
                        for f in failures_cur
                        if not (isinstance(f, dict) and f.get("stock_code") == _code)
                    ]
                return out

            try:
                copy_status, copy_manifest = qmt_fetch.copy_stock(
                    src_fd,
                    stg_fd,
                    slot,
                    rel_1m,
                    rel_daily,
                    call_manifest,
                    ledger=ledger,
                    budget=budget,
                    checkpoint=_checkpoint_cb,
                    prepare_commit=_prepare_commit,
                    expected_src_mount_id=expected_src_mount_id,  # type: ignore[arg-type]
                    _fd_mount_id_reader=_fd_mount_id_reader,
                )
            except Exception as exc:
                outcome_res = _handle_copy_stock_exception(
                    exc,
                    slot=slot,
                    src_fd=src_fd,
                    stg_fd=stg_fd,
                    lock_fd=lock_fd,
                    args=args,
                    ledger=ledger,
                    manifest=manifest,
                    last_committed_manifest=last_committed_manifest,
                    pre_call_digest=pre_call_digest,
                    recheck_verdict=state.recheck_verdict,
                    batch_added=batch_added,
                    batch_skipped=batch_skipped,
                    batch_failed=batch_failed,
                    inflight_recovered=inflight_recovered,
                    expected_src_mount_id=expected_src_mount_id,
                    fd_mount_id_reader=_fd_mount_id_reader,
                )
                if outcome_res[0] == "halt":
                    return outcome_res[1]
                _, manifest, last_committed_manifest, f_entry = outcome_res
                state.manifest = manifest
                state.last_committed_manifest = last_committed_manifest
                batch_failed.append(copy.deepcopy(f_entry))
                continue

            if copy_status == "committed":
                manifest = copy_manifest
                last_committed_manifest = copy.deepcopy(copy_manifest)
                state.manifest = manifest
                state.last_committed_manifest = last_committed_manifest
                now_in_pool = any(
                    isinstance(item, dict) and item.get("code") == slot.code
                    for item in manifest["pool_order"][slot.market]
                )
                if (not was_in_pool) and now_in_pool:
                    batch_added.append(slot.code)
            else:
                manifest = copy.deepcopy(last_committed_manifest)
                state.manifest = manifest
                batch_skipped.append(slot.code)
                if slot.universe_idx >= manifest["cursor"][slot.market]:
                    skip_payload = copy.deepcopy(manifest)
                    skip_payload["cursor"][slot.market] = max(
                        skip_payload["cursor"][slot.market], slot.universe_idx + 1
                    )
                    committed_skip = _commit_stock_checked(
                        stg_fd,
                        skip_payload,
                        ledger=ledger,
                        last_committed_manifest=last_committed_manifest,
                        norm_stg_abs=args.norm_stg_abs,
                        lock_fd=lock_fd,
                        norm_src_abs=args.norm_src_abs,
                        src_fd=src_fd,
                        expected_src_mount_id=expected_src_mount_id,
                        fd_mount_id_reader=_fd_mount_id_reader,
                        batch_added=batch_added,
                        batch_skipped=batch_skipped,
                        batch_failed=batch_failed,
                        inflight_recovered=inflight_recovered,
                    )
                    if isinstance(committed_skip, RunReport):
                        return committed_skip
                    manifest = committed_skip
                    last_committed_manifest = copy.deepcopy(committed_skip)
                    state.manifest = manifest
                    state.last_committed_manifest = last_committed_manifest

        # Step 4: Clean finish + revisited_fatal_path check + 3-tier verification + _finalize_run
        try:
            revisited = _check_revisited_fatal_path(
                src_fd,
                stg_fd,
                ledger,
                expected_src_mount_id=expected_src_mount_id,
                fd_mount_id_reader=_fd_mount_id_reader,
            )
        except MountProbeUnavailableError as exc:
            return _build_run_report(
                status="boundary_lost",
                failure_code="mount_table_unavailable",
                manifest=last_committed_manifest,
                batch_added=batch_added,
                batch_skipped=batch_skipped,
                batch_failed=batch_failed,
                inflight_recovered=inflight_recovered,
                diagnostics=_collect_exception_diagnostics(exc),
            )
        except SourceMountCrossedError as exc:
            return _build_run_report(
                status="boundary_lost",
                failure_code="source_mount_crossed",
                manifest=last_committed_manifest,
                batch_added=batch_added,
                batch_skipped=batch_skipped,
                batch_failed=batch_failed,
                inflight_recovered=inflight_recovered,
                diagnostics=_collect_exception_diagnostics(exc),
            )
        except PathEscapeError as exc:
            fatal = ledger.lifecycle.get("fetch_fatal_error") or {}
            return _report_for_escape(
                exc,
                escape_kind=getattr(exc, "escape_kind", None)
                or fatal.get("kind", "staging_path_escape"),
                fallback_rel=fatal.get("relative_path", exc.relative_path),
                stg_fd=stg_fd,
                ledger=ledger,
                last_committed_manifest=last_committed_manifest,
                manifest=manifest,
                norm_stg_abs=args.norm_stg_abs,
                lock_fd=lock_fd,
                norm_src_abs=args.norm_src_abs,
                src_fd=src_fd,
                expected_src_mount_id=expected_src_mount_id,
                fd_mount_id_reader=_fd_mount_id_reader,
                recheck_verdict=state.recheck_verdict,
                batch_added=batch_added,
                batch_skipped=batch_skipped,
                batch_failed=batch_failed,
                inflight_recovered=inflight_recovered,
            )

        staging_recheck_arg = "passed" if ledger.owes_staging_recheck else None
        will_retain_fatal = (
            last_committed_manifest.get("fetch_fatal_error") is not None
            and not revisited
        )
        source_verification = "partial"
        source_verification_evidence: dict[str, Any] = {
            "level": "partial",
            "passes": [],
        }
        operator_attestation: dict[str, Any] | None = None

        if not (will_retain_fatal or args.skip_existing_verify):
            sel = last_committed_manifest["staged_export_log"]
            final_records = [
                (sel["relative_path"], sel["bytes"], sel["sha256"]),
                *(
                    (rec["relative_path"], rec["bytes"], rec["sha256"])
                    for rec in last_committed_manifest["files"]
                ),
            ]
            expected_agg = qmt_manifest.aggregate_sha256(
                qmt_manifest.manifest_members(last_committed_manifest)
            )
            target_level = (
                "snapshot"
                if args.snapshot_gmt_token is not None
                else ("full" if args.confirm_no_export_window else "partial")
            )
            num_passes = 2 if target_level == "full" else 1
            pass_results: list[tuple[str, str]] = []
            for _ in range(num_passes):
                pass_res, pass_report = _verify_source_file_list(
                    src_fd,
                    stg_fd,
                    lock_fd,
                    args,
                    manifest,
                    last_committed_manifest,
                    file_records=final_records,
                    expected_src_mount_id=expected_src_mount_id,
                    fd_mount_id_reader=_fd_mount_id_reader,
                    ledger=ledger,
                    check_pass_boundary=True,
                    recheck_verdict=state.recheck_verdict,
                    batch_added=batch_added,
                    batch_skipped=batch_skipped,
                    batch_failed=batch_failed,
                    inflight_recovered=inflight_recovered,
                )
                if pass_report is not None:
                    return pass_report
                assert pass_res is not None
                agg_sha, completed_at = pass_res
                if agg_sha != expected_agg:
                    err = _FileVerifyMismatch(
                        f"收尾全量源复校聚合摘要 {agg_sha} 与账本预期 {expected_agg} 不符。"
                    )
                    return _build_run_report(
                        status="source_verification_failed",
                        manifest=last_committed_manifest,
                        batch_added=batch_added,
                        batch_skipped=batch_skipped,
                        batch_failed=batch_failed,
                        inflight_recovered=inflight_recovered,
                        diagnostics=_collect_exception_diagnostics(err),
                    )
                pass_results.append((agg_sha, completed_at))

            if target_level == "full":
                if pass_results[0][0] != pass_results[1][0]:
                    err = _FileVerifyMismatch(
                        f"full 级两趟源复校聚合摘要不一致：{pass_results[0][0]} != {pass_results[1][0]}。"
                    )
                    return _build_run_report(
                        status="source_verification_failed",
                        manifest=last_committed_manifest,
                        batch_added=batch_added,
                        batch_skipped=batch_skipped,
                        batch_failed=batch_failed,
                        inflight_recovered=inflight_recovered,
                        diagnostics=_collect_exception_diagnostics(err),
                    )
                source_verification = "full"
                source_verification_evidence = {
                    "level": "full",
                    "passes": [
                        {
                            "pass": idx + 1,
                            "files_verified": len(final_records),
                            "aggregate_sha256": agg_sha,
                            "completed_at": completed_at,
                        }
                        for idx, (agg_sha, completed_at) in enumerate(pass_results)
                    ],
                    "passes_agree": True,
                }
                operator_attestation = {
                    "no_export_window": True,
                    "recorded_at": pass_results[1][1],
                }
            elif target_level == "snapshot":
                source_verification = "snapshot"
                source_verification_evidence = {
                    "level": "snapshot",
                    "mount_check": {
                        "gmt_token": args.snapshot_gmt_token,
                        "verified_against_mount": True,
                    },
                    "passes": [
                        {
                            "pass": 1,
                            "files_verified": len(final_records),
                            "aggregate_sha256": pass_results[0][0],
                            "completed_at": pass_results[0][1],
                        }
                    ],
                }

        return _finalize_run(
            stg_fd,
            last_committed_manifest,
            outcome=qmt_manifest.clean_finish(
                revisited_fatal_path=revisited,
                staging_recheck=staging_recheck_arg,
            ),
            ledger=ledger,
            norm_stg_abs=args.norm_stg_abs,
            lock_fd=lock_fd,
            norm_src_abs=args.norm_src_abs,
            src_fd=src_fd,
            expected_src_mount_id=expected_src_mount_id,
            fd_mount_id_reader=_fd_mount_id_reader,
            recheck_verdict=state.recheck_verdict,
            source_verification=source_verification,
            source_verification_evidence=source_verification_evidence,
            operator_attestation=operator_attestation,
            batch_added=batch_added,
            batch_skipped=batch_skipped,
            batch_failed=batch_failed,
            inflight_recovered=inflight_recovered,
        )
    except OSError as exc:
        return _build_run_report(
            status="os_error",
            manifest=(
                state.last_committed_manifest
                if state is not None
                else last_committed_manifest
            ),
            batch_added=batch_added,
            batch_skipped=batch_skipped,
            batch_failed=batch_failed,
            inflight_recovered=inflight_recovered,
            diagnostics=_collect_exception_diagnostics(exc),
        )


def run_fetch(
    src_fd: int,
    stg_fd: int,
    *,
    lock_fd: int,
    stg_abs_path: str,
    seed: str,
    source_mount: Mapping[str, object],
    quota: Mapping[str, int] | None = None,
    max_bytes: int | None = DEFAULT_MAX_BYTES,
    skip_existing_verify: bool = False,
    src_abs_path: str | None = None,
    snapshot_gmt_token: str | None = None,
    confirm_no_export_window: bool = False,
    mount_proof: SourceMountProof | None = None,
    expected_mode: Literal["baseline", "comparison"] | None = None,
    expected_manifest_digest: str | None = None,
    expected_export_log_sha256: str | None = None,
) -> RunReport:
    """Public S5 production entry point (rejects synthetic test mount proofs)."""
    return _run_fetch_impl(
        src_fd,
        stg_fd,
        lock_fd=lock_fd,
        stg_abs_path=stg_abs_path,
        seed=seed,
        source_mount=source_mount,
        quota=quota,
        max_bytes=max_bytes,
        skip_existing_verify=skip_existing_verify,
        src_abs_path=src_abs_path,
        snapshot_gmt_token=snapshot_gmt_token,
        confirm_no_export_window=confirm_no_export_window,
        mount_proof=mount_proof,
        expected_mode=expected_mode,
        expected_manifest_digest=expected_manifest_digest,
        expected_export_log_sha256=expected_export_log_sha256,
        _fd_mount_id_reader=None,
        _allow_test_proof=False,
    )


def _run_fetch_for_test(
    src_fd: int,
    stg_fd: int,
    *,
    lock_fd: int,
    stg_abs_path: str,
    seed: str,
    source_mount: Mapping[str, object],
    quota: Mapping[str, int] | None = None,
    max_bytes: int | None = DEFAULT_MAX_BYTES,
    skip_existing_verify: bool = False,
    src_abs_path: str | None = None,
    snapshot_gmt_token: str | None = None,
    confirm_no_export_window: bool = False,
    mount_proof: SourceMountProof | None = None,
    expected_mode: Literal["baseline", "comparison"] | None = None,
    expected_manifest_digest: str | None = None,
    expected_export_log_sha256: str | None = None,
    _fd_mount_id_reader: Callable[[int], int | None] | None = None,
    _allow_test_proof: bool = True,
) -> RunReport:
    """Private test entry point allowing synthetic probe proofs and injected mount_id readers."""
    return _run_fetch_impl(
        src_fd,
        stg_fd,
        lock_fd=lock_fd,
        stg_abs_path=stg_abs_path,
        seed=seed,
        source_mount=source_mount,
        quota=quota,
        max_bytes=max_bytes,
        skip_existing_verify=skip_existing_verify,
        src_abs_path=src_abs_path,
        snapshot_gmt_token=snapshot_gmt_token,
        confirm_no_export_window=confirm_no_export_window,
        mount_proof=mount_proof,
        expected_mode=expected_mode,
        expected_manifest_digest=expected_manifest_digest,
        expected_export_log_sha256=expected_export_log_sha256,
        _fd_mount_id_reader=_fd_mount_id_reader,
        _allow_test_proof=_allow_test_proof,
    )


def _record_admitted_source_escape(
    src_fd: int,
    stg_fd: int,
    *,
    lock_fd: int,
    stg_abs_path: str,
    src_abs_path: str,
    expected_manifest_digest: str,
    escape: Mapping[str, str],
    expected_src_mount_id: int | None,
    skip_existing_verify: bool = False,
    _fd_mount_id_reader: Callable[[int], int | None] | None = None,
) -> RunReport:
    """Private CLI helper to persist ``source_path_escape`` only under pre-write boundary & digest binding."""
    for name, fd_val in (("src_fd", src_fd), ("stg_fd", stg_fd), ("lock_fd", lock_fd)):
        if not _is_nonbool_int(fd_val) or fd_val < 0:
            raise ValueError(f"{name} must be a non-negative int, got {fd_val!r}")
    if not isinstance(skip_existing_verify, bool):
        raise TypeError(
            f"skip_existing_verify must be bool, got {type(skip_existing_verify).__name__}"
        )

    norm_stg_abs = qmt_fsroot.normalize_abs_path(stg_abs_path)
    norm_src_abs = qmt_fsroot.normalize_abs_path(src_abs_path)
    norm_exp_digest = _validate_optional_sha256_arg(
        expected_manifest_digest, "expected_manifest_digest"
    )
    if norm_exp_digest is None:
        raise ValueError("expected_manifest_digest is required")

    if not isinstance(escape, Mapping):
        raise TypeError(f"escape must be a mapping, got {type(escape).__name__}")
    esc_kind = escape.get("kind")
    esc_rel = escape.get("relative_path")
    if esc_kind != "source_path_escape":
        raise ValueError(
            f"escape['kind'] must be 'source_path_escape', got {esc_kind!r}"
        )
    if not isinstance(esc_rel, str) or not esc_rel:
        raise ValueError("escape['relative_path'] must be a non-empty str")
    esc_comp_raw = escape.get("component")
    esc_comp = (
        esc_comp_raw
        if isinstance(esc_comp_raw, str) and esc_comp_raw
        else (esc_rel.rsplit("/", 1)[-1] or esc_rel)
    )
    esc_errno_raw = escape.get("errno")
    esc_errno = (
        esc_errno_raw if isinstance(esc_errno_raw, str) and esc_errno_raw else "ELOOP"
    )

    try:
        _assert_boundary(
            norm_stg_abs,
            stg_fd,
            lock_fd,
            norm_src_abs=norm_src_abs,
            src_fd=src_fd,
            expected_src_mount_id=expected_src_mount_id,
            fd_mount_id_reader=_fd_mount_id_reader,
        )
    except (LockDisciplineError, BoundaryError, OSError) as exc:
        return _build_run_report(
            status="boundary_lost",
            failure_code=_outer_boundary_failure_code(exc),
            manifest=None,
            diagnostics=_collect_exception_diagnostics(exc),
        )

    try:
        loaded = _read_manifest_with_digest(stg_fd)
        if loaded is None:
            raise ManifestInvalidError(
                f"{MANIFEST_NAME} 在记录已准入 source_path_escape 前缺失。"
            )
        loaded_manifest, loaded_digest = loaded
        if loaded_digest != norm_exp_digest:
            raise ManifestInvalidError(
                f"manifest 摘要与 expected_manifest_digest 不匹配"
                f"（期望 {norm_exp_digest}，实际 {loaded_digest}）。"
            )
        ledger = qmt_manifest.begin_run(
            stg_fd, skip_existing_verify=skip_existing_verify
        )
        if not ledger.existed or ledger.digest != norm_exp_digest:
            raise ManifestInvalidError(
                f"begin_run 账本摘要与 expected_manifest_digest 不匹配"
                f"（existed={ledger.existed}, 期望 {norm_exp_digest}，实际 {ledger.digest}）。"
            )
    except PathEscapeError as exc:
        _tag_manifest_escape(exc, rel=MANIFEST_NAME)
        return _build_run_report(
            status="staging_path_escape",
            manifest=None,
            diagnostics=_collect_exception_diagnostics(exc),
        )
    except (ManifestInvalidError, ManifestVersionError) as exc:
        return _build_run_report(
            status="startup_rejected",
            failure_code="manifest_state_changed",
            manifest=None,
            diagnostics=_collect_exception_diagnostics(exc),
        )
    except OSError as exc:
        return _build_run_report(
            status="os_error",
            manifest=None,
            diagnostics=_collect_exception_diagnostics(exc),
        )

    escape_copy = {
        "kind": "source_path_escape",
        "relative_path": esc_rel,
        "component": esc_comp,
        "errno": esc_errno,
    }
    errno_int = getattr(errno, esc_errno, errno.ELOOP)
    if not isinstance(errno_int, int):
        errno_int = errno.ELOOP
    esc_exc = PathEscapeError(
        relative_path=esc_rel, component=esc_comp, errno=errno_int
    )
    esc_exc.escape_kind = "source_path_escape"

    return _finalize_run(
        stg_fd,
        loaded_manifest,
        outcome=qmt_manifest.escape_stop(
            kind="source_path_escape",
            relative_path=esc_rel,
            component=esc_comp,
            errno=esc_errno,
        ),
        ledger=ledger,
        norm_stg_abs=norm_stg_abs,
        lock_fd=lock_fd,
        norm_src_abs=norm_src_abs,
        src_fd=src_fd,
        expected_src_mount_id=expected_src_mount_id,
        fd_mount_id_reader=_fd_mount_id_reader,
        primary_exc=esc_exc,
        current_escape=escape_copy,
    )
