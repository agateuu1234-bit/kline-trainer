"""CLI entrypoint and canonical .staging.lock lifecycle for QMT 4b fetch (D-S5-4).

Spec: docs/superpowers/specs/2026-12-02-qmt-4b-s5-contract.md (§1 #6, D-S5-4).
"""
from __future__ import annotations

import argparse
import io
import os
import posixpath
import re
import shlex
import sys
from collections.abc import Callable, Mapping, Sequence
from dataclasses import dataclass
from typing import Any, Literal, NoReturn, TextIO

import qmt_fetch_run
import qmt_fsroot
import qmt_manifest
import qmt_pool
import qmt_source_boundary
from qmt_fsroot import (
    BoundaryError,
    DirectoryExistsError,
    LockDisciplineError,
    LockFileMissingError,
    LockUnavailableError,
    MarkerInvalidError,
    NotARegularFileError,
    PathDisciplineError,
    PathEscapeError,
    _close_or_note,
)
from qmt_manifest import ManifestInvalidError, ManifestVersionError
from qmt_source_boundary import (
    MountEntry,
    MountProbeUnavailableError,
    SourceBoundaryError,
    SourceMountIdentity,
    SourceMountProof,
)

__all__ = ["main"]

_NONNEG_INT_RE = re.compile(r"^[0-9]+\Z")

_SOURCE_BOUNDARY_FAILURE_CODES = frozenset(
    {"source_mount_crossed", "source_export_log_invalid", "mount_table_unavailable"}
)
_STAGING_INTEGRITY_STATUSES = frozenset(
    {
        "staging_path_escape",
        "staging_recheck_failed",
        "tracked_target_corrupted",
        "tracked_target_repair_failed",
    }
)
_STAGING_INTEGRITY_FAILURE_CODES = frozenset(
    {"staged_export_log_invalid", "skip_verify_with_escape", "owner_marker_invalid"}
)
_MANIFEST_INVALID_FAILURE_CODES = frozenset(
    {
        "manifest_invalid",
        "manifest_version_mismatch",
        "seed_mismatch",
        "manifest_state_changed",
        "inflight_invalid",
        "snapshot_token_mismatch",
        "mount_identity_mismatch",
    }
)


class _CliArgumentError(Exception):
    """Raised on invalid/conflicting CLI arguments (exit code 2)."""


class _CliHelpExit(Exception):
    """Raised when --help/-h is requested (exit code 0)."""


@dataclass(frozen=True, slots=True)
class _CliConfig:
    norm_src: str
    norm_dest: str
    seed: str
    quota: dict[str, int] | None
    max_bytes: int
    skip_existing_verify: bool
    snapshot_gmt_token: str | None
    confirm_no_export_window: bool


@dataclass(frozen=True, slots=True)
class _TestProbes:
    mount_table_reader: Callable[[], Sequence[MountEntry] | str] | None = None
    fd_mount_id_reader: Callable[[int], int | None] | None = None
    stat_fn: Callable[[str], os.stat_result] | None = None
    fstatvfs_fn: Callable[[int], Any] | None = None


class _CliArgumentParser(argparse.ArgumentParser):
    """ArgumentParser subclass routing output to explicit streams without sys.exit."""

    def __init__(self, *args: Any, out_stream: TextIO, err_stream: TextIO, **kwargs: Any) -> None:
        self._out_stream = out_stream
        self._err_stream = err_stream
        super().__init__(*args, **kwargs)

    def _print_message(self, message: str, file: TextIO | None = None) -> None:
        if not message:
            return
        target = self._out_stream if file is sys.stdout else self._err_stream
        target.write(message)

    def exit(self, status: int = 0, message: str | None = None) -> NoReturn:
        if status == 0:
            raise _CliHelpExit(message or "")
        raise _CliArgumentError((message or f"argument error (status={status})").strip())

    def error(self, message: str) -> NoReturn:
        raise _CliArgumentError(message)


def _parse_quota_arg(raw: str | None) -> dict[str, int] | None:
    if raw is None:
        return None
    if raw == "":
        raise _CliArgumentError("--quota 不能为空；格式为 SH=..,SZ=..,BJ=..")
    out: dict[str, int] = {}
    for item in raw.split(","):
        if "=" not in item:
            raise _CliArgumentError(f"--quota 项 {item!r} 缺少 '='，期望 MARKET=INT")
        mk, val_str = item.split("=", 1)
        if mk not in qmt_manifest.MARKETS:
            raise _CliArgumentError(
                f"--quota 出现未知市场 {mk!r}，只允许 {list(qmt_manifest.MARKETS)}"
            )
        if mk in out:
            raise _CliArgumentError(f"--quota 市场 {mk!r} 重复")
        if _NONNEG_INT_RE.match(val_str) is None:
            raise _CliArgumentError(f"--quota[{mk}] 必须是非负整数，收到 {val_str!r}")
        out[mk] = int(val_str, 10)
    try:
        return qmt_pool.resolve_quota(out)
    except ValueError as exc:
        raise _CliArgumentError(str(exc)) from exc


def _parse_max_bytes_arg(raw: str | None) -> int:
    if raw is None:
        return qmt_fetch_run.DEFAULT_MAX_BYTES
    if _NONNEG_INT_RE.match(raw) is None:
        raise _CliArgumentError(f"--max-bytes 必须是非负整数，收到 {raw!r}")
    return int(raw, 10)


def _parse_and_validate_args(argv: Sequence[str], *, stdout: TextIO, stderr: TextIO) -> _CliConfig:
    parser = _CliArgumentParser(
        prog="qmt_fetch",
        add_help=True,
        allow_abbrev=False,
        out_stream=stdout,
        err_stream=stderr,
    )
    parser.add_argument("--source", required=True, help="只读导出源绝对路径")
    parser.add_argument("--dest", required=True, help="staging 目标绝对路径")
    parser.add_argument("--seed", required=True, help="确定性随机池种子（非空）")
    parser.add_argument("--quota", default=None, help="市场配额覆盖，如 SH=120,SZ=160,BJ=120")
    parser.add_argument("--max-bytes", default=None, dest="max_bytes_raw", help="staging 硬字节上限")
    parser.add_argument("--skip-existing-verify", action="store_true", help="跳过既有已拷文件复校")
    parser.add_argument("--snapshot-gmt-token", default=None, help="SMB 快照 @GMT-... 凭据")
    parser.add_argument(
        "--confirm-no-export-window",
        action="store_true",
        help="确认无导出窗口以执行双趟 full 源复校",
    )

    ns = parser.parse_args(list(argv))

    if not isinstance(ns.seed, str) or not ns.seed:
        raise _CliArgumentError("--seed 必须是非空字符串")

    try:
        norm_src = qmt_fsroot.normalize_abs_path(ns.source)
        norm_dest = qmt_fsroot.normalize_abs_path(ns.dest)
    except PathDisciplineError as exc:
        raise _CliArgumentError(str(exc)) from exc

    quota = _parse_quota_arg(ns.quota)
    max_bytes = _parse_max_bytes_arg(ns.max_bytes_raw)

    snap_tok: str | None = ns.snapshot_gmt_token
    if snap_tok is not None and qmt_manifest._GMT_TOKEN_RE.match(snap_tok) is None:
        raise _CliArgumentError("--snapshot-gmt-token 格式必须匹配 @GMT-YYYY.MM.DD-HH.MM.SS")

    if snap_tok is not None and ns.confirm_no_export_window:
        raise _CliArgumentError(
            "--snapshot-gmt-token 与 --confirm-no-export-window 互斥，只能选其一"
        )
    if ns.skip_existing_verify and (snap_tok is not None or ns.confirm_no_export_window):
        raise _CliArgumentError(
            "--skip-existing-verify 与 --snapshot-gmt-token / --confirm-no-export-window 互斥"
        )

    return _CliConfig(
        norm_src=norm_src,
        norm_dest=norm_dest,
        seed=ns.seed,
        quota=quota,
        max_bytes=max_bytes,
        skip_existing_verify=bool(ns.skip_existing_verify),
        snapshot_gmt_token=snap_tok,
        confirm_no_export_window=bool(ns.confirm_no_export_window),
    )


def _close_fds(fds: Sequence[int | None], pending: BaseException | None) -> None:
    """Close non-None descriptors cleanly while preserving any active exception."""
    active = pending
    first_close_exc: BaseException | None = None
    for fd in fds:
        if fd is None:
            continue
        try:
            _close_or_note(fd, active)
        except BaseException as exc:
            if first_close_exc is None:
                first_close_exc = exc
                if active is None:
                    active = exc
    if pending is None and first_close_exc is not None:
        raise first_close_exc


def _emit_err(stderr: TextIO, *lines: str) -> None:
    for line in lines:
        if line:
            stderr.write(line.rstrip("\n") + "\n")


def _format_escape(esc: Mapping[str, Any] | None) -> str:
    if not esc:
        return ""
    return (
        f"escape(kind={esc.get('kind')!r}, relative_path={esc.get('relative_path')!r}, "
        f"component={esc.get('component')!r}, errno={esc.get('errno')!r})"
    )


def _emit_admitted_or_plain_err(
    stderr: TextIO,
    tag: str,
    detail: str,
    *,
    escape: Mapping[str, Any] | None = None,
) -> None:
    lines = [f"{tag}: {detail}"]
    if escape:
        lines.append(f"observed_source_path_escape: {_format_escape(escape)}")
    _emit_err(stderr, *lines)


def _emit_source_boundary_error(stderr: TextIO, exc: SourceBoundaryError) -> int:
    lines = [f"FAIL_SOURCE_BOUNDARY: source_boundary_error: {exc.error_code} ({exc.gate}): {exc.detail}"]
    if exc.escape:
        lines.append(_format_escape(exc.escape))
    if exc.error_code in ("source_not_found", "source_not_readonly"):
        lines.append("建议操作：请确认源目录已以只读挂载（例如 `mount_smbfs -o rdonly //<user>@<host>/<share> <挂载点>`）。")
    elif exc.error_code in ("export_log_missing", "export_log_mismatch", "mount_identity_mismatch", "source_root_mismatch", "snapshot_token_mismatch"):
        lines.append("建议操作：请核对 --source 挂载与参数；若源已变更，请换新的 staging 目录与新 seed 重新拉取。")
    _emit_err(stderr, *lines)
    return 1


def _emit_run_report(
    report: qmt_fetch_run.RunReport,
    *,
    stdout: TextIO,
    stderr: TextIO,
) -> int:
    if report.status == "completed":
        manifest = report.manifest or {}
        src_ver = manifest.get("source_verification", "unknown")
        stdout.write(
            f"status={report.status} "
            f"source_verification={src_ver} "
            f"added={len(report.batch_added)} "
            f"skipped={len(report.batch_skipped)} "
            f"failed={len(report.batch_failed)} "
            f"committed_bytes={report.committed_bytes}\n"
        )
        return 0

    lines: list[str] = []
    if report.status == "startup_rejected" and report.failure_code == "export_log_schema_error":
        lines.append(
            f"export_log_schema_error: {report.error_message or 'export_log.csv 内容不符合 schema'}"
        )
        rc = 2
    else:
        if (
            report.status == "source_path_escape"
            or report.failure_code in _SOURCE_BOUNDARY_FAILURE_CODES
        ):
            tag = "FAIL_SOURCE_BOUNDARY"
        elif (
            report.status in _STAGING_INTEGRITY_STATUSES
            or report.failure_code in _STAGING_INTEGRITY_FAILURE_CODES
        ):
            tag = "FAIL_STAGING_INTEGRITY"
        elif report.failure_code in _MANIFEST_INVALID_FAILURE_CODES:
            tag = "FAIL_MANIFEST_INVALID"
        else:
            tag = report.status

        header = f"{tag}: status={report.status}"
        if report.failure_code is not None:
            header += f" failure_code={report.failure_code}"
        if report.committed_bytes:
            header += f" committed_bytes={report.committed_bytes}"
        lines.append(header)

        if report.error_type or report.error_message:
            lines.append(f"detail: {report.error_type or 'Error'}: {report.error_message or ''}")
        if report.current_escape:
            lines.append(f"current_{_format_escape(report.current_escape)}")
        if report.fetch_fatal_error:
            lines.append(f"fetch_fatal_error={_format_escape(report.fetch_fatal_error)}")
        if report.status in (
            "source_file_vanished",
            "source_verification_failed",
            "source_changed_mid_run",
            "source_ambiguous",
        ):
            lines.append("建议操作：源文件已变化或不可信，请换新的 staging 目录与新 seed 重新拉取。")
        elif report.status == "max_bytes":
            lines.append("建议操作：已触及 --max-bytes 上限，可调大 --max-bytes 或保持当前进度供下游处理。")
        rc = 1

    for rb_err in report.rollback_errors:
        lines.append(f"rollback_error: {rb_err}")
    for note in report.notes:
        lines.append(f"note: {note}")

    _emit_err(stderr, *lines)
    return rc


def _handle_unclaimed_dir(stg_fd: int, norm_dest: str, stderr: TextIO) -> int:
    try:
        kind = qmt_fsroot.probe_unclaimed_dir(stg_fd, qmt_fetch_run.STAGING_LOCK_NAME)
    except LockDisciplineError as exc:
        _emit_err(stderr, f"FAIL_STAGING_INTEGRITY: LockDisciplineError: {exc}")
        return 1
    except OSError as exc:
        _emit_err(stderr, f"os_error: 探测未认领目录失败: {exc}")
        return 1

    if kind == "vacuum":
        quoted_dest = shlex.quote(norm_dest)
        try:
            entries = sorted(os.listdir(stg_fd))
        except OSError as exc:
            _emit_err(stderr, f"os_error: 列出目录失败: {exc}")
            return 1
        if not entries:
            _emit_err(
                stderr,
                f"unclaimed_dir=vacuum: 目录 {norm_dest} 为空且缺少合法归属标记（可能是上次建目录后尚未建锁即中断）。",
                f"建议操作：确认无活跃写者运行且目录确实无用后可执行 `rmdir {quoted_dest}` 后重试。",
            )
        else:
            _emit_err(
                stderr,
                f"unclaimed_dir=vacuum: 目录 {norm_dest} 缺少合法归属标记且无锁文件，但目录非空（内容: {entries[:10]!r}）。",
                "请先确认无活跃写者运行并人工核对目录内容，切勿盲目删除。",
            )
    elif kind == "busy":
        _emit_err(
            stderr,
            f"unclaimed_dir=busy: 另一次运行正在认领目录 {norm_dest}，请等待或确认。",
        )
    else:
        quoted_dest = shlex.quote(norm_dest)
        try:
            entries = sorted(os.listdir(stg_fd))
        except OSError as exc:
            _emit_err(
                stderr,
                f"unclaimed_dir=stale: 目录 {norm_dest} 存在残留锁文件但缺少合法归属标记，且读取目录内容失败（内容未知: {exc}）。",
                f"建议操作：请先确认无活跃写者运行，并人工核对目录内容（例如 `ls -la {quoted_dest}`）后再决定处置，切勿直接删除。",
            )
            return 1
        quoted_lock = shlex.quote(posixpath.join(norm_dest, qmt_fetch_run.STAGING_LOCK_NAME))
        _emit_err(
            stderr,
            f"unclaimed_dir=stale: 目录 {norm_dest} 存在残留锁文件但缺少合法归属标记（内容: {entries!r}）。",
            f"建议操作：请先确认无活跃写者运行并列出目录内容核对（`ls -la {quoted_dest}`），若确认无活跃写者且除锁文件外为空："
            f"`rm -f {quoted_lock} && rmdir {quoted_dest}`。",
        )
    return 1


def _read_and_validate_reuse_manifest(
    stg_fd: int,
    cfg: _CliConfig,
    stderr: TextIO,
) -> tuple[Literal["baseline", "comparison"], dict | None, str | None] | int:
    """Read manifest read-only, determine mode, and validate resume ledger & P2-F3."""
    try:
        loaded = qmt_fetch_run._read_manifest_with_digest(stg_fd)
    except PathEscapeError as exc:
        _emit_err(stderr, f"FAIL_STAGING_INTEGRITY: staging_path_escape: {exc}")
        return 1
    except ManifestVersionError as exc:
        _emit_err(stderr, f"FAIL_MANIFEST_INVALID: manifest_version_mismatch: {exc}")
        return 1
    except ManifestInvalidError as exc:
        _emit_err(stderr, f"FAIL_MANIFEST_INVALID: manifest_invalid: {exc}")
        return 1
    except OSError as exc:
        _emit_err(stderr, f"os_error: 读取 {qmt_manifest.MANIFEST_NAME} 失败: {exc}")
        return 1

    if loaded is None:
        return "baseline", None, None

    manifest, digest = loaded
    if manifest.get("seed") != cfg.seed:
        _emit_err(
            stderr,
            f"FAIL_MANIFEST_INVALID: seed_mismatch: manifest.seed={manifest.get('seed')!r} 与 --seed={cfg.seed!r} 不符。",
        )
        return 1

    try:
        qmt_fetch_run.validate_resume_manifest_read_only(manifest)
    except ManifestVersionError as exc:
        _emit_err(stderr, f"FAIL_MANIFEST_INVALID: manifest_version_mismatch: {exc}")
        return 1
    except ManifestInvalidError as exc:
        _emit_err(stderr, f"FAIL_MANIFEST_INVALID: manifest_invalid: {exc}")
        return 1

    if cfg.skip_existing_verify and manifest.get("fetch_fatal_error") is not None:
        _emit_err(
            stderr,
            "FAIL_STAGING_INTEGRITY: skip_verify_with_escape: manifest 带有未解除的逃逸记录，禁止传入 --skip-existing-verify。",
        )
        return 1

    return "comparison", manifest, digest


def _reverify_manifest_unchanged(
    stg_fd: int,
    cfg: _CliConfig,
    stderr: TextIO,
    *,
    expected_mode: Literal["baseline", "comparison"],
    expected_digest: str | None,
    escape: Mapping[str, Any] | None = None,
) -> int | None:
    """Re-read manifest and ensure digest & resume validity match pre-admission state."""
    try:
        cur_loaded = qmt_fetch_run._read_manifest_with_digest(stg_fd)
        if expected_mode == "baseline":
            if cur_loaded is not None:
                _emit_admitted_or_plain_err(
                    stderr,
                    "FAIL_MANIFEST_INVALID",
                    "manifest_state_changed: 持锁复核时发现意外出现的 fetch_manifest.json",
                    escape=escape,
                )
                return 1
            return None

        if cur_loaded is None or cur_loaded[1] != expected_digest:
            _emit_admitted_or_plain_err(
                stderr,
                "FAIL_MANIFEST_INVALID",
                "manifest_state_changed: 写 .holder 前检测到 fetch_manifest.json 发生变更",
                escape=escape,
            )
            return 1

        cur_manifest, _ = cur_loaded
        qmt_fetch_run.validate_resume_manifest_read_only(cur_manifest)
        if cur_manifest.get("seed") != cfg.seed:
            _emit_admitted_or_plain_err(
                stderr,
                "FAIL_MANIFEST_INVALID",
                "manifest_state_changed: 写 .holder 前检测到 manifest.seed 不符",
                escape=escape,
            )
            return 1
        if cfg.skip_existing_verify and cur_manifest.get("fetch_fatal_error") is not None:
            _emit_admitted_or_plain_err(
                stderr,
                "FAIL_STAGING_INTEGRITY",
                "skip_verify_with_escape: manifest 带有逃逸记录且传入 --skip-existing-verify",
                escape=escape,
            )
            return 1
        return None
    except PathEscapeError as exc:
        _emit_admitted_or_plain_err(
            stderr,
            "FAIL_STAGING_INTEGRITY",
            f"staging_path_escape: {exc}",
            escape=escape,
        )
        return 1
    except (ManifestInvalidError, ManifestVersionError) as exc:
        _emit_admitted_or_plain_err(
            stderr,
            "FAIL_MANIFEST_INVALID",
            f"manifest_state_changed: {exc}",
            escape=escape,
        )
        return 1
    except OSError as exc:
        _emit_admitted_or_plain_err(
            stderr,
            "os_error",
            f"写 .holder 前读取 manifest 失败: {exc}",
            escape=escape,
        )
        return 1


def _call_verify_source_boundary(
    cfg: _CliConfig,
    stg_fd: int,
    *,
    mode: Literal["baseline", "comparison"],
    manifest: Mapping[str, Any] | None,
    keep_escape: bool,
    probes: _TestProbes | None,
) -> tuple[int, SourceMountIdentity, SourceMountProof]:
    if probes is None:
        return qmt_source_boundary.verify_source_boundary(
            cfg.norm_src,
            stg_fd=stg_fd,
            stg_abs_path=cfg.norm_dest,
            mode=mode,
            manifest=manifest,
            snapshot_gmt_token=cfg.snapshot_gmt_token,
            keep_src_fd_on_admitted_escape=keep_escape,
        )
    return qmt_source_boundary._verify_source_boundary_with_probes(
        cfg.norm_src,
        stg_fd=stg_fd,
        stg_abs_path=cfg.norm_dest,
        mode=mode,
        manifest=manifest,
        snapshot_gmt_token=cfg.snapshot_gmt_token,
        keep_src_fd_on_admitted_escape=keep_escape,
        mount_table_reader=probes.mount_table_reader,
        fd_mount_id_reader=probes.fd_mount_id_reader,
        stat_fn=probes.stat_fn,
        fstatvfs_fn=probes.fstatvfs_fn,
    )


def _call_verify_mount_proof(
    mount_proof: SourceMountProof,
    src_fd: int,
    *,
    identity: SourceMountIdentity,
    require_snapshot: bool,
    probes: _TestProbes | None,
) -> int | None:
    if probes is None:
        return qmt_source_boundary.verify_mount_proof(
            mount_proof,
            src_fd,
            expected_canonical_device=identity.canonical_device,
            expected_source_root_relative=identity.source_root_relative,
            expected_gmt_token=identity.gmt_token,
            require_snapshot=require_snapshot,
            allow_test_proof=False,
        )
    return qmt_source_boundary.verify_mount_proof(
        mount_proof,
        src_fd,
        expected_canonical_device=identity.canonical_device,
        expected_source_root_relative=identity.source_root_relative,
        expected_gmt_token=identity.gmt_token,
        require_snapshot=require_snapshot,
        fd_mount_id_reader=probes.fd_mount_id_reader,
        allow_test_proof=True,
    )


def _call_assert_source_fd_still_at(
    norm_src: str,
    src_fd: int,
    *,
    expected_mount_id: int | None,
    probes: _TestProbes | None,
) -> None:
    if probes is None:
        qmt_source_boundary.assert_source_fd_still_at(
            norm_src,
            src_fd,
            expected_mount_id=expected_mount_id,
            label="--source",
        )
        return
    qmt_source_boundary.assert_source_fd_still_at(
        norm_src,
        src_fd,
        expected_mount_id=expected_mount_id,
        fd_mount_id_reader=probes.fd_mount_id_reader,
        label="--source",
    )


def _call_run_fetch(
    src_fd: int,
    stg_fd: int,
    lock_fd: int,
    cfg: _CliConfig,
    *,
    source_mount: Mapping[str, object],
    mount_proof: SourceMountProof,
    expected_mode: Literal["baseline", "comparison"],
    expected_manifest_digest: str | None,
    expected_export_log_sha256: str | None,
    probes: _TestProbes | None,
) -> qmt_fetch_run.RunReport:
    if probes is None:
        return qmt_fetch_run.run_fetch(
            src_fd,
            stg_fd,
            lock_fd=lock_fd,
            stg_abs_path=cfg.norm_dest,
            seed=cfg.seed,
            source_mount=source_mount,
            quota=cfg.quota,
            max_bytes=cfg.max_bytes,
            skip_existing_verify=cfg.skip_existing_verify,
            src_abs_path=cfg.norm_src,
            snapshot_gmt_token=cfg.snapshot_gmt_token,
            confirm_no_export_window=cfg.confirm_no_export_window,
            mount_proof=mount_proof,
            expected_mode=expected_mode,
            expected_manifest_digest=expected_manifest_digest,
            expected_export_log_sha256=expected_export_log_sha256,
        )
    return qmt_fetch_run._run_fetch_for_test(
        src_fd,
        stg_fd,
        lock_fd=lock_fd,
        stg_abs_path=cfg.norm_dest,
        seed=cfg.seed,
        source_mount=source_mount,
        quota=cfg.quota,
        max_bytes=cfg.max_bytes,
        skip_existing_verify=cfg.skip_existing_verify,
        src_abs_path=cfg.norm_src,
        snapshot_gmt_token=cfg.snapshot_gmt_token,
        confirm_no_export_window=cfg.confirm_no_export_window,
        mount_proof=mount_proof,
        expected_mode=expected_mode,
        expected_manifest_digest=expected_manifest_digest,
        expected_export_log_sha256=expected_export_log_sha256,
        _fd_mount_id_reader=probes.fd_mount_id_reader,
        _allow_test_proof=True,
    )


def _call_record_admitted_escape(
    src_fd: int,
    stg_fd: int,
    lock_fd: int,
    cfg: _CliConfig,
    *,
    expected_manifest_digest: str,
    escape: Mapping[str, str],
    expected_src_mount_id: int | None,
    probes: _TestProbes | None,
) -> qmt_fetch_run.RunReport:
    reader = None if probes is None else probes.fd_mount_id_reader
    return qmt_fetch_run._record_admitted_source_escape(
        src_fd,
        stg_fd,
        lock_fd=lock_fd,
        stg_abs_path=cfg.norm_dest,
        src_abs_path=cfg.norm_src,
        expected_manifest_digest=expected_manifest_digest,
        escape=escape,
        expected_src_mount_id=expected_src_mount_id,
        skip_existing_verify=cfg.skip_existing_verify,
        _fd_mount_id_reader=reader,
    )


def _run_fresh_claim(
    stg_fd: int,
    lock_fd: int,
    cfg: _CliConfig,
    *,
    probes: _TestProbes | None,
    stdout: TextIO,
    stderr: TextIO,
) -> int:
    src_fd: int | None = None
    pending: BaseException | None = None
    try:
        # O4-F7: evaluate manifest state before open_root(--source)
        try:
            loaded = qmt_fetch_run._read_manifest_with_digest(stg_fd)
        except PathEscapeError as exc:
            _emit_err(stderr, f"FAIL_STAGING_INTEGRITY: staging_path_escape: {exc}")
            return 1
        except (ManifestInvalidError, ManifestVersionError) as exc:
            _emit_err(stderr, f"FAIL_MANIFEST_INVALID: manifest_invalid: {exc}")
            return 1
        except OSError as exc:
            _emit_err(stderr, f"os_error: 读取 manifest 失败: {exc}")
            return 1

        if loaded is not None:
            _emit_err(stderr, "FAIL_MANIFEST_INVALID: manifest_state_changed: 新认领目录不应存在 fetch_manifest.json。")
            return 1

        try:
            src_fd, identity, mount_proof = _call_verify_source_boundary(
                cfg,
                stg_fd,
                mode="baseline",
                manifest=None,
                keep_escape=False,
                probes=probes,
            )
        except SourceBoundaryError as exc:
            if exc.admitted_src_fd is not None:
                src_fd = exc.admitted_src_fd
            return _emit_source_boundary_error(stderr, exc)

        report = _call_run_fetch(
            src_fd,
            stg_fd,
            lock_fd,
            cfg,
            source_mount=identity.as_manifest_source_mount(),
            mount_proof=mount_proof,
            expected_mode="baseline",
            expected_manifest_digest=None,
            expected_export_log_sha256=identity.export_log_sha256,
            probes=probes,
        )
        return _emit_run_report(report, stdout=stdout, stderr=stderr)
    except BaseException as exc:
        pending = exc
        raise
    finally:
        _close_fds((src_fd, lock_fd, stg_fd), pending)


def _verify_owner_post_lock(
    stg_fd: int,
    cfg: _CliConfig,
    stderr: TextIO,
    *,
    escape: Mapping[str, Any] | None = None,
) -> int | None:
    """Re-verify --dest fd identity and owner marker + seed under an acquired lock."""
    try:
        qmt_fsroot.assert_fd_still_at(cfg.norm_dest, stg_fd, label="--dest")
        owner = qmt_fsroot.verify_owner_marker(
            stg_fd,
            qmt_fetch_run.STAGING_OWNER_MARKER,
            expect_tool="qmt_fetch",
            self_field="dest",
            self_value=cfg.norm_dest,
        )
    except (BoundaryError, LockDisciplineError) as exc:
        _emit_admitted_or_plain_err(
            stderr, "boundary_lost", f"{type(exc).__name__}: {exc}", escape=escape
        )
        return 1
    except PathEscapeError as exc:
        _emit_admitted_or_plain_err(
            stderr, "FAIL_STAGING_INTEGRITY", f"staging_path_escape: {exc}", escape=escape
        )
        return 1
    except (MarkerInvalidError, NotARegularFileError, RecursionError) as exc:
        _emit_admitted_or_plain_err(
            stderr, "FAIL_STAGING_INTEGRITY", f"owner_marker_invalid: {exc}", escape=escape
        )
        return 1
    except OSError as exc:
        _emit_admitted_or_plain_err(
            stderr,
            "boundary_lost" if isinstance(exc, FileNotFoundError) else "os_error",
            f"持锁复核归属标记失败: {exc}",
            escape=escape,
        )
        return 1

    if owner.get("seed") != cfg.seed:
        _emit_admitted_or_plain_err(
            stderr,
            "FAIL_MANIFEST_INVALID",
            f"seed_mismatch: 持锁复核归属标记 seed={owner.get('seed')!r} 与 --seed={cfg.seed!r} 不符",
            escape=escape,
        )
        return 1
    return None


def _recreate_missing_lock_post_admission(
    stg_fd: int,
    cfg: _CliConfig,
    stderr: TextIO,
    *,
    escape: Mapping[str, Any] | None,
) -> tuple[int | None, int | None]:
    """Create canonical lock only after readonly admission and re-verify lock & owner."""
    try:
        lock_fd = qmt_fsroot.acquire_lock(
            stg_fd,
            qmt_fetch_run.STAGING_LOCK_NAME,
            tool="qmt_fetch",
            write_holder=False,
            create=True,
        )
    except LockUnavailableError as exc:
        _emit_admitted_or_plain_err(stderr, "LockUnavailableError", str(exc), escape=escape)
        return None, 1
    except LockDisciplineError as exc:
        _emit_admitted_or_plain_err(
            stderr, "FAIL_STAGING_INTEGRITY", f"LockDisciplineError: {exc}", escape=escape
        )
        return None, 1
    except OSError as exc:
        _emit_admitted_or_plain_err(stderr, "os_error", f"重建锁失败: {exc}", escape=escape)
        return None, 1

    try:
        err_rc = _verify_owner_post_lock(stg_fd, cfg, stderr, escape=escape)
        if err_rc is not None:
            return lock_fd, err_rc

        try:
            qmt_fsroot.assert_lock_still_held(stg_fd, qmt_fetch_run.STAGING_LOCK_NAME, lock_fd)
        except (BoundaryError, LockDisciplineError, OSError) as exc:
            _emit_admitted_or_plain_err(
                stderr, "boundary_lost", f"{type(exc).__name__}: {exc}", escape=escape
            )
            return lock_fd, 1

        return lock_fd, None
    except BaseException as exc:
        _close_fds((lock_fd,), exc)
        raise


def _verify_reuse_boundary_fence(
    cfg: _CliConfig,
    stg_fd: int,
    lock_fd: int,
    stderr: TextIO,
    *,
    escape: Mapping[str, Any] | None,
    src_fd: int | None = None,
    src_mnt_id: int | None = None,
    probes: _TestProbes | None = None,
    include_source: bool = False,
) -> int | None:
    """Verify staging fd and lock identity, plus source fd when ``include_source`` is True."""
    try:
        qmt_fsroot.assert_fd_still_at(cfg.norm_dest, stg_fd, label="--dest")
        qmt_fsroot.assert_lock_still_held(stg_fd, qmt_fetch_run.STAGING_LOCK_NAME, lock_fd)
        if include_source:
            assert src_fd is not None
            _call_assert_source_fd_still_at(
                cfg.norm_src,
                src_fd,
                expected_mount_id=src_mnt_id,
                probes=probes,
            )
    except MountProbeUnavailableError as exc:
        _emit_admitted_or_plain_err(
            stderr,
            "FAIL_SOURCE_BOUNDARY",
            f"mount_table_unavailable: {exc}",
            escape=escape,
        )
        return 1
    except (BoundaryError, LockDisciplineError, OSError) as exc:
        _emit_admitted_or_plain_err(
            stderr,
            "boundary_lost",
            f"{type(exc).__name__}: {exc}",
            escape=escape,
        )
        return 1
    return None


def _run_reuse(
    cfg: _CliConfig,
    *,
    probes: _TestProbes | None,
    stdout: TextIO,
    stderr: TextIO,
) -> int:
    try:
        stg_fd = qmt_fsroot.open_root(cfg.norm_dest, create_leaf=False)
    except PathEscapeError as exc:
        _emit_err(stderr, f"FAIL_STAGING_INTEGRITY: staging_path_escape: {exc}")
        return 1
    except OSError as exc:
        _emit_err(stderr, f"os_error: 打开 --dest {cfg.norm_dest!r} 失败: {exc}")
        return 1

    lock_fd: int | None = None
    src_fd: int | None = None
    pending: BaseException | None = None
    try:
        # Step 2: Pre-lock read-only owner verification
        try:
            owner = qmt_fsroot.verify_owner_marker(
                stg_fd,
                qmt_fetch_run.STAGING_OWNER_MARKER,
                expect_tool="qmt_fetch",
                self_field="dest",
                self_value=cfg.norm_dest,
            )
        except PathEscapeError as exc:
            _emit_err(stderr, f"FAIL_STAGING_INTEGRITY: staging_path_escape: {exc}")
            return 1
        except (MarkerInvalidError, NotARegularFileError, RecursionError):
            return _handle_unclaimed_dir(stg_fd, cfg.norm_dest, stderr)
        except OSError as exc:
            _emit_err(stderr, f"os_error: 读取归属标记失败: {exc}")
            return 1

        if owner.get("seed") != cfg.seed:
            _emit_err(
                stderr,
                f"FAIL_MANIFEST_INVALID: seed_mismatch: 归属标记 seed={owner.get('seed')!r} 与 --seed={cfg.seed!r} 不符。",
            )
            return 1

        # Step 3: Attempt non-creating reuse lock
        missing_lock = False
        try:
            lock_fd = qmt_fsroot.acquire_lock(
                stg_fd,
                qmt_fetch_run.STAGING_LOCK_NAME,
                tool="qmt_fetch",
                write_holder=False,
                create=False,
            )
        except LockFileMissingError:
            missing_lock = True
        except LockUnavailableError as exc:
            _emit_err(stderr, f"LockUnavailableError: {exc}")
            return 1
        except LockDisciplineError as exc:
            _emit_err(stderr, f"FAIL_STAGING_INTEGRITY: LockDisciplineError: {exc}")
            return 1
        except OSError as exc:
            _emit_err(stderr, f"os_error: 获取锁失败: {exc}")
            return 1

        if not missing_lock:
            post_rc = _verify_owner_post_lock(stg_fd, cfg, stderr)
            if post_rc is not None:
                return post_rc

        manifest_res = _read_and_validate_reuse_manifest(stg_fd, cfg, stderr)
        if isinstance(manifest_res, int):
            return manifest_res
        mode, existing_manifest, existing_digest = manifest_res

        admitted_escape: dict[str, str] | None = None
        identity: SourceMountIdentity | None = None
        mount_proof: SourceMountProof | None = None
        src_mnt_id: int | None = None
        try:
            src_fd, identity, mount_proof = _call_verify_source_boundary(
                cfg,
                stg_fd,
                mode=mode,
                manifest=existing_manifest,
                keep_escape=True,
                probes=probes,
            )
        except SourceBoundaryError as exc:
            if exc.admitted_source_root and exc.admitted_src_fd is not None:
                src_fd = exc.admitted_src_fd
                src_mnt_id = exc.admitted_src_mount_id
                admitted_escape = exc.escape
            else:
                if exc.admitted_src_fd is not None:
                    src_fd = exc.admitted_src_fd
                return _emit_source_boundary_error(stderr, exc)

        if admitted_escape is None:
            assert identity is not None and mount_proof is not None and src_fd is not None
            try:
                src_mnt_id = _call_verify_mount_proof(
                    mount_proof,
                    src_fd,
                    identity=identity,
                    require_snapshot=(cfg.snapshot_gmt_token is not None),
                    probes=probes,
                )
            except MountProbeUnavailableError as exc:
                _emit_err(stderr, f"FAIL_SOURCE_BOUNDARY: mount_table_unavailable: {exc}")
                return 1
            except qmt_source_boundary.SnapshotTokenMismatchError as exc:
                _emit_err(stderr, f"FAIL_SOURCE_BOUNDARY: snapshot_token_mismatch: {exc}")
                return 1
            except (qmt_source_boundary.MountIdentityMismatchError, ValueError) as exc:
                _emit_err(stderr, f"FAIL_SOURCE_BOUNDARY: mount_identity_mismatch: {exc}")
                return 1

        if missing_lock:
            lock_fd, rec_rc = _recreate_missing_lock_post_admission(
                stg_fd, cfg, stderr, escape=admitted_escape
            )
            if rec_rc is not None:
                return rec_rc

        # Step 4: Boundary, lock, and source mount probe fence using pinned src_mnt_id
        assert lock_fd is not None and src_fd is not None
        step4_rc = _verify_reuse_boundary_fence(
            cfg,
            stg_fd,
            lock_fd,
            stderr,
            escape=admitted_escape,
            src_fd=src_fd,
            src_mnt_id=src_mnt_id,
            probes=probes,
            include_source=True,
        )
        if step4_rc is not None:
            return step4_rc

        # Step 5: Unconditional post-boundary manifest re-verification under lock
        reverify_rc = _reverify_manifest_unchanged(
            stg_fd,
            cfg,
            stderr,
            expected_mode=mode,
            expected_digest=existing_digest,
            escape=admitted_escape,
        )
        if reverify_rc is not None:
            return reverify_rc

        # Step 6: Final local staging & lock identity fence immediately before .holder
        step6_rc = _verify_reuse_boundary_fence(
            cfg,
            stg_fd,
            lock_fd,
            stderr,
            escape=admitted_escape,
            include_source=False,
        )
        if step6_rc is not None:
            return step6_rc

        # All admission gates, manifest validations, and boundary checks passed -> publish .holder
        try:
            qmt_fsroot.write_lock_holder(stg_fd, qmt_fetch_run.STAGING_LOCK_NAME, tool="qmt_fetch")
        except PathEscapeError as exc:
            _emit_admitted_or_plain_err(
                stderr,
                "FAIL_STAGING_INTEGRITY",
                f"staging_path_escape: {exc}",
                escape=admitted_escape,
            )
            return 1
        except OSError as exc:
            _emit_admitted_or_plain_err(
                stderr,
                "os_error",
                f"写入锁持有者文件失败: {exc}",
                escape=admitted_escape,
            )
            return 1

        if admitted_escape is not None:
            assert existing_digest is not None
            report = _call_record_admitted_escape(
                src_fd,
                stg_fd,
                lock_fd,
                cfg,
                expected_manifest_digest=existing_digest,
                escape=admitted_escape,
                expected_src_mount_id=src_mnt_id,
                probes=probes,
            )
            return _emit_run_report(report, stdout=stdout, stderr=stderr)

        assert identity is not None and mount_proof is not None
        report = _call_run_fetch(
            src_fd,
            stg_fd,
            lock_fd,
            cfg,
            source_mount=identity.as_manifest_source_mount(),
            mount_proof=mount_proof,
            expected_mode=mode,
            expected_manifest_digest=existing_digest,
            expected_export_log_sha256=(identity.export_log_sha256 if mode == "baseline" else None),
            probes=probes,
        )
        return _emit_run_report(report, stdout=stdout, stderr=stderr)
    except BaseException as exc:
        pending = exc
        raise
    finally:
        _close_fds((src_fd, lock_fd, stg_fd), pending)


def _run_cli_impl(
    argv: Sequence[str],
    *,
    probes: _TestProbes | None,
    stdout: TextIO,
    stderr: TextIO,
) -> int:
    try:
        cfg = _parse_and_validate_args(argv, stdout=stdout, stderr=stderr)
    except _CliHelpExit:
        return 0
    except _CliArgumentError as exc:
        _emit_err(stderr, f"参数错误: {exc}")
        return 2

    # Step 1: Pure string overlap check before touching --dest
    try:
        qmt_fsroot.assert_no_path_overlap({"--source": cfg.norm_src, "--dest": cfg.norm_dest})
    except BoundaryError as exc:
        _emit_err(stderr, f"FAIL_SOURCE_BOUNDARY: source_path_overlap: {exc}")
        return 1

    # Step 2: Try claiming --dest; fall back to reuse on DirectoryExistsError
    try:
        stg_fd, lock_fd = qmt_fsroot.claim_dir(
            cfg.norm_dest,
            lock_name=qmt_fetch_run.STAGING_LOCK_NAME,
            marker_name=qmt_fetch_run.STAGING_OWNER_MARKER,
            marker_payload={"tool": "qmt_fetch", "dest": cfg.norm_dest, "seed": cfg.seed},
            tool="qmt_fetch",
            self_field="dest",
        )
    except DirectoryExistsError:
        return _run_reuse(cfg, probes=probes, stdout=stdout, stderr=stderr)
    except PathDisciplineError as exc:
        _emit_err(stderr, f"参数错误: {exc}")
        return 2
    except PathEscapeError as exc:
        _emit_err(stderr, f"FAIL_STAGING_INTEGRITY: staging_path_escape: {exc}")
        return 1
    except LockUnavailableError as exc:
        _emit_err(stderr, f"LockUnavailableError: {exc}")
        return 1
    except LockDisciplineError as exc:
        _emit_err(stderr, f"FAIL_STAGING_INTEGRITY: LockDisciplineError: {exc}")
        return 1
    except MarkerInvalidError as exc:
        _emit_err(stderr, f"FAIL_STAGING_INTEGRITY: owner_marker_invalid: {exc}")
        return 1
    except BoundaryError as exc:
        _emit_err(stderr, f"boundary_lost: {exc}")
        return 1
    except OSError as exc:
        _emit_err(stderr, f"os_error: 认领 --dest 失败: {exc}")
        return 1

    return _run_fresh_claim(stg_fd, lock_fd, cfg, probes=probes, stdout=stdout, stderr=stderr)


def main(argv: Sequence[str] | None = None) -> int:
    """Production CLI entrypoint using system mount and fd probes exclusively."""
    effective_argv = list(sys.argv[1:] if argv is None else argv)
    return _run_cli_impl(
        effective_argv,
        probes=None,
        stdout=sys.stdout,
        stderr=sys.stderr,
    )


def _run_cli_for_test(
    argv: Sequence[str],
    *,
    mount_table_reader: Callable[[], Sequence[MountEntry] | str] | None = None,
    fd_mount_id_reader: Callable[[int], int | None] | None = None,
    stat_fn: Callable[[str], os.stat_result] | None = None,
    fstatvfs_fn: Callable[[int], Any] | None = None,
) -> tuple[int, str, str]:
    """Private test-only CLI runner accepting probe hooks (never in __all__ or main)."""
    out_buf = io.StringIO()
    err_buf = io.StringIO()
    probes = _TestProbes(
        mount_table_reader=mount_table_reader,
        fd_mount_id_reader=fd_mount_id_reader,
        stat_fn=stat_fn,
        fstatvfs_fn=fstatvfs_fn,
    )
    rc = _run_cli_impl(
        list(argv),
        probes=probes,
        stdout=out_buf,
        stderr=err_buf,
    )
    return rc, out_buf.getvalue(), err_buf.getvalue()
