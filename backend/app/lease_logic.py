# backend/app/lease_logic.py
# Spec: kline_trainer_modules_v1.4.md §四 B3 (L755-808) + M0.2 (L351-393)
#       + docs/superpowers/specs/2026-12-12-p0-2-backend-cloud-ready-infra-design.md §3.2, §4.3, §5.2
#
# 纯决策层（D1）：零 fastapi / asyncpg import；host pytest 全测。
# 租约状态机的判定逻辑抽成纯函数，供 InMemory + Asyncpg 两 repo 复用（D8）。
from __future__ import annotations

from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from enum import Enum, auto
from typing import Optional
from uuid import UUID

# Lease TTL = 10 分钟（modules L376 / openapi 描述）
LEASE_TTL = timedelta(minutes=10)

# 兼容期默认匿名租户标识（保留命名空间：禁止认证 JWT sub 与其重合）
DEFAULT_TENANT_ID = "anonymous_default"


class ConfirmOutcome(Enum):
    """POST /confirm 的状态机判定结果（路由层映射成 HTTP）。"""
    NOT_FOUND = auto()      # → 404 {"error": "not_found"}
    IDEMPOTENT_OK = auto()  # → 200 {"ok": true}（已 sent 且 lease 匹配，重复确认）
    LEASE_INVALID = auto()  # → 409 {"error": "lease_expired"}（lease 不匹配、状态非法或过期）
    COMMIT_SENT = auto()    # → repo 置 sent 后 200 {"ok": true}


class DownloadOutcome(str, Enum):
    """GET /training-set/{id}/download 的租约门禁结果。"""
    NOT_FOUND = "not_found"
    LEASE_INVALID = "lease_invalid"
    AUTHORIZED = "authorized"


@dataclass(frozen=True)
class DownloadAuthorization:
    """download 门禁判定结果与关联元数据（供 Local / S3 StorageProvider 消费）。"""
    outcome: DownloadOutcome
    file_path: Optional[str] = None
    content_hash: Optional[str] = None
    lease_expires_at: Optional[datetime] = None
    lease_id: Optional[UUID] = None
    status: Optional[str] = None


@dataclass(frozen=True)
class RowState:
    """confirm / download 判定需读的租约行字段子集。"""
    status: str
    lease_id: Optional[UUID]
    lease_expires_at: Optional[datetime]


def decide_confirm(row: Optional[RowState], lease_id: UUID, now: datetime) -> ConfirmOutcome:
    """D2：confirm 状态机（字面 modules L789-803 + P0-2 completed 终态守卫）。
    判定顺序固定：not_found → idempotent(sent+匹配) → invalid(非reserved/不匹配/过期) → commit。
    幂等检查必须在过期检查之前——已 sent 行保留 lease 供幂等，其 lease_expires_at 可能已过期。"""
    if row is None:
        return ConfirmOutcome.NOT_FOUND
    if row.status == "sent" and row.lease_id == lease_id:
        return ConfirmOutcome.IDEMPOTENT_OK
    if (row.status != "reserved"
            or row.lease_id != lease_id
            or row.lease_expires_at is None
            or row.lease_expires_at < now):       # 严格 `<`（spec L800）
        return ConfirmOutcome.LEASE_INVALID
    return ConfirmOutcome.COMMIT_SENT


def decide_download(
    *,
    catalog_exists: bool,
    file_path: Optional[str],
    content_hash: Optional[str],
    row: Optional[RowState],
    lease_id: Optional[UUID],
    user_id: str,
    allow_leaseless: bool,
    now: datetime,
    default_tenant_id: str = DEFAULT_TENANT_ID,
) -> DownloadAuthorization:
    """P0-2 下载门禁纯决策（Spec §3.2 #5, §4.3, §5.2）：
    1. 公共目录无记录 → NOT_FOUND (404)
    2. 携带 lease_id → 必须存在 reserved 且未过期 (>= now) 且 lease_id 匹配的行；sent/completed 一律拒绝 (409)
    3. 未携带 lease_id → 仅在 allow_leaseless=True 且 user_id==default_tenant_id 且非 completed 时放行；其余一律 409
    """
    if not catalog_exists or file_path is None:
        return DownloadAuthorization(outcome=DownloadOutcome.NOT_FOUND)

    if lease_id is not None:
        if (
            row is not None
            and row.status == "reserved"
            and row.lease_id == lease_id
            and row.lease_expires_at is not None
            and row.lease_expires_at >= now
        ):
            return DownloadAuthorization(
                outcome=DownloadOutcome.AUTHORIZED,
                file_path=file_path,
                content_hash=content_hash,
                lease_expires_at=row.lease_expires_at,
                lease_id=row.lease_id,
                status=row.status,
            )
        return DownloadAuthorization(outcome=DownloadOutcome.LEASE_INVALID)

    if not allow_leaseless or user_id != default_tenant_id:
        return DownloadAuthorization(outcome=DownloadOutcome.LEASE_INVALID)

    if row is not None and row.status not in ("reserved", "sent", "unsent"):
        return DownloadAuthorization(outcome=DownloadOutcome.LEASE_INVALID)

    return DownloadAuthorization(
        outcome=DownloadOutcome.AUTHORIZED,
        file_path=file_path,
        content_hash=content_hash,
        lease_expires_at=None if row is None else row.lease_expires_at,
        lease_id=None if row is None else row.lease_id,
        status="unsent" if row is None else row.status,
    )


def is_meta_selectable(status: str, lease_expires_at: Optional[datetime], now: datetime) -> bool:
    """D3：GET/POST /meta 选择谓词（字面 modules L771-772）。
    status=='unsent' OR (status=='reserved' AND lease_expires_at <= now)。
    用 `<=`（与 confirm 的 `<` 不对称，按 spec 字面保留）。"""
    if status == "unsent":
        return True
    if status == "reserved" and lease_expires_at is not None:
        return lease_expires_at <= now            # 非严格 `<=`（spec L772）
    return False


def format_expires_at(dt: datetime) -> str:
    """D4：RFC3339 UTC，Z 后缀、无小数秒（如 2026-05-22T12:45:00Z），贴合冻结 contract-fixtures。
    防御性（plan-stage review H2）：先无条件转 UTC 再贴 Z——naive 视作 UTC，tz-aware 非 UTC
    先 astimezone(UTC) 换算，避免把本地/北京时区的 wall-clock 误贴 Z（B4 复用时的 footgun）。
    不用 datetime.isoformat()（多产 +00:00，偏离 fixture 字面 Z）。"""
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=timezone.utc)
    return dt.astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
