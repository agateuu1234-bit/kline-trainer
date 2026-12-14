# backend/app/lease_repo.py
# Spec: kline_trainer_modules_v1.4.md §四 B3 (L763-803)
#       + docs/superpowers/specs/2026-12-12-p0-2-backend-cloud-ready-infra-design.md §5.1-§5.3
#
# Repository 抽象（D1/D8）：
#   - LeaseRepository：路由依赖的多租户异步协议
#   - InMemoryLeaseRepository：一等真实现（公共只读目录 + 稀疏 user_training_sets 租约字典）
#   - AsyncpgLeaseRepository：薄 raw-SQL 壳（CI 不单测，真实 PG 15.12 集成；asyncpg 局部 import）
from __future__ import annotations

from abc import ABC, abstractmethod
from dataclasses import dataclass
from datetime import datetime, timezone
from typing import Any, Optional
from uuid import UUID

from app.auth import is_managed_user_id
from app.lease_logic import (
    DEFAULT_TENANT_ID,
    ConfirmOutcome,
    DownloadAuthorization,
    DownloadOutcome,
    RowState,
    decide_confirm,
    decide_download,
    is_meta_selectable,
)
from app.scheduler_logic import is_expired_reserved

# meta 响应需返回的 6 字段（对齐 openapi TrainingSetMetaItem / contract-fixtures）
_META_FIELDS = ("id", "stock_code", "stock_name", "filename", "schema_version", "content_hash")


@dataclass
class MetaRow:
    """公共只读目录行的内存表示（InMemory fake 用；保留 compat 字段便于旧测试夹具构造）。"""
    id: int
    stock_code: str
    stock_name: str
    filename: str
    schema_version: int
    content_hash: str
    status: str = "unsent"
    lease_id: Optional[UUID] = None
    lease_expires_at: Optional[datetime] = None
    file_path: str = ""
    reserved_at: Optional[datetime] = None


@dataclass
class UserLeaseState:
    """public.user_training_sets 行的内存表示（稀疏关联表：未出现行即未抽取）。"""
    user_id: str
    training_set_id: int
    status: str
    lease_id: UUID
    leased_at: datetime
    lease_expires_at: datetime
    completed_at: Optional[datetime] = None
    updated_at: Optional[datetime] = None


class ManagedUserInactiveError(Exception):
    """Raised when a managed user account does not exist or is not active."""


class LeaseRepository(ABC):
    """路由依赖的多租户租约仓储协议。InMemory + Asyncpg 两实现。"""

    @abstractmethod
    async def reserve_meta(
        self,
        count: int,
        lease_id: UUID,
        expires_at: datetime,
        now: datetime,
        *,
        user_id: str = DEFAULT_TENANT_ID,
    ) -> list[dict]:
        """按 user_id 选 <=count 个可预占公共目录项，写入/覆写稀疏租约行，返回 meta 字段 dict 列表。"""

    @abstractmethod
    async def confirm(
        self,
        training_set_id: int,
        lease_id: UUID,
        now: datetime,
        *,
        user_id: str = DEFAULT_TENANT_ID,
    ) -> ConfirmOutcome:
        """D2/D8：按 (user_id, training_set_id) 原子读取+判定+更新为 sent，返回 ConfirmOutcome。"""

    @abstractmethod
    async def authorize_download(
        self,
        training_set_id: int,
        *,
        lease_id: Optional[UUID],
        user_id: str = DEFAULT_TENANT_ID,
        allow_leaseless: bool = False,
        now: Optional[datetime] = None,
        default_tenant_id: str = DEFAULT_TENANT_ID,
    ) -> DownloadAuthorization:
        """download 授权判定：校验公共目录存在与 (user_id, training_set_id, lease_id) 租约合法性。"""

    @abstractmethod
    async def get_file_path(self, id: int) -> Optional[str]:
        """compat download 用：返回相对训练组根目录的规范 zip 文件名，目录项不存在返 None。"""


class InMemoryLeaseRepository(LeaseRepository):
    """一等内存实现（无 PG 也能跑全状态机；严格模拟公共只读目录 + 稀疏 user_training_sets）。"""

    def __init__(
        self,
        rows: Optional[list[MetaRow]] = None,
        leases: Optional[list[UserLeaseState]] = None,
        *,
        auth_repo: Optional[Any] = None,
    ) -> None:
        self._rows: list[MetaRow] = []
        self._leases: dict[tuple[str, int], UserLeaseState] = {}
        self._auth_repo = auth_repo
        for r in rows or []:
            if r.status in ("reserved", "sent", "completed") and r.lease_id is not None:
                leased_at = r.reserved_at or r.lease_expires_at or datetime.now(timezone.utc)
                lease_expires_at = r.lease_expires_at or leased_at
                self._leases[(DEFAULT_TENANT_ID, r.id)] = UserLeaseState(
                    user_id=DEFAULT_TENANT_ID,
                    training_set_id=r.id,
                    status=r.status,
                    lease_id=r.lease_id,
                    leased_at=leased_at,
                    lease_expires_at=lease_expires_at,
                    completed_at=leased_at if r.status == "completed" else None,
                    updated_at=leased_at,
                )
            # 公共目录行始终保持无租约只读态，租约状态只存 _leases
            self._rows.append(
                MetaRow(
                    id=r.id,
                    stock_code=r.stock_code,
                    stock_name=r.stock_name,
                    filename=r.filename,
                    schema_version=r.schema_version,
                    content_hash=r.content_hash,
                    status="unsent",
                    lease_id=None,
                    lease_expires_at=None,
                    file_path=r.file_path,
                    reserved_at=None,
                )
            )
        for lease in leases or []:
            self._leases[(lease.user_id, lease.training_set_id)] = UserLeaseState(
                user_id=lease.user_id,
                training_set_id=lease.training_set_id,
                status=lease.status,
                lease_id=lease.lease_id,
                leased_at=lease.leased_at,
                lease_expires_at=lease.lease_expires_at,
                completed_at=lease.completed_at,
                updated_at=lease.updated_at or lease.leased_at,
            )

    def set_auth_repo(self, auth_repo: Optional[Any]) -> None:
        self._auth_repo = auth_repo

    def _ensure_managed_user_active(self, user_id: str) -> None:
        if (
            self._auth_repo is not None
            and is_managed_user_id(user_id)
            and not self._auth_repo.is_user_active_sync(user_id)
        ):
            raise ManagedUserInactiveError(user_id)

    def _catalog_by_id(self, training_set_id: int) -> Optional[MetaRow]:
        return next((r for r in self._rows if r.id == training_set_id), None)

    def get_user_lease(
        self,
        training_set_id: int,
        user_id: str = DEFAULT_TENANT_ID,
    ) -> Optional[UserLeaseState]:
        return self._leases.get((user_id, training_set_id))

    def _by_id(self, id: int, user_id: str = DEFAULT_TENANT_ID) -> Optional[MetaRow]:
        """兼容视图：组合公共目录字段与目标租户的稀疏租约行。"""
        cat = self._catalog_by_id(id)
        if cat is None:
            return None
        lease = self._leases.get((user_id, id))
        if lease is None:
            return MetaRow(
                id=cat.id,
                stock_code=cat.stock_code,
                stock_name=cat.stock_name,
                filename=cat.filename,
                schema_version=cat.schema_version,
                content_hash=cat.content_hash,
                status="unsent",
                lease_id=None,
                lease_expires_at=None,
                file_path=cat.file_path,
                reserved_at=None,
            )
        return MetaRow(
            id=cat.id,
            stock_code=cat.stock_code,
            stock_name=cat.stock_name,
            filename=cat.filename,
            schema_version=cat.schema_version,
            content_hash=cat.content_hash,
            status=lease.status,
            lease_id=lease.lease_id,
            lease_expires_at=lease.lease_expires_at,
            file_path=cat.file_path,
            reserved_at=lease.leased_at,
        )

    async def reserve_meta(
        self,
        count: int,
        lease_id: UUID,
        expires_at: datetime,
        now: datetime,
        *,
        user_id: str = DEFAULT_TENANT_ID,
    ) -> list[dict]:
        self._ensure_managed_user_active(user_id)
        picked: list[dict] = []
        if count <= 0:
            return picked
        for r in self._rows:                       # 按插入序（≈ created_at, id ORDER BY）
            if len(picked) >= count:
                break
            lease = self._leases.get((user_id, r.id))
            cur_status = "unsent" if lease is None else lease.status
            cur_exp = None if lease is None else lease.lease_expires_at
            if is_meta_selectable(cur_status, cur_exp, now):
                self._leases[(user_id, r.id)] = UserLeaseState(
                    user_id=user_id,
                    training_set_id=r.id,
                    status="reserved",
                    lease_id=lease_id,
                    leased_at=now,
                    lease_expires_at=expires_at,
                    completed_at=None,
                    updated_at=now,
                )
                picked.append({k: getattr(r, k) for k in _META_FIELDS})
        return picked

    async def confirm(
        self,
        training_set_id: int,
        lease_id: UUID,
        now: datetime,
        *,
        user_id: str = DEFAULT_TENANT_ID,
    ) -> ConfirmOutcome:
        self._ensure_managed_user_active(user_id)
        if self._catalog_by_id(training_set_id) is None:
            return ConfirmOutcome.NOT_FOUND
        lease = self._leases.get((user_id, training_set_id))
        row_state = (
            RowState(status="unsent", lease_id=None, lease_expires_at=None)
            if lease is None
            else RowState(lease.status, lease.lease_id, lease.lease_expires_at)
        )
        outcome = decide_confirm(row_state, lease_id, now)
        if outcome is ConfirmOutcome.COMMIT_SENT and lease is not None:
            lease.status = "sent"
            lease.updated_at = now
        return outcome

    async def authorize_download(
        self,
        training_set_id: int,
        *,
        lease_id: Optional[UUID],
        user_id: str = DEFAULT_TENANT_ID,
        allow_leaseless: bool = False,
        now: Optional[datetime] = None,
        default_tenant_id: str = DEFAULT_TENANT_ID,
    ) -> DownloadAuthorization:
        self._ensure_managed_user_active(user_id)
        effective_now = datetime.now(timezone.utc) if now is None else now
        cat = self._catalog_by_id(training_set_id)
        if cat is None:
            return decide_download(
                catalog_exists=False,
                file_path=None,
                content_hash=None,
                row=None,
                lease_id=lease_id,
                user_id=user_id,
                allow_leaseless=allow_leaseless,
                now=effective_now,
                default_tenant_id=default_tenant_id,
            )
        lease = self._leases.get((user_id, training_set_id))
        row_state = (
            None
            if lease is None
            else RowState(lease.status, lease.lease_id, lease.lease_expires_at)
        )
        return decide_download(
            catalog_exists=True,
            file_path=cat.file_path,
            content_hash=cat.content_hash,
            row=row_state,
            lease_id=lease_id,
            user_id=user_id,
            allow_leaseless=allow_leaseless,
            now=effective_now,
            default_tenant_id=default_tenant_id,
        )

    async def get_file_path(self, id: int) -> Optional[str]:
        """返回相对训练组根目录的规范 zip 文件名，目录项不存在返 None。"""
        cat = self._catalog_by_id(id)
        return None if cat is None else cat.file_path

    async def count_unsent(
        self,
        now: Optional[datetime] = None,
        *,
        include_default_tenant: bool = False,
        default_tenant_id: str = DEFAULT_TENANT_ID,
    ) -> int:
        """B4 多租户余量计算（Spec §5.2）：remaining = max(0, T - max_{u in U} consumed(u))。"""
        effective_now = datetime.now(timezone.utc) if now is None else now
        total = len(self._rows)
        consumed_by_user: dict[str, int] = {}
        for (uid, _ts_id), lease in self._leases.items():
            consumed_by_user.setdefault(uid, 0)
            if lease.status in ("sent", "completed") or (
                lease.status == "reserved" and lease.lease_expires_at >= effective_now
            ):
                consumed_by_user[uid] += 1
        if include_default_tenant:
            consumed_by_user.setdefault(default_tenant_id, 0)
        max_consumed = max(consumed_by_user.values(), default=0)
        return max(0, total - max_consumed)

    async def rollback_expired(self, now: Optional[datetime] = None) -> list[int]:
        """B4 职责 1：全租户物理删除过期 reserved 行（严格 `<`），返回受影响 training_set_id 列表。"""
        effective_now = datetime.now(timezone.utc) if now is None else now
        expired_keys = [
            key
            for key, lease in list(self._leases.items())
            if is_expired_reserved(lease.status, lease.lease_expires_at, effective_now)
        ]
        ids: list[int] = []
        for key in expired_keys:
            del self._leases[key]
            ids.append(key[1])
        return ids


class AsyncpgLeaseRepository(LeaseRepository):
    """薄 raw-SQL 壳（D1）：CI 不单测，真实 PG 15.12 集成；全部表名显式限定 public.。"""

    def __init__(self, pool) -> None:              # asyncpg.Pool（局部类型，不顶层 import asyncpg）
        self._pool = pool

    @staticmethod
    async def _require_managed_user_active(conn: Any, user_id: str) -> None:
        if not is_managed_user_id(user_id):
            return
        row = await conn.fetchrow(
            "SELECT 1 FROM public.users WHERE user_id = $1 AND status = 'active' FOR KEY SHARE",
            user_id,
        )
        if row is None:
            raise ManagedUserInactiveError(user_id)

    async def reserve_meta(
        self,
        count: int,
        lease_id: UUID,
        expires_at: datetime,
        now: datetime,
        *,
        user_id: str = DEFAULT_TENANT_ID,
    ) -> list[dict]:
        async with self._pool.acquire() as conn:
            async with conn.transaction():
                # Lock users BEFORE uts advisory lock to match delete_account_atomic global lock order.
                await self._require_managed_user_active(conn, user_id)
                if count <= 0:
                    return []
                await conn.execute(
                    "SELECT pg_advisory_xact_lock(hashtextextended('uts:' || $1::text, 0))",
                    user_id,
                )
                rows = await conn.fetch(
                    """
                    WITH candidates AS (
                        SELECT ts.id,
                               ts.stock_code,
                               ts.stock_name,
                               ts.file_path,
                               ts.schema_version,
                               ts.content_hash,
                               ts.created_at
                        FROM public.training_sets ts
                        LEFT JOIN public.user_training_sets uts
                          ON uts.training_set_id = ts.id
                         AND uts.user_id = $1
                        WHERE uts.training_set_id IS NULL
                           OR (uts.status = 'reserved' AND uts.lease_expires_at <= $2)
                        ORDER BY ts.created_at, ts.id
                        LIMIT $3
                    ),
                    claimed AS (
                        INSERT INTO public.user_training_sets (
                            user_id,
                            training_set_id,
                            status,
                            lease_id,
                            leased_at,
                            lease_expires_at,
                            completed_at,
                            updated_at
                        )
                        SELECT
                            $1,
                            c.id,
                            'reserved',
                            $4,
                            $2,
                            $5,
                            NULL,
                            $2
                        FROM candidates c
                        ON CONFLICT (user_id, training_set_id) DO UPDATE
                        SET status = 'reserved',
                            lease_id = EXCLUDED.lease_id,
                            leased_at = EXCLUDED.leased_at,
                            lease_expires_at = EXCLUDED.lease_expires_at,
                            completed_at = NULL,
                            updated_at = EXCLUDED.updated_at
                        WHERE public.user_training_sets.status = 'reserved'
                          AND public.user_training_sets.lease_expires_at <= $2
                        RETURNING training_set_id
                    )
                    SELECT c.id,
                           c.stock_code,
                           c.stock_name,
                           c.file_path,
                           c.schema_version,
                           c.content_hash
                    FROM candidates c
                    JOIN claimed cl ON cl.training_set_id = c.id
                    ORDER BY c.created_at, c.id
                    """,
                    user_id,
                    now,
                    count,
                    lease_id,
                    expires_at,
                )
                return [
                    {
                        "id": r["id"],
                        "stock_code": r["stock_code"],
                        "stock_name": r["stock_name"],
                        "filename": r["file_path"].rsplit("/", 1)[-1],
                        "schema_version": r["schema_version"],
                        "content_hash": r["content_hash"],
                    }
                    for r in rows
                ]

    async def confirm(
        self,
        training_set_id: int,
        lease_id: UUID,
        now: datetime,
        *,
        user_id: str = DEFAULT_TENANT_ID,
    ) -> ConfirmOutcome:
        async with self._pool.acquire() as conn:
            async with conn.transaction():
                await self._require_managed_user_active(conn, user_id)
                cat_exists = await conn.fetchval(
                    "SELECT EXISTS(SELECT 1 FROM public.training_sets WHERE id = $1)",
                    training_set_id,
                )
                if not cat_exists:
                    return ConfirmOutcome.NOT_FOUND
                row = await conn.fetchrow(
                    """
                    SELECT status, lease_id, lease_expires_at
                    FROM public.user_training_sets
                    WHERE user_id = $1 AND training_set_id = $2
                    FOR UPDATE
                    """,
                    user_id,
                    training_set_id,
                )
                row_state = (
                    RowState(status="unsent", lease_id=None, lease_expires_at=None)
                    if row is None
                    else RowState(row["status"], row["lease_id"], row["lease_expires_at"])
                )
                outcome = decide_confirm(row_state, lease_id, now)
                if outcome is ConfirmOutcome.COMMIT_SENT:
                    await conn.execute(
                        """
                        UPDATE public.user_training_sets
                           SET status = 'sent',
                               updated_at = $3
                         WHERE user_id = $1 AND training_set_id = $2
                        """,
                        user_id,
                        training_set_id,
                        now,
                    )
                return outcome

    async def authorize_download(
        self,
        training_set_id: int,
        *,
        lease_id: Optional[UUID],
        user_id: str = DEFAULT_TENANT_ID,
        allow_leaseless: bool = False,
        now: Optional[datetime] = None,
        default_tenant_id: str = DEFAULT_TENANT_ID,
    ) -> DownloadAuthorization:
        effective_now = datetime.now(timezone.utc) if now is None else now
        async with self._pool.acquire() as conn:
            async with conn.transaction():
                await self._require_managed_user_active(conn, user_id)
                row = await conn.fetchrow(
                    """
                    SELECT ts.file_path,
                           ts.content_hash,
                           uts.status AS uts_status,
                           uts.lease_id AS uts_lease_id,
                           uts.lease_expires_at AS uts_lease_expires_at
                    FROM public.training_sets ts
                    LEFT JOIN public.user_training_sets uts
                      ON uts.training_set_id = ts.id
                     AND uts.user_id = $2
                    WHERE ts.id = $1
                    """,
                    training_set_id,
                    user_id,
                )
                if row is None:
                    return decide_download(
                        catalog_exists=False,
                        file_path=None,
                        content_hash=None,
                        row=None,
                        lease_id=lease_id,
                        user_id=user_id,
                        allow_leaseless=allow_leaseless,
                        now=effective_now,
                        default_tenant_id=default_tenant_id,
                    )
                row_state = (
                    None
                    if row["uts_status"] is None
                    else RowState(
                        status=row["uts_status"],
                        lease_id=row["uts_lease_id"],
                        lease_expires_at=row["uts_lease_expires_at"],
                    )
                )
                return decide_download(
                    catalog_exists=True,
                    file_path=row["file_path"],
                    content_hash=row["content_hash"],
                    row=row_state,
                    lease_id=lease_id,
                    user_id=user_id,
                    allow_leaseless=allow_leaseless,
                    now=effective_now,
                    default_tenant_id=default_tenant_id,
                )

    async def get_file_path(self, id: int) -> Optional[str]:
        """compat download 用：返回相对训练组根目录的规范 zip 文件名，不存在返 None。"""
        async with self._pool.acquire() as conn:
            return await conn.fetchval(
                "SELECT file_path FROM public.training_sets WHERE id = $1", id)

    async def count_unsent(
        self,
        now: Optional[datetime] = None,
        *,
        include_default_tenant: bool = False,
        default_tenant_id: str = DEFAULT_TENANT_ID,
    ) -> int:
        effective_now = datetime.now(timezone.utc) if now is None else now
        async with self._pool.acquire() as conn:
            return await conn.fetchval(
                """
                SELECT GREATEST(
                    0,
                    (SELECT COUNT(*)::int FROM public.training_sets)
                    - COALESCE(
                        (
                            SELECT MAX(consumed)::int
                            FROM (
                                SELECT COUNT(*)::int AS consumed
                                FROM public.user_training_sets
                                WHERE status IN ('sent', 'completed')
                                   OR (status = 'reserved' AND lease_expires_at >= $1)
                                GROUP BY user_id
                                UNION ALL
                                SELECT 0::int AS consumed
                                WHERE $2::boolean
                                  AND NOT EXISTS (
                                      SELECT 1
                                      FROM public.user_training_sets
                                      WHERE user_id = $3
                                  )
                            ) per_tenant
                        ),
                        0
                    )
                )::int
                """,
                effective_now,
                include_default_tenant,
                default_tenant_id,
            )

    async def rollback_expired(self, now: Optional[datetime] = None) -> list[int]:
        """B4 职责 1：跨全租户删除过期 reserved 行（严格 `<`），返回受影响 training_set_id 列表。"""
        effective_now = datetime.now(timezone.utc) if now is None else now
        async with self._pool.acquire() as conn:
            async with conn.transaction():
                rows = await conn.fetch(
                    """
                    WITH victims AS (
                        SELECT user_id, training_set_id
                        FROM public.user_training_sets
                        WHERE status = 'reserved' AND lease_expires_at < $1
                        ORDER BY user_id, training_set_id
                        FOR UPDATE SKIP LOCKED
                    )
                    DELETE FROM public.user_training_sets uts
                    USING victims v
                    WHERE uts.user_id = v.user_id
                      AND uts.training_set_id = v.training_set_id
                    RETURNING uts.training_set_id
                    """,
                    effective_now,
                )
                return [r["training_set_id"] for r in rows]
