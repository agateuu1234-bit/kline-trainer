# backend/app/storage.py
# Spec: docs/superpowers/specs/2026-12-12-p0-2-backend-cloud-ready-infra-design.md §3.1, §3.2, §7.2
"""可插拔只读训练组下载存储抽象（LocalStorageProvider & S3CompatibleStorageProvider）。"""
from __future__ import annotations

import base64
import hashlib
import ipaddress
import logging
import re
from abc import ABC, abstractmethod
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from typing import Any, Iterable, Optional, Union
from urllib.parse import parse_qsl, quote, urlencode, urlsplit, urlunsplit

import boto3
import boto3.session
import botocore.session
from botocore.config import Config

from app.training_set_paths import (
    TrainingSetRootAccessError,
    TrainingSetRootError,
    read_training_set_bytes_from_root,
    validate_relative_file_path,
    verify_training_sets_root,
)

logger = logging.getLogger(__name__)

DEFAULT_CACHE_POLICY = "standard-v1"
MIN_PRESIGN_TTL_SECONDS = 30
MAX_PRESIGN_TTL_SECONDS = 900
DEFAULT_PRESIGN_TTL_SECONDS = 300
VALID_ADDRESSING_STYLES = frozenset({"path", "virtual", "auto"})

_SENSITIVE_QUERY_KEYS = frozenset(
    {
        "x-amz-signature",
        "x-amz-credential",
        "x-amz-security-token",
        "x-amz-algorithm",
        "x-amz-date",
        "x-amz-expires",
        "x-amz-signedheaders",
        "awsaccesskeyid",
        "signature",
        "security-token",
    }
)
_EMBEDDED_URL_RE = re.compile(r"https?://[^\s'\"<>]+", re.IGNORECASE)


class StorageError(Exception):
    """存储层异常基类。"""


class StorageConfigError(StorageError, ValueError):
    """存储配置校验失败（启动或构造阶段 fail-closed）。"""


class StorageLeaseExpiredError(StorageError):
    """租约已过期或剩余有效时间不足 1 秒，拒绝签发下载凭证。"""


class StorageOperationalError(StorageError):
    """对象存储签名/操作运行时异常（已脱敏，不含敏感凭据或完整预签名 query）。"""


@dataclass(frozen=True)
class LocalFileTarget:
    """本地文件读取结果及完整性校验元数据。"""

    data: bytes
    content_md5_b64: str
    sha256_hex: str
    cache_policy: str


@dataclass(frozen=True)
class PresignedUrlTarget:
    """S3 兼容对象存储预签名下载目标。"""

    url: str
    expires_in: int
    expires_at: datetime
    content_hash: str
    cache_policy: str
    sha256_hex: Optional[str] = None


class StorageProvider(ABC):
    """训练组只读下载存储提供者抽象接口。"""

    @abstractmethod
    def resolve_download(
        self,
        file_path: str,
        *,
        content_hash: Optional[str],
        lease_expires_at: Optional[datetime],
        now: datetime,
    ) -> Union[LocalFileTarget, PresignedUrlTarget]:
        """解析已通过租约授权的相对路径并返回本地字节或短时预签名目标。"""

    @abstractmethod
    def check_readiness(self) -> tuple[bool, str]:
        """检查存储提供者就绪状态（不得向远端对象存储发起高频探活请求）。"""


def _as_utc(dt: datetime) -> datetime:
    if dt.tzinfo is None:
        return dt.replace(tzinfo=timezone.utc)
    return dt.astimezone(timezone.utc)


def _validate_presign_ttl_seconds(presign_ttl_seconds: int) -> int:
    if (
        isinstance(presign_ttl_seconds, bool)
        or not isinstance(presign_ttl_seconds, int)
        or not (MIN_PRESIGN_TTL_SECONDS <= presign_ttl_seconds <= MAX_PRESIGN_TTL_SECONDS)
    ):
        raise StorageConfigError(
            f"S3_PRESIGN_TTL_SECONDS 必须在 {MIN_PRESIGN_TTL_SECONDS}..{MAX_PRESIGN_TTL_SECONDS} 之间"
        )
    return presign_ttl_seconds


def _remaining_whole_seconds(lease_expires_at: datetime, reference_now: datetime) -> int:
    return (_as_utc(lease_expires_at) - _as_utc(reference_now)) // timedelta(seconds=1)


def compute_effective_presign_ttl(
    presign_ttl_seconds: int,
    lease_expires_at: Optional[datetime],
    now: datetime,
) -> int:
    """按 Spec §3.2 #4 计算并截断单次预签名有效秒数；过期或不足 1 秒时 fail-closed。"""
    ttl_seconds = _validate_presign_ttl_seconds(presign_ttl_seconds)
    if lease_expires_at is None:
        raise StorageLeaseExpiredError("缺少租约过期时间，拒绝签发预签名 URL")

    remaining_seconds = _remaining_whole_seconds(lease_expires_at, now)
    if remaining_seconds < 1:
        raise StorageLeaseExpiredError("租约已过期或剩余不足 1 秒，拒绝签发预签名 URL")

    return min(ttl_seconds, remaining_seconds)


def _extract_amz_signed_at(url: str) -> Optional[datetime]:
    parsed = urlsplit(url)
    for key, value in parse_qsl(parsed.query, keep_blank_values=True):
        if key.lower() == "x-amz-date" and value:
            try:
                return datetime.strptime(value, "%Y%m%dT%H%M%SZ").replace(tzinfo=timezone.utc)
            except ValueError:
                raise StorageOperationalError(
                    "S3 presigned URL contains invalid X-Amz-Date"
                ) from None
    return None


def _strip_single_url_sensitive_parts(raw_url: str) -> str:
    parsed = urlsplit(raw_url)
    netloc = parsed.netloc
    if "@" in netloc:
        netloc = netloc.rsplit("@", 1)[1]

    if parsed.query:
        kept_pairs = [
            (k, v)
            for k, v in parse_qsl(parsed.query, keep_blank_values=True)
            if k.lower() not in _SENSITIVE_QUERY_KEYS
        ]
        cleaned_query = urlencode(kept_pairs)
    else:
        cleaned_query = ""

    return urlunsplit((parsed.scheme, netloc, parsed.path, cleaned_query, ""))


def redact_url_for_log(text_or_url: str, *, secrets: Iterable[str] = ()) -> str:
    """剥离预签名 URL 中的 SigV4 敏感 query/userinfo 及显式凭据串，确保日志/异常安全。"""
    if not text_or_url:
        return ""

    result = _EMBEDDED_URL_RE.sub(
        lambda m: _strip_single_url_sensitive_parts(m.group(0)),
        text_or_url,
    )

    for secret in sorted((s for s in secrets if s), key=len, reverse=True):
        result = result.replace(secret, "[REDACTED]")
        encoded = quote(secret, safe="")
        if encoded and encoded != secret:
            result = result.replace(encoded, "[REDACTED]")
    return result


def _validate_cache_policy(cache_policy: str) -> str:
    if not isinstance(cache_policy, str) or not cache_policy.strip():
        raise StorageConfigError("cache_policy 必须为非空字符串")
    return cache_policy.strip()


def _is_loopback_host(hostname: str) -> bool:
    if hostname.lower() == "localhost":
        return True
    try:
        return ipaddress.ip_address(hostname).is_loopback
    except ValueError:
        return False


def _validate_endpoint_url(
    endpoint_url: str,
    *,
    strict_mode: bool,
    allow_insecure_http: bool,
) -> str:
    if not isinstance(endpoint_url, str) or not endpoint_url.strip():
        raise StorageConfigError("S3_ENDPOINT_URL 不能为空")
    cleaned = endpoint_url.strip()
    parsed = urlsplit(cleaned)
    scheme = parsed.scheme.lower()
    if scheme not in ("http", "https"):
        raise StorageConfigError(f"S3_ENDPOINT_URL scheme 仅支持 http/https: {scheme!r}")
    if not parsed.hostname:
        raise StorageConfigError("S3_ENDPOINT_URL 缺少合法主机名")
    if parsed.username is not None or parsed.password is not None:
        raise StorageConfigError("S3_ENDPOINT_URL 禁止内嵌凭据")
    if parsed.query or parsed.fragment:
        raise StorageConfigError("S3_ENDPOINT_URL 禁止携带 query 或 fragment")

    if scheme == "http" and strict_mode:
        if not _is_loopback_host(parsed.hostname) and not allow_insecure_http:
            raise StorageConfigError(
                "AUTH_MODE=strict 下非环回 S3 端点必须使用 https://（或显式启用测试开关）"
            )
    return cleaned


def _normalize_key_prefix(key_prefix: str) -> str:
    if not isinstance(key_prefix, str):
        raise StorageConfigError("S3_KEY_PREFIX 必须为字符串")
    if "\x00" in key_prefix or "\\" in key_prefix:
        raise StorageConfigError("S3_KEY_PREFIX 包含非法字符")
    parts = [part for part in key_prefix.strip("/").split("/") if part]
    if any(part in (".", "..") for part in parts):
        raise StorageConfigError("S3_KEY_PREFIX 禁止包含 '.' 或 '..' 分量")
    return ("/".join(parts) + "/") if parts else ""


class LocalStorageProvider(StorageProvider):
    """基于本地目录无跟随读取的训练组存储实现（复用 training_set_paths 安全边界）。"""

    def __init__(
        self,
        root_dir: Optional[str],
        *,
        expected_root_identity: Optional[tuple[int, int]] = None,
        cache_policy: str = DEFAULT_CACHE_POLICY,
    ) -> None:
        self.root_dir = root_dir
        self.expected_root_identity = expected_root_identity
        self.cache_policy = _validate_cache_policy(cache_policy)

    def resolve_download(
        self,
        file_path: str,
        *,
        content_hash: Optional[str],
        lease_expires_at: Optional[datetime],
        now: datetime,
    ) -> LocalFileTarget:
        del content_hash, lease_expires_at, now
        validated_name = validate_relative_file_path(file_path)
        if self.root_dir is None:
            raise TrainingSetRootAccessError("TRAINING_SETS_DIR 未配置")

        # 显式经由模块全局调用，保留 test_routes / 单元测试的故障注入接缝
        data = read_training_set_bytes_from_root(
            self.root_dir,
            validated_name,
            expected_root_identity=self.expected_root_identity,
        )
        content_md5_b64 = base64.b64encode(hashlib.md5(data).digest()).decode("ascii")
        sha256_hex = hashlib.sha256(data).hexdigest()
        return LocalFileTarget(
            data=data,
            content_md5_b64=content_md5_b64,
            sha256_hex=sha256_hex,
            cache_policy=self.cache_policy,
        )

    def check_readiness(self) -> tuple[bool, str]:
        if self.root_dir is None:
            return False, "local_root_not_configured"
        try:
            _, actual_identity = verify_training_sets_root(self.root_dir)
        except (TrainingSetRootError, OSError):
            return False, "local_root_unavailable"

        if self.expected_root_identity is not None and actual_identity != self.expected_root_identity:
            return False, "local_root_identity_mismatch"
        return True, "local_ok"


class S3CompatibleStorageProvider(StorageProvider):
    """S3v4 只读预签名 URL 存储实现（静态凭据隔离、无热路径 Head/List 调用）。"""

    def __init__(
        self,
        *,
        bucket: str,
        endpoint_url: str,
        region_name: str,
        access_key_id: str,
        secret_access_key: str,
        key_prefix: str = "",
        presign_ttl_seconds: int = DEFAULT_PRESIGN_TTL_SECONDS,
        addressing_style: str = "path",
        cache_policy: str = DEFAULT_CACHE_POLICY,
        strict_mode: bool = True,
        allow_insecure_http: bool = False,
        client: Optional[Any] = None,
    ) -> None:
        if not isinstance(bucket, str) or not bucket.strip() or "/" in bucket.strip():
            raise StorageConfigError("S3_BUCKET 必须为非空且不含 '/' 的桶名")
        if not isinstance(region_name, str) or not region_name.strip():
            raise StorageConfigError("S3_REGION 不能为空")
        if not isinstance(access_key_id, str) or not access_key_id.strip():
            raise StorageConfigError("S3_ACCESS_KEY_ID 必须为非空静态凭据")
        if not isinstance(secret_access_key, str) or not secret_access_key.strip():
            raise StorageConfigError("S3_SECRET_ACCESS_KEY 必须为非空静态凭据")
        validated_ttl = _validate_presign_ttl_seconds(presign_ttl_seconds)
        if addressing_style not in VALID_ADDRESSING_STYLES:
            raise StorageConfigError(
                f"S3_ADDRESSING_STYLE 必须为 {sorted(VALID_ADDRESSING_STYLES)} 之一"
            )

        self.bucket = bucket.strip()
        self.region_name = region_name.strip()
        self.endpoint_url = _validate_endpoint_url(
            endpoint_url,
            strict_mode=strict_mode,
            allow_insecure_http=allow_insecure_http,
        )
        self.key_prefix = _normalize_key_prefix(key_prefix)
        self.presign_ttl_seconds = validated_ttl
        self.addressing_style = addressing_style
        self.cache_policy = _validate_cache_policy(cache_policy)
        self.strict_mode = strict_mode
        self.allow_insecure_http = allow_insecure_http
        self._secret_values = (access_key_id, secret_access_key)

        if client is not None:
            self._client = client
        else:
            boto_config = Config(
                signature_version="s3v4",
                s3={"addressing_style": addressing_style},
                request_checksum_calculation="when_required",
                response_checksum_validation="when_required",
            )
            # 构造完全隔离的 botocore/boto3 Session，禁用 AWS_PROFILE / ~/.aws/* / 默认区域环境查找
            isolated_botocore_session = botocore.session.Session(
                session_vars={
                    "profile": (None, None, None, None),
                    "config_file": (None, None, None, None),
                    "credentials_file": (None, None, None, None),
                    "region": ("region", None, None, None),
                }
            )
            isolated_session = boto3.session.Session(botocore_session=isolated_botocore_session)
            self._client = isolated_session.client(
                "s3",
                endpoint_url=self.endpoint_url,
                region_name=self.region_name,
                aws_access_key_id=access_key_id,
                aws_secret_access_key=secret_access_key,
                aws_session_token=None,
                config=boto_config,
            )

    def __repr__(self) -> str:
        return (
            f"S3CompatibleStorageProvider(bucket={self.bucket!r}, "
            f"endpoint_url={self.endpoint_url!r}, region_name={self.region_name!r}, "
            f"key_prefix={self.key_prefix!r}, addressing_style={self.addressing_style!r})"
        )

    def _presign_get_object(self, object_key: str, ttl_seconds: int) -> str:
        try:
            return self._client.generate_presigned_url(
                "get_object",
                Params={"Bucket": self.bucket, "Key": object_key},
                ExpiresIn=ttl_seconds,
            )
        except Exception as exc:
            sanitized_err = redact_url_for_log(str(exc), secrets=self._secret_values)
            logger.error(
                "S3 预签名生成失败: bucket=%s key=%s error=%s detail=%s",
                self.bucket,
                object_key,
                type(exc).__name__,
                sanitized_err,
            )
            raise StorageOperationalError(
                f"S3 presign failed for key={object_key}: {type(exc).__name__}"
            ) from None

    def resolve_download(
        self,
        file_path: str,
        *,
        content_hash: Optional[str],
        lease_expires_at: Optional[datetime],
        now: datetime,
    ) -> PresignedUrlTarget:
        validated_name = validate_relative_file_path(file_path)
        now_utc = _as_utc(now)
        lease_expiry_utc = _as_utc(lease_expires_at) if lease_expires_at is not None else None
        effective_ttl = compute_effective_presign_ttl(
            self.presign_ttl_seconds,
            lease_expiry_utc,
            now_utc,
        )
        assert lease_expiry_utc is not None
        object_key = f"{self.key_prefix}{validated_name}"

        url = self._presign_get_object(object_key, effective_ttl)
        signed_at = _extract_amz_signed_at(url)
        if signed_at is not None:
            if signed_at + timedelta(seconds=effective_ttl) > lease_expiry_utc:
                reclamped_ttl = _remaining_whole_seconds(lease_expiry_utc, signed_at)
                if reclamped_ttl < 1:
                    raise StorageLeaseExpiredError(
                        "租约已过期或剩余不足 1 秒，拒绝签发预签名 URL"
                    )
                effective_ttl = min(effective_ttl, reclamped_ttl)
                url = self._presign_get_object(object_key, effective_ttl)
                final_signed_at = _extract_amz_signed_at(url)
                signed_at = final_signed_at if final_signed_at is not None else signed_at
                if _remaining_whole_seconds(lease_expiry_utc, signed_at) < 1:
                    raise StorageLeaseExpiredError(
                        "租约已过期或剩余不足 1 秒，拒绝签发预签名 URL"
                    )
                expires_at = signed_at + timedelta(seconds=effective_ttl)
                if expires_at > lease_expiry_utc:
                    raise StorageLeaseExpiredError(
                        "对象存储签名时间漂移导致预签名过期时间超出租约有效期"
                    )
            else:
                expires_at = signed_at + timedelta(seconds=effective_ttl)
        else:
            expires_at = now_utc + timedelta(seconds=effective_ttl)

        return PresignedUrlTarget(
            url=url,
            expires_in=effective_ttl,
            expires_at=expires_at,
            content_hash=content_hash or "",
            cache_policy=self.cache_policy,
            sha256_hex=None,
        )

    def check_readiness(self) -> tuple[bool, str]:
        if self._client is None or not self.bucket or not self.endpoint_url:
            return False, "s3_not_configured"
        return True, "s3_configured"
