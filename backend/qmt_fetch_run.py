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
from dataclasses import dataclass
from typing import Any, Literal

import qmt_fetch
import qmt_fsroot
import qmt_ingest
import qmt_manifest
import qmt_normalize
import qmt_pool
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


@dataclass(frozen=True)
class _ValidatedRunArgs:
    norm_stg_abs: str
    norm_src_abs: str | None
    seed: str
    source_mount: dict[str, Any]
    quota: dict[str, int]
    max_bytes: int | None
    skip_existing_verify: bool


def _manifest_committed_bytes(manifest: dict | None) -> int:
    """Compute manifest committed_bytes, falling back to sum(files)+staged_export_log."""
    if not isinstance(manifest, dict):
        return 0
    cb = manifest.get("committed_bytes")
    if isinstance(cb, int) and not isinstance(cb, bool) and cb >= 0:
        return cb
    total = 0
    files = manifest.get("files")
    if isinstance(files, list):
        for entry in files:
            if isinstance(entry, dict):
                b = entry.get("bytes")
                if isinstance(b, int) and not isinstance(b, bool) and b >= 0:
                    total += b
    sel = manifest.get("staged_export_log")
    if isinstance(sel, dict):
        b = sel.get("bytes")
        if isinstance(b, int) and not isinstance(b, bool) and b >= 0:
            total += b
    return total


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

        if isinstance(obj, (BoundaryError, LockDisciplineError)):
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
    )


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
    )


def _require_nonneg_int_fd(val: object, name: str) -> int:
    if isinstance(val, bool) or not isinstance(val, int):
        raise TypeError(f"{name} must be an int file descriptor, got {val!r}")
    if val < 0:
        raise ValueError(f"{name} must be a non-negative int, got {val!r}")
    return val


def _validate_run_args(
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
) -> _ValidatedRunArgs:
    """Pure parameter validation before touching any filesystem state (§2.1)."""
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
    for non_empty_key in ("fstype", "device"):
        val = source_mount[non_empty_key]
        if not isinstance(val, str):
            raise TypeError(f"source_mount[{non_empty_key!r}] must be str, got {val!r}")
        if not val:
            raise ValueError(f"source_mount[{non_empty_key!r}] must be non-empty")
    rel_val = source_mount["source_root_relative"]
    if not isinstance(rel_val, str):
        raise TypeError(
            f"source_mount['source_root_relative'] must be str, got {rel_val!r}"
        )
    mount_copy = copy.deepcopy(dict(source_mount))

    return _ValidatedRunArgs(
        norm_stg_abs=norm_stg_abs,
        norm_src_abs=norm_src_abs,
        seed=seed,
        source_mount=mount_copy,
        quota=resolved_quota,
        max_bytes=max_bytes,
        skip_existing_verify=skip_existing_verify,
    )


def _assert_boundary(
    norm_stg_abs: str,
    stg_fd: int,
    lock_fd: int,
    norm_src_abs: str | None = None,
    src_fd: int | None = None,
    *,
    wrap_oserror: bool = False,
) -> None:
    """Re-verify pinned dir fds and exclusive staging lock (§2.1)."""
    try:
        qmt_fsroot.assert_fd_still_at(norm_stg_abs, stg_fd, label="--dest/--staging")
        if norm_src_abs is not None:
            if src_fd is None:
                raise ValueError("src_fd is required when norm_src_abs is provided")
            qmt_fsroot.assert_fd_still_at(norm_src_abs, src_fd, label="--source")
        qmt_fsroot.assert_lock_still_held(stg_fd, STAGING_LOCK_NAME, lock_fd)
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
) -> tuple[dict, RunReport | None]:
    """Read-only startup identity/lock/ownership gate prior to ``begin_run`` (§2.1)."""
    try:
        _assert_boundary(
            norm_stg_abs,
            stg_fd,
            lock_fd,
            norm_src_abs=norm_src_abs,
            src_fd=src_fd,
        )
    except (LockDisciplineError, BoundaryError, OSError) as exc:
        return {}, _build_run_report(
            status="boundary_lost",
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
    recovery: RecoveryScope | None = None,
    preflight: Callable[[], RunReport | None] | None = None,
    batch_added: Sequence[str] = (),
    batch_skipped: Sequence[str] = (),
    batch_failed: Sequence[dict] = (),
    inflight_recovered: dict | None = None,
    extra_notes: Sequence[str] = (),
) -> dict | RunReport:
    """Checked standalone ``commit_stock`` wrapper with single-reread failure reporting."""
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
            return _build_run_report(
                status="startup_rejected",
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
            )
        except (LockDisciplineError, BoundaryError, OSError) as exc:
            return _build_run_report(
                status="boundary_lost",
                manifest=last_committed_manifest,
                batch_added=batch_added,
                batch_skipped=batch_skipped,
                batch_failed=batch_failed,
                inflight_recovered=inflight_recovered,
                diagnostics=_collect_exception_diagnostics(exc),
                extra_notes=extra_notes,
            )

    payload_to_write = copy.deepcopy(payload)
    if recovery is None and last_committed_manifest is not None:
        if "committed_bytes" not in payload_to_write:
            if "committed_bytes" in last_committed_manifest:
                payload_to_write["committed_bytes"] = last_committed_manifest[
                    "committed_bytes"
                ]
            else:
                payload_to_write["committed_bytes"] = _manifest_committed_bytes(
                    last_committed_manifest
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
    recheck_verdict: Literal["passed", "failed"] | None = None,
    batch_added: Sequence[str] = (),
    batch_skipped: Sequence[str] = (),
    batch_failed: Sequence[dict] = (),
    inflight_recovered: dict | None = None,
    primary_exc: BaseException | None = None,
    current_escape: Mapping[str, object] | None = None,
    extra_notes: Sequence[str] = (),
) -> RunReport:
    """Shared finalization gate enforcing D-S4b-1 priority table and single-reread rules."""
    if current_escape is not None:
        effective_escape: dict | None = copy.deepcopy(dict(current_escape))
    elif outcome.kind == "escape" and outcome.escape is not None:
        effective_escape = dict(outcome.escape)
    else:
        effective_escape = None

    effective_recheck = (
        recheck_verdict if recheck_verdict is not None else outcome.staging_recheck
    )
    lacks_cb = (
        last_committed_manifest is None
        or "committed_bytes" not in last_committed_manifest
    )

    if lacks_cb and ledger.owes_staging_recheck and effective_recheck != "passed":
        primary_status = _outcome_primary_status(outcome)
        status = primary_status if primary_status is not None else "completed_with_retained_fatal"
        diag = (
            _collect_exception_diagnostics(primary_exc)
            if primary_exc is not None
            else None
        )
        return _build_run_report(
            status=status,
            manifest=last_committed_manifest,
            current_escape=effective_escape,
            batch_added=batch_added,
            batch_skipped=batch_skipped,
            batch_failed=batch_failed,
            inflight_recovered=inflight_recovered,
            diagnostics=diag,
            extra_notes=extra_notes,
        )

    if last_committed_manifest is None:
        raise ValueError(
            "last_committed_manifest must not be None when calling commit_final"
        )

    payload = copy.deepcopy(last_committed_manifest)
    if "committed_bytes" not in payload:
        payload["committed_bytes"] = _manifest_committed_bytes(payload)
    payload["source_verification"] = "partial"
    payload["source_verification_evidence"] = {"level": "partial", "passes": []}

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


def _is_nonbool_int(val: object) -> bool:
    return isinstance(val, int) and not isinstance(val, bool)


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
            return b"".join(chunks) if return_bytes else None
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
    recheck_verdict: Literal["passed", "failed"] | None = None,
) -> RunReport:
    """Normalize ``PathEscapeError`` and route via ``_finalize_run`` when resuming."""
    exc.escape_kind = escape_kind
    if not getattr(exc, "relative_path", None):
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
            recheck_verdict=recheck_verdict,
            primary_exc=exc,
        )
    return _build_run_report(
        status=escape_kind,
        manifest=(last_committed_manifest if last_committed_manifest is not None else manifest),
        diagnostics=_collect_exception_diagnostics(exc),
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
    manifest: dict | None = None,
) -> RunReport | None:
    """Re-verify boundary locks/fds and return a ``boundary_lost`` RunReport on failure."""
    try:
        _assert_boundary(
            norm_stg_abs,
            stg_fd,
            lock_fd,
            norm_src_abs=norm_src_abs,
            src_fd=src_fd,
        )
        return None
    except (LockDisciplineError, BoundaryError, OSError) as exc:
        return _build_run_report(
            status="boundary_lost",
            manifest=manifest,
            diagnostics=_collect_exception_diagnostics(exc),
        )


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
) -> tuple[dict, RunLedger, qmt_fetch.ByteBudget] | RunReport:
    """Execute D-S4b-1 step 2: recursive guard, whitelist sweep, atomic export_log, initial commit."""
    resolved_quota = qmt_pool.resolve_quota(quota)
    mount_copy = copy.deepcopy(dict(source_mount))

    # 1. Recursive layout & QMT CSV guard (zero deletions if rejected) + whitelist sweep
    sweep_targets: list[tuple[str | None, str]] = []
    try:
        _scan_bootstrap_dir(stg_fd, None, stg_fd=stg_fd, sweep_targets=sweep_targets)
        boundary_rep = _assert_boundary_or_report(
            norm_stg_abs, stg_fd, lock_fd, norm_src_abs, src_fd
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

    # 2. Copy source export_log.csv to .part atomically with budget
    boundary_rep = _assert_boundary_or_report(
        norm_stg_abs, stg_fd, lock_fd, norm_src_abs, src_fd
    )
    if boundary_rep is not None:
        return boundary_rep

    budget = qmt_fetch.ByteBudget(limit=max_bytes, used=0)
    try:
        log_res = qmt_fetch.copy_one(src_fd, stg_fd, "export_log.csv", budget)
    except Exception as exc:
        diag = _collect_exception_diagnostics(exc)
        if diag.has_boundary_error:
            return _build_run_report(
                status="boundary_lost", manifest=None, diagnostics=diag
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
            return _build_run_report(
                status="startup_rejected", manifest=None, diagnostics=diag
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

    # 3. Replace export_log.csv.part -> export_log.csv and fsync_dir
    boundary_rep = _assert_boundary_or_report(
        norm_stg_abs, stg_fd, lock_fd, norm_src_abs, src_fd
    )
    if boundary_rep is not None:
        return boundary_rep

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
        universe = qmt_pool.freeze_universe(codes, seed=seed)
    except (qmt_normalize.QmtSchemaError, UnicodeDecodeError, ValueError) as exc:
        return _build_run_report(
            status="startup_rejected",
            manifest=None,
            diagnostics=_collect_exception_diagnostics(exc),
        )

    # 6. Build and commit initial manifest prior to any stock copy
    init_manifest = {
        "manifest_version": qmt_manifest.MANIFEST_VERSION,
        "seed": seed,
        "source_snapshot": {
            "export_log_sha256": log_res.sha256,
            "universe": universe,
        },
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
    )
    if isinstance(committed, RunReport):
        return committed
    return committed, ledger, budget


def _manifest_required_min_bytes(manifest: dict) -> int:
    files = manifest.get("files")
    sel = manifest.get("staged_export_log")
    if not isinstance(files, list) or not isinstance(sel, dict):
        raise ManifestInvalidError(
            "manifest 缺少合法的 files 列表或 staged_export_log 对象，无法校验 committed_bytes。"
        )
    total = 0
    for i, f in enumerate(files):
        if not isinstance(f, dict) or not _is_nonbool_int(f.get("bytes")) or f["bytes"] < 0:
            raise ManifestInvalidError(f"files[{i}].bytes 非法，无法校验 committed_bytes。")
        total += f["bytes"]
    sel_bytes = sel.get("bytes")
    if not _is_nonbool_int(sel_bytes) or sel_bytes < 0:
        raise ManifestInvalidError(
            f"staged_export_log.bytes={sel_bytes!r} 非法，无法校验 committed_bytes。"
        )
    total += sel_bytes
    return total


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

    need_bytes = _manifest_required_min_bytes(manifest)
    if "committed_bytes" not in manifest:
        raise ManifestInvalidError(
            "非空 inflight_recovery_state 要求 manifest 必须包含 committed_bytes 基线。"
        )
    cb = manifest["committed_bytes"]
    if not _is_nonbool_int(cb) or cb < need_bytes:
        raise ManifestInvalidError(
            f"非空 inflight_recovery_state 下 committed_bytes={cb!r} 非法（须 >= {need_bytes}）。"
        )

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


def _validate_resume_manifest(manifest: dict) -> None:
    """Pre-validate universe uniqueness, extended fields, and recovery state on resume."""
    qmt_manifest.validate_manifest(manifest)

    universe = manifest["source_snapshot"]["universe"]
    seen_codes: set[str] = set()
    for mk in qmt_manifest.MARKETS:
        for code in universe[mk]:
            if code in seen_codes:
                raise ManifestInvalidError(
                    f"source_snapshot.universe 存在重复股票代码 {code!r}（同层或跨层重复），拒绝启动。"
                )
            seen_codes.add(code)

    if "failures" in manifest:
        failures = manifest["failures"]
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

    if "inflight_rollbacks" in manifest:
        rb = manifest["inflight_rollbacks"]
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

    if "batches" in manifest and not isinstance(manifest["batches"], list):
        raise ManifestInvalidError(
            f"batches 必须是列表，收到 {type(manifest['batches']).__name__}。"
        )

    need_bytes = _manifest_required_min_bytes(manifest)
    if "committed_bytes" in manifest:
        cb = manifest["committed_bytes"]
        if not _is_nonbool_int(cb) or cb < need_bytes:
            raise ManifestInvalidError(
                f"committed_bytes={cb!r} 必须为非负整数且不小于 {need_bytes}。"
            )

    _validate_inflight_recovery_state(manifest)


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
    recheck_verdict: Literal["passed", "failed"] | None = None,
) -> RunReport | None:
    """Verify source ``export_log.csv`` matches ``source_snapshot.export_log_sha256`` (R2-F2)."""
    report_manifest = (
        last_committed_manifest if last_committed_manifest is not None else manifest
    )
    expected_sha = manifest["source_snapshot"]["export_log_sha256"]
    try:
        _stream_verify_regular(
            src_fd,
            "export_log.csv",
            escape_kind="source_path_escape",
            expected_bytes=None,
            expected_sha256=expected_sha,
            check_st_size=False,
            return_bytes=False,
        )
        return None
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
            recheck_verdict=recheck_verdict,
        )
    except (FileNotFoundError, NotARegularFileError, _FileVerifyMismatch) as exc:
        return _build_run_report(
            status="startup_rejected",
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
            recheck_verdict=recheck_verdict,
        )
    except (FileNotFoundError, NotARegularFileError, _FileVerifyMismatch) as exc:
        return _build_run_report(
            status="startup_rejected",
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
                recheck_verdict=None,
            )
        except (FileNotFoundError, NotARegularFileError, _FileVerifyMismatch) as exc:
            return _fail_recheck(exc)
        except OSError as exc:
            return False, _build_run_report(
                status="os_error",
                manifest=report_manifest,
                diagnostics=_collect_exception_diagnostics(exc),
            )

    qmt_manifest.attest_staging_recheck(ledger, passed=True)
    return True, None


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
) -> _StartupState | RunReport:
    """Execute D-S4b-1 steps 1–3 from arg/boundary validation through P2-F3 recheck."""
    args = _validate_run_args(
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
    )

    _owner, boundary_report = _check_startup_boundary(
        args.norm_stg_abs,
        stg_fd,
        lock_fd,
        args.seed,
        norm_src_abs=args.norm_src_abs,
        src_fd=src_fd,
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
    except (
        ManifestInvalidError,
        ManifestVersionError,
        qmt_manifest.SkipVerifyWithEscapeError,
        OSError,
    ) as exc:
        return _build_run_report(
            status="startup_rejected",
            manifest=None,
            diagnostics=_collect_exception_diagnostics(exc),
        )

    if not ledger.existed:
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
    except (ManifestInvalidError, ManifestVersionError) as exc:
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

    if seen is None:
        err = ManifestInvalidError(
            f"begin_run() 读到 {MANIFEST_NAME}，但随后重读却消失——拒绝启动。"
        )
        return _build_run_report(
            status="startup_rejected",
            manifest=None,
            diagnostics=_collect_exception_diagnostics(err),
        )

    manifest, snap_digest = seen
    if snap_digest != ledger.digest:
        err = ManifestInvalidError(
            f"{MANIFEST_NAME} 在 begin_run() 之后摘要发生变化"
            f"（期望 {ledger.digest}，实际 {snap_digest}）——拒绝启动。"
        )
        return _build_run_report(
            status="startup_rejected",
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
            manifest=last_committed_manifest,
            diagnostics=_collect_exception_diagnostics(err),
        )

    try:
        _validate_resume_manifest(manifest)
    except (ManifestInvalidError, ManifestVersionError) as exc:
        return _build_run_report(
            status="startup_rejected",
            manifest=last_committed_manifest,
            diagnostics=_collect_exception_diagnostics(exc),
        )

    init_committed = (
        manifest["committed_bytes"]
        if "committed_bytes" in manifest
        else _manifest_committed_bytes(manifest)
    )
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
    )
