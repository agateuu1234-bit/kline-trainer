# backend/tests/test_routes.py
"""B3 lease 路由 host 测试：TestClient + InMemoryLeaseRepository（dependency_overrides）。
跨语言契约门（outline §3.1）：断言响应与共享 tests/contract-fixtures/ 一致。"""
from __future__ import annotations

import base64
import errno
import hashlib
import json
import os
import re
import shutil
import zipfile
from datetime import datetime, timedelta, timezone
from pathlib import Path
from uuid import UUID

import pytest
from fastapi.testclient import TestClient

import app.routes as routes
import app.storage as storage
from app.config import AppSettings
from app.main import app
from app.routes import get_repository
from app.lease_repo import InMemoryLeaseRepository, MetaRow

LID = UUID("6f8a9c1d-2b3e-4f50-8a12-7d9e0f1b2c3d")
NOW = datetime.now(timezone.utc)
FUTURE = NOW + timedelta(hours=1)
PAST = NOW - timedelta(hours=1)

FIXTURES = Path(__file__).parent.parent.parent / "tests" / "contract-fixtures"


def _load_fixture(name: str) -> dict:
    with (FIXTURES / f"{name}.json").open(encoding="utf-8") as f:
        return json.load(f)


def _make_zip(
    ts_dir: Path,
    filename: str = "x.zip",
    inner_bytes: bytes = b"hello-db-bytes",
) -> bytes:
    p = ts_dir / filename
    with zipfile.ZipFile(p, "w") as zf:
        zf.writestr("inner.db", inner_bytes)
    return p.read_bytes()


def _legacy_compat_settings() -> AppSettings:
    return AppSettings(
        auth_mode="legacy_compat",
        legacy_compat_acknowledged=True,
        allow_legacy_get_meta=True,
        allow_legacy_leaseless_download=True,
        rate_limit_enabled=False,
    )


def _set_legacy_compat_env(monkeypatch) -> None:
    monkeypatch.setenv("AUTH_MODE", "legacy_compat")
    monkeypatch.setenv("LEGACY_COMPAT_ACKNOWLEDGED", "true")
    monkeypatch.setenv("ALLOW_LEGACY_GET_META", "true")
    monkeypatch.setenv("ALLOW_LEGACY_LEASELESS_DOWNLOAD", "true")
    monkeypatch.delenv("STORAGE_BACKEND", raising=False)


def _client(rows, training_sets_dir: Path | str | None = None):
    repo = InMemoryLeaseRepository(rows=rows)
    app.dependency_overrides[get_repository] = lambda: repo
    app.dependency_overrides[routes.get_settings] = _legacy_compat_settings
    if training_sets_dir is not None:
        resolved = str(Path(training_sets_dir).resolve())
        app.dependency_overrides[routes.get_training_sets_dir] = lambda: resolved
    client = TestClient(app)
    return client, repo


def teardown_function():
    app.dependency_overrides.clear()


def _unsent_row(id, code, name, fname, ch, file_path: str = "x.zip"):
    return MetaRow(id=id, stock_code=code, stock_name=name, filename=fname,
                   schema_version=1, content_hash=ch, status="unsent",
                   lease_id=None, lease_expires_at=None, file_path=file_path)


def _assert_no_path_leak(resp, *forbidden_paths: Path | str) -> None:
    headers_blob = "\n".join(f"{k}:{v}" for k, v in resp.headers.items())
    for raw in forbidden_paths:
        s = str(raw)
        assert s not in resp.text, f"response body leaked path {s!r}: {resp.text!r}"
        assert s not in headers_blob, f"response headers leaked path {s!r}: {headers_blob!r}"


# ---- GET /training-sets/meta ----
def test_meta_full_returns_200_lease_response_shape():
    client, _ = _client([_unsent_row(101, "600519", "贵州茅台", "600519_202001.zip", "deadbeef"),
                         _unsent_row(102, "000001", "平安银行", "000001_202103.zip", "a0b1c2d3")])
    r = client.get("/training-sets/meta", params={"count": 5})
    assert r.status_code == 200
    body = r.json()
    # 与 lease_response_full fixture 同形（字段集 + content_hash 模式）
    full = _load_fixture("lease_response_full")
    assert set(body.keys()) == set(full.keys()) == {"lease_id", "expires_at", "sets"}
    assert len(body["sets"]) == 2
    for s in body["sets"]:
        assert set(s.keys()) == set(full["sets"][0].keys())
        # content_hash 必须符合 openapi pattern ^[0-9a-f]{8}$（响应层契约校验，review M1）
        assert re.fullmatch(r"[0-9a-f]{8}", s["content_hash"]), s["content_hash"]


def test_meta_expires_at_uses_z_suffix():
    # D4：expires_at 与冻结 fixture 一致用 ...Z（非 +00:00）
    client, _ = _client([_unsent_row(101, "600519", "贵州茅台", "x.zip", "deadbeef")])
    body = client.get("/training-sets/meta", params={"count": 1}).json()
    assert re.fullmatch(r"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z", body["expires_at"])
    # 与 fixture 的 expires_at 同格式
    assert re.fullmatch(r"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z",
                        _load_fixture("lease_response_full")["expires_at"])


def test_meta_partial_returns_200_with_fewer_sets():
    # 库存 1 行 < count=5 → 200 + sets 含 1 项（partial-200 contract-freeze）
    client, _ = _client([_unsent_row(201, "600519", "贵州茅台", "600519_201805.zip", "0f1e2d3c")])
    r = client.get("/training-sets/meta", params={"count": 5})
    assert r.status_code == 200
    assert len(r.json()["sets"]) == 1
    assert len(_load_fixture("lease_response_partial")["sets"]) == 1   # 契约门：fixture 同形


def test_meta_empty_returns_200_empty_sets():
    # 0 库存 → 200 + sets == [] （empty contract-freeze）
    client, _ = _client([])
    r = client.get("/training-sets/meta", params={"count": 5})
    assert r.status_code == 200
    assert r.json()["sets"] == [] == _load_fixture("lease_response_empty")["sets"]


def test_meta_count_out_of_bounds_rejected():
    client, _ = _client([])
    assert client.get("/training-sets/meta", params={"count": 0}).status_code == 422
    assert client.get("/training-sets/meta", params={"count": 101}).status_code == 422


# ---- POST /training-set/{id}/confirm ----
def test_confirm_valid_returns_200_ok_true():
    client, repo = _client([_unsent_row(101, "600519", "贵州茅台", "x.zip", "deadbeef")])
    client.get("/training-sets/meta", params={"count": 1})        # 拿 lease
    lid = repo._by_id(101).lease_id
    r = client.post(f"/training-set/101/confirm", params={"lease_id": str(lid)})
    assert r.status_code == 200
    assert r.json() == _load_fixture("confirm_ok") == {"ok": True}


def test_confirm_idempotent_repeat_returns_200():
    client, repo = _client([_unsent_row(101, "600519", "贵州茅台", "x.zip", "deadbeef")])
    client.get("/training-sets/meta", params={"count": 1})
    lid = str(repo._by_id(101).lease_id)
    assert client.post("/training-set/101/confirm", params={"lease_id": lid}).status_code == 200
    assert client.post("/training-set/101/confirm", params={"lease_id": lid}).status_code == 200


def test_confirm_wrong_lease_returns_409_lease_expired():
    client, repo = _client([_unsent_row(101, "600519", "贵州茅台", "x.zip", "deadbeef")])
    client.get("/training-sets/meta", params={"count": 1})
    r = client.post("/training-set/101/confirm",
                    params={"lease_id": "11111111-2222-4333-8444-555566667777"})
    assert r.status_code == 409
    assert r.json() == _load_fixture("error_lease_expired") == {"error": "lease_expired"}


def test_confirm_unknown_id_returns_404_not_found():
    client, _ = _client([])
    r = client.post("/training-set/999/confirm", params={"lease_id": str(LID)})
    assert r.status_code == 404
    assert r.json() == _load_fixture("error_not_found") == {"error": "not_found"}


def test_confirm_missing_lease_id_returns_422():
    client, _ = _client([])
    assert client.post("/training-set/101/confirm").status_code == 422


def test_confirm_malformed_lease_id_returns_422():
    client, _ = _client([])
    assert client.post("/training-set/101/confirm",
                       params={"lease_id": "not-a-uuid"}).status_code == 422


# ---- GET /training-set/{id}/download ----
def test_download_returns_zip_with_content_md5(tmp_path):
    ts_dir = tmp_path.resolve() / "ts"
    ts_dir.mkdir()
    zip_bytes = _make_zip(ts_dir, "600519.SH_1762099200.zip")
    row = _unsent_row(
        101,
        "600519",
        "贵州茅台",
        "600519.SH_1762099200.zip",
        "deadbeef",
        file_path="600519.SH_1762099200.zip",
    )
    client, _ = _client([row], training_sets_dir=ts_dir)
    r = client.get("/training-set/101/download")
    assert r.status_code == 200
    assert r.headers["content-type"] == "application/zip"
    assert r.content == zip_bytes
    expected = base64.b64encode(hashlib.md5(zip_bytes).digest()).decode()
    assert r.headers["content-md5"] == expected


def test_download_unknown_id_returns_404(tmp_path):
    ts_dir = tmp_path.resolve() / "ts"
    ts_dir.mkdir()
    client, _ = _client([], training_sets_dir=ts_dir)
    r = client.get("/training-set/999/download")
    assert r.status_code == 404
    assert r.json() == {"error": "not_found"}
    _assert_no_path_leak(r, ts_dir)


def test_download_missing_leaf_on_disk_returns_404(tmp_path):
    ts_dir = tmp_path.resolve() / "ts"
    ts_dir.mkdir()
    row = _unsent_row(101, "600519", "贵州茅台", "missing.zip", "deadbeef", file_path="missing.zip")
    client, _ = _client([row], training_sets_dir=ts_dir)
    r = client.get("/training-set/101/download")
    assert r.status_code == 404
    assert r.json() == {"error": "not_found"}
    _assert_no_path_leak(r, ts_dir)


@pytest.mark.parametrize(
    "bad_path",
    [
        "../secret.zip",
        "sub/x.zip",
        "/tmp/evil.zip",
        "a..b.zip",
        "x.zip\n",
    ],
)
def test_download_invalid_db_file_path_returns_404(tmp_path, bad_path):
    root = tmp_path.resolve()
    ts_dir = root / "ts"
    ts_dir.mkdir()
    (root / "secret.zip").write_bytes(b"secret")
    (ts_dir / "sub").mkdir()
    _make_zip(ts_dir / "sub", "x.zip")

    row = _unsent_row(101, "600519", "贵州茅台", "x.zip", "deadbeef", file_path=bad_path)
    client, _ = _client([row], training_sets_dir=ts_dir)
    r = client.get("/training-set/101/download")
    assert r.status_code == 404
    assert r.json() == {"error": "not_found"}
    _assert_no_path_leak(r, ts_dir, root)


def test_download_leaf_symlink_returns_404(tmp_path):
    root = tmp_path.resolve()
    ts_dir = root / "ts"
    ts_dir.mkdir()
    secret = root / "secret.zip"
    secret.write_bytes(b"secret")
    (ts_dir / "x.zip").symlink_to(secret)

    row = _unsent_row(101, "600519", "贵州茅台", "x.zip", "deadbeef", file_path="x.zip")
    client, _ = _client([row], training_sets_dir=ts_dir)
    r = client.get("/training-set/101/download")
    assert r.status_code == 404
    assert r.json() == {"error": "not_found"}
    _assert_no_path_leak(r, ts_dir, root)


def test_download_leaf_directory_returns_404(tmp_path):
    ts_dir = tmp_path.resolve() / "ts"
    ts_dir.mkdir()
    (ts_dir / "x.zip").mkdir()

    row = _unsent_row(101, "600519", "贵州茅台", "x.zip", "deadbeef", file_path="x.zip")
    client, _ = _client([row], training_sets_dir=ts_dir)
    r = client.get("/training-set/101/download")
    assert r.status_code == 404
    assert r.json() == {"error": "not_found"}
    _assert_no_path_leak(r, ts_dir)


def test_download_leaf_fifo_returns_404(tmp_path):
    ts_dir = tmp_path.resolve() / "ts"
    ts_dir.mkdir()
    os.mkfifo(ts_dir / "x.zip")

    row = _unsent_row(101, "600519", "贵州茅台", "x.zip", "deadbeef", file_path="x.zip")
    client, _ = _client([row], training_sets_dir=ts_dir)
    r = client.get("/training-set/101/download")
    assert r.status_code == 404
    assert r.json() == {"error": "not_found"}
    _assert_no_path_leak(r, ts_dir)


def test_download_known_id_without_training_sets_dir_returns_500_and_unknown_404():
    row = _unsent_row(101, "600519", "贵州茅台", "x.zip", "deadbeef", file_path="x.zip")
    client, _ = _client([row], training_sets_dir=None)
    app.dependency_overrides[routes.get_training_sets_dir] = lambda: None

    r_known = client.get("/training-set/101/download")
    assert r_known.status_code == 500
    assert r_known.json() == {"error": "internal_error"}

    r_unknown = client.get("/training-set/999/download")
    assert r_unknown.status_code == 404
    assert r_unknown.json() == {"error": "not_found"}


def test_download_returns_500_when_verified_root_deleted_at_runtime(monkeypatch, tmp_path):
    ts_dir = tmp_path.resolve() / "ts"
    ts_dir.mkdir()
    zip_bytes = _make_zip(ts_dir, "x.zip")

    _set_legacy_compat_env(monkeypatch)
    monkeypatch.delenv("DATABASE_URL", raising=False)
    monkeypatch.setenv("TRAINING_SETS_DIR", str(ts_dir))
    row = _unsent_row(101, "600519", "贵州茅台", "x.zip", "deadbeef", file_path="x.zip")
    app.dependency_overrides[get_repository] = lambda: InMemoryLeaseRepository(rows=[row])

    with TestClient(app) as client:
        r_ok = client.get("/training-set/101/download")
        assert r_ok.status_code == 200
        assert r_ok.content == zip_bytes

        shutil.rmtree(ts_dir)
        r_err = client.get("/training-set/101/download")
        assert r_err.status_code == 500
        assert r_err.json() == {"error": "internal_error"}
        _assert_no_path_leak(r_err, ts_dir)


def test_download_returns_500_when_verified_root_replaced_with_symlink_at_runtime(
    monkeypatch, tmp_path
):
    root = tmp_path.resolve()
    ts_dir = root / "ts"
    ts_dir.mkdir()
    zip_bytes = _make_zip(ts_dir, "x.zip")
    other_dir = root / "other"
    other_dir.mkdir()
    _make_zip(other_dir, "x.zip", inner_bytes=b"other")

    _set_legacy_compat_env(monkeypatch)
    monkeypatch.delenv("DATABASE_URL", raising=False)
    monkeypatch.setenv("TRAINING_SETS_DIR", str(ts_dir))
    row = _unsent_row(101, "600519", "贵州茅台", "x.zip", "deadbeef", file_path="x.zip")
    app.dependency_overrides[get_repository] = lambda: InMemoryLeaseRepository(rows=[row])

    with TestClient(app) as client:
        r_ok = client.get("/training-set/101/download")
        assert r_ok.status_code == 200
        assert r_ok.content == zip_bytes

        shutil.rmtree(ts_dir)
        ts_dir.symlink_to(other_dir)
        r_err = client.get("/training-set/101/download")
        assert r_err.status_code == 500
        assert r_err.json() == {"error": "internal_error"}
        _assert_no_path_leak(r_err, ts_dir, other_dir)


def test_download_returns_500_when_verified_root_replaced_with_regular_file_at_runtime(
    monkeypatch, tmp_path
):
    ts_dir = tmp_path.resolve() / "ts"
    ts_dir.mkdir()
    zip_bytes = _make_zip(ts_dir, "x.zip")

    _set_legacy_compat_env(monkeypatch)
    monkeypatch.delenv("DATABASE_URL", raising=False)
    monkeypatch.setenv("TRAINING_SETS_DIR", str(ts_dir))
    row = _unsent_row(101, "600519", "贵州茅台", "x.zip", "deadbeef", file_path="x.zip")
    app.dependency_overrides[get_repository] = lambda: InMemoryLeaseRepository(rows=[row])

    with TestClient(app) as client:
        r_ok = client.get("/training-set/101/download")
        assert r_ok.status_code == 200
        assert r_ok.content == zip_bytes

        shutil.rmtree(ts_dir)
        ts_dir.write_bytes(b"not-a-directory")
        r_err = client.get("/training-set/101/download")
        assert r_err.status_code == 500
        assert r_err.json() == {"error": "internal_error"}
        _assert_no_path_leak(r_err, ts_dir)


def test_download_returns_500_when_verified_root_replaced_with_empty_dir_at_runtime(
    monkeypatch, tmp_path
):
    root = tmp_path.resolve()
    ts_dir = root / "ts"
    ts_dir.mkdir()
    zip_bytes = _make_zip(ts_dir, "x.zip")
    moved = root / "moved"

    _set_legacy_compat_env(monkeypatch)
    monkeypatch.delenv("DATABASE_URL", raising=False)
    monkeypatch.setenv("TRAINING_SETS_DIR", str(ts_dir))
    row = _unsent_row(101, "600519", "贵州茅台", "x.zip", "deadbeef", file_path="x.zip")
    app.dependency_overrides[get_repository] = lambda: InMemoryLeaseRepository(rows=[row])

    with TestClient(app) as client:
        r_ok = client.get("/training-set/101/download")
        assert r_ok.status_code == 200
        assert r_ok.content == zip_bytes

        ts_dir.rename(moved)
        ts_dir.mkdir()
        r_err = client.get("/training-set/101/download")
        assert r_err.status_code == 500
        assert r_err.json() == {"error": "internal_error"}
        _assert_no_path_leak(r_err, ts_dir, moved)


def test_download_runtime_oserror_eio_returns_500(monkeypatch, tmp_path):
    ts_dir = tmp_path.resolve() / "ts"
    ts_dir.mkdir()
    row = _unsent_row(101, "600519", "贵州茅台", "x.zip", "deadbeef", file_path="x.zip")
    client, _ = _client([row], training_sets_dir=ts_dir)

    def _raise_eio(*args, **kwargs):
        raise OSError(errno.EIO, f"I/O error at {ts_dir}")

    monkeypatch.setattr(storage, "read_training_set_bytes_from_root", _raise_eio)
    r = client.get("/training-set/101/download")
    assert r.status_code == 500
    assert r.json() == {"error": "internal_error"}
    _assert_no_path_leak(r, ts_dir)


@pytest.mark.parametrize("op_errno", [errno.EIO, errno.EACCES, errno.EMFILE])
def test_download_operational_open_errors_not_masked_to_404_when_leaf_nonregular(
    monkeypatch,
    tmp_path,
    op_errno,
):
    import os
    from types import SimpleNamespace
    import stat

    ts_dir = tmp_path.resolve() / "ts"
    ts_dir.mkdir()
    (ts_dir / "x.zip").mkdir()  # non-regular leaf on disk
    row = _unsent_row(101, "600519", "贵州茅台", "x.zip", "deadbeef", file_path="x.zip")
    client, _ = _client([row], training_sets_dir=ts_dir)

    real_open = os.open
    real_stat = os.stat

    def _op_fail_leaf(path: str, flags: int, dir_fd: int | None = None) -> int:
        if path == "x.zip":
            raise OSError(op_errno, f"open failed {op_errno} at {ts_dir}")
        return real_open(path, flags, dir_fd=dir_fd) if dir_fd is not None else real_open(path, flags)

    def _fake_stat(path, *, dir_fd=None, follow_symlinks=True):
        if path == "x.zip" and dir_fd is not None:
            return SimpleNamespace(st_mode=stat.S_IFIFO | 0o600)
        return real_stat(path, dir_fd=dir_fd, follow_symlinks=follow_symlinks)

    monkeypatch.setattr(os, "open", _op_fail_leaf)
    monkeypatch.setattr(os, "stat", _fake_stat)
    r = client.get("/training-set/101/download")
    assert r.status_code == 500
    assert r.json() == {"error": "internal_error"}
    _assert_no_path_leak(r, ts_dir)


def test_download_bare_file_not_found_error_returns_500(monkeypatch, tmp_path):
    ts_dir = tmp_path.resolve() / "ts"
    ts_dir.mkdir()
    row = _unsent_row(101, "600519", "贵州茅台", "x.zip", "deadbeef", file_path="x.zip")
    client, _ = _client([row], training_sets_dir=ts_dir)

    def _raise_bare_fnf(*args, **kwargs):
        raise FileNotFoundError(errno.ENOENT, f"post-open/close failure at {ts_dir}")

    monkeypatch.setattr(storage, "read_training_set_bytes_from_root", _raise_bare_fnf)
    r = client.get("/training-set/101/download")
    assert r.status_code == 500
    assert r.json() == {"error": "internal_error"}
    _assert_no_path_leak(r, ts_dir)


# ---- /health 回归 ----
def test_health_still_ok():
    client, _ = _client([])
    # 提醒下一个读者：_client([]) 注入的 InMemory repo 走的是 dependency_overrides，
    # 而 current_repository_kind() 刻意**绕开** Depends 直接读模块全局。所以下面
    # "repository": "inmemory" 断的是那个没被动过的模块全局，不是这里注入的那个 repo。
    # （不是恒真断言：把 current_repository_kind() 变异成返回 "asyncpg" 这条会红。）
    assert client.get("/health").json() == {"status": "ok", "repository": "inmemory"}


def test_confirm_db_unavailable_maps_to_503_without_500() -> None:
    from app.lease_repo import LeaseRepository

    class _FailingRepo(LeaseRepository):
        async def reserve_meta(self, *args, **kwargs):
            raise ConnectionError("db unavailable")

        async def confirm(self, *args, **kwargs):
            raise ConnectionError("db unavailable")

        async def authorize_download(self, *args, **kwargs):
            raise ConnectionError("db unavailable")

        async def get_file_path(self, id: int):
            raise ConnectionError("db unavailable")

    client, _ = _client([])
    app.dependency_overrides[routes.get_repository] = lambda: _FailingRepo()
    try:
        r = client.post(
            "/training-set/101/confirm",
            params={"lease_id": "11111111-1111-4111-8111-111111111111"},
        )
        assert r.status_code == 503
        assert r.json() == {"error": "service_unavailable"}
    finally:
        app.dependency_overrides.clear()
