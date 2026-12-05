# backend/tests/linux_bind_mount_integration.py
"""Real Linux kernel ``mount --bind`` integration tests for ``mnt_id`` fences.

Exercises real kernel ``/proc/self/fdinfo/<fd>`` ``mnt_id`` checks in
``qmt_staging_fs`` and ``qmt_staging`` against genuine Linux ``mount --bind``
and self-bind mounts (where ``st_dev`` and ``..`` parent checks alone cannot
distinguish the mount boundary).

Intentionally named without the ``test_`` prefix so GitHub Actions' offline
0-skip ``Backend Tests`` workflow excludes it; executed in CI by
``.github/workflows/schema-smoke.yml`` (``linux-bind-mount-integration`` job)
inside ``sudo unshare --mount --propagation private``.

Run locally on Linux (or inside a privileged Linux container)::

    sudo unshare --mount --propagation private -- \\
        python -B -m pytest backend/tests/linux_bind_mount_integration.py \\
        -q -rs -p no:cacheprovider
"""
from __future__ import annotations

from collections.abc import Iterator
from contextlib import contextmanager
import os
from pathlib import Path
import shutil
import subprocess
import sys

import pytest

REPO_ROOT = Path(__file__).resolve().parents[2]
BACKEND_DIR = REPO_ROOT / "backend"
if str(BACKEND_DIR) not in sys.path:
    sys.path.insert(0, str(BACKEND_DIR))

import qmt_fsroot  # noqa: E402
import qmt_staging  # noqa: E402
import qmt_staging_fs  # noqa: E402

_ROW_1M = "time,open,high,low,close,volume,amount\n20250820150000,10,11,9,10,100,1000\n"
_ROW_DAILY = "time,open,high,low,close,volume,amount\n20250820,10,11,9,10,100,1000\n"
_SYS_PATH = "/usr/sbin:/usr/bin:/sbin:/bin"
_REMEDIATION_CMD = (
    "sudo unshare --mount --propagation private -- "
    "python -B -m pytest backend/tests/linux_bind_mount_integration.py -q -rs -p no:cacheprovider"
)


def _find_binary(name: str) -> str | None:
    return shutil.which(name) or shutil.which(name, path=_SYS_PATH)


def _require_linux_bind_mount_env() -> tuple[str, str]:
    """Fail closed (never skip) unless running as root on Linux with mount/fdinfo."""
    if not sys.platform.startswith("linux"):
        pytest.fail(
            f"linux_bind_mount_integration.py requires Linux (got {sys.platform!r}); "
            f"run inside a privileged Linux container or CI: {_REMEDIATION_CMD}"
        )
    if not Path("/proc/self/fdinfo").is_dir():
        pytest.fail("/proc/self/fdinfo is missing; Linux kernel procfs is required")
    mount_bin = _find_binary("mount")
    umount_bin = _find_binary("umount")
    if mount_bin is None or umount_bin is None:
        pytest.fail(
            f"mount/umount binaries missing (mount={mount_bin!r}, umount={umount_bin!r})"
        )
    if os.geteuid() != 0:
        pytest.fail(
            "Real Linux mount --bind tests require root/CAP_SYS_ADMIN; "
            f"run via: {_REMEDIATION_CMD}"
        )
    return mount_bin, umount_bin


@contextmanager
def _bind_mount(source: Path, target: Path) -> Iterator[None]:
    """Bind-mount ``source`` onto ``target`` and always unmount in ``finally``."""
    mount_bin, umount_bin = _require_linux_bind_mount_env()
    subprocess.run(
        [mount_bin, "--bind", str(source), str(target)],
        check=True,
        capture_output=True,
        text=True,
    )
    pending: BaseException | None = None
    try:
        yield
    except BaseException as exc:
        pending = exc
        raise
    finally:
        umount_res = subprocess.run(
            [umount_bin, str(target)],
            check=False,
            capture_output=True,
            text=True,
        )
        if umount_res.returncode != 0:
            err_detail = (
                f"umount failed for {target}: rc={umount_res.returncode} "
                f"stderr={umount_res.stderr.strip()}"
            )
            if pending is None:
                raise RuntimeError(err_detail)
            pending.add_note(err_detail)


@contextmanager
def _open_dir_fd(path: Path) -> Iterator[int]:
    fd = os.open(path, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        yield fd
    finally:
        qmt_fsroot.close_fd_or_note(fd, None)


def _assert_same_dev_bind_mount_kernel_state(parent_fd: int, child_fd: int) -> None:
    """Prove st_dev & '..' match parent, while real /proc/self/fdinfo mnt_id differs."""
    parent_st = os.fstat(parent_fd)
    child_st = os.fstat(child_fd)
    assert parent_st.st_dev == child_st.st_dev

    dotdot_fd = os.open("..", os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=child_fd)
    try:
        dotdot_st = os.fstat(dotdot_fd)
    finally:
        qmt_fsroot.close_fd_or_note(dotdot_fd, None)
    assert (dotdot_st.st_dev, dotdot_st.st_ino) == (parent_st.st_dev, parent_st.st_ino)

    parent_mnt_id = qmt_staging_fs._read_linux_mount_id(parent_fd)
    child_mnt_id = qmt_staging_fs._read_linux_mount_id(child_fd)
    assert parent_mnt_id != child_mnt_id


def _write_minimal_source_tree(
    base: Path, *, codes: tuple[str, ...] = ("600000.SH", "000001.SZ")
) -> Path:
    src = base / "qmt_src"
    dir_1m = src / "1分钟K线_前复权"
    dir_daily = src / "日K线_前复权"
    dir_1m.mkdir(parents=True, exist_ok=True)
    dir_daily.mkdir(parents=True, exist_ok=True)

    log_lines = ["stock,period,status,rows,first_time,last_time"]
    for idx, code in enumerate(codes):
        log_lines.append(f"{code},1分钟K线,ok,1000,20250102093000,20250820150000")
        log_lines.append(f"{code},1d,ok,800,20220601,20250820")
        (dir_1m / f"{code}_测试{idx}_1分钟K线_前复权.csv").write_text(_ROW_1M, encoding="utf-8")
        (dir_daily / f"{code}_测试{idx}_日K线_前复权.csv").write_text(_ROW_DAILY, encoding="utf-8")
    (src / qmt_staging.EXPORT_LOG_NAME).write_text("\n".join(log_lines) + "\n", encoding="utf-8")
    return src


def _staging_opts(src: Path, stg: Path) -> qmt_staging.StagingOptions:
    return qmt_staging.StagingOptions(
        source=str(src),
        staging_root=str(stg),
        seed="seed-linux-bind",
        max_bytes=10_000_000,
        allow_ephemeral_fs_for_test=True,
        fs_type_probe=None,
    )


def _create_sealed_staging(tmp_path: Path) -> tuple[Path, Path]:
    src = _write_minimal_source_tree(tmp_path)
    stg = tmp_path / "staging"
    with qmt_staging.open_staging_session(_staging_opts(src, stg)) as sess:
        sess.seal_run(status="completed", source_verified=1)
    qmt_staging.verify_staging_clean(str(stg), allow_ephemeral_fs_for_test=True)
    return src, stg


def test_real_linux_bind_mount_clean_dir_contents_blocks_and_preserves_target(
    tmp_path: Path,
) -> None:
    """Real bind mount stops assert_child_dir_same_dev & clean_dir_contents before unlink."""
    parent = tmp_path / "cleanup_parent"
    bind_sub = parent / "bind_sub"
    bind_sub.mkdir(parents=True)
    external = tmp_path / "external_data"
    external.mkdir()
    precious = external / "precious.csv"
    precious.write_bytes(b"keep-real-bind")

    with _bind_mount(external, bind_sub):
        with _open_dir_fd(parent) as parent_fd, _open_dir_fd(bind_sub) as sub_fd:
            _assert_same_dev_bind_mount_kernel_state(parent_fd, sub_fd)
            dev = os.fstat(parent_fd).st_dev
            with pytest.raises(qmt_staging.StagingBoundaryError, match="mount_id"):
                qmt_staging_fs.assert_child_dir_same_dev(
                    (parent_fd, sub_fd), label="tmp/bind_sub", expected_dev=dev
                )
            with pytest.raises(qmt_staging.StagingBoundaryError, match="mount_id"):
                qmt_staging_fs.clean_dir_contents(parent_fd, label="tmp", expected_dev=dev)
        assert precious.read_bytes() == b"keep-real-bind"
        assert bind_sub.exists()

    # Positive control after unmount: normal subdir is cleaned cleanly.
    normal_sub = parent / "normal_sub"
    normal_sub.mkdir()
    (normal_sub / "ephemeral.csv").write_bytes(b"drop-me")
    with _open_dir_fd(parent) as parent_fd:
        qmt_staging_fs.clean_dir_contents(
            parent_fd, label="tmp", expected_dev=os.fstat(parent_fd).st_dev
        )
    assert list(parent.iterdir()) == []
    assert precious.read_bytes() == b"keep-real-bind"


def test_real_linux_self_bind_mount_blocks_even_same_inode(tmp_path: Path) -> None:
    """Self bind mount (same st_dev, same st_ino, same '..') is still blocked via mnt_id."""
    parent = tmp_path / "self_parent"
    sub = parent / "sub"
    sub.mkdir(parents=True)
    precious = sub / "precious.csv"
    precious.write_bytes(b"keep-self-bind")

    with _bind_mount(sub, sub), _open_dir_fd(parent) as parent_fd, _open_dir_fd(sub) as sub_fd:
        _assert_same_dev_bind_mount_kernel_state(parent_fd, sub_fd)
        dev = os.fstat(parent_fd).st_dev
        with pytest.raises(qmt_staging.StagingBoundaryError, match="mount_id"):
            qmt_staging_fs.clean_dir_contents(parent_fd, label="tmp", expected_dev=dev)
    assert precious.read_bytes() == b"keep-self-bind"


def _assert_staging_subdir_bind_blocked(
    src: Path,
    stg: Path,
    mountpoint: Path,
    external_dir: Path,
    *,
    filename: str,
    payload: bytes,
) -> None:
    """Bind ``external_dir`` on ``mountpoint`` and assert open & verify fail closed."""
    external_dir.mkdir()
    keep_file = external_dir / filename
    keep_file.write_bytes(payload)
    with _bind_mount(external_dir, mountpoint):
        with pytest.raises(qmt_staging.StagingBoundaryError, match="mount_id"):
            qmt_staging.open_staging_session(_staging_opts(src, stg))
        with pytest.raises(qmt_staging.StagingBoundaryError, match="mount_id"):
            qmt_staging.verify_staging_clean(str(stg), allow_ephemeral_fs_for_test=True)
    assert keep_file.read_bytes() == payload


def test_real_linux_bind_mount_on_staging_tmp_and_nested_tmp_blocks_session_open(
    tmp_path: Path,
) -> None:
    """Bind mounts on stg/tmp and nested stg/tmp/nested_bind block open & verify."""
    src, stg = _create_sealed_staging(tmp_path)
    _assert_staging_subdir_bind_blocked(
        src,
        stg,
        stg / "tmp",
        tmp_path / "external_tmp",
        filename="operator.csv",
        payload=b"keep-tmp",
    )

    nested_mountpoint = stg / "tmp" / "nested_bind"
    nested_mountpoint.mkdir()
    external_nested = tmp_path / "external_nested"
    external_nested.mkdir()
    nested_keep = external_nested / "nested.csv"
    nested_keep.write_bytes(b"keep-nested")

    with (
        _bind_mount(external_nested, nested_mountpoint),
        pytest.raises(qmt_staging.StagingBoundaryError, match="mount_id"),
    ):
        qmt_staging.open_staging_session(_staging_opts(src, stg))
    assert nested_keep.read_bytes() == b"keep-nested"


def test_real_linux_bind_mount_on_staging_committed_blocks_open_and_verify(
    tmp_path: Path,
) -> None:
    """Bind mount on stg/committed blocks both open_staging_session and verify_staging_clean."""
    src, stg = _create_sealed_staging(tmp_path)
    _assert_staging_subdir_bind_blocked(
        src,
        stg,
        stg / "committed",
        tmp_path / "external_committed",
        filename="precious_committed.csv",
        payload=b"keep-committed",
    )
