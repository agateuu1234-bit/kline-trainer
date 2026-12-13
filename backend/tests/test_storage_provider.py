# backend/tests/test_storage_provider.py
"""Spec §3.2 可插拔 StorageProvider 离线单元测试（零真实网络调用、零宿主机凭据依赖）。"""
from __future__ import annotations

import base64
import errno
import hashlib
import logging
from datetime import datetime, timedelta, timezone
from types import SimpleNamespace
from urllib.parse import parse_qs, urlsplit

import boto3
import botocore.auth
import pytest

from app.training_set_paths import (
    InvalidTrainingSetPathError,
    TrainingSetLeafNotFoundError,
    TrainingSetRootAccessError,
    verify_training_sets_root,
)

import app.storage as storage
from app.storage import (
    LocalFileTarget,
    LocalStorageProvider,
    PresignedUrlTarget,
    S3CompatibleStorageProvider,
    StorageConfigError,
    StorageLeaseExpiredError,
    StorageOperationalError,
    StorageProvider,
    compute_effective_presign_ttl,
    redact_url_for_log,
)

NOW = datetime(2026, 12, 13, 2, 0, 0, tzinfo=timezone.utc)


@pytest.fixture(autouse=True)
def _isolate_aws_env(monkeypatch, tmp_path):
    """Spec §3.2 #9：单测禁止读取宿主机 ~/.aws/* 或默认 AWS_* 环境变量。"""
    for var in (
        "AWS_ACCESS_KEY_ID",
        "AWS_SECRET_ACCESS_KEY",
        "AWS_SESSION_TOKEN",
        "AWS_PROFILE",
        "AWS_DEFAULT_PROFILE",
        "AWS_DEFAULT_REGION",
        "AWS_ROLE_ARN",
        "AWS_WEB_IDENTITY_TOKEN_FILE",
    ):
        monkeypatch.delenv(var, raising=False)
    monkeypatch.setenv("AWS_SHARED_CREDENTIALS_FILE", str(tmp_path / "missing-credentials"))
    monkeypatch.setenv("AWS_CONFIG_FILE", str(tmp_path / "missing-config"))
    monkeypatch.setenv("AWS_EC2_METADATA_DISABLED", "true")


class _RecordingS3Client:
    """包装真实离线 boto3 client，严格记录所有方法调用以断言热路径零 head/list/write。"""

    def __init__(self, inner) -> None:
        self._inner = inner
        self.calls: list[tuple[str, tuple, dict]] = []

    def generate_presigned_url(self, ClientMethod, Params=None, ExpiresIn=3600, HttpMethod=None):
        self.calls.append(
            (
                "generate_presigned_url",
                (ClientMethod,),
                {"Params": Params, "ExpiresIn": ExpiresIn, "HttpMethod": HttpMethod},
            )
        )
        return self._inner.generate_presigned_url(
            ClientMethod,
            Params=Params,
            ExpiresIn=ExpiresIn,
            HttpMethod=HttpMethod,
        )

    def __getattr__(self, name: str):
        def _forbidden(*args, **kwargs):
            self.calls.append((name, args, kwargs))
            raise AssertionError(f"Unexpected S3 client call on hot/readiness path: {name}")

        return _forbidden


def _make_offline_s3_client(
    *,
    endpoint_url: str = "http://127.0.0.1:9000",
    region_name: str = "us-east-1",
    access_key_id: str = "minioadmin",
    secret_access_key: str = "minioadminsecret",
    addressing_style: str = "path",
) -> _RecordingS3Client:
    from botocore.config import Config

    raw = boto3.client(
        "s3",
        endpoint_url=endpoint_url,
        region_name=region_name,
        aws_access_key_id=access_key_id,
        aws_secret_access_key=secret_access_key,
        aws_session_token=None,
        config=Config(
            signature_version="s3v4",
            s3={"addressing_style": addressing_style},
            request_checksum_calculation="when_required",
            response_checksum_validation="when_required",
        ),
    )
    return _RecordingS3Client(raw)


# ---- LocalStorageProvider ----


def test_local_storage_provider_reads_valid_file_and_digests(tmp_path):
    root = tmp_path / "ts"
    root.mkdir()
    payload = b"PK\x03\x04local-zip-bytes"
    (root / "600519_202401.zip").write_bytes(payload)
    normalized_root, identity = verify_training_sets_root(str(root))

    provider = LocalStorageProvider(normalized_root, expected_root_identity=identity)
    assert isinstance(provider, StorageProvider)
    assert provider.check_readiness() == (True, "local_ok")

    target = provider.resolve_download(
        "600519_202401.zip",
        content_hash="deadbeef",
        lease_expires_at=NOW + timedelta(minutes=5),
        now=NOW,
    )
    assert isinstance(target, LocalFileTarget)
    assert target.data == payload
    assert target.content_md5_b64 == base64.b64encode(hashlib.md5(payload).digest()).decode("ascii")
    assert target.sha256_hex == hashlib.sha256(payload).hexdigest()
    assert len(target.sha256_hex) == 64
    assert target.sha256_hex == target.sha256_hex.lower()
    assert target.cache_policy == "standard-v1"


def test_local_storage_provider_custom_cache_policy(tmp_path):
    root = tmp_path / "ts"
    root.mkdir()
    (root / "a.zip").write_bytes(b"zip")
    normalized_root, identity = verify_training_sets_root(str(root))

    provider = LocalStorageProvider(
        normalized_root,
        expected_root_identity=identity,
        cache_policy="no-store-v2",
    )
    target = provider.resolve_download(
        "a.zip",
        content_hash="01020304",
        lease_expires_at=None,
        now=NOW,
    )
    assert target.cache_policy == "no-store-v2"


@pytest.mark.parametrize(
    "bad_path",
    ["../secret.zip", "/etc/passwd.zip", "nested/a.zip", "a.txt", "", "..", "a..zip"],
)
def test_local_storage_provider_rejects_traversal_and_invalid_paths(tmp_path, bad_path):
    root = tmp_path / "ts"
    root.mkdir()
    normalized_root, identity = verify_training_sets_root(str(root))
    provider = LocalStorageProvider(normalized_root, expected_root_identity=identity)

    with pytest.raises(InvalidTrainingSetPathError):
        provider.resolve_download(
            bad_path,
            content_hash="deadbeef",
            lease_expires_at=NOW + timedelta(minutes=5),
            now=NOW,
        )


def test_local_storage_provider_root_identity_readiness_failure(tmp_path):
    root = tmp_path / "ts"
    root.mkdir()
    normalized_root, identity = verify_training_sets_root(str(root))

    # 1. 错误 identity 触发 readiness 失败与 resolve_download 拒绝
    wrong_identity = (identity[0], identity[1] + 99999)
    provider = LocalStorageProvider(normalized_root, expected_root_identity=wrong_identity)
    ready, reason = provider.check_readiness()
    assert ready is False
    assert reason == "local_root_identity_mismatch"

    with pytest.raises(TrainingSetRootAccessError):
        provider.resolve_download(
            "x.zip",
            content_hash="deadbeef",
            lease_expires_at=NOW + timedelta(minutes=5),
            now=NOW,
        )

    # 2. 目录被删除时 readiness 失败
    provider_ok = LocalStorageProvider(normalized_root, expected_root_identity=identity)
    root.rmdir()
    ready2, reason2 = provider_ok.check_readiness()
    assert ready2 is False
    assert reason2 == "local_root_unavailable"

    # 3. 未配置 root_dir
    provider_none = LocalStorageProvider(None)
    ready3, reason3 = provider_none.check_readiness()
    assert ready3 is False
    assert reason3 == "local_root_not_configured"


def test_local_storage_provider_uses_module_seam_for_oserror_and_fnf(monkeypatch, tmp_path):
    root = tmp_path / "ts"
    root.mkdir()
    normalized_root, identity = verify_training_sets_root(str(root))
    provider = LocalStorageProvider(normalized_root, expected_root_identity=identity)

    def _raise_eio(*args, **kwargs):
        raise OSError(errno.EIO, "disk failure")

    monkeypatch.setattr(storage, "read_training_set_bytes_from_root", _raise_eio)
    with pytest.raises(OSError) as exc_info:
        provider.resolve_download(
            "x.zip",
            content_hash="deadbeef",
            lease_expires_at=NOW + timedelta(minutes=5),
            now=NOW,
        )
    assert exc_info.value.errno == errno.EIO

    def _raise_bare_fnf(*args, **kwargs):
        raise FileNotFoundError(errno.ENOENT, "bare fnf")

    monkeypatch.setattr(storage, "read_training_set_bytes_from_root", _raise_bare_fnf)
    with pytest.raises(FileNotFoundError) as fnf_info:
        provider.resolve_download(
            "x.zip",
            content_hash="deadbeef",
            lease_expires_at=NOW + timedelta(minutes=5),
            now=NOW,
        )
    assert not isinstance(fnf_info.value, TrainingSetLeafNotFoundError)

    # 真实缺失叶子文件应抛出 TrainingSetLeafNotFoundError（供路由层映射 404）
    monkeypatch.undo()
    with pytest.raises(TrainingSetLeafNotFoundError):
        provider.resolve_download(
            "missing.zip",
            content_hash="deadbeef",
            lease_expires_at=NOW + timedelta(minutes=5),
            now=NOW,
        )


# ---- compute_effective_presign_ttl ----


def test_compute_effective_presign_ttl_clamping_and_fail_closed():
    # 上限受配置 TTL 截断
    assert compute_effective_presign_ttl(300, NOW + timedelta(seconds=600), NOW) == 300
    # 受租约剩余时间 floor 截断
    assert compute_effective_presign_ttl(300, NOW + timedelta(seconds=45, milliseconds=900), NOW) == 45
    # 边界 1 秒放行
    assert compute_effective_presign_ttl(300, NOW + timedelta(seconds=1), NOW) == 1
    # 支持非 UTC 时区感知时间
    plus8 = timezone(timedelta(hours=8))
    lease_plus8 = (NOW + timedelta(seconds=75)).astimezone(plus8)
    assert compute_effective_presign_ttl(300, lease_plus8, NOW) == 75

    # sub-1s / 刚好到期 / 已过期 / None 一律 fail-closed
    for bad_expiry in (
        None,
        NOW + timedelta(milliseconds=999),
        NOW,
        NOW - timedelta(seconds=10),
    ):
        with pytest.raises(StorageLeaseExpiredError):
            compute_effective_presign_ttl(300, bad_expiry, NOW)


# ---- S3CompatibleStorageProvider ----


def test_s3_provider_rejects_empty_static_credentials_even_if_ambient_env_set(monkeypatch):
    monkeypatch.setenv("AWS_ACCESS_KEY_ID", "ambient-key-should-be-ignored")
    monkeypatch.setenv("AWS_SECRET_ACCESS_KEY", "ambient-secret-should-be-ignored")
    monkeypatch.setenv("AWS_SESSION_TOKEN", "ambient-token-should-be-ignored")

    for bad_ak, bad_sk in [("", "sk"), ("   ", "sk"), ("ak", ""), ("ak", "   ")]:
        with pytest.raises(StorageConfigError):
            S3CompatibleStorageProvider(
                bucket="kline-bucket",
                endpoint_url="https://s3.example.com",
                region_name="us-east-1",
                access_key_id=bad_ak,
                secret_access_key=bad_sk,
                client=_make_offline_s3_client(),
            )


@pytest.mark.parametrize("bad_ttl", [0, -1, 29, 901, True])
def test_s3_provider_rejects_out_of_bounds_ttl(bad_ttl):
    with pytest.raises(StorageConfigError):
        S3CompatibleStorageProvider(
            bucket="kline-bucket",
            endpoint_url="https://s3.example.com",
            region_name="us-east-1",
            access_key_id="ak",
            secret_access_key="sk",
            presign_ttl_seconds=bad_ttl,
            client=_make_offline_s3_client(),
        )


@pytest.mark.parametrize("valid_ttl", [30, 300, 900])
def test_s3_provider_accepts_ttl_bounds(valid_ttl):
    p = S3CompatibleStorageProvider(
        bucket="kline-bucket",
        endpoint_url="https://s3.example.com",
        region_name="us-east-1",
        access_key_id="ak",
        secret_access_key="sk",
        presign_ttl_seconds=valid_ttl,
        client=_make_offline_s3_client(),
    )
    assert p.presign_ttl_seconds == valid_ttl


def test_s3_provider_strict_https_vs_loopback_http_rules():
    # strict 模式拒绝非环回 http://
    with pytest.raises(StorageConfigError):
        S3CompatibleStorageProvider(
            bucket="kline-bucket",
            endpoint_url="http://minio:9000",
            region_name="us-east-1",
            access_key_id="ak",
            secret_access_key="sk",
            strict_mode=True,
            allow_insecure_http=False,
            client=_make_offline_s3_client(),
        )

    # strict + 显式 allow_insecure_http=True 仅允许受控本地/Docker 测试环境
    p_docker = S3CompatibleStorageProvider(
        bucket="kline-bucket",
        endpoint_url="http://minio:9000",
        region_name="us-east-1",
        access_key_id="ak",
        secret_access_key="sk",
        strict_mode=True,
        allow_insecure_http=True,
        client=_make_offline_s3_client(),
    )
    assert p_docker.check_readiness() == (True, "s3_configured")

    # strict 下环回地址允许 http://
    for loopback_url in ("http://127.0.0.1:9000", "http://localhost:9000", "http://[::1]:9000"):
        p_loop = S3CompatibleStorageProvider(
            bucket="kline-bucket",
            endpoint_url=loopback_url,
            region_name="us-east-1",
            access_key_id="ak",
            secret_access_key="sk",
            strict_mode=True,
            allow_insecure_http=False,
            client=_make_offline_s3_client(endpoint_url=loopback_url),
        )
        assert p_loop.check_readiness() == (True, "s3_configured")

    # 非法 scheme / 缺失 host / URL 内嵌凭据全部拒绝
    for bad_url in (
        "ftp://s3.example.com",
        "s3://kline-bucket",
        "https://",
        "https://ak:sk@s3.example.com",
        "https://s3.example.com?foo=bar",
    ):
        with pytest.raises(StorageConfigError):
            S3CompatibleStorageProvider(
                bucket="kline-bucket",
                endpoint_url=bad_url,
                region_name="us-east-1",
                access_key_id="ak",
                secret_access_key="sk",
                client=_make_offline_s3_client(),
            )


def test_s3_provider_passes_explicit_boto3_client_config_and_ignores_ambient_creds(monkeypatch):
    monkeypatch.setenv("AWS_ACCESS_KEY_ID", "ambient-ak")
    monkeypatch.setenv("AWS_SECRET_ACCESS_KEY", "ambient-sk")
    monkeypatch.setenv("AWS_SESSION_TOKEN", "ambient-token")
    monkeypatch.setenv("AWS_PROFILE", "nonexistent-host-profile")
    monkeypatch.setenv("AWS_DEFAULT_PROFILE", "nonexistent-default")
    monkeypatch.setenv("AWS_DEFAULT_REGION", "ap-northeast-1")

    captured: list[tuple[tuple, dict]] = []
    real_session_client = boto3.session.Session.client

    def _spy_session_client(self, *args, **kwargs):
        captured.append((args, kwargs))
        return real_session_client(self, *args, **kwargs)

    monkeypatch.setattr(storage.boto3.session.Session, "client", _spy_session_client)

    provider = S3CompatibleStorageProvider(
        bucket="kline-bucket",
        endpoint_url="https://s3.example.com",
        region_name="cn-shanghai",
        access_key_id="static-ak-only",
        secret_access_key="static-sk-only",
        addressing_style="virtual",
        strict_mode=True,
    )
    assert len(captured) == 1
    args, kwargs = captured[0]
    assert args == ("s3",)
    assert kwargs["endpoint_url"] == "https://s3.example.com"
    assert kwargs["region_name"] == "cn-shanghai"
    assert kwargs["aws_access_key_id"] == "static-ak-only"
    assert kwargs["aws_secret_access_key"] == "static-sk-only"
    assert kwargs["aws_session_token"] is None
    cfg = kwargs["config"]
    assert cfg.signature_version == "s3v4"
    assert cfg.s3 == {"addressing_style": "virtual"}
    assert cfg.request_checksum_calculation == "when_required"
    assert cfg.response_checksum_validation == "when_required"

    # 确认实际冻结凭据与 repr 不泄露凭据
    frozen = provider._client._get_credentials().get_frozen_credentials()
    assert frozen.access_key == "static-ak-only"
    assert frozen.secret_key == "static-sk-only"
    assert frozen.token is None
    assert "static-ak-only" not in repr(provider)
    assert "static-sk-only" not in repr(provider)


def _freeze_botocore_clock(monkeypatch, at: datetime) -> None:
    naive_utc = at.astimezone(timezone.utc).replace(tzinfo=None)

    class _FrozenDatetime(datetime):
        @classmethod
        def utcnow(cls):
            return naive_utc

    monkeypatch.setattr(
        botocore.auth,
        "datetime",
        SimpleNamespace(datetime=_FrozenDatetime, timedelta=timedelta, timezone=timezone),
    )


def test_s3_provider_isolates_from_ambient_aws_profile_and_config_files(monkeypatch, tmp_path):
    """不 mock Session，真实构造 botocore client，验证 AWS_PROFILE 与宿主机 config/credentials 文件完全隔离。"""
    _freeze_botocore_clock(monkeypatch, NOW)
    cfg_file = tmp_path / "aws_config"
    cfg_file.write_text(
        "[profile bogus-host-profile]\n"
        "region = ap-northeast-1\n"
        "s3 =\n"
        "    addressing_style = virtual\n",
        encoding="utf-8",
    )
    creds_file = tmp_path / "aws_credentials"
    creds_file.write_text(
        "[bogus-host-profile]\n"
        "aws_access_key_id = leaked-file-ak\n"
        "aws_secret_access_key = leaked-file-sk\n",
        encoding="utf-8",
    )

    # 1. 不存在的 profile 不应触发 botocore ProfileNotFound
    monkeypatch.setenv("AWS_PROFILE", "nonexistent-host-profile")
    monkeypatch.setenv("AWS_DEFAULT_PROFILE", "nonexistent")
    monkeypatch.setenv("AWS_DEFAULT_REGION", "eu-west-1")
    provider_missing = S3CompatibleStorageProvider(
        bucket="kline-bucket",
        endpoint_url="http://127.0.0.1:9000",
        region_name="us-east-1",
        access_key_id="static-ak-1",
        secret_access_key="static-sk-1",
        addressing_style="path",
    )
    target_missing = provider_missing.resolve_download(
        "x.zip",
        content_hash="deadbeef",
        lease_expires_at=NOW + timedelta(seconds=90),
        now=NOW,
    )
    assert "static-ak-1" in target_missing.url
    cred_missing = parse_qs(urlsplit(target_missing.url).query)["X-Amz-Credential"][0]
    assert "/us-east-1/s3/aws4_request" in cred_missing

    # 2. 存在且带冲突配置的 profile 文件也不得覆盖显式静态配置
    monkeypatch.setenv("AWS_PROFILE", "bogus-host-profile")
    monkeypatch.setenv("AWS_DEFAULT_PROFILE", "bogus-host-profile")
    monkeypatch.setenv("AWS_CONFIG_FILE", str(cfg_file))
    monkeypatch.setenv("AWS_SHARED_CREDENTIALS_FILE", str(creds_file))

    provider_profiled = S3CompatibleStorageProvider(
        bucket="kline-bucket",
        endpoint_url="http://127.0.0.1:9000",
        region_name="cn-shanghai",
        access_key_id="static-ak-2",
        secret_access_key="static-sk-2",
        addressing_style="path",
    )
    assert provider_profiled._client.meta.region_name == "cn-shanghai"
    assert provider_profiled._client._client_config.s3 == {"addressing_style": "path"}
    frozen = provider_profiled._client._get_credentials().get_frozen_credentials()
    assert (frozen.access_key, frozen.secret_key, frozen.token) == ("static-ak-2", "static-sk-2", None)

    target_profiled = provider_profiled.resolve_download(
        "x.zip",
        content_hash="deadbeef",
        lease_expires_at=NOW + timedelta(seconds=90),
        now=NOW,
    )
    parsed = urlsplit(target_profiled.url)
    assert parsed.path == "/kline-bucket/x.zip"
    cred_profiled = parse_qs(parsed.query)["X-Amz-Credential"][0]
    assert "static-ak-2" in cred_profiled
    assert "leaked-file-ak" not in target_profiled.url
    assert "/cn-shanghai/s3/aws4_request" in cred_profiled


@pytest.mark.parametrize(
    ("raw_prefix", "expected_key"),
    [
        ("", "600519_202401.zip"),
        ("/", "600519_202401.zip"),
        ("training-sets", "training-sets/600519_202401.zip"),
        ("training-sets/", "training-sets/600519_202401.zip"),
        ("/prod/v3/", "prod/v3/600519_202401.zip"),
    ],
)
def test_s3_provider_key_prefix_normalization_and_only_presign_called(
    monkeypatch, raw_prefix, expected_key
):
    _freeze_botocore_clock(monkeypatch, NOW)
    rec = _make_offline_s3_client(endpoint_url="http://127.0.0.1:9000", addressing_style="path")
    provider = S3CompatibleStorageProvider(
        bucket="kline-bucket",
        endpoint_url="http://127.0.0.1:9000",
        region_name="us-east-1",
        access_key_id="minioadmin",
        secret_access_key="minioadminsecret",
        key_prefix=raw_prefix,
        presign_ttl_seconds=300,
        client=rec,
    )

    # readiness 不触发任何远端 S3 调用
    assert provider.check_readiness() == (True, "s3_configured")
    assert rec.calls == []

    target = provider.resolve_download(
        "600519_202401.zip",
        content_hash="deadbeef",
        lease_expires_at=NOW + timedelta(seconds=120),
        now=NOW,
    )
    assert isinstance(target, PresignedUrlTarget)
    assert target.expires_in == 120
    assert target.expires_at == NOW + timedelta(seconds=120)
    assert target.content_hash == "deadbeef"
    assert target.cache_policy == "standard-v1"
    assert target.sha256_hex is None

    # 严格断言：resolve_download 仅调用了 1 次 generate_presigned_url('get_object', ...)，零 head_object/list/write
    assert len(rec.calls) == 1
    method, args, kwargs = rec.calls[0]
    assert method == "generate_presigned_url"
    assert args == ("get_object",)
    assert kwargs["Params"] == {"Bucket": "kline-bucket", "Key": expected_key}
    assert kwargs["ExpiresIn"] == 120

    parsed = urlsplit(target.url)
    assert parsed.path == f"/kline-bucket/{expected_key}"
    qs = parse_qs(parsed.query)
    assert qs["X-Amz-Algorithm"] == ["AWS4-HMAC-SHA256"]
    assert qs["X-Amz-Expires"] == ["120"]
    assert "X-Amz-Signature" in qs


def test_s3_provider_rejects_unsafe_prefix_and_path_traversal():
    with pytest.raises(StorageConfigError):
        S3CompatibleStorageProvider(
            bucket="kline-bucket",
            endpoint_url="http://127.0.0.1:9000",
            region_name="us-east-1",
            access_key_id="ak",
            secret_access_key="sk",
            key_prefix="../escape",
            client=_make_offline_s3_client(),
        )

    rec = _make_offline_s3_client()
    provider = S3CompatibleStorageProvider(
        bucket="kline-bucket",
        endpoint_url="http://127.0.0.1:9000",
        region_name="us-east-1",
        access_key_id="ak",
        secret_access_key="sk",
        key_prefix="training-sets/",
        client=rec,
    )

    with pytest.raises(InvalidTrainingSetPathError):
        provider.resolve_download(
            "../other.zip",
            content_hash="deadbeef",
            lease_expires_at=NOW + timedelta(seconds=120),
            now=NOW,
        )
    assert rec.calls == []


def test_s3_provider_refuses_expired_or_sub_1s_lease_without_calling_presign():
    rec = _make_offline_s3_client()
    provider = S3CompatibleStorageProvider(
        bucket="kline-bucket",
        endpoint_url="http://127.0.0.1:9000",
        region_name="us-east-1",
        access_key_id="ak",
        secret_access_key="sk",
        client=rec,
    )

    for bad_expiry in (None, NOW, NOW - timedelta(seconds=1), NOW + timedelta(milliseconds=500)):
        with pytest.raises(StorageLeaseExpiredError):
            provider.resolve_download(
                "x.zip",
                content_hash="deadbeef",
                lease_expires_at=bad_expiry,
                now=NOW,
            )
    assert rec.calls == []


# ---- Log & Exception Redaction ----


def test_redact_url_for_log_strips_sigv4_query_and_secrets():
    raw_url = (
        "https://minioadmin:super-secret-value@s3.example.com/kline-bucket/prod/x.zip"
        "?X-Amz-Algorithm=AWS4-HMAC-SHA256"
        "&X-Amz-Credential=AKIAEXAMPLEKEY%2F20261213%2Fus-east-1%2Fs3%2Faws4_request"
        "&X-Amz-Date=20261213T020000Z"
        "&X-Amz-Expires=300"
        "&X-Amz-SignedHeaders=host"
        "&X-Amz-Security-Token=FwoGZXIvYXdzTokenSecret"
        "&X-Amz-Signature=deadbeefcafebabe1234567890"
    )
    redacted = redact_url_for_log(
        raw_url,
        secrets=("super-secret-value", "AKIAEXAMPLEKEY"),
    )
    assert "X-Amz-Signature" not in redacted
    assert "X-Amz-Credential" not in redacted
    assert "X-Amz-Security-Token" not in redacted
    assert "deadbeefcafebabe1234567890" not in redacted
    assert "FwoGZXIvYXdzTokenSecret" not in redacted
    assert "super-secret-value" not in redacted
    assert "AKIAEXAMPLEKEY" not in redacted
    assert "s3.example.com/kline-bucket/prod/x.zip" in redacted

    # 换行/引号紧跟 URL 以及短子串与长秘钥同时传入时，不得残留尾部片段
    embedded = (
        "url='https://s3.example.com/b/x.zip?X-Amz-Signature=sig1&X-Amz-Credential=cred1'\n"
        "secret=secret-full-value"
    )
    redacted_embedded = redact_url_for_log(embedded, secrets=("sec", "secret-full-value"))
    assert "X-Amz-Signature" not in redacted_embedded
    assert "X-Amz-Credential" not in redacted_embedded
    assert "secret-full-value" not in redacted_embedded
    assert "full-value" not in redacted_embedded
    assert "url='https://s3.example.com/b/x.zip'\n" in redacted_embedded


def test_s3_provider_redacts_secrets_and_presign_query_on_exception(caplog):
    secret_key = "top-secret-s3-key-xyz"
    access_key = "AKIA-TEST-ACCESS-KEY"

    class _ExplodingClient:
        def generate_presigned_url(self, *args, **kwargs):
            raise RuntimeError(
                f"sign failed for key={access_key} secret={secret_key} "
                "url=https://s3.example.com/b/k.zip?X-Amz-Signature=sig123&X-Amz-Credential=cred123&X-Amz-Security-Token=tok123"
            )

    provider = S3CompatibleStorageProvider(
        bucket="b",
        endpoint_url="https://s3.example.com",
        region_name="us-east-1",
        access_key_id=access_key,
        secret_access_key=secret_key,
        client=_ExplodingClient(),
    )

    with caplog.at_level(logging.ERROR):
        with pytest.raises(StorageOperationalError) as exc_info:
            provider.resolve_download(
                "k.zip",
                content_hash="deadbeef",
                lease_expires_at=NOW + timedelta(seconds=120),
                now=NOW,
            )

    combined = f"{exc_info.value}\n{caplog.text}"
    for forbidden in (
        secret_key,
        access_key,
        "X-Amz-Signature",
        "X-Amz-Credential",
        "X-Amz-Security-Token",
        "sig123",
        "cred123",
        "tok123",
    ):
        assert forbidden not in combined
    assert exc_info.value.__cause__ is None


def test_s3_provider_reclamps_and_resigns_once_on_x_amz_date_drift():
    calls: list[int] = []

    class _DriftedClient:
        def generate_presigned_url(self, ClientMethod, Params=None, ExpiresIn=3600, HttpMethod=None):
            del ClientMethod, Params, HttpMethod
            calls.append(ExpiresIn)
            return (
                "https://s3.example.com/b/x.zip"
                "?X-Amz-Algorithm=AWS4-HMAC-SHA256"
                "&X-Amz-Date=20261213T020010Z"
                f"&X-Amz-Expires={ExpiresIn}"
                "&X-Amz-Signature=sig"
            )

    provider = S3CompatibleStorageProvider(
        bucket="b",
        endpoint_url="https://s3.example.com",
        region_name="us-east-1",
        access_key_id="ak",
        secret_access_key="sk",
        presign_ttl_seconds=300,
        client=_DriftedClient(),
    )

    lease_expires_at = NOW + timedelta(seconds=30, milliseconds=500)
    target = provider.resolve_download(
        "x.zip",
        content_hash="deadbeef",
        lease_expires_at=lease_expires_at,
        now=NOW,
    )
    assert calls == [30, 20]
    assert target.expires_in == 20
    assert target.expires_at == datetime(2026, 12, 13, 2, 0, 30, tzinfo=timezone.utc)
    assert target.expires_at <= lease_expires_at
    assert "X-Amz-Expires=20" in target.url


def test_s3_provider_raises_lease_expired_when_x_amz_date_drift_leaves_sub_1s():
    calls: list[int] = []

    class _Sub1sDriftedClient:
        def generate_presigned_url(self, ClientMethod, Params=None, ExpiresIn=3600, HttpMethod=None):
            del ClientMethod, Params, HttpMethod
            calls.append(ExpiresIn)
            return (
                "https://s3.example.com/b/x.zip"
                "?X-Amz-Date=20261213T020010Z"
                f"&X-Amz-Expires={ExpiresIn}"
            )

    provider = S3CompatibleStorageProvider(
        bucket="b",
        endpoint_url="https://s3.example.com",
        region_name="us-east-1",
        access_key_id="ak",
        secret_access_key="sk",
        presign_ttl_seconds=300,
        client=_Sub1sDriftedClient(),
    )

    with pytest.raises(StorageLeaseExpiredError):
        provider.resolve_download(
            "x.zip",
            content_hash="deadbeef",
            lease_expires_at=NOW + timedelta(seconds=10, milliseconds=500),
            now=NOW,
        )
    assert calls == [10]

    # 若第一次重签把 TTL 截断后，第二次签名 X-Amz-Date 进一步漂移至剩余 <1s，同样必须拒绝
    seq_calls: list[int] = []

    class _SecondSignExpiredClient:
        def generate_presigned_url(self, ClientMethod, Params=None, ExpiresIn=3600, HttpMethod=None):
            del ClientMethod, Params, HttpMethod
            seq_calls.append(ExpiresIn)
            amz_date = "20261213T020005Z" if len(seq_calls) == 1 else "20261213T020010Z"
            return (
                "https://s3.example.com/b/x.zip"
                f"?X-Amz-Date={amz_date}"
                f"&X-Amz-Expires={ExpiresIn}"
            )

    provider2 = S3CompatibleStorageProvider(
        bucket="b",
        endpoint_url="https://s3.example.com",
        region_name="us-east-1",
        access_key_id="ak",
        secret_access_key="sk",
        presign_ttl_seconds=300,
        client=_SecondSignExpiredClient(),
    )
    with pytest.raises(StorageLeaseExpiredError):
        provider2.resolve_download(
            "x.zip",
            content_hash="deadbeef",
            lease_expires_at=NOW + timedelta(seconds=10, milliseconds=500),
            now=NOW,
        )
    assert seq_calls == [10, 5]


def test_s3_provider_falls_back_to_now_when_x_amz_date_absent():
    class _SyntheticClient:
        def generate_presigned_url(self, ClientMethod, Params=None, ExpiresIn=3600, HttpMethod=None):
            del ClientMethod, Params, HttpMethod
            return f"https://s3.example.com/b/x.zip?ttl={ExpiresIn}"

    provider = S3CompatibleStorageProvider(
        bucket="b",
        endpoint_url="https://s3.example.com",
        region_name="us-east-1",
        access_key_id="ak",
        secret_access_key="sk",
        presign_ttl_seconds=300,
        client=_SyntheticClient(),
    )
    lease_expires_at = NOW + timedelta(seconds=45, milliseconds=900)
    target = provider.resolve_download(
        "x.zip",
        content_hash="deadbeef",
        lease_expires_at=lease_expires_at,
        now=NOW,
    )
    assert target.expires_in == 45
    assert target.expires_at == NOW + timedelta(seconds=45)
    assert target.expires_at <= lease_expires_at

