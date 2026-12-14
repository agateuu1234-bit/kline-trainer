"""Authentication & refresh-session repository (InMemory + Asyncpg)."""

from __future__ import annotations

from abc import ABC, abstractmethod
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
import hashlib
import secrets
from typing import Any, Callable, Optional
from uuid import UUID, uuid4


class EmailAlreadyExistsError(Exception):
    """Raised when registering an email that already exists (case-insensitive)."""


class InvalidRefreshTokenError(Exception):
    """Raised when a refresh token is missing, malformed, revoked, reused, or expired."""


class UserNotFoundError(Exception):
    """Raised when a target managed user record does not exist."""


class AccountInactiveError(Exception):
    """Raised when a managed user account exists but is not active."""


def normalize_email(email: str) -> str:
    """Trim leading/trailing whitespace and lowercase an email address."""
    return email.strip().lower()


def generate_user_id() -> str:
    """Generate a managed account ID matching ^usr_[0-9a-f]{32}$."""
    return f"usr_{secrets.token_hex(16)}"


def generate_refresh_token() -> str:
    """Generate an opaque high-entropy URL-safe refresh token."""
    return secrets.token_urlsafe(32)


def hash_refresh_token(raw_token: str) -> str:
    """Return 64-char lowercase SHA-256 hex digest for storage in refresh_tokens."""
    return hashlib.sha256(raw_token.encode("utf-8")).hexdigest()


@dataclass
class UserRecord:
    user_id: str
    email: str
    password_hash: str
    display_name: Optional[str]
    status: str
    created_at: datetime
    updated_at: datetime


@dataclass
class RefreshTokenRecord:
    token_hash: str
    user_id: str
    family_id: UUID
    device_info: Optional[str]
    auth_time: datetime
    expires_at: datetime
    revoked_at: Optional[datetime]
    replaced_by_hash: Optional[str]
    created_at: datetime


@dataclass(frozen=True)
class RefreshRotationResult:
    user: UserRecord
    new_refresh_token: str
    auth_time: datetime
    family_id: UUID
    refresh_expires_at: datetime
    rotated_at: datetime


class AuthRepository(ABC):
    """Repository protocol for managed user accounts & refresh-token families."""

    @abstractmethod
    async def create_user_with_refresh_session(
        self,
        *,
        email: str,
        password_hash: str,
        display_name: Optional[str],
        now: datetime,
        refresh_ttl_seconds: int,
        device_info: Optional[str] = None,
    ) -> tuple[UserRecord, str, UUID, datetime]:
        """Atomically create an active user and initial refresh token family."""

    @abstractmethod
    async def get_user_by_email(self, email: str) -> Optional[UserRecord]:
        """Read-only lookup by normalized email (no DB locks)."""

    @abstractmethod
    async def get_user_by_id(self, user_id: str) -> Optional[UserRecord]:
        """Read-only lookup by managed user_id."""

    @abstractmethod
    async def issue_refresh_session(
        self,
        user_id: str,
        *,
        auth_time: datetime,
        expires_at: datetime,
        device_info: Optional[str] = None,
    ) -> tuple[str, UUID]:
        """Issue a new refresh token family for an authenticated active user."""

    @abstractmethod
    async def rotate_refresh_token(
        self,
        raw_token: str,
        *,
        now: Optional[datetime] = None,
        now_fn: Optional[Callable[[], datetime]] = None,
        device_info: Optional[str] = None,
    ) -> RefreshRotationResult:
        """Rotate an active refresh token or commit whole-family revocation on reuse."""

    @abstractmethod
    async def revoke_refresh_token(self, raw_token: str, *, now: datetime) -> bool:
        """Idempotently revoke the token family belonging to raw_token."""

    @abstractmethod
    async def delete_account_atomic(self, user_id: str) -> None:
        """Atomically delete tenant leases and the managed user (cascading tokens)."""


class InMemoryAuthRepository(AuthRepository):
    """In-memory AuthRepository mirroring AsyncpgAuthRepository semantics."""

    def __init__(self, *, lease_repo: Optional[Any] = None) -> None:
        self._users: dict[str, UserRecord] = {}
        self._tokens: dict[str, RefreshTokenRecord] = {}
        self._lease_repo = lease_repo

    def is_user_active_sync(self, user_id: str) -> bool:
        rec = self._users.get(user_id)
        return rec is not None and rec.status == "active"

    async def create_user_with_refresh_session(
        self,
        *,
        email: str,
        password_hash: str,
        display_name: Optional[str],
        now: datetime,
        refresh_ttl_seconds: int,
        device_info: Optional[str] = None,
    ) -> tuple[UserRecord, str, UUID, datetime]:
        norm_email = normalize_email(email)
        for existing in self._users.values():
            if existing.email == norm_email:
                raise EmailAlreadyExistsError("email already registered")

        user_id = generate_user_id()
        user = UserRecord(
            user_id=user_id,
            email=norm_email,
            password_hash=password_hash,
            display_name=display_name,
            status="active",
            created_at=now,
            updated_at=now,
        )
        self._users[user_id] = user

        raw_refresh = generate_refresh_token()
        token_hash = hash_refresh_token(raw_refresh)
        family_id = uuid4()
        expires_at = now + timedelta(seconds=refresh_ttl_seconds)
        self._tokens[token_hash] = RefreshTokenRecord(
            token_hash=token_hash,
            user_id=user_id,
            family_id=family_id,
            device_info=device_info,
            auth_time=now,
            expires_at=expires_at,
            revoked_at=None,
            replaced_by_hash=None,
            created_at=now,
        )
        return user, raw_refresh, family_id, expires_at

    async def get_user_by_email(self, email: str) -> Optional[UserRecord]:
        norm_email = normalize_email(email)
        for user in self._users.values():
            if user.email == norm_email:
                return user
        return None

    async def get_user_by_id(self, user_id: str) -> Optional[UserRecord]:
        return self._users.get(user_id)

    async def issue_refresh_session(
        self,
        user_id: str,
        *,
        auth_time: datetime,
        expires_at: datetime,
        device_info: Optional[str] = None,
    ) -> tuple[str, UUID]:
        user = self._users.get(user_id)
        if user is None:
            raise UserNotFoundError(user_id)
        if user.status != "active":
            raise AccountInactiveError(user_id)

        raw_refresh = generate_refresh_token()
        token_hash = hash_refresh_token(raw_refresh)
        family_id = uuid4()
        self._tokens[token_hash] = RefreshTokenRecord(
            token_hash=token_hash,
            user_id=user_id,
            family_id=family_id,
            device_info=device_info,
            auth_time=auth_time,
            expires_at=expires_at,
            revoked_at=None,
            replaced_by_hash=None,
            created_at=auth_time,
        )
        return raw_refresh, family_id

    async def rotate_refresh_token(
        self,
        raw_token: str,
        *,
        now: Optional[datetime] = None,
        now_fn: Optional[Callable[[], datetime]] = None,
        device_info: Optional[str] = None,
    ) -> RefreshRotationResult:
        token_hash = hash_refresh_token(raw_token)
        target = self._tokens.get(token_hash)
        if target is None:
            raise InvalidRefreshTokenError("refresh token not found")

        user = self._users.get(target.user_id)
        if user is None:
            raise InvalidRefreshTokenError("user missing")

        effective_now = (
            now
            if now is not None
            else (now_fn() if now_fn is not None else datetime.now(timezone.utc))
        )

        # Check reuse BEFORE status & expiry and commit whole-family revocation.
        if target.revoked_at is not None or target.replaced_by_hash is not None:
            for row in self._tokens.values():
                if row.family_id == target.family_id and row.revoked_at is None:
                    row.revoked_at = effective_now
            raise InvalidRefreshTokenError("refresh token reuse detected")

        if user.status != "active":
            raise InvalidRefreshTokenError("user inactive")

        if target.expires_at <= effective_now:
            raise InvalidRefreshTokenError("refresh token expired")

        new_raw = generate_refresh_token()
        new_hash = hash_refresh_token(new_raw)
        target.revoked_at = effective_now
        target.replaced_by_hash = new_hash
        self._tokens[new_hash] = RefreshTokenRecord(
            token_hash=new_hash,
            user_id=user.user_id,
            family_id=target.family_id,
            device_info=device_info if device_info is not None else target.device_info,
            auth_time=target.auth_time,
            expires_at=target.expires_at,
            revoked_at=None,
            replaced_by_hash=None,
            created_at=effective_now,
        )
        return RefreshRotationResult(
            user=user,
            new_refresh_token=new_raw,
            auth_time=target.auth_time,
            family_id=target.family_id,
            refresh_expires_at=target.expires_at,
            rotated_at=effective_now,
        )

    async def revoke_refresh_token(self, raw_token: str, *, now: datetime) -> bool:
        token_hash = hash_refresh_token(raw_token)
        target = self._tokens.get(token_hash)
        if target is None:
            return False
        for row in self._tokens.values():
            if row.family_id == target.family_id and row.revoked_at is None:
                row.revoked_at = now
        return True

    async def delete_account_atomic(self, user_id: str) -> None:
        user = self._users.get(user_id)
        if user is None:
            raise UserNotFoundError(user_id)
        if user.status != "active":
            raise AccountInactiveError(user_id)
        if self._lease_repo is not None:
            for key in [k for k in self._lease_repo._leases if k[0] == user_id]:
                del self._lease_repo._leases[key]
        for th in [k for k, tok in self._tokens.items() if tok.user_id == user_id]:
            del self._tokens[th]
        del self._users[user_id]


def _row_to_user(row: Any) -> UserRecord:
    return UserRecord(
        user_id=row["user_id"],
        email=row["email"],
        password_hash=row["password_hash"],
        display_name=row["display_name"],
        status=row["status"],
        created_at=row["created_at"],
        updated_at=row["updated_at"],
    )


class AsyncpgAuthRepository(AuthRepository):
    """PostgreSQL implementation enforcing global users-first lock ordering."""

    def __init__(self, pool: Any) -> None:
        self._pool = pool

    async def create_user_with_refresh_session(
        self,
        *,
        email: str,
        password_hash: str,
        display_name: Optional[str],
        now: datetime,
        refresh_ttl_seconds: int,
        device_info: Optional[str] = None,
    ) -> tuple[UserRecord, str, UUID, datetime]:
        norm_email = normalize_email(email)
        user_id = generate_user_id()
        raw_refresh = generate_refresh_token()
        token_hash = hash_refresh_token(raw_refresh)
        family_id = uuid4()
        expires_at = now + timedelta(seconds=refresh_ttl_seconds)

        async with self._pool.acquire() as conn:
            async with conn.transaction():
                try:
                    user_row = await conn.fetchrow(
                        """
                        INSERT INTO public.users (
                            user_id,
                            email,
                            password_hash,
                            display_name,
                            status,
                            created_at,
                            updated_at
                        )
                        VALUES ($1, $2, $3, $4, 'active', $5, $5)
                        RETURNING user_id, email, password_hash, display_name,
                                  status, created_at, updated_at
                        """,
                        user_id,
                        norm_email,
                        password_hash,
                        display_name,
                        now,
                    )
                except Exception as exc:
                    if getattr(exc, "sqlstate", None) == "23505":
                        raise EmailAlreadyExistsError("email already registered") from None
                    raise

                await conn.execute(
                    """
                    INSERT INTO public.refresh_tokens (
                        token_hash,
                        user_id,
                        family_id,
                        device_info,
                        auth_time,
                        expires_at,
                        revoked_at,
                        replaced_by_hash,
                        created_at
                    )
                    VALUES ($1, $2, $3, $4, $5, $6, NULL, NULL, $5)
                    """,
                    token_hash,
                    user_id,
                    family_id,
                    device_info,
                    now,
                    expires_at,
                )

        return _row_to_user(user_row), raw_refresh, family_id, expires_at

    async def get_user_by_email(self, email: str) -> Optional[UserRecord]:
        norm_email = normalize_email(email)
        async with self._pool.acquire() as conn:
            row = await conn.fetchrow(
                """
                SELECT user_id, email, password_hash, display_name,
                       status, created_at, updated_at
                FROM public.users
                WHERE lower(email) = $1
                """,
                norm_email,
            )
            return None if row is None else _row_to_user(row)

    async def get_user_by_id(self, user_id: str) -> Optional[UserRecord]:
        async with self._pool.acquire() as conn:
            row = await conn.fetchrow(
                """
                SELECT user_id, email, password_hash, display_name,
                       status, created_at, updated_at
                FROM public.users
                WHERE user_id = $1
                """,
                user_id,
            )
            return None if row is None else _row_to_user(row)

    async def issue_refresh_session(
        self,
        user_id: str,
        *,
        auth_time: datetime,
        expires_at: datetime,
        device_info: Optional[str] = None,
    ) -> tuple[str, UUID]:
        raw_refresh = generate_refresh_token()
        token_hash = hash_refresh_token(raw_refresh)
        family_id = uuid4()

        async with self._pool.acquire() as conn:
            async with conn.transaction():
                user_row = await conn.fetchrow(
                    """
                    SELECT status
                    FROM public.users
                    WHERE user_id = $1
                    FOR KEY SHARE
                    """,
                    user_id,
                )
                if user_row is None:
                    raise UserNotFoundError(user_id)
                if user_row["status"] != "active":
                    raise AccountInactiveError(user_id)

                await conn.execute(
                    """
                    INSERT INTO public.refresh_tokens (
                        token_hash,
                        user_id,
                        family_id,
                        device_info,
                        auth_time,
                        expires_at,
                        revoked_at,
                        replaced_by_hash,
                        created_at
                    )
                    VALUES ($1, $2, $3, $4, $5, $6, NULL, NULL, $5)
                    """,
                    token_hash,
                    user_id,
                    family_id,
                    device_info,
                    auth_time,
                    expires_at,
                )
        return raw_refresh, family_id

    async def rotate_refresh_token(
        self,
        raw_token: str,
        *,
        now: Optional[datetime] = None,
        now_fn: Optional[Callable[[], datetime]] = None,
        device_info: Optional[str] = None,
    ) -> RefreshRotationResult:
        token_hash = hash_refresh_token(raw_token)
        new_raw = generate_refresh_token()
        new_hash = hash_refresh_token(new_raw)

        reused = False
        inactive = False
        expired = False
        result: Optional[RefreshRotationResult] = None

        async with self._pool.acquire() as conn:
            # Pre-tx lookup discovers user_id/family_id so TX locks users BEFORE rtfam:/refresh_tokens.
            pre_row = await conn.fetchrow(
                """
                SELECT user_id, family_id
                FROM public.refresh_tokens
                WHERE token_hash = $1
                """,
                token_hash,
            )
            if pre_row is None:
                raise InvalidRefreshTokenError("refresh token not found")

            user_id = pre_row["user_id"]
            family_id = pre_row["family_id"]

            async with conn.transaction():
                user_row = await conn.fetchrow(
                    """
                    SELECT user_id, email, password_hash, display_name,
                           status, created_at, updated_at
                    FROM public.users
                    WHERE user_id = $1
                    FOR KEY SHARE
                    """,
                    user_id,
                )
                if user_row is None:
                    raise InvalidRefreshTokenError("user missing")

                await conn.execute(
                    "SELECT pg_advisory_xact_lock(hashtextextended('rtfam:' || $1::text, 0))",
                    str(family_id),
                )

                target = await conn.fetchrow(
                    """
                    SELECT token_hash, user_id, family_id, device_info, auth_time,
                           expires_at, revoked_at, replaced_by_hash, created_at
                    FROM public.refresh_tokens
                    WHERE token_hash = $1
                    FOR UPDATE
                    """,
                    token_hash,
                )
                if (
                    target is None
                    or target["user_id"] != user_id
                    or target["family_id"] != family_id
                ):
                    raise InvalidRefreshTokenError("refresh token not found")

                # Re-read full profile AFTER waiting on rtfam:/token_hash locks (FOR KEY SHARE does
                # not block status='disabled' or profile/reenable updates); reuse check below still runs first.
                live_user_row = await conn.fetchrow(
                    """
                    SELECT user_id, email, password_hash, display_name,
                           status, created_at, updated_at
                    FROM public.users
                    WHERE user_id = $1
                    """,
                    user_id,
                )

                # Sample effective_now AFTER acquiring all locks/profile so expiry checks post-wait time.
                effective_now = (
                    now
                    if now is not None
                    else (now_fn() if now_fn is not None else datetime.now(timezone.utc))
                )

                # Check reuse BEFORE status & expiry and commit family revocation outside any exception.
                if target["revoked_at"] is not None or target["replaced_by_hash"] is not None:
                    await conn.execute(
                        """
                        UPDATE public.refresh_tokens
                           SET revoked_at = COALESCE(revoked_at, $2)
                         WHERE family_id = $1 AND revoked_at IS NULL
                        """,
                        family_id,
                        effective_now,
                    )
                    reused = True
                elif live_user_row is None or live_user_row["status"] != "active":
                    inactive = True
                elif target["expires_at"] <= effective_now:
                    expired = True
                else:
                    effective_device = (
                        device_info if device_info is not None else target["device_info"]
                    )
                    await conn.execute(
                        """
                        INSERT INTO public.refresh_tokens (
                            token_hash,
                            user_id,
                            family_id,
                            device_info,
                            auth_time,
                            expires_at,
                            revoked_at,
                            replaced_by_hash,
                            created_at
                        )
                        VALUES ($1, $2, $3, $4, $5, $6, NULL, NULL, $7)
                        """,
                        new_hash,
                        user_id,
                        family_id,
                        effective_device,
                        target["auth_time"],
                        target["expires_at"],
                        effective_now,
                    )
                    await conn.execute(
                        """
                        UPDATE public.refresh_tokens
                           SET revoked_at = $2,
                               replaced_by_hash = $3
                         WHERE token_hash = $1
                        """,
                        token_hash,
                        effective_now,
                        new_hash,
                    )
                    result = RefreshRotationResult(
                        user=_row_to_user(live_user_row),
                        new_refresh_token=new_raw,
                        auth_time=target["auth_time"],
                        family_id=family_id,
                        refresh_expires_at=target["expires_at"],
                        rotated_at=effective_now,
                    )

        if reused:
            raise InvalidRefreshTokenError("refresh token reuse detected")
        if inactive:
            raise InvalidRefreshTokenError("user inactive")
        if expired or result is None:
            raise InvalidRefreshTokenError("refresh token expired")
        return result

    async def revoke_refresh_token(self, raw_token: str, *, now: datetime) -> bool:
        token_hash = hash_refresh_token(raw_token)
        async with self._pool.acquire() as conn:
            pre_row = await conn.fetchrow(
                """
                SELECT user_id, family_id
                FROM public.refresh_tokens
                WHERE token_hash = $1
                """,
                token_hash,
            )
            if pre_row is None:
                return False

            user_id = pre_row["user_id"]
            family_id = pre_row["family_id"]

            async with conn.transaction():
                user_row = await conn.fetchrow(
                    """
                    SELECT status
                    FROM public.users
                    WHERE user_id = $1
                    FOR KEY SHARE
                    """,
                    user_id,
                )
                if user_row is None:
                    return False

                await conn.execute(
                    "SELECT pg_advisory_xact_lock(hashtextextended('rtfam:' || $1::text, 0))",
                    str(family_id),
                )

                target = await conn.fetchrow(
                    """
                    SELECT user_id, family_id
                    FROM public.refresh_tokens
                    WHERE token_hash = $1
                    FOR UPDATE
                    """,
                    token_hash,
                )
                if (
                    target is None
                    or target["user_id"] != user_id
                    or target["family_id"] != family_id
                ):
                    return False

                await conn.execute(
                    """
                    UPDATE public.refresh_tokens
                       SET revoked_at = COALESCE(revoked_at, $2)
                     WHERE family_id = $1 AND revoked_at IS NULL
                    """,
                    family_id,
                    now,
                )
        return True

    async def delete_account_atomic(self, user_id: str) -> None:
        async with self._pool.acquire() as conn:
            async with conn.transaction():
                # Lock users row FIRST before advisory lock / child deletes.
                user_row = await conn.fetchrow(
                    "SELECT status FROM public.users WHERE user_id = $1 FOR UPDATE",
                    user_id,
                )
                if user_row is None:
                    raise UserNotFoundError(user_id)
                if user_row["status"] != "active":
                    raise AccountInactiveError(user_id)

                await conn.execute(
                    "SELECT pg_advisory_xact_lock(hashtextextended('uts:' || $1::text, 0))",
                    user_id,
                )
                await conn.execute(
                    "DELETE FROM public.user_training_sets WHERE user_id = $1",
                    user_id,
                )
                deleted_uid = await conn.fetchval(
                    "DELETE FROM public.users WHERE user_id = $1 RETURNING user_id",
                    user_id,
                )
                if deleted_uid != user_id:
                    raise RuntimeError(
                        f"Expected exact 1 deleted user for {user_id!r}, got {deleted_uid!r}"
                    )
