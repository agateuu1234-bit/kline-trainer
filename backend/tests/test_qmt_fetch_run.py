# backend/tests/test_qmt_fetch_run.py
"""QMT 4b Slice S4b orchestrator & surgical qmt_fetch extension tests."""
from __future__ import annotations

import copy
import errno
import hashlib
import os
import stat

import pytest

import qmt_fetch
import qmt_fsroot
from qmt_fetch import (
    INFLIGHT,
    PART,
    ByteBudget,
    MaxBytesExhausted,
    RollbackIncomplete,
    StockCopyFailed,
    build_inflight_marker,
    classify_target,
    copy_one,
    copy_stock,
)
from qmt_fsroot import (
    PathEscapeError,
    atomic_write_json,
    encode_json,
    open_root,
    parent_fd_under,
)
from qmt_manifest import MANIFEST_NAME, begin_run
from qmt_pool import Slot


# ── Local fixtures & helpers (isolated to this test module) ───────

@pytest.fixture
def roots(tmp_path):
    """Create isolated (src, stg) roots opened via open_root."""
    src_path = tmp_path / "src"
    stg_path = tmp_path / "stg"
    src_path.mkdir()
    stg_path.mkdir()
    src_fd = open_root(str(src_path))
    stg_fd = open_root(str(stg_path))
    try:
        yield src_fd, stg_fd, src_path, stg_path
    finally:
        os.close(src_fd)
        os.close(stg_fd)


def _put_source_file(src_path, rel: str, data: bytes) -> None:
    p = src_path / rel
    p.parent.mkdir(parents=True, exist_ok=True)
    p.write_bytes(data)


def _put_deep_file_via_fd(root_fd: int, rel: str, data: bytes) -> None:
    """Create nested directories and file via dir_fd (supports paths > PATH_MAX)."""
    *dirs, leaf = rel.split("/")
    cur = root_fd
    opened: list[int] = []
    try:
        for d in dirs:
            try:
                os.mkdir(d, 0o700, dir_fd=cur)
            except FileExistsError:
                pass
            nxt = os.open(d, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=cur)
            opened.append(nxt)
            cur = nxt
        fd = os.open(leaf, os.O_WRONLY | os.O_CREAT | os.O_TRUNC | os.O_NOFOLLOW, 0o600, dir_fd=cur)
        try:
            view = memoryview(data)
            while view:
                n = os.write(fd, view)
                view = view[n:]
        finally:
            os.close(fd)
    finally:
        for fd in reversed(opened):
            os.close(fd)


def _path_exists_via_fd(root_fd: int, rel: str) -> bool:
    try:
        pfd, leaf = parent_fd_under(root_fd, rel)
    except FileNotFoundError:
        return False
    try:
        os.stat(leaf, dir_fd=pfd, follow_symlinks=False)
        return True
    except FileNotFoundError:
        return False
    finally:
        os.close(pfd)


def _seed_manifest(*, universe_sh=("600000.SH", "600001.SH"), committed_bytes=None):
    export_log_bytes = b"stock,period\n600000.SH,1m\n"
    export_log_sha = hashlib.sha256(export_log_bytes).hexdigest()
    if committed_bytes is None:
        committed_bytes = len(export_log_bytes)
    manifest = {
        "manifest_version": 1,
        "seed": "s4b-task1-test",
        "source_snapshot": {
            "export_log_sha256": export_log_sha,
            "universe": {"SH": list(universe_sh), "SZ": [], "BJ": []},
        },
        "source_mount": {
            "fstype": "smbfs",
            "device": "//u@h/s",
            "source_root_relative": "",
        },
        "pool_order": {"SH": [], "SZ": [], "BJ": []},
        "cursor": {"SH": 0, "SZ": 0, "BJ": 0},
        "files": [],
        "staged_export_log": {
            "relative_path": "export_log.csv",
            "bytes": len(export_log_bytes),
            "sha256": export_log_sha,
        },
        "source_verification": "partial",
        "source_verification_evidence": {"level": "partial", "passes": []},
        "committed_bytes": committed_bytes,
    }
    return manifest, export_log_bytes


def _begin_session(stg_fd, stg_path, manifest: dict, export_log_bytes: bytes):
    atomic_write_json(stg_fd, MANIFEST_NAME, manifest, full_sync=False)
    (stg_path / "export_log.csv").write_bytes(export_log_bytes)
    return begin_run(stg_fd)


# ── Task 1: §1.2 Items 1–6 ────────────────────────────────────────


def test_inflight_constants_and_size_precheck_preserves_atomic_write_json_call(
    roots, monkeypatch
):
    src_fd, stg_fd, src_path, stg_path = roots

    assert qmt_fetch.INFLIGHT_FIELDS == (
        "code",
        "universe_idx",
        "targets",
        "parts",
        "started_at",
    )
    assert qmt_fetch.INFLIGHT_MAX_BYTES == 64 * 1024 == 65536
    assert issubclass(qmt_fetch.InflightMarkerTooLargeError, ValueError)
    assert {
        "INFLIGHT_FIELDS",
        "INFLIGHT_MAX_BYTES",
        "InflightMarkerTooLargeError",
    }.issubset(set(qmt_fetch.__all__))

    slot0 = Slot(code="600000.SH", market="SH", universe_idx=0)
    rel_1m_ok = "1分钟K线_前复权/600000.SH_浦发_1分钟K线_前复权.csv"
    rel_daily_ok = "日K线_前复权/600000.SH_浦发_日K线_前复权.csv"
    marker = build_inflight_marker(slot0, rel_1m_ok, rel_daily_ok)
    assert tuple(marker.keys()) == qmt_fetch.INFLIGHT_FIELDS

    _put_source_file(src_path, rel_1m_ok, b"1m-ok" * 10)
    _put_source_file(src_path, rel_daily_ok, b"daily-ok" * 10)

    manifest, export_log_bytes = _seed_manifest()
    ledger = _begin_session(stg_fd, stg_path, manifest, export_log_bytes)
    budget = ByteBudget(limit=None, used=manifest["committed_bytes"])

    atomic_calls: list[tuple] = []
    real_atomic_write_json = qmt_fetch.atomic_write_json

    def spy_atomic_write_json(dir_fd, name, payload, **kw):
        atomic_calls.append((dir_fd, name, dict(kw)))
        return real_atomic_write_json(dir_fd, name, payload, **kw)

    monkeypatch.setattr(qmt_fetch, "atomic_write_json", spy_atomic_write_json)

    # Normal-sized marker still calls atomic_write_json(..., full_sync=True)
    status, committed = copy_stock(
        src_fd,
        stg_fd,
        slot0,
        rel_1m_ok,
        rel_daily_ok,
        manifest,
        ledger=ledger,
        budget=budget,
    )
    assert status == "committed"
    assert len(atomic_calls) == 1
    assert atomic_calls[0][1] == INFLIGHT
    assert atomic_calls[0][2].get("full_sync") is True

    # Build real deep paths exceeding INFLIGHT_MAX_BYTES without mocking build_inflight_marker
    deep_prefix = "/".join(f"d{i:02d}_" + "a" * 230 for i in range(72))
    slot1 = Slot(code="600001.SH", market="SH", universe_idx=1)
    rel_1m_big = f"1分钟K线_前复权/{deep_prefix}/600001.SH_x_1分钟K线_前复权.csv"
    rel_daily_big = f"日K线_前复权/{deep_prefix}/600001.SH_x_日K线_前复权.csv"
    assert len(encode_json(build_inflight_marker(slot1, rel_1m_big, rel_daily_big))) > 65536

    _put_deep_file_via_fd(src_fd, rel_1m_big, b"1m-big" * 5)
    _put_deep_file_via_fd(src_fd, rel_daily_big, b"daily-big" * 5)

    atomic_calls.clear()
    baseline_used = budget.used

    # Even if os.stat(INFLIGHT) raises EIO during failure handling,
    # InflightMarkerTooLargeError MUST unconditionally roll back .part & refund budget.
    real_stat = os.stat

    def failing_inflight_stat(path, *args, **kwargs):
        if path == INFLIGHT and kwargs.get("dir_fd") == stg_fd:
            raise OSError(errno.EIO, "injected stat EIO")
        return real_stat(path, *args, **kwargs)

    monkeypatch.setattr(os, "stat", failing_inflight_stat)

    with pytest.raises(qmt_fetch.InflightMarkerTooLargeError):
        copy_stock(
            src_fd,
            stg_fd,
            slot1,
            rel_1m_big,
            rel_daily_big,
            committed,
            ledger=ledger,
            budget=budget,
        )

    assert len(atomic_calls) == 0, "must fail pre-check before calling atomic_write_json"
    assert budget.used == baseline_used, "budget.used must be refunded even if stat(INFLIGHT) EIO"
    assert not _path_exists_via_fd(stg_fd, rel_1m_big + PART)
    assert not _path_exists_via_fd(stg_fd, rel_daily_big + PART)
    assert not (stg_path / INFLIGHT).exists()

    monkeypatch.undo()
    monkeypatch.setattr(qmt_fetch, "atomic_write_json", spy_atomic_write_json)
    atomic_calls.clear()

    # Rollback hitting S_ISLNK on .part during InflightMarkerTooLargeError raises RollbackIncomplete(PathEscapeError)
    outside = stg_path / "outside.bin"
    outside.write_bytes(b"outside")

    def plant_part_symlink_before_marker(stage: str) -> None:
        if stage == "before_marker":
            pfd, leaf = parent_fd_under(stg_fd, rel_1m_big + PART)
            try:
                os.unlink(leaf, dir_fd=pfd)
                os.symlink(str(outside), leaf, dir_fd=pfd)
            finally:
                os.close(pfd)

    with pytest.raises(RollbackIncomplete) as ei_sym:
        copy_stock(
            src_fd,
            stg_fd,
            slot1,
            rel_1m_big,
            rel_daily_big,
            committed,
            ledger=ledger,
            budget=budget,
            checkpoint=plant_part_symlink_before_marker,
        )
    assert len(atomic_calls) == 0
    assert isinstance(ei_sym.value.original, qmt_fetch.InflightMarkerTooLargeError)
    assert len(ei_sym.value.errors) == 1
    assert isinstance(ei_sym.value.errors[0], PathEscapeError)
    assert getattr(ei_sym.value.errors[0], "escape_kind", None) == "staging_path_escape"
    assert budget.used == baseline_used
    assert not _path_exists_via_fd(stg_fd, rel_daily_big + PART)

    # Restore clean staging part dir by removing planted symlink so next check tests EIO
    pfd, leaf = parent_fd_under(stg_fd, rel_1m_big + PART)
    try:
        os.unlink(leaf, dir_fd=pfd)
    finally:
        os.close(pfd)

    # Rollback hitting EIO on .part unlink during InflightMarkerTooLargeError raises RollbackIncomplete(OSError)
    real_unlink = os.unlink

    def failing_part_unlink(path, *args, **kwargs):
        if isinstance(path, str) and path.endswith(PART):
            raise OSError(errno.EIO, "injected part unlink EIO")
        return real_unlink(path, *args, **kwargs)

    monkeypatch.setattr(os, "unlink", failing_part_unlink)

    with pytest.raises(RollbackIncomplete) as ei_eio:
        copy_stock(
            src_fd,
            stg_fd,
            slot1,
            rel_1m_big,
            rel_daily_big,
            committed,
            ledger=ledger,
            budget=budget,
        )
    assert isinstance(ei_eio.value.original, qmt_fetch.InflightMarkerTooLargeError)
    assert any(isinstance(e, OSError) and e.errno == errno.EIO for e in ei_eio.value.errors)
    assert budget.used == baseline_used


def test_remove_inflight_marker_distinguishes_unlink_vs_sync_failure(roots, monkeypatch):
    _src_fd, stg_fd, _src_path, stg_path = roots
    assert "remove_inflight_marker" in qmt_fetch.__all__

    # FileNotFoundError returns cleanly without note
    qmt_fetch.remove_inflight_marker(stg_fd)
    qmt_fetch.remove_inflight_marker(stg_fd, full_sync=True)

    # unlink raising EIO re-raises WITHOUT marker_deletion_durability=uncertain
    (stg_path / INFLIGHT).write_text("{}")
    real_unlink = os.unlink

    def exploding_unlink(path, *args, **kwargs):
        if path == INFLIGHT and kwargs.get("dir_fd") == stg_fd:
            raise OSError(errno.EIO, "unlink failed")
        return real_unlink(path, *args, **kwargs)

    monkeypatch.setattr(os, "unlink", exploding_unlink)
    with pytest.raises(OSError) as ei_unlink:
        qmt_fetch.remove_inflight_marker(stg_fd, full_sync=True)
    assert ei_unlink.value.errno == errno.EIO
    assert "marker_deletion_durability=uncertain" not in getattr(
        ei_unlink.value, "__notes__", ()
    )
    assert (stg_path / INFLIGHT).exists()
    monkeypatch.undo()

    # unlink succeeds + full_fsync (full_sync=True) raising EIO adds exact note
    (stg_path / INFLIGHT).write_text("{}")

    def exploding_full_fsync(fd):
        raise OSError(errno.EIO, "full_fsync failed")

    monkeypatch.setattr(qmt_fsroot, "full_fsync", exploding_full_fsync)
    with pytest.raises(OSError) as ei_full:
        qmt_fetch.remove_inflight_marker(stg_fd, full_sync=True)
    assert ei_full.value.errno == errno.EIO
    assert not (stg_path / INFLIGHT).exists()
    assert "marker_deletion_durability=uncertain" in ei_full.value.__notes__
    monkeypatch.undo()

    # unlink succeeds + fsync_dir (full_sync=False) raising EIO adds exact note
    (stg_path / INFLIGHT).write_text("{}")

    def exploding_fsync_dir(fd):
        raise OSError(errno.EIO, "fsync_dir failed")

    monkeypatch.setattr(qmt_fetch, "fsync_dir", exploding_fsync_dir)
    with pytest.raises(OSError) as ei_dir:
        qmt_fetch.remove_inflight_marker(stg_fd, full_sync=False)
    assert ei_dir.value.errno == errno.EIO
    assert not (stg_path / INFLIGHT).exists()
    assert "marker_deletion_durability=uncertain" in ei_dir.value.__notes__
    monkeypatch.undo()

    # Legacy _remove_inflight_marker delegates with full_sync=False
    (stg_path / INFLIGHT).write_text("{}")
    fsync_calls: list[int] = []
    real_fsync_dir = qmt_fetch.fsync_dir

    def spy_fsync_dir(fd):
        fsync_calls.append(fd)
        return real_fsync_dir(fd)

    monkeypatch.setattr(qmt_fetch, "fsync_dir", spy_fsync_dir)
    qmt_fetch._remove_inflight_marker(stg_fd)
    assert fsync_calls == [stg_fd]
    assert not (stg_path / INFLIGHT).exists()
    monkeypatch.undo()

    # PathEscapeError gets escape_kind = "staging_path_escape"
    (stg_path / INFLIGHT).write_text("{}")

    def escaping_unlink(path, *args, **kwargs):
        if path == INFLIGHT:
            raise PathEscapeError(relative_path=INFLIGHT, component=INFLIGHT, errno=errno.ELOOP)
        return real_unlink(path, *args, **kwargs)

    monkeypatch.setattr(os, "unlink", escaping_unlink)
    with pytest.raises(PathEscapeError) as ei_esc:
        qmt_fetch.remove_inflight_marker(stg_fd, full_sync=True)
    assert ei_esc.value.escape_kind == "staging_path_escape"
    assert "marker_deletion_durability=uncertain" not in getattr(
        ei_esc.value, "__notes__", ()
    )


def test_probe_inflight_marker_tristate_and_legacy_delegation(roots, monkeypatch):
    _src_fd, stg_fd, _src_path, stg_path = roots
    assert "probe_inflight_marker" in qmt_fetch.__all__

    # Absent
    assert qmt_fetch.probe_inflight_marker(stg_fd) == ("absent", None)
    assert qmt_fetch._inflight_marker_on_disk(stg_fd) is False

    # Present (regular file)
    (stg_path / INFLIGHT).write_text("{}")
    assert qmt_fetch.probe_inflight_marker(stg_fd) == ("present", None)
    assert qmt_fetch._inflight_marker_on_disk(stg_fd) is True
    (stg_path / INFLIGHT).unlink()

    # Present (symlink — follow_symlinks=False does not return absent even if dangling)
    (stg_path / INFLIGHT).symlink_to(stg_path / "does_not_exist")
    assert qmt_fetch.probe_inflight_marker(stg_fd) == ("present", None)
    assert qmt_fetch._inflight_marker_on_disk(stg_fd) is True
    (stg_path / INFLIGHT).unlink()

    # Probe error (EIO)
    injected = OSError(errno.EIO, "injected stat EIO")
    real_stat = os.stat

    def failing_stat(path, *args, **kwargs):
        if path == INFLIGHT and kwargs.get("dir_fd") == stg_fd:
            raise injected
        return real_stat(path, *args, **kwargs)

    monkeypatch.setattr(os, "stat", failing_stat)
    state, err = qmt_fetch.probe_inflight_marker(stg_fd)
    assert state == "probe_error"
    assert err is injected
    assert qmt_fetch._inflight_marker_on_disk(stg_fd) is True


def test_escape_normalization_and_cleanup_part_symlink_hardening(roots):
    src_fd, stg_fd, src_path, stg_path = roots

    # 1. _open_source_leaf: middle-dir symlink & leaf symlink
    outside_src = src_path.parent / "outside_src"
    outside_src.mkdir()
    (outside_src / "600000.SH_x_1分钟K线_前复权.csv").write_bytes(b"outside")
    (src_path / "mid_link").symlink_to(outside_src)
    rel_src_mid = "mid_link/600000.SH_x_1分钟K线_前复权.csv"

    with pytest.raises(PathEscapeError) as ei_src_mid:
        qmt_fetch._open_source_leaf(src_fd, rel_src_mid)
    assert ei_src_mid.value.relative_path == rel_src_mid
    assert ei_src_mid.value.component == "mid_link"
    assert ei_src_mid.value.escape_kind == "source_path_escape"

    (src_path / "1m").mkdir()
    leaf_src = "600000.SH_x_1分钟K线_前复权.csv"
    rel_src_leaf = f"1m/{leaf_src}"
    (src_path / rel_src_leaf).symlink_to(outside_src / leaf_src)

    with pytest.raises(PathEscapeError) as ei_src_leaf:
        qmt_fetch._open_source_leaf(src_fd, rel_src_leaf)
    assert ei_src_leaf.value.relative_path == rel_src_leaf
    assert ei_src_leaf.value.component == leaf_src
    assert ei_src_leaf.value.errno == errno.ELOOP
    assert ei_src_leaf.value.escape_kind == "source_path_escape"

    # 2. classify_target: middle-dir symlink & leaf symlink
    outside_stg = stg_path.parent / "outside_stg"
    outside_stg.mkdir()
    (outside_stg / "target.csv").write_bytes(b"x")
    (stg_path / "mid_stg_link").symlink_to(outside_stg)
    rel_stg_mid = "mid_stg_link/target.csv"

    with pytest.raises(PathEscapeError) as ei_stg_mid:
        classify_target(stg_fd, rel_stg_mid, None)
    assert ei_stg_mid.value.relative_path == rel_stg_mid
    assert ei_stg_mid.value.component == "mid_stg_link"
    assert ei_stg_mid.value.escape_kind == "staging_path_escape"

    (stg_path / "1m").mkdir()
    leaf_stg = "600000.SH_x_1分钟K线_前复权.csv"
    rel_stg_leaf = f"1m/{leaf_stg}"
    (stg_path / rel_stg_leaf).symlink_to(outside_stg / "target.csv")

    with pytest.raises(PathEscapeError) as ei_stg_leaf:
        classify_target(stg_fd, rel_stg_leaf, None)
    assert ei_stg_leaf.value.relative_path == rel_stg_leaf
    assert ei_stg_leaf.value.component == leaf_stg
    assert ei_stg_leaf.value.errno == errno.ELOOP
    assert ei_stg_leaf.value.escape_kind == "staging_path_escape"

    # 3. Staging part & marker helpers set full relative_path + staging_path_escape
    part_leaf_rel = f"1m/{leaf_stg}{PART}"
    (stg_path / part_leaf_rel).symlink_to(outside_stg / "target.csv")
    with pytest.raises(PathEscapeError) as ei_open_part:
        qmt_fetch._open_part(stg_fd, part_leaf_rel, flags=os.O_RDONLY)
    assert ei_open_part.value.relative_path == part_leaf_rel
    assert ei_open_part.value.escape_kind == "staging_path_escape"

    with pytest.raises(PathEscapeError) as ei_nonreg_mid:
        qmt_fetch._part_is_non_regular(stg_fd, rel_stg_mid + PART)
    assert ei_nonreg_mid.value.relative_path == rel_stg_mid + PART
    assert ei_nonreg_mid.value.escape_kind == "staging_path_escape"

    with pytest.raises(PathEscapeError) as ei_pub_mid:
        qmt_fetch._publish_part(stg_fd, rel_stg_mid, ".tmp")
    assert ei_pub_mid.value.relative_path == rel_stg_mid
    assert ei_pub_mid.value.escape_kind == "staging_path_escape"

    with pytest.raises(PathEscapeError) as ei_rep_mid:
        qmt_fetch._replace_part_to_final(stg_fd, rel_stg_mid)
    assert ei_rep_mid.value.relative_path == rel_stg_mid
    assert ei_rep_mid.value.escape_kind == "staging_path_escape"

    with pytest.raises(PathEscapeError) as ei_cleanup_mid:
        qmt_fetch._cleanup_part(stg_fd, rel_stg_mid + PART)
    assert ei_cleanup_mid.value.relative_path == rel_stg_mid + PART
    assert ei_cleanup_mid.value.escape_kind == "staging_path_escape"

    (stg_path / INFLIGHT).symlink_to(outside_stg / "target.csv")
    slot = Slot(code="600000.SH", market="SH", universe_idx=0)
    with pytest.raises(PathEscapeError) as ei_marker:
        qmt_fetch._write_inflight_marker(
            stg_fd,
            slot,
            f"1m/{leaf_stg}",
            "daily/600000.SH_x_日K线_前复权.csv",
        )
    assert ei_marker.value.relative_path == INFLIGHT
    assert ei_marker.value.escape_kind == "staging_path_escape"
    (stg_path / INFLIGHT).unlink()

    # 4. _cleanup_part leaves S_ISLNK untouched AND raises PathEscapeError(ELOOP, staging_path_escape)
    part_symlink = stg_path / part_leaf_rel
    with pytest.raises(PathEscapeError) as ei_clean_sym:
        qmt_fetch._cleanup_part(stg_fd, part_leaf_rel)
    assert part_symlink.is_symlink(), "_cleanup_part must never unlink planted symlink"
    assert (outside_stg / "target.csv").read_bytes() == b"x"
    assert ei_clean_sym.value.relative_path == part_leaf_rel
    assert ei_clean_sym.value.component == leaf_stg + PART
    assert ei_clean_sym.value.errno == errno.ELOOP
    assert ei_clean_sym.value.escape_kind == "staging_path_escape"

    # 5. _cleanup_part stays silent return for non-symlink non-regular objects (FIFO & dir)
    fifo_rel = "1m/fifo.part"
    os.mkfifo(stg_path / fifo_rel)
    assert qmt_fetch._cleanup_part(stg_fd, fifo_rel) is None
    assert stat.S_ISFIFO(os.lstat(stg_path / fifo_rel).st_mode)

    dir_rel = "1m/dir.part"
    (stg_path / dir_rel).mkdir()
    assert qmt_fetch._cleanup_part(stg_fd, dir_rel) is None
    assert (stg_path / dir_rel).is_dir()

    # 6. StockCopyFailed + .part symlink rollback -> RollbackIncomplete wrapping PathEscapeError
    (stg_path / rel_stg_leaf).unlink()
    part_symlink.unlink()

    rel_1m = f"1m/{leaf_stg}"
    rel_daily = "daily/600000.SH_x_日K线_前复权.csv"
    data_1m = b"1m-data" * 10
    _put_source_file(src_path, rel_1m, data_1m)
    # daily is missing on source, so rel_daily triggers StockCopyFailed("fetch_missing_file")
    # Put rel_1m on staging as a valid tracked target (TARGET_SKIP) AND plant symlink at rel_1m.part
    (stg_path / rel_1m).write_bytes(data_1m)
    part_symlink.symlink_to(outside_stg / "target.csv")

    manifest, export_log_bytes = _seed_manifest()
    manifest["files"] = [
        {
            "stock_code": "600000.SH",
            "period": "1m",
            "relative_path": rel_1m,
            "bytes": len(data_1m),
            "sha256": hashlib.sha256(data_1m).hexdigest(),
        },
        {
            "stock_code": "600000.SH",
            "period": "daily",
            "relative_path": rel_daily,
            "bytes": 10,
            "sha256": "0" * 64,
        },
    ]
    manifest["pool_order"]["SH"] = [{"code": "600000.SH", "universe_idx": 0}]
    manifest["cursor"]["SH"] = 1
    manifest["committed_bytes"] = len(export_log_bytes) + len(data_1m) + 10
    ledger = _begin_session(stg_fd, stg_path, manifest, export_log_bytes)
    budget = ByteBudget(limit=None, used=manifest["committed_bytes"])

    with pytest.raises(RollbackIncomplete) as ei_rb:
        copy_stock(
            src_fd,
            stg_fd,
            slot,
            rel_1m,
            rel_daily,
            manifest,
            ledger=ledger,
            budget=budget,
        )
    assert isinstance(ei_rb.value.original, StockCopyFailed)
    assert ei_rb.value.original.reason == "fetch_missing_file"
    assert len(ei_rb.value.errors) == 1
    assert isinstance(ei_rb.value.errors[0], PathEscapeError)
    assert ei_rb.value.errors[0].escape_kind == "staging_path_escape"
    assert ei_rb.value.errors[0].relative_path == part_leaf_rel
    assert part_symlink.is_symlink()


def test_settle_rollback_appends_rollback_errors_across_layers(roots, monkeypatch):
    src_fd, stg_fd, src_path, stg_path = roots

    slot = Slot(code="600000.SH", market="SH", universe_idx=0)
    rel_1m = "1m/600000.SH_x_1分钟K线_前复权.csv"
    rel_daily = "daily/600000.SH_x_日K线_前复权.csv"
    data_1m = b"1m-payload" * 5
    data_daily_init = b"0123456789"
    _put_source_file(src_path, rel_1m, data_1m)
    _put_source_file(src_path, rel_daily, data_daily_init)

    manifest, export_log_bytes = _seed_manifest()
    ledger = _begin_session(stg_fd, stg_path, manifest, export_log_bytes)
    # Allow 1m + initial daily size so budget.precheck passes, then grow daily mid-copy
    # so budget.charge raises MaxBytesExhausted after .tmp is created.
    limit = manifest["committed_bytes"] + len(data_1m) + len(data_daily_init)
    budget = ByteBudget(limit=limit, used=manifest["committed_bytes"])

    monkeypatch.setattr(qmt_fetch, "_CHUNK", 8)

    real_probe_part = qmt_fetch._probe_part

    def grow_daily_after_precheck(stg_fd_, rel_):
        real_probe_part(stg_fd_, rel_)
        if rel_ == rel_daily:
            with open(src_path / rel_daily, "ab") as f:
                f.write(b"overflow-chunk")

    monkeypatch.setattr(qmt_fetch, "_probe_part", grow_daily_after_precheck)

    # 1) When daily's copy_one rolls back its .tmp, fail with EIO;
    # 2) When copy_stock rolls back rel_1m + PART, hit planted symlink (PathEscapeError).
    outside = stg_path / "outside.bin"
    outside.write_bytes(b"outside")
    real_unlink = os.unlink
    tmp_unlink_errors: list[OSError] = []

    def fail_tmp_and_plant_symlink(path, *args, **kwargs):
        if isinstance(path, str) and path.endswith(".tmp") and PART in path:
            # Replace rel_1m.part with symlink before copy_stock's rollback runs
            pfd, leaf = parent_fd_under(stg_fd, rel_1m + PART)
            try:
                os.unlink(leaf, dir_fd=pfd)
                os.symlink(str(outside), leaf, dir_fd=pfd)
            finally:
                os.close(pfd)
            err = OSError(errno.EIO, "injected tmp cleanup EIO")
            tmp_unlink_errors.append(err)
            raise err
        return real_unlink(path, *args, **kwargs)

    monkeypatch.setattr(os, "unlink", fail_tmp_and_plant_symlink)

    with pytest.raises(MaxBytesExhausted) as ei_max:
        copy_stock(
            src_fd,
            stg_fd,
            slot,
            rel_1m,
            rel_daily,
            manifest,
            ledger=ledger,
            budget=budget,
        )

    exc = ei_max.value
    assert type(exc) is MaxBytesExhausted
    assert not isinstance(exc, RollbackIncomplete)
    rb_errors = getattr(exc, "__rollback_errors__", ())
    assert len(rb_errors) == 2
    assert rb_errors[0] is tmp_unlink_errors[0]
    assert isinstance(rb_errors[1], PathEscapeError)
    assert rb_errors[1].relative_path == rel_1m + PART
    assert rb_errors[1].escape_kind == "staging_path_escape"
    assert (stg_path / (rel_1m + PART)).is_symlink()
    assert budget.used == manifest["committed_bytes"]

    # Direct _settle_rollback append test across PathEscapeError & KeyboardInterrupt
    pe = PathEscapeError(relative_path=rel_1m, component="1m", errno=errno.ELOOP)
    e1 = OSError(errno.EIO, "err1")
    e2 = OSError(errno.EACCES, "err2")
    qmt_fetch._settle_rollback(pe, [("step1", e1)])
    qmt_fetch._settle_rollback(pe, [("step2", e2)])
    assert pe.__rollback_errors__ == (e1, e2)

    ki = KeyboardInterrupt()
    qmt_fetch._settle_rollback(ki, [("step1", e1)])
    qmt_fetch._settle_rollback(ki, [("step2", e2)])
    assert ki.__rollback_errors__ == (e1, e2)


def test_copy_stock_checkpoint_and_prepare_commit_hooks(roots, monkeypatch):
    src_fd, stg_fd, src_path, stg_path = roots

    slot0 = Slot(code="600000.SH", market="SH", universe_idx=0)
    rel_1m = "1m/600000.SH_x_1分钟K线_前复权.csv"
    rel_daily = "daily/600000.SH_x_日K线_前复权.csv"
    data_1m = b"1m-data" * 10
    data_daily = b"daily-data" * 10
    _put_source_file(src_path, rel_1m, data_1m)
    _put_source_file(src_path, rel_daily, data_daily)

    manifest, export_log_bytes = _seed_manifest()
    manifest["batches"] = []
    manifest_snapshot = copy.deepcopy(manifest)
    ledger = _begin_session(stg_fd, stg_path, manifest, export_log_bytes)
    budget = ByteBudget(limit=None, used=manifest["committed_bytes"])

    # 1. before_marker raising runs outside try: _write_inflight_marker
    #    -> zero .part unlinks, zero budget.refund calls, zero marker writes
    unlink_calls: list[str] = []
    real_unlink = os.unlink

    def spy_unlink(path, *args, **kwargs):
        unlink_calls.append(str(path))
        return real_unlink(path, *args, **kwargs)

    refund_calls: list[int] = []
    real_refund = budget.refund

    def spy_refund(n: int) -> None:
        refund_calls.append(n)
        return real_refund(n)

    monkeypatch.setattr(os, "unlink", spy_unlink)
    monkeypatch.setattr(budget, "refund", spy_refund)

    class _AbortAtCheckpoint(RuntimeError):
        pass

    def abort_before_marker(stage: str) -> None:
        if stage == "before_marker":
            raise _AbortAtCheckpoint("boundary lost before_marker")

    with pytest.raises(_AbortAtCheckpoint):
        copy_stock(
            src_fd,
            stg_fd,
            slot0,
            rel_1m,
            rel_daily,
            manifest,
            ledger=ledger,
            budget=budget,
            checkpoint=abort_before_marker,
        )

    assert unlink_calls == []
    assert refund_calls == []
    assert budget.used == manifest["committed_bytes"] + len(data_1m) + len(data_daily)
    assert (stg_path / (rel_1m + PART)).is_file()
    assert (stg_path / (rel_daily + PART)).is_file()
    assert not (stg_path / INFLIGHT).exists()
    monkeypatch.undo()

    # Reset budget & clean .part for happy-path checkpoint + prepare_commit test
    (stg_path / (rel_1m + PART)).unlink()
    (stg_path / (rel_daily + PART)).unlink()
    budget = ByteBudget(limit=None, used=manifest["committed_bytes"])

    # 2. Full checkpoint order + prepare_commit(newly_pooled=True) + commit_stock spy
    events: list[str] = []
    prepare_calls: list[tuple[bool, dict]] = []
    committed_payloads: list[dict] = []

    real_commit_stock = qmt_fetch.commit_stock

    def spy_commit_stock(stg_fd_, new_manifest_, *, ledger):
        committed_payloads.append(copy.deepcopy(new_manifest_))
        return real_commit_stock(stg_fd_, new_manifest_, ledger=ledger)

    monkeypatch.setattr(qmt_fetch, "commit_stock", spy_commit_stock)

    def record_checkpoint(stage: str) -> None:
        events.append(stage)

    def prepare_new(new_manifest: dict, newly_pooled: bool) -> dict:
        prepare_calls.append((newly_pooled, copy.deepcopy(new_manifest)))
        # Intentionally mutate passed dict in-place to verify caller's manifest is isolated
        new_manifest.setdefault("batches", []).append(
            {"seed": "s4b-task1-test", "quota": {"SH": 1, "SZ": 0, "BJ": 0}, "added": [slot0.code]}
        )
        return {**new_manifest, "batches": list(new_manifest["batches"])}

    status, committed = copy_stock(
        src_fd,
        stg_fd,
        slot0,
        rel_1m,
        rel_daily,
        manifest,
        ledger=ledger,
        budget=budget,
        checkpoint=record_checkpoint,
        prepare_commit=prepare_new,
    )
    assert status == "committed"
    assert events == [
        "before_marker",
        "before_replace",
        "before_commit",
        "before_remove_marker",
    ]
    assert manifest == manifest_snapshot, "caller input manifest must not be mutated"
    assert len(prepare_calls) == 1
    assert prepare_calls[0][0] is True
    assert len(committed_payloads) == 1
    assert committed_payloads[0]["batches"] == [
        {"seed": "s4b-task1-test", "quota": {"SH": 1, "SZ": 0, "BJ": 0}, "added": [slot0.code]}
    ]
    assert committed["batches"] == committed_payloads[0]["batches"]

    # 3. Repair of already-pooled stock -> prepare_commit receives newly_pooled=False
    (stg_path / rel_1m).unlink()  # force TARGET_COPY repair on already-pooled slot0
    committed_snapshot = copy.deepcopy(committed)
    events.clear()
    prepare_calls.clear()
    committed_payloads.clear()

    def prepare_repair(new_manifest: dict, newly_pooled: bool) -> dict:
        prepare_calls.append((newly_pooled, copy.deepcopy(new_manifest)))
        # Mutate in-place to test caller isolation
        new_manifest["batches"].append({"unexpected": "should-not-hit-caller"})
        out = copy.deepcopy(new_manifest)
        out["batches"].pop()
        return out

    status2, committed2 = copy_stock(
        src_fd,
        stg_fd,
        slot0,
        rel_1m,
        rel_daily,
        committed,
        ledger=ledger,
        budget=budget,
        checkpoint=record_checkpoint,
        prepare_commit=prepare_repair,
    )
    assert status2 == "committed"
    assert events == [
        "before_marker",
        "before_replace",
        "before_commit",
        "before_remove_marker",
    ]
    assert committed == committed_snapshot, "caller input manifest must not be mutated"
    assert len(prepare_calls) == 1
    assert prepare_calls[0][0] is False
    assert committed2["batches"] == committed_snapshot["batches"]

    # 4. Mid-D6 checkpoints (before_commit / before_remove_marker) propagate immediately
    monkeypatch.undo()
    (stg_path / rel_1m).unlink()
    budget = ByteBudget(limit=None, used=committed2["committed_bytes"])
    committed_before_abort = copy.deepcopy(committed2)
    commit_calls: list[dict] = []
    real_commit = qmt_fetch.commit_stock

    def spy_commit_abort(stg_fd_, m_, *, ledger):
        commit_calls.append(m_)
        return real_commit(stg_fd_, m_, ledger=ledger)

    monkeypatch.setattr(qmt_fetch, "commit_stock", spy_commit_abort)

    def abort_before_commit(stage: str) -> None:
        if stage == "before_commit":
            raise _AbortAtCheckpoint("abort before commit")

    with pytest.raises(_AbortAtCheckpoint):
        copy_stock(
            src_fd,
            stg_fd,
            slot0,
            rel_1m,
            rel_daily,
            committed2,
            ledger=ledger,
            budget=budget,
            checkpoint=abort_before_commit,
        )
    assert commit_calls == []
    assert (stg_path / INFLIGHT).is_file()
    assert committed2 == committed_before_abort


# ── Task 2: §2.1, §2.2, D-S4b-1 Core Foundation ──────────────────


def _snapshot_tree(root_path):
    snap: dict[str, tuple[str, bytes | None]] = {}
    for p in sorted(root_path.rglob("*")):
        rel = str(p.relative_to(root_path))
        if p.is_symlink():
            snap[rel] = ("symlink", os.readlink(p).encode("utf-8"))
        elif p.is_dir():
            snap[rel] = ("dir", None)
        elif p.is_file():
            snap[rel] = ("file", p.read_bytes())
        else:
            snap[rel] = ("other", None)
    return snap


def _setup_claimed_staging(stg_fd, stg_path, *, seed: str = "s4b-task2-seed"):
    lock_fd = qmt_fsroot.acquire_lock(stg_fd, ".staging.lock", tool="qmt_fetch")
    qmt_fsroot.write_owner_marker(
        stg_fd,
        ".staging_owner.json",
        {"tool": "qmt_fetch", "dest": str(stg_path), "seed": seed},
    )
    return lock_fd


def test_validate_run_args_rejects_bad_types_and_isolates_caller_dicts(tmp_path):
    import dataclasses
    import qmt_fetch_run
    from qmt_fsroot import PathDisciplineError

    assert qmt_fetch_run.DEFAULT_MAX_BYTES == 3 * 1024 * 1024 * 1024
    assert qmt_fetch_run.STAGING_OWNER_MARKER == ".staging_owner.json"
    assert qmt_fetch_run.STAGING_LOCK_NAME == ".staging.lock"
    assert qmt_fetch_run.PERIOD_DIRS == ("1分钟K线_前复权", "日K线_前复权")
    assert [f.name for f in dataclasses.fields(qmt_fetch_run.RunReport)] == [
        "exit_code",
        "status",
        "manifest",
        "stopped_reason",
        "stopped_reason_secondary",
        "fetch_fatal_error",
        "current_escape",
        "batch_added",
        "batch_skipped",
        "batch_failed",
        "inflight_recovered",
        "committed_bytes",
        "error_type",
        "error_message",
        "rollback_errors",
        "notes",
    ]

    valid_mount = {
        "fstype": "smbfs",
        "device": "//user@host/share",
        "source_root_relative": "",
        "trace": {"nested": [1, 2]},
    }
    valid_quota = {"SH": 5, "SZ": 6, "BJ": 7}

    # Bad fds: non-int / bool / negative
    for bad_fd in (True, False, "3", 1.5, None, -1):
        with pytest.raises((TypeError, ValueError)):
            qmt_fetch_run._validate_run_args(
                bad_fd,
                2,
                lock_fd=3,
                stg_abs_path="/tmp/stg",
                seed="s1",
                source_mount=valid_mount,
            )
        with pytest.raises((TypeError, ValueError)):
            qmt_fetch_run._validate_run_args(
                1,
                bad_fd,
                lock_fd=3,
                stg_abs_path="/tmp/stg",
                seed="s1",
                source_mount=valid_mount,
            )
        with pytest.raises((TypeError, ValueError)):
            qmt_fetch_run._validate_run_args(
                1,
                2,
                lock_fd=bad_fd,
                stg_abs_path="/tmp/stg",
                seed="s1",
                source_mount=valid_mount,
            )

    # Bad max_bytes / skip_existing_verify
    for bad_mb in (True, False, -1, "100", 1.2):
        with pytest.raises((TypeError, ValueError)):
            qmt_fetch_run._validate_run_args(
                1,
                2,
                lock_fd=3,
                stg_abs_path="/tmp/stg",
                seed="s1",
                source_mount=valid_mount,
                max_bytes=bad_mb,
            )

    for bad_skip in ("false", 1, 0, None):
        with pytest.raises((TypeError, ValueError)):
            qmt_fetch_run._validate_run_args(
                1,
                2,
                lock_fd=3,
                stg_abs_path="/tmp/stg",
                seed="s1",
                source_mount=valid_mount,
                skip_existing_verify=bad_skip,
            )

    # Empty / bad seed
    for bad_seed in ("", None, 123):
        with pytest.raises((TypeError, ValueError)):
            qmt_fetch_run._validate_run_args(
                1,
                2,
                lock_fd=3,
                stg_abs_path="/tmp/stg",
                seed=bad_seed,
                source_mount=valid_mount,
            )

    # Bad stg_abs_path / src_abs_path
    for bad_path in ("relative/path", "/tmp/../escape", "/tmp/./dot", "", 123):
        with pytest.raises((TypeError, ValueError, PathDisciplineError)):
            qmt_fetch_run._validate_run_args(
                1,
                2,
                lock_fd=3,
                stg_abs_path=bad_path,
                seed="s1",
                source_mount=valid_mount,
            )
        with pytest.raises((TypeError, ValueError, PathDisciplineError)):
            qmt_fetch_run._validate_run_args(
                1,
                2,
                lock_fd=3,
                stg_abs_path="/tmp/stg",
                src_abs_path=bad_path,
                seed="s1",
                source_mount=valid_mount,
            )

    # Bad source_mount
    for bad_mount in (
        "not-a-mapping",
        {"device": "//u@h/s", "source_root_relative": ""},
        {"fstype": "smbfs", "source_root_relative": ""},
        {"fstype": "smbfs", "device": "//u@h/s"},
        {"fstype": "", "device": "//u@h/s", "source_root_relative": ""},
        {"fstype": "smbfs", "device": "", "source_root_relative": ""},
        {"fstype": "smbfs", "device": "//u@h/s", "source_root_relative": 123},
    ):
        with pytest.raises((TypeError, ValueError)):
            qmt_fetch_run._validate_run_args(
                1,
                2,
                lock_fd=3,
                stg_abs_path="/tmp/stg",
                seed="s1",
                source_mount=bad_mount,
            )

    # Invalid quota
    for bad_quota in (
        "not-a-mapping",
        [("SH", 1)],
        {"HK": 10},
        {"SH": -1},
        {"SH": True},
        {"SH": "5"},
    ):
        with pytest.raises((TypeError, ValueError)):
            qmt_fetch_run._validate_run_args(
                1,
                2,
                lock_fd=3,
                stg_abs_path="/tmp/stg",
                seed="s1",
                source_mount=valid_mount,
                quota=bad_quota,
            )

    # Valid normalization & caller mutation isolation
    validated = qmt_fetch_run._validate_run_args(
        1,
        2,
        lock_fd=3,
        stg_abs_path="/tmp//stg/",
        src_abs_path="/tmp//src/",
        seed="s1",
        source_mount=valid_mount,
        quota=valid_quota,
        max_bytes=0,
        skip_existing_verify=False,
    )
    assert validated.norm_stg_abs == "/tmp/stg"
    assert validated.norm_src_abs == "/tmp/src"
    assert validated.quota == {"SH": 5, "SZ": 6, "BJ": 7}

    valid_mount["fstype"] = "mutated"
    valid_mount["trace"]["nested"].append(999)
    valid_quota["SH"] = 999
    assert validated.source_mount["fstype"] == "smbfs"
    assert validated.source_mount["trace"]["nested"] == [1, 2]
    assert validated.quota["SH"] == 5

    # RunReport snapshot isolation & frozen attributes
    manifest, _ = _seed_manifest()
    fatal = {
        "kind": "source_path_escape",
        "relative_path": "1m/x.csv",
        "component": "x.csv",
        "errno": "ELOOP",
    }
    manifest["stopped_reason"] = "source_path_escape"
    manifest["fetch_fatal_error"] = fatal
    failed_entry = {
        "stock_code": "600000.SH",
        "market": "SH",
        "universe_idx": 0,
        "reason": "fetch_missing_file",
        "attempts": 1,
    }
    recovered = {
        "code": "600001.SH",
        "market": "SH",
        "universe_idx": 1,
        "tier": 1,
        "action": "cleaned_uncommitted",
        "rollback_count": 1,
        "converted_to_failure": False,
    }
    report = qmt_fetch_run._build_run_report(
        status="completed_with_retained_fatal",
        manifest=manifest,
        current_escape=fatal,
        batch_added=("600002.SH",),
        batch_skipped=("600003.SH",),
        batch_failed=(failed_entry,),
        inflight_recovered=recovered,
    )
    assert report.exit_code == 1
    assert report.committed_bytes == manifest["committed_bytes"]

    # Mutate caller inputs after constructing RunReport
    manifest["files"].append({"bogus": 1})
    manifest["fetch_fatal_error"]["kind"] = "mutated"
    failed_entry["attempts"] = 99
    recovered["tier"] = 3
    assert report.manifest["files"] == []
    assert report.manifest["fetch_fatal_error"]["kind"] == "source_path_escape"
    assert report.fetch_fatal_error["kind"] == "source_path_escape"
    assert report.current_escape["kind"] == "source_path_escape"
    assert report.batch_failed[0]["attempts"] == 1
    assert report.inflight_recovered["tier"] == 1

    # Mutating report.manifest["fetch_fatal_error"] does not mutate report.fetch_fatal_error
    report.manifest["fetch_fatal_error"]["component"] = "mutated_component"
    assert report.fetch_fatal_error["component"] == "x.csv"

    with pytest.raises(dataclasses.FrozenInstanceError):
        report.status = "completed"  # type: ignore[misc]


def test_startup_boundary_matrix_zero_writes_zero_begin_run(roots, monkeypatch):
    import qmt_fetch_run
    import qmt_manifest

    src_fd, stg_fd, src_path, stg_path = roots
    norm_stg = qmt_fsroot.normalize_abs_path(str(stg_path))
    norm_src = qmt_fsroot.normalize_abs_path(str(src_path))
    seed = "s4b-boundary-seed"

    begin_calls = 0

    def forbid_begin_run(*args, **kwargs):
        nonlocal begin_calls
        begin_calls += 1
        raise AssertionError("begin_run must never be called on startup boundary rejection")

    monkeypatch.setattr(qmt_manifest, "begin_run", forbid_begin_run)

    # 1. Missing .staging_owner.json -> startup_rejected
    lock_fd = qmt_fsroot.acquire_lock(stg_fd, ".staging.lock", tool="qmt_fetch")
    try:
        before = _snapshot_tree(stg_path)
        owner, report = qmt_fetch_run._check_startup_boundary(
            norm_stg, stg_fd, lock_fd, seed=seed, norm_src_abs=norm_src, src_fd=src_fd
        )
        assert owner == {}
        assert report is not None
        assert report.status == "startup_rejected"
        assert report.exit_code == 1
        assert report.manifest is None
        assert report.error_type == "MarkerInvalidError"
        assert _snapshot_tree(stg_path) == before

        # 2. Wrong seed -> startup_rejected
        qmt_fsroot.write_owner_marker(
            stg_fd,
            ".staging_owner.json",
            {"tool": "qmt_fetch", "dest": norm_stg, "seed": "wrong-seed"},
        )
        before = _snapshot_tree(stg_path)
        _, report = qmt_fetch_run._check_startup_boundary(
            norm_stg, stg_fd, lock_fd, seed=seed
        )
        assert report is not None
        assert report.status == "startup_rejected"
        assert report.exit_code == 1
        assert report.manifest is None
        assert _snapshot_tree(stg_path) == before

        # 3. Wrong dest self-field -> startup_rejected
        qmt_fsroot.write_owner_marker(
            stg_fd,
            ".staging_owner.json",
            {"tool": "qmt_fetch", "dest": "/tmp/some-other-dest", "seed": seed},
        )
        before = _snapshot_tree(stg_path)
        _, report = qmt_fetch_run._check_startup_boundary(
            norm_stg, stg_fd, lock_fd, seed=seed
        )
        assert report is not None
        assert report.status == "startup_rejected"
        assert report.exit_code == 1
        assert report.manifest is None
        assert _snapshot_tree(stg_path) == before

        # 4. NotARegularFileError (with __notes__) -> startup_rejected preserving notes
        def raise_not_regular(*args, **kwargs):
            err = qmt_fsroot.NotARegularFileError(".staging_owner.json", os.stat(stg_path))
            err.add_note("owner probe close note")
            raise err

        with monkeypatch.context() as mc:
            mc.setattr(qmt_fsroot, "verify_owner_marker", raise_not_regular)
            _, report = qmt_fetch_run._check_startup_boundary(
                norm_stg, stg_fd, lock_fd, seed=seed
            )
            assert report is not None
            assert report.status == "startup_rejected"
            assert report.exit_code == 1
            assert report.manifest is None
            assert report.error_type == "NotARegularFileError"
            assert "owner probe close note" in report.notes

        # 5. Deeply nested JSON -> real RecursionError -> startup_rejected
        (stg_path / ".staging_owner.json").unlink()
        (stg_path / ".staging_owner.json").write_text("[" * 2500 + "]" * 2500, encoding="utf-8")
        before = _snapshot_tree(stg_path)
        _, report = qmt_fetch_run._check_startup_boundary(
            norm_stg, stg_fd, lock_fd, seed=seed
        )
        assert report is not None
        assert report.status == "startup_rejected"
        assert report.exit_code == 1
        assert report.manifest is None
        assert report.error_type == "RecursionError"
        assert _snapshot_tree(stg_path) == before

        # 5b. os.read EIO + os.close EIO inside verify_owner_marker -> os_error preserving close note
        (stg_path / ".staging_owner.json").unlink()
        qmt_fsroot.write_owner_marker(
            stg_fd,
            ".staging_owner.json",
            {"tool": "qmt_fetch", "dest": norm_stg, "seed": seed},
        )
        real_read = os.read
        real_close = os.close

        def failing_owner_read(fd_arg, n_arg):
            if fd_arg not in (src_fd, stg_fd, lock_fd):
                raise OSError(errno.EIO, "owner read EIO")
            return real_read(fd_arg, n_arg)

        def failing_owner_close(fd_arg):
            if fd_arg not in (src_fd, stg_fd, lock_fd):
                real_close(fd_arg)
                raise OSError(errno.EIO, "owner close EIO")
            return real_close(fd_arg)

        with monkeypatch.context() as mc:
            mc.setattr(os, "read", failing_owner_read)
            mc.setattr(os, "close", failing_owner_close)
            _, report = qmt_fetch_run._check_startup_boundary(
                norm_stg, stg_fd, lock_fd, seed=seed
            )
            assert report is not None
            assert report.status == "os_error"
            assert report.exit_code == 1
            assert report.manifest is None
            assert report.error_type == "OSError"
            assert any("owner close EIO" in n for n in report.notes)

        # 6. Symlink .staging_owner.json -> staging_path_escape + current_escape
        outside = stg_path.parent / "outside_owner.json"
        outside.write_text('{"tool":"qmt_fetch"}', encoding="utf-8")
        (stg_path / ".staging_owner.json").unlink()
        (stg_path / ".staging_owner.json").symlink_to(outside)
        before = _snapshot_tree(stg_path)
        _, report = qmt_fetch_run._check_startup_boundary(
            norm_stg, stg_fd, lock_fd, seed=seed
        )
        assert report is not None
        assert report.status == "staging_path_escape"
        assert report.exit_code == 1
        assert report.manifest is None
        assert report.current_escape == {
            "kind": "staging_path_escape",
            "relative_path": ".staging_owner.json",
            "component": ".staging_owner.json",
            "errno": "ELOOP",
        }
        assert _snapshot_tree(stg_path) == before

        # Restore valid owner marker
        (stg_path / ".staging_owner.json").unlink()
        qmt_fsroot.write_owner_marker(
            stg_fd,
            ".staging_owner.json",
            {"tool": "qmt_fetch", "dest": norm_stg, "seed": seed},
        )

        # 7. Owner EIO -> os_error preserving __notes__
        def raise_owner_eio(*args, **kwargs):
            err = OSError(errno.EIO, "owner read EIO")
            err.add_note("owner eio note")
            raise err

        with monkeypatch.context() as mc:
            mc.setattr(qmt_fsroot, "verify_owner_marker", raise_owner_eio)
            _, report = qmt_fetch_run._check_startup_boundary(
                norm_stg, stg_fd, lock_fd, seed=seed
            )
            assert report is not None
            assert report.status == "os_error"
            assert report.exit_code == 1
            assert report.manifest is None
            assert report.error_type == "OSError"
            assert "owner eio note" in report.notes

        # Happy path succeeds
        owner_ok, report_ok = qmt_fetch_run._check_startup_boundary(
            norm_stg, stg_fd, lock_fd, seed=seed, norm_src_abs=norm_src, src_fd=src_fd
        )
        assert report_ok is None
        assert owner_ok["seed"] == seed

        # 8. Lost lock_fd (replaced lock file) & drifted src_fd -> boundary_lost
        (stg_path / ".staging.lock").unlink()
        (stg_path / ".staging.lock").write_text("replaced", encoding="utf-8")
        _, report = qmt_fetch_run._check_startup_boundary(
            norm_stg, stg_fd, lock_fd, seed=seed, norm_src_abs=norm_src, src_fd=src_fd
        )
        assert report is not None
        assert report.status == "boundary_lost"
        assert report.exit_code == 1
        assert report.manifest is None
        assert report.error_type == "LockDisciplineError"

        # Verify _assert_boundary(wrap_oserror=True) wraps OSError/FileNotFoundError in BoundaryError
        (stg_path / ".staging.lock").unlink()
        with pytest.raises(qmt_fsroot.BoundaryError) as ei_wrap:
            qmt_fetch_run._assert_boundary(
                norm_stg, stg_fd, lock_fd, wrap_oserror=True
            )
        assert isinstance(ei_wrap.value.__cause__, FileNotFoundError)

        # Restore lock and test drifted src_fd
        os.close(lock_fd)
        lock_fd = qmt_fsroot.acquire_lock(stg_fd, ".staging.lock", tool="qmt_fetch")
        moved_src = src_path.parent / "moved_src"
        src_path.rename(moved_src)
        src_path.mkdir()
        _, report = qmt_fetch_run._check_startup_boundary(
            norm_stg, stg_fd, lock_fd, seed=seed, norm_src_abs=norm_src, src_fd=src_fd
        )
        assert report is not None
        assert report.status == "boundary_lost"
        assert report.exit_code == 1
        assert report.error_type == "BoundaryError"
    finally:
        os.close(lock_fd)

    assert begin_calls == 0


def test_collect_diagnostics_staging_escape_wins_and_preserves_close_notes(
    roots, monkeypatch
):
    import qmt_fetch_run
    import qmt_manifest

    _src_fd, stg_fd, _src_path, stg_path = roots

    # 1. _escape_errno_name exact mapping & fail-closed
    assert qmt_fetch_run._escape_errno_name(errno.ELOOP) == "ELOOP"
    assert qmt_fetch_run._escape_errno_name(errno.ENOTDIR) == "ENOTDIR"
    for bad_err in (errno.EIO, True, False, "ELOOP", None):
        with pytest.raises(ValueError):
            qmt_fetch_run._escape_errno_name(bad_err)  # type: ignore[arg-type]

    # 2. Cyclic exception graph terminates + staging_path_escape beats source_path_escape
    src_pe = PathEscapeError(
        relative_path="1分钟K线_前复权/600000.SH_x_1分钟K线_前复权.csv",
        component="600000.SH_x_1分钟K线_前复权.csv",
        errno=errno.ELOOP,
    )
    src_pe.escape_kind = "source_path_escape"
    src_pe.add_note("primary source note")

    stg_pe = PathEscapeError(
        relative_path="1分钟K线_前复权/600000.SH_x_1分钟K线_前复权.csv.part",
        component="600000.SH_x_1分钟K线_前复权.csv.part",
        errno=errno.ENOTDIR,
    )
    stg_pe.escape_kind = "staging_path_escape"
    stg_pe.add_note("rollback staging note")

    rb_err = OSError(errno.EIO, "cleanup EIO")
    rb_err.add_note("shared note")
    src_pe.add_note("shared note")

    # Plant cycle via __cause__ / __context__ and attach __rollback_errors__
    cycle_inner = RuntimeError("cyclic cause")
    cycle_inner.__cause__ = src_pe
    cycle_inner.add_note("inner cycle note")
    src_pe.__context__ = cycle_inner
    src_pe.__rollback_errors__ = (rb_err, stg_pe)

    diag = qmt_fetch_run._collect_exception_diagnostics(src_pe)
    assert diag.error_type == "PathEscapeError"
    assert "600000.SH_x_1分钟K线_前复权.csv" in diag.error_message
    assert diag.current_escape == {
        "kind": "staging_path_escape",
        "relative_path": "1分钟K线_前复权/600000.SH_x_1分钟K线_前复权.csv.part",
        "component": "600000.SH_x_1分钟K线_前复权.csv.part",
        "errno": "ENOTDIR",
    }
    assert diag.rollback_errors == (
        f"OSError: {rb_err}",
        f"PathEscapeError: {stg_pe}",
    )
    assert diag.notes == (
        "primary source note",
        "shared note",
        "inner cycle note",
        "rollback staging note",
    )

    # 3. Untagged PathEscapeError inside RollbackIncomplete.errors defaults to staging_path_escape
    untagged_rb_pe = PathEscapeError(
        relative_path="日K线_前复权/600000.SH_x_日K线_前复权.csv.part",
        component="600000.SH_x_日K线_前复权.csv.part",
        errno=errno.ELOOP,
    )
    rb_exc = RollbackIncomplete(src_pe, (untagged_rb_pe,))
    diag_rb = qmt_fetch_run._collect_exception_diagnostics(rb_exc)
    assert diag_rb.error_type == "RollbackIncomplete"
    assert diag_rb.current_escape == {
        "kind": "staging_path_escape",
        "relative_path": "日K线_前复权/600000.SH_x_日K线_前复权.csv.part",
        "component": "600000.SH_x_日K线_前复权.csv.part",
        "errno": "ELOOP",
    }

    # 4. os.close failure via qmt_fetch._close_or_note in _read_manifest_with_digest
    #    surfaces in notes without replacing primary error (Review Focus #2)
    os.mkfifo(stg_path / MANIFEST_NAME)
    real_close = os.close

    def close_fails_with_eio(fd_arg):
        if fd_arg != stg_fd:
            real_close(fd_arg)
            raise OSError(errno.EIO, "close failed on manifest fd")
        return real_close(fd_arg)

    monkeypatch.setattr(os, "close", close_fails_with_eio)
    with pytest.raises(qmt_manifest.ManifestInvalidError) as ei_manifest:
        qmt_fetch_run._read_manifest_with_digest(stg_fd)
    diag_close = qmt_fetch_run._collect_exception_diagnostics(ei_manifest.value)
    assert diag_close.error_type == "ManifestInvalidError"
    assert any("close failed on manifest fd" in n for n in diag_close.notes)
    (stg_path / MANIFEST_NAME).unlink()

    # When pending is None (read succeeds), os.close EIO propagates instead of being swallowed
    (stg_path / MANIFEST_NAME).write_text("{}", encoding="utf-8")
    with pytest.raises(OSError, match="close failed on manifest fd"):
        qmt_fetch_run._read_manifest_with_digest(stg_fd)


def test_read_manifest_with_digest_size_cap_and_escape_tagging(roots, monkeypatch):
    import qmt_fetch_run
    import qmt_manifest

    _src_fd, stg_fd, _src_path, stg_path = roots

    # 1. Missing manifest -> None
    assert qmt_fetch_run._read_manifest_with_digest(stg_fd) is None

    # 2. Valid manifest -> returns (validated_dict, sha256)
    manifest, _ = _seed_manifest()
    raw_valid = encode_json(manifest)
    (stg_path / MANIFEST_NAME).write_bytes(raw_valid)
    parsed, digest = qmt_fetch_run._read_manifest_with_digest(stg_fd)
    assert parsed == manifest
    assert digest == hashlib.sha256(raw_valid).hexdigest()

    # 3. Non-regular (directory / FIFO) -> ManifestInvalidError
    (stg_path / MANIFEST_NAME).unlink()
    (stg_path / MANIFEST_NAME).mkdir()
    with pytest.raises(qmt_manifest.ManifestInvalidError):
        qmt_fetch_run._read_manifest_with_digest(stg_fd)
    (stg_path / MANIFEST_NAME).rmdir()

    os.mkfifo(stg_path / MANIFEST_NAME)
    with pytest.raises(qmt_manifest.ManifestInvalidError):
        qmt_fetch_run._read_manifest_with_digest(stg_fd)
    (stg_path / MANIFEST_NAME).unlink()

    with monkeypatch.context() as mc:
        def raise_not_reg(*args, **kwargs):
            raise qmt_fsroot.NotARegularFileError(MANIFEST_NAME, os.stat(stg_path))

        mc.setattr(qmt_fsroot, "open_regular_probe", raise_not_reg)
        with pytest.raises(qmt_manifest.ManifestInvalidError):
            qmt_fetch_run._read_manifest_with_digest(stg_fd)

    # 4. Empty / non-UTF8 / ValueError (>4300-digit int) / RecursionError -> ManifestInvalidError
    for bad_bytes in (
        b"",
        b"\xff\xfe",
        b'{"manifest_version": ' + b"9" * 5000 + b"}",
        b"[" * 2500 + b"]" * 2500,
    ):
        (stg_path / MANIFEST_NAME).write_bytes(bad_bytes)
        with pytest.raises(qmt_manifest.ManifestInvalidError):
            qmt_fetch_run._read_manifest_with_digest(stg_fd)

    # 5. Exact 64 MiB valid manifest accepted; 64 MiB + 1 rejected without reading past cap
    (stg_path / MANIFEST_NAME).write_bytes(b"{}")
    cap = 64 * 1024 * 1024
    padding = b" " * (cap - len(raw_valid))
    exact_cap_bytes = raw_valid + padding
    assert len(exact_cap_bytes) == cap

    read_offset = 0

    def stream_exact_cap(fd_arg, n_arg):
        nonlocal read_offset
        if read_offset >= len(exact_cap_bytes):
            return b""
        chunk = exact_cap_bytes[read_offset : read_offset + n_arg]
        read_offset += len(chunk)
        return chunk

    with monkeypatch.context() as mc:
        mc.setattr(os, "read", stream_exact_cap)
        parsed_cap, digest_cap = qmt_fetch_run._read_manifest_with_digest(stg_fd)
        assert parsed_cap == manifest
        assert digest_cap == hashlib.sha256(exact_cap_bytes).hexdigest()

    total_requested = 0

    def stream_over_cap(fd_arg, n_arg):
        nonlocal total_requested
        total_requested += n_arg
        return b"x" * n_arg

    with monkeypatch.context() as mc:
        mc.setattr(os, "read", stream_over_cap)
        with pytest.raises(qmt_manifest.ManifestInvalidError):
            qmt_fetch_run._read_manifest_with_digest(stg_fd)
        assert total_requested == cap + 1

    # 6. Planted symlink at fetch_manifest.json -> PathEscapeError tagged staging_path_escape
    outside = stg_path.parent / "outside_manifest.json"
    outside.write_bytes(raw_valid)
    (stg_path / MANIFEST_NAME).unlink()
    (stg_path / MANIFEST_NAME).symlink_to(outside)

    with pytest.raises(PathEscapeError) as ei_sym:
        qmt_fetch_run._read_manifest_with_digest(stg_fd)
    assert ei_sym.value.escape_kind == "staging_path_escape"
    assert ei_sym.value.relative_path == MANIFEST_NAME
    assert ei_sym.value.component == MANIFEST_NAME
    assert ei_sym.value.errno == errno.ELOOP

    # 7. Untagged PathEscapeError with empty relative_path gets tagged & relative_path filled
    def raise_untagged_escape(*args, **kwargs):
        raise PathEscapeError(relative_path="", component=MANIFEST_NAME, errno=errno.ENOTDIR)

    with monkeypatch.context() as mc:
        mc.setattr(qmt_fsroot, "open_regular_probe", raise_untagged_escape)
        with pytest.raises(PathEscapeError) as ei_untagged:
            qmt_fetch_run._read_manifest_with_digest(stg_fd)
        assert ei_untagged.value.escape_kind == "staging_path_escape"
        assert ei_untagged.value.relative_path == MANIFEST_NAME


def test_commit_stock_checked_failure_branches(roots, monkeypatch):
    import qmt_fetch_run
    import qmt_manifest

    src_fd, stg_fd, src_path, stg_path = roots
    norm_stg = qmt_fsroot.normalize_abs_path(str(stg_path))
    norm_src = qmt_fsroot.normalize_abs_path(str(src_path))
    lock_fd = _setup_claimed_staging(stg_fd, stg_path, seed="s4b-task1-test")

    try:
        # 1. Bootstrap commit: os.replace done + dir sync EIO -> os_error,
        #    manifest == disk_manifest, 1 reread, durability note
        init_manifest, _ = _seed_manifest()
        boot_ledger = begin_run(stg_fd)
        assert boot_ledger.existed is False

        reread_calls = 0
        real_reread = qmt_fetch_run._read_manifest_with_digest

        def spy_reread(fd_arg):
            nonlocal reread_calls
            reread_calls += 1
            return real_reread(fd_arg)

        monkeypatch.setattr(qmt_fetch_run, "_read_manifest_with_digest", spy_reread)

        def fail_dir_sync_after_replace(fd_arg):
            if fd_arg == stg_fd:
                raise OSError(errno.EIO, "bootstrap dir sync EIO")

        with monkeypatch.context() as mc:
            mc.setattr(qmt_fsroot, "full_fsync", fail_dir_sync_after_replace)
            res = qmt_fetch_run._commit_stock_checked(
                stg_fd,
                init_manifest,
                ledger=boot_ledger,
                last_committed_manifest=None,
                norm_stg_abs=norm_stg,
                lock_fd=lock_fd,
                norm_src_abs=norm_src,
                src_fd=src_fd,
            )
        assert isinstance(res, qmt_fetch_run.RunReport)
        assert res.status == "os_error"
        assert res.exit_code == 1
        assert reread_calls == 1
        disk_manifest, _ = real_reread(stg_fd)
        assert res.manifest == disk_manifest
        assert res.committed_bytes == disk_manifest["committed_bytes"]
        assert "commit_durability=uncertain; disk_changed=true" in res.notes

        # 2. Resume commit: pre-replace failure -> manifest == last_committed_manifest,
        #    commit_durability=not_published_or_unchanged; disk_matches_ledger=true
        resume_ledger = begin_run(stg_fd)
        last_committed = copy.deepcopy(disk_manifest)
        next_payload = copy.deepcopy(last_committed)
        next_payload["cursor"]["SH"] = 1

        reread_calls = 0

        def fail_pre_replace_commit(*args, **kwargs):
            raise OSError(errno.EIO, "pre-replace EIO")

        with monkeypatch.context() as mc:
            mc.setattr(qmt_manifest, "commit_stock", fail_pre_replace_commit)
            res2 = qmt_fetch_run._commit_stock_checked(
                stg_fd,
                next_payload,
                ledger=resume_ledger,
                last_committed_manifest=last_committed,
                norm_stg_abs=norm_stg,
                lock_fd=lock_fd,
                norm_src_abs=norm_src,
                src_fd=src_fd,
            )
        assert isinstance(res2, qmt_fetch_run.RunReport)
        assert res2.status == "os_error"
        assert res2.exit_code == 1
        assert reread_calls == 1
        assert res2.manifest == last_committed
        assert "commit_durability=not_published_or_unchanged; disk_matches_ledger=true" in res2.notes

        # 3. Resume commit failure where single reread hits planted symlink on fetch_manifest.json
        outside = stg_path.parent / "outside_commit_manifest.json"
        outside.write_text("{}", encoding="utf-8")
        reread_calls = 0

        def fail_and_plant_symlink(*args, **kwargs):
            (stg_path / MANIFEST_NAME).unlink()
            (stg_path / MANIFEST_NAME).symlink_to(outside)
            raise OSError(errno.EIO, "commit failed before reread symlink")

        with monkeypatch.context() as mc:
            mc.setattr(qmt_manifest, "commit_stock", fail_and_plant_symlink)
            res3 = qmt_fetch_run._commit_stock_checked(
                stg_fd,
                next_payload,
                ledger=resume_ledger,
                last_committed_manifest=last_committed,
                norm_stg_abs=norm_stg,
                lock_fd=lock_fd,
            )
        assert isinstance(res3, qmt_fetch_run.RunReport)
        assert res3.status == "staging_path_escape"
        assert res3.exit_code == 1
        assert reread_calls == 1
        assert res3.manifest == last_committed
        assert res3.current_escape == {
            "kind": "staging_path_escape",
            "relative_path": MANIFEST_NAME,
            "component": MANIFEST_NAME,
            "errno": "ELOOP",
        }
        assert "commit_durability=uncertain; disk_state=unverified" in res3.notes

        # 4. Custom preflight runs as sole check (no redundant lock check after preflight)
        (stg_path / MANIFEST_NAME).unlink()
        atomic_write_json(stg_fd, MANIFEST_NAME, last_committed, full_sync=False)
        resume_ledger = begin_run(stg_fd)
        assert_calls: list[str] = []
        real_assert_lock = qmt_fsroot.assert_lock_still_held

        def spy_assert_lock(*args, **kwargs):
            assert_calls.append("assert_lock")
            return real_assert_lock(*args, **kwargs)

        def custom_preflight():
            assert_calls.append("custom_preflight")
            return None

        with monkeypatch.context() as mc:
            mc.setattr(qmt_fsroot, "assert_lock_still_held", spy_assert_lock)
            committed = qmt_fetch_run._commit_stock_checked(
                stg_fd,
                next_payload,
                ledger=resume_ledger,
                last_committed_manifest=last_committed,
                norm_stg_abs=norm_stg,
                lock_fd=lock_fd,
                preflight=custom_preflight,
            )
        assert isinstance(committed, dict)
        assert committed["cursor"]["SH"] == 1
        assert assert_calls == ["custom_preflight"]

        # 5. Bootstrap pre-replace failure -> manifest is None, committed_bytes == 0
        (stg_path / MANIFEST_NAME).unlink()
        boot_ledger2 = begin_run(stg_fd)
        with monkeypatch.context() as mc:
            mc.setattr(qmt_manifest, "commit_stock", fail_pre_replace_commit)
            reread_calls = 0
            res_boot_pre = qmt_fetch_run._commit_stock_checked(
                stg_fd,
                init_manifest,
                ledger=boot_ledger2,
                last_committed_manifest=None,
                norm_stg_abs=norm_stg,
                lock_fd=lock_fd,
            )
        assert isinstance(res_boot_pre, qmt_fetch_run.RunReport)
        assert res_boot_pre.status == "os_error"
        assert res_boot_pre.manifest is None
        assert res_boot_pre.committed_bytes == 0
        assert (
            "commit_durability=not_published_or_unchanged; disk_matches_ledger=true"
            in res_boot_pre.notes
        )

        # 6. Legacy non-recovery commit backfills committed_bytes from last_committed_manifest
        legacy_m, export_log_bytes = _seed_manifest()
        del legacy_m["committed_bytes"]
        atomic_write_json(stg_fd, MANIFEST_NAME, legacy_m, full_sync=False)
        leg_ledger = begin_run(stg_fd)
        leg_next = copy.deepcopy(legacy_m)
        leg_next["cursor"]["SH"] = 1
        leg_committed = qmt_fetch_run._commit_stock_checked(
            stg_fd,
            leg_next,
            ledger=leg_ledger,
            last_committed_manifest=legacy_m,
            norm_stg_abs=norm_stg,
            lock_fd=lock_fd,
        )
        assert isinstance(leg_committed, dict)
        assert leg_committed["committed_bytes"] == len(export_log_bytes)
    finally:
        os.close(lock_fd)


def test_finalize_run_all_six_failure_branches_d_s4b_4_criterion_2f(roots, monkeypatch):
    import qmt_fetch_run
    import qmt_manifest

    src_fd, stg_fd, src_path, stg_path = roots
    norm_stg = qmt_fsroot.normalize_abs_path(str(stg_path))
    norm_src = qmt_fsroot.normalize_abs_path(str(src_path))
    lock_fd = _setup_claimed_staging(stg_fd, stg_path, seed="s4b-task1-test")

    try:
        base_manifest, export_log_bytes = _seed_manifest()
        (stg_path / "export_log.csv").write_bytes(export_log_bytes)

        def _reset_manifest(m: dict):
            if (stg_path / MANIFEST_NAME).is_symlink() or (stg_path / MANIFEST_NAME).exists():
                (stg_path / MANIFEST_NAME).unlink()
            atomic_write_json(stg_fd, MANIFEST_NAME, m, full_sync=False)
            return begin_run(stg_fd), copy.deepcopy(m)

        # Branch 1: clean_finish post-replace dir sync OSError -> exit_code=1, os_error,
        #           manifest == disk_manifest, final_commit_durability=uncertain; disk_changed=true
        m_mb = copy.deepcopy(base_manifest)
        m_mb["stopped_reason"] = "max_bytes"
        ledger1, last1 = _reset_manifest(m_mb)

        reread_calls = 0
        real_reread = qmt_fetch_run._read_manifest_with_digest

        def spy_reread(fd_arg):
            nonlocal reread_calls
            reread_calls += 1
            return real_reread(fd_arg)

        monkeypatch.setattr(qmt_fetch_run, "_read_manifest_with_digest", spy_reread)

        def fail_dir_sync(fd_arg):
            if fd_arg == stg_fd:
                raise OSError(errno.EIO, "final dir sync EIO")

        with monkeypatch.context() as mc:
            mc.setattr(qmt_fsroot, "full_fsync", fail_dir_sync)
            rep1 = qmt_fetch_run._finalize_run(
                stg_fd,
                last1,
                outcome=qmt_manifest.clean_finish(),
                ledger=ledger1,
                norm_stg_abs=norm_stg,
                lock_fd=lock_fd,
                norm_src_abs=norm_src,
                src_fd=src_fd,
            )
        assert rep1.exit_code == 1
        assert rep1.status == "os_error"
        assert reread_calls == 1
        disk_m1, _ = real_reread(stg_fd)
        assert rep1.manifest == disk_m1
        assert rep1.manifest != last1
        assert "final_commit_durability=uncertain; disk_changed=true" in rep1.notes

        # Branch 2: clean_finish pre-replace failure -> exit_code=1, os_error,
        #           manifest == last_committed_manifest, disk_matches_ledger=true
        ledger2, last2 = _reset_manifest(base_manifest)
        reread_calls = 0

        def fail_commit_final_pre_replace(*args, **kwargs):
            raise OSError(errno.EIO, "final pre-replace EIO")

        with monkeypatch.context() as mc:
            mc.setattr(qmt_manifest, "commit_final", fail_commit_final_pre_replace)
            rep2 = qmt_fetch_run._finalize_run(
                stg_fd,
                last2,
                outcome=qmt_manifest.clean_finish(),
                ledger=ledger2,
                norm_stg_abs=norm_stg,
                lock_fd=lock_fd,
            )
        assert rep2.exit_code == 1
        assert rep2.status == "os_error"
        assert reread_calls == 1
        assert rep2.manifest == last2
        assert (
            "final_commit_durability=not_published_or_unchanged; disk_matches_ledger=true"
            in rep2.notes
        )

        # Branch 3: max_bytes stop where commit_final hits fetch_manifest.json symlink
        #           -> Priority 1 wins (staging_path_escape, current_escape filled, max_bytes context retained)
        outside = stg_path.parent / "outside_final.json"
        outside.write_text("{}", encoding="utf-8")
        ledger3, last3 = _reset_manifest(base_manifest)
        (stg_path / MANIFEST_NAME).unlink()
        (stg_path / MANIFEST_NAME).symlink_to(outside)
        reread_calls = 0
        max_exc = MaxBytesExhausted("limit 100 reached")
        rep3 = qmt_fetch_run._finalize_run(
            stg_fd,
            last3,
            outcome=qmt_manifest.max_bytes_stop(),
            ledger=ledger3,
            norm_stg_abs=norm_stg,
            lock_fd=lock_fd,
            primary_exc=max_exc,
        )
        assert rep3.exit_code == 1
        assert rep3.status == "staging_path_escape"
        assert reread_calls == 1
        assert rep3.current_escape == {
            "kind": "staging_path_escape",
            "relative_path": MANIFEST_NAME,
            "component": MANIFEST_NAME,
            "errno": "ELOOP",
        }
        assert rep3.error_type == "MaxBytesExhausted"
        assert "limit 100 reached" in (rep3.error_message or "")

        # Branch 4a: staging_recheck_failed where commit_final fails post-replace (disk_changed=true)
        fatal_stg = {
            "kind": "staging_path_escape",
            "relative_path": "1m/x.csv",
            "component": "x.csv",
            "errno": "ELOOP",
        }
        m_recheck = copy.deepcopy(base_manifest)
        m_recheck["stopped_reason"] = "staging_path_escape"
        m_recheck["fetch_fatal_error"] = fatal_stg
        ledger4a, last4a = _reset_manifest(m_recheck)
        qmt_manifest.attest_staging_recheck(ledger4a, passed=False)
        reread_calls = 0
        with monkeypatch.context() as mc:
            mc.setattr(qmt_fsroot, "full_fsync", fail_dir_sync)
            rep4a = qmt_fetch_run._finalize_run(
                stg_fd,
                last4a,
                outcome=qmt_manifest.clean_finish(
                    revisited_fatal_path=False, staging_recheck="failed"
                ),
                ledger=ledger4a,
                norm_stg_abs=norm_stg,
                lock_fd=lock_fd,
            )
        assert rep4a.exit_code == 1
        assert rep4a.status == "staging_recheck_failed"
        assert reread_calls == 1
        disk_m4a, _ = real_reread(stg_fd)
        assert rep4a.manifest == disk_m4a
        assert disk_m4a["stopped_reason"] == "staging_recheck_failed"
        assert "final_commit_durability=uncertain; disk_changed=true" in rep4a.notes

        # Branch 4b: escape_stop where commit_final fails and reread fails -> disk_state=unverified
        ledger4b, last4b = _reset_manifest(base_manifest)
        reread_calls = 0
        src_escape_exc = PathEscapeError(
            relative_path="1分钟K线_前复权/600000.SH_x_1分钟K线_前复权.csv",
            component="600000.SH_x_1分钟K线_前复权.csv",
            errno=errno.ELOOP,
        )
        src_escape_exc.escape_kind = "source_path_escape"

        def fail_reread_eio(fd_arg):
            nonlocal reread_calls
            reread_calls += 1
            raise OSError(errno.EIO, "reread EIO")

        with monkeypatch.context() as mc:
            mc.setattr(qmt_manifest, "commit_final", fail_commit_final_pre_replace)
            mc.setattr(qmt_fetch_run, "_read_manifest_with_digest", fail_reread_eio)
            rep4b = qmt_fetch_run._finalize_run(
                stg_fd,
                last4b,
                outcome=qmt_manifest.escape_stop(
                    kind="source_path_escape",
                    relative_path="1分钟K线_前复权/600000.SH_x_1分钟K线_前复权.csv",
                    component="600000.SH_x_1分钟K线_前复权.csv",
                    errno="ELOOP",
                ),
                ledger=ledger4b,
                norm_stg_abs=norm_stg,
                lock_fd=lock_fd,
                primary_exc=src_escape_exc,
            )
        assert rep4b.exit_code == 1
        assert rep4b.status == "source_path_escape"
        assert reread_calls == 1
        assert rep4b.manifest == last4b
        assert rep4b.current_escape == {
            "kind": "source_path_escape",
            "relative_path": "1分钟K线_前复权/600000.SH_x_1分钟K线_前复权.csv",
            "component": "600000.SH_x_1分钟K线_前复权.csv",
            "errno": "ELOOP",
        }
        assert "final_commit_durability=uncertain; disk_state=unverified" in rep4b.notes

        # Branch 5: Pre-commit_final assert_lock_still_held failure -> 0 commit_final, 0 reread,
        #           boundary_lost, manifest == last_committed_manifest
        ledger5, last5 = _reset_manifest(m_recheck)
        commit_final_calls = 0
        reread_calls = 0

        def forbid_commit_final(*args, **kwargs):
            nonlocal commit_final_calls
            commit_final_calls += 1
            raise AssertionError("commit_final must not be called when pre-final lock lost")

        (stg_path / ".staging.lock").unlink()
        with monkeypatch.context() as mc:
            mc.setattr(qmt_manifest, "commit_final", forbid_commit_final)
            rep5 = qmt_fetch_run._finalize_run(
                stg_fd,
                last5,
                outcome=qmt_manifest.max_bytes_stop(),
                ledger=ledger5,
                norm_stg_abs=norm_stg,
                lock_fd=lock_fd,
                primary_exc=max_exc,
            )
        assert commit_final_calls == 0
        assert reread_calls == 0
        assert rep5.status == "boundary_lost"
        assert rep5.exit_code == 1
        assert rep5.manifest == last5
        assert rep5.fetch_fatal_error == fatal_stg
        assert rep5.error_type == "MaxBytesExhausted"
        assert any("boundary_error=" in n for n in rep5.notes)

        # Restore lock
        os.close(lock_fd)
        lock_fd = qmt_fsroot.acquire_lock(stg_fd, ".staging.lock", tool="qmt_fetch")

        # Branch 6: commit_final raises plain OSError and single diagnostic reread hits
        #           planted fetch_manifest.json symlink -> upgrades to staging_path_escape
        ledger6, last6 = _reset_manifest(base_manifest)
        reread_calls = 0
        commit_final_calls = 0

        def fail_plain_and_plant_symlink(*args, **kwargs):
            nonlocal commit_final_calls
            commit_final_calls += 1
            (stg_path / MANIFEST_NAME).unlink()
            (stg_path / MANIFEST_NAME).symlink_to(outside)
            raise OSError(errno.EIO, "commit_final EIO")

        with monkeypatch.context() as mc:
            mc.setattr(qmt_manifest, "commit_final", fail_plain_and_plant_symlink)
            rep6 = qmt_fetch_run._finalize_run(
                stg_fd,
                last6,
                outcome=qmt_manifest.clean_finish(),
                ledger=ledger6,
                norm_stg_abs=norm_stg,
                lock_fd=lock_fd,
            )
        assert commit_final_calls == 1
        assert reread_calls == 1
        assert rep6.exit_code == 1
        assert rep6.status == "staging_path_escape"
        assert rep6.current_escape == {
            "kind": "staging_path_escape",
            "relative_path": MANIFEST_NAME,
            "component": MANIFEST_NAME,
            "errno": "ELOOP",
        }
        assert "final_commit_durability=uncertain; disk_state=unverified" in rep6.notes

        # Coordinator Pre-Flight Ruling 2: Priority Table Row 3
        # clean_finish whose [fin_exc, reread_exc] carries source_path_escape
        # -> status == "source_path_escape", current_escape populated, exit_code == 1
        ledger_r3, last_r3 = _reset_manifest(base_manifest)
        reread_calls = 0

        def fail_with_source_escape(*args, **kwargs):
            pe = PathEscapeError(
                relative_path="1分钟K线_前复权/600000.SH_x_1分钟K线_前复权.csv",
                component="600000.SH_x_1分钟K线_前复权.csv",
                errno=errno.ENOTDIR,
            )
            pe.escape_kind = "source_path_escape"
            raise pe

        with monkeypatch.context() as mc:
            mc.setattr(qmt_manifest, "commit_final", fail_with_source_escape)
            rep_r3 = qmt_fetch_run._finalize_run(
                stg_fd,
                last_r3,
                outcome=qmt_manifest.clean_finish(),
                ledger=ledger_r3,
                norm_stg_abs=norm_stg,
                lock_fd=lock_fd,
            )
        assert rep_r3.exit_code == 1
        assert rep_r3.status == "source_path_escape"
        assert reread_calls == 1
        assert rep_r3.current_escape == {
            "kind": "source_path_escape",
            "relative_path": "1分钟K线_前复权/600000.SH_x_1分钟K线_前复权.csv",
            "component": "600000.SH_x_1分钟K线_前复权.csv",
            "errno": "ENOTDIR",
        }

        # Legacy manifest without committed_bytes: owes_staging_recheck & recheck != "passed"
        # -> 0 calls to commit_final; whereas recheck_verdict == "passed" commits with backfill
        legacy_fatal = copy.deepcopy(m_recheck)
        del legacy_fatal["committed_bytes"]
        ledger_leg, last_leg = _reset_manifest(legacy_fatal)
        commit_final_calls = 0

        with monkeypatch.context() as mc:
            mc.setattr(qmt_manifest, "commit_final", forbid_commit_final)
            rep_leg_nowrite = qmt_fetch_run._finalize_run(
                stg_fd,
                last_leg,
                outcome=qmt_manifest.clean_finish(
                    revisited_fatal_path=False, staging_recheck="failed"
                ),
                ledger=ledger_leg,
                norm_stg_abs=norm_stg,
                lock_fd=lock_fd,
                recheck_verdict="failed",
            )
        assert commit_final_calls == 0
        assert rep_leg_nowrite.status == "staging_recheck_failed"
        assert rep_leg_nowrite.exit_code == 1
        assert rep_leg_nowrite.fetch_fatal_error == fatal_stg

        # With recheck_verdict == "passed" (Review Focus #1 shape): commit_final IS called
        # and backfills committed_bytes; current event is source_path_escape while retained
        # disk fetch_fatal_error stays staging_path_escape.
        ledger_pass, last_pass = _reset_manifest(legacy_fatal)
        qmt_manifest.attest_staging_recheck(ledger_pass, passed=True)
        rep_leg_pass = qmt_fetch_run._finalize_run(
            stg_fd,
            last_pass,
            outcome=qmt_manifest.escape_stop(
                kind="source_path_escape",
                relative_path="1分钟K线_前复权/600000.SH_x_1分钟K线_前复权.csv",
                component="600000.SH_x_1分钟K线_前复权.csv",
                errno="ELOOP",
            ),
            ledger=ledger_pass,
            norm_stg_abs=norm_stg,
            lock_fd=lock_fd,
            recheck_verdict="passed",
        )
        assert rep_leg_pass.exit_code == 1
        assert rep_leg_pass.status == "source_path_escape"
        assert rep_leg_pass.current_escape["kind"] == "source_path_escape"
        assert rep_leg_pass.fetch_fatal_error == fatal_stg
        assert rep_leg_pass.manifest is not None
        assert rep_leg_pass.manifest["committed_bytes"] == len(export_log_bytes)
        assert rep_leg_pass.manifest["source_verification"] == "partial"
    finally:
        os.close(lock_fd)


def test_finalize_run_projects_snapshot_manifest_to_partial(roots):
    import qmt_fetch_run
    import qmt_manifest

    _src_fd, stg_fd, _src_path, stg_path = roots
    norm_stg = qmt_fsroot.normalize_abs_path(str(stg_path))
    lock_fd = _setup_claimed_staging(stg_fd, stg_path, seed="s4b-task1-test")

    try:
        snapshot_manifest, export_log_bytes = _seed_manifest()
        (stg_path / "export_log.csv").write_bytes(export_log_bytes)
        snapshot_manifest["source_snapshot"]["gmt_token"] = "@GMT-2026.12.01-12.00.00"
        agg_sha = qmt_manifest.aggregate_sha256(
            qmt_manifest.manifest_members(snapshot_manifest)
        )
        snapshot_manifest["source_verification"] = "snapshot"
        snapshot_manifest["source_verification_evidence"] = {
            "level": "snapshot",
            "passes": [
                {
                    "pass": 1,
                    "files_verified": len(snapshot_manifest["files"]) + 1,
                    "aggregate_sha256": agg_sha,
                    "completed_at": "2026-12-01T12:00:05Z",
                }
            ],
            "mount_check": {"verified_against_mount": True},
        }

        atomic_write_json(stg_fd, MANIFEST_NAME, snapshot_manifest, full_sync=False)
        ledger = begin_run(stg_fd, skip_existing_verify=False)
        last_committed = copy.deepcopy(snapshot_manifest)

        report = qmt_fetch_run._finalize_run(
            stg_fd,
            last_committed,
            outcome=qmt_manifest.clean_finish(),
            ledger=ledger,
            norm_stg_abs=norm_stg,
            lock_fd=lock_fd,
        )
        assert report.exit_code == 0
        assert report.status == "completed"
        assert report.manifest is not None
        assert report.manifest["source_verification"] == "partial"
        assert report.manifest["source_verification_evidence"] == {
            "level": "partial",
            "passes": [],
        }

        disk_manifest, _ = qmt_fetch_run._read_manifest_with_digest(stg_fd)
        assert disk_manifest["source_verification"] == "partial"
        assert disk_manifest["source_verification_evidence"] == {
            "level": "partial",
            "passes": [],
        }
    finally:
        os.close(lock_fd)


# ── Task 3: D-S4b-1 Startup Sequence, Bootstrap Guard & Sweep,
#           Resume Validation & P2-F3 Staging Recheck ───────────


_VALID_EXPORT_LOG_CSV = (
    "stock,period,status,rows,first_time,last_time\n"
    "600000.SH,1m,ok,100,20230103093100,20240628150000\n"
    "600000.SH,1d,ok,100,20200102,20240628\n"
    "600001.SH,1m,ok,100,20230103093100,20240628150000\n"
    "600001.SH,1d,ok,100,20200102,20240628\n"
).encode("utf-8")

_DEFAULT_SOURCE_MOUNT = {
    "fstype": "smbfs",
    "device": "//user@host/share",
    "source_root_relative": "",
}


def test_begin_run_is_first_ledger_call_and_digest_mismatch_rejects_zero_writes(
    roots, monkeypatch
):
    import qmt_fetch_run
    import qmt_manifest

    src_fd, stg_fd, src_path, stg_path = roots
    norm_stg = qmt_fsroot.normalize_abs_path(str(stg_path))
    norm_src = qmt_fsroot.normalize_abs_path(str(src_path))
    seed = "s4b-task3-seed"
    _put_source_file(src_path, "export_log.csv", _VALID_EXPORT_LOG_CSV)

    lock_fd = _setup_claimed_staging(stg_fd, stg_path, seed=seed)
    try:
        # 1. begin_run MUST be the first ledger/state call before scandir/unlink/copy_one/commit_stock
        (stg_path / "stale.part").write_bytes(b"stale")
        events: list[str] = []

        real_boundary = qmt_fetch_run._check_startup_boundary
        real_begin_run = qmt_manifest.begin_run
        real_scandir = os.scandir
        real_unlink = os.unlink
        real_copy_one = qmt_fetch.copy_one
        real_commit_stock = qmt_manifest.commit_stock

        def spy_boundary(*args, **kwargs):
            events.append("check_startup_boundary")
            return real_boundary(*args, **kwargs)

        def spy_begin_run(*args, **kwargs):
            events.append("begin_run")
            return real_begin_run(*args, **kwargs)

        def spy_scandir(arg):
            events.append("scandir")
            return real_scandir(arg)

        def spy_unlink(path, *args, **kwargs):
            events.append("unlink")
            return real_unlink(path, *args, **kwargs)

        def spy_copy_one(*args, **kwargs):
            events.append("copy_one")
            return real_copy_one(*args, **kwargs)

        def spy_commit_stock(*args, **kwargs):
            events.append("commit_stock")
            return real_commit_stock(*args, **kwargs)

        with monkeypatch.context() as mc:
            mc.setattr(qmt_fetch_run, "_check_startup_boundary", spy_boundary)
            mc.setattr(qmt_manifest, "begin_run", spy_begin_run)
            mc.setattr(os, "scandir", spy_scandir)
            mc.setattr(os, "unlink", spy_unlink)
            mc.setattr(qmt_fetch, "copy_one", spy_copy_one)
            mc.setattr(qmt_manifest, "commit_stock", spy_commit_stock)

            state = qmt_fetch_run._run_startup(
                src_fd,
                stg_fd,
                lock_fd=lock_fd,
                stg_abs_path=norm_stg,
                seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT,
                src_abs_path=norm_src,
            )

        assert not isinstance(state, qmt_fetch_run.RunReport)
        assert events[:2] == ["check_startup_boundary", "begin_run"]
        assert events.index("begin_run") < events.index("scandir")
        assert events.index("scandir") < events.index("unlink")
        assert events.index("unlink") < events.index("copy_one")
        assert events.index("copy_one") < events.index("commit_stock")

        # Reset staging to clean claimed state for exception checks
        (stg_path / MANIFEST_NAME).unlink()
        (stg_path / "export_log.csv").unlink()

        # 2. begin_run exceptions: ManifestInvalidError, ManifestVersionError,
        #    SkipVerifyWithEscapeError, OSError -> startup_rejected (zero writes/deletes)
        mutating_ops = 0

        def forbid_writes(*args, **kwargs):
            nonlocal mutating_ops
            mutating_ops += 1
            raise AssertionError("No writes/deletes permitted when begin_run rejects")

        with monkeypatch.context() as mc:
            mc.setattr(os, "unlink", forbid_writes)
            mc.setattr(qmt_fetch, "copy_one", forbid_writes)
            mc.setattr(qmt_manifest, "commit_stock", forbid_writes)

            # 2a. ManifestInvalidError (corrupted JSON on disk)
            (stg_path / MANIFEST_NAME).write_text("{corrupt", encoding="utf-8")
            before = _snapshot_tree(stg_path)
            rep_inv = qmt_fetch_run._run_startup(
                src_fd,
                stg_fd,
                lock_fd=lock_fd,
                stg_abs_path=norm_stg,
                seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT,
                src_abs_path=norm_src,
            )
            assert isinstance(rep_inv, qmt_fetch_run.RunReport)
            assert rep_inv.status == "startup_rejected"
            assert rep_inv.exit_code == 1
            assert rep_inv.manifest is None
            assert rep_inv.error_type == "ManifestInvalidError"
            assert _snapshot_tree(stg_path) == before

            # 2b. ManifestVersionError (version 99)
            m_ver, _ = _seed_manifest()
            m_ver["manifest_version"] = 99
            atomic_write_json(stg_fd, MANIFEST_NAME, m_ver, full_sync=False)
            before = _snapshot_tree(stg_path)
            rep_ver = qmt_fetch_run._run_startup(
                src_fd,
                stg_fd,
                lock_fd=lock_fd,
                stg_abs_path=norm_stg,
                seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT,
            )
            assert isinstance(rep_ver, qmt_fetch_run.RunReport)
            assert rep_ver.status == "startup_rejected"
            assert rep_ver.exit_code == 1
            assert rep_ver.manifest is None
            assert rep_ver.error_type == "ManifestVersionError"
            assert _snapshot_tree(stg_path) == before

            # 2c. SkipVerifyWithEscapeError
            m_esc, _ = _seed_manifest()
            m_esc["seed"] = seed
            m_esc["stopped_reason"] = "source_path_escape"
            m_esc["fetch_fatal_error"] = {
                "kind": "source_path_escape",
                "relative_path": "1m/x.csv",
                "component": "x.csv",
                "errno": "ELOOP",
            }
            atomic_write_json(stg_fd, MANIFEST_NAME, m_esc, full_sync=False)
            before = _snapshot_tree(stg_path)
            rep_skip = qmt_fetch_run._run_startup(
                src_fd,
                stg_fd,
                lock_fd=lock_fd,
                stg_abs_path=norm_stg,
                seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT,
                skip_existing_verify=True,
            )
            assert isinstance(rep_skip, qmt_fetch_run.RunReport)
            assert rep_skip.status == "startup_rejected"
            assert rep_skip.exit_code == 1
            assert rep_skip.manifest is None
            assert rep_skip.error_type == "SkipVerifyWithEscapeError"
            assert _snapshot_tree(stg_path) == before

            # 2d. begin_run OSError (EIO) -> startup_rejected (per §2.2 & D-S4b-1 step 1)
            def raise_begin_eio(*args, **kwargs):
                err = OSError(errno.EIO, "begin_run read EIO")
                err.add_note("begin_run note")
                raise err

            with monkeypatch.context() as mc2:
                mc2.setattr(qmt_manifest, "begin_run", raise_begin_eio)
                rep_eio = qmt_fetch_run._run_startup(
                    src_fd,
                    stg_fd,
                    lock_fd=lock_fd,
                    stg_abs_path=norm_stg,
                    seed=seed,
                    source_mount=_DEFAULT_SOURCE_MOUNT,
                )
            assert isinstance(rep_eio, qmt_fetch_run.RunReport)
            assert rep_eio.status == "startup_rejected"
            assert rep_eio.exit_code == 1
            assert rep_eio.manifest is None
            assert rep_eio.error_type == "OSError"
            assert "begin_run note" in rep_eio.notes
            assert _snapshot_tree(stg_path) == before

            # 2e. begin_run PathEscapeError (planted symlink at fetch_manifest.json)
            outside = stg_path.parent / "outside_manifest_begin.json"
            outside.write_text("{}", encoding="utf-8")
        (stg_path / MANIFEST_NAME).unlink()
        (stg_path / MANIFEST_NAME).symlink_to(outside)
        before = _snapshot_tree(stg_path)

        with monkeypatch.context() as mc:
            mc.setattr(os, "unlink", forbid_writes)
            mc.setattr(qmt_fetch, "copy_one", forbid_writes)
            mc.setattr(qmt_manifest, "commit_stock", forbid_writes)
            rep_esc = qmt_fetch_run._run_startup(
                src_fd,
                stg_fd,
                lock_fd=lock_fd,
                stg_abs_path=norm_stg,
                seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT,
            )
        assert isinstance(rep_esc, qmt_fetch_run.RunReport)
        assert rep_esc.status == "staging_path_escape"
        assert rep_esc.exit_code == 1
        assert rep_esc.manifest is None
        assert rep_esc.current_escape == {
            "kind": "staging_path_escape",
            "relative_path": MANIFEST_NAME,
            "component": MANIFEST_NAME,
            "errno": "ELOOP",
        }
        assert _snapshot_tree(stg_path) == before
        assert mutating_ops == 0

        # 3. Post-begin_run digest mismatch (snap_digest != ledger.digest) -> startup_rejected, zero writes
        (stg_path / MANIFEST_NAME).unlink()
        m_valid, log_bytes = _seed_manifest()
        m_valid["seed"] = seed
        atomic_write_json(stg_fd, MANIFEST_NAME, m_valid, full_sync=False)
        (stg_path / "export_log.csv").write_bytes(log_bytes)

        m_swapped = copy.deepcopy(m_valid)
        m_swapped["cursor"]["SH"] = 1

        def swap_manifest_right_after_begin(stg_fd_, *, skip_existing_verify=False):
            ledger = real_begin_run(stg_fd_, skip_existing_verify=skip_existing_verify)
            atomic_write_json(stg_fd_, MANIFEST_NAME, m_swapped, full_sync=False)
            return ledger

        with monkeypatch.context() as mc:
            mc.setattr(qmt_manifest, "begin_run", swap_manifest_right_after_begin)
            mc.setattr(os, "unlink", forbid_writes)
            mc.setattr(qmt_fetch, "copy_one", forbid_writes)
            mc.setattr(qmt_manifest, "commit_stock", forbid_writes)
            before_swap = _snapshot_tree(stg_path)
            rep_mismatch = qmt_fetch_run._run_startup(
                src_fd,
                stg_fd,
                lock_fd=lock_fd,
                stg_abs_path=norm_stg,
                seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT,
            )
        assert isinstance(rep_mismatch, qmt_fetch_run.RunReport)
        assert rep_mismatch.status == "startup_rejected"
        assert rep_mismatch.exit_code == 1
        assert rep_mismatch.manifest is None
        assert mutating_ops == 0

        # Also if manifest disappears right after begin_run -> startup_rejected, zero writes
        def delete_manifest_right_after_begin(stg_fd_, *, skip_existing_verify=False):
            ledger = real_begin_run(stg_fd_, skip_existing_verify=skip_existing_verify)
            real_unlink(MANIFEST_NAME, dir_fd=stg_fd_)
            return ledger

        with monkeypatch.context() as mc:
            mc.setattr(qmt_manifest, "begin_run", delete_manifest_right_after_begin)
            mc.setattr(os, "unlink", forbid_writes)
            mc.setattr(qmt_fetch, "copy_one", forbid_writes)
            mc.setattr(qmt_manifest, "commit_stock", forbid_writes)
            rep_vanished = qmt_fetch_run._run_startup(
                src_fd,
                stg_fd,
                lock_fd=lock_fd,
                stg_abs_path=norm_stg,
                seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT,
            )
        assert isinstance(rep_vanished, qmt_fetch_run.RunReport)
        assert rep_vanished.status == "startup_rejected"
        assert rep_vanished.exit_code == 1
        assert rep_vanished.manifest is None
        assert mutating_ops == 0
    finally:
        os.close(lock_fd)


def test_bootstrap_recursive_guard_blocks_unknown_files_nested_dirs_and_csvs_preserving_fd(
    roots,
):
    import qmt_fetch_run

    src_fd, stg_fd, src_path, stg_path = roots
    norm_stg = qmt_fsroot.normalize_abs_path(str(stg_path))
    norm_src = qmt_fsroot.normalize_abs_path(str(src_path))
    seed = "s4b-guard-seed"
    _put_source_file(src_path, "export_log.csv", _VALID_EXPORT_LOG_CSV)
    outside = stg_path.parent / "outside_guard.txt"
    outside.write_text("outside", encoding="utf-8")

    lock_fd = _setup_claimed_staging(stg_fd, stg_path, seed=seed)
    try:
        def _run_bootstrap_expect_reject(
            setup_fn,
            cleanup_fn,
            *,
            expected_status: str,
            expected_rel: str | None = None,
        ):
            # Include a valid sweepable .part file to prove ZERO deletions happen when guard blocks.
            sweep_part = stg_path / "keep_me.part"
            sweep_part.write_bytes(b"uncleaned")
            setup_fn()
            try:
                before = _snapshot_tree(stg_path)
                ledger = begin_run(stg_fd)
                rep = qmt_fetch_run._bootstrap_staging(
                    src_fd,
                    stg_fd,
                    ledger=ledger,
                    norm_stg_abs=norm_stg,
                    lock_fd=lock_fd,
                    seed=seed,
                    source_mount=_DEFAULT_SOURCE_MOUNT,
                    quota={"SH": 10, "SZ": 10, "BJ": 10},
                    max_bytes=qmt_fetch_run.DEFAULT_MAX_BYTES,
                    norm_src_abs=norm_src,
                )
                assert isinstance(rep, qmt_fetch_run.RunReport)
                assert rep.status == expected_status
                assert rep.exit_code == 1
                assert rep.manifest is None
                if expected_rel is not None:
                    assert rep.current_escape is not None
                    assert rep.current_escape["kind"] == expected_status
                    assert rep.current_escape["relative_path"] == expected_rel
                assert _snapshot_tree(stg_path) == before
                assert sweep_part.exists()
                # Review Focus #3: stg_fd must remain valid and open after mid-scan abort
                st_stg = os.fstat(stg_fd)
                assert stat.S_ISDIR(st_stg.st_mode)
            finally:
                cleanup_fn()
                if sweep_part.exists():
                    sweep_part.unlink()

        # 1a. Symlink at root
        _run_bootstrap_expect_reject(
            lambda: (stg_path / "stray.part").symlink_to(outside),
            lambda: (stg_path / "stray.part").unlink(),
            expected_status="staging_path_escape",
            expected_rel="stray.part",
        )

        # 1b. Symlink replacing known period directory
        _run_bootstrap_expect_reject(
            lambda: (stg_path / "1分钟K线_前复权").symlink_to(outside),
            lambda: (stg_path / "1分钟K线_前复权").unlink(),
            expected_status="staging_path_escape",
            expected_rel="1分钟K线_前复权",
        )

        # 1c. Symlink inside known period directory
        def _mk_period_sym():
            (stg_path / "1分钟K线_前复权").mkdir()
            (stg_path / "1分钟K线_前复权" / "inner.part").symlink_to(outside)

        def _rm_period_sym():
            (stg_path / "1分钟K线_前复权" / "inner.part").unlink()
            (stg_path / "1分钟K线_前复权").rmdir()

        _run_bootstrap_expect_reject(
            _mk_period_sym,
            _rm_period_sym,
            expected_status="staging_path_escape",
            expected_rel="1分钟K线_前复权/inner.part",
        )

        # 2a. Unknown directory at root
        _run_bootstrap_expect_reject(
            lambda: (stg_path / "unknown_dir").mkdir(),
            lambda: (stg_path / "unknown_dir").rmdir(),
            expected_status="startup_rejected",
        )

        # 2b. Nested directory inside known period dir
        def _mk_nested_dir():
            (stg_path / "日K线_前复权" / "nested").mkdir(parents=True)

        def _rm_nested_dir():
            (stg_path / "日K线_前复权" / "nested").rmdir()
            (stg_path / "日K线_前复权").rmdir()

        _run_bootstrap_expect_reject(
            _mk_nested_dir,
            _rm_nested_dir,
            expected_status="startup_rejected",
        )

        # 3a. Complete QMT .csv at root
        qmt_csv = "600000.SH_浦发银行_1分钟K线_前复权.csv"
        _run_bootstrap_expect_reject(
            lambda: (stg_path / qmt_csv).write_bytes(b"data"),
            lambda: (stg_path / qmt_csv).unlink(),
            expected_status="startup_rejected",
        )

        # 3b. Complete QMT .csv inside period dir
        def _mk_period_csv():
            (stg_path / "1分钟K线_前复权").mkdir()
            (stg_path / "1分钟K线_前复权" / qmt_csv).write_bytes(b"data")

        def _rm_period_csv():
            (stg_path / "1分钟K线_前复权" / qmt_csv).unlink()
            (stg_path / "1分钟K线_前复权").rmdir()

        _run_bootstrap_expect_reject(
            _mk_period_csv,
            _rm_period_csv,
            expected_status="startup_rejected",
        )

        # 4a. Unknown files (including non-whitelisted .tmp names) at root
        for bad_name in (
            "random.txt",
            "other.tmp",
            ".inflight.json.123.0123456789ab.tmp",
            "600000.SH.part.123.0123456789ab.tmp",
        ):
            _run_bootstrap_expect_reject(
                lambda n=bad_name: (stg_path / n).write_bytes(b"x"),
                lambda n=bad_name: (stg_path / n).unlink(),
                expected_status="startup_rejected",
            )

        # 4b. Unknown file inside period dir (e.g. writer .tmp or non-.part file)
        def _mk_period_unknown():
            (stg_path / "1分钟K线_前复权").mkdir()
            (stg_path / "1分钟K线_前复权" / "extra.tmp").write_bytes(b"x")

        def _rm_period_unknown():
            (stg_path / "1分钟K线_前复权" / "extra.tmp").unlink()
            (stg_path / "1分钟K线_前复权").rmdir()

        _run_bootstrap_expect_reject(
            _mk_period_unknown,
            _rm_period_unknown,
            expected_status="startup_rejected",
        )

        # 4c. Non-regular object (FIFO) at a whitelisted sweep name
        _run_bootstrap_expect_reject(
            lambda: os.mkfifo(stg_path / "export_log.csv.part"),
            lambda: (stg_path / "export_log.csv.part").unlink(),
            expected_status="startup_rejected",
        )
    finally:
        os.close(lock_fd)


def test_bootstrap_whitelist_sweep_cleans_writer_tmps_and_handles_export_log_failures(
    roots, monkeypatch
):
    import qmt_fetch_run
    import qmt_manifest

    src_fd, stg_fd, src_path, stg_path = roots
    norm_stg = qmt_fsroot.normalize_abs_path(str(stg_path))
    norm_src = qmt_fsroot.normalize_abs_path(str(src_path))
    seed = "s4b-sweep-seed"
    _put_source_file(src_path, "export_log.csv", _VALID_EXPORT_LOG_CSV)

    lock_fd = _setup_claimed_staging(stg_fd, stg_path, seed=seed)
    try:
        owner_before = (stg_path / ".staging_owner.json").read_bytes()
        holder_before = (stg_path / ".staging.lock.holder").read_bytes()
        lock_stat_before = os.stat(stg_path / ".staging.lock")

        # 1. Exact 4 root writer .tmp files + root & period .part + stale export_log.csv + .inflight.json
        writer_tmps = [
            "export_log.csv.part.42.0123456789ab.tmp",
            "fetch_manifest.json.42.abcdef012345.tmp",
            ".staging.lock.holder.42.fedcba987654.tmp",
            ".staging_owner.json.42.001122334455.tmp",
        ]
        for name in writer_tmps:
            (stg_path / name).write_bytes(b"crashed tmp")
        (stg_path / "export_log.csv").write_bytes(b"stale log")
        (stg_path / "export_log.csv.part").write_bytes(b"stale part")
        (stg_path / ".inflight.json").write_bytes(b"{}")
        (stg_path / "stale_root.part").write_bytes(b"stale")
        (stg_path / "1分钟K线_前复权").mkdir()
        (stg_path / "1分钟K线_前复权" / "600000.SH_x_1分钟K线_前复权.csv.part").write_bytes(b"1m part")
        (stg_path / "日K线_前复权").mkdir()
        (stg_path / "日K线_前复权" / "600000.SH_x_日K线_前复权.csv.part").write_bytes(b"d part")

        ledger = begin_run(stg_fd)
        res = qmt_fetch_run._bootstrap_staging(
            src_fd,
            stg_fd,
            ledger=ledger,
            norm_stg_abs=norm_stg,
            lock_fd=lock_fd,
            seed=seed,
            source_mount=_DEFAULT_SOURCE_MOUNT,
            quota={"SH": 10, "SZ": 10, "BJ": 10},
            max_bytes=qmt_fetch_run.DEFAULT_MAX_BYTES,
            norm_src_abs=norm_src,
        )
        assert not isinstance(res, qmt_fetch_run.RunReport)
        manifest, res_ledger, budget = res
        assert res_ledger is ledger
        assert ledger.existed is True
        assert budget.used == len(_VALID_EXPORT_LOG_CSV)
        assert manifest["committed_bytes"] == len(_VALID_EXPORT_LOG_CSV)
        assert manifest["seed"] == seed
        assert manifest["source_verification"] == "partial"
        assert manifest["source_verification_evidence"] == {"level": "partial", "passes": []}
        assert manifest["staged_export_log"]["bytes"] == len(_VALID_EXPORT_LOG_CSV)
        assert manifest["prefilter_stats"]["passed"] == 2
        assert manifest["failures"] == []
        assert manifest["batches"] == []
        assert manifest["inflight_rollbacks"] == {}
        assert (stg_path / "export_log.csv").read_bytes() == _VALID_EXPORT_LOG_CSV

        for name in writer_tmps + ["export_log.csv.part", ".inflight.json", "stale_root.part"]:
            assert not (stg_path / name).exists()
        assert not (stg_path / "1分钟K线_前复权" / "600000.SH_x_1分钟K线_前复权.csv.part").exists()
        assert not (stg_path / "日K线_前复权" / "600000.SH_x_日K线_前复权.csv.part").exists()
        # System admission files untouched
        assert (stg_path / ".staging_owner.json").read_bytes() == owner_before
        assert (stg_path / ".staging.lock.holder").read_bytes() == holder_before
        lock_stat_after = os.stat(stg_path / ".staging.lock")
        assert (lock_stat_after.st_dev, lock_stat_after.st_ino) == (
            lock_stat_before.st_dev,
            lock_stat_before.st_ino,
        )

        # Helper to reset to fresh bootstrap directory
        def _reset_bootstrap():
            for name in (MANIFEST_NAME, "export_log.csv", "export_log.csv.part"):
                p = stg_path / name
                if p.exists() or p.is_symlink():
                    p.unlink()

        # 2. export_log.csv hits max_bytes -> .part removed, no manifest, status == "max_bytes"
        _reset_bootstrap()
        ledger2 = begin_run(stg_fd)
        rep_mb = qmt_fetch_run._bootstrap_staging(
            src_fd,
            stg_fd,
            ledger=ledger2,
            norm_stg_abs=norm_stg,
            lock_fd=lock_fd,
            seed=seed,
            source_mount=_DEFAULT_SOURCE_MOUNT,
            quota={"SH": 10, "SZ": 10, "BJ": 10},
            max_bytes=10,
            norm_src_abs=norm_src,
        )
        assert isinstance(rep_mb, qmt_fetch_run.RunReport)
        assert rep_mb.status == "max_bytes"
        assert rep_mb.exit_code == 1
        assert rep_mb.manifest is None
        assert not (stg_path / MANIFEST_NAME).exists()
        assert not (stg_path / "export_log.csv.part").exists()
        assert not (stg_path / "export_log.csv").exists()

        # 3. MaxBytesExhausted mid-stream + EIO unlinking .tmp leaf -> rollback_incomplete
        #    preserving MaxBytesExhausted and EIO note (R10-Minor #1)
        _reset_bootstrap()
        ledger3 = begin_run(stg_fd)
        # Grow source export_log.csv after precheck so streaming triggers MaxBytesExhausted
        src_log_path = src_path / "export_log.csv"
        orig_log_size = len(_VALID_EXPORT_LOG_CSV)
        real_probe_part = qmt_fetch._probe_part
        real_unlink = os.unlink
        attempted_tmp_unlinks: list[str] = []

        def grow_src_log(stg_fd_, rel_):
            real_probe_part(stg_fd_, rel_)
            if rel_ == "export_log.csv":
                src_log_path.write_bytes(_VALID_EXPORT_LOG_CSV + b"\n" + b"#padding\n" * 4)

        def fail_tmp_unlink(path, *args, **kwargs):
            if isinstance(path, str) and path.startswith("export_log.csv.part.") and path.endswith(".tmp"):
                attempted_tmp_unlinks.append(path)
                raise OSError(errno.EIO, "injected tmp leaf unlink EIO")
            return real_unlink(path, *args, **kwargs)

        with monkeypatch.context() as mc:
            mc.setattr(qmt_fetch, "_CHUNK", 16)
            mc.setattr(qmt_fetch, "_probe_part", grow_src_log)
            mc.setattr(os, "unlink", fail_tmp_unlink)
            rep_rb_eio = qmt_fetch_run._bootstrap_staging(
                src_fd,
                stg_fd,
                ledger=ledger3,
                norm_stg_abs=norm_stg,
                lock_fd=lock_fd,
                seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT,
                quota={"SH": 10, "SZ": 10, "BJ": 10},
                max_bytes=orig_log_size,
                norm_src_abs=norm_src,
            )
        assert len(attempted_tmp_unlinks) == 1
        assert isinstance(rep_rb_eio, qmt_fetch_run.RunReport)
        assert rep_rb_eio.status == "rollback_incomplete"
        assert rep_rb_eio.exit_code == 1
        assert rep_rb_eio.manifest is None
        assert rep_rb_eio.error_type == "MaxBytesExhausted"
        assert any("injected tmp leaf unlink EIO" in rb for rb in rep_rb_eio.rollback_errors)
        assert any("injected tmp leaf unlink EIO" in n for n in rep_rb_eio.notes)
        assert not (stg_path / MANIFEST_NAME).exists()
        # Clean leftover tmp file before next subtest
        for leftover in attempted_tmp_unlinks:
            if (stg_path / leftover).exists():
                (stg_path / leftover).unlink()

        # 4. Non-UTF-8 export_log.csv -> UnicodeDecodeError -> startup_rejected, no manifest
        src_log_path.write_bytes(b"\xff\xfe\x80\x81invalid-utf8")
        _reset_bootstrap()
        ledger4 = begin_run(stg_fd)
        rep_bad_utf8 = qmt_fetch_run._bootstrap_staging(
            src_fd,
            stg_fd,
            ledger=ledger4,
            norm_stg_abs=norm_stg,
            lock_fd=lock_fd,
            seed=seed,
            source_mount=_DEFAULT_SOURCE_MOUNT,
            quota={"SH": 10, "SZ": 10, "BJ": 10},
            max_bytes=qmt_fetch_run.DEFAULT_MAX_BYTES,
            norm_src_abs=norm_src,
        )
        assert isinstance(rep_bad_utf8, qmt_fetch_run.RunReport)
        assert rep_bad_utf8.status == "startup_rejected"
        assert rep_bad_utf8.exit_code == 1
        assert rep_bad_utf8.manifest is None
        assert rep_bad_utf8.error_type == "UnicodeDecodeError"
        assert not (stg_path / MANIFEST_NAME).exists()

        # 5. Post-replace byte/sha mismatch -> startup_rejected, no manifest
        src_log_path.write_bytes(_VALID_EXPORT_LOG_CSV)
        _reset_bootstrap()
        ledger5 = begin_run(stg_fd)
        real_fsync_dir = qmt_fsroot.fsync_dir

        def tamper_staged_after_replace(fd_arg):
            real_fsync_dir(fd_arg)
            if fd_arg == stg_fd and (stg_path / "export_log.csv").exists():
                (stg_path / "export_log.csv").write_bytes(b"tampered" * 5)

        with monkeypatch.context() as mc:
            mc.setattr(qmt_fsroot, "fsync_dir", tamper_staged_after_replace)
            rep_sha = qmt_fetch_run._bootstrap_staging(
                src_fd,
                stg_fd,
                ledger=ledger5,
                norm_stg_abs=norm_stg,
                lock_fd=lock_fd,
                seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT,
                quota={"SH": 10, "SZ": 10, "BJ": 10},
                max_bytes=qmt_fetch_run.DEFAULT_MAX_BYTES,
                norm_src_abs=norm_src,
            )
        assert isinstance(rep_sha, qmt_fetch_run.RunReport)
        assert rep_sha.status == "startup_rejected"
        assert rep_sha.exit_code == 1
        assert rep_sha.manifest is None
        assert not (stg_path / MANIFEST_NAME).exists()

        # 6. Bootstrap initial manifest os.replace succeeds, then dir full_fsync fails EIO
        #    -> _commit_stock_checked halts with os_error & disk_changed=true (R10-Major #4)
        _reset_bootstrap()
        ledger6 = begin_run(stg_fd)

        def fail_boot_dir_sync(fd_arg):
            if fd_arg == stg_fd:
                raise OSError(errno.EIO, "bootstrap commit dir sync EIO")

        with monkeypatch.context() as mc:
            mc.setattr(qmt_fsroot, "full_fsync", fail_boot_dir_sync)
            rep_boot_sync = qmt_fetch_run._bootstrap_staging(
                src_fd,
                stg_fd,
                ledger=ledger6,
                norm_stg_abs=norm_stg,
                lock_fd=lock_fd,
                seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT,
                quota={"SH": 10, "SZ": 10, "BJ": 10},
                max_bytes=qmt_fetch_run.DEFAULT_MAX_BYTES,
                norm_src_abs=norm_src,
            )
        assert isinstance(rep_boot_sync, qmt_fetch_run.RunReport)
        assert rep_boot_sync.status == "os_error"
        assert rep_boot_sync.exit_code == 1
        disk_boot, _ = qmt_fetch_run._read_manifest_with_digest(stg_fd)
        assert rep_boot_sync.manifest == disk_boot
        assert "commit_durability=uncertain; disk_changed=true" in rep_boot_sync.notes

        # 7. Bootstrap missing or symlink source export_log.csv -> startup_rejected / source_path_escape
        _reset_bootstrap()
        outside_src = src_path.parent / "outside_src_log.csv"
        outside_src.write_bytes(_VALID_EXPORT_LOG_CSV)
        src_log_path.unlink()
        ledger7 = begin_run(stg_fd)
        rep_src_miss = qmt_fetch_run._bootstrap_staging(
            src_fd,
            stg_fd,
            ledger=ledger7,
            norm_stg_abs=norm_stg,
            lock_fd=lock_fd,
            seed=seed,
            source_mount=_DEFAULT_SOURCE_MOUNT,
            quota={"SH": 10, "SZ": 10, "BJ": 10},
            max_bytes=qmt_fetch_run.DEFAULT_MAX_BYTES,
            norm_src_abs=norm_src,
        )
        assert isinstance(rep_src_miss, qmt_fetch_run.RunReport)
        assert rep_src_miss.status == "startup_rejected"
        assert rep_src_miss.manifest is None

        src_log_path.symlink_to(outside_src)
        ledger8 = begin_run(stg_fd)
        rep_src_sym = qmt_fetch_run._bootstrap_staging(
            src_fd,
            stg_fd,
            ledger=ledger8,
            norm_stg_abs=norm_stg,
            lock_fd=lock_fd,
            seed=seed,
            source_mount=_DEFAULT_SOURCE_MOUNT,
            quota={"SH": 10, "SZ": 10, "BJ": 10},
            max_bytes=qmt_fetch_run.DEFAULT_MAX_BYTES,
            norm_src_abs=norm_src,
        )
        assert isinstance(rep_src_sym, qmt_fetch_run.RunReport)
        assert rep_src_sym.status == "source_path_escape"
        assert rep_src_sym.manifest is None
        assert rep_src_sym.current_escape is not None
        assert rep_src_sym.current_escape["kind"] == "source_path_escape"
        assert rep_src_sym.current_escape["relative_path"] == "export_log.csv"
    finally:
        os.close(lock_fd)


def test_resume_validation_rejects_bad_universe_and_contradictory_recovery_state_zero_deletes(
    roots, monkeypatch
):
    import qmt_fetch_run
    import qmt_manifest

    src_fd, stg_fd, src_path, stg_path = roots
    norm_stg = qmt_fsroot.normalize_abs_path(str(stg_path))
    norm_src = qmt_fsroot.normalize_abs_path(str(src_path))
    seed = "s4b-task1-test"

    base_manifest, export_log_bytes = _seed_manifest(
        universe_sh=("600000.SH", "600001.SH", "600002.SH")
    )
    _put_source_file(src_path, "export_log.csv", export_log_bytes)
    (stg_path / "export_log.csv").write_bytes(export_log_bytes)
    # Plant .inflight.json and tracked files to verify zero deletions on resume rejection
    (stg_path / INFLIGHT).write_text('{"placeholder": true}', encoding="utf-8")

    lock_fd = _setup_claimed_staging(stg_fd, stg_path, seed=seed)
    try:
        # 1. Direct unit tests for _validate_resume_manifest & _validate_inflight_recovery_state
        # 1a. Intra-layer duplicate in source_snapshot.universe
        m_dup_intra = copy.deepcopy(base_manifest)
        m_dup_intra["source_snapshot"]["universe"]["SH"] = ["600000.SH", "600000.SH"]
        with pytest.raises(qmt_manifest.ManifestInvalidError):
            qmt_fetch_run._validate_resume_manifest(m_dup_intra)

        # 1b. Cross-layer duplicate in source_snapshot.universe (tested directly even if validate_manifest mocked)
        m_dup_cross = copy.deepcopy(base_manifest)
        m_dup_cross["source_snapshot"]["universe"]["SZ"] = ["600000.SH"]
        with monkeypatch.context() as mc:
            mc.setattr(qmt_manifest, "validate_manifest", lambda p: p)
            with pytest.raises(qmt_manifest.ManifestInvalidError):
                qmt_fetch_run._validate_resume_manifest(m_dup_cross)

        # 1c. Bad failures (None, non-list, duplicate stock_code, bad attempts, anchor mismatch)
        for bad_failures in (
            None,
            {"not": "list"},
            [
                {"stock_code": "600000.SH", "market": "SH", "universe_idx": 0, "attempts": 1},
                {"stock_code": "600000.SH", "market": "SH", "universe_idx": 0, "attempts": 2},
            ],
            [{"stock_code": "600000.SH", "market": "SH", "universe_idx": 0, "attempts": True}],
            [{"stock_code": "600000.SH", "market": "SH", "universe_idx": 1, "attempts": 1}],
        ):
            m_bad = copy.deepcopy(base_manifest)
            m_bad["failures"] = bad_failures
            with pytest.raises(qmt_manifest.ManifestInvalidError):
                qmt_fetch_run._validate_resume_manifest(m_bad)

        # 1d. Bad inflight_rollbacks / batches / committed_bytes
        for bad_rb in (None, [], {"SH:0": -1}, {"SH:0": True}, {"SH:0": "1"}):
            m_bad = copy.deepcopy(base_manifest)
            m_bad["inflight_rollbacks"] = bad_rb
            with pytest.raises(qmt_manifest.ManifestInvalidError):
                qmt_fetch_run._validate_resume_manifest(m_bad)

        for bad_batches in (None, {}, "bad"):
            m_bad = copy.deepcopy(base_manifest)
            m_bad["batches"] = bad_batches
            with pytest.raises(qmt_manifest.ManifestInvalidError):
                qmt_fetch_run._validate_resume_manifest(m_bad)

        for bad_cb in (None, True, -1, len(export_log_bytes) - 1, "100"):
            m_bad = copy.deepcopy(base_manifest)
            m_bad["committed_bytes"] = bad_cb
            with pytest.raises(qmt_manifest.ManifestInvalidError):
                qmt_fetch_run._validate_resume_manifest(m_bad)

        # 1e. Contradictory inflight_recovery_state cases
        valid_digest = "a" * 64
        valid_completed = copy.deepcopy(base_manifest)
        valid_completed["inflight_rollbacks"] = {"SH:1": 3}
        valid_completed["failures"] = [
            {
                "stock_code": "600001.SH",
                "market": "SH",
                "universe_idx": 1,
                "reason": "fetch_interrupted_rollback",
                "attempts": 1,
            }
        ]
        valid_completed["cursor"]["SH"] = 2
        valid_completed["inflight_recovery_state"] = {
            "marker_digest": valid_digest,
            "phase": "completed",
            "tier": 3,
            "pre_refund_cursor": 0,
            "code": "600001.SH",
            "market": "SH",
            "universe_idx": 1,
        }
        # Baseline valid completed state passes!
        qmt_fetch_run._validate_resume_manifest(valid_completed)

        # Explicit None inflight_recovery_state also passes!
        m_none_state = copy.deepcopy(base_manifest)
        m_none_state["inflight_recovery_state"] = None
        qmt_fetch_run._validate_resume_manifest(m_none_state)

        # Valid refunded state passes!
        valid_refunded = copy.deepcopy(base_manifest)
        valid_refunded["inflight_rollbacks"] = {"SH:1": 3}
        valid_refunded["cursor"]["SH"] = 1
        valid_refunded["inflight_recovery_state"] = {
            "marker_digest": valid_digest,
            "phase": "refunded",
            "tier": 3,
            "pre_refund_cursor": 2,
            "code": "600001.SH",
            "market": "SH",
            "universe_idx": 1,
        }
        qmt_fetch_run._validate_resume_manifest(valid_refunded)

        # Contradictory: completed with over-advanced cursor (max(0, 1+1) + 1 == 3 != 2)
        m_over_cur = copy.deepcopy(valid_completed)
        m_over_cur["cursor"]["SH"] = 3
        with pytest.raises(qmt_manifest.ManifestInvalidError):
            qmt_fetch_run._validate_inflight_recovery_state(m_over_cur)

        # Contradictory: non-null inflight_recovery_state missing committed_bytes (both completed and refunded)
        for m_src in (valid_completed, valid_refunded):
            m_no_cb = copy.deepcopy(m_src)
            del m_no_cb["committed_bytes"]
            with pytest.raises(qmt_manifest.ManifestInvalidError):
                qmt_fetch_run._validate_inflight_recovery_state(m_no_cb)

        # Contradictory: refunded with tier=1, rollbacks<3, or wrong cursor
        m_ref_tier1 = copy.deepcopy(valid_refunded)
        m_ref_tier1["inflight_recovery_state"]["tier"] = 1
        with pytest.raises(qmt_manifest.ManifestInvalidError):
            qmt_fetch_run._validate_inflight_recovery_state(m_ref_tier1)

        m_ref_rb2 = copy.deepcopy(valid_refunded)
        m_ref_rb2["inflight_rollbacks"]["SH:1"] = 2
        with pytest.raises(qmt_manifest.ManifestInvalidError):
            qmt_fetch_run._validate_inflight_recovery_state(m_ref_rb2)

        m_ref_cur = copy.deepcopy(valid_refunded)
        m_ref_cur["cursor"]["SH"] = 2
        with pytest.raises(qmt_manifest.ManifestInvalidError):
            qmt_fetch_run._validate_inflight_recovery_state(m_ref_cur)

        # Contradictory: completed(rb>=3) missing fetch_interrupted_rollback failure entry
        m_comp_nofail = copy.deepcopy(valid_completed)
        m_comp_nofail["failures"] = []
        with pytest.raises(qmt_manifest.ManifestInvalidError):
            qmt_fetch_run._validate_inflight_recovery_state(m_comp_nofail)

        # Contradictory: completed(1 <= rb < 3) cursor mismatch for tier 1 and tier 3
        m_t1_badcur = copy.deepcopy(base_manifest)
        m_t1_badcur["inflight_rollbacks"] = {"SH:1": 1}
        m_t1_badcur["cursor"]["SH"] = 2
        m_t1_badcur["inflight_recovery_state"] = {
            "marker_digest": valid_digest,
            "phase": "completed",
            "tier": 1,
            "pre_refund_cursor": 1,
            "code": "600001.SH",
            "market": "SH",
            "universe_idx": 1,
        }
        with pytest.raises(qmt_manifest.ManifestInvalidError):
            qmt_fetch_run._validate_inflight_recovery_state(m_t1_badcur)

        # Contradictory: code still in pool_order / files
        m_still_pooled = copy.deepcopy(valid_refunded)
        m_still_pooled["pool_order"]["SH"] = [{"code": "600001.SH", "universe_idx": 1}]
        with pytest.raises(qmt_manifest.ManifestInvalidError):
            qmt_fetch_run._validate_inflight_recovery_state(m_still_pooled)

        # 2. End-to-end _run_startup rejects contradictory states with ZERO deletes or writes
        unlink_calls = 0
        commit_calls = 0

        def forbid_unlink(*args, **kwargs):
            nonlocal unlink_calls
            unlink_calls += 1
            raise AssertionError("unlink must not run on resume validation failure")

        def forbid_commit(*args, **kwargs):
            nonlocal commit_calls
            commit_calls += 1
            raise AssertionError("commit_stock/commit_final must not run on resume validation failure")

        for bad_manifest in (m_dup_intra, m_over_cur, m_no_cb):
            atomic_write_json(stg_fd, MANIFEST_NAME, bad_manifest, full_sync=False)
            before = _snapshot_tree(stg_path)
            with monkeypatch.context() as mc:
                mc.setattr(os, "unlink", forbid_unlink)
                mc.setattr(qmt_manifest, "commit_stock", forbid_commit)
                mc.setattr(qmt_manifest, "commit_final", forbid_commit)
                rep = qmt_fetch_run._run_startup(
                    src_fd,
                    stg_fd,
                    lock_fd=lock_fd,
                    stg_abs_path=norm_stg,
                    seed=seed,
                    source_mount=_DEFAULT_SOURCE_MOUNT,
                    src_abs_path=norm_src,
                )
            assert isinstance(rep, qmt_fetch_run.RunReport)
            assert rep.status == "startup_rejected"
            assert rep.exit_code == 1
            assert (stg_path / INFLIGHT).exists()
            assert _snapshot_tree(stg_path) == before
            assert unlink_calls == 0
            assert commit_calls == 0
    finally:
        os.close(lock_fd)


def test_resume_staged_export_log_noop_vs_recheck_and_legacy_recheck_pass_then_source_escape(
    roots, monkeypatch
):
    import qmt_fetch_run
    import qmt_manifest

    src_fd, stg_fd, src_path, stg_path = roots
    norm_stg = qmt_fsroot.normalize_abs_path(str(stg_path))
    norm_src = qmt_fsroot.normalize_abs_path(str(src_path))
    seed = "s4b-task1-test"

    tracked_rel = "1分钟K线_前复权/600000.SH_浦发_1分钟K线_前复权.csv"
    tracked_bytes = b"time,open\n20240102093100,10.0\n"
    tracked_sha = hashlib.sha256(tracked_bytes).hexdigest()

    base_manifest, export_log_bytes = _seed_manifest()
    base_manifest["files"] = [
        {
            "stock_code": "600000.SH",
            "period": "1m",
            "relative_path": tracked_rel,
            "bytes": len(tracked_bytes),
            "sha256": tracked_sha,
        },
        {
            "stock_code": "600000.SH",
            "period": "daily",
            "relative_path": "日K线_前复权/600000.SH_浦发_日K线_前复权.csv",
            "bytes": len(tracked_bytes),
            "sha256": tracked_sha,
        },
    ]
    base_manifest["pool_order"]["SH"] = [{"code": "600000.SH", "universe_idx": 0}]
    base_manifest["cursor"]["SH"] = 1
    base_manifest["committed_bytes"] = len(export_log_bytes) + 2 * len(tracked_bytes)

    _put_source_file(src_path, "export_log.csv", export_log_bytes)
    _put_source_file(stg_path, "export_log.csv", export_log_bytes)
    _put_source_file(stg_path, tracked_rel, tracked_bytes)
    _put_source_file(
        stg_path, "日K线_前复权/600000.SH_浦发_日K线_前复权.csv", tracked_bytes
    )

    lock_fd = _setup_claimed_staging(stg_fd, stg_path, seed=seed)
    try:
        # 1. Exact match without recheck -> true no-op (+0 committed_bytes, 0 writes)
        atomic_write_json(stg_fd, MANIFEST_NAME, base_manifest, full_sync=False)
        writes = 0

        def forbid_any_write(*args, **kwargs):
            nonlocal writes
            writes += 1
            raise AssertionError("no writes allowed on staged export_log no-op")

        with monkeypatch.context() as mc:
            mc.setattr(qmt_manifest, "commit_stock", forbid_any_write)
            mc.setattr(qmt_manifest, "commit_final", forbid_any_write)
            mc.setattr(qmt_fetch, "copy_one", forbid_any_write)
            mc.setattr(os, "replace", forbid_any_write)
            mc.setattr(os, "unlink", forbid_any_write)
            state_ok = qmt_fetch_run._run_startup(
                src_fd,
                stg_fd,
                lock_fd=lock_fd,
                stg_abs_path=norm_stg,
                seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT,
                src_abs_path=norm_src,
            )
        assert not isinstance(state_ok, qmt_fetch_run.RunReport)
        assert state_ok.budget.used == base_manifest["committed_bytes"]
        assert state_ok.recheck_verdict is None
        assert writes == 0

        # 2. Without owes_staging_recheck: tampered staged_export_log.relative_path or corrupted bytes -> startup_rejected
        m_bad_rel = copy.deepcopy(base_manifest)
        m_bad_rel["staged_export_log"]["relative_path"] = "1分钟K线_前复权/export_log.csv"
        atomic_write_json(stg_fd, MANIFEST_NAME, m_bad_rel, full_sync=False)
        before = _snapshot_tree(stg_path)
        rep_bad_rel = qmt_fetch_run._run_startup(
            src_fd,
            stg_fd,
            lock_fd=lock_fd,
            stg_abs_path=norm_stg,
            seed=seed,
            source_mount=_DEFAULT_SOURCE_MOUNT,
            src_abs_path=norm_src,
        )
        assert isinstance(rep_bad_rel, qmt_fetch_run.RunReport)
        assert rep_bad_rel.status == "startup_rejected"
        assert rep_bad_rel.exit_code == 1
        assert _snapshot_tree(stg_path) == before

        atomic_write_json(stg_fd, MANIFEST_NAME, base_manifest, full_sync=False)
        (stg_path / "export_log.csv").write_bytes(b"corrupted" * 3)
        rep_bad_bytes = qmt_fetch_run._run_startup(
            src_fd,
            stg_fd,
            lock_fd=lock_fd,
            stg_abs_path=norm_stg,
            seed=seed,
            source_mount=_DEFAULT_SOURCE_MOUNT,
            src_abs_path=norm_src,
        )
        assert isinstance(rep_bad_bytes, qmt_fetch_run.RunReport)
        assert rep_bad_bytes.status == "startup_rejected"
        assert rep_bad_bytes.exit_code == 1
        (stg_path / "export_log.csv").write_bytes(export_log_bytes)

        # 3. WITH owes_staging_recheck: missing / corrupted / tampered staged_export_log.relative_path
        #    -> attest_staging_recheck(passed=False) -> staging_recheck_failed
        fatal_stg = {
            "kind": "staging_path_escape",
            "relative_path": tracked_rel,
            "component": "600000.SH_浦发_1分钟K线_前复权.csv",
            "errno": "ELOOP",
        }
        m_recheck = copy.deepcopy(base_manifest)
        m_recheck["stopped_reason"] = "staging_path_escape"
        m_recheck["fetch_fatal_error"] = fatal_stg

        # 3a. With committed_bytes present + tampered staged_export_log.relative_path -> persists staging_recheck_failed
        m_recheck_bad_rel = copy.deepcopy(m_recheck)
        m_recheck_bad_rel["staged_export_log"]["relative_path"] = "subdir/export_log.csv"
        atomic_write_json(stg_fd, MANIFEST_NAME, m_recheck_bad_rel, full_sync=False)
        attest_calls: list[bool] = []
        real_attest = qmt_manifest.attest_staging_recheck

        def spy_attest(ledger_arg, *, passed):
            attest_calls.append(passed)
            return real_attest(ledger_arg, passed=passed)

        with monkeypatch.context() as mc:
            mc.setattr(qmt_manifest, "attest_staging_recheck", spy_attest)
            rep_rc_rel = qmt_fetch_run._run_startup(
                src_fd,
                stg_fd,
                lock_fd=lock_fd,
                stg_abs_path=norm_stg,
                seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT,
                src_abs_path=norm_src,
            )
        assert attest_calls == [False]
        assert isinstance(rep_rc_rel, qmt_fetch_run.RunReport)
        assert rep_rc_rel.status == "staging_recheck_failed"
        assert rep_rc_rel.exit_code == 1
        assert rep_rc_rel.stopped_reason == "staging_recheck_failed"
        assert rep_rc_rel.fetch_fatal_error == fatal_stg

        # 3b. Legacy manifest (lacks_cb=True) owing recheck with missing staged export_log.csv
        #     -> attest_staging_recheck(passed=False) -> staging_recheck_failed WITHOUT commit_final crash
        m_legacy_recheck = copy.deepcopy(m_recheck)
        del m_legacy_recheck["committed_bytes"]
        atomic_write_json(stg_fd, MANIFEST_NAME, m_legacy_recheck, full_sync=False)
        (stg_path / "export_log.csv").unlink()
        attest_calls.clear()
        commit_final_calls = 0
        real_commit_final = qmt_manifest.commit_final

        def spy_commit_final(*args, **kwargs):
            nonlocal commit_final_calls
            commit_final_calls += 1
            return real_commit_final(*args, **kwargs)

        with monkeypatch.context() as mc:
            mc.setattr(qmt_manifest, "attest_staging_recheck", spy_attest)
            mc.setattr(qmt_manifest, "commit_final", spy_commit_final)
            rep_leg_fail = qmt_fetch_run._run_startup(
                src_fd,
                stg_fd,
                lock_fd=lock_fd,
                stg_abs_path=norm_stg,
                seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT,
                src_abs_path=norm_src,
            )
        assert attest_calls == [False]
        assert commit_final_calls == 0
        assert isinstance(rep_leg_fail, qmt_fetch_run.RunReport)
        assert rep_leg_fail.status == "staging_recheck_failed"
        assert rep_leg_fail.exit_code == 1
        assert rep_leg_fail.fetch_fatal_error == fatal_stg

        # 4. Review Focus #1: Legacy manifest (lacks_cb=True) owing recheck PASSES P2-F3 recheck
        #    (recheck_verdict == "passed") and then hits source_path_escape -> _finalize_run DOES
        #    call commit_final with backfilled committed_bytes!
        (stg_path / "export_log.csv").write_bytes(export_log_bytes)
        atomic_write_json(stg_fd, MANIFEST_NAME, m_legacy_recheck, full_sync=False)
        attest_calls.clear()
        commit_final_calls = 0

        with monkeypatch.context() as mc:
            mc.setattr(qmt_manifest, "attest_staging_recheck", spy_attest)
            state_pass = qmt_fetch_run._run_startup(
                src_fd,
                stg_fd,
                lock_fd=lock_fd,
                stg_abs_path=norm_stg,
                seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT,
                src_abs_path=norm_src,
            )
        assert attest_calls == [True]
        assert not isinstance(state_pass, qmt_fetch_run.RunReport)
        assert state_pass.recheck_verdict == "passed"
        expected_cb = len(export_log_bytes) + 2 * len(tracked_bytes)
        assert state_pass.budget.used == expected_cb

        src_escape_exc = PathEscapeError(
            relative_path="日K线_前复权/600001.SH_x_日K线_前复权.csv",
            component="600001.SH_x_日K线_前复权.csv",
            errno=errno.ELOOP,
        )
        src_escape_exc.escape_kind = "source_path_escape"

        with monkeypatch.context() as mc:
            mc.setattr(qmt_manifest, "commit_final", spy_commit_final)
            rep_final = qmt_fetch_run._finalize_run(
                stg_fd,
                state_pass.last_committed_manifest,
                outcome=qmt_manifest.escape_stop(
                    kind="source_path_escape",
                    relative_path=src_escape_exc.relative_path,
                    component=src_escape_exc.component,
                    errno="ELOOP",
                ),
                ledger=state_pass.ledger,
                norm_stg_abs=state_pass.args.norm_stg_abs,
                lock_fd=lock_fd,
                norm_src_abs=state_pass.args.norm_src_abs,
                src_fd=src_fd,
                recheck_verdict=state_pass.recheck_verdict,
                primary_exc=src_escape_exc,
            )
        assert commit_final_calls == 1
        assert rep_final.exit_code == 1
        assert rep_final.status == "source_path_escape"
        assert rep_final.current_escape == {
            "kind": "source_path_escape",
            "relative_path": src_escape_exc.relative_path,
            "component": src_escape_exc.component,
            "errno": "ELOOP",
        }
        assert rep_final.manifest is not None
        assert rep_final.manifest["committed_bytes"] == expected_cb
        assert rep_final.fetch_fatal_error == fatal_stg
        disk_after, _ = qmt_fetch_run._read_manifest_with_digest(stg_fd)
        assert disk_after["committed_bytes"] == expected_cb

        # 5. D-S4b-1 criterion 3(b): Legacy manifest (lacks_cb=True) hitting early source
        #    export_log.csv escape:
        #    5a. Without owes_staging_recheck -> backfills committed_bytes & commits escape_stop
        #    5b. With owes_staging_recheck (recheck != "passed") -> no commit_final, preserves disk fatal
        outside_src_log = src_path.parent / "outside_src_export_log.csv"
        outside_src_log.write_bytes(export_log_bytes)
        (src_path / "export_log.csv").unlink()
        (src_path / "export_log.csv").symlink_to(outside_src_log)

        m_legacy_clean = copy.deepcopy(base_manifest)
        del m_legacy_clean["committed_bytes"]
        atomic_write_json(stg_fd, MANIFEST_NAME, m_legacy_clean, full_sync=False)
        commit_final_calls = 0
        with monkeypatch.context() as mc:
            mc.setattr(qmt_manifest, "commit_final", spy_commit_final)
            rep_early_clean = qmt_fetch_run._run_startup(
                src_fd,
                stg_fd,
                lock_fd=lock_fd,
                stg_abs_path=norm_stg,
                seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT,
                src_abs_path=norm_src,
            )
        assert commit_final_calls == 1
        assert isinstance(rep_early_clean, qmt_fetch_run.RunReport)
        assert rep_early_clean.status == "source_path_escape"
        assert rep_early_clean.exit_code == 1
        assert rep_early_clean.manifest is not None
        assert rep_early_clean.manifest["committed_bytes"] == expected_cb

        atomic_write_json(stg_fd, MANIFEST_NAME, m_legacy_recheck, full_sync=False)
        commit_final_calls = 0
        with monkeypatch.context() as mc:
            mc.setattr(qmt_manifest, "commit_final", spy_commit_final)
            rep_early_recheck = qmt_fetch_run._run_startup(
                src_fd,
                stg_fd,
                lock_fd=lock_fd,
                stg_abs_path=norm_stg,
                seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT,
                src_abs_path=norm_src,
            )
        assert commit_final_calls == 0
        assert isinstance(rep_early_recheck, qmt_fetch_run.RunReport)
        assert rep_early_recheck.status == "source_path_escape"
        assert rep_early_recheck.exit_code == 1
        assert rep_early_recheck.fetch_fatal_error == fatal_stg

        # Restore source export_log.csv, and test nested symlink in manifest["files"] during P2-F3 recheck
        (src_path / "export_log.csv").unlink()
        _put_source_file(src_path, "export_log.csv", export_log_bytes)
        outside_tracked = stg_path.parent / "outside_tracked.csv"
        outside_tracked.write_bytes(tracked_bytes)
        (stg_path / tracked_rel).unlink()
        (stg_path / tracked_rel).symlink_to(outside_tracked)
        atomic_write_json(stg_fd, MANIFEST_NAME, m_legacy_recheck, full_sync=False)
        commit_final_calls = 0
        with monkeypatch.context() as mc:
            mc.setattr(qmt_manifest, "commit_final", spy_commit_final)
            rep_recheck_sym = qmt_fetch_run._run_startup(
                src_fd,
                stg_fd,
                lock_fd=lock_fd,
                stg_abs_path=norm_stg,
                seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT,
                src_abs_path=norm_src,
            )
        assert commit_final_calls == 0
        assert isinstance(rep_recheck_sym, qmt_fetch_run.RunReport)
        assert rep_recheck_sym.status == "staging_path_escape"
        assert rep_recheck_sym.exit_code == 1
        assert rep_recheck_sym.current_escape is not None
        assert rep_recheck_sym.current_escape["relative_path"] == tracked_rel

        # 6. Source export_log.csv sha mismatch -> startup_rejected without touching staged export_log.csv
        (stg_path / tracked_rel).unlink()
        _put_source_file(stg_path, tracked_rel, tracked_bytes)
        atomic_write_json(stg_fd, MANIFEST_NAME, base_manifest, full_sync=False)
        (src_path / "export_log.csv").write_bytes(b"different-source-log")
        rep_src_mismatch = qmt_fetch_run._run_startup(
            src_fd,
            stg_fd,
            lock_fd=lock_fd,
            stg_abs_path=norm_stg,
            seed=seed,
            source_mount=_DEFAULT_SOURCE_MOUNT,
            src_abs_path=norm_src,
        )
        assert isinstance(rep_src_mismatch, qmt_fetch_run.RunReport)
        assert rep_src_mismatch.status == "startup_rejected"
        assert rep_src_mismatch.exit_code == 1
        assert (stg_path / "export_log.csv").read_bytes() == export_log_bytes

        # 7. With owes_staging_recheck and corrupted tracked file -> staging_recheck_failed
        (src_path / "export_log.csv").write_bytes(export_log_bytes)
        (stg_path / tracked_rel).write_bytes(b"corrupted-csv")
        atomic_write_json(stg_fd, MANIFEST_NAME, m_recheck, full_sync=False)
        rep_tracked_bad = qmt_fetch_run._run_startup(
            src_fd,
            stg_fd,
            lock_fd=lock_fd,
            stg_abs_path=norm_stg,
            seed=seed,
            source_mount=_DEFAULT_SOURCE_MOUNT,
            src_abs_path=norm_src,
        )
        assert isinstance(rep_tracked_bad, qmt_fetch_run.RunReport)
        assert rep_tracked_bad.status == "staging_recheck_failed"
        assert rep_tracked_bad.exit_code == 1
        assert rep_tracked_bad.stopped_reason == "staging_recheck_failed"
    finally:
        os.close(lock_fd)
