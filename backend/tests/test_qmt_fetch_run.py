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
