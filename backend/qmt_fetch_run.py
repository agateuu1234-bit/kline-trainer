# backend/qmt_fetch_run.py
"""QMT 4b Slice S4b orchestrator core & crash-recoverable fetch runner."""
from __future__ import annotations

import copy
import errno
import hashlib
import json
import os
import stat
from collections import deque
from collections.abc import Callable, Iterable, Mapping, Sequence
from dataclasses import dataclass
from typing import Any, Literal

import qmt_fetch
import qmt_fsroot
import qmt_manifest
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
