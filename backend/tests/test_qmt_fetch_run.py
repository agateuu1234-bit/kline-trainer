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
from qmt_manifest import MANIFEST_NAME, MANIFEST_VERSION, begin_run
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
        "manifest_version": MANIFEST_VERSION,
        "seed": "s4b-task1-test",
        "source_snapshot": {
            "export_log_sha256": export_log_sha,
            "universe": {"SH": list(universe_sh), "SZ": [], "BJ": []},
        },
        "source_mount": {
            "fstype": "smbfs",
            "device": "//user@host/share",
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
        "failure_code",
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
        assert report.error_type == "SourceMountForkedError"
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

        # 6. Dual-layer v1 / missing-committed_bytes v2 rejection (S5 D-S5-1)
        v1_m, export_log_bytes = _seed_manifest()
        v1_m["manifest_version"] = 1
        atomic_write_json(stg_fd, MANIFEST_NAME, v1_m, full_sync=False)
        with pytest.raises(qmt_manifest.ManifestVersionError):
            begin_run(stg_fd)

        v2_no_cb, _ = _seed_manifest()
        del v2_no_cb["committed_bytes"]
        atomic_write_json(stg_fd, MANIFEST_NAME, v2_no_cb, full_sync=False)
        with pytest.raises(qmt_manifest.ManifestInvalidError):
            begin_run(stg_fd)

        # Valid v2 commit_stock preserves explicit committed_bytes
        v2_m, _ = _seed_manifest()
        atomic_write_json(stg_fd, MANIFEST_NAME, v2_m, full_sync=False)
        v2_ledger = begin_run(stg_fd)
        v2_next = copy.deepcopy(v2_m)
        v2_next["cursor"]["SH"] = 1
        v2_committed = qmt_fetch_run._commit_stock_checked(
            stg_fd,
            v2_next,
            ledger=v2_ledger,
            last_committed_manifest=v2_m,
            norm_stg_abs=norm_stg,
            lock_fd=lock_fd,
        )
        assert isinstance(v2_committed, dict)
        assert v2_committed["committed_bytes"] == len(export_log_bytes)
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

        # v2 manifest without committed_bytes -> dual-layer rejection in begin_run & run_fetch
        legacy_fatal = copy.deepcopy(m_recheck)
        del legacy_fatal["committed_bytes"]
        atomic_write_json(stg_fd, MANIFEST_NAME, legacy_fatal, full_sync=False)
        with pytest.raises(qmt_manifest.ManifestInvalidError):
            begin_run(stg_fd)
        rep_missing_cb = qmt_fetch_run.run_fetch(
            src_fd,
            stg_fd,
            lock_fd=lock_fd,
            stg_abs_path=norm_stg,
            seed="s4b-task1-test",
            source_mount=_DEFAULT_SOURCE_MOUNT,
            src_abs_path=norm_src,
        )
        assert rep_missing_cb.status == "startup_rejected"
        assert rep_missing_cb.failure_code == "manifest_invalid"
        assert rep_missing_cb.exit_code == 1

        # With v2 committed_bytes and recheck_verdict == "passed" (Review Focus #1 shape):
        # commit_final IS called; current event is source_path_escape while retained
        # disk fetch_fatal_error stays staging_path_escape.
        ledger_pass, last_pass = _reset_manifest(m_recheck)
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
        tok = "@GMT-2026.12.01-12.00.00"
        snapshot_manifest["source_snapshot"]["gmt_token"] = tok
        snapshot_manifest["source_mount"]["gmt_token"] = tok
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
            "mount_check": {"verified_against_mount": True, "gmt_token": tok},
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

        # 3b. v2 manifest owing recheck with missing staged export_log.csv
        #     -> attest_staging_recheck(passed=False) -> staging_recheck_failed
        #     AND missing committed_bytes / v1 manifest -> dual-layer startup_rejected (0 writes/deletes)
        m_no_cb_recheck = copy.deepcopy(m_recheck)
        del m_no_cb_recheck["committed_bytes"]
        atomic_write_json(stg_fd, MANIFEST_NAME, m_no_cb_recheck, full_sync=False)
        with pytest.raises(qmt_manifest.ManifestInvalidError):
            begin_run(stg_fd)
        rep_no_cb_recheck = qmt_fetch_run.run_fetch(
            src_fd,
            stg_fd,
            lock_fd=lock_fd,
            stg_abs_path=norm_stg,
            seed=seed,
            source_mount=_DEFAULT_SOURCE_MOUNT,
            src_abs_path=norm_src,
        )
        assert rep_no_cb_recheck.status == "startup_rejected"
        assert rep_no_cb_recheck.failure_code == "manifest_invalid"

        atomic_write_json(stg_fd, MANIFEST_NAME, m_recheck, full_sync=False)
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
        assert commit_final_calls == 1
        assert isinstance(rep_leg_fail, qmt_fetch_run.RunReport)
        assert rep_leg_fail.status == "staging_recheck_failed"
        assert rep_leg_fail.exit_code == 1
        assert rep_leg_fail.fetch_fatal_error == fatal_stg

        # 4. Review Focus #1: v2 manifest owing recheck PASSES P2-F3 recheck
        #    (recheck_verdict == "passed") and then hits source_path_escape -> _finalize_run DOES
        #    call commit_final!
        (stg_path / "export_log.csv").write_bytes(export_log_bytes)
        atomic_write_json(stg_fd, MANIFEST_NAME, m_recheck, full_sync=False)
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

        # 5. v2 manifest hitting early source export_log.csv escape:
        #    5a. Without owes_staging_recheck -> commits escape_stop
        #    5b. With owes_staging_recheck (recheck != "passed") -> commits escape_stop retaining staging_path_escape
        outside_src_log = src_path.parent / "outside_src_export_log.csv"
        outside_src_log.write_bytes(export_log_bytes)
        (src_path / "export_log.csv").unlink()
        (src_path / "export_log.csv").symlink_to(outside_src_log)

        atomic_write_json(stg_fd, MANIFEST_NAME, base_manifest, full_sync=False)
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

        atomic_write_json(stg_fd, MANIFEST_NAME, m_recheck, full_sync=False)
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
        assert commit_final_calls == 1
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
        atomic_write_json(stg_fd, MANIFEST_NAME, m_recheck, full_sync=False)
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
        assert commit_final_calls == 1
        assert isinstance(rep_recheck_sym, qmt_fetch_run.RunReport)
        assert rep_recheck_sym.status == "staging_path_escape"
        assert rep_recheck_sym.exit_code == 1
        assert rep_recheck_sym.fetch_fatal_error == fatal_stg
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


# ── Task 4: D-S4b-2 Crash Recovery Engine ─────────────────────────


def _make_tracked_manifest_entry(
    code: str,
    market: str,
    universe_idx: int,
    rel_1m: str,
    data_1m: bytes,
    rel_daily: str,
    data_daily: bytes,
) -> tuple[list[dict], dict]:
    recs = [
        {
            "stock_code": code,
            "period": "1m",
            "relative_path": rel_1m,
            "bytes": len(data_1m),
            "sha256": hashlib.sha256(data_1m).hexdigest(),
        },
        {
            "stock_code": code,
            "period": "daily",
            "relative_path": rel_daily,
            "bytes": len(data_daily),
            "sha256": hashlib.sha256(data_daily).hexdigest(),
        },
    ]
    pool_entry = {"code": code, "universe_idx": universe_idx}
    return recs, pool_entry


def _write_marker_raw(stg_fd: int, raw: bytes) -> str:
    fd = os.open(
        qmt_fetch.INFLIGHT,
        os.O_WRONLY | os.O_CREAT | os.O_TRUNC | os.O_NOFOLLOW,
        0o600,
        dir_fd=stg_fd,
    )
    try:
        view = memoryview(raw)
        while view:
            n = os.write(fd, view)
            view = view[n:]
    finally:
        os.close(fd)
    return hashlib.sha256(raw).hexdigest()


def _write_valid_marker_json(
    stg_fd: int,
    code: str,
    universe_idx: int,
    rel_1m: str,
    rel_daily: str,
) -> tuple[dict, str]:
    marker = build_inflight_marker(
        Slot(code=code, market=code.rsplit(".", 1)[1], universe_idx=universe_idx),
        rel_1m,
        rel_daily,
    )
    raw = encode_json(marker)
    digest = _write_marker_raw(stg_fd, raw)
    return marker, digest


def _fd_dev_ino(fd: int) -> tuple[int, int]:
    st = os.fstat(fd)
    return (st.st_dev, st.st_ino)


def _path_dev_ino(p) -> tuple[int, int]:
    st = os.stat(p, follow_symlinks=False)
    return (st.st_dev, st.st_ino)


def test_o2f1_marker_fence_and_full_ordering_tiers_1_3_and_missing_parent_chain(
    roots, monkeypatch
):
    import qmt_fetch_run
    import qmt_manifest

    src_fd, stg_fd, src_path, stg_path = roots
    norm_stg = qmt_fsroot.normalize_abs_path(str(stg_path))
    norm_src = qmt_fsroot.normalize_abs_path(str(src_path))
    seed = "s4b-task4-o2f1"
    _put_source_file(src_path, "export_log.csv", _VALID_EXPORT_LOG_CSV)

    lock_fd = _setup_claimed_staging(stg_fd, stg_path, seed=seed)
    try:
        code0 = "600000.SH"
        rel_1m = "1分钟K线_前复权/600000.SH_浦发_1分钟K线_前复权.csv"
        rel_daily = "日K线_前复权/600000.SH_浦发_日K线_前复权.csv"
        data_1m = b"1m-tracked-bytes" * 4
        data_daily = b"daily-tracked-bytes" * 4

        base_manifest, export_log_bytes = _seed_manifest()
        base_manifest["seed"] = seed
        base_manifest["source_snapshot"]["export_log_sha256"] = hashlib.sha256(
            _VALID_EXPORT_LOG_CSV
        ).hexdigest()
        base_manifest["staged_export_log"] = {
            "relative_path": "export_log.csv",
            "bytes": len(_VALID_EXPORT_LOG_CSV),
            "sha256": hashlib.sha256(_VALID_EXPORT_LOG_CSV).hexdigest(),
        }

        recs0, pool0 = _make_tracked_manifest_entry(
            code0, "SH", 0, rel_1m, data_1m, rel_daily, data_daily
        )
        m_tier3 = copy.deepcopy(base_manifest)
        m_tier3["files"] = recs0
        m_tier3["pool_order"]["SH"] = [pool0]
        m_tier3["cursor"]["SH"] = 1
        m_tier3["committed_bytes"] = (
            len(_VALID_EXPORT_LOG_CSV) + len(data_1m) + len(data_daily)
        )

        # (i) Tier 3 post-os.replace marker write failure: EIO in fence leaves 0 unlinks + marker intact
        ledger = _begin_session(stg_fd, stg_path, m_tier3, _VALID_EXPORT_LOG_CSV)
        _put_source_file(stg_path, rel_1m, b"damaged-1m")
        _put_source_file(stg_path, rel_daily, data_daily)
        _put_source_file(stg_path, rel_1m + PART, b"part1m")
        _put_source_file(stg_path, rel_daily + PART, b"partd")
        _marker, _m_digest = _write_valid_marker_json(
            stg_fd, code0, 0, rel_1m, rel_daily
        )

        unlink_calls: list[str] = []
        real_unlink = os.unlink
        real_full_fsync = qmt_fsroot.full_fsync
        real_commit_stock = qmt_manifest.commit_stock

        def spy_unlink(path, *args, **kwargs):
            unlink_calls.append(path if isinstance(path, str) else str(path))
            return real_unlink(path, *args, **kwargs)

        def fail_fence_fsync(fd: int):
            if _fd_dev_ino(fd) == _path_dev_ino(stg_path / qmt_fetch.INFLIGHT):
                raise OSError(errno.EIO, "injected marker full_fsync EIO")
            return real_full_fsync(fd)

        budget = ByteBudget(limit=None, used=m_tier3["committed_bytes"])
        with monkeypatch.context() as mc:
            mc.setattr(os, "unlink", spy_unlink)
            mc.setattr(qmt_fsroot, "full_fsync", fail_fence_fsync)
            _, _, _, rep_fence_eio = qmt_fetch_run._recover_inflight(
                stg_fd,
                copy.deepcopy(m_tier3),
                ledger=ledger,
                budget=budget,
                norm_stg_abs=norm_stg,
                lock_fd=lock_fd,
                norm_src_abs=norm_src,
                src_fd=src_fd,
                last_committed_manifest=copy.deepcopy(m_tier3),
            )
        assert rep_fence_eio is not None
        assert rep_fence_eio.status == "os_error"
        assert rep_fence_eio.exit_code == 1
        assert unlink_calls == []
        assert (stg_path / qmt_fetch.INFLIGHT).is_file()
        assert (stg_path / rel_daily).read_bytes() == data_daily

        # Also EIO in fence stg_fd full_fsync leaves 0 unlinks + marker intact
        def fail_fence_stg_fsync(fd: int):
            if _fd_dev_ino(fd) == _fd_dev_ino(stg_fd):
                raise OSError(errno.EIO, "injected stg_fd fence EIO")
            return real_full_fsync(fd)

        with monkeypatch.context() as mc:
            mc.setattr(os, "unlink", spy_unlink)
            mc.setattr(qmt_fsroot, "full_fsync", fail_fence_stg_fsync)
            _, _, _, rep_fence_stg_eio = qmt_fetch_run._recover_inflight(
                stg_fd,
                copy.deepcopy(m_tier3),
                ledger=ledger,
                budget=budget,
                norm_stg_abs=norm_stg,
                lock_fd=lock_fd,
                norm_src_abs=norm_src,
                src_fd=src_fd,
                last_committed_manifest=copy.deepcopy(m_tier3),
            )
        assert rep_fence_stg_eio is not None
        assert rep_fence_stg_eio.status == "os_error"
        assert unlink_calls == []
        assert (stg_path / qmt_fetch.INFLIGHT).is_file()

        # (ii-a) Full Tier 3 sequence ordering at qmt_fsroot interface layer
        events: list[tuple[str, object]] = []
        marker_ino = _path_dev_ino(stg_path / qmt_fetch.INFLIGHT)
        stg_ino = _fd_dev_ino(stg_fd)
        p1m_ino = _path_dev_ino(stg_path / "1分钟K线_前复权")
        pd_ino = _path_dev_ino(stg_path / "日K线_前复权")

        def label_fd(fd: int) -> str:
            di = _fd_dev_ino(fd)
            if di == marker_ino:
                return "marker_fd"
            if di == stg_ino:
                return "stg_fd"
            if di == p1m_ino:
                return "dir_1m"
            if di == pd_ino:
                return "dir_daily"
            return f"fd:{di}"

        def trace_full_fsync(fd: int):
            events.append(("full_fsync", label_fd(fd)))
            return real_full_fsync(fd)

        def trace_unlink(path, *args, **kwargs):
            events.append(("unlink", path))
            return real_unlink(path, *args, **kwargs)

        def trace_commit_stock(stg_fd_, payload_, *, ledger, recovery=None):
            res = real_commit_stock(stg_fd_, payload_, ledger=ledger, recovery=recovery)
            events.append(("commit_stock", payload_.get("inflight_recovery_state")))
            return res

        with monkeypatch.context() as mc:
            mc.setattr(qmt_fsroot, "full_fsync", trace_full_fsync)
            mc.setattr(os, "unlink", trace_unlink)
            mc.setattr(qmt_manifest, "commit_stock", trace_commit_stock)
            updated3, rec3, excl3, rep3 = qmt_fetch_run._recover_inflight(
                stg_fd,
                copy.deepcopy(m_tier3),
                ledger=ledger,
                budget=budget,
                norm_stg_abs=norm_stg,
                lock_fd=lock_fd,
                norm_src_abs=norm_src,
                src_fd=src_fd,
                last_committed_manifest=copy.deepcopy(m_tier3),
            )
        assert rep3 is None
        assert rec3["tier"] == 3
        assert rec3["action"] == "rolled_back_committed"
        assert excl3 == set()
        assert updated3["inflight_recovery_state"] is None
        assert not (stg_path / qmt_fetch.INFLIGHT).exists()

        idx_fence_m = events.index(("full_fsync", "marker_fd"))
        idx_fence_s = events.index(("full_fsync", "stg_fd"))
        idx_unlink_1m = events.index(("unlink", "600000.SH_浦发_1分钟K线_前复权.csv"))
        idx_sync_1m = events.index(("full_fsync", "dir_1m"))
        idx_unlink_d = events.index(("unlink", "600000.SH_浦发_日K线_前复权.csv"))
        idx_sync_d = events.index(("full_fsync", "dir_daily"))
        idx_commit1 = next(
            i for i, ev in enumerate(events) if ev[0] == "commit_stock" and ev[1] is not None
        )
        idx_unlink_marker = events.index(("unlink", qmt_fetch.INFLIGHT))
        idx_final_stg_sync = max(
            i for i, ev in enumerate(events) if ev == ("full_fsync", "stg_fd")
        )
        idx_commit_clear = next(
            i for i, ev in enumerate(events) if ev[0] == "commit_stock" and ev[1] is None
        )

        assert idx_fence_m < idx_fence_s < idx_unlink_1m
        assert idx_unlink_1m < idx_sync_1m < idx_unlink_d < idx_sync_d < idx_commit1
        assert idx_commit1 < idx_unlink_marker < idx_final_stg_sync < idx_commit_clear

        # (ii-b) Full Tier 1 sequence ordering
        m_tier1 = copy.deepcopy(base_manifest)
        m_tier1["committed_bytes"] = len(_VALID_EXPORT_LOG_CSV)
        ledger1 = _begin_session(stg_fd, stg_path, m_tier1, _VALID_EXPORT_LOG_CSV)
        _put_source_file(stg_path, rel_1m, b"uncommitted-1m")
        _put_source_file(stg_path, rel_daily, b"uncommitted-d")
        _write_valid_marker_json(stg_fd, code0, 0, rel_1m, rel_daily)
        marker_ino1 = _path_dev_ino(stg_path / qmt_fetch.INFLIGHT)

        events1: list[tuple[str, object]] = []

        def trace_full_fsync1(fd: int):
            di = _fd_dev_ino(fd)
            lbl = (
                "marker_fd"
                if di == marker_ino1
                else "stg_fd"
                if di == stg_ino
                else "dir_1m"
                if di == p1m_ino
                else "dir_daily"
                if di == pd_ino
                else f"fd:{di}"
            )
            events1.append(("full_fsync", lbl))
            return real_full_fsync(fd)

        def trace_unlink1(path, *args, **kwargs):
            events1.append(("unlink", path))
            return real_unlink(path, *args, **kwargs)

        def trace_commit1(stg_fd_, payload_, *, ledger, recovery=None):
            res = real_commit_stock(stg_fd_, payload_, ledger=ledger, recovery=recovery)
            events1.append(("commit_stock", payload_.get("inflight_recovery_state")))
            return res

        budget1 = ByteBudget(limit=None, used=m_tier1["committed_bytes"])
        with monkeypatch.context() as mc:
            mc.setattr(qmt_fsroot, "full_fsync", trace_full_fsync1)
            mc.setattr(os, "unlink", trace_unlink1)
            mc.setattr(qmt_manifest, "commit_stock", trace_commit1)
            updated1, rec1, _, rep1 = qmt_fetch_run._recover_inflight(
                stg_fd,
                copy.deepcopy(m_tier1),
                ledger=ledger1,
                budget=budget1,
                norm_stg_abs=norm_stg,
                lock_fd=lock_fd,
                norm_src_abs=norm_src,
                src_fd=src_fd,
                last_committed_manifest=copy.deepcopy(m_tier1),
            )
        assert rep1 is None
        assert rec1["tier"] == 1
        assert rec1["action"] == "cleaned_uncommitted"
        assert updated1["inflight_recovery_state"] is None
        assert not (stg_path / rel_1m).exists()
        assert not (stg_path / rel_daily).exists()
        assert events1.index(("full_fsync", "marker_fd")) < events1.index(("full_fsync", "stg_fd"))
        i_u1 = events1.index(("unlink", "600000.SH_浦发_1分钟K线_前复权.csv"))
        i_s1 = events1.index(("full_fsync", "dir_1m"))
        i_u2 = events1.index(("unlink", "600000.SH_浦发_日K线_前复权.csv"))
        i_s2 = events1.index(("full_fsync", "dir_daily"))
        i_cm = next(i for i, ev in enumerate(events1) if ev[0] == "commit_stock" and ev[1] is not None)
        i_um = events1.index(("unlink", qmt_fetch.INFLIGHT))
        i_fs = max(i for i, ev in enumerate(events1) if ev == ("full_fsync", "stg_fd"))
        assert events1.index(("full_fsync", "stg_fd")) < i_u1 < i_s1 < i_u2 < i_s2 < i_cm < i_um < i_fs

        # (iii) Nested a/b/c/stock.csv with missing c calls full_fsync on b, a, stg_fd
        (stg_path / "a" / "b").mkdir(parents=True)
        ino_a = _path_dev_ino(stg_path / "a")
        ino_b = _path_dev_ino(stg_path / "a" / "b")
        synced_order: list[tuple[int, int]] = []

        def spy_nested_fsync(fd: int):
            synced_order.append(_fd_dev_ino(fd))
            return real_full_fsync(fd)

        with monkeypatch.context() as mc:
            mc.setattr(qmt_fsroot, "full_fsync", spy_nested_fsync)
            qmt_fetch_run._sync_target_absence_barrier(
                stg_fd,
                "a/b/c/stock.csv",
                do_unlink=True,
                assert_before_unlink=lambda: None,
            )
        assert synced_order == [ino_b, ino_a, stg_ino]

        # End-to-end Tier 3 with nested 1分钟K线_前复权/a/b/c/... where c is missing
        nested_rel_1m = "1分钟K线_前复权/a/b/c/600000.SH_浦发_1分钟K线_前复权.csv"
        (stg_path / "1分钟K线_前复权" / "a" / "b").mkdir(parents=True)
        ino_na = _path_dev_ino(stg_path / "1分钟K线_前复权" / "a")
        ino_nb = _path_dev_ino(stg_path / "1分钟K线_前复权" / "a" / "b")
        recs_nested, pool_nested = _make_tracked_manifest_entry(
            code0, "SH", 0, nested_rel_1m, data_1m, rel_daily, data_daily
        )
        m_nested = copy.deepcopy(base_manifest)
        m_nested["files"] = recs_nested
        m_nested["pool_order"]["SH"] = [pool_nested]
        m_nested["cursor"]["SH"] = 1
        m_nested["committed_bytes"] = len(_VALID_EXPORT_LOG_CSV) + len(data_1m) + len(data_daily)
        ledger_nested = _begin_session(stg_fd, stg_path, m_nested, _VALID_EXPORT_LOG_CSV)
        _put_source_file(stg_path, rel_daily, data_daily)
        _write_valid_marker_json(stg_fd, code0, 0, nested_rel_1m, rel_daily)

        nested_events: list[tuple[str, object]] = []

        def trace_nested_e2e_fsync(fd: int):
            nested_events.append(("full_fsync", _fd_dev_ino(fd)))
            return real_full_fsync(fd)

        def trace_nested_commit(stg_fd_, payload_, *, ledger, recovery=None):
            res = real_commit_stock(stg_fd_, payload_, ledger=ledger, recovery=recovery)
            nested_events.append(("commit_stock", None))
            return res

        with monkeypatch.context() as mc:
            mc.setattr(qmt_fsroot, "full_fsync", trace_nested_e2e_fsync)
            mc.setattr(qmt_manifest, "commit_stock", trace_nested_commit)
            _, rec_n, _, rep_n = qmt_fetch_run._recover_inflight(
                stg_fd,
                copy.deepcopy(m_nested),
                ledger=ledger_nested,
                budget=ByteBudget(limit=None, used=m_nested["committed_bytes"]),
                norm_stg_abs=norm_stg,
                lock_fd=lock_fd,
                norm_src_abs=norm_src,
                src_fd=src_fd,
                last_committed_manifest=copy.deepcopy(m_nested),
            )
        assert rep_n is None
        assert rec_n["tier"] == 3
        first_commit_idx = nested_events.index(("commit_stock", None))
        pre_commit_fsyncs = [
            ev[1] for ev in nested_events[:first_commit_idx] if ev[0] == "full_fsync"
        ]
        # Must include b -> a -> dir_1m -> stg_fd in exact bottom-up subsequence before commit
        pos_b = pre_commit_fsyncs.index(ino_nb)
        pos_a = pre_commit_fsyncs.index(ino_na)
        pos_p1m = pre_commit_fsyncs.index(p1m_ino)
        pos_stg = pre_commit_fsyncs.index(stg_ino, pos_p1m + 1)
        assert pos_b < pos_a < pos_p1m < pos_stg

        # Also verify completed replay on nested 1分钟K线_前复权/a/b/c/... with missing c
        # calls full_fsync on b -> a -> dir_1m -> stg_fd before unlink(INFLIGHT)
        _, dig_n_replay = _write_valid_marker_json(stg_fd, code0, 0, nested_rel_1m, rel_daily)
        m_n_replay = copy.deepcopy(base_manifest)
        m_n_replay["committed_bytes"] = len(_VALID_EXPORT_LOG_CSV)
        m_n_replay["inflight_rollbacks"] = {"SH:0": 1}
        m_n_replay["inflight_recovery_state"] = {
            "marker_digest": dig_n_replay,
            "phase": "completed",
            "tier": 3,
            "pre_refund_cursor": 0,
            "code": code0,
            "market": "SH",
            "universe_idx": 0,
        }
        ledger_nr = _begin_session(stg_fd, stg_path, m_n_replay, _VALID_EXPORT_LOG_CSV)
        nr_events: list[tuple[str, object]] = []

        def trace_nr_fsync(fd: int):
            nr_events.append(("full_fsync", _fd_dev_ino(fd)))
            return real_full_fsync(fd)

        def trace_nr_unlink(path, *args, **kwargs):
            nr_events.append(("unlink", path))
            return real_unlink(path, *args, **kwargs)

        with monkeypatch.context() as mc:
            mc.setattr(qmt_fsroot, "full_fsync", trace_nr_fsync)
            mc.setattr(os, "unlink", trace_nr_unlink)
            _, rec_nr, _, rep_nr = qmt_fetch_run._recover_inflight(
                stg_fd,
                copy.deepcopy(m_n_replay),
                ledger=ledger_nr,
                budget=ByteBudget(limit=None, used=m_n_replay["committed_bytes"]),
                norm_stg_abs=norm_stg,
                lock_fd=lock_fd,
                norm_src_abs=norm_src,
                src_fd=src_fd,
                last_committed_manifest=copy.deepcopy(m_n_replay),
            )
        assert rep_nr is None
        assert rec_nr["action"] == "replayed_completed_cleanup"
        nr_u_idx = nr_events.index(("unlink", qmt_fetch.INFLIGHT))
        nr_fsyncs = [ev[1] for ev in nr_events[:nr_u_idx] if ev[0] == "full_fsync"]
        p_b = nr_fsyncs.index(ino_nb)
        p_a = nr_fsyncs.index(ino_na)
        p_1m = nr_fsyncs.index(p1m_ino)
        p_stg = nr_fsyncs.index(stg_ino, p_1m + 1)
        assert p_b < p_a < p_1m < p_stg

        # (iv) Mid-walk parent symlink swap converts to PathEscapeError(staging_path_escape),
        #      preserves marker, and triggers P2-F3 on next run
        outside_dir = stg_path.parent / "outside_midwalk_dir"
        outside_dir.mkdir()
        ledger_sw = _begin_session(stg_fd, stg_path, m_tier3, _VALID_EXPORT_LOG_CSV)
        _put_source_file(stg_path, rel_1m, b"damaged-1m")
        _put_source_file(stg_path, rel_daily, data_daily)
        _write_valid_marker_json(stg_fd, code0, 0, rel_1m, rel_daily)

        # Direct _walk_parent_chain_for_recovery converts ELOOP to PathEscapeError
        (stg_path / "日K线_前复权" / "600000.SH_浦发_日K线_前复权.csv").unlink()
        (stg_path / "日K线_前复权").rmdir()
        (stg_path / "日K线_前复权").symlink_to(outside_dir)
        with pytest.raises(PathEscapeError) as ei_walk:
            qmt_fetch_run._walk_parent_chain_for_recovery(stg_fd, rel_daily)
        assert ei_walk.value.relative_path == rel_daily
        assert ei_walk.value.component == "日K线_前复权"
        assert ei_walk.value.errno in (errno.ELOOP, errno.ENOTDIR)
        assert getattr(ei_walk.value, "escape_kind", None) == "staging_path_escape"

        # Restore dir and swap parent mid-walk after 4-path precheck passes
        (stg_path / "日K线_前复权").unlink()
        _put_source_file(stg_path, rel_daily, data_daily)

        real_fence = qmt_fetch_run._fence_inflight_marker_durable

        def swap_parent_after_fence(stg_fd_, expected_digest_):
            real_fence(stg_fd_, expected_digest_)
            (stg_path / "日K线_前复权" / "600000.SH_浦发_日K线_前复权.csv").unlink()
            (stg_path / "日K线_前复权").rmdir()
            (stg_path / "日K线_前复权").symlink_to(outside_dir)

        with monkeypatch.context() as mc:
            mc.setattr(
                qmt_fetch_run, "_fence_inflight_marker_durable", swap_parent_after_fence
            )
            _, _, _, rep_midwalk = qmt_fetch_run._recover_inflight(
                stg_fd,
                copy.deepcopy(m_tier3),
                ledger=ledger_sw,
                budget=ByteBudget(limit=None, used=m_tier3["committed_bytes"]),
                norm_stg_abs=norm_stg,
                lock_fd=lock_fd,
                norm_src_abs=norm_src,
                src_fd=src_fd,
                last_committed_manifest=copy.deepcopy(m_tier3),
            )
        assert rep_midwalk is not None
        assert rep_midwalk.status == "staging_path_escape"
        assert rep_midwalk.exit_code == 1
        assert rep_midwalk.current_escape is not None
        assert rep_midwalk.current_escape["kind"] == "staging_path_escape"
        assert rep_midwalk.current_escape["relative_path"] == rel_daily
        assert rep_midwalk.current_escape["component"] == "日K线_前复权"
        assert rep_midwalk.current_escape["errno"] in ("ELOOP", "ENOTDIR")
        assert (stg_path / qmt_fetch.INFLIGHT).is_file()

        # Next run sees owes_staging_recheck == True and triggers P2-F3
        (stg_path / "日K线_前复权").unlink()
        _put_source_file(stg_path, rel_daily, b"repaired-wrong-bytes")
        recheck_called = False
        real_recheck = qmt_fetch_run._run_staging_recheck

        def spy_recheck(*args, **kwargs):
            nonlocal recheck_called
            recheck_called = True
            return real_recheck(*args, **kwargs)

        with monkeypatch.context() as mc:
            mc.setattr(qmt_fetch_run, "_run_staging_recheck", spy_recheck)
            rep_next = qmt_fetch_run._run_startup(
                src_fd,
                stg_fd,
                lock_fd=lock_fd,
                stg_abs_path=norm_stg,
                seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT,
                src_abs_path=norm_src,
            )
        assert recheck_called is True
        assert isinstance(rep_next, qmt_fetch_run.RunReport)
        assert rep_next.status == "staging_recheck_failed"
    finally:
        os.close(lock_fd)


def test_replay_branches_and_reappearing_target_rejection_and_remove_marker_notes(
    roots, monkeypatch
):
    import qmt_fetch_run
    import qmt_manifest

    src_fd, stg_fd, src_path, stg_path = roots
    norm_stg = qmt_fsroot.normalize_abs_path(str(stg_path))
    norm_src = qmt_fsroot.normalize_abs_path(str(src_path))
    seed = "s4b-task4-replay"
    _put_source_file(src_path, "export_log.csv", _VALID_EXPORT_LOG_CSV)

    lock_fd = _setup_claimed_staging(stg_fd, stg_path, seed=seed)
    try:
        code0 = "600000.SH"
        rel_1m = "1分钟K线_前复权/600000.SH_浦发_1分钟K线_前复权.csv"
        rel_daily = "日K线_前复权/600000.SH_浦发_日K线_前复权.csv"
        data_1m = b"1m-replay-data" * 5
        data_daily = b"daily-replay-data" * 5
        base_manifest, _ = _seed_manifest()
        base_manifest["seed"] = seed
        base_manifest["source_snapshot"]["export_log_sha256"] = hashlib.sha256(
            _VALID_EXPORT_LOG_CSV
        ).hexdigest()
        base_manifest["staged_export_log"] = {
            "relative_path": "export_log.csv",
            "bytes": len(_VALID_EXPORT_LOG_CSV),
            "sha256": hashlib.sha256(_VALID_EXPORT_LOG_CSV).hexdigest(),
        }

        real_full_fsync = qmt_fsroot.full_fsync
        real_unlink = os.unlink
        stg_ino = _fd_dev_ino(stg_fd)

        # 1. Tier 2 replay after manifest os.replace succeeded (dir full_fsync failed):
        #    pre-delete barriers run before unlink(INFLIGHT) -> full_fsync(stg_fd), and
        #    EIO during pre-delete preserves INFLIGHT
        recs0, pool0 = _make_tracked_manifest_entry(
            code0, "SH", 0, rel_1m, data_1m, rel_daily, data_daily
        )
        m_tier2 = copy.deepcopy(base_manifest)
        m_tier2["files"] = recs0
        m_tier2["pool_order"]["SH"] = [pool0]
        m_tier2["cursor"]["SH"] = 1
        m_tier2["committed_bytes"] = len(_VALID_EXPORT_LOG_CSV) + len(data_1m) + len(data_daily)
        ledger2 = _begin_session(stg_fd, stg_path, m_tier2, _VALID_EXPORT_LOG_CSV)
        _put_source_file(stg_path, rel_1m, data_1m)
        _put_source_file(stg_path, rel_daily, data_daily)
        _write_valid_marker_json(stg_fd, code0, 0, rel_1m, rel_daily)

        f1m_ino = _path_dev_ino(stg_path / rel_1m)

        def fail_tier2_file_sync(fd: int):
            if _fd_dev_ino(fd) == f1m_ino:
                raise OSError(errno.EIO, "tier2 pre-delete sync EIO")
            return real_full_fsync(fd)

        with monkeypatch.context() as mc:
            mc.setattr(qmt_fsroot, "full_fsync", fail_tier2_file_sync)
            _, _, _, rep_t2_eio = qmt_fetch_run._recover_inflight(
                stg_fd,
                copy.deepcopy(m_tier2),
                ledger=ledger2,
                budget=ByteBudget(limit=None, used=m_tier2["committed_bytes"]),
                norm_stg_abs=norm_stg,
                lock_fd=lock_fd,
                norm_src_abs=norm_src,
                src_fd=src_fd,
                last_committed_manifest=copy.deepcopy(m_tier2),
            )
        assert rep_t2_eio is not None
        assert rep_t2_eio.status == "os_error"
        assert rep_t2_eio.inflight_recovered is None
        assert (stg_path / qmt_fetch.INFLIGHT).is_file()

        t2_events: list[tuple[str, object]] = []

        def trace_t2_fsync(fd: int):
            t2_events.append(("full_fsync", _fd_dev_ino(fd)))
            return real_full_fsync(fd)

        def trace_t2_unlink(path, *args, **kwargs):
            t2_events.append(("unlink", path))
            return real_unlink(path, *args, **kwargs)

        with monkeypatch.context() as mc:
            mc.setattr(qmt_fsroot, "full_fsync", trace_t2_fsync)
            mc.setattr(os, "unlink", trace_t2_unlink)
            _, rec2, _, rep_t2_ok = qmt_fetch_run._recover_inflight(
                stg_fd,
                copy.deepcopy(m_tier2),
                ledger=ledger2,
                budget=ByteBudget(limit=None, used=m_tier2["committed_bytes"]),
                norm_stg_abs=norm_stg,
                lock_fd=lock_fd,
                norm_src_abs=norm_src,
                src_fd=src_fd,
                last_committed_manifest=copy.deepcopy(m_tier2),
            )
        assert rep_t2_ok is None
        assert rec2 == {
            "code": code0,
            "market": "SH",
            "universe_idx": 0,
            "tier": 2,
            "action": "kept_committed",
            "rollback_count": None,
            "converted_to_failure": False,
        }
        assert not (stg_path / qmt_fetch.INFLIGHT).exists()
        u_idx = t2_events.index(("unlink", qmt_fetch.INFLIGHT))
        assert ("full_fsync", f1m_ino) in t2_events[:u_idx]
        assert ("full_fsync", stg_ino) in t2_events[u_idx + 1 :]

        # 2. completed replay (both tier=1 and tier=3) + surviving parent sync when target[0] missing
        for replay_tier in (1, 3):
            (stg_path / "1分钟K线_前复权").mkdir(exist_ok=True)
            (stg_path / "日K线_前复权").mkdir(exist_ok=True)
            if (stg_path / rel_1m).exists():
                (stg_path / rel_1m).unlink()
            if (stg_path / rel_daily).exists():
                (stg_path / rel_daily).unlink()
            _, m_dig = _write_valid_marker_json(stg_fd, code0, 0, rel_1m, rel_daily)
            m_comp = copy.deepcopy(base_manifest)
            m_comp["committed_bytes"] = len(_VALID_EXPORT_LOG_CSV)
            m_comp["inflight_rollbacks"] = {"SH:0": 3 if replay_tier == 3 else 1}
            if replay_tier == 3:
                m_comp["failures"] = [
                    {
                        "stock_code": code0,
                        "market": "SH",
                        "universe_idx": 0,
                        "reason": "fetch_interrupted_rollback",
                        "attempts": 1,
                    }
                ]
                m_comp["cursor"]["SH"] = 1
            m_comp["inflight_recovery_state"] = {
                "marker_digest": m_dig,
                "phase": "completed",
                "tier": replay_tier,
                "pre_refund_cursor": 0,
                "code": code0,
                "market": "SH",
                "universe_idx": 0,
            }
            ledger_c = _begin_session(stg_fd, stg_path, m_comp, _VALID_EXPORT_LOG_CSV)

            p1m_ino = _path_dev_ino(stg_path / "1分钟K线_前复权")
            pd_ino = _path_dev_ino(stg_path / "日K线_前复权")
            comp_events: list[tuple[str, object]] = []

            def trace_c_fsync(fd: int):
                comp_events.append(("full_fsync", _fd_dev_ino(fd)))
                return real_full_fsync(fd)

            def trace_c_unlink(path, *args, **kwargs):
                comp_events.append(("unlink", path))
                return real_unlink(path, *args, **kwargs)

            with monkeypatch.context() as mc:
                mc.setattr(qmt_fsroot, "full_fsync", trace_c_fsync)
                mc.setattr(os, "unlink", trace_c_unlink)
                upd_c, rec_c, excl_c, rep_c = qmt_fetch_run._recover_inflight(
                    stg_fd,
                    copy.deepcopy(m_comp),
                    ledger=ledger_c,
                    budget=ByteBudget(limit=None, used=m_comp["committed_bytes"]),
                    norm_stg_abs=norm_stg,
                    lock_fd=lock_fd,
                    norm_src_abs=norm_src,
                    src_fd=src_fd,
                    last_committed_manifest=copy.deepcopy(m_comp),
                )
            assert rep_c is None
            assert rec_c["tier"] == replay_tier
            assert rec_c["action"] == "replayed_completed_cleanup"
            assert rec_c["converted_to_failure"] is (replay_tier == 3)
            if replay_tier == 3:
                assert excl_c == {("SH", 0)}
            else:
                assert excl_c == set()
            assert upd_c["inflight_recovery_state"] is None
            assert upd_c["inflight_rollbacks"]["SH:0"] == (3 if replay_tier == 3 else 1)
            uc_idx = comp_events.index(("unlink", qmt_fetch.INFLIGHT))
            assert ("full_fsync", p1m_ino) in comp_events[:uc_idx]
            assert ("full_fsync", pd_ino) in comp_events[:uc_idx]
            assert ("full_fsync", stg_ino) in comp_events[uc_idx + 1 :]

        # 3. Reappearing targets[i] during refunded AND completed replay -> startup_rejected, 0 unlinks, keeps marker
        for phase_name in ("refunded", "completed"):
            _, m_dig_re = _write_valid_marker_json(stg_fd, code0, 0, rel_1m, rel_daily)
            _put_source_file(stg_path, rel_1m, b"reappeared-target-1m")
            m_re = copy.deepcopy(base_manifest)
            m_re["committed_bytes"] = len(_VALID_EXPORT_LOG_CSV)
            m_re["inflight_rollbacks"] = {"SH:0": 3}
            if phase_name == "completed":
                m_re["failures"] = [
                    {
                        "stock_code": code0,
                        "market": "SH",
                        "universe_idx": 0,
                        "reason": "fetch_interrupted_rollback",
                        "attempts": 1,
                    }
                ]
                m_re["cursor"]["SH"] = 1
            m_re["inflight_recovery_state"] = {
                "marker_digest": m_dig_re,
                "phase": phase_name,
                "tier": 3,
                "pre_refund_cursor": 0,
                "code": code0,
                "market": "SH",
                "universe_idx": 0,
            }
            ledger_re = _begin_session(stg_fd, stg_path, m_re, _VALID_EXPORT_LOG_CSV)
            re_unlinks: list[str] = []

            def spy_re_unlink(path, *args, **kwargs):
                re_unlinks.append(path)
                return real_unlink(path, *args, **kwargs)

            with monkeypatch.context() as mc:
                mc.setattr(os, "unlink", spy_re_unlink)
                _, _, _, rep_re = qmt_fetch_run._recover_inflight(
                    stg_fd,
                    copy.deepcopy(m_re),
                    ledger=ledger_re,
                    budget=ByteBudget(limit=None, used=m_re["committed_bytes"]),
                    norm_stg_abs=norm_stg,
                    lock_fd=lock_fd,
                    norm_src_abs=norm_src,
                    src_fd=src_fd,
                    last_committed_manifest=copy.deepcopy(m_re),
                )
            assert rep_re is not None
            assert rep_re.status == "startup_rejected"
            assert rep_re.exit_code == 1
            assert rep_re.inflight_recovered is None
            assert re_unlinks == []
            assert (stg_path / qmt_fetch.INFLIGHT).is_file()
            assert (stg_path / rel_1m).is_file()
            (stg_path / rel_1m).unlink()

        # 4. refunded replay Commit 2 -> remove_inflight_marker -> state clear
        _, m_dig_ref = _write_valid_marker_json(stg_fd, code0, 0, rel_1m, rel_daily)
        m_ref = copy.deepcopy(base_manifest)
        m_ref["committed_bytes"] = len(_VALID_EXPORT_LOG_CSV)
        m_ref["inflight_rollbacks"] = {"SH:0": 3}
        m_ref["inflight_recovery_state"] = {
            "marker_digest": m_dig_ref,
            "phase": "refunded",
            "tier": 3,
            "pre_refund_cursor": 0,
            "code": code0,
            "market": "SH",
            "universe_idx": 0,
        }
        ledger_ref = _begin_session(stg_fd, stg_path, m_ref, _VALID_EXPORT_LOG_CSV)
        upd_ref, rec_ref, excl_ref, rep_ref = qmt_fetch_run._recover_inflight(
            stg_fd,
            copy.deepcopy(m_ref),
            ledger=ledger_ref,
            budget=ByteBudget(limit=None, used=m_ref["committed_bytes"]),
            norm_stg_abs=norm_stg,
            lock_fd=lock_fd,
            norm_src_abs=norm_src,
            src_fd=src_fd,
            last_committed_manifest=copy.deepcopy(m_ref),
        )
        assert rep_ref is None
        assert rec_ref == {
            "code": code0,
            "market": "SH",
            "universe_idx": 0,
            "tier": 3,
            "action": "replayed_refunded_to_failure",
            "rollback_count": 3,
            "converted_to_failure": True,
        }
        assert excl_ref == {("SH", 0)}
        assert upd_ref["cursor"]["SH"] == 1
        assert upd_ref["inflight_rollbacks"]["SH:0"] == 3
        assert upd_ref["failures"] == [
            {
                "stock_code": code0,
                "market": "SH",
                "universe_idx": 0,
                "reason": "fetch_interrupted_rollback",
                "attempts": 1,
            }
        ]
        assert upd_ref["inflight_recovery_state"] is None
        assert not (stg_path / qmt_fetch.INFLIGHT).exists()

        # 5. remove_inflight_marker unlink EIO (no durability note, marker retained)
        #    vs post-unlink full_fsync(stg_fd) EIO (preserves durability note, keeps state)
        (stg_path / qmt_fetch.INFLIGHT).unlink(missing_ok=True)
        _, m_dig_rm = _write_valid_marker_json(stg_fd, code0, 0, rel_1m, rel_daily)
        m_rm = copy.deepcopy(base_manifest)
        m_rm["committed_bytes"] = len(_VALID_EXPORT_LOG_CSV)
        m_rm["inflight_rollbacks"] = {"SH:0": 1}
        m_rm["inflight_recovery_state"] = {
            "marker_digest": m_dig_rm,
            "phase": "completed",
            "tier": 1,
            "pre_refund_cursor": 0,
            "code": code0,
            "market": "SH",
            "universe_idx": 0,
        }
        ledger_rm1 = _begin_session(stg_fd, stg_path, m_rm, _VALID_EXPORT_LOG_CSV)

        def fail_marker_unlink(path, *args, **kwargs):
            if path == qmt_fetch.INFLIGHT:
                raise OSError(errno.EIO, "unlink marker EIO")
            return real_unlink(path, *args, **kwargs)

        with monkeypatch.context() as mc:
            mc.setattr(os, "unlink", fail_marker_unlink)
            _, _, _, rep_unlink_eio = qmt_fetch_run._recover_inflight(
                stg_fd,
                copy.deepcopy(m_rm),
                ledger=ledger_rm1,
                budget=ByteBudget(limit=None, used=m_rm["committed_bytes"]),
                norm_stg_abs=norm_stg,
                lock_fd=lock_fd,
                norm_src_abs=norm_src,
                src_fd=src_fd,
                last_committed_manifest=copy.deepcopy(m_rm),
            )
        assert rep_unlink_eio is not None
        assert rep_unlink_eio.status == "os_error"
        assert rep_unlink_eio.exit_code == 1
        assert rep_unlink_eio.inflight_recovered is None
        assert "marker_deletion_durability=uncertain" not in rep_unlink_eio.notes
        assert (stg_path / qmt_fetch.INFLIGHT).is_file()

        # Now post-unlink full_fsync(stg_fd) EIO
        unlink_seen = False

        def trace_unlink_then_fail_sync(path, *args, **kwargs):
            nonlocal unlink_seen
            res = real_unlink(path, *args, **kwargs)
            if path == qmt_fetch.INFLIGHT:
                unlink_seen = True
            return res

        def fail_post_unlink_stg_sync(fd: int):
            if unlink_seen and _fd_dev_ino(fd) == stg_ino:
                raise OSError(errno.EIO, "post-unlink full_fsync EIO")
            return real_full_fsync(fd)

        ledger_rm2 = _begin_session(stg_fd, stg_path, m_rm, _VALID_EXPORT_LOG_CSV)
        with monkeypatch.context() as mc:
            mc.setattr(os, "unlink", trace_unlink_then_fail_sync)
            mc.setattr(qmt_fsroot, "full_fsync", fail_post_unlink_stg_sync)
            _, _, _, rep_postsync_eio = qmt_fetch_run._recover_inflight(
                stg_fd,
                copy.deepcopy(m_rm),
                ledger=ledger_rm2,
                budget=ByteBudget(limit=None, used=m_rm["committed_bytes"]),
                norm_stg_abs=norm_stg,
                lock_fd=lock_fd,
                norm_src_abs=norm_src,
                src_fd=src_fd,
                last_committed_manifest=copy.deepcopy(m_rm),
            )
        assert rep_postsync_eio is not None
        assert rep_postsync_eio.status == "os_error"
        assert rep_postsync_eio.exit_code == 1
        assert rep_postsync_eio.inflight_recovered is None
        assert "marker_deletion_durability=uncertain" in rep_postsync_eio.notes
        assert not (stg_path / qmt_fetch.INFLIGHT).exists()
        disk_after_eio, _ = qmt_fetch_run._read_manifest_with_digest(stg_fd)
        assert disk_after_eio["inflight_recovery_state"] is not None

        # Next run after post-unlink EIO hits (completed, missing) and clears state cleanly
        ledger_clr = _begin_session(stg_fd, stg_path, m_rm, _VALID_EXPORT_LOG_CSV)
        upd_clr, rec_clr, _, rep_clr = qmt_fetch_run._recover_inflight(
            stg_fd,
            copy.deepcopy(m_rm),
            ledger=ledger_clr,
            budget=ByteBudget(limit=None, used=m_rm["committed_bytes"]),
            norm_stg_abs=norm_stg,
            lock_fd=lock_fd,
            norm_src_abs=norm_src,
            src_fd=src_fd,
            last_committed_manifest=copy.deepcopy(m_rm),
        )
        assert rep_clr is None
        assert rec_clr == {
            "code": code0,
            "market": "SH",
            "universe_idx": 0,
            "tier": 1,
            "action": "replayed_completed_state_clear",
            "rollback_count": 1,
            "converted_to_failure": False,
        }
        assert upd_clr["inflight_recovery_state"] is None
    finally:
        os.close(lock_fd)


def test_boundary_manifest_and_marker_swaps_and_tier2_rewalk_protection(
    roots, monkeypatch
):
    import qmt_fetch_run
    import qmt_manifest

    src_fd, stg_fd, src_path, stg_path = roots
    norm_stg = qmt_fsroot.normalize_abs_path(str(stg_path))
    norm_src = qmt_fsroot.normalize_abs_path(str(src_path))
    seed = "s4b-task4-swaps"
    _put_source_file(src_path, "export_log.csv", _VALID_EXPORT_LOG_CSV)

    lock_fd = _setup_claimed_staging(stg_fd, stg_path, seed=seed)
    try:
        code0 = "600000.SH"
        rel_1m = "1分钟K线_前复权/600000.SH_浦发_1分钟K线_前复权.csv"
        rel_daily = "日K线_前复权/600000.SH_浦发_日K线_前复权.csv"
        data_1m = b"1m-swap-bytes" * 4
        data_daily = b"daily-swap-bytes" * 4
        base_manifest, _ = _seed_manifest()
        base_manifest["seed"] = seed
        base_manifest["source_snapshot"]["export_log_sha256"] = hashlib.sha256(
            _VALID_EXPORT_LOG_CSV
        ).hexdigest()
        base_manifest["staged_export_log"] = {
            "relative_path": "export_log.csv",
            "bytes": len(_VALID_EXPORT_LOG_CSV),
            "sha256": hashlib.sha256(_VALID_EXPORT_LOG_CSV).hexdigest(),
        }
        base_manifest["committed_bytes"] = len(_VALID_EXPORT_LOG_CSV)

        real_full_fsync = qmt_fsroot.full_fsync
        real_commit_stock = qmt_manifest.commit_stock
        real_read_manifest = qmt_fetch_run._read_manifest_with_digest

        # 1. Manifest swapped during targets[0] sync aborts before targets[1]/parts/marker unlink
        m_t1 = copy.deepcopy(base_manifest)
        m_swapped_other = copy.deepcopy(m_t1)
        m_swapped_other["cursor"]["SZ"] = 0
        m_swapped_other["inflight_rollbacks"] = {"SH:1": 1}

        ledger1 = _begin_session(stg_fd, stg_path, m_t1, _VALID_EXPORT_LOG_CSV)
        _put_source_file(stg_path, rel_1m, b"u1m")
        _put_source_file(stg_path, rel_daily, b"ud")
        _put_source_file(stg_path, rel_1m + PART, b"p1m")
        _put_source_file(stg_path, rel_daily + PART, b"pd")
        _write_valid_marker_json(stg_fd, code0, 0, rel_1m, rel_daily)
        p1m_ino = _path_dev_ino(stg_path / "1分钟K线_前复权")
        pd_ino = _path_dev_ino(stg_path / "日K线_前复权")
        swapped_once = False

        def swap_manifest_on_t0_sync(fd: int):
            nonlocal swapped_once
            real_full_fsync(fd)
            if not swapped_once and _fd_dev_ino(fd) == p1m_ino:
                swapped_once = True
                atomic_write_json(stg_fd, MANIFEST_NAME, m_swapped_other, full_sync=False)

        with monkeypatch.context() as mc:
            mc.setattr(qmt_fsroot, "full_fsync", swap_manifest_on_t0_sync)
            _, _, _, rep_mswap = qmt_fetch_run._recover_inflight(
                stg_fd,
                copy.deepcopy(m_t1),
                ledger=ledger1,
                budget=ByteBudget(limit=None, used=m_t1["committed_bytes"]),
                norm_stg_abs=norm_stg,
                lock_fd=lock_fd,
                norm_src_abs=norm_src,
                src_fd=src_fd,
                last_committed_manifest=copy.deepcopy(m_t1),
            )
        assert rep_mswap is not None
        assert rep_mswap.status == "startup_rejected"
        assert (stg_path / rel_daily).is_file()
        assert (stg_path / (rel_1m + PART)).is_file()
        assert (stg_path / (rel_daily + PART)).is_file()
        assert (stg_path / qmt_fetch.INFLIGHT).is_file()

        # 2. Marker swapped after targets[1] sync (with parts ABSENT) -> 0 commit_stock, keeps new marker
        ledger2 = _begin_session(stg_fd, stg_path, m_t1, _VALID_EXPORT_LOG_CSV)
        _put_source_file(stg_path, rel_1m, b"u1m")
        _put_source_file(stg_path, rel_daily, b"ud")
        (stg_path / (rel_1m + PART)).unlink(missing_ok=True)
        (stg_path / (rel_daily + PART)).unlink(missing_ok=True)
        _write_valid_marker_json(stg_fd, code0, 0, rel_1m, rel_daily)
        commit_calls_2 = 0
        swapped_m2 = False

        def swap_marker_on_t1_sync(fd: int):
            nonlocal swapped_m2
            real_full_fsync(fd)
            if not swapped_m2 and _fd_dev_ino(fd) == pd_ino:
                swapped_m2 = True
                _write_valid_marker_json(stg_fd, code0, 0, rel_1m, rel_daily)

        def spy_commit_2(*args, **kwargs):
            nonlocal commit_calls_2
            commit_calls_2 += 1
            return real_commit_stock(*args, **kwargs)

        with monkeypatch.context() as mc:
            mc.setattr(qmt_fsroot, "full_fsync", swap_marker_on_t1_sync)
            mc.setattr(qmt_manifest, "commit_stock", spy_commit_2)
            _, _, _, rep_mkswap = qmt_fetch_run._recover_inflight(
                stg_fd,
                copy.deepcopy(m_t1),
                ledger=ledger2,
                budget=ByteBudget(limit=None, used=m_t1["committed_bytes"]),
                norm_stg_abs=norm_stg,
                lock_fd=lock_fd,
                norm_src_abs=norm_src,
                src_fd=src_fd,
                last_committed_manifest=copy.deepcopy(m_t1),
            )
        assert rep_mkswap is not None
        assert rep_mkswap.status == "startup_rejected"
        assert commit_calls_2 == 0
        assert (stg_path / qmt_fetch.INFLIGHT).is_file()

        # 3. Marker swapped right before refunded replay Commit 2 -> 0 commit_stock, keeps new marker
        _, dig_ref = _write_valid_marker_json(stg_fd, code0, 0, rel_1m, rel_daily)
        m_ref = copy.deepcopy(base_manifest)
        m_ref["inflight_rollbacks"] = {"SH:0": 3}
        m_ref["inflight_recovery_state"] = {
            "marker_digest": dig_ref,
            "phase": "refunded",
            "tier": 3,
            "pre_refund_cursor": 0,
            "code": code0,
            "market": "SH",
            "universe_idx": 0,
        }
        ledger_ref = _begin_session(stg_fd, stg_path, m_ref, _VALID_EXPORT_LOG_CSV)
        commit_calls_ref = 0
        swapped_ref = False

        def swap_marker_before_c2(fd: int):
            nonlocal swapped_ref
            real_full_fsync(fd)
            if not swapped_ref and _fd_dev_ino(fd) == pd_ino:
                swapped_ref = True
                _write_valid_marker_json(stg_fd, code0, 0, rel_1m, rel_daily)

        def spy_commit_ref(*args, **kwargs):
            nonlocal commit_calls_ref
            commit_calls_ref += 1
            return real_commit_stock(*args, **kwargs)

        with monkeypatch.context() as mc:
            mc.setattr(qmt_fsroot, "full_fsync", swap_marker_before_c2)
            mc.setattr(qmt_manifest, "commit_stock", spy_commit_ref)
            _, _, _, rep_ref_sw = qmt_fetch_run._recover_inflight(
                stg_fd,
                copy.deepcopy(m_ref),
                ledger=ledger_ref,
                budget=ByteBudget(limit=None, used=m_ref["committed_bytes"]),
                norm_stg_abs=norm_stg,
                lock_fd=lock_fd,
                norm_src_abs=norm_src,
                src_fd=src_fd,
                last_committed_manifest=copy.deepcopy(m_ref),
            )
        assert rep_ref_sw is not None
        assert rep_ref_sw.status == "startup_rejected"
        assert rep_ref_sw.inflight_recovered is None
        assert commit_calls_ref == 0
        assert (stg_path / qmt_fetch.INFLIGHT).is_file()

        # 4. completed + missing marker with replanted marker before clear -> startup_rejected, 0 commit_stock
        (stg_path / qmt_fetch.INFLIGHT).unlink(missing_ok=True)
        m_comp_miss = copy.deepcopy(base_manifest)
        m_comp_miss["inflight_rollbacks"] = {"SH:0": 1}
        m_comp_miss["inflight_recovery_state"] = {
            "marker_digest": "a" * 64,
            "phase": "completed",
            "tier": 1,
            "pre_refund_cursor": 0,
            "code": code0,
            "market": "SH",
            "universe_idx": 0,
        }
        ledger_cm = _begin_session(stg_fd, stg_path, m_comp_miss, _VALID_EXPORT_LOG_CSV)
        stg_ino = _fd_dev_ino(stg_fd)
        replanted = False
        commit_calls_cm = 0

        def replant_on_stg_sync(fd: int):
            nonlocal replanted
            real_full_fsync(fd)
            if not replanted and _fd_dev_ino(fd) == stg_ino:
                replanted = True
                _write_valid_marker_json(stg_fd, code0, 0, rel_1m, rel_daily)

        def spy_commit_cm(*args, **kwargs):
            nonlocal commit_calls_cm
            commit_calls_cm += 1
            return real_commit_stock(*args, **kwargs)

        with monkeypatch.context() as mc:
            mc.setattr(qmt_fsroot, "full_fsync", replant_on_stg_sync)
            mc.setattr(qmt_manifest, "commit_stock", spy_commit_cm)
            _, _, _, rep_replant = qmt_fetch_run._recover_inflight(
                stg_fd,
                copy.deepcopy(m_comp_miss),
                ledger=ledger_cm,
                budget=ByteBudget(limit=None, used=m_comp_miss["committed_bytes"]),
                norm_stg_abs=norm_stg,
                lock_fd=lock_fd,
                norm_src_abs=norm_src,
                src_fd=src_fd,
                last_committed_manifest=copy.deepcopy(m_comp_miss),
            )
        assert rep_replant is not None
        assert rep_replant.status == "startup_rejected"
        assert rep_replant.inflight_recovered is None
        assert commit_calls_cm == 0
        assert (stg_path / qmt_fetch.INFLIGHT).is_file()

        # 5. Tier 2 protections
        recs0, pool0 = _make_tracked_manifest_entry(
            code0, "SH", 0, rel_1m, data_1m, rel_daily, data_daily
        )
        m_t2 = copy.deepcopy(base_manifest)
        m_t2["files"] = recs0
        m_t2["pool_order"]["SH"] = [pool0]
        m_t2["cursor"]["SH"] = 1
        m_t2["committed_bytes"] = len(_VALID_EXPORT_LOG_CSV) + len(data_1m) + len(data_daily)

        # 5a. Same-inode equal-length overwrite during full_fsync(file_fd) -> startup_rejected
        ledger_ow = _begin_session(stg_fd, stg_path, m_t2, _VALID_EXPORT_LOG_CSV)
        _put_source_file(stg_path, rel_1m, data_1m)
        _put_source_file(stg_path, rel_daily, data_daily)
        _write_valid_marker_json(stg_fd, code0, 0, rel_1m, rel_daily)
        f1m_ino = _path_dev_ino(stg_path / rel_1m)
        overwrote = False

        def overwrite_same_inode_on_sync(fd: int):
            nonlocal overwrote
            real_full_fsync(fd)
            if not overwrote and _fd_dev_ino(fd) == f1m_ino:
                overwrote = True
                wfd = os.open(
                    stg_path / rel_1m, os.O_WRONLY | os.O_NOFOLLOW
                )
                try:
                    os.write(wfd, b"X" * len(data_1m))
                finally:
                    os.close(wfd)

        with monkeypatch.context() as mc:
            mc.setattr(qmt_fsroot, "full_fsync", overwrite_same_inode_on_sync)
            _, _, _, rep_ow = qmt_fetch_run._recover_inflight(
                stg_fd,
                copy.deepcopy(m_t2),
                ledger=ledger_ow,
                budget=ByteBudget(limit=None, used=m_t2["committed_bytes"]),
                norm_stg_abs=norm_stg,
                lock_fd=lock_fd,
                norm_src_abs=norm_src,
                src_fd=src_fd,
                last_committed_manifest=copy.deepcopy(m_t2),
            )
        assert rep_ow is not None
        assert rep_ow.status == "startup_rejected"
        assert (stg_path / qmt_fetch.INFLIGHT).is_file()

        # 5b. Ancestor-dir swap with moved SAME inode during pre-delete sync -> startup_rejected
        ledger_anc = _begin_session(stg_fd, stg_path, m_t2, _VALID_EXPORT_LOG_CSV)
        _put_source_file(stg_path, rel_1m, data_1m)
        _put_source_file(stg_path, rel_daily, data_daily)
        _write_valid_marker_json(stg_fd, code0, 0, rel_1m, rel_daily)
        f1m_ino = _path_dev_ino(stg_path / rel_1m)
        anc_swapped = False

        def swap_ancestor_preserve_inode(fd: int):
            nonlocal anc_swapped
            real_full_fsync(fd)
            if not anc_swapped and _fd_dev_ino(fd) == f1m_ino:
                anc_swapped = True
                old_dir = stg_path / "1分钟K线_前复权"
                tmp_hold = stg_path.parent / "moved_leaf.csv"
                os.replace(old_dir / "600000.SH_浦发_1分钟K线_前复权.csv", tmp_hold)
                old_dir.rmdir()
                old_dir.mkdir()
                os.replace(tmp_hold, old_dir / "600000.SH_浦发_1分钟K线_前复权.csv")

        with monkeypatch.context() as mc:
            mc.setattr(qmt_fsroot, "full_fsync", swap_ancestor_preserve_inode)
            _, _, _, rep_anc = qmt_fetch_run._recover_inflight(
                stg_fd,
                copy.deepcopy(m_t2),
                ledger=ledger_anc,
                budget=ByteBudget(limit=None, used=m_t2["committed_bytes"]),
                norm_stg_abs=norm_stg,
                lock_fd=lock_fd,
                norm_src_abs=norm_src,
                src_fd=src_fd,
                last_committed_manifest=copy.deepcopy(m_t2),
            )
        assert rep_anc is not None
        assert rep_anc.status == "startup_rejected"
        assert (stg_path / qmt_fetch.INFLIGHT).is_file()

        # 5c. Marker swap during final step 4.1 hash recheck -> startup_rejected, new marker kept
        ledger_mk_recheck = _begin_session(stg_fd, stg_path, m_t2, _VALID_EXPORT_LOG_CSV)
        _put_source_file(stg_path, rel_1m, data_1m)
        _put_source_file(stg_path, rel_daily, data_daily)
        _write_valid_marker_json(stg_fd, code0, 0, rel_1m, rel_daily)
        real_lseek = os.lseek
        lseek_count = 0

        def swap_marker_during_step4_recheck(fd: int, pos: int, how: int):
            nonlocal lseek_count
            res = real_lseek(fd, pos, how)
            lseek_count += 1
            if lseek_count == 3:
                _write_valid_marker_json(stg_fd, code0, 0, rel_1m, rel_daily)
            return res

        with monkeypatch.context() as mc:
            mc.setattr(os, "lseek", swap_marker_during_step4_recheck)
            _, _, _, rep_step4_mk = qmt_fetch_run._recover_inflight(
                stg_fd,
                copy.deepcopy(m_t2),
                ledger=ledger_mk_recheck,
                budget=ByteBudget(limit=None, used=m_t2["committed_bytes"]),
                norm_stg_abs=norm_stg,
                lock_fd=lock_fd,
                norm_src_abs=norm_src,
                src_fd=src_fd,
                last_committed_manifest=copy.deepcopy(m_t2),
            )
        assert rep_step4_mk is not None
        assert rep_step4_mk.status == "startup_rejected"
        assert (stg_path / qmt_fetch.INFLIGHT).is_file()

        # 5d. S_ISLNK planted during full_fsync(file_fd_i) -> staging_path_escape with full target_i
        outside_file = stg_path.parent / "outside_leaf_sym.csv"
        outside_file.write_bytes(data_1m)
        ledger_sym_sync = _begin_session(stg_fd, stg_path, m_t2, _VALID_EXPORT_LOG_CSV)
        _put_source_file(stg_path, rel_1m, data_1m)
        _put_source_file(stg_path, rel_daily, data_daily)
        _write_valid_marker_json(stg_fd, code0, 0, rel_1m, rel_daily)
        f1m_ino = _path_dev_ino(stg_path / rel_1m)
        planted_sym = False

        def plant_symlink_on_file_sync(fd: int):
            nonlocal planted_sym
            real_full_fsync(fd)
            if not planted_sym and _fd_dev_ino(fd) == f1m_ino:
                planted_sym = True
                (stg_path / rel_1m).unlink()
                (stg_path / rel_1m).symlink_to(outside_file)

        with monkeypatch.context() as mc:
            mc.setattr(qmt_fsroot, "full_fsync", plant_symlink_on_file_sync)
            _, _, _, rep_sym_sync = qmt_fetch_run._recover_inflight(
                stg_fd,
                copy.deepcopy(m_t2),
                ledger=ledger_sym_sync,
                budget=ByteBudget(limit=None, used=m_t2["committed_bytes"]),
                norm_stg_abs=norm_stg,
                lock_fd=lock_fd,
                norm_src_abs=norm_src,
                src_fd=src_fd,
                last_committed_manifest=copy.deepcopy(m_t2),
            )
        assert rep_sym_sync is not None
        assert rep_sym_sync.status == "staging_path_escape"
        assert rep_sym_sync.fetch_fatal_error is not None
        assert rep_sym_sync.fetch_fatal_error["relative_path"] == rel_1m
        assert rep_sym_sync.current_escape["relative_path"] == rel_1m
        assert (stg_path / qmt_fetch.INFLIGHT).is_file()

        # 5e. Nested PathEscapeError in Tier 2 open_regular_probe preserves full target_i,
        #     and restoring bytes + rerunning clears sticky fatal via P2-F3 + Tier 2
        nested_rel = "1分钟K线_前复权/nested_sub/600000.SH_浦发_1分钟K线_前复权.csv"
        (stg_path / rel_1m).unlink()
        (stg_path / "1分钟K线_前复权" / "nested_sub").mkdir(parents=True, exist_ok=True)
        (stg_path / nested_rel).symlink_to(outside_file)
        recs_n, pool_n = _make_tracked_manifest_entry(
            code0, "SH", 0, nested_rel, data_1m, rel_daily, data_daily
        )
        m_n_t2 = copy.deepcopy(base_manifest)
        m_n_t2["files"] = recs_n
        m_n_t2["pool_order"]["SH"] = [pool_n]
        m_n_t2["cursor"]["SH"] = 1
        m_n_t2["committed_bytes"] = len(_VALID_EXPORT_LOG_CSV) + len(data_1m) + len(data_daily)
        ledger_n2 = _begin_session(stg_fd, stg_path, m_n_t2, _VALID_EXPORT_LOG_CSV)
        _write_valid_marker_json(stg_fd, code0, 0, nested_rel, rel_daily)

        _, _, _, rep_n_esc = qmt_fetch_run._recover_inflight(
            stg_fd,
            copy.deepcopy(m_n_t2),
            ledger=ledger_n2,
            budget=ByteBudget(limit=None, used=m_n_t2["committed_bytes"]),
            norm_stg_abs=norm_stg,
            lock_fd=lock_fd,
            norm_src_abs=norm_src,
            src_fd=src_fd,
            last_committed_manifest=copy.deepcopy(m_n_t2),
        )
        assert rep_n_esc is not None
        assert rep_n_esc.status == "staging_path_escape"
        assert rep_n_esc.current_escape["relative_path"] == nested_rel
        assert rep_n_esc.fetch_fatal_error["relative_path"] == nested_rel

        # Restore file & rerun startup -> P2-F3 passes -> Tier 2 deletes marker -> clean_finish clears fatal
        (stg_path / nested_rel).unlink()
        _put_source_file(stg_path, nested_rel, data_1m)
        st_rerun = qmt_fetch_run._run_startup(
            src_fd,
            stg_fd,
            lock_fd=lock_fd,
            stg_abs_path=norm_stg,
            seed=seed,
            source_mount=_DEFAULT_SOURCE_MOUNT,
            src_abs_path=norm_src,
        )
        assert isinstance(st_rerun, qmt_fetch_run._StartupState)
        assert st_rerun.recheck_verdict == "passed"
        upd_n2, rec_n2, _, rep_n2_ok = qmt_fetch_run._recover_inflight(
            stg_fd,
            copy.deepcopy(st_rerun.manifest),
            ledger=st_rerun.ledger,
            budget=st_rerun.budget,
            norm_stg_abs=norm_stg,
            lock_fd=lock_fd,
            norm_src_abs=norm_src,
            src_fd=src_fd,
            last_committed_manifest=copy.deepcopy(st_rerun.last_committed_manifest),
            recheck_verdict=st_rerun.recheck_verdict,
        )
        assert rep_n2_ok is None
        assert rec_n2["tier"] == 2
        assert not (stg_path / qmt_fetch.INFLIGHT).exists()
        rep_fin = qmt_fetch_run._finalize_run(
            stg_fd,
            upd_n2,
            outcome=qmt_manifest.clean_finish(
                revisited_fatal_path=True, staging_recheck="passed"
            ),
            ledger=st_rerun.ledger,
            norm_stg_abs=norm_stg,
            lock_fd=lock_fd,
            norm_src_abs=norm_src,
            src_fd=src_fd,
            recheck_verdict=st_rerun.recheck_verdict,
        )
        assert rep_fin.exit_code == 0
        assert rep_fin.status == "completed"
        assert rep_fin.fetch_fatal_error is None

        # 5f. Review Focus #2: _close_or_note close error surfacing in RunReport.notes
        #     during _fence_inflight_marker_durable, _walk_parent_chain_for_recovery, and Tier 2
        real_close = os.close

        # 5f-1. _fence_inflight_marker_durable EIO + close EIO
        ledger_fclose = _begin_session(stg_fd, stg_path, m_t2, _VALID_EXPORT_LOG_CSV)
        _put_source_file(stg_path, rel_1m, b"damaged-1m")
        _put_source_file(stg_path, rel_daily, data_daily)
        _write_valid_marker_json(stg_fd, code0, 0, rel_1m, rel_daily)
        m_ino = _path_dev_ino(stg_path / qmt_fetch.INFLIGHT)
        fence_sync_failed = False

        def fail_marker_sync_and_close_fsync(fd: int):
            nonlocal fence_sync_failed
            if _fd_dev_ino(fd) == m_ino:
                fence_sync_failed = True
                raise OSError(errno.EIO, "fence marker sync fail")
            return real_full_fsync(fd)

        def fail_marker_close(fd: int):
            if fence_sync_failed and _fd_dev_ino(fd) == m_ino:
                real_close(fd)
                raise OSError(errno.EIO, "fence marker close fail")
            return real_close(fd)

        with monkeypatch.context() as mc:
            mc.setattr(qmt_fsroot, "full_fsync", fail_marker_sync_and_close_fsync)
            mc.setattr(os, "close", fail_marker_close)
            _, _, _, rep_fc = qmt_fetch_run._recover_inflight(
                stg_fd,
                copy.deepcopy(m_t2),
                ledger=ledger_fclose,
                budget=ByteBudget(limit=None, used=m_t2["committed_bytes"]),
                norm_stg_abs=norm_stg,
                lock_fd=lock_fd,
                norm_src_abs=norm_src,
                src_fd=src_fd,
                last_committed_manifest=copy.deepcopy(m_t2),
            )
        assert rep_fc is not None
        assert rep_fc.status == "os_error"
        assert "fence marker sync fail" in (rep_fc.error_message or "")
        assert any("fence marker close fail" in n for n in rep_fc.notes)

        # 5f-2. Tier 2 full_fsync(file_fd_0) EIO + close(file_fd_0) EIO
        _put_source_file(stg_path, rel_1m, data_1m)
        _put_source_file(stg_path, rel_daily, data_daily)
        _write_valid_marker_json(stg_fd, code0, 0, rel_1m, rel_daily)
        ledger_t2c = _begin_session(stg_fd, stg_path, m_t2, _VALID_EXPORT_LOG_CSV)
        f1m_ino = _path_dev_ino(stg_path / rel_1m)
        t2_sync_failed = False

        def fail_t2_sync(fd: int):
            nonlocal t2_sync_failed
            if _fd_dev_ino(fd) == f1m_ino:
                t2_sync_failed = True
                raise OSError(errno.EIO, "tier2 file sync fail")
            return real_full_fsync(fd)

        def fail_t2_close(fd: int):
            if t2_sync_failed and _fd_dev_ino(fd) == f1m_ino:
                real_close(fd)
                raise OSError(errno.EIO, "tier2 file close fail")
            return real_close(fd)

        with monkeypatch.context() as mc:
            mc.setattr(qmt_fsroot, "full_fsync", fail_t2_sync)
            mc.setattr(os, "close", fail_t2_close)
            _, _, _, rep_t2c = qmt_fetch_run._recover_inflight(
                stg_fd,
                copy.deepcopy(m_t2),
                ledger=ledger_t2c,
                budget=ByteBudget(limit=None, used=m_t2["committed_bytes"]),
                norm_stg_abs=norm_stg,
                lock_fd=lock_fd,
                norm_src_abs=norm_src,
                src_fd=src_fd,
                last_committed_manifest=copy.deepcopy(m_t2),
            )
        assert rep_t2c is not None
        assert rep_t2c.status == "os_error"
        assert "tier2 file sync fail" in (rep_t2c.error_message or "")
        assert any("tier2 file close fail" in n for n in rep_t2c.notes)

        # 5f-3. _walk_parent_chain_for_recovery ELOOP + intermediate close EIO
        (stg_path / "1分钟K线_前复权" / "nested_sub" / "deep_bad").unlink() if (stg_path / "1分钟K线_前复权" / "nested_sub" / "deep_bad").is_symlink() else None
        (stg_path / "1分钟K线_前复权" / "nested_sub" / "deep_bad").symlink_to(outside_file)
        sub_dir_ino = _path_dev_ino(stg_path / "1分钟K线_前复权" / "nested_sub")

        def fail_subdir_close(fd: int):
            if _fd_dev_ino(fd) == sub_dir_ino:
                real_close(fd)
                raise OSError(errno.EIO, "walk subdir close fail")
            return real_close(fd)

        with monkeypatch.context() as mc:
            mc.setattr(os, "close", fail_subdir_close)
            with pytest.raises(PathEscapeError) as ei_wclose:
                qmt_fetch_run._walk_parent_chain_for_recovery(
                    stg_fd,
                    "1分钟K线_前复权/nested_sub/deep_bad/file.csv",
                )
        assert ei_wclose.value.escape_kind == "staging_path_escape"
        assert any("walk subdir close fail" in n for n in getattr(ei_wclose.value, "__notes__", ()))
    finally:
        os.close(lock_fd)


def test_tier3_legacy_overlap_reconciliation_pool_anchor_gate_and_matrix_edge_cases(
    roots, monkeypatch
):
    import qmt_fetch_run
    import qmt_manifest
    import qmt_pool

    src_fd, stg_fd, src_path, stg_path = roots
    norm_stg = qmt_fsroot.normalize_abs_path(str(stg_path))
    norm_src = qmt_fsroot.normalize_abs_path(str(src_path))
    seed = "s4b-task4-tier3-edges"
    _put_source_file(src_path, "export_log.csv", _VALID_EXPORT_LOG_CSV)

    lock_fd = _setup_claimed_staging(stg_fd, stg_path, seed=seed)
    try:
        code_sh0 = "600000.SH"
        code_sh1 = "600001.SH"
        rel_1m = "1分钟K线_前复权/600000.SH_浦发_1分钟K线_前复权.csv"
        rel_daily = "日K线_前复权/600000.SH_浦发_日K线_前复权.csv"
        data_1m = b"1m-overlap-bytes" * 6
        data_daily = b"daily-overlap-bytes" * 6
        _put_source_file(src_path, rel_1m, data_1m)
        _put_source_file(src_path, rel_daily, data_daily)

        base_manifest, _ = _seed_manifest(universe_sh=(code_sh0, code_sh1))
        base_manifest["seed"] = seed
        base_manifest["source_snapshot"]["export_log_sha256"] = hashlib.sha256(
            _VALID_EXPORT_LOG_CSV
        ).hexdigest()
        base_manifest["staged_export_log"] = {
            "relative_path": "export_log.csv",
            "bytes": len(_VALID_EXPORT_LOG_CSV),
            "sha256": hashlib.sha256(_VALID_EXPORT_LOG_CSV).hexdigest(),
        }

        recs0, pool0 = _make_tracked_manifest_entry(
            code_sh0, "SH", 0, rel_1m, data_1m, rel_daily, data_daily
        )
        baseline_bytes = len(_VALID_EXPORT_LOG_CSV)
        with_stock_bytes = baseline_bytes + len(data_1m) + len(data_daily)

        # 1. Legacy overlap (pool_order + files + failures(attempts=2)) with quota=None
        #    reconciles BEFORE fence/unlink, then Tier 3 refunds & plan_batch + copy_stock succeed same-run!
        m_overlap = copy.deepcopy(base_manifest)
        m_overlap["quota"] = None
        m_overlap["files"] = recs0
        m_overlap["pool_order"]["SH"] = [pool0]
        m_overlap["cursor"]["SH"] = 1
        m_overlap["committed_bytes"] = with_stock_bytes
        m_overlap["failures"] = [
            {
                "stock_code": code_sh0,
                "market": "SH",
                "universe_idx": 0,
                "reason": "fetch_missing_file",
                "attempts": 2,
            }
        ]
        ledger_ov = _begin_session(stg_fd, stg_path, m_overlap, _VALID_EXPORT_LOG_CSV)
        _put_source_file(stg_path, rel_1m, b"damaged-overlap-1m")
        _put_source_file(stg_path, rel_daily, data_daily)
        _write_valid_marker_json(stg_fd, code_sh0, 0, rel_1m, rel_daily)

        ov_events: list[str] = []
        real_commit = qmt_manifest.commit_stock
        real_fence = qmt_fetch_run._fence_inflight_marker_durable
        real_unlink = os.unlink

        def spy_ov_commit(stg_fd_, payload_, *, ledger, recovery=None):
            res = real_commit(stg_fd_, payload_, ledger=ledger, recovery=recovery)
            if recovery is None and payload_.get("batches"):
                ov_events.append("reconcile_commit")
            elif recovery is not None:
                ov_events.append("tier3_refund_commit")
            return res

        def spy_ov_fence(stg_fd_, dig_):
            ov_events.append("fence")
            return real_fence(stg_fd_, dig_)

        def spy_ov_unlink(path, *args, **kwargs):
            ov_events.append(f"unlink:{path}")
            return real_unlink(path, *args, **kwargs)

        budget_ov = ByteBudget(limit=None, used=with_stock_bytes)
        cur_quota = {"SH": 2, "SZ": 2, "BJ": 2}
        with monkeypatch.context() as mc:
            mc.setattr(qmt_manifest, "commit_stock", spy_ov_commit)
            mc.setattr(qmt_fetch_run, "_fence_inflight_marker_durable", spy_ov_fence)
            mc.setattr(os, "unlink", spy_ov_unlink)
            upd_ov, rec_ov, excl_ov, rep_ov = qmt_fetch_run._recover_inflight(
                stg_fd,
                copy.deepcopy(m_overlap),
                ledger=ledger_ov,
                budget=budget_ov,
                norm_stg_abs=norm_stg,
                lock_fd=lock_fd,
                norm_src_abs=norm_src,
                src_fd=src_fd,
                last_committed_manifest=copy.deepcopy(m_overlap),
                resolved_quota=cur_quota,
            )
        assert rep_ov is None
        assert rec_ov["tier"] == 3
        assert rec_ov["action"] == "rolled_back_committed"
        assert excl_ov == set()
        assert ov_events.index("reconcile_commit") < ov_events.index("fence")
        assert ov_events.index("fence") < ov_events.index("tier3_refund_commit")
        assert any(e.startswith("unlink:") for e in ov_events)
        assert ov_events.index("fence") < next(
            i for i, e in enumerate(ov_events) if e.startswith("unlink:")
        )
        assert upd_ov["failures"] == []
        assert upd_ov["batches"] == [
            {
                "seed": seed,
                "quota": cur_quota,
                "quota_source": "current_run",
                "added": [code_sh0],
                "reconciled": True,
            }
        ]
        assert upd_ov["committed_bytes"] == baseline_bytes
        assert budget_ov.used == baseline_bytes
        assert upd_ov["cursor"]["SH"] == 0

        # Same-run plan_batch picks up code_sh0 and copy_stock restores exact baseline + stock bytes
        batch = qmt_pool.plan_batch(
            upd_ov["source_snapshot"]["universe"],
            upd_ov["cursor"],
            cur_quota,
            failures=upd_ov["failures"],
        )
        assert any(s.code == code_sh0 for s in batch)
        st_refetch, m_refetched = qmt_fetch.copy_stock(
            src_fd,
            stg_fd,
            Slot(code=code_sh0, market="SH", universe_idx=0),
            rel_1m,
            rel_daily,
            upd_ov,
            ledger=ledger_ov,
            budget=budget_ov,
        )
        assert st_refetch == "committed"
        assert m_refetched["committed_bytes"] == with_stock_bytes

        # 1b. Overlap with VALID historical quota records historical quota without quota_source
        m_ov_validq = copy.deepcopy(m_overlap)
        m_ov_validq["quota"] = {"SH": 7, "SZ": 8, "BJ": 9}
        ledger_ovq = _begin_session(stg_fd, stg_path, m_ov_validq, _VALID_EXPORT_LOG_CSV)
        _put_source_file(stg_path, rel_1m, b"damaged-overlap-q")
        _put_source_file(stg_path, rel_daily, data_daily)
        _write_valid_marker_json(stg_fd, code_sh0, 0, rel_1m, rel_daily)
        upd_ovq, rec_ovq, _, rep_ovq = qmt_fetch_run._recover_inflight(
            stg_fd,
            copy.deepcopy(m_ov_validq),
            ledger=ledger_ovq,
            budget=ByteBudget(limit=None, used=with_stock_bytes),
            norm_stg_abs=norm_stg,
            lock_fd=lock_fd,
            norm_src_abs=norm_src,
            src_fd=src_fd,
            last_committed_manifest=copy.deepcopy(m_ov_validq),
            resolved_quota=cur_quota,
        )
        assert rep_ovq is None
        assert rec_ovq["tier"] == 3
        assert upd_ovq["batches"] == [
            {
                "seed": seed,
                "quota": {"SH": 7, "SZ": 8, "BJ": 9},
                "added": [code_sh0],
                "reconciled": True,
            }
        ]

        # 1c. Same overlap WITHOUT committed_bytes -> rejected by begin_run AND run_fetch AND _validate_inflight_recovery_state
        m_ov_nocb = copy.deepcopy(m_overlap)
        del m_ov_nocb["committed_bytes"]
        atomic_write_json(stg_fd, MANIFEST_NAME, m_ov_nocb, full_sync=False)
        (stg_path / "export_log.csv").write_bytes(_VALID_EXPORT_LOG_CSV)
        _put_source_file(stg_path, rel_1m, b"damaged-overlap-1m")
        _put_source_file(stg_path, rel_daily, data_daily)
        _write_valid_marker_json(stg_fd, code_sh0, 0, rel_1m, rel_daily)
        nocb_ops: list[str] = []

        def forbid_op(*args, **kwargs):
            nocb_ops.append("called")
            raise AssertionError("must reject before reconcile or unlink")

        with pytest.raises(qmt_manifest.ManifestInvalidError):
            begin_run(stg_fd)
        with pytest.raises(qmt_manifest.ManifestInvalidError):
            qmt_fetch_run.validate_resume_manifest_read_only(m_ov_nocb)

        with monkeypatch.context() as mc:
            mc.setattr(os, "unlink", forbid_op)
            mc.setattr(qmt_manifest, "commit_stock", forbid_op)
            rep_nocb = qmt_fetch_run.run_fetch(
                src_fd,
                stg_fd,
                lock_fd=lock_fd,
                stg_abs_path=norm_stg,
                seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT,
                src_abs_path=norm_src,
            )
        assert rep_nocb.status == "startup_rejected"
        assert rep_nocb.failure_code == "manifest_invalid"
        assert nocb_ops == []
        assert (stg_path / qmt_fetch.INFLIGHT).is_file()
        assert (stg_path / rel_daily).is_file()

        # 2. Isolated unit test of redundant pool_order anchor gate (Criterion 2(i)):
        #    stock A tracked at universe_idx=0 with targets[0] missing and targets[1] intact,
        #    while .inflight.json claims universe_idx=1 -> startup_rejected BEFORE any unlink
        (stg_path / rel_1m).unlink()
        _put_source_file(stg_path, rel_daily, data_daily)
        m_anchor = copy.deepcopy(base_manifest)
        m_anchor["source_snapshot"]["universe"]["SH"] = [code_sh0, code_sh0]
        m_anchor["files"] = recs0
        m_anchor["pool_order"]["SH"] = [{"code": code_sh0, "universe_idx": 0}]
        m_anchor["cursor"]["SH"] = 1
        m_anchor["committed_bytes"] = with_stock_bytes
        atomic_write_json(stg_fd, MANIFEST_NAME, m_anchor, full_sync=False)
        ledger_anchor = begin_run(stg_fd)
        _write_valid_marker_json(stg_fd, code_sh0, 1, rel_1m, rel_daily)

        anchor_unlinks: list[str] = []

        def spy_anchor_unlink(path, *args, **kwargs):
            anchor_unlinks.append(path)
            return real_unlink(path, *args, **kwargs)

        with monkeypatch.context() as mc:
            mc.setattr(os, "unlink", spy_anchor_unlink)
            _, _, _, rep_anchor = qmt_fetch_run._recover_inflight(
                stg_fd,
                copy.deepcopy(m_anchor),
                ledger=ledger_anchor,
                budget=ByteBudget(limit=None, used=with_stock_bytes),
                norm_stg_abs=norm_stg,
                lock_fd=lock_fd,
                norm_src_abs=norm_src,
                src_fd=src_fd,
                last_committed_manifest=copy.deepcopy(m_anchor),
            )
        assert rep_anchor is not None
        assert rep_anchor.status == "startup_rejected"
        assert anchor_unlinks == []
        assert (stg_path / rel_daily).read_bytes() == data_daily
        assert (stg_path / qmt_fetch.INFLIGHT).is_file()

        # 2b. Tracked stock with targets mismatching manifest["files"] -> startup_rejected, 0 unlinks
        _put_source_file(stg_path, rel_1m, b"damaged-1m")
        m_mismatch_paths = copy.deepcopy(base_manifest)
        m_mismatch_paths["files"] = recs0
        m_mismatch_paths["pool_order"]["SH"] = [pool0]
        m_mismatch_paths["cursor"]["SH"] = 1
        m_mismatch_paths["committed_bytes"] = with_stock_bytes
        ledger_mmp = _begin_session(stg_fd, stg_path, m_mismatch_paths, _VALID_EXPORT_LOG_CSV)
        _write_valid_marker_json(
            stg_fd,
            code_sh0,
            0,
            "1分钟K线_前复权/600000.SH_改名_1分钟K线_前复权.csv",
            rel_daily,
        )
        with monkeypatch.context() as mc:
            mc.setattr(os, "unlink", spy_anchor_unlink)
            _, _, _, rep_mmp = qmt_fetch_run._recover_inflight(
                stg_fd,
                copy.deepcopy(m_mismatch_paths),
                ledger=ledger_mmp,
                budget=ByteBudget(limit=None, used=with_stock_bytes),
                norm_stg_abs=norm_stg,
                lock_fd=lock_fd,
                norm_src_abs=norm_src,
                src_fd=src_fd,
                last_committed_manifest=copy.deepcopy(m_mismatch_paths),
            )
        assert rep_mmp is not None
        assert rep_mmp.status == "startup_rejected"
        assert anchor_unlinks == []
        assert (stg_path / qmt_fetch.INFLIGHT).is_file()

        # 2c. Criterion 2(g): 4th path (parts[1]) symlink OR directory preserves first 3 paths & marker
        outside_p4 = stg_path.parent / "outside_p4.part"
        outside_p4.write_bytes(b"out")
        _put_source_file(stg_path, rel_1m, b"damaged-1m")
        _put_source_file(stg_path, rel_daily, data_daily)
        _put_source_file(stg_path, rel_1m + PART, b"keep-p0")
        _write_valid_marker_json(stg_fd, code_sh0, 0, rel_1m, rel_daily)

        # parts[1] as symlink -> staging_path_escape, first 3 paths & marker untouched
        (stg_path / (rel_daily + PART)).unlink(missing_ok=True)
        (stg_path / (rel_daily + PART)).symlink_to(outside_p4)
        _, _, _, rep_p4_sym = qmt_fetch_run._recover_inflight(
            stg_fd,
            copy.deepcopy(m_mismatch_paths),
            ledger=ledger_mmp,
            budget=ByteBudget(limit=None, used=with_stock_bytes),
            norm_stg_abs=norm_stg,
            lock_fd=lock_fd,
            norm_src_abs=norm_src,
            src_fd=src_fd,
            last_committed_manifest=copy.deepcopy(m_mismatch_paths),
        )
        assert rep_p4_sym is not None
        assert rep_p4_sym.status == "staging_path_escape"
        assert rep_p4_sym.current_escape["relative_path"] == rel_daily + PART
        assert (stg_path / rel_1m).is_file()
        assert (stg_path / rel_daily).is_file()
        assert (stg_path / (rel_1m + PART)).is_file()
        assert (stg_path / qmt_fetch.INFLIGHT).is_file()

        # parts[1] as directory -> startup_rejected, first 3 paths & marker untouched
        (stg_path / (rel_daily + PART)).unlink()
        (stg_path / (rel_daily + PART)).mkdir()
        ledger_mmp2 = _begin_session(stg_fd, stg_path, m_mismatch_paths, _VALID_EXPORT_LOG_CSV)
        _, _, _, rep_p4_dir = qmt_fetch_run._recover_inflight(
            stg_fd,
            copy.deepcopy(m_mismatch_paths),
            ledger=ledger_mmp2,
            budget=ByteBudget(limit=None, used=with_stock_bytes),
            norm_stg_abs=norm_stg,
            lock_fd=lock_fd,
            norm_src_abs=norm_src,
            src_fd=src_fd,
            last_committed_manifest=copy.deepcopy(m_mismatch_paths),
        )
        assert rep_p4_dir is not None
        assert rep_p4_dir.status == "startup_rejected"
        assert (stg_path / rel_1m).is_file()
        assert (stg_path / rel_daily).is_file()
        assert (stg_path / (rel_1m + PART)).is_file()
        assert (stg_path / qmt_fetch.INFLIGHT).is_file()
        (stg_path / (rel_daily + PART)).rmdir()
        (stg_path / (rel_1m + PART)).unlink()

        # 3. Exact 64 KiB (65536) accepted vs 64 KiB + 1 (65537) trailing space -> startup_rejected
        m_limit = copy.deepcopy(base_manifest)
        m_limit["committed_bytes"] = baseline_bytes
        marker_obj = build_inflight_marker(
            Slot(code=code_sh0, market="SH", universe_idx=0), rel_1m, rel_daily
        )
        base_raw = encode_json(marker_obj)
        pad_len = qmt_fetch.INFLIGHT_MAX_BYTES - len(base_raw)
        assert pad_len > 0
        exact_64k = base_raw + (b" " * pad_len)
        assert len(exact_64k) == 65536
        _write_marker_raw(stg_fd, exact_64k)
        mk_ok, dig_ok, rep_64k = qmt_fetch_run._read_and_validate_inflight_marker(
            stg_fd, m_limit
        )
        assert rep_64k is None
        assert mk_ok["code"] == code_sh0
        assert dig_ok == hashlib.sha256(exact_64k).hexdigest()

        over_64k = exact_64k + b" "
        assert len(over_64k) == 65537
        _write_marker_raw(stg_fd, over_64k)
        mk_bad, dig_bad, rep_64k_over = qmt_fetch_run._read_and_validate_inflight_marker(
            stg_fd, m_limit
        )
        assert mk_bad is None and dig_bad is None
        assert rep_64k_over is not None
        assert rep_64k_over.status == "startup_rejected"
        assert (stg_path / qmt_fetch.INFLIGHT).is_file()

        # 4. EIO reading .inflight.json -> os_error retaining marker
        _write_valid_marker_json(stg_fd, code_sh0, 0, rel_1m, rel_daily)
        real_read = os.read
        marker_ino = _path_dev_ino(stg_path / qmt_fetch.INFLIGHT)

        def fail_marker_read(fd: int, n: int) -> bytes:
            if _fd_dev_ino(fd) == marker_ino:
                raise OSError(errno.EIO, "injected marker read EIO")
            return real_read(fd, n)

        with monkeypatch.context() as mc:
            mc.setattr(os, "read", fail_marker_read)
            _, _, rep_read_eio = qmt_fetch_run._read_and_validate_inflight_marker(
                stg_fd, m_limit, last_committed_manifest=m_limit
            )
        assert rep_read_eio is not None
        assert rep_read_eio.status == "os_error"
        assert rep_read_eio.manifest == m_limit
        assert (stg_path / qmt_fetch.INFLIGHT).is_file()

        # 5. EIO inside Tier 1 and Tier 3 targets unlink -> os_error, 0 further deletes/commits/refunds
        ledger_t1_eio = _begin_session(stg_fd, stg_path, m_limit, _VALID_EXPORT_LOG_CSV)
        _put_source_file(stg_path, rel_1m, b"u1")
        _put_source_file(stg_path, rel_daily, b"u2")
        _write_valid_marker_json(stg_fd, code_sh0, 0, rel_1m, rel_daily)

        def fail_daily_unlink(path, *args, **kwargs):
            if isinstance(path, str) and "日K线_前复权" in path:
                raise OSError(errno.EIO, "injected target daily unlink EIO")
            return real_unlink(path, *args, **kwargs)

        commit_called_eio = 0

        def spy_no_commit(*args, **kwargs):
            nonlocal commit_called_eio
            commit_called_eio += 1
            return real_commit(*args, **kwargs)

        with monkeypatch.context() as mc:
            mc.setattr(os, "unlink", fail_daily_unlink)
            mc.setattr(qmt_manifest, "commit_stock", spy_no_commit)
            _, _, _, rep_t1_eio = qmt_fetch_run._recover_inflight(
                stg_fd,
                copy.deepcopy(m_limit),
                ledger=ledger_t1_eio,
                budget=ByteBudget(limit=None, used=m_limit["committed_bytes"]),
                norm_stg_abs=norm_stg,
                lock_fd=lock_fd,
                norm_src_abs=norm_src,
                src_fd=src_fd,
                last_committed_manifest=copy.deepcopy(m_limit),
            )
        assert rep_t1_eio is not None
        assert rep_t1_eio.status == "os_error"
        assert commit_called_eio == 0
        assert (stg_path / rel_daily).is_file()
        assert (stg_path / qmt_fetch.INFLIGHT).is_file()

        # 5b. EIO inside Tier 3 targets unlink -> os_error, 0 commits, 0 budget.refund, keeps marker
        m_t3_eio = copy.deepcopy(base_manifest)
        m_t3_eio["files"] = recs0
        m_t3_eio["pool_order"]["SH"] = [pool0]
        m_t3_eio["cursor"]["SH"] = 1
        m_t3_eio["committed_bytes"] = with_stock_bytes
        ledger_t3_eio = _begin_session(stg_fd, stg_path, m_t3_eio, _VALID_EXPORT_LOG_CSV)
        _put_source_file(stg_path, rel_1m, b"damaged-t3-eio")
        _put_source_file(stg_path, rel_daily, data_daily)
        _write_valid_marker_json(stg_fd, code_sh0, 0, rel_1m, rel_daily)
        budget_t3_eio = ByteBudget(limit=None, used=with_stock_bytes)
        commit_called_t3_eio = 0

        def spy_no_commit_t3(*args, **kwargs):
            nonlocal commit_called_t3_eio
            commit_called_t3_eio += 1
            return real_commit(*args, **kwargs)

        with monkeypatch.context() as mc:
            mc.setattr(os, "unlink", fail_daily_unlink)
            mc.setattr(qmt_manifest, "commit_stock", spy_no_commit_t3)
            _, _, _, rep_t3_eio = qmt_fetch_run._recover_inflight(
                stg_fd,
                copy.deepcopy(m_t3_eio),
                ledger=ledger_t3_eio,
                budget=budget_t3_eio,
                norm_stg_abs=norm_stg,
                lock_fd=lock_fd,
                norm_src_abs=norm_src,
                src_fd=src_fd,
                last_committed_manifest=copy.deepcopy(m_t3_eio),
            )
        assert rep_t3_eio is not None
        assert rep_t3_eio.status == "os_error"
        assert commit_called_t3_eio == 0
        assert budget_t3_eio.used == with_stock_bytes
        assert (stg_path / rel_daily).is_file()
        assert (stg_path / qmt_fetch.INFLIGHT).is_file()

        # 6. Tier 3 Commit 1 post-replace sync failure -> os_error, 0 budget.refund,
        #    0 marker delete, disk_changed=true (new_count == 3)
        m_t3_c1_fail = copy.deepcopy(base_manifest)
        m_t3_c1_fail["files"] = recs0
        m_t3_c1_fail["pool_order"]["SH"] = [pool0]
        m_t3_c1_fail["cursor"]["SH"] = 1
        m_t3_c1_fail["committed_bytes"] = with_stock_bytes
        m_t3_c1_fail["inflight_rollbacks"] = {"SH:0": 2}
        ledger_c1 = _begin_session(stg_fd, stg_path, m_t3_c1_fail, _VALID_EXPORT_LOG_CSV)
        _put_source_file(stg_path, rel_1m, b"damaged-for-c1")
        _put_source_file(stg_path, rel_daily, data_daily)
        _write_valid_marker_json(stg_fd, code_sh0, 0, rel_1m, rel_daily)

        def fail_c1_post_replace(stg_fd_, payload_, *, ledger, recovery=None):
            atomic_write_json(stg_fd_, MANIFEST_NAME, payload_, full_sync=False)
            raise OSError(errno.EIO, "post-replace Commit 1 sync EIO")

        budget_c1 = ByteBudget(limit=None, used=with_stock_bytes)
        with monkeypatch.context() as mc:
            mc.setattr(qmt_manifest, "commit_stock", fail_c1_post_replace)
            _, _, _, rep_c1_fail = qmt_fetch_run._recover_inflight(
                stg_fd,
                copy.deepcopy(m_t3_c1_fail),
                ledger=ledger_c1,
                budget=budget_c1,
                norm_stg_abs=norm_stg,
                lock_fd=lock_fd,
                norm_src_abs=norm_src,
                src_fd=src_fd,
                last_committed_manifest=copy.deepcopy(m_t3_c1_fail),
            )
        assert rep_c1_fail is not None
        assert rep_c1_fail.status == "os_error"
        assert rep_c1_fail.exit_code == 1
        assert rep_c1_fail.inflight_recovered is None
        assert budget_c1.used == with_stock_bytes
        assert (stg_path / qmt_fetch.INFLIGHT).is_file()
        assert "commit_durability=uncertain; disk_changed=true" in rep_c1_fail.notes
        assert rep_c1_fail.manifest is not None
        assert rep_c1_fail.manifest["inflight_recovery_state"]["phase"] == "refunded"

        # 6b. Tier 1 commit_stock failure (new_count == 3) -> inflight_recovered must be None
        (stg_path / qmt_fetch.INFLIGHT).unlink(missing_ok=True)
        m_t1_cfail = copy.deepcopy(base_manifest)
        m_t1_cfail["committed_bytes"] = baseline_bytes
        m_t1_cfail["inflight_rollbacks"] = {"SH:0": 2}
        ledger_t1_cfail = _begin_session(stg_fd, stg_path, m_t1_cfail, _VALID_EXPORT_LOG_CSV)
        _put_source_file(stg_path, rel_1m, b"u1-cfail")
        _put_source_file(stg_path, rel_daily, b"u2-cfail")
        _write_valid_marker_json(stg_fd, code_sh0, 0, rel_1m, rel_daily)

        def fail_pre_replace_commit(stg_fd_, payload_, *, ledger, recovery=None):
            raise OSError(errno.EIO, "injected pre-replace commit EIO")

        with monkeypatch.context() as mc:
            mc.setattr(qmt_manifest, "commit_stock", fail_pre_replace_commit)
            _, rec_t1_ret, _, rep_t1_cfail = qmt_fetch_run._recover_inflight(
                stg_fd,
                copy.deepcopy(m_t1_cfail),
                ledger=ledger_t1_cfail,
                budget=ByteBudget(limit=None, used=baseline_bytes),
                norm_stg_abs=norm_stg,
                lock_fd=lock_fd,
                norm_src_abs=norm_src,
                src_fd=src_fd,
                last_committed_manifest=copy.deepcopy(m_t1_cfail),
            )
        assert rep_t1_cfail is not None
        assert rep_t1_cfail.status == "os_error"
        assert rep_t1_cfail.inflight_recovered is None
        assert rec_t1_ret is None

        # 6c. Tier 3 Commit 1 succeeds, Commit 2 fails -> inflight_recovered must be None
        ledger_c2f = _begin_session(stg_fd, stg_path, m_t3_c1_fail, _VALID_EXPORT_LOG_CSV)
        _put_source_file(stg_path, rel_1m, b"damaged-for-c2f")
        _put_source_file(stg_path, rel_daily, data_daily)
        _write_valid_marker_json(stg_fd, code_sh0, 0, rel_1m, rel_daily)
        budget_c2f = ByteBudget(limit=None, used=with_stock_bytes)
        c_calls = 0

        def fail_second_commit_only(stg_fd_, payload_, *, ledger, recovery=None):
            nonlocal c_calls
            c_calls += 1
            if c_calls == 2:
                raise OSError(errno.EIO, "injected Commit 2 EIO")
            return real_commit(stg_fd_, payload_, ledger=ledger, recovery=recovery)

        with monkeypatch.context() as mc:
            mc.setattr(qmt_manifest, "commit_stock", fail_second_commit_only)
            _, rec_c2_ret, _, rep_c2f = qmt_fetch_run._recover_inflight(
                stg_fd,
                copy.deepcopy(m_t3_c1_fail),
                ledger=ledger_c2f,
                budget=budget_c2f,
                norm_stg_abs=norm_stg,
                lock_fd=lock_fd,
                norm_src_abs=norm_src,
                src_fd=src_fd,
                last_committed_manifest=copy.deepcopy(m_t3_c1_fail),
            )
        assert rep_c2f is not None
        assert rep_c2f.status == "os_error"
        assert rep_c2f.inflight_recovered is None
        assert rec_c2_ret is None
        assert budget_c2f.used == baseline_bytes
        assert rep_c2f.manifest["inflight_recovery_state"]["phase"] == "refunded"

        # 7. SH:0 / SZ:0 telemetry isolation & R1 committed_bytes exact refund
        m_iso = copy.deepcopy(base_manifest)
        m_iso["source_snapshot"]["universe"] = {"SH": [code_sh0], "SZ": ["000001.SZ"], "BJ": []}
        recs_sz, pool_sz = _make_tracked_manifest_entry(
            "000001.SZ",
            "SZ",
            0,
            "1分钟K线_前复权/000001.SZ_平安_1分钟K线_前复权.csv",
            b"sz1m",
            "日K线_前复权/000001.SZ_平安_日K线_前复权.csv",
            b"szd",
        )
        m_iso["files"] = recs0 + recs_sz
        m_iso["pool_order"] = {"SH": [pool0], "SZ": [pool_sz], "BJ": []}
        m_iso["cursor"] = {"SH": 1, "SZ": 1, "BJ": 0}
        m_iso["inflight_rollbacks"] = {"SZ:0": 2}
        m_iso["committed_bytes"] = with_stock_bytes + len(b"sz1m") + len(b"szd")
        ledger_iso = _begin_session(stg_fd, stg_path, m_iso, _VALID_EXPORT_LOG_CSV)
        _put_source_file(stg_path, rel_1m, b"damaged")
        _put_source_file(stg_path, rel_daily, data_daily)
        _write_valid_marker_json(stg_fd, code_sh0, 0, rel_1m, rel_daily)

        budget_iso = ByteBudget(limit=None, used=m_iso["committed_bytes"])
        upd_iso, rec_iso, _, rep_iso = qmt_fetch_run._recover_inflight(
            stg_fd,
            copy.deepcopy(m_iso),
            ledger=ledger_iso,
            budget=budget_iso,
            norm_stg_abs=norm_stg,
            lock_fd=lock_fd,
            norm_src_abs=norm_src,
            src_fd=src_fd,
            last_committed_manifest=copy.deepcopy(m_iso),
        )
        assert rep_iso is None
        assert rec_iso["tier"] == 3
        assert upd_iso["inflight_rollbacks"] == {"SZ:0": 2, "SH:0": 1}
        assert upd_iso["committed_bytes"] == baseline_bytes + len(b"sz1m") + len(b"szd")
        assert budget_iso.used == baseline_bytes + len(b"sz1m") + len(b"szd")

        # 8. Coordinator Ruling 3: phase == "refunded" + missing marker AND
        #    phase == "refunded" + mismatched marker_digest both fail-closed startup_rejected
        (stg_path / qmt_fetch.INFLIGHT).unlink(missing_ok=True)
        m_ref_miss = copy.deepcopy(base_manifest)
        m_ref_miss["committed_bytes"] = baseline_bytes
        m_ref_miss["inflight_rollbacks"] = {"SH:0": 3}
        m_ref_miss["inflight_recovery_state"] = {
            "marker_digest": "b" * 64,
            "phase": "refunded",
            "tier": 3,
            "pre_refund_cursor": 0,
            "code": code_sh0,
            "market": "SH",
            "universe_idx": 0,
        }
        ledger_rm_miss = _begin_session(stg_fd, stg_path, m_ref_miss, _VALID_EXPORT_LOG_CSV)
        _, _, _, rep_ref_miss = qmt_fetch_run._recover_inflight(
            stg_fd,
            copy.deepcopy(m_ref_miss),
            ledger=ledger_rm_miss,
            budget=ByteBudget(limit=None, used=baseline_bytes),
            norm_stg_abs=norm_stg,
            lock_fd=lock_fd,
            norm_src_abs=norm_src,
            src_fd=src_fd,
            last_committed_manifest=copy.deepcopy(m_ref_miss),
        )
        assert rep_ref_miss is not None
        assert rep_ref_miss.status == "startup_rejected"
        assert rep_ref_miss.exit_code == 1

        # phase == "refunded" + mismatched marker_digest
        _write_valid_marker_json(stg_fd, code_sh0, 0, rel_1m, rel_daily)
        _, _, _, rep_ref_bad_dig = qmt_fetch_run._recover_inflight(
            stg_fd,
            copy.deepcopy(m_ref_miss),
            ledger=ledger_rm_miss,
            budget=ByteBudget(limit=None, used=baseline_bytes),
            norm_stg_abs=norm_stg,
            lock_fd=lock_fd,
            norm_src_abs=norm_src,
            src_fd=src_fd,
            last_committed_manifest=copy.deepcopy(m_ref_miss),
        )
        assert rep_ref_bad_dig is not None
        assert rep_ref_bad_dig.status == "startup_rejected"
        assert rep_ref_bad_dig.exit_code == 1
        assert (stg_path / qmt_fetch.INFLIGHT).is_file()

        # phase == "completed" + mismatched marker_digest -> startup_rejected
        m_comp_bad_dig = copy.deepcopy(m_ref_miss)
        m_comp_bad_dig["inflight_recovery_state"]["phase"] = "completed"
        m_comp_bad_dig["cursor"]["SH"] = 1
        m_comp_bad_dig["failures"] = [
            {
                "stock_code": code_sh0,
                "market": "SH",
                "universe_idx": 0,
                "reason": "fetch_interrupted_rollback",
                "attempts": 1,
            }
        ]
        ledger_cb_dig = _begin_session(stg_fd, stg_path, m_comp_bad_dig, _VALID_EXPORT_LOG_CSV)
        _, _, _, rep_comp_bad_dig = qmt_fetch_run._recover_inflight(
            stg_fd,
            copy.deepcopy(m_comp_bad_dig),
            ledger=ledger_cb_dig,
            budget=ByteBudget(limit=None, used=baseline_bytes),
            norm_stg_abs=norm_stg,
            lock_fd=lock_fd,
            norm_src_abs=norm_src,
            src_fd=src_fd,
            last_committed_manifest=copy.deepcopy(m_comp_bad_dig),
        )
        assert rep_comp_bad_dig is not None
        assert rep_comp_bad_dig.status == "startup_rejected"
        assert rep_comp_bad_dig.exit_code == 1
        assert (stg_path / qmt_fetch.INFLIGHT).is_file()

        # Legal non-canonical tracked stock finishing Commit 1 (refunded) -> replay accepts without layout gate
        (stg_path / qmt_fetch.INFLIGHT).unlink(missing_ok=True)
        non_canon_1m = "1分钟K线_前复权/custom_sub/600000.SH_浦发_1分钟K线_前复权.csv"
        non_canon_d = "日K线_前复权/custom_sub/600000.SH_浦发_日K线_前复权.csv"
        _, dig_nc = _write_valid_marker_json(stg_fd, code_sh0, 0, non_canon_1m, non_canon_d)
        m_nc = copy.deepcopy(base_manifest)
        m_nc["committed_bytes"] = baseline_bytes
        m_nc["inflight_rollbacks"] = {"SH:0": 3}
        m_nc["inflight_recovery_state"] = {
            "marker_digest": dig_nc,
            "phase": "refunded",
            "tier": 3,
            "pre_refund_cursor": 0,
            "code": code_sh0,
            "market": "SH",
            "universe_idx": 0,
        }
        ledger_nc = _begin_session(stg_fd, stg_path, m_nc, _VALID_EXPORT_LOG_CSV)
        upd_nc, rec_nc, excl_nc, rep_nc = qmt_fetch_run._recover_inflight(
            stg_fd,
            copy.deepcopy(m_nc),
            ledger=ledger_nc,
            budget=ByteBudget(limit=None, used=baseline_bytes),
            norm_stg_abs=norm_stg,
            lock_fd=lock_fd,
            norm_src_abs=norm_src,
            src_fd=src_fd,
            last_committed_manifest=copy.deepcopy(m_nc),
        )
        assert rep_nc is None
        assert rec_nc["action"] == "replayed_refunded_to_failure"
        assert upd_nc["inflight_recovery_state"] is None
        assert excl_nc == {("SH", 0)}
        assert not (stg_path / qmt_fetch.INFLIGHT).exists()
    finally:
        os.close(lock_fd)


# ── Task 5: Source Index, Reconciliation, Scheduler, D6 Gate & run_fetch Assembly ──


def _make_export_log_for_codes(codes) -> bytes:
    lines = ["stock,period,status,rows,first_time,last_time"]
    for code in codes:
        lines.append(f"{code},1m,ok,100,20230103093100,20240628150000")
        lines.append(f"{code},1d,ok,100,20200102,20240628")
    return ("\n".join(lines) + "\n").encode("utf-8")


def _write_resume_state(
    stg_fd: int,
    stg_path,
    *,
    manifest: dict,
    export_log_bytes: bytes,
) -> None:
    mf_path = stg_path / MANIFEST_NAME
    if mf_path.is_symlink() or mf_path.exists():
        mf_path.unlink()
    atomic_write_json(stg_fd, MANIFEST_NAME, manifest, full_sync=False)
    (stg_path / "export_log.csv").write_bytes(export_log_bytes)


def test_source_index_resolution_ambiguity_missing_file_and_eio_preserves_fd(
    roots, monkeypatch
):
    import qmt_fetch_run
    import qmt_manifest

    assert set(qmt_fetch_run.__all__) == {
        "run_fetch",
        "validate_resume_manifest_read_only",
        "RunReport",
        "DEFAULT_MAX_BYTES",
        "STAGING_OWNER_MARKER",
        "STAGING_LOCK_NAME",
    }
    assert "_run_fetch_for_test" not in qmt_fetch_run.__all__
    assert "_record_admitted_source_escape" not in qmt_fetch_run.__all__

    src_fd, stg_fd, src_path, stg_path = roots
    norm_stg = qmt_fsroot.normalize_abs_path(str(stg_path))
    norm_src = qmt_fsroot.normalize_abs_path(str(src_path))
    seed = "s4b-task5-source"

    # Pure parameter error raises before touching disk
    with pytest.raises(ValueError):
        qmt_fetch_run.run_fetch(
            src_fd,
            stg_fd,
            lock_fd=0,
            stg_abs_path=norm_stg,
            seed="",
            source_mount=_DEFAULT_SOURCE_MOUNT,
        )
    assert list(stg_path.iterdir()) == []

    lock_fd = _setup_claimed_staging(stg_fd, stg_path, seed=seed)
    try:
        code0, code1 = "600000.SH", "600001.SH"
        log_bytes = _make_export_log_for_codes([code0, code1])
        log_sha = hashlib.sha256(log_bytes).hexdigest()
        _put_source_file(src_path, "export_log.csv", log_bytes)

        old_1m = "1分钟K线_前复权/600000.SH_旧名_1分钟K线_前复权.csv"
        old_d = "日K线_前复权/600000.SH_旧名_日K线_前复权.csv"
        new_1m = "1分钟K线_前复权/600000.SH_新名_1分钟K线_前复权.csv"
        new_d = "日K线_前复权/600000.SH_新名_日K线_前复权.csv"
        d0_1m = b"old-1m-data"
        d0_d = b"old-daily-data"

        c1_1m = "1分钟K线_前复权/600001.SH_乙_1分钟K线_前复权.csv"
        c1_d = "日K线_前复权/600001.SH_乙_日K线_前复权.csv"
        d1_1m = b"c1-1m-data"
        d1_d = b"c1-daily-data"

        recs0, pool0 = _make_tracked_manifest_entry(
            code0, "SH", 0, old_1m, d0_1m, old_d, d0_d
        )
        base_manifest = {
            "manifest_version": MANIFEST_VERSION,
            "seed": seed,
            "source_snapshot": {
                "export_log_sha256": log_sha,
                "universe": {"SH": [code0, code1], "SZ": [], "BJ": []},
            },
            "source_mount": dict(_DEFAULT_SOURCE_MOUNT),
            "pool_order": {"SH": [pool0], "SZ": [], "BJ": []},
            "cursor": {"SH": 0, "SZ": 0, "BJ": 0},
            "files": recs0,
            "staged_export_log": {
                "relative_path": "export_log.csv",
                "bytes": len(log_bytes),
                "sha256": log_sha,
            },
            "source_verification": "partial",
            "source_verification_evidence": {"level": "partial", "passes": []},
            "committed_bytes": len(log_bytes) + len(d0_1m) + len(d0_d),
            "failures": [],
            "batches": [],
            "inflight_rollbacks": {},
        }

        # 1a. Renamed source: tracked intact stock reuses manifest relative_path -> TARGET_SKIP
        _put_source_file(stg_path, old_1m, d0_1m)
        _put_source_file(stg_path, old_d, d0_d)
        _put_source_file(src_path, new_1m, b"renamed-src-1m")
        _put_source_file(src_path, new_d, b"renamed-src-d")
        _put_source_file(src_path, c1_1m, d1_1m)
        _put_source_file(src_path, c1_d, d1_d)
        _write_resume_state(stg_fd, stg_path, manifest=base_manifest, export_log_bytes=log_bytes)

        rep_skip = qmt_fetch_run.run_fetch(
            src_fd,
            stg_fd,
            lock_fd=lock_fd,
            stg_abs_path=norm_stg,
            seed=seed,
            source_mount=_DEFAULT_SOURCE_MOUNT,
            quota={"SH": 10, "SZ": 0, "BJ": 0},
            skip_existing_verify=True,
            src_abs_path=norm_src,
        )
        assert rep_skip.exit_code == 0
        assert rep_skip.status == "completed"
        assert rep_skip.batch_skipped == (code0,)
        assert rep_skip.batch_added == (code1,)
        assert [r["relative_path"] for r in rep_skip.manifest["files"] if r["stock_code"] == code0] == [
            old_1m,
            old_d,
        ]

        # 1b. Renamed source + damaged local file on tracked stock -> tracked_target_repair_failed
        (stg_path / old_1m).write_bytes(b"corrupted-local")
        _write_resume_state(stg_fd, stg_path, manifest=base_manifest, export_log_bytes=log_bytes)
        rep_repair_fail = qmt_fetch_run.run_fetch(
            src_fd,
            stg_fd,
            lock_fd=lock_fd,
            stg_abs_path=norm_stg,
            seed=seed,
            source_mount=_DEFAULT_SOURCE_MOUNT,
            quota={"SH": 10, "SZ": 0, "BJ": 0},
            skip_existing_verify=True,
            src_abs_path=norm_src,
        )
        assert rep_repair_fail.exit_code == 1
        assert rep_repair_fail.status == "tracked_target_repair_failed"
        assert rep_repair_fail.manifest["failures"] == []

        # 2. >1 files for same stock & period -> source_ambiguous, 0 manifest edits
        m_untracked = copy.deepcopy(base_manifest)
        m_untracked["files"] = []
        m_untracked["pool_order"] = {"SH": [], "SZ": [], "BJ": []}
        m_untracked["cursor"]["SH"] = 0
        m_untracked["committed_bytes"] = len(log_bytes)
        (stg_path / old_1m).unlink()
        (stg_path / old_d).unlink()
        _put_source_file(src_path, old_1m, d0_1m)
        _put_source_file(src_path, old_d, d0_d)
        _write_resume_state(stg_fd, stg_path, manifest=m_untracked, export_log_bytes=log_bytes)
        disk_before, dig_before = qmt_fetch_run._read_manifest_with_digest(stg_fd)

        rep_ambig = qmt_fetch_run.run_fetch(
            src_fd,
            stg_fd,
            lock_fd=lock_fd,
            stg_abs_path=norm_stg,
            seed=seed,
            source_mount=_DEFAULT_SOURCE_MOUNT,
            quota={"SH": 10, "SZ": 0, "BJ": 0},
            src_abs_path=norm_src,
        )
        assert rep_ambig.exit_code == 1
        assert rep_ambig.status == "source_ambiguous"
        disk_after, dig_after = qmt_fetch_run._read_manifest_with_digest(stg_fd)
        assert dig_after == dig_before
        assert disk_after == disk_before

        # 3. ==0 files on unpooled stock -> failures(reason="fetch_missing_file"), advances cursor, continues
        (src_path / old_1m).unlink()
        (src_path / new_1m).unlink()
        (src_path / old_d).unlink()
        (stg_path / c1_1m).unlink()
        (stg_path / c1_d).unlink()
        _write_resume_state(stg_fd, stg_path, manifest=m_untracked, export_log_bytes=log_bytes)
        rep_miss = qmt_fetch_run.run_fetch(
            src_fd,
            stg_fd,
            lock_fd=lock_fd,
            stg_abs_path=norm_stg,
            seed=seed,
            source_mount=_DEFAULT_SOURCE_MOUNT,
            quota={"SH": 10, "SZ": 0, "BJ": 0},
            src_abs_path=norm_src,
        )
        assert rep_miss.exit_code == 0
        assert rep_miss.status == "completed"
        assert rep_miss.batch_added == (code1,)
        assert rep_miss.batch_failed == (
            {
                "stock_code": code0,
                "market": "SH",
                "universe_idx": 0,
                "reason": "fetch_missing_file",
                "attempts": 1,
            },
        )
        assert rep_miss.manifest["cursor"]["SH"] == 2
        assert rep_miss.manifest["failures"] == list(rep_miss.batch_failed)

        # 4. Source index open_under / os.scandir EIO -> os_error & src_fd stays valid (Review Focus #3)
        _write_resume_state(stg_fd, stg_path, manifest=m_untracked, export_log_bytes=log_bytes)
        real_scandir = os.scandir

        def fail_scandir_eio(arg):
            if isinstance(arg, int) and arg != stg_fd:
                raise OSError(errno.EIO, "injected source scandir EIO")
            return real_scandir(arg)

        with monkeypatch.context() as mc:
            mc.setattr(os, "scandir", fail_scandir_eio)
            rep_scandir_eio = qmt_fetch_run.run_fetch(
                src_fd,
                stg_fd,
                lock_fd=lock_fd,
                stg_abs_path=norm_stg,
                seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT,
                quota={"SH": 10, "SZ": 0, "BJ": 0},
                src_abs_path=norm_src,
            )
        assert rep_scandir_eio.status == "os_error"
        assert rep_scandir_eio.exit_code == 1
        assert rep_scandir_eio.manifest == m_untracked
        st_src_after = os.fstat(src_fd)
        assert stat.S_ISDIR(st_src_after.st_mode)

        import qmt_source_boundary
        real_open_confined = qmt_source_boundary.open_source_confined

        def fail_open_confined_eio(root_fd_, rel_, **kw):
            if root_fd_ == src_fd and rel_ == "1分钟K线_前复权":
                raise OSError(errno.EIO, "injected source open_source_confined EIO")
            return real_open_confined(root_fd_, rel_, **kw)

        with monkeypatch.context() as mc:
            mc.setattr(qmt_source_boundary, "open_source_confined", fail_open_confined_eio)
            rep_open_eio = qmt_fetch_run.run_fetch(
                src_fd,
                stg_fd,
                lock_fd=lock_fd,
                stg_abs_path=norm_stg,
                seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT,
                quota={"SH": 10, "SZ": 0, "BJ": 0},
                src_abs_path=norm_src,
            )
        assert rep_open_eio.status == "os_error"
        assert rep_open_eio.exit_code == 1
        assert stat.S_ISDIR(os.fstat(src_fd).st_mode)

        # 5. Source index PathEscapeError after P2-F3 recheck pass on v2 manifest (Review Focus #1)
        m_leg_recheck = copy.deepcopy(m_untracked)
        m_leg_recheck["stopped_reason"] = "staging_path_escape"
        m_leg_recheck["fetch_fatal_error"] = {
            "kind": "staging_path_escape",
            "relative_path": "1分钟K线_前复权/fixed.csv",
            "component": "fixed.csv",
            "errno": "ELOOP",
        }
        _write_resume_state(stg_fd, stg_path, manifest=m_leg_recheck, export_log_bytes=log_bytes)

        outside_dir = src_path.parent / "outside_src_period"
        outside_dir.mkdir()
        import shutil
        shutil.rmtree(src_path / "1分钟K线_前复权")
        (src_path / "1分钟K线_前复权").symlink_to(outside_dir)

        rep_src_esc = qmt_fetch_run.run_fetch(
            src_fd,
            stg_fd,
            lock_fd=lock_fd,
            stg_abs_path=norm_stg,
            seed=seed,
            source_mount=_DEFAULT_SOURCE_MOUNT,
            quota={"SH": 10, "SZ": 0, "BJ": 0},
            src_abs_path=norm_src,
        )
        assert rep_src_esc.exit_code == 1
        assert rep_src_esc.status == "source_path_escape"
        assert rep_src_esc.current_escape is not None
        assert rep_src_esc.current_escape["kind"] == "source_path_escape"
        assert rep_src_esc.current_escape["relative_path"] == "1分钟K线_前复权"
        assert rep_src_esc.current_escape["component"] == "1分钟K线_前复权"
        assert rep_src_esc.current_escape["errno"] in ("ELOOP", "ENOTDIR")
        assert rep_src_esc.manifest["committed_bytes"] == len(log_bytes)
        # resolve_final_lifecycle retains stricter disk staging_path_escape while current_escape reports source_path_escape
        assert rep_src_esc.manifest["fetch_fatal_error"] == m_leg_recheck["fetch_fatal_error"]
    finally:
        os.close(lock_fd)


def test_reconciliation_quota_fallback_atomic_batches_and_reduced_quota_deferral(
    roots, monkeypatch
):
    import qmt_fetch_run
    import qmt_pool

    src_fd, stg_fd, src_path, stg_path = roots
    norm_stg = qmt_fsroot.normalize_abs_path(str(stg_path))
    norm_src = qmt_fsroot.normalize_abs_path(str(src_path))
    seed = "s4b-task5-reconcile"

    lock_fd = _setup_claimed_staging(stg_fd, stg_path, seed=seed)
    try:
        # 1. Newly pooled stock persists in `batches` via prepare_commit even when next stock fails
        sh_codes = [f"60000{i}.SH" for i in range(8)]
        log_bytes = _make_export_log_for_codes(sh_codes[:2])
        _put_source_file(src_path, "export_log.csv", log_bytes)
        for idx, code in enumerate(sh_codes[:2]):
            _put_source_file(
                src_path,
                f"1分钟K线_前复权/{code}_N{idx}_1分钟K线_前复权.csv",
                f"1m-{idx}".encode(),
            )
            _put_source_file(
                src_path,
                f"日K线_前复权/{code}_N{idx}_日K线_前复权.csv",
                f"daily-{idx}".encode(),
            )

        frozen = qmt_pool.freeze_universe(sh_codes[:2], seed=seed)["SH"]
        first_code, second_code = frozen[0], frozen[1]

        real_copy_stock = qmt_fetch.copy_stock

        def abort_on_second(src_fd_, stg_fd_, slot_, *args, **kwargs):
            if slot_.code == second_code:
                raise qmt_fetch.SourceChangedMidRun("source mutated before second stock")
            return real_copy_stock(src_fd_, stg_fd_, slot_, *args, **kwargs)

        with monkeypatch.context() as mc:
            mc.setattr(qmt_fetch, "copy_stock", abort_on_second)
            rep_mid = qmt_fetch_run.run_fetch(
                src_fd,
                stg_fd,
                lock_fd=lock_fd,
                stg_abs_path=norm_stg,
                seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT,
                quota={"SH": 10, "SZ": 0, "BJ": 0},
                src_abs_path=norm_src,
            )
        assert rep_mid.status == "source_changed_mid_run"
        assert rep_mid.exit_code == 1
        assert rep_mid.batch_added == (first_code,)
        assert rep_mid.manifest["batches"] == [
            {"seed": seed, "quota": {"SH": 10, "SZ": 0, "BJ": 0}, "added": [first_code]}
        ]
        disk_mid, _ = qmt_fetch_run._read_manifest_with_digest(stg_fd)
        assert disk_mid["batches"] == rep_mid.manifest["batches"]

        # 2. Startup reconciliation clears legacy pooled + failures into batches with quota: None fallback
        log_8 = _make_export_log_for_codes(sh_codes)
        sha_8 = hashlib.sha256(log_8).hexdigest()
        _put_source_file(src_path, "export_log.csv", log_8)
        file_payloads: dict[str, tuple[str, bytes, str, bytes]] = {}
        for i, code in enumerate(sh_codes):
            r1m = f"1分钟K线_前复权/{code}_S{i}_1分钟K线_前复权.csv"
            rd = f"日K线_前复权/{code}_S{i}_日K线_前复权.csv"
            b1m = f"data-1m-{i:02d}".encode()
            bd = f"data-d-{i:02d}".encode()
            file_payloads[code] = (r1m, b1m, rd, bd)
            _put_source_file(src_path, r1m, b1m)
            _put_source_file(src_path, rd, bd)

        recs0, pool0 = _make_tracked_manifest_entry(
            sh_codes[0], "SH", 0, *file_payloads[sh_codes[0]]
        )
        m_reconcile = {
            "manifest_version": MANIFEST_VERSION,
            "seed": seed,
            "source_snapshot": {
                "export_log_sha256": sha_8,
                "universe": {"SH": sh_codes, "SZ": [], "BJ": []},
            },
            "source_mount": dict(_DEFAULT_SOURCE_MOUNT),
            "pool_order": {"SH": [pool0], "SZ": [], "BJ": []},
            "cursor": {"SH": 1, "SZ": 0, "BJ": 0},
            "files": recs0,
            "staged_export_log": {
                "relative_path": "export_log.csv",
                "bytes": len(log_8),
                "sha256": sha_8,
            },
            "source_verification": "full",
            "source_verification_evidence": {},
            "operator_attestation": {
                "no_export_window": True,
                "recorded_at": "2026-12-01T12:00:00Z",
            },
            "committed_bytes": len(log_8) + sum(r["bytes"] for r in recs0),
            "quota": None,
            "failures": [
                {
                    "stock_code": sh_codes[0],
                    "market": "SH",
                    "universe_idx": 0,
                    "reason": "fetch_missing_file",
                    "attempts": 2,
                }
            ],
            "batches": [],
            "inflight_rollbacks": {},
        }
        import qmt_manifest
        agg_sha_rec = qmt_manifest.aggregate_sha256(
            qmt_manifest.manifest_members(m_reconcile)
        )
        m_reconcile["source_verification_evidence"] = {
            "level": "full",
            "passes": [
                {
                    "pass": 1,
                    "files_verified": len(recs0) + 1,
                    "aggregate_sha256": agg_sha_rec,
                    "completed_at": "2026-12-01T12:00:05Z",
                },
                {
                    "pass": 2,
                    "files_verified": len(recs0) + 1,
                    "aggregate_sha256": agg_sha_rec,
                    "completed_at": "2026-12-01T12:00:10Z",
                },
            ],
            "passes_agree": True,
            "mount_check": {"verified_against_mount": True},
        }
        # Populate intact staged files for 0 and verify zero-worklist partial projection & reconciliation
        _put_source_file(stg_path, file_payloads[sh_codes[0]][0], file_payloads[sh_codes[0]][1])
        _put_source_file(stg_path, file_payloads[sh_codes[0]][2], file_payloads[sh_codes[0]][3])
        _write_resume_state(stg_fd, stg_path, manifest=m_reconcile, export_log_bytes=log_8)

        # Zero-worklist run on full manifest with quota={"SH": 1} -> reconciles 0 into batches
        # with quota_source="current_run" and forces partial projection
        rep_reconcile = qmt_fetch_run.run_fetch(
            src_fd,
            stg_fd,
            lock_fd=lock_fd,
            stg_abs_path=norm_stg,
            seed=seed,
            source_mount=_DEFAULT_SOURCE_MOUNT,
            quota={"SH": 1, "SZ": 0, "BJ": 0},
            src_abs_path=norm_src,
        )
        assert rep_reconcile.exit_code == 0
        assert rep_reconcile.status == "completed"
        assert rep_reconcile.manifest["failures"] == []
        assert rep_reconcile.manifest["batches"] == [
            {
                "seed": seed,
                "quota": {"SH": 1, "SZ": 0, "BJ": 0},
                "quota_source": "current_run",
                "added": [sh_codes[0]],
                "reconciled": True,
            }
        ]
        assert rep_reconcile.manifest["source_verification"] == "partial"
        assert rep_reconcile.manifest["source_verification_evidence"] == {
            "level": "partial",
            "passes": [],
        }

        # 3. Repair + "skipped" preserves committed_bytes AND repair doesn't duplicate batch_added/batches
        m_repair_skip = copy.deepcopy(rep_reconcile.manifest)
        recs1, pool1 = _make_tracked_manifest_entry(
            sh_codes[1], "SH", 1, *file_payloads[sh_codes[1]]
        )
        m_repair_skip["files"] = recs0 + recs1
        m_repair_skip["pool_order"]["SH"] = [pool0, pool1]
        m_repair_skip["cursor"]["SH"] = 0
        m_repair_skip["committed_bytes"] = (
            len(log_8)
            + sum(len(file_payloads[c][1]) + len(file_payloads[c][3]) for c in sh_codes[:2])
        )
        m_repair_skip["batches"].append(
            {"seed": seed, "quota": {"SH": 2, "SZ": 0, "BJ": 0}, "added": [sh_codes[1]]}
        )
        _put_source_file(stg_path, file_payloads[sh_codes[0]][0], b"corrupted")
        _put_source_file(stg_path, file_payloads[sh_codes[1]][0], file_payloads[sh_codes[1]][1])
        _put_source_file(stg_path, file_payloads[sh_codes[1]][2], file_payloads[sh_codes[1]][3])
        _write_resume_state(stg_fd, stg_path, manifest=m_repair_skip, export_log_bytes=log_8)

        rep_rs = qmt_fetch_run.run_fetch(
            src_fd,
            stg_fd,
            lock_fd=lock_fd,
            stg_abs_path=norm_stg,
            seed=seed,
            source_mount=_DEFAULT_SOURCE_MOUNT,
            quota={"SH": 2, "SZ": 0, "BJ": 0},
            src_abs_path=norm_src,
        )
        assert rep_rs.exit_code == 0
        assert rep_rs.status == "completed"
        assert rep_rs.batch_added == ()
        assert rep_rs.batch_skipped == (sh_codes[1],)
        assert rep_rs.manifest["batches"] == m_repair_skip["batches"]
        sum_bytes = (
            len(log_8)
            + sum(len(file_payloads[c][1]) + len(file_payloads[c][3]) for c in sh_codes[:2])
        )
        # Repaired stock 0 wrote 1m bytes again on top of initial sum_bytes
        assert rep_rs.manifest["committed_bytes"] == sum_bytes + len(file_payloads[sh_codes[0]][1])

        # 4. Reduced quota["SH"]=2 after Tier 3 cursor=2 defers retry slot 7 without skipping 2..6;
        #    next run quota["SH"]=8 completes 2..7
        all_recs = []
        all_pool = []
        for i in range(7):
            ri, pi = _make_tracked_manifest_entry(
                sh_codes[i], "SH", i, *file_payloads[sh_codes[i]]
            )
            all_recs.extend(ri)
            all_pool.append(pi)
            _put_source_file(stg_path, file_payloads[sh_codes[i]][0], file_payloads[sh_codes[i]][1])
            _put_source_file(stg_path, file_payloads[sh_codes[i]][2], file_payloads[sh_codes[i]][3])
        # Damage stock 2 target so .inflight.json triggers Tier 3 and rolls cursor["SH"] -> 2
        _put_source_file(stg_path, file_payloads[sh_codes[2]][0], b"corrupted-2")
        _write_valid_marker_json(
            stg_fd,
            sh_codes[2],
            2,
            file_payloads[sh_codes[2]][0],
            file_payloads[sh_codes[2]][2],
        )

        total_0_6 = len(log_8) + sum(r["bytes"] for r in all_recs)
        m_defer = {
            "manifest_version": MANIFEST_VERSION,
            "seed": seed,
            "source_snapshot": {
                "export_log_sha256": sha_8,
                "universe": {"SH": sh_codes, "SZ": [], "BJ": []},
            },
            "source_mount": dict(_DEFAULT_SOURCE_MOUNT),
            "pool_order": {"SH": all_pool, "SZ": [], "BJ": []},
            "cursor": {"SH": 8, "SZ": 0, "BJ": 0},
            "files": all_recs,
            "staged_export_log": {
                "relative_path": "export_log.csv",
                "bytes": len(log_8),
                "sha256": sha_8,
            },
            "source_verification": "partial",
            "source_verification_evidence": {"level": "partial", "passes": []},
            "committed_bytes": total_0_6,
            "quota": {"SH": 8, "SZ": 0, "BJ": 0},
            "failures": [
                {
                    "stock_code": sh_codes[7],
                    "market": "SH",
                    "universe_idx": 7,
                    "reason": "fetch_missing_file",
                    "attempts": 1,
                }
            ],
            "batches": [
                {"seed": seed, "quota": {"SH": 8, "SZ": 0, "BJ": 0}, "added": sh_codes[:7]}
            ],
            "inflight_rollbacks": {},
        }
        _write_resume_state(stg_fd, stg_path, manifest=m_defer, export_log_bytes=log_8)

        rep_def = qmt_fetch_run.run_fetch(
            src_fd,
            stg_fd,
            lock_fd=lock_fd,
            stg_abs_path=norm_stg,
            seed=seed,
            source_mount=_DEFAULT_SOURCE_MOUNT,
            quota={"SH": 2, "SZ": 0, "BJ": 0},
            src_abs_path=norm_src,
        )
        assert rep_def.exit_code == 0
        assert rep_def.status == "completed"
        assert rep_def.inflight_recovered is not None
        assert rep_def.inflight_recovered["tier"] == 3
        assert rep_def.manifest["cursor"]["SH"] == 2
        assert rep_def.manifest["failures"] == m_defer["failures"]
        assert rep_def.batch_added == ()
        assert rep_def.batch_failed == ()

        # Next run with quota["SH"]=8 completes 2..6 (repairing 2, skipping 3..6) and completes retry slot 7
        rep_done = qmt_fetch_run.run_fetch(
            src_fd,
            stg_fd,
            lock_fd=lock_fd,
            stg_abs_path=norm_stg,
            seed=seed,
            source_mount=_DEFAULT_SOURCE_MOUNT,
            quota={"SH": 8, "SZ": 0, "BJ": 0},
            src_abs_path=norm_src,
        )
        assert rep_done.exit_code == 0
        assert rep_done.status == "completed"
        assert rep_done.manifest["cursor"]["SH"] == 8
        assert rep_done.manifest["failures"] == []
        assert rep_done.batch_added == (sh_codes[2], sh_codes[7])
        assert set(rep_done.batch_skipped) == set(sh_codes[3:7])

        # 5. Empty filtered worklist on repaired staging_path_escape manifest traverses Step 4
        #    revisited_fatal_path + staging_recheck="passed" -> completed (exit_code == 0)
        m_repaired_esc = copy.deepcopy(rep_done.manifest)
        m_repaired_esc["stopped_reason"] = "staging_path_escape"
        m_repaired_esc["fetch_fatal_error"] = {
            "kind": "staging_path_escape",
            "relative_path": file_payloads[sh_codes[0]][0],
            "component": os.path.basename(file_payloads[sh_codes[0]][0]),
            "errno": "ELOOP",
        }
        _write_resume_state(stg_fd, stg_path, manifest=m_repaired_esc, export_log_bytes=log_8)
        rep_cleared = qmt_fetch_run.run_fetch(
            src_fd,
            stg_fd,
            lock_fd=lock_fd,
            stg_abs_path=norm_stg,
            seed=seed,
            source_mount=_DEFAULT_SOURCE_MOUNT,
            quota={"SH": 8, "SZ": 0, "BJ": 0},
            src_abs_path=norm_src,
        )
        assert rep_cleared.exit_code == 0
        assert rep_cleared.status == "completed"
        assert rep_cleared.fetch_fatal_error is None
        assert "fetch_fatal_error" not in rep_cleared.manifest

        # 6. Recovery-committed 3rd rollback preserves fetch_interrupted_rollback in RunReport.batch_failed
        #    and excludes that slot from immediate retry in the same run
        m_rb3 = copy.deepcopy(rep_cleared.manifest)
        m_rb3["inflight_rollbacks"] = {"SH:1": 2}
        _put_source_file(stg_path, file_payloads[sh_codes[1]][0], b"corrupted-1-for-rb3")
        _write_valid_marker_json(
            stg_fd,
            sh_codes[1],
            1,
            file_payloads[sh_codes[1]][0],
            file_payloads[sh_codes[1]][2],
        )
        _write_resume_state(stg_fd, stg_path, manifest=m_rb3, export_log_bytes=log_8)
        rep_rb3 = qmt_fetch_run.run_fetch(
            src_fd,
            stg_fd,
            lock_fd=lock_fd,
            stg_abs_path=norm_stg,
            seed=seed,
            source_mount=_DEFAULT_SOURCE_MOUNT,
            quota={"SH": 8, "SZ": 0, "BJ": 0},
            src_abs_path=norm_src,
        )
        assert rep_rb3.exit_code == 0
        assert rep_rb3.status == "completed"
        assert rep_rb3.inflight_recovered["action"] == "rolled_back_and_failed"
        assert rep_rb3.batch_failed == (
            {
                "stock_code": sh_codes[1],
                "market": "SH",
                "universe_idx": 1,
                "reason": "fetch_interrupted_rollback",
                "attempts": 1,
            },
        )
        assert sh_codes[1] not in rep_rb3.batch_added
        assert rep_rb3.manifest["failures"] == list(rep_rb3.batch_failed)
    finally:
        os.close(lock_fd)


def test_checkpoints_d6_position_gate_mixed_escape_and_pre_marker_os_error(
    roots, monkeypatch
):
    import qmt_fetch_run
    import qmt_manifest

    src_fd, stg_fd, src_path, stg_path = roots
    norm_stg = qmt_fsroot.normalize_abs_path(str(stg_path))
    norm_src = qmt_fsroot.normalize_abs_path(str(src_path))
    seed = "s4b-task5-d6"

    lock_fd = _setup_claimed_staging(stg_fd, stg_path, seed=seed)
    try:
        code0 = "600000.SH"
        rel_1m = f"1分钟K线_前复权/{code0}_浦发_1分钟K线_前复权.csv"
        rel_daily = f"日K线_前复权/{code0}_浦发_日K线_前复权.csv"
        data_1m = b"d6-1m-data" * 5
        data_daily = b"d6-daily-data" * 5
        log_bytes = _make_export_log_for_codes([code0])
        log_sha = hashlib.sha256(log_bytes).hexdigest()
        _put_source_file(src_path, "export_log.csv", log_bytes)
        _put_source_file(src_path, rel_1m, data_1m)
        _put_source_file(src_path, rel_daily, data_daily)

        base_m = {
            "manifest_version": MANIFEST_VERSION,
            "seed": seed,
            "source_snapshot": {
                "export_log_sha256": log_sha,
                "universe": {"SH": [code0], "SZ": [], "BJ": []},
            },
            "source_mount": dict(_DEFAULT_SOURCE_MOUNT),
            "pool_order": {"SH": [], "SZ": [], "BJ": []},
            "cursor": {"SH": 0, "SZ": 0, "BJ": 0},
            "files": [],
            "staged_export_log": {
                "relative_path": "export_log.csv",
                "bytes": len(log_bytes),
                "sha256": log_sha,
            },
            "source_verification": "partial",
            "source_verification_evidence": {"level": "partial", "passes": []},
            "committed_bytes": len(log_bytes),
            "failures": [],
            "batches": [],
            "inflight_rollbacks": {},
        }

        def _reset_stg(m: dict):
            for p in (
                stg_path / qmt_fetch.INFLIGHT,
                stg_path / rel_1m,
                stg_path / rel_daily,
                stg_path / (rel_1m + qmt_fetch.PART),
                stg_path / (rel_daily + qmt_fetch.PART),
            ):
                if p.is_symlink() or p.exists():
                    p.unlink()
            _write_resume_state(stg_fd, stg_path, manifest=m, export_log_bytes=log_bytes)

        # 1. before_marker boundary loss -> boundary_lost, 0 .part unlinks
        _reset_stg(base_m)
        real_assert_lock = qmt_fsroot.assert_lock_still_held
        real_unlink = os.unlink
        part_unlinks: list[str] = []

        def spy_unlink(p, *a, **kw):
            if isinstance(p, str) and p.endswith(qmt_fetch.PART):
                part_unlinks.append(p)
            return real_unlink(p, *a, **kw)

        lock_calls = 0

        def fail_lock_before_marker(stg_fd_, name_, lock_fd_):
            nonlocal lock_calls
            lock_calls += 1
            if (stg_path / (rel_daily + qmt_fetch.PART)).exists():
                raise qmt_fsroot.LockDisciplineError("lock lost before_marker")
            return real_assert_lock(stg_fd_, name_, lock_fd_)

        with monkeypatch.context() as mc:
            mc.setattr(qmt_fsroot, "assert_lock_still_held", fail_lock_before_marker)
            mc.setattr(os, "unlink", spy_unlink)
            rep_bm = qmt_fetch_run.run_fetch(
                src_fd,
                stg_fd,
                lock_fd=lock_fd,
                stg_abs_path=norm_stg,
                seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT,
                quota={"SH": 1, "SZ": 0, "BJ": 0},
                src_abs_path=norm_src,
            )
        assert rep_bm.status == "boundary_lost"
        assert rep_bm.exit_code == 1
        assert part_unlinks == []
        assert (stg_path / (rel_1m + qmt_fetch.PART)).is_file()
        assert (stg_path / (rel_daily + qmt_fetch.PART)).is_file()

        # 2. before_remove_marker OSError wrapped in BoundaryError -> boundary_lost
        #    covering matching ledger.digest, diverged_from_ledger, and unverified
        for variant in ("match", "diverged", "unverified"):
            _reset_stg(base_m)
            swapped_m = copy.deepcopy(base_m)
            swapped_m["cursor"]["SH"] = 1

            def fail_before_rm_marker(stg_fd_, name_, lock_fd_):
                # Trigger only after commit_stock replaced manifest (files non-empty)
                cur_m, _ = qmt_fetch_run._read_manifest_with_digest(stg_fd_)
                if cur_m["files"]:
                    if variant == "diverged":
                        atomic_write_json(stg_fd_, MANIFEST_NAME, swapped_m, full_sync=False)
                    elif variant == "unverified":
                        (stg_path / MANIFEST_NAME).unlink()
                    raise OSError(errno.EIO, f"lock check EIO before_remove_marker ({variant})")
                return real_assert_lock(stg_fd_, name_, lock_fd_)

            with monkeypatch.context() as mc:
                mc.setattr(qmt_fsroot, "assert_lock_still_held", fail_before_rm_marker)
                rep_brm = qmt_fetch_run.run_fetch(
                    src_fd,
                    stg_fd,
                    lock_fd=lock_fd,
                    stg_abs_path=norm_stg,
                    seed=seed,
                    source_mount=_DEFAULT_SOURCE_MOUNT,
                    quota={"SH": 1, "SZ": 0, "BJ": 0},
                    src_abs_path=norm_src,
                )
            assert rep_brm.status == "boundary_lost"
            assert rep_brm.exit_code == 1
            if variant == "match":
                assert "commit_durability=durable_at_ledger_digest; disk_matches_ledger=true" in rep_brm.notes
                assert len(rep_brm.manifest["files"]) == 2
            elif variant == "diverged":
                assert "commit_durability=durable_at_ledger_digest; disk_state=diverged_from_ledger" in rep_brm.notes
                assert rep_brm.manifest == base_m
            else:
                assert "commit_durability=durable_at_ledger_digest; disk_state=unverified" in rep_brm.notes

        # 3. Partial .part then post-marker escape excludes .part bytes
        m_legacy = copy.deepcopy(base_m)
        _reset_stg(m_legacy)
        outside = stg_path.parent / "outside_d6.bin"
        outside.write_bytes(b"outside")
        outside_d_dir = stg_path.parent / "outside_d6_dir"
        outside_d_dir.mkdir()
        real_replace = qmt_fetch._replace_part_to_final

        def plant_final_symlink_on_replace(stg_fd_, rel_):
            if rel_ == rel_daily:
                import shutil
                shutil.rmtree(stg_path / "日K线_前复权")
                (stg_path / "日K线_前复权").symlink_to(outside_d_dir)
            return real_replace(stg_fd_, rel_)

        with monkeypatch.context() as mc:
            mc.setattr(qmt_fetch, "_replace_part_to_final", plant_final_symlink_on_replace)
            rep_leg_esc = qmt_fetch_run.run_fetch(
                src_fd,
                stg_fd,
                lock_fd=lock_fd,
                stg_abs_path=norm_stg,
                seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT,
                quota={"SH": 1, "SZ": 0, "BJ": 0},
                src_abs_path=norm_src,
            )
        assert rep_leg_esc.status == "staging_path_escape"
        assert rep_leg_esc.exit_code == 1
        assert rep_leg_esc.manifest["committed_bytes"] == len(log_bytes)
        (stg_path / "日K线_前复权").unlink()
        (stg_path / "日K线_前复权").mkdir()

        # 4. Mixed source symlink (period 2) + .part staging symlink (period 1) -> upgrades to staging_path_escape
        _reset_stg(base_m)
        src_daily_path = src_path / rel_daily
        src_daily_path.unlink()
        src_daily_path.symlink_to(outside)
        real_copy_one = qmt_fetch.copy_one

        def copy_one_and_plant_part_symlink(sfd, dfd, rel_, budget_, **kwargs):
            res = real_copy_one(sfd, dfd, rel_, budget_, **kwargs)
            if rel_ == rel_1m:
                p1 = stg_path / (rel_1m + qmt_fetch.PART)
                p1.unlink()
                p1.symlink_to(outside)
            return res

        with monkeypatch.context() as mc:
            mc.setattr(qmt_fetch, "copy_one", copy_one_and_plant_part_symlink)
            rep_mixed = qmt_fetch_run.run_fetch(
                src_fd,
                stg_fd,
                lock_fd=lock_fd,
                stg_abs_path=norm_stg,
                seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT,
                quota={"SH": 1, "SZ": 0, "BJ": 0},
                src_abs_path=norm_src,
            )
        assert rep_mixed.status == "staging_path_escape"
        assert rep_mixed.exit_code == 1
        assert rep_mixed.current_escape["kind"] == "staging_path_escape"
        assert rep_mixed.current_escape["relative_path"] == rel_1m + qmt_fetch.PART
        assert rep_mixed.error_type == "PathEscapeError"
        assert rep_mixed.rollback_errors
        assert rep_mixed.manifest["fetch_fatal_error"]["kind"] == "staging_path_escape"
        # Restore source daily file for subsequent tests
        src_daily_path.unlink()
        _put_source_file(src_path, rel_daily, data_daily)

        # 5. All D6 branches
        # 5a. commit_stock post-replace sync failure (disk_changed=true, marker pending -> post_marker_error)
        _reset_stg(base_m)

        def commit_post_replace_eio(stg_fd_, new_m_, *, ledger):
            atomic_write_json(stg_fd_, MANIFEST_NAME, new_m_, full_sync=False)
            raise OSError(errno.EIO, "commit_stock post-replace sync EIO")

        with monkeypatch.context() as mc:
            mc.setattr(qmt_fetch, "commit_stock", commit_post_replace_eio)
            rep_d6_chg = qmt_fetch_run.run_fetch(
                src_fd,
                stg_fd,
                lock_fd=lock_fd,
                stg_abs_path=norm_stg,
                seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT,
                quota={"SH": 1, "SZ": 0, "BJ": 0},
                src_abs_path=norm_src,
            )
        assert rep_d6_chg.status == "post_marker_error"
        assert "manifest_changed=true; manifest_durability=uncertain; marker_cleanup=pending" in rep_d6_chg.notes
        assert len(rep_d6_chg.manifest["files"]) == 2

        # 5b. commit_stock pre-replace failure + probe_error -> post_marker_error + marker_cleanup=probe_unavailable
        _reset_stg(base_m)

        def fail_commit_pre_replace(stg_fd_, new_m_, *, ledger):
            raise OSError(errno.EIO, "pre-replace commit EIO")

        def fail_probe_eio(stg_fd_):
            return ("probe_error", OSError(errno.EIO, "injected marker stat EIO"))

        with monkeypatch.context() as mc:
            mc.setattr(qmt_fetch, "commit_stock", fail_commit_pre_replace)
            mc.setattr(qmt_fetch, "probe_inflight_marker", fail_probe_eio)
            rep_d6_probe = qmt_fetch_run.run_fetch(
                src_fd,
                stg_fd,
                lock_fd=lock_fd,
                stg_abs_path=norm_stg,
                seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT,
                quota={"SH": 1, "SZ": 0, "BJ": 0},
                src_abs_path=norm_src,
            )
        assert rep_d6_probe.status == "post_marker_error"
        assert "manifest_changed=false; manifest_durability=pre_commit_or_unchanged; marker_cleanup=probe_unavailable" in rep_d6_probe.notes
        assert any("inflight_probe_error=OSError" in n for n in rep_d6_probe.notes)

        # 5c. ledger.digest != pre_call_digest + unlink(INFLIGHT) EIO -> post_marker_error + failed_marker_retained
        _reset_stg(base_m)

        def fail_inflight_unlink_eio(path, *args, **kwargs):
            if path == qmt_fetch.INFLIGHT:
                raise OSError(errno.EIO, "unlink inflight EIO")
            return real_unlink(path, *args, **kwargs)

        with monkeypatch.context() as mc:
            mc.setattr(os, "unlink", fail_inflight_unlink_eio)
            rep_d6_ret = qmt_fetch_run.run_fetch(
                src_fd,
                stg_fd,
                lock_fd=lock_fd,
                stg_abs_path=norm_stg,
                seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT,
                quota={"SH": 1, "SZ": 0, "BJ": 0},
                src_abs_path=norm_src,
            )
        assert rep_d6_ret.status == "post_marker_error"
        assert "commit_durability=durable_at_ledger_digest; disk_matches_ledger=true; marker_cleanup=failed_marker_retained" in rep_d6_ret.notes

        # 5d. ledger.digest != pre_call_digest + unlink succeeds + fsync_dir EIO
        #     -> post_commit_cleanup_error + unlinked_dir_sync_uncertain + marker_deletion_durability=uncertain
        _reset_stg(base_m)
        real_fsync_dir = qmt_fetch.fsync_dir

        def fail_marker_dir_sync(fd_):
            if fd_ == stg_fd and (stg_path / rel_daily).exists():
                raise OSError(errno.EIO, "marker post-unlink fsync_dir EIO")
            return real_fsync_dir(fd_)

        with monkeypatch.context() as mc:
            mc.setattr(qmt_fetch, "fsync_dir", fail_marker_dir_sync)
            rep_d6_clean = qmt_fetch_run.run_fetch(
                src_fd,
                stg_fd,
                lock_fd=lock_fd,
                stg_abs_path=norm_stg,
                seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT,
                quota={"SH": 1, "SZ": 0, "BJ": 0},
                src_abs_path=norm_src,
            )
        assert rep_d6_clean.status == "post_commit_cleanup_error"
        assert "commit_durability=durable_at_ledger_digest; disk_matches_ledger=true; marker_cleanup=unlinked_dir_sync_uncertain" in rep_d6_clean.notes
        assert "marker_deletion_durability=uncertain" in rep_d6_clean.notes

        # 5e. Post-marker EIO + single D6 reread hitting fetch_manifest.json symlink
        #     -> staging_path_escape preserving D6 durability & marker_cleanup notes, 1 reread, 0 writes
        _reset_stg(base_m)
        reread_calls = 0
        real_single_reread = qmt_fetch_run._single_reread_manifest

        def spy_reread_d6(fd_):
            nonlocal reread_calls
            reread_calls += 1
            return real_single_reread(fd_)

        def fail_commit_and_plant_manifest_symlink(stg_fd_, new_m_, *, ledger):
            (stg_path / MANIFEST_NAME).unlink()
            (stg_path / MANIFEST_NAME).symlink_to(outside)
            raise OSError(errno.EIO, "post-marker commit EIO before reread symlink")

        with monkeypatch.context() as mc:
            mc.setattr(qmt_fetch_run, "_single_reread_manifest", spy_reread_d6)
            mc.setattr(qmt_fetch, "commit_stock", fail_commit_and_plant_manifest_symlink)
            rep_d6_esc = qmt_fetch_run.run_fetch(
                src_fd,
                stg_fd,
                lock_fd=lock_fd,
                stg_abs_path=norm_stg,
                seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT,
                quota={"SH": 1, "SZ": 0, "BJ": 0},
                src_abs_path=norm_src,
            )
        assert rep_d6_esc.status == "staging_path_escape"
        assert rep_d6_esc.exit_code == 1
        assert reread_calls == 1
        assert rep_d6_esc.current_escape == {
            "kind": "staging_path_escape",
            "relative_path": MANIFEST_NAME,
            "component": MANIFEST_NAME,
            "errno": "ELOOP",
        }
        assert "disk_state=unverified; manifest_durability=uncertain; marker_cleanup=pending" in rep_d6_esc.notes

        # 6. Pre-marker InflightMarkerTooLargeError 3-way routing (Review Focus #5)
        deep_prefix = "/".join(f"d{i:02d}_" + "a" * 230 for i in range(72))
        big_1m = f"1分钟K线_前复权/{deep_prefix}/{code0}_x_1分钟K线_前复权.csv"
        big_d = f"日K线_前复权/{deep_prefix}/{code0}_x_日K线_前复权.csv"
        src_1m_dir = src_path / "1分钟K线_前复权"
        src_d_dir = src_path / "日K线_前复权"
        (src_1m_dir / f"{code0}_浦发_1分钟K线_前复权.csv").unlink()
        (src_d_dir / f"{code0}_浦发_日K线_前复权.csv").unlink()
        _put_deep_file_via_fd(src_fd, big_1m, data_1m)
        _put_deep_file_via_fd(src_fd, big_d, data_daily)

        # Use tracked deep relative_paths so _resolve_slot_paths resolves them natively
        recs_big, pool_big = _make_tracked_manifest_entry(
            code0, "SH", 0, big_1m, data_1m, big_d, data_daily
        )
        m_big = copy.deepcopy(base_m)
        m_big["files"] = recs_big
        m_big["pool_order"]["SH"] = [pool_big]
        m_big["committed_bytes"] = len(log_bytes) + len(data_1m) + len(data_daily)

        # 6a. Clean rollback even when os.stat(INFLIGHT) raises EIO -> startup_rejected
        _reset_stg(m_big)
        real_stat = os.stat

        def fail_stat_inflight(path, *args, **kwargs):
            if path == qmt_fetch.INFLIGHT and kwargs.get("dir_fd") == stg_fd:
                raise OSError(errno.EIO, "stat INFLIGHT EIO during too-large rollback")
            return real_stat(path, *args, **kwargs)

        with monkeypatch.context() as mc:
            mc.setattr(os, "stat", fail_stat_inflight)
            rep_big_ok = qmt_fetch_run.run_fetch(
                src_fd,
                stg_fd,
                lock_fd=lock_fd,
                stg_abs_path=norm_stg,
                seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT,
                quota={"SH": 1, "SZ": 0, "BJ": 0},
                src_abs_path=norm_src,
            )
        assert rep_big_ok.status == "startup_rejected"
        assert rep_big_ok.exit_code == 1
        assert not _path_exists_via_fd(stg_fd, big_1m + qmt_fetch.PART)
        assert not _path_exists_via_fd(stg_fd, big_d + qmt_fetch.PART)

        # 6b. .part symlink during InflightMarkerTooLargeError rollback -> staging_path_escape
        _reset_stg(m_big)
        real_encode = qmt_fetch.encode_json

        def plant_part_sym_before_write_marker(marker_obj):
            if marker_obj.get("code") == code0:
                pfd, leaf = parent_fd_under(stg_fd, big_1m + qmt_fetch.PART)
                try:
                    os.unlink(leaf, dir_fd=pfd)
                    os.symlink(str(outside), leaf, dir_fd=pfd)
                finally:
                    os.close(pfd)
            return real_encode(marker_obj)

        with monkeypatch.context() as mc:
            mc.setattr(qmt_fetch, "encode_json", plant_part_sym_before_write_marker)
            rep_big_sym = qmt_fetch_run.run_fetch(
                src_fd,
                stg_fd,
                lock_fd=lock_fd,
                stg_abs_path=norm_stg,
                seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT,
                quota={"SH": 1, "SZ": 0, "BJ": 0},
                src_abs_path=norm_src,
            )
        assert rep_big_sym.status == "staging_path_escape"
        assert rep_big_sym.exit_code == 1
        assert rep_big_sym.current_escape["relative_path"] == big_1m + qmt_fetch.PART

        # Cleanup deep symlinked .part dir before 6c
        pfd_c, leaf_c = parent_fd_under(stg_fd, big_1m + qmt_fetch.PART)
        try:
            os.unlink(leaf_c, dir_fd=pfd_c)
        finally:
            os.close(pfd_c)

        # 6c. .part EIO during InflightMarkerTooLargeError rollback -> rollback_incomplete
        _reset_stg(m_big)

        def fail_part_unlink_eio(path, *args, **kwargs):
            if isinstance(path, str) and path.endswith(qmt_fetch.PART):
                raise OSError(errno.EIO, "part unlink EIO during too-large rollback")
            return real_unlink(path, *args, **kwargs)

        with monkeypatch.context() as mc:
            mc.setattr(os, "unlink", fail_part_unlink_eio)
            rep_big_eio = qmt_fetch_run.run_fetch(
                src_fd,
                stg_fd,
                lock_fd=lock_fd,
                stg_abs_path=norm_stg,
                seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT,
                quota={"SH": 1, "SZ": 0, "BJ": 0},
                src_abs_path=norm_src,
            )
        assert rep_big_eio.status == "rollback_incomplete"
        assert rep_big_eio.exit_code == 1
        assert any("part unlink EIO during too-large rollback" in rb for rb in rep_big_eio.rollback_errors)

        # Restore normal source files (clean deep tree)
        pfd_b1, leaf_b1 = parent_fd_under(stg_fd, big_1m + qmt_fetch.PART)
        os.unlink(leaf_b1, dir_fd=pfd_b1)
        os.close(pfd_b1)
        pfd_bd, leaf_bd = parent_fd_under(stg_fd, big_d + qmt_fetch.PART)
        if _path_exists_via_fd(stg_fd, big_d + qmt_fetch.PART):
            os.unlink(leaf_bd, dir_fd=pfd_bd)
        os.close(pfd_bd)
        import shutil
        shutil.rmtree(src_1m_dir)
        shutil.rmtree(src_d_dir)
        _put_source_file(src_path, rel_1m, data_1m)
        _put_source_file(src_path, rel_daily, data_daily)

        # 7. Pre-marker bare OSError -> os_error, 0 failures, 0 cursor move
        _reset_stg(base_m)

        def fail_copy_one_eio(*args, **kwargs):
            raise OSError(errno.EIO, "pre-marker source read EIO")

        with monkeypatch.context() as mc:
            mc.setattr(qmt_fetch, "copy_one", fail_copy_one_eio)
            rep_pre_eio = qmt_fetch_run.run_fetch(
                src_fd,
                stg_fd,
                lock_fd=lock_fd,
                stg_abs_path=norm_stg,
                seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT,
                quota={"SH": 1, "SZ": 0, "BJ": 0},
                src_abs_path=norm_src,
            )
        assert rep_pre_eio.status == "os_error"
        assert rep_pre_eio.exit_code == 1
        assert rep_pre_eio.manifest == base_m

        # 8. SourceChangedMidRun -> source_changed_mid_run, 0 writes
        #    (keep source intact through pre-recovery verification, mutate right before copy_stock)
        recs0, pool0 = _make_tracked_manifest_entry(code0, "SH", 0, rel_1m, data_1m, rel_daily, data_daily)
        m_sc = copy.deepcopy(base_m)
        m_sc["files"] = recs0
        m_sc["pool_order"]["SH"] = [pool0]
        m_sc["committed_bytes"] = len(log_bytes) + len(data_1m) + len(data_daily)
        _reset_stg(m_sc)
        _put_source_file(stg_path, rel_1m, b"damaged-staging-1m")
        _put_source_file(stg_path, rel_daily, data_daily)
        _put_source_file(src_path, rel_1m, data_1m)
        disk_sc_before, dig_sc_before = qmt_fetch_run._read_manifest_with_digest(stg_fd)

        real_copy_stock_sc = qmt_fetch.copy_stock

        def mutate_source_before_copy_stock(*args, **kwargs):
            _put_source_file(src_path, rel_1m, b"changed-source-1m")
            return real_copy_stock_sc(*args, **kwargs)

        with monkeypatch.context() as mc:
            mc.setattr(qmt_fetch, "copy_stock", mutate_source_before_copy_stock)
            rep_sc = qmt_fetch_run.run_fetch(
                src_fd,
                stg_fd,
                lock_fd=lock_fd,
                stg_abs_path=norm_stg,
                seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT,
                quota={"SH": 1, "SZ": 0, "BJ": 0},
                src_abs_path=norm_src,
            )
        assert rep_sc.status == "source_changed_mid_run"
        assert rep_sc.exit_code == 1
        disk_sc_after, dig_sc_after = qmt_fetch_run._read_manifest_with_digest(stg_fd)
        assert dig_sc_after == dig_sc_before
        assert disk_sc_after == disk_sc_before
        _put_source_file(src_path, rel_1m, data_1m)
    finally:
        os.close(lock_fd)


def test_extended_2a_max_bytes_cleanup_errors_source_walk_and_revisited_fatal_path(
    roots, monkeypatch
):
    import qmt_fetch_run
    import qmt_manifest

    src_fd, stg_fd, src_path, stg_path = roots
    norm_stg = qmt_fsroot.normalize_abs_path(str(stg_path))
    norm_src = qmt_fsroot.normalize_abs_path(str(src_path))
    seed = "s4b-task5-2a"

    lock_fd = _setup_claimed_staging(stg_fd, stg_path, seed=seed)
    try:
        code0 = "600000.SH"
        rel_1m = f"1分钟K线_前复权/{code0}_浦发_1分钟K线_前复权.csv"
        rel_daily = f"日K线_前复权/{code0}_浦发_日K线_前复权.csv"
        data_1m = b"1m-payload-" * 10
        data_daily = b"daily-payload-" * 10
        log_bytes = _make_export_log_for_codes([code0])
        log_sha = hashlib.sha256(log_bytes).hexdigest()
        _put_source_file(src_path, "export_log.csv", log_bytes)
        _put_source_file(src_path, rel_1m, data_1m)
        _put_source_file(src_path, rel_daily, data_daily)

        recs0, pool0 = _make_tracked_manifest_entry(
            code0, "SH", 0, rel_1m, data_1m, rel_daily, data_daily
        )
        m_tracked = {
            "manifest_version": MANIFEST_VERSION,
            "seed": seed,
            "source_snapshot": {
                "export_log_sha256": log_sha,
                "universe": {"SH": [code0], "SZ": [], "BJ": []},
            },
            "source_mount": dict(_DEFAULT_SOURCE_MOUNT),
            "pool_order": {"SH": [pool0], "SZ": [], "BJ": []},
            "cursor": {"SH": 0, "SZ": 0, "BJ": 0},
            "files": recs0,
            "staged_export_log": {
                "relative_path": "export_log.csv",
                "bytes": len(log_bytes),
                "sha256": log_sha,
            },
            "source_verification": "partial",
            "source_verification_evidence": {"level": "partial", "passes": []},
            "committed_bytes": len(log_bytes) + len(data_1m) + len(data_daily),
            "failures": [],
            "batches": [],
            "inflight_rollbacks": {},
        }

        def _cleanup_paths():
            for p in (
                stg_path / qmt_fetch.INFLIGHT,
                stg_path / rel_1m,
                stg_path / rel_daily,
                stg_path / (rel_1m + qmt_fetch.PART),
                stg_path / (rel_daily + qmt_fetch.PART),
            ):
                if p.is_symlink() or p.exists():
                    p.unlink()

        # 1a. Extended 2A: pooled stock hitting untracked_target_file -> tracked_target_corrupted
        _cleanup_paths()
        _put_source_file(stg_path, rel_daily, data_daily)
        (stg_path / "1分钟K线_前复权").mkdir(exist_ok=True)
        os.mkfifo(stg_path / (rel_1m + qmt_fetch.PART))
        _write_resume_state(stg_fd, stg_path, manifest=m_tracked, export_log_bytes=log_bytes)
        rep_2a_corr = qmt_fetch_run.run_fetch(
            src_fd,
            stg_fd,
            lock_fd=lock_fd,
            stg_abs_path=norm_stg,
            seed=seed,
            source_mount=_DEFAULT_SOURCE_MOUNT,
            quota={"SH": 1, "SZ": 0, "BJ": 0},
            src_abs_path=norm_src,
        )
        assert rep_2a_corr.status == "tracked_target_corrupted"
        assert rep_2a_corr.exit_code == 1
        assert rep_2a_corr.manifest["failures"] == []

        # 1b. Extended 2A: pooled stock hitting fetch_missing_file -> tracked_target_repair_failed
        _cleanup_paths()
        _put_source_file(stg_path, rel_daily, data_daily)
        (src_path / rel_1m).unlink()
        _write_resume_state(stg_fd, stg_path, manifest=m_tracked, export_log_bytes=log_bytes)
        rep_2a_miss = qmt_fetch_run.run_fetch(
            src_fd,
            stg_fd,
            lock_fd=lock_fd,
            stg_abs_path=norm_stg,
            seed=seed,
            source_mount=_DEFAULT_SOURCE_MOUNT,
            quota={"SH": 1, "SZ": 0, "BJ": 0},
            skip_existing_verify=True,
            src_abs_path=norm_src,
        )
        assert rep_2a_miss.status == "tracked_target_repair_failed"
        assert rep_2a_miss.exit_code == 1
        assert rep_2a_miss.manifest["failures"] == []
        _put_source_file(src_path, rel_1m, data_1m)

        # 2. MaxBytesExhausted hitting .part S_ISLNK -> staging_path_escape (symlink preserved)
        m_unpooled = copy.deepcopy(m_tracked)
        m_unpooled["files"] = []
        m_unpooled["pool_order"] = {"SH": [], "SZ": [], "BJ": []}
        m_unpooled["committed_bytes"] = len(log_bytes)
        _cleanup_paths()
        _write_resume_state(stg_fd, stg_path, manifest=m_unpooled, export_log_bytes=log_bytes)
        outside = stg_path.parent / "outside_max_bytes.bin"
        outside.write_bytes(b"outside")
        real_copy_one = qmt_fetch.copy_one

        def plant_1m_part_symlink_then_copy(sfd, dfd, rel_, budget_, **kwargs):
            res = real_copy_one(sfd, dfd, rel_, budget_, **kwargs)
            if rel_ == rel_1m:
                p1 = stg_path / (rel_1m + qmt_fetch.PART)
                p1.unlink()
                p1.symlink_to(outside)
            return res

        with monkeypatch.context() as mc:
            mc.setattr(qmt_fetch, "copy_one", plant_1m_part_symlink_then_copy)
            rep_mb_sym = qmt_fetch_run.run_fetch(
                src_fd,
                stg_fd,
                lock_fd=lock_fd,
                stg_abs_path=norm_stg,
                seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT,
                quota={"SH": 1, "SZ": 0, "BJ": 0},
                max_bytes=len(log_bytes) + len(data_1m),
                src_abs_path=norm_src,
            )
        assert rep_mb_sym.status == "staging_path_escape"
        assert rep_mb_sym.exit_code == 1
        assert (stg_path / (rel_1m + qmt_fetch.PART)).is_symlink()
        assert rep_mb_sym.manifest["stopped_reason"] == "staging_path_escape"

        # 3. MaxBytesExhausted on 2nd period hitting .part EIO -> rollback_incomplete, no max_bytes write
        _cleanup_paths()
        _write_resume_state(stg_fd, stg_path, manifest=m_unpooled, export_log_bytes=log_bytes)
        real_unlink = os.unlink

        def fail_1m_part_unlink_eio(path, *args, **kwargs):
            if isinstance(path, str) and path == os.path.basename(rel_1m + qmt_fetch.PART):
                raise OSError(errno.EIO, "1m part unlink EIO on max_bytes")
            return real_unlink(path, *args, **kwargs)

        with monkeypatch.context() as mc:
            mc.setattr(os, "unlink", fail_1m_part_unlink_eio)
            rep_mb_eio = qmt_fetch_run.run_fetch(
                src_fd,
                stg_fd,
                lock_fd=lock_fd,
                stg_abs_path=norm_stg,
                seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT,
                quota={"SH": 1, "SZ": 0, "BJ": 0},
                max_bytes=len(log_bytes) + len(data_1m),
                src_abs_path=norm_src,
            )
        assert rep_mb_eio.status == "rollback_incomplete"
        assert rep_mb_eio.exit_code == 1
        assert any("1m part unlink EIO on max_bytes" in rb for rb in rep_mb_eio.rollback_errors)
        disk_mb_eio, _ = qmt_fetch_run._read_manifest_with_digest(stg_fd)
        assert disk_mb_eio.get("stopped_reason") is None

        # 4. Source middle-dir & leaf PathEscapeError preserve full relative_path + source_path_escape,
        #    and root decoy file does NOT clear fatal
        _cleanup_paths()
        m_nested = copy.deepcopy(m_unpooled)
        _write_resume_state(stg_fd, stg_path, manifest=m_nested, export_log_bytes=log_bytes)
        (src_path / rel_1m).unlink()
        (src_path / "1分钟K线_前复权" / "sub").symlink_to(outside)
        # Wait: source index only picks valid filenames directly under period_dir,
        # so test leaf symlink directly under period_dir AND middle-dir via tracked nested relative_path
        (src_path / "1分钟K线_前复权" / "sub").unlink()
        (src_path / rel_1m).symlink_to(outside)
        rep_src_leaf = qmt_fetch_run.run_fetch(
            src_fd,
            stg_fd,
            lock_fd=lock_fd,
            stg_abs_path=norm_stg,
            seed=seed,
            source_mount=_DEFAULT_SOURCE_MOUNT,
            quota={"SH": 1, "SZ": 0, "BJ": 0},
            src_abs_path=norm_src,
        )
        assert rep_src_leaf.status == "source_path_escape"
        assert rep_src_leaf.current_escape == {
            "kind": "source_path_escape",
            "relative_path": rel_1m,
            "component": os.path.basename(rel_1m),
            "errno": "ELOOP",
        }
        # Plant decoy file with same basename at source root, fix nothing in period dir -> fatal retained!
        (src_path / rel_1m).unlink()
        (src_path / os.path.basename(rel_1m)).write_bytes(b"decoy")
        m_done_cursor = copy.deepcopy(rep_src_leaf.manifest)
        m_done_cursor["cursor"]["SH"] = 1
        _write_resume_state(stg_fd, stg_path, manifest=m_done_cursor, export_log_bytes=log_bytes)
        rep_decoy = qmt_fetch_run.run_fetch(
            src_fd,
            stg_fd,
            lock_fd=lock_fd,
            stg_abs_path=norm_stg,
            seed=seed,
            source_mount=_DEFAULT_SOURCE_MOUNT,
            quota={"SH": 1, "SZ": 0, "BJ": 0},
            src_abs_path=norm_src,
        )
        assert rep_decoy.status == "completed_with_retained_fatal"
        assert rep_decoy.exit_code == 1
        assert rep_decoy.fetch_fatal_error is not None
        (src_path / os.path.basename(rel_1m)).unlink()

        # Source middle-dir escape via tracked nested path
        outside_src_sub = src_path.parent / "outside_src_sub"
        outside_src_sub.mkdir()
        nested_rel = f"1分钟K线_前复权/nested_dir/{code0}_浦发_1分钟K线_前复权.csv"
        (src_path / "1分钟K线_前复权" / "nested_dir").symlink_to(outside_src_sub)
        recs_nest, pool_nest = _make_tracked_manifest_entry(
            code0, "SH", 0, nested_rel, data_1m, rel_daily, data_daily
        )
        m_src_mid = copy.deepcopy(m_tracked)
        m_src_mid["files"] = recs_nest
        m_src_mid["pool_order"]["SH"] = [pool_nest]
        _put_source_file(stg_path, rel_daily, data_daily)
        _write_resume_state(stg_fd, stg_path, manifest=m_src_mid, export_log_bytes=log_bytes)
        rep_src_mid = qmt_fetch_run.run_fetch(
            src_fd,
            stg_fd,
            lock_fd=lock_fd,
            stg_abs_path=norm_stg,
            seed=seed,
            source_mount=_DEFAULT_SOURCE_MOUNT,
            quota={"SH": 1, "SZ": 0, "BJ": 0},
            src_abs_path=norm_src,
        )
        assert rep_src_mid.status == "source_path_escape"
        assert rep_src_mid.current_escape is not None
        assert rep_src_mid.current_escape["kind"] == "source_path_escape"
        assert rep_src_mid.current_escape["relative_path"] == nested_rel
        assert rep_src_mid.current_escape["component"] == "nested_dir"
        assert rep_src_mid.current_escape["errno"] in ("ELOOP", "ENOTDIR")
        (src_path / "1分钟K线_前复权" / "nested_dir").unlink()
        _put_source_file(src_path, rel_1m, data_1m)

        # 5. revisited_fatal_path boundary matrix
        def _ledger_with_fatal(kind: str, rel: str, comp: str, err: str = "ELOOP"):
            m_f = copy.deepcopy(m_unpooled)
            m_f["cursor"]["SH"] = 1
            m_f["stopped_reason"] = kind
            m_f["fetch_fatal_error"] = {
                "kind": kind,
                "relative_path": rel,
                "component": comp,
                "errno": err,
            }
            _write_resume_state(stg_fd, stg_path, manifest=m_f, export_log_bytes=log_bytes)
            return qmt_manifest.begin_run(stg_fd)

        # 5a. Missing parent -> False
        led_miss_par = _ledger_with_fatal(
            "staging_path_escape", "1分钟K线_前复权/missing_parent/a.part", "missing_parent"
        )
        assert qmt_fetch_run._check_revisited_fatal_path(src_fd, stg_fd, led_miss_par) is False

        # 5b. Approved transient missing under clean parent -> True (.inflight.json, .part, .part.<pid>.<12hex>.tmp)
        for transient_rel in (
            qmt_fetch.INFLIGHT,
            "1分钟K线_前复权/600000.SH_x_1分钟K线_前复权.csv.part",
            "1分钟K线_前复权/600000.SH_x_1分钟K线_前复权.csv.part.42.0123456789ab.tmp",
        ):
            led_tr = _ledger_with_fatal(
                "staging_path_escape", transient_rel, os.path.basename(transient_rel)
            )
            assert qmt_fetch_run._check_revisited_fatal_path(src_fd, stg_fd, led_tr) is True

        # 5c. Non-transient missing (export_log.csv / K-line .csv) -> False
        _cleanup_paths()
        for non_tr in (rel_1m,):
            led_ntr = _ledger_with_fatal("staging_path_escape", non_tr, os.path.basename(non_tr))
            assert qmt_fetch_run._check_revisited_fatal_path(src_fd, stg_fd, led_ntr) is False

        # Test export_log.csv missing directly via _check_revisited_fatal_path
        led_exp = _ledger_with_fatal("source_path_escape", "export_log.csv", "export_log.csv")
        (src_path / "export_log.csv").unlink()
        assert qmt_fetch_run._check_revisited_fatal_path(src_fd, stg_fd, led_exp) is False
        _put_source_file(src_path, "export_log.csv", log_bytes)

        # 5d. Period dir replaced by regular file -> re-escapes (ENOTDIR) and halts run_fetch!
        (stg_path / "1分钟K线_前复权").rmdir()
        (stg_path / "1分钟K线_前复权").write_bytes(b"regular-file-not-dir")
        m_pdir = copy.deepcopy(m_unpooled)
        m_pdir["cursor"]["SH"] = 1
        m_pdir["stopped_reason"] = "staging_path_escape"
        m_pdir["fetch_fatal_error"] = {
            "kind": "staging_path_escape",
            "relative_path": "1分钟K线_前复权",
            "component": "1分钟K线_前复权",
            "errno": "ELOOP",
        }
        _write_resume_state(stg_fd, stg_path, manifest=m_pdir, export_log_bytes=log_bytes)
        rep_pdir_esc = qmt_fetch_run.run_fetch(
            src_fd,
            stg_fd,
            lock_fd=lock_fd,
            stg_abs_path=norm_stg,
            seed=seed,
            source_mount=_DEFAULT_SOURCE_MOUNT,
            quota={"SH": 1, "SZ": 0, "BJ": 0},
            src_abs_path=norm_src,
        )
        assert rep_pdir_esc.status == "staging_path_escape"
        assert rep_pdir_esc.exit_code == 1
        assert rep_pdir_esc.current_escape == {
            "kind": "staging_path_escape",
            "relative_path": "1分钟K线_前复权",
            "component": "1分钟K线_前复权",
            "errno": "ENOTDIR",
        }
        (stg_path / "1分钟K线_前复权").unlink()
        (stg_path / "1分钟K线_前复权").mkdir()

        # 5e. Global default OSError invariant catches EIO inside _check_revisited_fatal_path
        import qmt_source_boundary
        m_src_rev_eio = copy.deepcopy(m_unpooled)
        m_src_rev_eio["cursor"]["SH"] = 1
        m_src_rev_eio["stopped_reason"] = "source_path_escape"
        m_src_rev_eio["fetch_fatal_error"] = {
            "kind": "source_path_escape",
            "relative_path": rel_1m,
            "component": os.path.basename(rel_1m),
            "errno": "ELOOP",
        }
        _write_resume_state(stg_fd, stg_path, manifest=m_src_rev_eio, export_log_bytes=log_bytes)
        real_open_confined_rev = qmt_source_boundary.open_source_confined

        def fail_revisit_confined(sfd_, rel_, **kw):
            if rel_ == rel_1m:
                raise OSError(errno.EIO, "injected revisit open_source_confined EIO")
            return real_open_confined_rev(sfd_, rel_, **kw)

        with monkeypatch.context() as mc:
            mc.setattr(qmt_source_boundary, "open_source_confined", fail_revisit_confined)
            rep_rev_eio = qmt_fetch_run.run_fetch(
                src_fd,
                stg_fd,
                lock_fd=lock_fd,
                stg_abs_path=norm_stg,
                seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT,
                quota={"SH": 1, "SZ": 0, "BJ": 0},
                src_abs_path=norm_src,
            )
        assert rep_rev_eio.status == "os_error"
        assert rep_rev_eio.exit_code == 1
        assert rep_rev_eio.manifest == m_src_rev_eio
    finally:
        os.close(lock_fd)


# ── Task 6: Multi-Session E2E Integration ─────────────────────────


def test_e2e_multi_session_crash_max_bytes_and_clean_completion(tmp_path, monkeypatch):
    import qmt_fetch_run
    import qmt_manifest
    import qmt_pool

    src_path = tmp_path / "src"
    src_path.mkdir()
    stg_path = tmp_path / "stg_e2e"  # must not exist before claim_dir(create_leaf=True)

    norm_src = qmt_fsroot.normalize_abs_path(str(src_path))
    norm_stg = qmt_fsroot.normalize_abs_path(str(stg_path))
    seed = "s4b-task6-e2e"
    quota = {"SH": 3, "SZ": 1, "BJ": 0}

    codes = ["600000.SH", "600001.SH", "600002.SH", "000001.SZ"]
    frozen = qmt_pool.freeze_universe(codes, seed=seed)
    sh_order = frozen["SH"]
    sz_order = frozen["SZ"]
    assert len(sh_order) == 3 and len(sz_order) == 1

    log_bytes = _make_export_log_for_codes(codes)
    _put_source_file(src_path, "export_log.csv", log_bytes)

    payloads: dict[str, tuple[str, bytes, str, bytes]] = {}
    for idx, code in enumerate([*sh_order, *sz_order]):
        rel_1m = f"1分钟K线_前复权/{code}_S{idx}_1分钟K线_前复权.csv"
        rel_d = f"日K线_前复权/{code}_S{idx}_日K线_前复权.csv"
        data_1m = f"1m-e2e-{code}-{idx}-".encode() * 8
        data_d = f"daily-e2e-{code}-{idx}-".encode() * 8
        payloads[code] = (rel_1m, data_1m, rel_d, data_d)
        _put_source_file(src_path, rel_1m, data_1m)
        _put_source_file(src_path, rel_d, data_d)

    def _stock_size(code: str) -> int:
        _, b1m, _, bd = payloads[code]
        return len(b1m) + len(bd)

    # Session 1: fresh bootstrap via claim_dir + open_root -> hit max_bytes after sh_order[0]
    src_fd = open_root(norm_src)
    stg_fd, lock_fd = qmt_fsroot.claim_dir(
        norm_stg,
        lock_name=qmt_fetch_run.STAGING_LOCK_NAME,
        marker_name=qmt_fetch_run.STAGING_OWNER_MARKER,
        marker_payload={"tool": "qmt_fetch", "dest": norm_stg, "seed": seed},
        tool="qmt_fetch",
        self_field="dest",
    )
    try:
        max_bytes_s1 = len(log_bytes) + _stock_size(sh_order[0])
        rep1 = qmt_fetch_run.run_fetch(
            src_fd,
            stg_fd,
            lock_fd=lock_fd,
            stg_abs_path=norm_stg,
            seed=seed,
            source_mount=_DEFAULT_SOURCE_MOUNT,
            quota=quota,
            max_bytes=max_bytes_s1,
            src_abs_path=norm_src,
        )
        assert rep1.status == "max_bytes"
        assert rep1.exit_code == 1
        assert rep1.stopped_reason == "max_bytes"
        assert rep1.batch_added == (sh_order[0],)
        assert rep1.committed_bytes == max_bytes_s1
        assert rep1.manifest["cursor"] == {"SH": 1, "SZ": 0, "BJ": 0}
        assert rep1.manifest["batches"] == [
            {"seed": seed, "quota": quota, "added": [sh_order[0]]}
        ]
        assert not (stg_path / INFLIGHT).exists()
    finally:
        os.close(lock_fd)
        os.close(stg_fd)
        os.close(src_fd)

    # Session 2: resume & simulate post-marker crash (os.replace done before commit_stock) on sh_order[1]
    src_fd = open_root(norm_src)
    stg_fd = open_root(norm_stg)
    lock_fd = qmt_fsroot.acquire_lock(stg_fd, qmt_fetch_run.STAGING_LOCK_NAME, tool="qmt_fetch")
    try:
        def crash_after_replace_before_commit(stg_fd_, payload_, *, ledger):
            raise OSError(errno.EIO, "simulated crash after os.replace before commit_stock")

        with monkeypatch.context() as mc:
            mc.setattr(qmt_fetch, "commit_stock", crash_after_replace_before_commit)
            rep2 = qmt_fetch_run.run_fetch(
                src_fd,
                stg_fd,
                lock_fd=lock_fd,
                stg_abs_path=norm_stg,
                seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT,
                quota=quota,
                max_bytes=None,
                src_abs_path=norm_src,
            )
        assert rep2.status == "post_marker_error"
        assert rep2.exit_code == 1
        assert (stg_path / INFLIGHT).exists()
        assert (stg_path / payloads[sh_order[1]][0]).exists()
        assert (stg_path / payloads[sh_order[1]][2]).exists()
        assert all(r["stock_code"] != sh_order[1] for r in rep2.manifest["files"])
        assert rep2.committed_bytes == max_bytes_s1
    finally:
        os.close(lock_fd)
        os.close(stg_fd)
        os.close(src_fd)

    # Session 3: resume -> Tier 1 recovers sh_order[1], re-copies sh_order[1],
    # then crashes post-commit before remove_inflight_marker on sh_order[2] (with damaged target on disk -> Tier 3 next)
    src_fd = open_root(norm_src)
    stg_fd = open_root(norm_stg)
    lock_fd = qmt_fsroot.acquire_lock(stg_fd, qmt_fetch_run.STAGING_LOCK_NAME, tool="qmt_fetch")
    try:
        real_remove_inflight = qmt_fetch.remove_inflight_marker
        remove_calls = 0

        def crash_before_remove_marker_on_third(stg_fd_, *, full_sync=False):
            nonlocal remove_calls
            remove_calls += 1
            if remove_calls == 1:
                return real_remove_inflight(stg_fd_, full_sync=full_sync)
            # 1st copy_stock is sh_order[1] (remove_calls==2); 2nd copy_stock is sh_order[2] (remove_calls==3)
            if remove_calls == 3:
                raise OSError(errno.EIO, "simulated crash after commit_stock before remove_inflight_marker")
            return real_remove_inflight(stg_fd_, full_sync=full_sync)

        with monkeypatch.context() as mc:
            mc.setattr(qmt_fetch, "remove_inflight_marker", crash_before_remove_marker_on_third)
            rep3 = qmt_fetch_run.run_fetch(
                src_fd,
                stg_fd,
                lock_fd=lock_fd,
                stg_abs_path=norm_stg,
                seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT,
                quota=quota,
                max_bytes=None,
                src_abs_path=norm_src,
            )
        assert rep3.status == "post_marker_error"
        assert rep3.exit_code == 1
        assert any("marker_cleanup=failed_marker_retained" in n for n in rep3.notes)
        assert rep3.inflight_recovered == {
            "code": sh_order[1],
            "market": "SH",
            "universe_idx": 1,
            "tier": 1,
            "action": "cleaned_uncommitted",
            "rollback_count": 1,
            "converted_to_failure": False,
        }
        assert rep3.batch_added == (sh_order[1],)
        assert {"seed": seed, "quota": quota, "added": [sh_order[2]]} in rep3.manifest["batches"]
        assert (stg_path / INFLIGHT).exists()
        # Simulate torn/damaged 1m target for sh_order[2] so Tier 2 falls back to Tier 3 on next resume
        (stg_path / payloads[sh_order[2]][0]).write_bytes(b"corrupted-after-crash")
    finally:
        os.close(lock_fd)
        os.close(stg_fd)
        os.close(src_fd)

    # Session 4: resume -> Tier 3 recovers sh_order[2], refunds + re-fetches sh_order[2],
    # finishes sz_order[0], reconciles batches + committed_bytes, and completes cleanly.
    src_fd = open_root(norm_src)
    stg_fd = open_root(norm_stg)
    lock_fd = qmt_fsroot.acquire_lock(stg_fd, qmt_fetch_run.STAGING_LOCK_NAME, tool="qmt_fetch")
    try:
        rep4 = qmt_fetch_run.run_fetch(
            src_fd,
            stg_fd,
            lock_fd=lock_fd,
            stg_abs_path=norm_stg,
            seed=seed,
            source_mount=_DEFAULT_SOURCE_MOUNT,
            quota=quota,
            max_bytes=None,
            src_abs_path=norm_src,
        )
        assert rep4.status == "completed"
        assert rep4.exit_code == 0
        assert rep4.stopped_reason is None
        assert rep4.stopped_reason_secondary is None
        assert rep4.fetch_fatal_error is None
        assert rep4.inflight_recovered == {
            "code": sh_order[2],
            "market": "SH",
            "universe_idx": 2,
            "tier": 3,
            "action": "rolled_back_committed",
            "rollback_count": 1,
            "converted_to_failure": False,
        }
        assert rep4.batch_added == (sh_order[2], sz_order[0])
        assert rep4.batch_skipped == ()
        assert rep4.batch_failed == ()
        assert not (stg_path / INFLIGHT).exists()

        expected_total_bytes = len(log_bytes) + sum(_stock_size(c) for c in [*sh_order, *sz_order])
        assert rep4.committed_bytes == expected_total_bytes
        assert rep4.manifest["committed_bytes"] == expected_total_bytes
        assert rep4.manifest["inflight_rollbacks"] == {"SH:1": 1, "SH:2": 1}
        assert rep4.manifest.get("inflight_recovery_state") is None
        assert rep4.manifest["cursor"] == {"SH": 3, "SZ": 1, "BJ": 0}
        assert rep4.manifest["pool_order"] == {
            "SH": [{"code": c, "universe_idx": i} for i, c in enumerate(sh_order)],
            "SZ": [{"code": sz_order[0], "universe_idx": 0}],
            "BJ": [],
        }
        assert rep4.manifest["batches"] == [
            {"seed": seed, "quota": quota, "added": [sh_order[0]]},
            {"seed": seed, "quota": quota, "added": [sh_order[1]]},
            {"seed": seed, "quota": quota, "added": [sh_order[2]]},
            {"seed": seed, "quota": quota, "added": [sh_order[2]]},
            {"seed": seed, "quota": quota, "added": [sz_order[0]]},
        ]

        disk_manifest = qmt_manifest.read_manifest(stg_fd)
        assert disk_manifest == rep4.manifest

        disk_members: list[tuple[str, str]] = [
            (
                "export_log.csv",
                hashlib.sha256((stg_path / "export_log.csv").read_bytes()).hexdigest(),
            )
        ]
        for code in [*sh_order, *sz_order]:
            r1m, _, rd, _ = payloads[code]
            disk_members.append(
                (r1m, hashlib.sha256((stg_path / r1m).read_bytes()).hexdigest())
            )
            disk_members.append(
                (rd, hashlib.sha256((stg_path / rd).read_bytes()).hexdigest())
            )
        assert qmt_manifest.aggregate_sha256(
            qmt_manifest.manifest_members(rep4.manifest)
        ) == qmt_manifest.aggregate_sha256(disk_members)
    finally:
        os.close(lock_fd)
        os.close(stg_fd)
        os.close(src_fd)


# ── Pre-PR Review Round 1 Fixes (Findings 1–3) ────────────────────


def test_recovery_checks_boundary_before_preflight_and_fence_and_commit_prep(
    roots, monkeypatch
):
    import qmt_fetch_run
    import qmt_manifest

    src_fd, stg_fd, src_path, stg_path = roots
    norm_stg = qmt_fsroot.normalize_abs_path(str(stg_path))
    norm_src = qmt_fsroot.normalize_abs_path(str(src_path))
    seed = "s4b-prepr-f1"

    lock_fd = _setup_claimed_staging(stg_fd, stg_path, seed=seed)
    try:
        code0 = "600000.SH"
        rel_1m = f"1分钟K线_前复权/{code0}_浦发_1分钟K线_前复权.csv"
        rel_daily = f"日K线_前复权/{code0}_浦发_日K线_前复权.csv"
        part_1m = rel_1m + qmt_fetch.PART
        data_1m = b"f1-1m-data" * 4
        data_daily = b"f1-daily-data" * 4
        log_bytes = _make_export_log_for_codes([code0])
        log_sha = hashlib.sha256(log_bytes).hexdigest()
        _put_source_file(src_path, "export_log.csv", log_bytes)

        base_m = {
            "manifest_version": MANIFEST_VERSION,
            "seed": seed,
            "source_snapshot": {
                "export_log_sha256": log_sha,
                "universe": {"SH": [code0], "SZ": [], "BJ": []},
            },
            "source_mount": dict(_DEFAULT_SOURCE_MOUNT),
            "pool_order": {"SH": [], "SZ": [], "BJ": []},
            "cursor": {"SH": 0, "SZ": 0, "BJ": 0},
            "files": [],
            "staged_export_log": {
                "relative_path": "export_log.csv",
                "bytes": len(log_bytes),
                "sha256": log_sha,
            },
            "source_verification": "partial",
            "source_verification_evidence": {"level": "partial", "passes": []},
            "committed_bytes": len(log_bytes),
            "failures": [],
            "batches": [],
            "inflight_rollbacks": {},
        }
        recs0, pool0 = _make_tracked_manifest_entry(
            code0, "SH", 0, rel_1m, data_1m, rel_daily, data_daily
        )

        def _cleanup_all():
            for p in (
                stg_path / qmt_fetch.INFLIGHT,
                stg_path / rel_1m,
                stg_path / rel_daily,
                stg_path / part_1m,
                stg_path / (rel_daily + qmt_fetch.PART),
            ):
                if p.is_symlink() or p.exists():
                    p.unlink()

        def _run_boundary_fault_case(
            setup_fn, *, inject_stage: str
        ) -> None:
            _cleanup_all()
            m_case = setup_fn()
            ledger = _begin_session(stg_fd, stg_path, m_case, log_bytes)

            events: list[str] = []
            precheck_calls = 0
            fsync_calls = 0
            unlink_calls = 0
            commit_calls = 0

            real_precheck = qmt_fetch_run._precheck_recovery_paths
            real_full_fsync = qmt_fsroot.full_fsync
            real_unlink = os.unlink
            real_commit = qmt_manifest.commit_stock
            real_assert_lock = qmt_fsroot.assert_lock_still_held

            def spy_precheck(*args, **kwargs):
                nonlocal precheck_calls
                precheck_calls += 1
                events.append("precheck")
                return real_precheck(*args, **kwargs)

            def spy_full_fsync(*args, **kwargs):
                nonlocal fsync_calls
                fsync_calls += 1
                events.append("full_fsync")
                return real_full_fsync(*args, **kwargs)

            def spy_unlink(*args, **kwargs):
                nonlocal unlink_calls
                unlink_calls += 1
                events.append("unlink")
                return real_unlink(*args, **kwargs)

            def spy_commit(*args, **kwargs):
                nonlocal commit_calls
                commit_calls += 1
                events.append("commit_stock")
                return real_commit(*args, **kwargs)

            def fault_lock(stg_fd_, lock_name_, lock_fd_):
                if inject_stage == "before_preflight" and precheck_calls == 0:
                    raise qmt_fsroot.LockDisciplineError("lock lost before preflight")
                if inject_stage == "before_fence" and precheck_calls == 1:
                    raise qmt_fsroot.LockDisciplineError("lock lost before fence_marker")
                return real_assert_lock(stg_fd_, lock_name_, lock_fd_)

            with monkeypatch.context() as mc:
                mc.setattr(qmt_fetch_run, "_precheck_recovery_paths", spy_precheck)
                mc.setattr(qmt_fsroot, "full_fsync", spy_full_fsync)
                mc.setattr(os, "unlink", spy_unlink)
                mc.setattr(qmt_manifest, "commit_stock", spy_commit)
                mc.setattr(qmt_fsroot, "assert_lock_still_held", fault_lock)

                _, _, _, rep = qmt_fetch_run._recover_inflight(
                    stg_fd,
                    copy.deepcopy(m_case),
                    ledger=ledger,
                    budget=ByteBudget(limit=None, used=m_case["committed_bytes"]),
                    norm_stg_abs=norm_stg,
                    lock_fd=lock_fd,
                    norm_src_abs=norm_src,
                    src_fd=src_fd,
                    last_committed_manifest=copy.deepcopy(m_case),
                )

            assert rep is not None
            assert rep.status == "boundary_lost"
            assert rep.exit_code == 1
            if inject_stage == "before_preflight":
                assert precheck_calls == 0
            else:
                assert precheck_calls == 1
            assert fsync_calls == 0
            assert unlink_calls == 0
            assert commit_calls == 0
            assert (stg_path / qmt_fetch.INFLIGHT).is_file()

        def _setup_tier1():
            _put_source_file(stg_path, part_1m, b"part1")
            _write_valid_marker_json(stg_fd, code0, 0, rel_1m, rel_daily)
            return copy.deepcopy(base_m)

        def _setup_tier3():
            _put_source_file(stg_path, rel_1m, b"corrupted-1m")
            _put_source_file(stg_path, rel_daily, data_daily)
            _put_source_file(stg_path, part_1m, b"part1")
            _write_valid_marker_json(stg_fd, code0, 0, rel_1m, rel_daily)
            m3 = copy.deepcopy(base_m)
            m3["files"] = recs0
            m3["pool_order"]["SH"] = [pool0]
            m3["cursor"]["SH"] = 1
            m3["committed_bytes"] = len(log_bytes) + len(data_1m) + len(data_daily)
            return m3

        def _setup_replay_completed():
            _put_source_file(stg_path, part_1m, b"part1")
            _, dig = _write_valid_marker_json(stg_fd, code0, 0, rel_1m, rel_daily)
            mr = copy.deepcopy(base_m)
            mr["inflight_rollbacks"] = {"SH:0": 1}
            mr["inflight_recovery_state"] = {
                "marker_digest": dig,
                "phase": "completed",
                "tier": 1,
                "pre_refund_cursor": 0,
                "code": code0,
                "market": "SH",
                "universe_idx": 0,
            }
            return mr

        def _setup_replay_refunded():
            _put_source_file(stg_path, part_1m, b"part1")
            _, dig = _write_valid_marker_json(stg_fd, code0, 0, rel_1m, rel_daily)
            mr = copy.deepcopy(base_m)
            mr["inflight_rollbacks"] = {"SH:0": 3}
            mr["inflight_recovery_state"] = {
                "marker_digest": dig,
                "phase": "refunded",
                "tier": 3,
                "pre_refund_cursor": 1,
                "code": code0,
                "market": "SH",
                "universe_idx": 0,
            }
            return mr

        for setup_fn in (
            _setup_tier1,
            _setup_tier3,
            _setup_replay_completed,
            _setup_replay_refunded,
        ):
            _run_boundary_fault_case(setup_fn, inject_stage="before_preflight")
            _run_boundary_fault_case(setup_fn, inject_stage="before_fence")

        # Verify _commit_stock_checked prepares payload_to_write BEFORE preflight()
        # and missing committed_bytes is rejected at begin_run & commit_stock
        _cleanup_all()
        m_missing_cb = copy.deepcopy(base_m)
        del m_missing_cb["committed_bytes"]
        atomic_write_json(stg_fd, MANIFEST_NAME, m_missing_cb, full_sync=False)
        with pytest.raises(qmt_manifest.ManifestInvalidError):
            begin_run(stg_fd)

        ledger_v2 = _begin_session(stg_fd, stg_path, base_m, log_bytes)
        next_payload = copy.deepcopy(base_m)
        next_payload["cursor"]["SH"] = 1

        call_seq: list[str] = []
        real_deepcopy = copy.deepcopy
        real_commit_stock = qmt_manifest.commit_stock

        def spy_deepcopy(obj, *a, **kw):
            if obj is next_payload:
                call_seq.append("deepcopy_payload")
            return real_deepcopy(obj, *a, **kw)

        def spy_preflight():
            call_seq.append("preflight")
            return None

        def spy_commit_final(stg_fd_, p_, *, ledger, recovery=None):
            call_seq.append("commit_stock")
            assert p_["committed_bytes"] == len(log_bytes)
            return real_commit_stock(stg_fd_, p_, ledger=ledger, recovery=recovery)

        with monkeypatch.context() as mc:
            mc.setattr(copy, "deepcopy", spy_deepcopy)
            mc.setattr(qmt_manifest, "commit_stock", spy_commit_final)
            committed = qmt_fetch_run._commit_stock_checked(
                stg_fd,
                next_payload,
                ledger=ledger_v2,
                last_committed_manifest=base_m,
                norm_stg_abs=norm_stg,
                lock_fd=lock_fd,
                preflight=spy_preflight,
            )
        assert isinstance(committed, dict)
        assert call_seq == [
            "deepcopy_payload",
            "preflight",
            "commit_stock",
        ]
    finally:
        os.close(lock_fd)


def test_tier3_part_cleanup_close_error_after_overlap_reconcile_reports_latest_manifest(
    roots, monkeypatch
):
    import qmt_fetch_run

    src_fd, stg_fd, src_path, stg_path = roots
    norm_stg = qmt_fsroot.normalize_abs_path(str(stg_path))
    norm_src = qmt_fsroot.normalize_abs_path(str(src_path))
    seed = "s4b-prepr-f2"

    lock_fd = _setup_claimed_staging(stg_fd, stg_path, seed=seed)
    try:
        code0 = "600000.SH"
        rel_1m = f"1分钟K线_前复权/{code0}_浦发_1分钟K线_前复权.csv"
        rel_daily = f"日K线_前复权/{code0}_浦发_日K线_前复权.csv"
        part_1m = rel_1m + qmt_fetch.PART
        data_1m = b"f2-1m-data" * 4
        data_daily = b"f2-daily-data" * 4
        log_bytes = _make_export_log_for_codes([code0])
        log_sha = hashlib.sha256(log_bytes).hexdigest()
        _put_source_file(src_path, "export_log.csv", log_bytes)
        _put_source_file(src_path, rel_1m, data_1m)
        _put_source_file(src_path, rel_daily, data_daily)

        recs0, pool0 = _make_tracked_manifest_entry(
            code0, "SH", 0, rel_1m, data_1m, rel_daily, data_daily
        )
        m_overlap = {
            "manifest_version": MANIFEST_VERSION,
            "seed": seed,
            "source_snapshot": {
                "export_log_sha256": log_sha,
                "universe": {"SH": [code0], "SZ": [], "BJ": []},
            },
            "source_mount": dict(_DEFAULT_SOURCE_MOUNT),
            "pool_order": {"SH": [pool0], "SZ": [], "BJ": []},
            "cursor": {"SH": 1, "SZ": 0, "BJ": 0},
            "files": recs0,
            "staged_export_log": {
                "relative_path": "export_log.csv",
                "bytes": len(log_bytes),
                "sha256": log_sha,
            },
            "source_verification": "partial",
            "source_verification_evidence": {"level": "partial", "passes": []},
            "committed_bytes": len(log_bytes) + len(data_1m) + len(data_daily),
            "quota": {"SH": 1, "SZ": 0, "BJ": 0},
            "failures": [
                {
                    "stock_code": code0,
                    "market": "SH",
                    "universe_idx": 0,
                    "reason": "fetch_missing_file",
                    "attempts": 2,
                }
            ],
            "batches": [],
            "inflight_rollbacks": {},
        }
        _put_source_file(stg_path, rel_1m, b"damaged-for-tier3")
        _put_source_file(stg_path, rel_daily, data_daily)
        _put_source_file(stg_path, part_1m, b"residual-part")
        _write_valid_marker_json(stg_fd, code0, 0, rel_1m, rel_daily)
        _write_resume_state(stg_fd, stg_path, manifest=m_overlap, export_log_bytes=log_bytes)

        real_parent_fd_under = qmt_fsroot.parent_fd_under
        real_close = os.close
        target_part_pfds: set[int] = set()
        reconciled_seen = False

        def spy_parent_fd_under(root_fd_, rel_):
            pfd, leaf = real_parent_fd_under(root_fd_, rel_)
            # Mark pfd for parts[0] once target_1m has been removed by Tier 3 target sync
            if rel_ == part_1m and not (stg_path / rel_1m).exists():
                target_part_pfds.add(pfd)
            return pfd, leaf

        def fail_close_on_part_pfd(fd_):
            if fd_ in target_part_pfds:
                target_part_pfds.remove(fd_)
                real_close(fd_)
                raise OSError(errno.EIO, "injected os.close EIO during .part cleanup")
            return real_close(fd_)

        real_commit = qmt_fetch_run.qmt_manifest.commit_stock

        def track_reconcile_commit(*args, **kwargs):
            nonlocal reconciled_seen
            res = real_commit(*args, **kwargs)
            if res.get("failures") == [] and res.get("batches"):
                reconciled_seen = True
            return res

        with monkeypatch.context() as mc:
            mc.setattr(qmt_fsroot, "parent_fd_under", spy_parent_fd_under)
            mc.setattr(os, "close", fail_close_on_part_pfd)
            mc.setattr(qmt_fetch_run.qmt_manifest, "commit_stock", track_reconcile_commit)
            rep = qmt_fetch_run.run_fetch(
                src_fd,
                stg_fd,
                lock_fd=lock_fd,
                stg_abs_path=norm_stg,
                seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT,
                quota={"SH": 1, "SZ": 0, "BJ": 0},
                src_abs_path=norm_src,
            )

        assert reconciled_seen is True
        assert rep.status == "os_error"
        assert rep.exit_code == 1
        assert rep.manifest is not None
        assert rep.manifest["failures"] == []
        assert rep.manifest["batches"] == [
            {
                "seed": seed,
                "quota": {"SH": 1, "SZ": 0, "BJ": 0},
                "added": [code0],
                "reconciled": True,
            }
        ]
        disk_m, _ = qmt_fetch_run._read_manifest_with_digest(stg_fd)
        assert rep.manifest == disk_m
        assert (stg_path / qmt_fetch.INFLIGHT).is_file()
    finally:
        os.close(lock_fd)


def test_tier2_keyboard_interrupt_during_initial_verify_closes_opened_fds(
    roots, monkeypatch
):
    import qmt_fetch_run

    src_fd, stg_fd, src_path, stg_path = roots
    norm_stg = qmt_fsroot.normalize_abs_path(str(stg_path))
    norm_src = qmt_fsroot.normalize_abs_path(str(src_path))
    seed = "s4b-prepr-f3"

    lock_fd = _setup_claimed_staging(stg_fd, stg_path, seed=seed)
    try:
        code0 = "600000.SH"
        rel_1m = f"1分钟K线_前复权/sub1m/{code0}_浦发_1分钟K线_前复权.csv"
        rel_daily = f"日K线_前复权/subd/{code0}_浦发_日K线_前复权.csv"
        data_1m = b"f3-1m-data" * 4
        data_daily = b"f3-daily-data" * 4
        log_bytes = _make_export_log_for_codes([code0])
        log_sha = hashlib.sha256(log_bytes).hexdigest()
        _put_source_file(src_path, "export_log.csv", log_bytes)
        _put_source_file(src_path, rel_1m, data_1m)
        _put_source_file(src_path, rel_daily, data_daily)
        _put_source_file(stg_path, rel_1m, data_1m)
        _put_source_file(stg_path, rel_daily, data_daily)
        _write_valid_marker_json(stg_fd, code0, 0, rel_1m, rel_daily)

        recs0, pool0 = _make_tracked_manifest_entry(
            code0, "SH", 0, rel_1m, data_1m, rel_daily, data_daily
        )
        m_t2 = {
            "manifest_version": MANIFEST_VERSION,
            "seed": seed,
            "source_snapshot": {
                "export_log_sha256": log_sha,
                "universe": {"SH": [code0], "SZ": [], "BJ": []},
            },
            "source_mount": dict(_DEFAULT_SOURCE_MOUNT),
            "pool_order": {"SH": [pool0], "SZ": [], "BJ": []},
            "cursor": {"SH": 1, "SZ": 0, "BJ": 0},
            "files": recs0,
            "staged_export_log": {
                "relative_path": "export_log.csv",
                "bytes": len(log_bytes),
                "sha256": log_sha,
            },
            "source_verification": "partial",
            "source_verification_evidence": {"level": "partial", "passes": []},
            "committed_bytes": len(log_bytes) + len(data_1m) + len(data_daily),
            "failures": [],
            "batches": [],
            "inflight_rollbacks": {},
        }
        _write_resume_state(stg_fd, stg_path, manifest=m_t2, export_log_bytes=log_bytes)

        tier2_dir_fds: list[int] = []
        tier2_file_fds: list[int] = []
        closed_fds: list[int] = []

        real_walk = qmt_fetch_run._walk_parent_chain_for_recovery
        real_open_probe = qmt_fsroot.open_regular_probe
        real_stream_verify = qmt_fetch_run._stream_verify_open_fd
        real_close = os.close

        def spy_walk(root_fd_, rel_):
            chain, leaf, complete = real_walk(root_fd_, rel_)
            if rel_ in (rel_1m, rel_daily):
                tier2_dir_fds.extend(chain[1:])
            return chain, leaf, complete

        def spy_open_probe(pfd_, leaf_, **kw):
            fd, st = real_open_probe(pfd_, leaf_, **kw)
            if leaf_ in (os.path.basename(rel_1m), os.path.basename(rel_daily)):
                tier2_file_fds.append(fd)
            return fd, st

        def spy_close(fd_):
            closed_fds.append(fd_)
            return real_close(fd_)

        def interrupt_on_second_target(fd_, rel_, *, expected_bytes, expected_sha256):
            if rel_ == rel_daily:
                raise KeyboardInterrupt("simulated Ctrl-C during target 2 initial verify")
            return real_stream_verify(
                fd_,
                rel_,
                expected_bytes=expected_bytes,
                expected_sha256=expected_sha256,
            )

        with monkeypatch.context() as mc:
            mc.setattr(qmt_fetch_run, "_walk_parent_chain_for_recovery", spy_walk)
            mc.setattr(qmt_fsroot, "open_regular_probe", spy_open_probe)
            mc.setattr(qmt_fetch_run, "_stream_verify_open_fd", interrupt_on_second_target)
            mc.setattr(os, "close", spy_close)
            with pytest.raises(KeyboardInterrupt):
                qmt_fetch_run.run_fetch(
                    src_fd,
                    stg_fd,
                    lock_fd=lock_fd,
                    stg_abs_path=norm_stg,
                    seed=seed,
                    source_mount=_DEFAULT_SOURCE_MOUNT,
                    quota={"SH": 1, "SZ": 0, "BJ": 0},
                    src_abs_path=norm_src,
                )

        # Every Tier 2 dir & file fd opened before KeyboardInterrupt MUST be closed
        assert len(tier2_dir_fds) == 4  # 2 levels x 2 targets
        assert len(tier2_file_fds) == 2
        for fd in (*tier2_dir_fds, *tier2_file_fds):
            assert fd in closed_fds
            with pytest.raises(OSError):
                os.fstat(fd)

        # Caller-owned fds MUST remain open & valid
        for caller_fd in (stg_fd, src_fd, lock_fd):
            assert caller_fd not in closed_fds
            os.fstat(caller_fd)
    finally:
        os.close(lock_fd)



# ── S5 / D-S5-3: Pre-Recovery & Final Source Verification, 3-Tier Grading,
#              v2 Cleanup & Private CLI Escape Helper ───────────


def _ro_statvfs_result():
    class _Vfs:
        f_flag = getattr(os, "ST_RDONLY", 1)

    return _Vfs()


def _make_probe_env(
    src_path,
    *,
    device: str = "//u@host/share",
    mountpoint=None,
    fstype: str = "smbfs",
    gmt_token: str | None = None,
    mount_id: int | None = None,
):
    import qmt_source_boundary

    mp_path = src_path if mountpoint is None else mountpoint
    mp_norm = qmt_fsroot.normalize_abs_path(str(mp_path))
    st_mp = os.stat(mp_norm)
    dev_pair = (os.major(st_mp.st_dev), os.minor(st_mp.st_dev))
    opts = ("ro",) + ((f"snapshot={gmt_token}",) if gmt_token is not None else ())
    entry = qmt_source_boundary.MountEntry(
        device=device,
        mountpoint=mp_norm,
        fstype=fstype,
        options=opts,
        gmt_token=gmt_token,
        dev_id=dev_pair if mount_id is not None else None,
        mount_id=mount_id,
        fs_root="/" if mount_id is not None else None,
    )

    def mount_table_reader():
        return [entry]

    def fd_mount_id_reader(fd: int):
        return mount_id

    def fstatvfs_fn(fd: int):
        return _ro_statvfs_result()

    return mount_table_reader, fd_mount_id_reader, fstatvfs_fn


def _issue_probe_proof(
    src_path,
    stg_fd: int,
    stg_path,
    *,
    mode: str = "baseline",
    manifest: dict | None = None,
    device: str = "//u@host/share",
    mountpoint=None,
    gmt_token: str | None = None,
    mount_id: int | None = None,
):
    import qmt_source_boundary

    norm_src = qmt_fsroot.normalize_abs_path(str(src_path))
    norm_stg = qmt_fsroot.normalize_abs_path(str(stg_path))
    mtr, m_reader, vfs_fn = _make_probe_env(
        src_path,
        device=device,
        mountpoint=mountpoint,
        gmt_token=gmt_token,
        mount_id=mount_id,
    )
    admitted_fd, identity, proof = qmt_source_boundary._verify_source_boundary_with_probes(
        norm_src,
        stg_fd=stg_fd,
        stg_abs_path=norm_stg,
        mode=mode,
        manifest=manifest,
        snapshot_gmt_token=gmt_token if mode == "baseline" or gmt_token else None,
        mount_table_reader=mtr,
        fd_mount_id_reader=m_reader,
        fstatvfs_fn=vfs_fn,
    )
    os.close(admitted_fd)
    return identity, proof, m_reader


def _issue_system_proof(
    monkeypatch,
    src_path,
    stg_fd: int,
    stg_path,
    *,
    mode: str = "baseline",
    manifest: dict | None = None,
    device: str = "//u@host/share",
    mountpoint=None,
    gmt_token: str | None = None,
):
    import qmt_source_boundary

    norm_src = qmt_fsroot.normalize_abs_path(str(src_path))
    norm_stg = qmt_fsroot.normalize_abs_path(str(stg_path))
    mp_norm = qmt_fsroot.normalize_abs_path(str(src_path if mountpoint is None else mountpoint))
    st_mp = os.stat(mp_norm)
    opts = ("ro",) + ((f"snapshot={gmt_token}",) if gmt_token is not None else ())
    real_fstatvfs = os.fstatvfs
    real_mount_id = qmt_source_boundary.default_fd_mount_id_reader(stg_fd)
    entry = qmt_source_boundary.MountEntry(
        device=device,
        mountpoint=mp_norm,
        fstype="smbfs",
        options=opts,
        gmt_token=gmt_token,
        dev_id=(os.major(st_mp.st_dev), os.minor(st_mp.st_dev)) if real_mount_id is not None else None,
        mount_id=real_mount_id,
        fs_root="/" if real_mount_id is not None else None,
    )
    with monkeypatch.context() as mc:
        mc.setattr(qmt_source_boundary, "_default_mount_table_reader", lambda: [entry])
        mc.setattr(os, "fstatvfs", lambda fd_: _ro_statvfs_result() if fd_ != stg_fd else real_fstatvfs(fd_))
        admitted_fd, identity, proof = qmt_source_boundary.verify_source_boundary(
            norm_src,
            stg_fd=stg_fd,
            stg_abs_path=norm_stg,
            mode=mode,
            manifest=manifest,
            snapshot_gmt_token=gmt_token,
        )
    os.close(admitted_fd)
    return identity, proof


def _make_complete_v2_stock_tree(src_path, *, seed: str = "s5-seed", codes=("600000.SH",)):
    log_bytes = _make_export_log_for_codes(list(codes))
    _put_source_file(src_path, "export_log.csv", log_bytes)
    payloads: dict[str, tuple[str, bytes, str, bytes]] = {}
    for i, code in enumerate(codes):
        r1m = f"1分钟K线_前复权/{code}_股{i}_1分钟K线_前复权.csv"
        rd = f"日K线_前复权/{code}_股{i}_日K线_前复权.csv"
        b1m = f"1m-payload-{code}-{i}".encode() * 4
        bd = f"daily-payload-{code}-{i}".encode() * 4
        payloads[code] = (r1m, b1m, rd, bd)
        _put_source_file(src_path, r1m, b1m)
        _put_source_file(src_path, rd, bd)
    return log_bytes, payloads


def test_v1_and_missing_committed_bytes_v2_dual_layer_rejection(roots, monkeypatch):
    import qmt_fetch_run
    import qmt_manifest

    src_fd, stg_fd, src_path, stg_path = roots
    norm_stg = qmt_fsroot.normalize_abs_path(str(stg_path))
    norm_src = qmt_fsroot.normalize_abs_path(str(src_path))
    seed = "s5-v2-reject"
    log_bytes, _ = _make_complete_v2_stock_tree(src_path, seed=seed)
    lock_fd = _setup_claimed_staging(stg_fd, stg_path, seed=seed)
    try:
        m_v1, _ = _seed_manifest()
        m_v1["seed"] = seed
        m_v1["manifest_version"] = 1
        m_v1["source_snapshot"]["export_log_sha256"] = hashlib.sha256(log_bytes).hexdigest()
        m_v1["staged_export_log"] = {
            "relative_path": "export_log.csv",
            "bytes": len(log_bytes),
            "sha256": hashlib.sha256(log_bytes).hexdigest(),
        }
        m_v1["committed_bytes"] = len(log_bytes)
        (stg_path / "export_log.csv").write_bytes(log_bytes)
        (stg_path / INFLIGHT).write_text("{}", encoding="utf-8")

        m_v2_missing_cb = copy.deepcopy(m_v1)
        m_v2_missing_cb["manifest_version"] = MANIFEST_VERSION
        del m_v2_missing_cb["committed_bytes"]

        for bad_m, expected_exc, expected_fc in (
            (m_v1, qmt_manifest.ManifestVersionError, "manifest_version_mismatch"),
            (m_v2_missing_cb, qmt_manifest.ManifestInvalidError, "manifest_invalid"),
        ):
            atomic_write_json(stg_fd, MANIFEST_NAME, bad_m, full_sync=False)
            with pytest.raises(expected_exc):
                begin_run(stg_fd)

            before = _snapshot_tree(stg_path)
            writes = []

            def forbid_write(*args, **kwargs):
                writes.append("called")
                raise AssertionError("zero writes/deletes permitted")

            with monkeypatch.context() as mc:
                mc.setattr(os, "unlink", forbid_write)
                mc.setattr(qmt_manifest, "commit_stock", forbid_write)
                mc.setattr(qmt_manifest, "commit_final", forbid_write)
                rep = qmt_fetch_run.run_fetch(
                    src_fd,
                    stg_fd,
                    lock_fd=lock_fd,
                    stg_abs_path=norm_stg,
                    seed=seed,
                    source_mount=_DEFAULT_SOURCE_MOUNT,
                    src_abs_path=norm_src,
                )
            assert rep.status == "startup_rejected"
            assert rep.failure_code == expected_fc
            assert rep.exit_code == 1
            assert rep.manifest is None
            assert writes == []
            assert _snapshot_tree(stg_path) == before
    finally:
        os.close(lock_fd)


def test_tier_a_and_b_snapshot_full_mount_proof_binding_and_skip_mutual_exclusion(
    roots, tmp_path, monkeypatch
):
    import qmt_fetch_run
    import qmt_manifest
    import qmt_source_boundary

    src_fd, stg_fd, src_path, stg_path = roots
    norm_stg = qmt_fsroot.normalize_abs_path(str(stg_path))
    norm_src = qmt_fsroot.normalize_abs_path(str(src_path))
    seed = "s5-tier-ab"
    tok = "@GMT-2026.12.01-12.00.00"
    tok2 = "@GMT-2026.12.01-13.00.00"
    log_bytes, _ = _make_complete_v2_stock_tree(src_path, seed=seed)

    # Secondary share root for cross-share / wrong-fd tests
    share_b = tmp_path / "src_b"
    share_b.mkdir()
    _put_source_file(share_b, "export_log.csv", log_bytes)
    src_b_fd = open_root(str(share_b))

    lock_fd = _setup_claimed_staging(stg_fd, stg_path, seed=seed)
    try:
        # Prepare a valid probe proof (system_verified=False) and a system proof (system_verified=True)
        ident_probe_snap, proof_probe_snap, _ = _issue_probe_proof(
            src_path, stg_fd, stg_path, device="//u@host/share_a", gmt_token=tok
        )
        ident_probe_plain, proof_probe_plain, _ = _issue_probe_proof(
            src_path, stg_fd, stg_path, device="//u@host/share_a", gmt_token=None
        )
        ident_sys_snap, proof_sys_snap = _issue_system_proof(
            monkeypatch, src_path, stg_fd, stg_path, device="//u@host/share_a", gmt_token=tok
        )
        ident_sys_plain, proof_sys_plain = _issue_system_proof(
            monkeypatch, src_path, stg_fd, stg_path, device="//u@host/share_a", gmt_token=None
        )
        ident_b_snap, proof_b_snap, _ = _issue_probe_proof(
            share_b, stg_fd, stg_path, device="//u@host/share_b", gmt_token=tok
        )

        # Tier A: pre-begin_run rejections must never call begin_run or write disk
        begin_calls = 0
        real_begin = qmt_manifest.begin_run

        def forbid_begin(*args, **kwargs):
            nonlocal begin_calls
            begin_calls += 1
            raise AssertionError("Tier A must reject before begin_run")

        mount_a = ident_sys_plain.as_manifest_source_mount()
        mount_a_snap = ident_sys_snap.as_manifest_source_mount()

        with monkeypatch.context() as mc:
            mc.setattr(qmt_manifest, "begin_run", forbid_begin)

            # 1. Credential flags without mount_proof -> ValueError
            with pytest.raises(ValueError):
                qmt_fetch_run.run_fetch(
                    src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
                    source_mount=mount_a_snap, snapshot_gmt_token=tok, mount_proof=None,
                    src_abs_path=norm_src,
                )
            with pytest.raises(ValueError):
                qmt_fetch_run.run_fetch(
                    src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
                    source_mount=mount_a, confirm_no_export_window=True, mount_proof=None,
                    src_abs_path=norm_src,
                )

            # 2. Mutual exclusion: snapshot + confirm, skip_existing_verify + either
            with pytest.raises(ValueError):
                qmt_fetch_run.run_fetch(
                    src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
                    source_mount=mount_a_snap, snapshot_gmt_token=tok,
                    confirm_no_export_window=True, mount_proof=proof_sys_snap,
                    src_abs_path=norm_src,
                )
            with pytest.raises(ValueError):
                qmt_fetch_run.run_fetch(
                    src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
                    source_mount=mount_a_snap, snapshot_gmt_token=tok,
                    skip_existing_verify=True, mount_proof=proof_sys_snap,
                    src_abs_path=norm_src,
                )
            with pytest.raises(ValueError):
                qmt_fetch_run.run_fetch(
                    src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
                    source_mount=mount_a, confirm_no_export_window=True,
                    skip_existing_verify=True, mount_proof=proof_sys_plain,
                    src_abs_path=norm_src,
                )

            # 3. source_mount.gmt_token mismatch regardless of expected_mode (including None)
            m_bad_tok = dict(mount_a)
            m_bad_tok["gmt_token"] = tok2
            for mode_arg in (None, "baseline", "comparison"):
                with pytest.raises(ValueError):
                    qmt_fetch_run.run_fetch(
                        src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
                        source_mount=m_bad_tok, snapshot_gmt_token=tok,
                        mount_proof=proof_sys_snap, expected_mode=mode_arg,
                        src_abs_path=norm_src,
                    )
            # Baseline asymmetry: source_mount has gmt_token but snapshot_gmt_token is None
            with pytest.raises(ValueError):
                qmt_fetch_run.run_fetch(
                    src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
                    source_mount=mount_a_snap, snapshot_gmt_token=None,
                    mount_proof=proof_sys_snap, expected_mode="baseline",
                    src_abs_path=norm_src,
                )

            # 4. Synthetic test proof passed to public run_fetch (even with snapshot_gmt_token=None!)
            with pytest.raises(ValueError):
                qmt_fetch_run.run_fetch(
                    src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
                    source_mount=mount_a, snapshot_gmt_token=None,
                    mount_proof=proof_probe_plain, src_abs_path=norm_src,
                )
            with pytest.raises(ValueError):
                qmt_fetch_run.run_fetch(
                    src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
                    source_mount=mount_a_snap, snapshot_gmt_token=tok,
                    mount_proof=proof_probe_snap, src_abs_path=norm_src,
                )

            # 5. Forged proof, wrong src_fd, cross-share proof, non-snapshot proof for snapshot
            with pytest.raises(ValueError):
                qmt_source_boundary.SourceMountProof()
            with pytest.raises(ValueError):
                qmt_fetch_run.run_fetch(
                    src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
                    source_mount=mount_a, mount_proof="forged-proof",  # type: ignore[arg-type]
                    src_abs_path=norm_src,
                )
            with pytest.raises(ValueError):
                qmt_fetch_run.run_fetch(
                    src_b_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
                    source_mount=mount_a_snap, snapshot_gmt_token=tok,
                    mount_proof=proof_sys_snap, src_abs_path=norm_src,
                )
            with pytest.raises(ValueError):
                qmt_fetch_run._run_fetch_for_test(
                    src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
                    source_mount=mount_a, mount_proof=proof_b_snap,
                    src_abs_path=norm_src,
                )
            with pytest.raises(ValueError):
                qmt_fetch_run.run_fetch(
                    src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
                    source_mount=mount_a_snap, snapshot_gmt_token=tok,
                    mount_proof=proof_sys_plain, src_abs_path=norm_src,
                )
            # Invalid gmt_token in source_mount (None or malformed)
            for bad_sm_tok in (None, "bad-token"):
                m_inv_tok = dict(mount_a)
                m_inv_tok["gmt_token"] = bad_sm_tok
                with pytest.raises((TypeError, ValueError)):
                    qmt_fetch_run.run_fetch(
                        src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
                        source_mount=m_inv_tok, src_abs_path=norm_src,
                    )
        assert begin_calls == 0

        # 6. MountProbeUnavailableError during _verify_startup_mount_proof -> boundary_lost / mount_table_unavailable
        def fail_probe(fd_):
            raise qmt_source_boundary.MountProbeUnavailableError("fdinfo missing")

        rep_probe_tier_a = qmt_fetch_run._run_fetch_for_test(
            src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
            source_mount=mount_a, mount_proof=None, src_abs_path=norm_src,
            _fd_mount_id_reader=fail_probe,
        )
        assert rep_probe_tier_a.status == "boundary_lost"
        assert rep_probe_tier_a.failure_code == "mount_table_unavailable"
        assert rep_probe_tier_a.manifest is None

        # Tier B bootstrap asymmetry (expected_mode=None): source_mount has gmt_token while snapshot_gmt_token=None
        before_boot = _snapshot_tree(stg_path)
        rep_boot_asym = qmt_fetch_run.run_fetch(
            src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
            source_mount=mount_a_snap, snapshot_gmt_token=None,
            mount_proof=proof_sys_snap, expected_mode=None,
            src_abs_path=norm_src,
        )
        assert rep_boot_asym.status == "startup_rejected"
        assert rep_boot_asym.failure_code == "snapshot_token_mismatch"
        assert rep_boot_asym.manifest is None
        assert _snapshot_tree(stg_path) == before_boot

        # Tier B frozen-snapshot resume binding
        # Bootstrap a valid snapshot manifest for share_b first
        mount_b_snap = ident_b_snap.as_manifest_source_mount()
        rep_boot_b = qmt_fetch_run._run_fetch_for_test(
            src_b_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
            source_mount=mount_b_snap, snapshot_gmt_token=tok,
            mount_proof=proof_b_snap, quota={"SH": 1, "SZ": 0, "BJ": 0},
            src_abs_path=qmt_fsroot.normalize_abs_path(str(share_b)),
        )
        assert rep_boot_b.status == "completed"
        assert rep_boot_b.manifest["source_verification"] == "snapshot"
        assert rep_boot_b.manifest["source_snapshot"]["gmt_token"] == tok
        assert rep_boot_b.manifest["source_mount"]["gmt_token"] == tok

        # Plant .inflight.json to ensure Tier B rejects BEFORE any recovery/deletion
        (stg_path / INFLIGHT).write_text('{"corrupt": 1}', encoding="utf-8")
        before_res = _snapshot_tree(stg_path)

        # (a) Missing mount_proof even with snapshot_gmt_token=None on frozen snapshot -> snapshot_token_mismatch
        rep_no_proof = qmt_fetch_run.run_fetch(
            src_b_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
            source_mount=mount_b_snap, snapshot_gmt_token=None, mount_proof=None,
            src_abs_path=qmt_fsroot.normalize_abs_path(str(share_b)),
        )
        assert rep_no_proof.status == "startup_rejected"
        assert rep_no_proof.failure_code == "snapshot_token_mismatch"
        assert _snapshot_tree(stg_path) == before_res

        # (b) Cross-share real/test proof + source_mount A on frozen share B (even with same token) -> mount_identity_mismatch
        rep_cross = qmt_fetch_run._run_fetch_for_test(
            src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
            source_mount=mount_a_snap, snapshot_gmt_token=tok, mount_proof=proof_probe_snap,
            src_abs_path=norm_src,
        )
        assert rep_cross.status == "startup_rejected"
        assert rep_cross.failure_code == "mount_identity_mismatch"
        assert _snapshot_tree(stg_path) == before_res

        # (c) Missing/mismatched source_mount.gmt_token on frozen snapshot -> snapshot_token_mismatch
        mount_b_notok = ident_b_snap.as_manifest_source_mount()
        del mount_b_notok["gmt_token"]
        _, proof_b_plain, _ = _issue_probe_proof(
            share_b, stg_fd, stg_path, device="//u@host/share_b", gmt_token=None
        )
        rep_missing_sm_tok = qmt_fetch_run._run_fetch_for_test(
            src_b_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
            source_mount=mount_b_notok, snapshot_gmt_token=None, mount_proof=proof_b_plain,
            src_abs_path=qmt_fsroot.normalize_abs_path(str(share_b)),
        )
        assert rep_missing_sm_tok.status == "startup_rejected"
        assert rep_missing_sm_tok.failure_code == "snapshot_token_mismatch"
        assert _snapshot_tree(stg_path) == before_res

        # (d) Proof for share_b WITHOUT gmt_token while source_mount has tok -> snapshot_token_mismatch
        rep_proof_notok = qmt_fetch_run._run_fetch_for_test(
            src_b_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
            source_mount=mount_b_snap, snapshot_gmt_token=None, mount_proof=proof_b_plain,
            src_abs_path=qmt_fsroot.normalize_abs_path(str(share_b)),
        )
        assert rep_proof_notok.status == "startup_rejected"
        assert rep_proof_notok.failure_code == "snapshot_token_mismatch"
        assert _snapshot_tree(stg_path) == before_res

        # (e) expected_mode / expected_manifest_digest mismatch -> manifest_state_changed
        rep_mode_chg = qmt_fetch_run._run_fetch_for_test(
            src_b_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
            source_mount=mount_b_snap, snapshot_gmt_token=tok, mount_proof=proof_b_snap,
            expected_mode="baseline",
            src_abs_path=qmt_fsroot.normalize_abs_path(str(share_b)),
        )
        assert rep_mode_chg.status == "startup_rejected"
        assert rep_mode_chg.failure_code == "manifest_state_changed"
        assert _snapshot_tree(stg_path) == before_res

        rep_dig_chg = qmt_fetch_run._run_fetch_for_test(
            src_b_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
            source_mount=mount_b_snap, snapshot_gmt_token=tok, mount_proof=proof_b_snap,
            expected_mode="comparison", expected_manifest_digest="0" * 64,
            src_abs_path=qmt_fsroot.normalize_abs_path(str(share_b)),
        )
        assert rep_dig_chg.status == "startup_rejected"
        assert rep_dig_chg.failure_code == "manifest_state_changed"
        assert _snapshot_tree(stg_path) == before_res
    finally:
        os.close(src_b_fd)
        os.close(lock_fd)


def test_validate_resume_manifest_read_only_rejects_bad_extensions_and_recovery_state():
    import qmt_fetch_run
    import qmt_manifest

    assert "validate_resume_manifest_read_only" in qmt_fetch_run.__all__
    assert "_run_fetch_for_test" not in qmt_fetch_run.__all__
    assert "_record_admitted_source_escape" not in qmt_fetch_run.__all__

    valid_m, _ = _seed_manifest(universe_sh=("600000.SH", "600001.SH"))
    qmt_fetch_run.validate_resume_manifest_read_only(valid_m)

    # Bad extension fields, duplicate universe, v1, missing committed_bytes, asymmetric gmt_token
    bad_batches = copy.deepcopy(valid_m)
    bad_batches["batches"] = {}
    with pytest.raises(qmt_manifest.ManifestInvalidError):
        qmt_fetch_run.validate_resume_manifest_read_only(bad_batches)

    bad_failures = copy.deepcopy(valid_m)
    bad_failures["failures"] = [
        {"stock_code": "600000.SH", "market": "SH", "universe_idx": 0, "attempts": 1},
        {"stock_code": "600000.SH", "market": "SH", "universe_idx": 0, "attempts": 2},
    ]
    with pytest.raises(qmt_manifest.ManifestInvalidError):
        qmt_fetch_run.validate_resume_manifest_read_only(bad_failures)

    bad_rb = copy.deepcopy(valid_m)
    bad_rb["inflight_rollbacks"] = {"SH:0": -1}
    with pytest.raises(qmt_manifest.ManifestInvalidError):
        qmt_fetch_run.validate_resume_manifest_read_only(bad_rb)

    bad_rec = copy.deepcopy(valid_m)
    bad_rec["inflight_rollbacks"] = {"SH:1": 1}
    bad_rec["inflight_recovery_state"] = {
        "marker_digest": "a" * 64,
        "phase": "refunded",
        "tier": 1,  # invalid for refunded
        "pre_refund_cursor": 0,
        "code": "600001.SH",
        "market": "SH",
        "universe_idx": 1,
    }
    with pytest.raises(qmt_manifest.ManifestInvalidError):
        qmt_fetch_run.validate_resume_manifest_read_only(bad_rec)

    bad_v1 = copy.deepcopy(valid_m)
    bad_v1["manifest_version"] = 1
    with pytest.raises(qmt_manifest.ManifestVersionError):
        qmt_fetch_run.validate_resume_manifest_read_only(bad_v1)

    bad_nocb = copy.deepcopy(valid_m)
    del bad_nocb["committed_bytes"]
    with pytest.raises(qmt_manifest.ManifestInvalidError):
        qmt_fetch_run.validate_resume_manifest_read_only(bad_nocb)

    bad_asym = copy.deepcopy(valid_m)
    bad_asym["source_snapshot"]["gmt_token"] = "@GMT-2026.12.01-12.00.00"
    with pytest.raises(qmt_manifest.ManifestInvalidError):
        qmt_fetch_run.validate_resume_manifest_read_only(bad_asym)


def test_run_fetch_device_validation_never_echoes_credentials(roots):
    import qmt_fetch_run

    src_fd, stg_fd, src_path, stg_path = roots
    norm_stg = qmt_fsroot.normalize_abs_path(str(stg_path))
    norm_src = qmt_fsroot.normalize_abs_path(str(src_path))
    seed = "s5-no-echo"

    for bad_device, expected_exc_type in (
        ("//u:secret@h/s", ValueError),
        ("//DOMAIN;u:secret@h/s", ValueError),
        ("smb://u:secret@h/s", ValueError),
        (r"\\u:secret@h\s", ValueError),
        (12345, TypeError),
        (None, TypeError),
    ):
        sm = {
            "fstype": "smbfs",
            "device": bad_device,
            "source_root_relative": "",
        }
        with pytest.raises(expected_exc_type) as exc_info:
            qmt_fetch_run.run_fetch(
                src_fd,
                stg_fd,
                lock_fd=0,
                stg_abs_path=norm_stg,
                seed=seed,
                source_mount=sm,
                src_abs_path=norm_src,
            )
        exc = exc_info.value
        diag = qmt_fetch_run._collect_exception_diagnostics(exc)
        assert "secret" not in str(exc)
        assert "secret" not in repr(exc)
        assert "secret" not in repr(exc.args)
        assert exc.__cause__ is None
        assert exc.__context__ is None
        assert "secret" not in diag.error_message
        assert all("secret" not in n for n in diag.notes)
        if isinstance(bad_device, str):
            assert bad_device not in str(exc)
        assert list(stg_path.iterdir()) == []


def test_bootstrap_export_log_sha256_mismatch_and_universe_vs_schema_error(
    roots, monkeypatch
):
    import qmt_fetch_run
    import qmt_ingest
    import qmt_normalize
    import qmt_pool

    src_fd, stg_fd, src_path, stg_path = roots
    norm_stg = qmt_fsroot.normalize_abs_path(str(stg_path))
    norm_src = qmt_fsroot.normalize_abs_path(str(src_path))
    seed = "s5-boot-errs"
    log_bytes, _ = _make_complete_v2_stock_tree(src_path, seed=seed)
    lock_fd = _setup_claimed_staging(stg_fd, stg_path, seed=seed)

    def _clean_boot():
        for name in (MANIFEST_NAME, "export_log.csv", "export_log.csv.part"):
            p = stg_path / name
            if p.exists() or p.is_symlink():
                p.unlink()

    try:
        # 1. expected_export_log_sha256 mismatch before os.replace -> source_changed_mid_run / export_log_changed_mid_run
        _clean_boot()
        rep_exp = qmt_fetch_run.run_fetch(
            src_fd,
            stg_fd,
            lock_fd=lock_fd,
            stg_abs_path=norm_stg,
            seed=seed,
            source_mount=_DEFAULT_SOURCE_MOUNT,
            expected_export_log_sha256="f" * 64,
            src_abs_path=norm_src,
        )
        assert rep_exp.status == "source_changed_mid_run"
        assert rep_exp.failure_code == "export_log_changed_mid_run"
        assert rep_exp.exit_code == 1
        assert rep_exp.manifest is None
        assert not (stg_path / "export_log.csv.part").exists()
        assert not (stg_path / "export_log.csv").exists()
        assert not (stg_path / MANIFEST_NAME).exists()

        # 2. parse_export_log / prefilter QmtSchemaError -> failure_code="export_log_schema_error" (rc=2 in CLI)
        _clean_boot()
        (src_path / "export_log.csv").write_bytes(b"bad,header\n1,2\n")
        rep_schema = qmt_fetch_run.run_fetch(
            src_fd,
            stg_fd,
            lock_fd=lock_fd,
            stg_abs_path=norm_stg,
            seed=seed,
            source_mount=_DEFAULT_SOURCE_MOUNT,
            src_abs_path=norm_src,
        )
        assert rep_schema.status == "startup_rejected"
        assert rep_schema.failure_code == "export_log_schema_error"
        assert rep_schema.exit_code == 1
        assert rep_schema.manifest is None
        assert not (stg_path / MANIFEST_NAME).exists()

        # Also prefilter raising QmtSchemaError -> export_log_schema_error
        _clean_boot()
        (src_path / "export_log.csv").write_bytes(log_bytes)

        def fail_prefilter(_entries):
            raise qmt_normalize.QmtSchemaError("prefilter schema error")

        with monkeypatch.context() as mc:
            mc.setattr(qmt_pool, "prefilter", fail_prefilter)
            rep_pref = qmt_fetch_run.run_fetch(
                src_fd,
                stg_fd,
                lock_fd=lock_fd,
                stg_abs_path=norm_stg,
                seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT,
                src_abs_path=norm_src,
            )
        assert rep_pref.status == "startup_rejected"
        assert rep_pref.failure_code == "export_log_schema_error"

        # 3. freeze_universe failure -> failure_code="bootstrap_universe_invalid" (rc=1 in CLI)
        _clean_boot()

        def fail_freeze(codes, *, seed):
            raise ValueError("empty frozen universe")

        with monkeypatch.context() as mc:
            mc.setattr(qmt_pool, "freeze_universe", fail_freeze)
            rep_univ = qmt_fetch_run.run_fetch(
                src_fd,
                stg_fd,
                lock_fd=lock_fd,
                stg_abs_path=norm_stg,
                seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT,
                src_abs_path=norm_src,
            )
        assert rep_univ.status == "startup_rejected"
        assert rep_univ.failure_code == "bootstrap_universe_invalid"
        assert rep_univ.exit_code == 1
        assert rep_univ.manifest is None
        assert not (stg_path / MANIFEST_NAME).exists()

        # 4. Bootstrap max_bytes exhaustion -> zero manifest, status="max_bytes"
        _clean_boot()
        rep_mb = qmt_fetch_run.run_fetch(
            src_fd,
            stg_fd,
            lock_fd=lock_fd,
            stg_abs_path=norm_stg,
            seed=seed,
            source_mount=_DEFAULT_SOURCE_MOUNT,
            max_bytes=5,
            src_abs_path=norm_src,
        )
        assert rep_mb.status == "max_bytes"
        assert rep_mb.exit_code == 1
        assert rep_mb.manifest is None
        assert not (stg_path / MANIFEST_NAME).exists()
        assert not (stg_path / "export_log.csv.part").exists()

        # 5. Bootstrap copy_one MountProbeUnavailableError / SourceMountCrossedError / StockCopyFailed
        import qmt_source_boundary

        _clean_boot()
        with monkeypatch.context() as mc:
            mc.setattr(
                qmt_fetch,
                "copy_one",
                lambda *a, **kw: (_ for _ in ()).throw(
                    qmt_source_boundary.MountProbeUnavailableError("fdinfo lost")
                ),
            )
            rep_boot_probe = qmt_fetch_run.run_fetch(
                src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT, src_abs_path=norm_src,
            )
        assert rep_boot_probe.status == "boundary_lost"
        assert rep_boot_probe.failure_code == "mount_table_unavailable"
        assert rep_boot_probe.manifest is None

        _clean_boot()
        with monkeypatch.context() as mc:
            mc.setattr(
                qmt_fetch,
                "copy_one",
                lambda *a, **kw: (_ for _ in ()).throw(
                    qmt_source_boundary.SourceMountCrossedError("crossed on export_log")
                ),
            )
            rep_boot_cross = qmt_fetch_run.run_fetch(
                src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT, src_abs_path=norm_src,
            )
        assert rep_boot_cross.status == "boundary_lost"
        assert rep_boot_cross.failure_code == "source_mount_crossed"
        assert rep_boot_cross.manifest is None

        _clean_boot()
        (src_path / "export_log.csv").unlink()
        rep_boot_miss = qmt_fetch_run.run_fetch(
            src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
            source_mount=_DEFAULT_SOURCE_MOUNT, src_abs_path=norm_src,
        )
        assert rep_boot_miss.status == "startup_rejected"
        assert rep_boot_miss.failure_code == "source_export_log_invalid"
        assert rep_boot_miss.manifest is None
    finally:
        os.close(lock_fd)


def test_pre_recovery_source_verification_routes_vanished_failed_crossed_and_probe_unavailable(
    roots, tmp_path, monkeypatch
):
    import qmt_fetch_run
    import qmt_source_boundary

    src_fd, stg_fd, src_path, stg_path = roots
    norm_stg = qmt_fsroot.normalize_abs_path(str(stg_path))
    norm_src = qmt_fsroot.normalize_abs_path(str(src_path))
    seed = "s5-pre-rec"
    code0, code1 = "600000.SH", "600001.SH"
    log_bytes, payloads = _make_complete_v2_stock_tree(
        src_path, seed=seed, codes=(code0, code1)
    )
    rel_1m, data_1m, rel_d, data_d = payloads[code0]
    recs0, pool0 = _make_tracked_manifest_entry(code0, "SH", 0, rel_1m, data_1m, rel_d, data_d)
    log_sha = hashlib.sha256(log_bytes).hexdigest()

    base_res = {
        "manifest_version": MANIFEST_VERSION,
        "seed": seed,
        "source_snapshot": {
            "export_log_sha256": log_sha,
            "universe": {"SH": [code0, code1], "SZ": [], "BJ": []},
        },
        "source_mount": dict(_DEFAULT_SOURCE_MOUNT),
        "pool_order": {"SH": [pool0], "SZ": [], "BJ": []},
        "cursor": {"SH": 1, "SZ": 0, "BJ": 0},
        "files": recs0,
        "staged_export_log": {
            "relative_path": "export_log.csv",
            "bytes": len(log_bytes),
            "sha256": log_sha,
        },
        "source_verification": "partial",
        "source_verification_evidence": {"level": "partial", "passes": []},
        "committed_bytes": len(log_bytes) + len(data_1m) + len(data_d),
        "failures": [],
        "batches": [],
        "inflight_rollbacks": {},
    }

    lock_fd = _setup_claimed_staging(stg_fd, stg_path, seed=seed)
    try:
        def _reset_with_inflight(manifest_dict):
            _put_source_file(src_path, "export_log.csv", log_bytes)
            _put_source_file(src_path, rel_1m, data_1m)
            _put_source_file(src_path, rel_d, data_d)
            _put_source_file(stg_path, rel_1m, data_1m)
            _put_source_file(stg_path, rel_d, data_d)
            _write_valid_marker_json(stg_fd, code0, 0, rel_1m, rel_d)
            _write_resume_state(stg_fd, stg_path, manifest=manifest_dict, export_log_bytes=log_bytes)

        # Ensure _recover_inflight never runs when pre-recovery fails
        def forbid_recover(*args, **kwargs):
            raise AssertionError("_recover_inflight must not run before pre-recovery verification passes")

        # 1. source_file_vanished -> zero writes/deletes, .inflight.json preserved
        _reset_with_inflight(base_res)
        (src_path / rel_1m).unlink()
        before = _snapshot_tree(stg_path)
        with monkeypatch.context() as mc:
            mc.setattr(qmt_fetch_run, "_recover_inflight", forbid_recover)
            rep_van = qmt_fetch_run.run_fetch(
                src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT, src_abs_path=norm_src,
            )
        assert rep_van.status == "source_file_vanished"
        assert rep_van.exit_code == 1
        assert _snapshot_tree(stg_path) == before

        # 2. source_verification_failed (content drift & non-regular FIFO)
        _reset_with_inflight(base_res)
        (src_path / rel_1m).write_bytes(b"drifted-bytes" * 3)
        before = _snapshot_tree(stg_path)
        with monkeypatch.context() as mc:
            mc.setattr(qmt_fetch_run, "_recover_inflight", forbid_recover)
            rep_drift = qmt_fetch_run.run_fetch(
                src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT, src_abs_path=norm_src,
            )
        assert rep_drift.status == "source_verification_failed"
        assert rep_drift.exit_code == 1
        assert _snapshot_tree(stg_path) == before

        (src_path / rel_1m).unlink()
        os.mkfifo(src_path / rel_1m)
        with monkeypatch.context() as mc:
            mc.setattr(qmt_fetch_run, "_recover_inflight", forbid_recover)
            rep_fifo = qmt_fetch_run.run_fetch(
                src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT, src_abs_path=norm_src,
            )
        assert rep_fifo.status == "source_verification_failed"
        assert rep_fifo.exit_code == 1
        assert _snapshot_tree(stg_path) == before
        (src_path / rel_1m).unlink()

        # 3. Same-st_dev different-mount_id bind mount via open_source_confined -> source_mount_crossed
        _reset_with_inflight(base_res)
        before = _snapshot_tree(stg_path)
        src_1m_ino = os.stat(src_path / rel_1m).st_ino

        def reader_bind_mount(fd_: int):
            if os.fstat(fd_).st_ino == src_1m_ino:
                return 999
            return 100

        with monkeypatch.context() as mc:
            mc.setattr(qmt_fetch_run, "_recover_inflight", forbid_recover)
            rep_bind = qmt_fetch_run._run_fetch_for_test(
                src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT, src_abs_path=norm_src,
                _fd_mount_id_reader=reader_bind_mount,
            )
        assert rep_bind.status == "boundary_lost"
        assert rep_bind.failure_code == "source_mount_crossed"
        assert rep_bind.exit_code == 1
        assert _snapshot_tree(stg_path) == before

        # 4. MountProbeUnavailableError inside open_source_confined -> mount_table_unavailable
        def reader_probe_lost_on_file(fd_: int):
            if os.fstat(fd_).st_ino == src_1m_ino:
                raise qmt_source_boundary.MountProbeUnavailableError("fdinfo gone mid-verify")
            return 100

        with monkeypatch.context() as mc:
            mc.setattr(qmt_fetch_run, "_recover_inflight", forbid_recover)
            rep_probe_file = qmt_fetch_run._run_fetch_for_test(
                src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT, src_abs_path=norm_src,
                _fd_mount_id_reader=reader_probe_lost_on_file,
            )
        assert rep_probe_file.status == "boundary_lost"
        assert rep_probe_file.failure_code == "mount_table_unavailable"

        # 5. Outer _assert_boundary failure: MountProbeUnavailableError vs SourceMountForkedError
        real_assert_boundary = qmt_fetch_run._assert_boundary

        def fork_on_pre_rec(*a, **kw):
            # Trigger on calls after _verify_staged_export_log_no_recheck (call count)
            if fork_calls[0] >= 2:
                raise qmt_source_boundary.SourceMountForkedError("source forked")
            fork_calls[0] += 1
            return real_assert_boundary(*a, **kw)

        fork_calls = [0]
        with monkeypatch.context() as mc:
            mc.setattr(qmt_fetch_run, "_assert_boundary", fork_on_pre_rec)
            mc.setattr(qmt_fetch_run, "_recover_inflight", forbid_recover)
            rep_fork = qmt_fetch_run.run_fetch(
                src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT, src_abs_path=norm_src,
            )
        assert rep_fork.status == "boundary_lost"
        assert rep_fork.failure_code is None

        # 6. PathEscapeError preserving staging_path_escape priority on disk
        outside_src = tmp_path / "outside_prerec.csv"
        outside_src.write_bytes(data_1m)
        m_stg_fatal = copy.deepcopy(base_res)
        m_stg_fatal["stopped_reason"] = "staging_path_escape"
        m_stg_fatal["fetch_fatal_error"] = {
            "kind": "staging_path_escape",
            "relative_path": rel_d,
            "component": os.path.basename(rel_d),
            "errno": "ELOOP",
        }
        _reset_with_inflight(m_stg_fatal)
        (src_path / rel_1m).unlink()
        (src_path / rel_1m).symlink_to(outside_src)
        with monkeypatch.context() as mc:
            mc.setattr(qmt_fetch_run, "_recover_inflight", forbid_recover)
            rep_esc = qmt_fetch_run.run_fetch(
                src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT, src_abs_path=norm_src,
            )
        assert rep_esc.status == "source_path_escape"
        assert rep_esc.current_escape["relative_path"] == rel_1m
        # Stricter disk staging_path_escape fatal preserved
        assert rep_esc.fetch_fatal_error == m_stg_fatal["fetch_fatal_error"]
        assert (stg_path / INFLIGHT).exists()

        # 7. Missing staged export_log.csv -> startup_rejected / staged_export_log_invalid
        _reset_with_inflight(base_res)
        (stg_path / "export_log.csv").unlink()
        rep_stg_miss = qmt_fetch_run.run_fetch(
            src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
            source_mount=_DEFAULT_SOURCE_MOUNT, src_abs_path=norm_src,
        )
        assert rep_stg_miss.status == "startup_rejected"
        assert rep_stg_miss.failure_code == "staged_export_log_invalid"
    finally:
        os.close(lock_fd)


def test_final_three_tier_grading_and_partial_mandatory_recheck(
    roots, monkeypatch
):
    import qmt_fetch_run
    import qmt_manifest
    import qmt_source_boundary

    src_fd, stg_fd, src_path, stg_path = roots
    norm_stg = qmt_fsroot.normalize_abs_path(str(stg_path))
    norm_src = qmt_fsroot.normalize_abs_path(str(src_path))
    seed = "s5-grading"
    tok = "@GMT-2026.12.01-12.00.00"
    codes = ("600000.SH", "600001.SH")
    log_bytes, payloads = _make_complete_v2_stock_tree(src_path, seed=seed, codes=codes)
    lock_fd = _setup_claimed_staging(stg_fd, stg_path, seed=seed)

    def _wipe_stg():
        import shutil
        for item in stg_path.iterdir():
            if item.name in (".staging.lock", ".staging.lock.holder", ".staging_owner.json"):
                continue
            if item.is_dir() and not item.is_symlink():
                shutil.rmtree(item)
            else:
                item.unlink()

    try:
        # 1. snapshot grading via public run_fetch with system_verified=True proof -> 1 pass + mount_check
        ident_sys_snap, proof_sys_snap = _issue_system_proof(
            monkeypatch, src_path, stg_fd, stg_path, device="//u@host/share", gmt_token=tok
        )
        rep_snap = qmt_fetch_run.run_fetch(
            src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
            source_mount=ident_sys_snap.as_manifest_source_mount(),
            snapshot_gmt_token=tok, mount_proof=proof_sys_snap,
            quota={"SH": 10, "SZ": 0, "BJ": 0}, src_abs_path=norm_src,
        )
        assert rep_snap.status == "completed"
        assert rep_snap.exit_code == 0
        assert rep_snap.manifest["source_verification"] == "snapshot"
        ev_snap = rep_snap.manifest["source_verification_evidence"]
        assert ev_snap["level"] == "snapshot"
        assert len(ev_snap["passes"]) == 1
        assert ev_snap["passes"][0]["files_verified"] == 5
        assert ev_snap["mount_check"] == {"verified_against_mount": True, "gmt_token": tok}

        # 2. full grading -> 2 passes + passes_agree + operator_attestation
        _wipe_stg()
        ident_sys_plain, proof_sys_plain = _issue_system_proof(
            monkeypatch, src_path, stg_fd, stg_path, device="//u@host/share", gmt_token=None
        )
        rep_full = qmt_fetch_run.run_fetch(
            src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
            source_mount=ident_sys_plain.as_manifest_source_mount(),
            confirm_no_export_window=True, mount_proof=proof_sys_plain,
            quota={"SH": 10, "SZ": 0, "BJ": 0}, src_abs_path=norm_src,
        )
        assert rep_full.status == "completed"
        assert rep_full.manifest["source_verification"] == "full"
        ev_full = rep_full.manifest["source_verification_evidence"]
        assert ev_full["level"] == "full"
        assert len(ev_full["passes"]) == 2
        assert ev_full["passes_agree"] is True
        assert rep_full.manifest["operator_attestation"]["no_export_window"] is True
        assert rep_full.manifest["operator_attestation"]["recorded_at"]

        # 3. 3a-1 no-credentials partial STILL runs 1 pass and fails closed on drift/vanished after copy
        _wipe_stg()
        rel0_1m, data0_1m, _, _ = payloads[codes[0]]
        real_copy_stock = qmt_fetch.copy_stock
        copied_all = [False]

        def tamper_source_after_copy(sfd_, dfd_, slot_, *a, **kw):
            res = real_copy_stock(sfd_, dfd_, slot_, *a, **kw)
            if res[0] == "committed" and len(res[1]["files"]) == 4:
                copied_all[0] = True
                _put_source_file(src_path, rel0_1m, b"late-drifted-bytes" * 4)
            return res

        with monkeypatch.context() as mc:
            mc.setattr(qmt_fetch, "copy_stock", tamper_source_after_copy)
            rep_3a1_fail = qmt_fetch_run.run_fetch(
                src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT,
                quota={"SH": 10, "SZ": 0, "BJ": 0}, src_abs_path=norm_src,
            )
        assert copied_all[0] is True
        assert rep_3a1_fail.status == "source_verification_failed"
        assert rep_3a1_fail.exit_code == 1
        disk_m_before, _ = qmt_fetch_run._read_manifest_with_digest(stg_fd)
        assert disk_m_before["source_verification"] == "partial"

        # Restore source and run clean 3a-1 zero-worklist completion -> partial (passes=[])
        _put_source_file(src_path, rel0_1m, data0_1m)
        rep_3a1_ok = qmt_fetch_run.run_fetch(
            src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
            source_mount=_DEFAULT_SOURCE_MOUNT,
            quota={"SH": 10, "SZ": 0, "BJ": 0}, src_abs_path=norm_src,
        )
        assert rep_3a1_ok.status == "completed"
        assert rep_3a1_ok.manifest["source_verification"] == "partial"
        assert rep_3a1_ok.manifest["source_verification_evidence"] == {"level": "partial", "passes": []}

        # 4. Zero-worklist upgrade rerun: partial -> full (with mount_proof & confirm_no_export_window)
        rep_upgrade_full = qmt_fetch_run.run_fetch(
            src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
            source_mount=ident_sys_plain.as_manifest_source_mount(),
            confirm_no_export_window=True, mount_proof=proof_sys_plain,
            quota={"SH": 10, "SZ": 0, "BJ": 0}, src_abs_path=norm_src,
        )
        assert rep_upgrade_full.status == "completed"
        assert rep_upgrade_full.manifest["source_verification"] == "full"
        assert len(rep_upgrade_full.manifest["source_verification_evidence"]["passes"]) == 2

        # 5. Final outer _assert_boundary failure -> boundary_lost (failure_code=None on fork, never source_mount_crossed)
        real_assert_boundary = qmt_fetch_run._assert_boundary

        def fork_on_final_pass(*a, **kw):
            # Trigger only when called from final pass after pre-recovery & _build_source_index
            if final_gate_armed[0]:
                raise qmt_source_boundary.SourceMountForkedError("final fork")
            return real_assert_boundary(*a, **kw)

        final_gate_armed = [False]
        real_revisit = qmt_fetch_run._check_revisited_fatal_path

        def arm_after_revisit(*a, **kw):
            res = real_revisit(*a, **kw)
            final_gate_armed[0] = True
            return res

        with monkeypatch.context() as mc:
            mc.setattr(qmt_fetch_run, "_check_revisited_fatal_path", arm_after_revisit)
            mc.setattr(qmt_fetch_run, "_assert_boundary", fork_on_final_pass)
            rep_final_fork = qmt_fetch_run.run_fetch(
                src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT,
                quota={"SH": 10, "SZ": 0, "BJ": 0}, src_abs_path=norm_src,
            )
        assert rep_final_fork.status == "boundary_lost"
        assert rep_final_fork.failure_code is None

        # 6. 3b-1 stock max_bytes skips final verification -> partial (passes=[]) even with confirm_no_export_window=True
        _wipe_stg()
        stock0_bytes = len(payloads[codes[0]][1]) + len(payloads[codes[0]][3])
        rep_3b1 = qmt_fetch_run.run_fetch(
            src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
            source_mount=ident_sys_plain.as_manifest_source_mount(),
            confirm_no_export_window=True, mount_proof=proof_sys_plain,
            quota={"SH": 10, "SZ": 0, "BJ": 0},
            max_bytes=len(log_bytes) + stock0_bytes,
            src_abs_path=norm_src,
        )
        assert rep_3b1.status == "max_bytes"
        assert rep_3b1.manifest["source_verification"] == "partial"
        assert rep_3b1.manifest["source_verification_evidence"] == {"level": "partial", "passes": []}

        # 7. full two-pass disagreement -> source_verification_failed (no commit_final);
        #    and true post-startup partial 3a-1 vanished file -> source_file_vanished (disk manifest unchanged)
        _wipe_stg()
        real_verify_confined = qmt_fetch_run._verify_confined_source_file
        pass_seen = [0]

        def drift_on_second_final_pass(sfd_, rel_, *a, **kw):
            res = real_verify_confined(sfd_, rel_, *a, **kw)
            if rel_ == payloads[codes[0]][0] and len(list((stg_path / "日K线_前复权").glob("*.csv"))) == 2:
                pass_seen[0] += 1
                if pass_seen[0] == 2:
                    raise qmt_fetch_run._FileVerifyMismatch("pass 2 drifted")
            return res

        with monkeypatch.context() as mc:
            mc.setattr(qmt_fetch_run, "_verify_confined_source_file", drift_on_second_final_pass)
            rep_full_disagree = qmt_fetch_run.run_fetch(
                src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
                source_mount=ident_sys_plain.as_manifest_source_mount(),
                confirm_no_export_window=True, mount_proof=proof_sys_plain,
                quota={"SH": 10, "SZ": 0, "BJ": 0}, src_abs_path=norm_src,
            )
        assert rep_full_disagree.status == "source_verification_failed"
        assert rep_full_disagree.exit_code == 1
        assert rep_full_disagree.manifest["source_verification"] == "partial"

        # Pin true post-startup final vanished: unlink AFTER startup/pre-recovery and BEFORE final verification
        disk_before_van = (stg_path / MANIFEST_NAME).read_bytes()
        verify_list_calls = [0]
        real_vsfl = qmt_fetch_run._verify_source_file_list
        real_revisit_van = qmt_fetch_run._check_revisited_fatal_path

        def unlink_after_startup_before_final(*a, **kw):
            res = real_revisit_van(*a, **kw)
            (src_path / payloads[codes[0]][0]).unlink()
            return res

        def spy_vsfl(*a, **kw):
            verify_list_calls[0] += 1
            return real_vsfl(*a, **kw)

        with monkeypatch.context() as mc:
            mc.setattr(qmt_fetch_run, "_check_revisited_fatal_path", unlink_after_startup_before_final)
            mc.setattr(qmt_fetch_run, "_verify_source_file_list", spy_vsfl)
            rep_partial_vanished = qmt_fetch_run.run_fetch(
                src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT,
                quota={"SH": 10, "SZ": 0, "BJ": 0}, src_abs_path=norm_src,
            )
        assert verify_list_calls[0] == 2  # pre-recovery passed (1) + final verification caught vanished (2)
        assert rep_partial_vanished.status == "source_file_vanished"
        assert rep_partial_vanished.exit_code == 1
        assert (stg_path / MANIFEST_NAME).read_bytes() == disk_before_van
    finally:
        os.close(lock_fd)


def test_confined_source_scan_revisit_bfs_and_private_record_admitted_source_escape(
    roots, tmp_path, monkeypatch
):
    import qmt_fetch_run
    import qmt_manifest
    import qmt_source_boundary

    src_fd, stg_fd, src_path, stg_path = roots
    norm_stg = qmt_fsroot.normalize_abs_path(str(stg_path))
    norm_src = qmt_fsroot.normalize_abs_path(str(src_path))
    seed = "s5-confined-revisit"
    code0 = "600000.SH"
    log_bytes, payloads = _make_complete_v2_stock_tree(src_path, seed=seed, codes=(code0,))
    rel_1m, data_1m, rel_d, data_d = payloads[code0]
    log_sha = hashlib.sha256(log_bytes).hexdigest()

    base_m = {
        "manifest_version": MANIFEST_VERSION,
        "seed": seed,
        "source_snapshot": {
            "export_log_sha256": log_sha,
            "universe": {"SH": [code0], "SZ": [], "BJ": []},
        },
        "source_mount": dict(_DEFAULT_SOURCE_MOUNT),
        "pool_order": {"SH": [], "SZ": [], "BJ": []},
        "cursor": {"SH": 0, "SZ": 0, "BJ": 0},
        "files": [],
        "staged_export_log": {
            "relative_path": "export_log.csv",
            "bytes": len(log_bytes),
            "sha256": log_sha,
        },
        "source_verification": "partial",
        "source_verification_evidence": {"level": "partial", "passes": []},
        "committed_bytes": len(log_bytes),
        "failures": [],
        "batches": [],
        "inflight_rollbacks": {},
    }

    lock_fd = _setup_claimed_staging(stg_fd, stg_path, seed=seed)
    try:
        # 1. Confined _build_source_index detects same-st_dev different-mount_id period dir
        _write_resume_state(stg_fd, stg_path, manifest=base_m, export_log_bytes=log_bytes)
        pdir_ino = os.stat(src_path / "1分钟K线_前复权").st_ino
        rep_idx_cross = qmt_fetch_run._run_fetch_for_test(
            src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
            source_mount=_DEFAULT_SOURCE_MOUNT, src_abs_path=norm_src,
            _fd_mount_id_reader=lambda fd_: 555 if os.fstat(fd_).st_ino == pdir_ino else 100,
        )
        assert rep_idx_cross.status == "boundary_lost"
        assert rep_idx_cross.failure_code == "source_mount_crossed"

        # 2. Confined _check_revisited_fatal_path: bind mount & probe unavailable -> boundary_lost without commit_final
        m_rev = copy.deepcopy(base_m)
        m_rev["cursor"]["SH"] = 1
        m_rev["stopped_reason"] = "source_path_escape"
        m_rev["fetch_fatal_error"] = {
            "kind": "source_path_escape",
            "relative_path": rel_1m,
            "component": os.path.basename(rel_1m),
            "errno": "ELOOP",
        }
        _write_resume_state(stg_fd, stg_path, manifest=m_rev, export_log_bytes=log_bytes)
        file_1m_ino = os.stat(src_path / rel_1m).st_ino

        commit_final_calls = 0
        real_commit_final = qmt_manifest.commit_final

        def forbid_commit_final(*a, **kw):
            nonlocal commit_final_calls
            commit_final_calls += 1
            raise AssertionError("commit_final must not be called when revisit hits bind mount")

        with monkeypatch.context() as mc:
            mc.setattr(qmt_manifest, "commit_final", forbid_commit_final)
            rep_rev_cross = qmt_fetch_run._run_fetch_for_test(
                src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT, src_abs_path=norm_src,
                _fd_mount_id_reader=lambda fd_: 777 if os.fstat(fd_).st_ino == file_1m_ino else 100,
            )
        assert commit_final_calls == 0
        assert rep_rev_cross.status == "boundary_lost"
        assert rep_rev_cross.failure_code == "source_mount_crossed"
        disk_rev, _ = qmt_fetch_run._read_manifest_with_digest(stg_fd)
        assert disk_rev["fetch_fatal_error"] == m_rev["fetch_fatal_error"]

        with monkeypatch.context() as mc:
            mc.setattr(qmt_manifest, "commit_final", forbid_commit_final)
            rep_rev_probe = qmt_fetch_run._run_fetch_for_test(
                src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT, src_abs_path=norm_src,
                _fd_mount_id_reader=lambda fd_: (
                    (_ for _ in ()).throw(qmt_source_boundary.MountProbeUnavailableError("lost"))
                    if os.fstat(fd_).st_ino == file_1m_ino
                    else 100
                ),
            )
        assert commit_final_calls == 0
        assert rep_rev_probe.status == "boundary_lost"
        assert rep_rev_probe.failure_code == "mount_table_unavailable"

        # Non-regular leaf in _check_revisited_fatal_path still returns False
        (src_path / rel_1m).unlink()
        os.mkfifo(src_path / rel_1m)
        led_fifo = begin_run(stg_fd)
        assert qmt_fetch_run._check_revisited_fatal_path(src_fd, stg_fd, led_fifo) is False
        (src_path / rel_1m).unlink()
        _put_source_file(src_path, rel_1m, data_1m)

        # 3. BFS priority in _handle_copy_stock_exception: staging_path_escape > BoundaryError > source_path_escape
        _write_resume_state(stg_fd, stg_path, manifest=base_m, export_log_bytes=log_bytes)
        slot0 = Slot(code=code0, market="SH", universe_idx=0)
        led_bfs = begin_run(stg_fd)
        args_bfs = qmt_fetch_run._validate_scalar_run_args(
            src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg,
            seed=seed, source_mount=_DEFAULT_SOURCE_MOUNT, src_abs_path=norm_src,
        )
        stg_pe = PathEscapeError(relative_path=rel_1m + ".part", component="x.part", errno=errno.ELOOP)
        stg_pe.escape_kind = "staging_path_escape"
        src_pe = PathEscapeError(relative_path=rel_d, component="x.csv", errno=errno.ELOOP)
        src_pe.escape_kind = "source_path_escape"

        # 3a. SourceMountCrossedError + rollback staging_path_escape -> staging_path_escape wins!
        mixed_exc = qmt_source_boundary.SourceMountCrossedError("crossed")
        mixed_exc.__rollback_errors__ = (stg_pe,)
        act, rep_bfs1 = qmt_fetch_run._handle_copy_stock_exception(
            mixed_exc, slot=slot0, src_fd=src_fd, stg_fd=stg_fd, lock_fd=lock_fd,
            args=args_bfs, ledger=led_bfs, manifest=base_m, last_committed_manifest=base_m,
            pre_call_digest=led_bfs.digest, recheck_verdict=None,
            batch_added=(), batch_skipped=(), batch_failed=(), inflight_recovered=None,
        )
        assert act == "halt"
        assert rep_bfs1.status == "staging_path_escape"

        # Reset manifest after _finalize_run persisted staging_path_escape
        _write_resume_state(stg_fd, stg_path, manifest=base_m, export_log_bytes=log_bytes)
        led_bfs2 = begin_run(stg_fd)

        # 3b. SourceMountCrossedError + source_path_escape -> boundary_lost (source_mount_crossed) wins!
        mixed_src_exc = qmt_source_boundary.SourceMountCrossedError("crossed")
        mixed_src_exc.__cause__ = src_pe
        act2, rep_bfs2 = qmt_fetch_run._handle_copy_stock_exception(
            mixed_src_exc, slot=slot0, src_fd=src_fd, stg_fd=stg_fd, lock_fd=lock_fd,
            args=args_bfs, ledger=led_bfs2, manifest=base_m, last_committed_manifest=base_m,
            pre_call_digest=led_bfs2.digest, recheck_verdict=None,
            batch_added=(), batch_skipped=(), batch_failed=(), inflight_recovered=None,
        )
        assert act2 == "halt"
        assert rep_bfs2.status == "boundary_lost"
        assert rep_bfs2.failure_code == "source_mount_crossed"

        # 4. Private _record_admitted_source_escape
        _write_resume_state(stg_fd, stg_path, manifest=base_m, export_log_bytes=log_bytes)
        _, good_digest = qmt_fetch_run._read_manifest_with_digest(stg_fd)
        esc_dict = {
            "kind": "source_path_escape",
            "relative_path": "export_log.csv",
            "component": "export_log.csv",
            "errno": "ELOOP",
        }

        # 4a. Digest mismatch -> zero writes, startup_rejected / manifest_state_changed
        rep_rec_dig = qmt_fetch_run._record_admitted_source_escape(
            src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, src_abs_path=norm_src,
            expected_manifest_digest="f" * 64, escape=esc_dict, expected_src_mount_id=None,
        )
        assert rep_rec_dig.status == "startup_rejected"
        assert rep_rec_dig.failure_code == "manifest_state_changed"

        # 4b. MountProbeUnavailableError before write -> boundary_lost / mount_table_unavailable
        rep_rec_probe = qmt_fetch_run._record_admitted_source_escape(
            src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, src_abs_path=norm_src,
            expected_manifest_digest=good_digest, escape=esc_dict, expected_src_mount_id=100,
            _fd_mount_id_reader=lambda fd_: (_ for _ in ()).throw(
                qmt_source_boundary.MountProbeUnavailableError("probe lost")
            ),
        )
        assert rep_rec_probe.status == "boundary_lost"
        assert rep_rec_probe.failure_code == "mount_table_unavailable"

        # 4c. Clean success -> passes loaded_manifest to _finalize_run and persists source_path_escape
        rep_rec_ok = qmt_fetch_run._record_admitted_source_escape(
            src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, src_abs_path=norm_src,
            expected_manifest_digest=good_digest, escape=esc_dict, expected_src_mount_id=None,
        )
        assert rep_rec_ok.status == "source_path_escape"
        assert rep_rec_ok.exit_code == 1
        assert rep_rec_ok.fetch_fatal_error == esc_dict

        # 4d. Priority branch: commit_final plain OSError -> keeps source_path_escape + final_commit_durability
        _write_resume_state(stg_fd, stg_path, manifest=base_m, export_log_bytes=log_bytes)
        _, good_digest2 = qmt_fetch_run._read_manifest_with_digest(stg_fd)
        with monkeypatch.context() as mc:
            mc.setattr(
                qmt_manifest,
                "commit_final",
                lambda *a, **kw: (_ for _ in ()).throw(OSError(errno.EIO, "final EIO")),
            )
            rep_rec_eio = qmt_fetch_run._record_admitted_source_escape(
                src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, src_abs_path=norm_src,
                expected_manifest_digest=good_digest2, escape=esc_dict, expected_src_mount_id=None,
            )
        assert rep_rec_eio.status == "source_path_escape"
        assert any("final_commit_durability=" in n for n in rep_rec_eio.notes)

        # 4e. Priority branch: commit_final hits fetch_manifest.json symlink -> staging_path_escape
        outside_mf = tmp_path / "outside_mf.json"
        outside_mf.write_text("{}", encoding="utf-8")
        _write_resume_state(stg_fd, stg_path, manifest=base_m, export_log_bytes=log_bytes)
        _, good_digest3 = qmt_fetch_run._read_manifest_with_digest(stg_fd)

        def plant_mf_sym(*a, **kw):
            (stg_path / MANIFEST_NAME).unlink()
            (stg_path / MANIFEST_NAME).symlink_to(outside_mf)
            raise OSError(errno.EIO, "hit symlink")

        with monkeypatch.context() as mc:
            mc.setattr(qmt_manifest, "commit_final", plant_mf_sym)
            rep_rec_sym = qmt_fetch_run._record_admitted_source_escape(
                src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, src_abs_path=norm_src,
                expected_manifest_digest=good_digest3, escape=esc_dict, expected_src_mount_id=None,
            )
        assert rep_rec_sym.status == "staging_path_escape"

        # 4f. Priority branch 2: boundary lost inside _finalize_run -> boundary_lost (mount_table_unavailable)
        (stg_path / MANIFEST_NAME).unlink()
        _write_resume_state(stg_fd, stg_path, manifest=base_m, export_log_bytes=log_bytes)
        _, good_digest4 = qmt_fetch_run._read_manifest_with_digest(stg_fd)
        ab_calls = [0]
        real_ab = qmt_fetch_run._assert_boundary

        def drop_probe_on_second_call(*a, **kw):
            ab_calls[0] += 1
            if ab_calls[0] == 2:
                raise qmt_source_boundary.MountProbeUnavailableError("probe lost in finalize")
            return real_ab(*a, **kw)

        with monkeypatch.context() as mc:
            mc.setattr(qmt_fetch_run, "_assert_boundary", drop_probe_on_second_call)
            rep_rec_fin_probe = qmt_fetch_run._record_admitted_source_escape(
                src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, src_abs_path=norm_src,
                expected_manifest_digest=good_digest4, escape=esc_dict, expected_src_mount_id=None,
            )
        assert rep_rec_fin_probe.status == "boundary_lost"
        assert rep_rec_fin_probe.failure_code == "mount_table_unavailable"
    finally:
        os.close(lock_fd)


def test_l3_review_fixes_error_tags_downgrade_attestation_schema_except_and_proof_types(
    roots, tmp_path, monkeypatch
):
    """Findings 4, 6, 8, 9, 10 unit regressions in qmt_fetch_run."""
    import json
    import qmt_fetch_run
    import qmt_manifest
    import qmt_pool
    import qmt_source_boundary

    src_fd, stg_fd, src_path, stg_path = roots
    norm_stg = qmt_fsroot.normalize_abs_path(str(stg_path))
    norm_src = qmt_fsroot.normalize_abs_path(str(src_path))
    seed = "s5-l3-unit"
    code0 = "600000.SH"
    code1 = "600001.SH"
    log_bytes, payloads = _make_complete_v2_stock_tree(
        src_path, seed=seed, codes=(code0, code1)
    )
    rel_1m, data_1m, rel_d, data_d = payloads[code0]
    lock_fd = _setup_claimed_staging(stg_fd, stg_path, seed=seed)

    def _wipe_stg():
        import shutil
        for item in stg_path.iterdir():
            if item.name in (".staging.lock", ".staging.lock.holder", ".staging_owner.json"):
                continue
            if item.is_dir() and not item.is_symlink():
                shutil.rmtree(item)
            else:
                item.unlink()

    try:
        # Finding 4a: Bootstrap StockCopyFailed(untracked_target_file / fetch_copy_hash_mismatch) -> staged_export_log_invalid
        for reason in ("untracked_target_file", "fetch_copy_hash_mismatch"):
            _wipe_stg()
            with monkeypatch.context() as mc:
                mc.setattr(
                    qmt_fetch,
                    "copy_one",
                    lambda *a, _r=reason, **kw: (_ for _ in ()).throw(
                        qmt_fetch.StockCopyFailed(_r, "export_log.csv")
                    ),
                )
                rep_boot = qmt_fetch_run.run_fetch(
                    src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
                    source_mount=_DEFAULT_SOURCE_MOUNT, src_abs_path=norm_src,
                )
            assert rep_boot.status == "startup_rejected"
            assert rep_boot.failure_code == "staged_export_log_invalid"

        # Finding 8: Unexpected ValueError in prefilter during bootstrap must NOT be masked as export_log_schema_error
        _wipe_stg()
        with monkeypatch.context() as mc:
            mc.setattr(
                qmt_pool,
                "prefilter",
                lambda _entries: (_ for _ in ()).throw(ValueError("unexpected bug in prefilter")),
            )
            with pytest.raises(ValueError, match="unexpected bug in prefilter"):
                qmt_fetch_run.run_fetch(
                    src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
                    source_mount=_DEFAULT_SOURCE_MOUNT, src_abs_path=norm_src,
                )

        # Finding 4b: Invalid .inflight.json (FIFO + bad JSON) -> inflight_invalid
        _wipe_stg()
        rep_base = qmt_fetch_run.run_fetch(
            src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
            source_mount=_DEFAULT_SOURCE_MOUNT, quota={"SH": 0, "SZ": 0, "BJ": 0},
            src_abs_path=norm_src,
        )
        assert rep_base.status == "completed"
        manifest_ok = copy.deepcopy(rep_base.manifest)
        _, good_digest = qmt_fetch_run._read_manifest_with_digest(stg_fd)

        (stg_path / INFLIGHT).write_text("{corrupt-json", encoding="utf-8")
        rep_bad_inf = qmt_fetch_run.run_fetch(
            src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
            source_mount=_DEFAULT_SOURCE_MOUNT, quota={"SH": 0, "SZ": 0, "BJ": 0},
            src_abs_path=norm_src,
        )
        assert rep_bad_inf.status == "startup_rejected"
        assert rep_bad_inf.failure_code == "inflight_invalid"

        (stg_path / INFLIGHT).unlink()
        os.mkfifo(stg_path / INFLIGHT)
        rep_fifo_inf = qmt_fetch_run.run_fetch(
            src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
            source_mount=_DEFAULT_SOURCE_MOUNT, quota={"SH": 0, "SZ": 0, "BJ": 0},
            src_abs_path=norm_src,
        )
        assert rep_fifo_inf.status == "startup_rejected"
        assert rep_fifo_inf.failure_code == "inflight_invalid"
        (stg_path / INFLIGHT).unlink()

        # Finding 4c: _assert_recovery_boundary manifest_version_mismatch, manifest_invalid, manifest_state_changed, inflight_invalid
        m_v1 = copy.deepcopy(manifest_ok)
        m_v1["manifest_version"] = 1
        (stg_path / MANIFEST_NAME).write_text(json.dumps(m_v1), encoding="utf-8")
        rep_rb_v1 = qmt_fetch_run._assert_recovery_boundary(
            stg_fd, lock_fd, norm_stg, expected_manifest_digest=good_digest, expected_marker_digest=None, manifest=manifest_ok
        )
        assert rep_rb_v1 is not None and rep_rb_v1.status == "startup_rejected"
        assert rep_rb_v1.failure_code == "manifest_version_mismatch"

        (stg_path / MANIFEST_NAME).write_text("{bad-mf", encoding="utf-8")
        rep_rb_inv = qmt_fetch_run._assert_recovery_boundary(
            stg_fd, lock_fd, norm_stg, expected_manifest_digest=good_digest, expected_marker_digest=None, manifest=manifest_ok
        )
        assert rep_rb_inv is not None and rep_rb_inv.status == "startup_rejected"
        assert rep_rb_inv.failure_code == "manifest_invalid"

        m_chg = copy.deepcopy(manifest_ok)
        m_chg["cursor"]["SH"] = 1
        (stg_path / MANIFEST_NAME).write_text(json.dumps(m_chg), encoding="utf-8")
        rep_rb_chg = qmt_fetch_run._assert_recovery_boundary(
            stg_fd, lock_fd, norm_stg, expected_manifest_digest=good_digest, expected_marker_digest=None, manifest=manifest_ok
        )
        assert rep_rb_chg is not None and rep_rb_chg.status == "startup_rejected"
        assert rep_rb_chg.failure_code == "manifest_state_changed"

        (stg_path / MANIFEST_NAME).write_text(json.dumps(manifest_ok), encoding="utf-8")
        _, good_digest2 = qmt_fetch_run._read_manifest_with_digest(stg_fd)
        rep_rb_mk_miss = qmt_fetch_run._assert_recovery_boundary(
            stg_fd, lock_fd, norm_stg, expected_manifest_digest=good_digest2, expected_marker_digest="a" * 64, manifest=manifest_ok
        )
        assert rep_rb_mk_miss is not None and rep_rb_mk_miss.status == "startup_rejected"
        assert rep_rb_mk_miss.failure_code == "inflight_invalid"

        # Finding 6: run_fetch downgraded from full -> partial (zero-worklist & skip_existing_verify) strips operator_attestation
        _wipe_stg()
        ident_plain, proof_plain = _issue_system_proof(
            monkeypatch, src_path, stg_fd, stg_path, device="//u@host/share", gmt_token=None
        )
        rep_full = qmt_fetch_run.run_fetch(
            src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
            source_mount=ident_plain.as_manifest_source_mount(),
            confirm_no_export_window=True, mount_proof=proof_plain,
            quota={"SH": 1, "SZ": 0, "BJ": 0}, src_abs_path=norm_src,
        )
        assert rep_full.status == "completed"
        assert rep_full.manifest["source_verification"] == "full"
        assert "operator_attestation" in rep_full.manifest

        for skip_ev in (False, True):
            # Re-seed full first on second iteration
            if skip_ev:
                qmt_fetch_run.run_fetch(
                    src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
                    source_mount=ident_plain.as_manifest_source_mount(),
                    confirm_no_export_window=True, mount_proof=proof_plain,
                    quota={"SH": 1, "SZ": 0, "BJ": 0}, src_abs_path=norm_src,
                )
            rep_down = qmt_fetch_run.run_fetch(
                src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
                source_mount=ident_plain.as_manifest_source_mount(),
                confirm_no_export_window=False,
                skip_existing_verify=skip_ev,
                mount_proof=proof_plain,
                quota={"SH": 1, "SZ": 0, "BJ": 0}, src_abs_path=norm_src,
            )
            assert rep_down.status == "completed"
            assert rep_down.manifest["source_verification"] == "partial"
            assert "operator_attestation" not in rep_down.manifest
            disk_down, _ = qmt_fetch_run._read_manifest_with_digest(stg_fd)
            assert "operator_attestation" not in disk_down

        # Finding 9: SnapshotTokenMismatchError & MountIdentityMismatchError dispatch without string sniffing
        from qmt_source_boundary import MountIdentityMismatchError, SnapshotTokenMismatchError

        real_vmp = qmt_source_boundary.verify_mount_proof
        for exc_to_raise, expected_fc in (
            (SnapshotTokenMismatchError("neutral message without keyword"), "snapshot_token_mismatch"),
            (MountIdentityMismatchError("snapshot word inside mount identity error"), "mount_identity_mismatch"),
        ):
            vmp_calls = [0]

            def fail_on_tier_b(*a, _exc=exc_to_raise, _calls=vmp_calls, **kw):
                _calls[0] += 1
                if _calls[0] == 1:
                    return real_vmp(*a, **kw)
                raise _exc

            with monkeypatch.context() as mc:
                mc.setattr(qmt_source_boundary, "verify_mount_proof", fail_on_tier_b)
                rep_vmp = qmt_fetch_run.run_fetch(
                    src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
                    source_mount=ident_plain.as_manifest_source_mount(),
                    mount_proof=proof_plain, src_abs_path=norm_src,
                )
            assert vmp_calls[0] == 2
            assert rep_vmp.status == "startup_rejected"
            assert rep_vmp.failure_code == expected_fc

        # Finding 10 (copy-path): unlink tracked source file during copy checkpoint, after startup, before final verify
        real_copy_stock = qmt_fetch.copy_stock
        post_copy_disk_bytes = [None]

        def unlink_during_second_stock(sfd_, dfd_, slot_, *a, **kw):
            res = real_copy_stock(sfd_, dfd_, slot_, *a, **kw)
            if slot_.code == code1:
                post_copy_disk_bytes[0] = (stg_path / MANIFEST_NAME).read_bytes()
                (src_path / rel_1m).unlink()
            return res

        with monkeypatch.context() as mc:
            mc.setattr(qmt_fetch, "copy_stock", unlink_during_second_stock)
            rep_copy_van = qmt_fetch_run.run_fetch(
                src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT,
                quota={"SH": 2, "SZ": 0, "BJ": 0}, src_abs_path=norm_src,
            )
        assert rep_copy_van.status == "source_file_vanished"
        assert rep_copy_van.exit_code == 1
        assert post_copy_disk_bytes[0] is not None
        # code1 was committed during copy loop; final failure must NOT overwrite that disk manifest
        assert json.loads((stg_path / MANIFEST_NAME).read_text(encoding="utf-8"))["cursor"]["SH"] == 2
        assert (stg_path / MANIFEST_NAME).read_bytes() == post_copy_disk_bytes[0]

        # Re-Review Fix #4: _RecoveryContext.reject_report & InflightMarkerTooLargeError failure_code wiring
        _put_source_file(src_path, rel_1m, data_1m)
        _wipe_stg()
        rep_base4 = qmt_fetch_run.run_fetch(
            src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
            source_mount=_DEFAULT_SOURCE_MOUNT, quota={"SH": 0, "SZ": 0, "BJ": 0},
            src_abs_path=norm_src,
        )
        assert rep_base4.status == "completed"
        base_m4 = copy.deepcopy(rep_base4.manifest)

        valid_marker_dict = {
            "code": code0,
            "universe_idx": 0,
            "targets": [rel_1m, rel_d],
            "parts": [f"{rel_1m}.part", f"{rel_d}.part"],
            "started_at": "2026-12-01T00:00:00Z",
        }
        real_fence = qmt_fetch_run._fence_inflight_marker_durable

        # (i) .inflight.json unlinked right at _fence_inflight_marker_durable -> startup_rejected + inflight_invalid
        (stg_path / INFLIGHT).write_text(json.dumps(valid_marker_dict), encoding="utf-8")

        def unlink_at_fence(stg_fd_, marker_digest_):
            (stg_path / INFLIGHT).unlink()
            return real_fence(stg_fd_, marker_digest_)

        with monkeypatch.context() as mc:
            mc.setattr(qmt_fetch_run, "_fence_inflight_marker_durable", unlink_at_fence)
            rep_fence_unlink = qmt_fetch_run.run_fetch(
                src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT, quota={"SH": 0, "SZ": 0, "BJ": 0},
                src_abs_path=norm_src,
            )
        assert rep_fence_unlink.status == "startup_rejected"
        assert rep_fence_unlink.failure_code == "inflight_invalid"

        # (ii) .inflight.json replaced with a FIFO right at _fence_inflight_marker_durable -> startup_rejected + inflight_invalid
        (stg_path / INFLIGHT).write_text(json.dumps(valid_marker_dict), encoding="utf-8")

        def fifo_at_fence(stg_fd_, marker_digest_):
            (stg_path / INFLIGHT).unlink()
            os.mkfifo(stg_path / INFLIGHT)
            return real_fence(stg_fd_, marker_digest_)

        with monkeypatch.context() as mc:
            mc.setattr(qmt_fetch_run, "_fence_inflight_marker_durable", fifo_at_fence)
            rep_fence_fifo = qmt_fetch_run.run_fetch(
                src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT, quota={"SH": 0, "SZ": 0, "BJ": 0},
                src_abs_path=norm_src,
            )
        assert rep_fence_fifo.status == "startup_rejected"
        assert rep_fence_fifo.failure_code == "inflight_invalid"
        if (stg_path / INFLIGHT).exists():
            (stg_path / INFLIGHT).unlink()

        # (iii) contradictory inflight_recovery_state (phase="refunded" with missing .inflight.json) -> startup_rejected + manifest_invalid
        m_contradict = copy.deepcopy(base_m4)
        m_contradict["cursor"]["SH"] = 0
        m_contradict["inflight_rollbacks"] = {"SH:0": 3}
        m_contradict["inflight_recovery_state"] = {
            "phase": "refunded",
            "tier": 3,
            "code": code0,
            "market": "SH",
            "universe_idx": 0,
            "marker_digest": "a" * 64,
            "pre_refund_cursor": 0,
        }
        (stg_path / MANIFEST_NAME).write_text(json.dumps(m_contradict), encoding="utf-8")
        rep_contradict = qmt_fetch_run.run_fetch(
            src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
            source_mount=_DEFAULT_SOURCE_MOUNT, quota={"SH": 0, "SZ": 0, "BJ": 0},
            src_abs_path=norm_src,
        )
        assert rep_contradict.status == "startup_rejected"
        assert rep_contradict.failure_code == "manifest_invalid"

        # Also verify InflightMarkerTooLargeError in _handle_copy_stock_exception -> startup_rejected + inflight_invalid
        _wipe_stg()
        with monkeypatch.context() as mc:
            mc.setattr(
                qmt_fetch,
                "copy_stock",
                lambda *a, **kw: (_ for _ in ()).throw(
                    qmt_fetch.InflightMarkerTooLargeError("marker too large")
                ),
            )
            rep_too_large = qmt_fetch_run.run_fetch(
                src_fd, stg_fd, lock_fd=lock_fd, stg_abs_path=norm_stg, seed=seed,
                source_mount=_DEFAULT_SOURCE_MOUNT, quota={"SH": 1, "SZ": 0, "BJ": 0},
                src_abs_path=norm_src,
            )
        assert rep_too_large.status == "startup_rejected"
        assert rep_too_large.failure_code == "inflight_invalid"
    finally:
        os.close(lock_fd)
