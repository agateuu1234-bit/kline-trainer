# backend/qmt_fetch.py
"""Streaming QMT CSV copy engine and thin CLI backed by qmt_staging.

Spec: docs/superpowers/specs/2026-12-03-qmt-pipeline-replacement-architecture.md (§6.4–§6.5).
"""
from __future__ import annotations

import argparse
import contextlib
import errno
import os
import posixpath
import re
import stat
import sys
from collections.abc import Callable, Sequence
from dataclasses import dataclass
from typing import Any, NoReturn, TextIO

import qmt_fsroot
import qmt_ingest
import qmt_normalize
import qmt_pool
import qmt_staging

PERIOD_DIRS = ("1分钟K线_前复权", "日K线_前复权")
_NONNEG_INT_RE = re.compile(r"^[0-9]+\Z")
_GMT_TOKEN_RE = re.compile(r"^@GMT-\d{4}\.\d{2}\.\d{2}-\d{2}\.\d{2}\.\d{2}\Z")


class _CliArgumentError(Exception):
    """Raised on invalid or conflicting CLI arguments (exit code 2)."""


class _CliHelpExit(Exception):
    """Raised when --help/-h is requested (exit code 0)."""


@dataclass(frozen=True)
class FetchOptions:
    """Validated options for executing a QMT fetch batch."""

    source: str
    staging_root: str
    seed: str
    quota: dict[str, int] | None = None
    max_bytes: int = qmt_staging.DEFAULT_MAX_BYTES
    verify_existing: bool = True
    confirm_no_export_window: bool = False
    snapshot_gmt_token: str | None = None
    allow_ephemeral_fs_for_test: bool = False
    fs_type_probe: Callable[[int | str], str] | None = None
    source_readonly_probe: Callable[[int], bool] | None = None
    on_stage: Callable[[str, str | None], None] | None = None


@dataclass(frozen=True)
class FetchResult:
    """Structured outcome of `run_fetch`."""

    exit_code: int
    status: str
    source_verified: int
    committed_count: int
    failed_count: int
    cap_hit: bool
    message: str = ""


class _CliArgumentParser(argparse.ArgumentParser):
    """ArgumentParser subclass routing messages to explicit streams without sys.exit."""

    def __init__(
        self, *args: Any, out_stream: TextIO, err_stream: TextIO, **kwargs: Any
    ) -> None:
        self._out_stream = out_stream
        self._err_stream = err_stream
        super().__init__(*args, **kwargs)

    def _print_message(self, message: str, file: TextIO | None = None) -> None:
        if not message:
            return
        target = self._out_stream if file is sys.stdout else self._err_stream
        target.write(qmt_staging.redact_smb_credentials(message))

    def exit(self, status: int = 0, message: str | None = None) -> NoReturn:
        if status == 0:
            raise _CliHelpExit(message or "")
        raise _CliArgumentError((message or f"argument error (status={status})").strip())

    def error(self, message: str) -> NoReturn:
        if "unrecognized arguments:" in message:
            raise _CliArgumentError("存在未识别的命令行参数")
        if "invalid " in message and " value:" in message:
            raise _CliArgumentError("命令行参数值格式非法")
        raise _CliArgumentError(qmt_staging.redact_smb_credentials(message))


def _parse_quota_arg(raw: str | None) -> dict[str, int] | None:
    if raw is None:
        return None
    if not raw:
        raise _CliArgumentError("--quota 不能为空；格式为 SH=..,SZ=..,BJ=..")
    out: dict[str, int] = {}
    for item in raw.split(","):
        if "=" not in item:
            raise _CliArgumentError("--quota 项缺少 '='，期望 MARKET=INT")
        mk, val_str = item.split("=", 1)
        if mk not in qmt_pool.MARKETS:
            raise _CliArgumentError(
                f"--quota 出现未知市场，只允许 {list(qmt_pool.MARKETS)}"
            )
        if mk in out:
            raise _CliArgumentError(f"--quota 市场 {mk!r} 重复")
        if _NONNEG_INT_RE.match(val_str) is None:
            raise _CliArgumentError(f"--quota[{mk}] 必须是非负整数")
        out[mk] = int(val_str, 10)
    return qmt_pool.resolve_quota(out)


def _parse_max_bytes_arg(raw: str | None) -> int:
    if raw is None:
        return qmt_staging.DEFAULT_MAX_BYTES
    if _NONNEG_INT_RE.match(raw) is None:
        raise _CliArgumentError("--max-bytes 必须是非负整数")
    val = int(raw, 10)
    if val <= 0:
        raise _CliArgumentError("--max-bytes 必须是正整数")
    return val


def parse_args(
    argv: Sequence[str], *, stdout: TextIO, stderr: TextIO
) -> FetchOptions:
    """Parse and validate CLI arguments without performing any filesystem IO."""
    parser = _CliArgumentParser(
        prog="qmt_fetch",
        add_help=True,
        allow_abbrev=False,
        out_stream=stdout,
        err_stream=stderr,
    )
    parser.add_argument("--source", required=True, help="只读导出源绝对路径")
    parser.add_argument("--dest", required=True, help="本地 staging 目标绝对路径")
    parser.add_argument("--seed", required=True, help="确定性随机池种子（非空）")
    parser.add_argument("--quota", default=None, help="市场配额，如 SH=120,SZ=160,BJ=120")
    parser.add_argument(
        "--max-bytes", default=None, dest="max_bytes_raw", help="staging CSV 载荷字节上限"
    )
    parser.add_argument(
        "--skip-existing-verify", action="store_true", help="跳过既有已提交文件 SHA-256 复校"
    )
    parser.add_argument("--snapshot-gmt-token", default=None, help="SMB 快照 @GMT-... 凭据")
    parser.add_argument(
        "--confirm-no-export-window", action="store_true", help="确认导出窗口已关闭"
    )
    parser.add_argument(
        "--allow-ephemeral-fs-for-test",
        action="store_true",
        help="仅测试上下文放行 tmpfs/overlay",
    )

    ns = parser.parse_args(list(argv))
    if not isinstance(ns.seed, str) or not ns.seed:
        raise _CliArgumentError("--seed 必须是非空字符串")
    if ns.snapshot_gmt_token is not None:
        if _GMT_TOKEN_RE.match(ns.snapshot_gmt_token) is None:
            raise _CliArgumentError(
                "--snapshot-gmt-token 格式必须匹配 @GMT-YYYY.MM.DD-HH.MM.SS"
            )
        if ns.confirm_no_export_window:
            raise _CliArgumentError(
                "--snapshot-gmt-token 与 --confirm-no-export-window 互斥，只能选其一"
            )
    norm_paths: dict[str, str] = {}
    for label, raw in (("--source", ns.source), ("--dest", ns.dest)):
        norm_err: str | None = None
        try:
            qmt_staging.reject_raw_smb_path(raw, label=label)
            norm_paths[label] = qmt_fsroot.normalize_abs_path(raw)
        except qmt_staging.StagingBoundaryError as exc:
            norm_err = qmt_staging.redact_smb_credentials(str(exc))
        except qmt_fsroot.PathDisciplineError:
            norm_err = f"{label} 必须是合法的 POSIX 绝对路径"
        if norm_err is not None:
            raise _CliArgumentError(norm_err)
    norm_src = norm_paths["--source"]
    norm_dest = norm_paths["--dest"]

    return FetchOptions(
        source=norm_src,
        staging_root=norm_dest,
        seed=ns.seed,
        quota=_parse_quota_arg(ns.quota),
        max_bytes=_parse_max_bytes_arg(ns.max_bytes_raw),
        verify_existing=not bool(ns.skip_existing_verify),
        confirm_no_export_window=bool(ns.confirm_no_export_window),
        snapshot_gmt_token=ns.snapshot_gmt_token,
        allow_ephemeral_fs_for_test=bool(ns.allow_ephemeral_fs_for_test),
    )


def _scan_period_dir(
    src_fd: int,
    period_dir: str,
    expected_period: str,
    index: dict[tuple[str, str], list[str]],
    *,
    dir_validator: Callable[[int, os.stat_result], None] | None = None,
) -> None:
    err_msg: str | None = None
    dir_fd = -1
    try:
        dir_fd = os.open(
            period_dir, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=src_fd
        )
    except FileNotFoundError:
        return
    except OSError as exc:
        if exc.errno in (errno.ELOOP, errno.ENOTDIR):
            err_msg = f"源周期目录 {period_dir!r} 非普通目录或存在符号链接"
        else:
            err_msg = f"打开源周期目录 {period_dir!r} 失败：{exc}"
    if err_msg is not None:
        qmt_staging.raise_sanitized(qmt_staging.StagingBoundaryError, err_msg)

    try:
        if dir_validator is not None:
            dir_validator(dir_fd, os.fstat(dir_fd))
        with os.scandir(dir_fd) as it:
            entries = sorted(it, key=lambda e: e.name)
        for entry in entries:
            if entry.is_symlink():
                raise qmt_staging.StagingBoundaryError(
                    f"源目录中发现符号链接：{period_dir}/{entry.name}"
                )
            try:
                code, _name, period = qmt_normalize.parse_qmt_filename(entry.name)
            except qmt_normalize.QmtSchemaError:
                continue
            if period != expected_period:
                continue
            rel = f"{period_dir}/{entry.name}"
            qmt_fsroot.split_relative_components(rel)
            index.setdefault((code, period), []).append(rel)
    finally:
        qmt_fsroot.close_fd_or_note(dir_fd, None)


def _discover_source_pairs(
    src_fd: int,
    *,
    dir_validator: Callable[[int, os.stat_result], None] | None = None,
) -> dict[tuple[str, str], list[str]]:
    index: dict[tuple[str, str], list[str]] = {}
    for period_dir, expected_period in zip(PERIOD_DIRS, ("1m", "daily"), strict=True):
        _scan_period_dir(
            src_fd, period_dir, expected_period, index, dir_validator=dir_validator
        )
    return index


def _cleanup_tmp_stock_dir(tmp_fd: int, stock_code: str) -> None:
    if not isinstance(stock_code, str) or qmt_pool.STOCK_CODE_RE.match(stock_code) is None:
        raise qmt_staging.StagingIntegrityError(f"非法股票临时目录名：{stock_code!r}")
    try:
        sub_fd = os.open(
            stock_code, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=tmp_fd
        )
    except FileNotFoundError:
        return
    try:
        with os.scandir(sub_fd) as it:
            for entry in it:
                st = entry.stat(follow_symlinks=False)
                if stat.S_ISDIR(st.st_mode):
                    raise qmt_staging.StagingBoundaryError(
                        f"tmp/{stock_code} 含非法子目录 {entry.name!r}"
                    )
                os.unlink(entry.name, dir_fd=sub_fd)
        qmt_fsroot.full_fsync(sub_fd)
    finally:
        qmt_fsroot.close_fd_or_note(sub_fd, None)
    os.rmdir(stock_code, dir_fd=tmp_fd)
    qmt_fsroot.full_fsync(tmp_fd)


def _resolve_pair_relpaths(
    index: dict[tuple[str, str], list[str]], code: str
) -> tuple[str, str]:
    m1 = index.get((code, "1m"), [])
    md = index.get((code, "daily"), [])
    if len(m1) != 1 or len(md) != 1:
        raise qmt_staging.StagingIntegrityError(
            f"源目录配对缺失或重复 ({code}: 1m={len(m1)}, daily={len(md)})"
        )
    return m1[0], md[0]


def _copy_pair_to_tmp(
    src_fd: int,
    tmp_fd: int,
    stock_code: str,
    pair: tuple[str, str],
    remaining: int,
    *,
    src_validator: Callable[[int, os.stat_result], None] | None = None,
) -> tuple[int, str, int, str]:
    rel_1m, rel_daily = pair
    created = False
    stock_tmp_fd = -1
    os.mkdir(stock_code, mode=0o755, dir_fd=tmp_fd)
    created = True
    try:
        stock_tmp_fd = os.open(
            stock_code, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=tmp_fd
        )
        b_1m, s_1m = qmt_staging._stream_copy_with_budget(
            src_fd,
            rel_1m,
            stock_tmp_fd,
            posixpath.basename(rel_1m),
            max_chunk_total=remaining,
            src_validator=src_validator,
        )
        b_daily, s_daily = qmt_staging._stream_copy_with_budget(
            src_fd,
            rel_daily,
            stock_tmp_fd,
            posixpath.basename(rel_daily),
            max_chunk_total=remaining - b_1m,
            src_validator=src_validator,
        )
        qmt_fsroot.full_fsync(stock_tmp_fd)
        qmt_fsroot.full_fsync(tmp_fd)
        return b_1m, s_1m, b_daily, s_daily
    except BaseException:
        if stock_tmp_fd >= 0:
            qmt_fsroot.close_fd_or_note(stock_tmp_fd, None)
            stock_tmp_fd = -1
        if created:
            _cleanup_tmp_stock_dir(tmp_fd, stock_code)
        raise
    finally:
        if stock_tmp_fd >= 0:
            qmt_fsroot.close_fd_or_note(stock_tmp_fd, None)


def _fire_stage_hook(options: FetchOptions, stage: str, code: str | None = None) -> None:
    if options.on_stage is not None:
        options.on_stage(stage, code)


def _process_one_slot(
    session: qmt_staging.StagingSession,
    src_fd: int,
    index: dict[tuple[str, str], list[str]],
    slot: qmt_pool.Slot,
    options: FetchOptions,
    *,
    src_validator: Callable[[int, os.stat_result], None] | None = None,
) -> str:
    """Copy and commit one slot; return 'committed', 'failed', or 'cap_hit'."""
    existing = session.get_stock_record(slot.code)
    if existing is not None and existing.status == "committed":
        return "committed"
    remaining = session.remaining_bytes()
    if remaining <= 0:
        return "cap_hit"
    prev_attempts = 0 if existing is None else existing.attempts
    boundary_msg: str | None = None

    try:
        rel_1m, rel_daily = _resolve_pair_relpaths(index, slot.code)
        sizes_and_shas = _copy_pair_to_tmp(
            src_fd,
            session.tmp_fd,
            slot.code,
            (rel_1m, rel_daily),
            remaining,
            src_validator=src_validator,
        )
    except qmt_staging.MaxBytesReached:
        return "cap_hit"
    except (
        qmt_staging.StagingBoundaryError,
        qmt_fsroot.NotARegularFileError,
        qmt_fsroot.BoundaryError,
        qmt_fsroot.PathEscapeError,
    ) as exc:
        boundary_msg = qmt_staging.sanitize_exception_text(exc)
    except (OSError, qmt_staging.StagingIntegrityError) as exc:
        session.record_stock_failure(
            slot, attempts=prev_attempts + 1, reason=qmt_staging.sanitize_exception_text(exc)
        )
        return "failed"

    if boundary_msg is not None:
        qmt_staging.raise_sanitized(qmt_staging.StagingBoundaryError, boundary_msg)

    committed_rels = (
        f"{slot.code}/{posixpath.basename(rel_1m)}",
        f"{slot.code}/{posixpath.basename(rel_daily)}",
    )
    session.record_copying(
        slot, committed_rels, sizes_and_shas, attempts=prev_attempts + 1
    )
    _fire_stage_hook(options, "after_txn1", slot.code)
    os.rename(
        slot.code,
        slot.code,
        src_dir_fd=session.tmp_fd,
        dst_dir_fd=session.committed_fd,
    )
    qmt_fsroot.full_fsync(session.committed_fd)
    qmt_fsroot.full_fsync(session.tmp_fd)
    _fire_stage_hook(options, "after_rename", slot.code)
    session.commit_stock(slot)
    _fire_stage_hook(options, "after_txn2", slot.code)
    return "committed"


def _normalize_path_sanitized(raw: str, *, label: str) -> str:
    qmt_staging.reject_raw_smb_path(raw, label=label)
    err_msg: str | None = None
    try:
        return qmt_fsroot.normalize_abs_path(raw)
    except qmt_fsroot.PathDisciplineError as exc:
        err_msg = f"{label} 路径非法：{exc}"
    if err_msg is not None:
        qmt_staging.raise_sanitized(qmt_staging.StagingBoundaryError, err_msg)
    return ""


def _is_snapshot_token_bound(norm_src: str, token: str | None) -> bool:
    if token is None:
        return True
    if _GMT_TOKEN_RE.match(token) is None:
        return False
    return token in qmt_fsroot.split_components(norm_src)


def _is_source_fd_readonly(src_fd: int, options: FetchOptions) -> bool:
    if options.source_readonly_probe is not None:
        return bool(options.source_readonly_probe(src_fd))
    return bool(os.fstatvfs(src_fd).f_flag & getattr(os, "ST_RDONLY", 0))


def _validate_snapshot_child_fd(
    root_dev: int, fd: int, st: os.stat_result, options: FetchOptions
) -> None:
    if st.st_dev != root_dev or not _is_source_fd_readonly(fd, options):
        raise qmt_staging.StagingBoundaryError(
            "--snapshot-gmt-token 检测到源子目录或载荷文件跨越挂载边界"
            "或非 ST_RDONLY 只读快照，拒绝读取"
        )


def _make_snapshot_source_validator(
    src_fd: int, options: FetchOptions
) -> Callable[[int, os.stat_result], None] | None:
    if options.snapshot_gmt_token is None:
        return None
    root_dev = os.fstat(src_fd).st_dev
    return lambda fd, st: _validate_snapshot_child_fd(root_dev, fd, st, options)


def _make_staging_source_validator(
    options: FetchOptions,
) -> Callable[[int, int, os.stat_result], None] | None:
    if options.snapshot_gmt_token is None:
        return None

    def _validate(root_fd: int, fd: int, st: os.stat_result) -> None:
        if not _is_source_fd_readonly(root_fd, options):
            raise qmt_staging.StagingBoundaryError(
                "--snapshot-gmt-token 仅允许只读挂载快照（当前源目录未处于 ST_RDONLY 只读挂载）"
            )
        _validate_snapshot_child_fd(os.fstat(root_fd).st_dev, fd, st, options)

    return _validate


def _verify_snapshot_source_preopen(norm_src: str, options: FetchOptions) -> None:
    if options.snapshot_gmt_token is None:
        return
    if not _is_snapshot_token_bound(norm_src, options.snapshot_gmt_token):
        raise qmt_staging.StagingBoundaryError(
            "--snapshot-gmt-token 必须与源路径中的 @GMT-YYYY.MM.DD-HH.MM.SS 快照目录分量精确匹配"
        )
    probe_fd = -1
    exp_fd = -1
    err_msg: str | None = None
    try:
        probe_fd = qmt_fsroot.open_root(norm_src, create_leaf=False)
        if not _is_source_fd_readonly(probe_fd, options):
            raise qmt_staging.StagingBoundaryError(
                "--snapshot-gmt-token 仅允许只读挂载快照（当前源目录未处于 ST_RDONLY 只读挂载）"
            )
        root_dev = os.fstat(probe_fd).st_dev
        with contextlib.suppress(FileNotFoundError):
            exp_fd, exp_st = qmt_staging._open_regular_probe_rel(
                probe_fd, qmt_staging.EXPORT_LOG_NAME
            )
            _validate_snapshot_child_fd(root_dev, exp_fd, exp_st, options)
    except FileNotFoundError:
        return
    except (qmt_fsroot.PathDisciplineError, qmt_fsroot.PathEscapeError, OSError) as exc:
        err_msg = f"源目录打开失败：{exc}"
    finally:
        if exp_fd >= 0:
            qmt_fsroot.close_fd_or_note(exp_fd, None)
        if probe_fd >= 0:
            qmt_fsroot.close_fd_or_note(probe_fd, None)
    if err_msg is not None:
        qmt_staging.raise_sanitized(qmt_staging.StagingBoundaryError, err_msg)


def _check_seal_window_proof(src_fd: int, norm_src: str, options: FetchOptions) -> str | None:
    if options.snapshot_gmt_token is not None:
        if not _is_snapshot_token_bound(norm_src, options.snapshot_gmt_token):
            return "--snapshot-gmt-token 与打开的源目录路径不匹配（源路径缺少精确快照分量）"
        if not _is_source_fd_readonly(src_fd, options):
            return "--snapshot-gmt-token 源目录不是只读快照，拒绝封签"
        return None
    if not options.confirm_no_export_window:
        return "缺少 --confirm-no-export-window 或 --snapshot-gmt-token 源稳定性确认"
    return None


def _seal_batch(
    session: qmt_staging.StagingSession,
    src_fd: int,
    options: FetchOptions,
    *,
    cap_hit: bool,
    norm_src: str,
) -> tuple[int, str, int, str]:
    run_now = session.load_run_state()
    if session.source_log_drifted:
        session.seal_run(status="failed", source_verified=0)
        return 1, "failed", 0, "续传前检测到源 export_log.csv 发生漂移，拒绝封签"
    proof_err = _check_seal_window_proof(src_fd, norm_src, options)
    if proof_err is not None:
        session.seal_run(status="failed", source_verified=0)
        return 1, "failed", 0, proof_err

    src_validator = _make_snapshot_source_validator(src_fd, options)
    err_msg: str | None = None
    cur_bytes = -1
    cur_sha = ""
    try:
        cur_bytes, cur_sha = qmt_staging.read_regular_file_digest(
            src_fd, qmt_staging.EXPORT_LOG_NAME, fd_validator=src_validator
        )
    except qmt_staging.StagingError as exc:
        err_msg = str(exc)

    if err_msg is not None or (cur_bytes, cur_sha) != (
        run_now.export_log_bytes,
        run_now.export_log_sha256,
    ):
        session.seal_run(status="failed", source_verified=0)
        detail = err_msg or "批尾复校检测到源 export_log.csv 发生漂移"
        return 1, "failed", 0, detail

    final_status = "stopped_cap" if cap_hit else "completed"
    session.seal_run(status=final_status, source_verified=1)
    return 0, final_status, 1, ""


def _execute_plan_slots(
    session: qmt_staging.StagingSession,
    src_fd: int,
    plan: list[qmt_pool.Slot],
    options: FetchOptions,
) -> tuple[int, int, bool]:
    committed_count = 0
    failed_count = 0
    cap_hit = False
    session.mark_running()
    if session.remaining_bytes() <= 0:
        return 0, 0, True

    src_validator = _make_snapshot_source_validator(src_fd, options)
    index = _discover_source_pairs(src_fd, dir_validator=src_validator)
    for slot in plan:
        outcome = _process_one_slot(
            session, src_fd, index, slot, options, src_validator=src_validator
        )
        if outcome == "committed":
            committed_count += 1
        elif outcome == "failed":
            failed_count += 1
        else:
            cap_hit = True
            break
    return committed_count, failed_count, cap_hit


def run_fetch(options: FetchOptions) -> FetchResult:
    """Execute one QMT fetch batch with SQLite staging and batch-end source sealing."""
    norm_src = _normalize_path_sanitized(options.source, label="--source")
    norm_dest = _normalize_path_sanitized(options.staging_root, label="--dest")
    _verify_snapshot_source_preopen(norm_src, options)
    stg_opts = qmt_staging.StagingOptions(
        source=norm_src,
        staging_root=norm_dest,
        seed=options.seed,
        max_bytes=options.max_bytes,
        verify_existing=options.verify_existing,
        allow_ephemeral_fs_for_test=options.allow_ephemeral_fs_for_test,
        fs_type_probe=options.fs_type_probe,
        source_fd_validator=_make_staging_source_validator(options),
    )
    with qmt_staging.open_staging_session(stg_opts) as session:
        run_before = session.load_run_state()
        universe = session.load_universe()
        failed_recs = session.load_failed_records()
        quota = qmt_pool.resolve_quota(options.quota)
        plan = qmt_pool.plan_batch(
            universe, run_before.cursor_map(), quota, failures=failed_recs
        )

        committed_count = failed_count = 0
        cap_hit = False
        executed = False
        src_fd = qmt_fsroot.open_root(norm_src, create_leaf=False)
        try:
            if plan and not session.source_log_drifted:
                executed = True
                committed_count, failed_count, cap_hit = _execute_plan_slots(
                    session, src_fd, plan, options
                )
            _fire_stage_hook(options, "before_seal", None)
            run_now = session.load_run_state()
            if (
                executed
                or session.source_log_drifted
                or run_now.source_verified == 0
                or run_now.status == "running"
            ):
                rc, status, verified, msg = _seal_batch(
                    session,
                    src_fd,
                    options,
                    cap_hit=cap_hit or (run_now.status == "stopped_cap" and not executed),
                    norm_src=norm_src,
                )
            else:
                rc, status, verified, msg = 0, run_now.status, run_now.source_verified, ""
            return FetchResult(
                exit_code=rc,
                status=status,
                source_verified=verified,
                committed_count=committed_count,
                failed_count=failed_count,
                cap_hit=cap_hit,
                message=qmt_staging.redact_smb_credentials(msg),
            )
        finally:
            qmt_fsroot.close_fd_or_note(src_fd, None)


def main(
    argv: Sequence[str] | None = None,
    *,
    stdout: TextIO | None = None,
    stderr: TextIO | None = None,
) -> int:
    """CLI entrypoint returning process exit code."""
    out = sys.stdout if stdout is None else stdout
    err = sys.stderr if stderr is None else stderr
    raw_argv = list(sys.argv[1:] if argv is None else argv)
    try:
        opts = parse_args(raw_argv, stdout=out, stderr=err)
    except _CliHelpExit:
        return 0
    except _CliArgumentError as exc:
        err.write(qmt_staging.redact_smb_credentials(f"参数错误：{exc}\n"))
        return 2

    err_text: str | None = None
    try:
        res = run_fetch(opts)
    except (
        qmt_staging.StagingError,
        qmt_ingest.QmtIngestRejected,
        qmt_normalize.QmtSchemaError,
        qmt_pool.PoolDataError,
        qmt_fsroot.BoundaryError,
        qmt_fsroot.PathEscapeError,
        OSError,
    ) as exc:
        err_text = qmt_staging.sanitize_exception_text(exc)
    if err_text is not None:
        err.write(f"错误：{err_text}\n")
        return 1

    if res.exit_code != 0 and res.message:
        err.write(f"错误：{res.message}\n")
    else:
        with contextlib.suppress(OSError):
            out.write(
                f"status={res.status} source_verified={res.source_verified} "
                f"committed={res.committed_count} failed={res.failed_count}\n"
            )
    return res.exit_code


if __name__ == "__main__":
    raise SystemExit(main())
