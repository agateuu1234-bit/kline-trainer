"""Authentication & refresh-session repository (InMemory + Asyncpg)."""

from __future__ import annotations

from abc import ABC, abstractmethod
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
import hashlib
import json
import secrets
import threading
from typing import Any, Callable, Optional, Sequence
from uuid import UUID, uuid4


class EmailAlreadyExistsError(Exception):
    """Raised when registering an email that already exists (case-insensitive)."""


class InvalidRefreshTokenError(Exception):
    """Raised when a refresh token is missing, malformed, revoked, reused, or expired."""


class UserNotFoundError(Exception):
    """Raised when a target managed user record does not exist."""


class AccountInactiveError(Exception):
    """Raised when a managed user account exists but is not active."""


class AppleIdentityConflictError(Exception):
    """Raised when linking an Apple subject conflicts with existing bindings."""


class ApplePasswordRequiredError(Exception):
    """Raised when password verification is required on an account without password_hash."""


class AppleOutboxHandoffCommittedError(Exception):
    """Raised after concurrently-deleted user credentials are persisted to outbox."""

    def __init__(self, outbox_id: UUID) -> None:
        super().__init__(f"Apple revocation handoff committed: {outbox_id}")
        self.outbox_id = outbox_id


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


def hash_apple_nonce(raw_nonce: str) -> str:
    """Return 64-char lowercase SHA-256 hex digest for apple_auth_challenges."""
    return hashlib.sha256(raw_nonce.encode("utf-8")).hexdigest()


@dataclass
class UserRecord:
    user_id: str
    email: Optional[str]
    password_hash: Optional[str]
    display_name: Optional[str]
    status: str
    created_at: datetime
    updated_at: datetime
    linked_providers: tuple[str, ...] = ()


@dataclass
class AppleChallengeRecord:
    nonce_hash: str
    purpose: str
    user_id: Optional[str]
    expires_at: datetime
    consumed_at: Optional[datetime]
    created_at: datetime


@dataclass
class AppleIdentityRecord:
    identity_id: int
    user_id: str
    provider: str
    provider_subject: str
    email: Optional[str]
    revocation_credentials: dict[str, str]
    created_at: datetime
    updated_at: datetime


@dataclass(frozen=True)
class AppleAuthUserResult:
    user: UserRecord
    raw_refresh_token: str
    family_id: UUID
    refresh_expires_at: datetime
    auth_time: datetime
    created_new_user: bool


@dataclass
class AppleOutboxItem:
    id: UUID
    user_id: str
    provider: str
    apple_client_id: str
    token_ciphertext: Optional[str]
    status: str
    attempt_count: int
    lease_token: Optional[UUID]
    lease_expires_at: Optional[datetime]
    next_retry_at: Optional[datetime]
    last_http_status: Optional[int]
    last_error_code: Optional[str]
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


def _is_outbox_claimable(
    row: AppleOutboxItem,
    *,
    now: datetime,
    max_attempts: int,
) -> bool:
    """Return whether an in-memory outbox row can be leased cleanly now."""
    return (
        row.status == "pending_retry"
        and row.next_retry_at is not None
        and row.next_retry_at <= now
        and (
            row.lease_token is None
            or (row.lease_expires_at is not None and row.lease_expires_at <= now)
        )
        and row.attempt_count < max_attempts
    )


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

    @abstractmethod
    async def create_apple_challenge(
        self,
        *,
        purpose: str,
        user_id: Optional[str],
        expires_at: datetime,
        now: datetime,
    ) -> str:
        """Create a single-use Apple login/link challenge and return raw nonce."""

    @abstractmethod
    async def consume_apple_challenge(
        self,
        raw_nonce: str,
        *,
        purpose: str,
        user_id: Optional[str],
        now: datetime,
    ) -> bool:
        """Atomically consume a matching unconsumed unexpired Apple challenge."""

    @abstractmethod
    async def prune_expired_apple_challenges(
        self,
        *,
        now: datetime,
        older_than_seconds: int = 3600,
    ) -> int:
        """Delete stale expired Apple challenges."""

    @abstractmethod
    async def get_user_by_apple_subject(self, provider_subject: str) -> Optional[UserRecord]:
        """Read-only lookup of a managed user linked to an Apple subject."""

    @abstractmethod
    async def authenticate_or_create_apple_user(
        self,
        *,
        provider_subject: str,
        apple_client_id: str,
        email: Optional[str],
        display_name: Optional[str],
        known_user_id: Optional[str],
        candidate_new_user_id: Optional[str],
        encrypted_refresh_token: Optional[str],
        now: datetime,
        refresh_ttl_seconds: int,
        device_info: Optional[str] = None,
        reencrypt_for_user: Optional[Callable[[str], str]] = None,
    ) -> AppleAuthUserResult:
        """Authenticate or create an Apple user under users-first locking."""

    @abstractmethod
    async def link_apple_identity(
        self,
        *,
        user_id: str,
        provider_subject: str,
        apple_client_id: str,
        email: Optional[str],
        encrypted_refresh_token: str,
        now: datetime,
    ) -> UserRecord:
        """Link an Apple subject to an active password user under users-first locking."""

    @abstractmethod
    async def delete_user_account_and_enqueue_apple_revocations(
        self,
        user_id: str,
        *,
        now: datetime,
    ) -> list[UUID]:
        """Atomically delete user, leases, identities and enqueue Apple revocations."""

    @abstractmethod
    async def enqueue_apple_revocation_handoff(
        self,
        *,
        user_id: str,
        apple_client_id: str,
        token_ciphertext: str,
        now: datetime,
    ) -> UUID:
        """Persist a single orphaned Apple revocation outbox obligation."""

    @abstractmethod
    async def reap_abandoned_and_exhausted_apple_outbox(
        self,
        *,
        now: datetime,
        max_attempts: int,
    ) -> int:
        """Transition exhausted rows to dead_letter and clear expired leases."""

    @abstractmethod
    async def claim_apple_revocation_outbox_by_ids(
        self,
        outbox_ids: Sequence[UUID],
        *,
        lease_seconds: int,
        max_attempts: int,
        now: datetime,
    ) -> list[AppleOutboxItem]:
        """Claim specific pending_retry outbox rows with a fresh lease_token."""

    @abstractmethod
    async def claim_due_apple_revocation_outbox(
        self,
        *,
        limit: int,
        lease_seconds: int,
        max_attempts: int,
        now: datetime,
    ) -> list[AppleOutboxItem]:
        """Claim due pending_retry outbox rows up to limit."""

    @abstractmethod
    async def complete_apple_revocation_attempt(
        self,
        outbox_id: UUID,
        *,
        lease_token: UUID,
        new_status: str,
        http_status: Optional[int],
        error_code: Optional[str],
        next_retry_at: Optional[datetime],
        now: datetime,
    ) -> bool:
        """Complete a claimed attempt fenced by (id, lease_token, status='pending_retry')."""

    @abstractmethod
    async def get_apple_revocation_outbox_statuses(
        self,
        outbox_ids: Sequence[UUID],
    ) -> dict[UUID, AppleOutboxItem]:
        """Read current outbox rows for the given IDs."""

    @abstractmethod
    async def count_unresolved_apple_revocation_outbox(self) -> int:
        """Count unresolved (pending_retry / dead_letter) outbox rows."""


class InMemoryAuthRepository(AuthRepository):
    """In-memory AuthRepository mirroring AsyncpgAuthRepository semantics."""

    def __init__(self, *, lease_repo: Optional[Any] = None) -> None:
        self._lock = threading.RLock()
        self._sync_repo: Optional[Any] = None
        self._sync_state_repo: Any | None = None
        self._users: dict[str, UserRecord] = {}
        self._tokens: dict[str, RefreshTokenRecord] = {}
        self._lease_repo = lease_repo
        self._challenges: dict[str, AppleChallengeRecord] = {}
        self._identities_by_user: dict[str, AppleIdentityRecord] = {}
        self._identities_by_subject: dict[str, AppleIdentityRecord] = {}
        self._next_identity_id = 1
        self._outbox: dict[UUID, AppleOutboxItem] = {}

    def attach_sync_repo(self, sync_repo: Any) -> None:
        with self._lock:
            self._sync_repo = sync_repo

    @property
    def lock(self) -> threading.RLock:
        """Public lock accessor for sibling in-memory repositories."""
        return self._lock

    def attach_sync_state_repo(self, sync_state_repo: Any) -> None:
        with self._lock:
            self._sync_state_repo = sync_state_repo

    def _clear_attached_sync_state_unlocked(self, user_id: str) -> None:
        if self._sync_state_repo is not None:
            self._sync_state_repo.purge_user_unlocked(user_id)

    def _linked_providers_for(self, user_id: str) -> tuple[str, ...]:
        return ("apple",) if user_id in self._identities_by_user else ()

    def _copy_user(self, user: UserRecord) -> UserRecord:
        return UserRecord(
            user_id=user.user_id,
            email=user.email,
            password_hash=user.password_hash,
            display_name=user.display_name,
            status=user.status,
            created_at=user.created_at,
            updated_at=user.updated_at,
            linked_providers=self._linked_providers_for(user.user_id),
        )

    def is_user_active_sync(self, user_id: str) -> bool:
        with self._lock:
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
        with self._lock:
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
        with self._lock:
            for user in self._users.values():
                if user.email == norm_email:
                    return self._copy_user(user)
            return None

    async def get_user_by_id(self, user_id: str) -> Optional[UserRecord]:
        with self._lock:
            user = self._users.get(user_id)
            return None if user is None else self._copy_user(user)

    async def issue_refresh_session(
        self,
        user_id: str,
        *,
        auth_time: datetime,
        expires_at: datetime,
        device_info: Optional[str] = None,
    ) -> tuple[str, UUID]:
        with self._lock:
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
        with self._lock:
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
                user=self._copy_user(user),
                new_refresh_token=new_raw,
                auth_time=target.auth_time,
                family_id=target.family_id,
                refresh_expires_at=target.expires_at,
                rotated_at=effective_now,
            )

    async def revoke_refresh_token(self, raw_token: str, *, now: datetime) -> bool:
        token_hash = hash_refresh_token(raw_token)
        with self._lock:
            target = self._tokens.get(token_hash)
            if target is None:
                return False
            for row in self._tokens.values():
                if row.family_id == target.family_id and row.revoked_at is None:
                    row.revoked_at = now
            return True

    async def delete_account_atomic(self, user_id: str) -> None:
        await self.delete_user_account_and_enqueue_apple_revocations(
            user_id, now=datetime.now(timezone.utc)
        )

    async def create_apple_challenge(
        self,
        *,
        purpose: str,
        user_id: Optional[str],
        expires_at: datetime,
        now: datetime,
    ) -> str:
        if purpose not in ("login", "link"):
            raise ValueError(f"Unsupported Apple challenge purpose: {purpose!r}")
        if (purpose == "login" and user_id is not None) or (
            purpose == "link" and not user_id
        ):
            raise ValueError("Challenge purpose/user_id invariant violated")
        raw_nonce = secrets.token_urlsafe(32)
        nonce_hash = hash_apple_nonce(raw_nonce)
        self._challenges[nonce_hash] = AppleChallengeRecord(
            nonce_hash=nonce_hash,
            purpose=purpose,
            user_id=user_id,
            expires_at=expires_at,
            consumed_at=None,
            created_at=now,
        )
        return raw_nonce

    async def consume_apple_challenge(
        self,
        raw_nonce: str,
        *,
        purpose: str,
        user_id: Optional[str],
        now: datetime,
    ) -> bool:
        if not raw_nonce:
            return False
        rec = self._challenges.get(hash_apple_nonce(raw_nonce))
        if rec is None or rec.purpose != purpose or rec.consumed_at is not None:
            return False
        if purpose == "login" and rec.user_id is not None:
            return False
        if purpose == "link" and (user_id is None or rec.user_id != user_id):
            return False
        if rec.expires_at <= now:
            return False
        rec.consumed_at = now
        return True

    async def prune_expired_apple_challenges(
        self,
        *,
        now: datetime,
        older_than_seconds: int = 3600,
    ) -> int:
        cutoff = now - timedelta(seconds=older_than_seconds)
        expired_keys = [
            k for k, rec in self._challenges.items() if rec.expires_at < cutoff
        ]
        for k in expired_keys:
            del self._challenges[k]
        return len(expired_keys)

    async def get_user_by_apple_subject(self, provider_subject: str) -> Optional[UserRecord]:
        with self._lock:
            ident = self._identities_by_subject.get(provider_subject)
            if ident is None:
                return None
            user = self._users.get(ident.user_id)
            return None if user is None else self._copy_user(user)

    def _issue_refresh_in_memory(
        self,
        *,
        user_id: str,
        now: datetime,
        refresh_ttl_seconds: int,
        device_info: Optional[str],
    ) -> tuple[str, UUID, datetime]:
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
        return raw_refresh, family_id, expires_at

    async def authenticate_or_create_apple_user(
        self,
        *,
        provider_subject: str,
        apple_client_id: str,
        email: Optional[str],
        display_name: Optional[str],
        known_user_id: Optional[str],
        candidate_new_user_id: Optional[str],
        encrypted_refresh_token: Optional[str],
        now: datetime,
        refresh_ttl_seconds: int,
        device_info: Optional[str] = None,
        reencrypt_for_user: Optional[Callable[[str], str]] = None,
    ) -> AppleAuthUserResult:
        if encrypted_refresh_token is not None and not encrypted_refresh_token.strip():
            raise ValueError("encrypted_refresh_token must not be blank when supplied")
        norm_email = normalize_email(email) if email is not None else None
        if known_user_id is not None:
            user = self._users.get(known_user_id)
            if user is None:
                if encrypted_refresh_token is not None:
                    oid = await self.enqueue_apple_revocation_handoff(
                        user_id=known_user_id,
                        apple_client_id=apple_client_id,
                        token_ciphertext=encrypted_refresh_token,
                        now=now,
                    )
                    raise AppleOutboxHandoffCommittedError(oid)
                raise UserNotFoundError(known_user_id)
            if user.status != "active":
                raise AccountInactiveError(known_user_id)
            ident = self._identities_by_user.get(known_user_id)
            if ident is None or ident.provider_subject != provider_subject:
                if encrypted_refresh_token is not None:
                    oid = await self.enqueue_apple_revocation_handoff(
                        user_id=known_user_id,
                        apple_client_id=apple_client_id,
                        token_ciphertext=encrypted_refresh_token,
                        now=now,
                    )
                    raise AppleOutboxHandoffCommittedError(oid)
                raise UserNotFoundError(known_user_id)
            if encrypted_refresh_token is not None:
                ident.revocation_credentials[apple_client_id] = encrypted_refresh_token
            if norm_email is not None:
                ident.email = norm_email
            ident.updated_at = now
            raw_refresh, family_id, exp = self._issue_refresh_in_memory(
                user_id=user.user_id,
                now=now,
                refresh_ttl_seconds=refresh_ttl_seconds,
                device_info=device_info,
            )
            return AppleAuthUserResult(
                user=self._copy_user(user),
                raw_refresh_token=raw_refresh,
                family_id=family_id,
                refresh_expires_at=exp,
                auth_time=now,
                created_new_user=False,
            )

        target_uid = candidate_new_user_id or generate_user_id()
        existing_ident = self._identities_by_subject.get(provider_subject)
        if existing_ident is not None:
            winner = self._users.get(existing_ident.user_id)
            if winner is None:
                if encrypted_refresh_token is not None:
                    oid = await self.enqueue_apple_revocation_handoff(
                        user_id=target_uid,
                        apple_client_id=apple_client_id,
                        token_ciphertext=encrypted_refresh_token,
                        now=now,
                    )
                    raise AppleOutboxHandoffCommittedError(oid)
                raise UserNotFoundError(existing_ident.user_id)
            if winner.status != "active":
                raise AccountInactiveError(winner.user_id)
            ct = (
                reencrypt_for_user(winner.user_id)
                if reencrypt_for_user is not None
                else encrypted_refresh_token
            )
            if ct is not None:
                if not ct.strip():
                    raise ValueError("encrypted_refresh_token must not be blank when supplied")
                existing_ident.revocation_credentials[apple_client_id] = ct
            if norm_email is not None:
                existing_ident.email = norm_email
            existing_ident.updated_at = now
            raw_refresh, family_id, exp = self._issue_refresh_in_memory(
                user_id=winner.user_id,
                now=now,
                refresh_ttl_seconds=refresh_ttl_seconds,
                device_info=device_info,
            )
            return AppleAuthUserResult(
                user=self._copy_user(winner),
                raw_refresh_token=raw_refresh,
                family_id=family_id,
                refresh_expires_at=exp,
                auth_time=now,
                created_new_user=False,
            )

        user = UserRecord(
            user_id=target_uid,
            email=norm_email,
            password_hash=None,
            display_name=display_name,
            status="active",
            created_at=now,
            updated_at=now,
            linked_providers=("apple",),
        )
        if not encrypted_refresh_token or not encrypted_refresh_token.strip():
            raise ValueError("encrypted_refresh_token is required when creating a new Apple user")
        creds = {apple_client_id: encrypted_refresh_token}
        ident = AppleIdentityRecord(
            identity_id=self._next_identity_id,
            user_id=target_uid,
            provider="apple",
            provider_subject=provider_subject,
            email=norm_email,
            revocation_credentials=creds,
            created_at=now,
            updated_at=now,
        )
        self._next_identity_id += 1
        self._users[target_uid] = user
        self._identities_by_user[target_uid] = ident
        self._identities_by_subject[provider_subject] = ident
        raw_refresh, family_id, exp = self._issue_refresh_in_memory(
            user_id=target_uid,
            now=now,
            refresh_ttl_seconds=refresh_ttl_seconds,
            device_info=device_info,
        )
        return AppleAuthUserResult(
            user=self._copy_user(user),
            raw_refresh_token=raw_refresh,
            family_id=family_id,
            refresh_expires_at=exp,
            auth_time=now,
            created_new_user=True,
        )

    async def link_apple_identity(
        self,
        *,
        user_id: str,
        provider_subject: str,
        apple_client_id: str,
        email: Optional[str],
        encrypted_refresh_token: str,
        now: datetime,
    ) -> UserRecord:
        if not encrypted_refresh_token or not encrypted_refresh_token.strip():
            raise ValueError("encrypted_refresh_token is required when linking an Apple identity")
        norm_email = normalize_email(email) if email is not None else None
        user = self._users.get(user_id)
        if user is None:
            oid = await self.enqueue_apple_revocation_handoff(
                user_id=user_id,
                apple_client_id=apple_client_id,
                token_ciphertext=encrypted_refresh_token,
                now=now,
            )
            raise AppleOutboxHandoffCommittedError(oid)
        if user.status != "active":
            raise AccountInactiveError(user_id)
        if user.password_hash is None:
            raise ApplePasswordRequiredError(user_id)

        own_ident = self._identities_by_user.get(user_id)
        if own_ident is not None:
            if own_ident.provider_subject != provider_subject:
                raise AppleIdentityConflictError("account already linked to another Apple identity")
            own_ident.revocation_credentials[apple_client_id] = encrypted_refresh_token
            if norm_email is not None:
                own_ident.email = norm_email
            own_ident.updated_at = now
            return self._copy_user(user)

        other_ident = self._identities_by_subject.get(provider_subject)
        if other_ident is not None and other_ident.user_id != user_id:
            raise AppleIdentityConflictError("Apple identity already linked to another account")

        ident = AppleIdentityRecord(
            identity_id=self._next_identity_id,
            user_id=user_id,
            provider="apple",
            provider_subject=provider_subject,
            email=norm_email,
            revocation_credentials={apple_client_id: encrypted_refresh_token},
            created_at=now,
            updated_at=now,
        )
        self._next_identity_id += 1
        self._identities_by_user[user_id] = ident
        self._identities_by_subject[provider_subject] = ident
        return self._copy_user(user)

    async def delete_user_account_and_enqueue_apple_revocations(
        self,
        user_id: str,
        *,
        now: datetime,
    ) -> list[UUID]:
        with self._lock:
            user = self._users.get(user_id)
            if user is None:
                raise UserNotFoundError(user_id)
            if user.status != "active":
                raise AccountInactiveError(user_id)

            ident = self._identities_by_user.pop(user_id, None)
            outbox_ids: list[UUID] = []
            if ident is not None:
                self._identities_by_subject.pop(ident.provider_subject, None)
                for client_id, ct in sorted(ident.revocation_credentials.items()):
                    oid = uuid4()
                    self._outbox[oid] = AppleOutboxItem(
                        id=oid,
                        user_id=user_id,
                        provider="apple",
                        apple_client_id=client_id,
                        token_ciphertext=ct,
                        status="pending_retry",
                        attempt_count=0,
                        lease_token=None,
                        lease_expires_at=None,
                        next_retry_at=now,
                        last_http_status=None,
                        last_error_code=None,
                        created_at=now,
                        updated_at=now,
                    )
                    outbox_ids.append(oid)

            for nh in [k for k, c in self._challenges.items() if c.user_id == user_id]:
                del self._challenges[nh]
            if self._lease_repo is not None:
                for key in [k for k in self._lease_repo._leases if k[0] == user_id]:
                    del self._lease_repo._leases[key]
            if self._sync_repo is not None:
                self._sync_repo.purge_user_unlocked(user_id)
            self._clear_attached_sync_state_unlocked(user_id)
            for th in [k for k, tok in self._tokens.items() if tok.user_id == user_id]:
                del self._tokens[th]
            del self._users[user_id]
            return outbox_ids

    async def enqueue_apple_revocation_handoff(
        self,
        *,
        user_id: str,
        apple_client_id: str,
        token_ciphertext: str,
        now: datetime,
    ) -> UUID:
        oid = uuid4()
        self._outbox[oid] = AppleOutboxItem(
            id=oid,
            user_id=user_id,
            provider="apple",
            apple_client_id=apple_client_id,
            token_ciphertext=token_ciphertext,
            status="pending_retry",
            attempt_count=0,
            lease_token=None,
            lease_expires_at=None,
            next_retry_at=now,
            last_http_status=None,
            last_error_code=None,
            created_at=now,
            updated_at=now,
        )
        return oid

    async def reap_abandoned_and_exhausted_apple_outbox(
        self,
        *,
        now: datetime,
        max_attempts: int,
    ) -> int:
        changed = 0
        for row in self._outbox.values():
            if row.status != "pending_retry":
                continue
            lease_free_or_expired = row.lease_token is None or (
                row.lease_expires_at is not None and row.lease_expires_at <= now
            )
            if row.attempt_count >= max_attempts and lease_free_or_expired:
                row.status = "dead_letter"
                row.lease_token = None
                row.lease_expires_at = None
                row.next_retry_at = None
                row.last_error_code = row.last_error_code or "max_attempts_reached"
                row.updated_at = now
                changed += 1
            elif (
                row.attempt_count < max_attempts
                and row.lease_token is not None
                and row.lease_expires_at is not None
                and row.lease_expires_at <= now
            ):
                row.lease_token = None
                row.lease_expires_at = None
                row.next_retry_at = now
                row.last_error_code = row.last_error_code or "lease_expired"
                row.updated_at = now
                changed += 1
        return changed

    @staticmethod
    def _copy_outbox(row: AppleOutboxItem) -> AppleOutboxItem:
        return AppleOutboxItem(
            id=row.id,
            user_id=row.user_id,
            provider=row.provider,
            apple_client_id=row.apple_client_id,
            token_ciphertext=row.token_ciphertext,
            status=row.status,
            attempt_count=row.attempt_count,
            lease_token=row.lease_token,
            lease_expires_at=row.lease_expires_at,
            next_retry_at=row.next_retry_at,
            last_http_status=row.last_http_status,
            last_error_code=row.last_error_code,
            created_at=row.created_at,
            updated_at=row.updated_at,
        )

    async def claim_apple_revocation_outbox_by_ids(
        self,
        outbox_ids: Sequence[UUID],
        *,
        lease_seconds: int,
        max_attempts: int,
        now: datetime,
    ) -> list[AppleOutboxItem]:
        if not outbox_ids:
            return []
        target_set = set(outbox_ids)
        claimed: list[AppleOutboxItem] = []
        rows = sorted(
            (r for r in self._outbox.values() if r.id in target_set),
            key=lambda r: (r.created_at, r.id),
        )
        for row in rows:
            if _is_outbox_claimable(row, now=now, max_attempts=max_attempts):
                row.lease_token = uuid4()
                row.lease_expires_at = now + timedelta(seconds=lease_seconds)
                row.attempt_count += 1
                row.updated_at = now
                claimed.append(self._copy_outbox(row))
        return claimed

    async def claim_due_apple_revocation_outbox(
        self,
        *,
        limit: int,
        lease_seconds: int,
        max_attempts: int,
        now: datetime,
    ) -> list[AppleOutboxItem]:
        if limit <= 0:
            return []
        eligible = sorted(
            (
                r
                for r in self._outbox.values()
                if _is_outbox_claimable(r, now=now, max_attempts=max_attempts)
            ),
            key=lambda r: (r.next_retry_at or r.created_at, r.created_at, r.id),
        )
        claimed: list[AppleOutboxItem] = []
        for row in eligible[:limit]:
            row.lease_token = uuid4()
            row.lease_expires_at = now + timedelta(seconds=lease_seconds)
            row.attempt_count += 1
            row.updated_at = now
            claimed.append(self._copy_outbox(row))
        return claimed

    async def complete_apple_revocation_attempt(
        self,
        outbox_id: UUID,
        *,
        lease_token: UUID,
        new_status: str,
        http_status: Optional[int],
        error_code: Optional[str],
        next_retry_at: Optional[datetime],
        now: datetime,
    ) -> bool:
        row = self._outbox.get(outbox_id)
        if row is None or row.status != "pending_retry" or row.lease_token != lease_token:
            return False
        if new_status == "succeeded":
            row.status = "succeeded"
            row.token_ciphertext = None
            row.lease_token = None
            row.lease_expires_at = None
            row.next_retry_at = None
            row.last_http_status = http_status
            row.last_error_code = None
            row.updated_at = now
            return True
        if new_status == "pending_retry":
            if next_retry_at is None:
                raise ValueError("next_retry_at is required for pending_retry")
            row.status = "pending_retry"
            row.lease_token = None
            row.lease_expires_at = None
            row.next_retry_at = next_retry_at
            row.last_http_status = http_status
            row.last_error_code = error_code
            row.updated_at = now
            return True
        if new_status == "dead_letter":
            row.status = "dead_letter"
            row.lease_token = None
            row.lease_expires_at = None
            row.next_retry_at = None
            row.last_http_status = http_status
            row.last_error_code = error_code
            row.updated_at = now
            return True
        raise ValueError(f"Unsupported outbox status: {new_status!r}")

    async def get_apple_revocation_outbox_statuses(
        self,
        outbox_ids: Sequence[UUID],
    ) -> dict[UUID, AppleOutboxItem]:
        return {
            oid: self._copy_outbox(self._outbox[oid])
            for oid in outbox_ids
            if oid in self._outbox
        }

    async def count_unresolved_apple_revocation_outbox(self) -> int:
        return sum(
            1
            for r in self._outbox.values()
            if r.status in ("pending_retry", "dead_letter")
        )


_LINKED_PROVIDERS_EXPR = (
    "COALESCE((SELECT array_agg(DISTINCT ui.provider ORDER BY ui.provider) "
    "FROM public.user_identities ui "
    "WHERE ui.user_id = public.users.user_id), ARRAY[]::text[]) AS linked_providers"
)


def _row_to_user(row: Any) -> UserRecord:
    raw_providers = row["linked_providers"] if "linked_providers" in row else ()
    return UserRecord(
        user_id=row["user_id"],
        email=row["email"],
        password_hash=row["password_hash"],
        display_name=row["display_name"],
        status=row["status"],
        created_at=row["created_at"],
        updated_at=row["updated_at"],
        linked_providers=tuple(raw_providers or ()),
    )


def _parse_jsonb_credentials(raw: Any) -> dict[str, str]:
    if raw is None:
        return {}
    if isinstance(raw, str):
        raw = json.loads(raw)
    if isinstance(raw, dict):
        return {str(k): str(v) for k, v in raw.items()}
    return {}


def _row_to_outbox_item(row: Any) -> AppleOutboxItem:
    return AppleOutboxItem(
        id=row["id"],
        user_id=row["user_id"],
        provider=row["provider"],
        apple_client_id=row["apple_client_id"],
        token_ciphertext=row["token_ciphertext"],
        status=row["status"],
        attempt_count=int(row["attempt_count"]),
        lease_token=row["lease_token"],
        lease_expires_at=row["lease_expires_at"],
        next_retry_at=row["next_retry_at"],
        last_http_status=row["last_http_status"],
        last_error_code=row["last_error_code"],
        created_at=row["created_at"],
        updated_at=row["updated_at"],
    )


def _pg_affected_rows(status_tag: Any) -> int:
    if isinstance(status_tag, str):
        parts = status_tag.rsplit(" ", 1)
        if len(parts) == 2 and parts[1].isdigit():
            return int(parts[1])
    return 0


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
                f"""
                SELECT user_id, email, password_hash, display_name,
                       status, created_at, updated_at, {_LINKED_PROVIDERS_EXPR}
                FROM public.users
                WHERE lower(email) = $1
                """,
                norm_email,
            )
            return None if row is None else _row_to_user(row)

    async def get_user_by_id(self, user_id: str) -> Optional[UserRecord]:
        async with self._pool.acquire() as conn:
            row = await conn.fetchrow(
                f"""
                SELECT user_id, email, password_hash, display_name,
                       status, created_at, updated_at, {_LINKED_PROVIDERS_EXPR}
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
                    f"""
                    SELECT user_id, email, password_hash, display_name,
                           status, created_at, updated_at, {_LINKED_PROVIDERS_EXPR}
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
        await self.delete_user_account_and_enqueue_apple_revocations(
            user_id, now=datetime.now(timezone.utc)
        )

    async def create_apple_challenge(
        self,
        *,
        purpose: str,
        user_id: Optional[str],
        expires_at: datetime,
        now: datetime,
    ) -> str:
        if purpose not in ("login", "link"):
            raise ValueError(f"Unsupported Apple challenge purpose: {purpose!r}")
        if (purpose == "login" and user_id is not None) or (
            purpose == "link" and not user_id
        ):
            raise ValueError("Challenge purpose/user_id invariant violated")
        raw_nonce = secrets.token_urlsafe(32)
        nonce_hash = hash_apple_nonce(raw_nonce)
        async with self._pool.acquire() as conn:
            async with conn.transaction():
                await conn.execute(
                    """
                    INSERT INTO public.apple_auth_challenges (
                        nonce_hash, purpose, user_id, expires_at, consumed_at, created_at
                    )
                    VALUES ($1, $2, $3, $4, NULL, $5)
                    """,
                    nonce_hash,
                    purpose,
                    user_id,
                    expires_at,
                    now,
                )
        return raw_nonce

    async def consume_apple_challenge(
        self,
        raw_nonce: str,
        *,
        purpose: str,
        user_id: Optional[str],
        now: datetime,
    ) -> bool:
        if not raw_nonce:
            return False
        nonce_hash = hash_apple_nonce(raw_nonce)
        async with self._pool.acquire() as conn:
            async with conn.transaction():
                if purpose == "login":
                    if user_id is not None:
                        return False
                    consumed = await conn.fetchval(
                        """
                        UPDATE public.apple_auth_challenges
                           SET consumed_at = $2
                         WHERE nonce_hash = $1
                           AND purpose = 'login'
                           AND user_id IS NULL
                           AND consumed_at IS NULL
                           AND expires_at > $2
                        RETURNING nonce_hash
                        """,
                        nonce_hash,
                        now,
                    )
                elif purpose == "link":
                    if not user_id:
                        return False
                    consumed = await conn.fetchval(
                        """
                        UPDATE public.apple_auth_challenges
                           SET consumed_at = $3
                         WHERE nonce_hash = $1
                           AND purpose = 'link'
                           AND user_id = $2
                           AND consumed_at IS NULL
                           AND expires_at > $3
                        RETURNING nonce_hash
                        """,
                        nonce_hash,
                        user_id,
                        now,
                    )
                else:
                    return False
                return consumed is not None

    async def prune_expired_apple_challenges(
        self,
        *,
        now: datetime,
        older_than_seconds: int = 3600,
    ) -> int:
        cutoff = now - timedelta(seconds=older_than_seconds)
        async with self._pool.acquire() as conn:
            status_tag = await conn.execute(
                """
                DELETE FROM public.apple_auth_challenges
                 WHERE expires_at < $1
                """,
                cutoff,
            )
        return _pg_affected_rows(status_tag)

    async def get_user_by_apple_subject(self, provider_subject: str) -> Optional[UserRecord]:
        async with self._pool.acquire() as conn:
            row = await conn.fetchrow(
                f"""
                SELECT public.users.user_id, public.users.email, public.users.password_hash,
                       public.users.display_name, public.users.status,
                       public.users.created_at, public.users.updated_at,
                       {_LINKED_PROVIDERS_EXPR}
                  FROM public.users
                  JOIN public.user_identities ui
                    ON ui.user_id = public.users.user_id
                 WHERE ui.provider = 'apple'
                   AND ui.provider_subject = $1
                """,
                provider_subject,
            )
            return None if row is None else _row_to_user(row)

    @staticmethod
    async def _insert_refresh_and_fetch_user(
        conn: Any,
        *,
        user_id: str,
        now: datetime,
        expires_at: datetime,
        device_info: Optional[str],
    ) -> tuple[UserRecord, str, UUID]:
        raw_refresh = generate_refresh_token()
        token_hash = hash_refresh_token(raw_refresh)
        family_id = uuid4()
        await conn.execute(
            """
            INSERT INTO public.refresh_tokens (
                token_hash, user_id, family_id, device_info,
                auth_time, expires_at, revoked_at, replaced_by_hash, created_at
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
        user_row = await conn.fetchrow(
            f"""
            SELECT user_id, email, password_hash, display_name,
                   status, created_at, updated_at, {_LINKED_PROVIDERS_EXPR}
              FROM public.users
             WHERE user_id = $1
            """,
            user_id,
        )
        return _row_to_user(user_row), raw_refresh, family_id

    @staticmethod
    async def _insert_outbox_row(
        conn: Any,
        *,
        user_id: str,
        apple_client_id: str,
        token_ciphertext: str,
        now: datetime,
    ) -> UUID:
        oid = uuid4()
        await conn.execute(
            """
            INSERT INTO public.apple_revocation_outbox (
                id, user_id, provider, apple_client_id, token_ciphertext,
                status, attempt_count, next_retry_at, created_at, updated_at
            )
            VALUES ($1, $2, 'apple', $3, $4, 'pending_retry', 0, $5, $5, $5)
            """,
            oid,
            user_id,
            apple_client_id,
            token_ciphertext,
            now,
        )
        return oid

    async def authenticate_or_create_apple_user(
        self,
        *,
        provider_subject: str,
        apple_client_id: str,
        email: Optional[str],
        display_name: Optional[str],
        known_user_id: Optional[str],
        candidate_new_user_id: Optional[str],
        encrypted_refresh_token: Optional[str],
        now: datetime,
        refresh_ttl_seconds: int,
        device_info: Optional[str] = None,
        reencrypt_for_user: Optional[Callable[[str], str]] = None,
    ) -> AppleAuthUserResult:
        if encrypted_refresh_token is not None and not encrypted_refresh_token.strip():
            raise ValueError("encrypted_refresh_token must not be blank when supplied")
        norm_email = normalize_email(email) if email is not None else None
        expires_at = now + timedelta(seconds=refresh_ttl_seconds)

        if known_user_id is not None:
            handoff_oid: Optional[UUID] = None
            inactive = False
            res: Optional[AppleAuthUserResult] = None
            async with self._pool.acquire() as conn:
                async with conn.transaction():
                    u_row = await conn.fetchrow(
                        "SELECT status FROM public.users WHERE user_id = $1 FOR KEY SHARE",
                        known_user_id,
                    )
                    if u_row is None:
                        if encrypted_refresh_token is not None:
                            handoff_oid = await self._insert_outbox_row(
                                conn,
                                user_id=known_user_id,
                                apple_client_id=apple_client_id,
                                token_ciphertext=encrypted_refresh_token,
                                now=now,
                            )
                        else:
                            raise UserNotFoundError(known_user_id)
                    elif u_row["status"] != "active":
                        inactive = True
                    else:
                        ident_row = await conn.fetchrow(
                            """
                            SELECT id, provider_subject
                              FROM public.user_identities
                             WHERE user_id = $1 AND provider = 'apple'
                             FOR UPDATE
                            """,
                            known_user_id,
                        )
                        if ident_row is None or ident_row["provider_subject"] != provider_subject:
                            if encrypted_refresh_token is not None:
                                handoff_oid = await self._insert_outbox_row(
                                    conn,
                                    user_id=known_user_id,
                                    apple_client_id=apple_client_id,
                                    token_ciphertext=encrypted_refresh_token,
                                    now=now,
                                )
                            else:
                                raise UserNotFoundError(known_user_id)
                        else:
                            if encrypted_refresh_token is not None:
                                patch_json = json.dumps({apple_client_id: encrypted_refresh_token})
                                await conn.execute(
                                    """
                                    UPDATE public.user_identities
                                       SET revocation_credentials = revocation_credentials || $2::jsonb,
                                           email = COALESCE($3, email),
                                           updated_at = $4
                                     WHERE id = $1
                                    """,
                                    ident_row["id"],
                                    patch_json,
                                    norm_email,
                                    now,
                                )
                            elif norm_email is not None:
                                await conn.execute(
                                    """
                                    UPDATE public.user_identities
                                       SET email = $2,
                                           updated_at = $3
                                     WHERE id = $1
                                    """,
                                    ident_row["id"],
                                    norm_email,
                                    now,
                                )
                            user_rec, raw_ref, fam_id = await self._insert_refresh_and_fetch_user(
                                conn,
                                user_id=known_user_id,
                                now=now,
                                expires_at=expires_at,
                                device_info=device_info,
                            )
                            res = AppleAuthUserResult(
                                user=user_rec,
                                raw_refresh_token=raw_ref,
                                family_id=fam_id,
                                refresh_expires_at=expires_at,
                                auth_time=now,
                                created_new_user=False,
                            )
            if handoff_oid is not None:
                raise AppleOutboxHandoffCommittedError(handoff_oid)
            if inactive:
                raise AccountInactiveError(known_user_id)
            assert res is not None
            return res

        if not encrypted_refresh_token or not encrypted_refresh_token.strip():
            raise ValueError("encrypted_refresh_token is required when creating a new Apple user")
        target_uid = candidate_new_user_id or generate_user_id()
        creds_json = json.dumps({apple_client_id: encrypted_refresh_token})
        async with self._pool.acquire() as conn:
            try:
                async with conn.transaction():
                    await conn.execute(
                        """
                        INSERT INTO public.users (
                            user_id, email, password_hash, display_name, status, created_at, updated_at
                        )
                        VALUES ($1, NULL, NULL, $2, 'active', $3, $3)
                        """,
                        target_uid,
                        display_name,
                        now,
                    )
                    await conn.execute(
                        """
                        INSERT INTO public.user_identities (
                            user_id, provider, provider_subject, email,
                            revocation_credentials, created_at, updated_at
                        )
                        VALUES ($1, 'apple', $2, $3, $4::jsonb, $5, $5)
                        """,
                        target_uid,
                        provider_subject,
                        norm_email,
                        creds_json,
                        now,
                    )
                    user_rec, raw_ref, fam_id = await self._insert_refresh_and_fetch_user(
                        conn,
                        user_id=target_uid,
                        now=now,
                        expires_at=expires_at,
                        device_info=device_info,
                    )
                    return AppleAuthUserResult(
                        user=user_rec,
                        raw_refresh_token=raw_ref,
                        family_id=fam_id,
                        refresh_expires_at=expires_at,
                        auth_time=now,
                        created_new_user=True,
                    )
            except Exception as exc:
                if getattr(exc, "sqlstate", None) != "23505":
                    raise

            # Concurrent first-signup race: resolve winner under users-first locking or persist outbox handoff.
            handoff_oid = None
            winner_inactive: Optional[str] = None
            race_res: Optional[AppleAuthUserResult] = None
            async with conn.transaction():
                win_ident = await conn.fetchrow(
                    """
                    SELECT user_id
                      FROM public.user_identities
                     WHERE provider = 'apple' AND provider_subject = $1
                    """,
                    provider_subject,
                )
                if win_ident is None:
                    if encrypted_refresh_token is not None:
                        handoff_oid = await self._insert_outbox_row(
                            conn,
                            user_id=target_uid,
                            apple_client_id=apple_client_id,
                            token_ciphertext=encrypted_refresh_token,
                            now=now,
                        )
                    else:
                        raise UserNotFoundError(provider_subject)
                else:
                    winner_uid = win_ident["user_id"]
                    winner_row = await conn.fetchrow(
                        "SELECT status FROM public.users WHERE user_id = $1 FOR KEY SHARE",
                        winner_uid,
                    )
                    if winner_row is None:
                        if encrypted_refresh_token is not None:
                            handoff_oid = await self._insert_outbox_row(
                                conn,
                                user_id=target_uid,
                                apple_client_id=apple_client_id,
                                token_ciphertext=encrypted_refresh_token,
                                now=now,
                            )
                        else:
                            raise UserNotFoundError(winner_uid)
                    elif winner_row["status"] != "active":
                        winner_inactive = winner_uid
                    else:
                        locked_ident = await conn.fetchrow(
                            """
                            SELECT id
                              FROM public.user_identities
                             WHERE user_id = $1 AND provider = 'apple'
                             FOR UPDATE
                            """,
                            winner_uid,
                        )
                        if locked_ident is None:
                            if encrypted_refresh_token is not None:
                                handoff_oid = await self._insert_outbox_row(
                                    conn,
                                    user_id=target_uid,
                                    apple_client_id=apple_client_id,
                                    token_ciphertext=encrypted_refresh_token,
                                    now=now,
                                )
                            else:
                                raise UserNotFoundError(winner_uid)
                        else:
                            reencrypted_ct = (
                                reencrypt_for_user(winner_uid)
                                if reencrypt_for_user is not None
                                else encrypted_refresh_token
                            )
                            if reencrypted_ct is not None:
                                if not reencrypted_ct.strip():
                                    raise ValueError("encrypted_refresh_token must not be blank when supplied")
                                patch_json = json.dumps({apple_client_id: reencrypted_ct})
                                await conn.execute(
                                    """
                                    UPDATE public.user_identities
                                       SET revocation_credentials = revocation_credentials || $2::jsonb,
                                           email = COALESCE($3, email),
                                           updated_at = $4
                                     WHERE id = $1
                                    """,
                                    locked_ident["id"],
                                    patch_json,
                                    norm_email,
                                    now,
                                )
                            elif norm_email is not None:
                                await conn.execute(
                                    """
                                    UPDATE public.user_identities
                                       SET email = $2,
                                           updated_at = $3
                                     WHERE id = $1
                                    """,
                                    locked_ident["id"],
                                    norm_email,
                                    now,
                                )
                            user_rec, raw_ref, fam_id = await self._insert_refresh_and_fetch_user(
                                conn,
                                user_id=winner_uid,
                                now=now,
                                expires_at=expires_at,
                                device_info=device_info,
                            )
                            race_res = AppleAuthUserResult(
                                user=user_rec,
                                raw_refresh_token=raw_ref,
                                family_id=fam_id,
                                refresh_expires_at=expires_at,
                                auth_time=now,
                                created_new_user=False,
                            )

            if handoff_oid is not None:
                raise AppleOutboxHandoffCommittedError(handoff_oid)
            if winner_inactive is not None:
                raise AccountInactiveError(winner_inactive)
            assert race_res is not None
            return race_res

    async def link_apple_identity(
        self,
        *,
        user_id: str,
        provider_subject: str,
        apple_client_id: str,
        email: Optional[str],
        encrypted_refresh_token: str,
        now: datetime,
    ) -> UserRecord:
        if not encrypted_refresh_token or not encrypted_refresh_token.strip():
            raise ValueError("encrypted_refresh_token is required when linking an Apple identity")
        norm_email = normalize_email(email) if email is not None else None
        handoff_oid: Optional[UUID] = None
        result_user: Optional[UserRecord] = None
        inactive = False
        pw_required = False

        async with self._pool.acquire() as conn:
            async with conn.transaction():
                u_row = await conn.fetchrow(
                    """
                    SELECT user_id, password_hash, status
                      FROM public.users
                     WHERE user_id = $1
                     FOR UPDATE
                    """,
                    user_id,
                )
                if u_row is None:
                    handoff_oid = await self._insert_outbox_row(
                        conn,
                        user_id=user_id,
                        apple_client_id=apple_client_id,
                        token_ciphertext=encrypted_refresh_token,
                        now=now,
                    )
                elif u_row["status"] != "active":
                    inactive = True
                elif u_row["password_hash"] is None:
                    pw_required = True
                else:
                    own_ident = await conn.fetchrow(
                        """
                        SELECT id, provider_subject
                          FROM public.user_identities
                         WHERE user_id = $1 AND provider = 'apple'
                         FOR UPDATE
                        """,
                        user_id,
                    )
                    if own_ident is not None:
                        if own_ident["provider_subject"] != provider_subject:
                            raise AppleIdentityConflictError(
                                "account already linked to another Apple identity"
                            )
                        patch_json = json.dumps({apple_client_id: encrypted_refresh_token})
                        await conn.execute(
                            """
                            UPDATE public.user_identities
                               SET revocation_credentials = revocation_credentials || $2::jsonb,
                                   email = COALESCE($3, email),
                                   updated_at = $4
                             WHERE id = $1
                            """,
                            own_ident["id"],
                            patch_json,
                            norm_email,
                            now,
                        )
                    else:
                        creds_json = json.dumps({apple_client_id: encrypted_refresh_token})
                        try:
                            async with conn.transaction():
                                await conn.execute(
                                    """
                                    INSERT INTO public.user_identities (
                                        user_id, provider, provider_subject, email,
                                        revocation_credentials, created_at, updated_at
                                    )
                                    VALUES ($1, 'apple', $2, $3, $4::jsonb, $5, $5)
                                    """,
                                    user_id,
                                    provider_subject,
                                    norm_email,
                                    creds_json,
                                    now,
                                )
                        except Exception as exc:
                            if getattr(exc, "sqlstate", None) == "23505":
                                raise AppleIdentityConflictError(
                                    "Apple identity is already linked to another account"
                                ) from None
                            raise

                    updated_row = await conn.fetchrow(
                        f"""
                        SELECT user_id, email, password_hash, display_name,
                               status, created_at, updated_at, {_LINKED_PROVIDERS_EXPR}
                          FROM public.users
                         WHERE user_id = $1
                        """,
                        user_id,
                    )
                    result_user = _row_to_user(updated_row)

        if handoff_oid is not None:
            raise AppleOutboxHandoffCommittedError(handoff_oid)
        if inactive:
            raise AccountInactiveError(user_id)
        if pw_required:
            raise ApplePasswordRequiredError(user_id)
        assert result_user is not None
        return result_user

    async def delete_user_account_and_enqueue_apple_revocations(
        self,
        user_id: str,
        *,
        now: datetime,
    ) -> list[UUID]:
        outbox_ids: list[UUID] = []
        async with self._pool.acquire() as conn:
            async with conn.transaction():
                # Lock users row FIRST before reading user_identities, advisory lock, or child deletes.
                user_row = await conn.fetchrow(
                    "SELECT status FROM public.users WHERE user_id = $1 FOR UPDATE",
                    user_id,
                )
                if user_row is None:
                    raise UserNotFoundError(user_id)
                if user_row["status"] != "active":
                    raise AccountInactiveError(user_id)

                ident_row = await conn.fetchrow(
                    """
                    SELECT revocation_credentials
                      FROM public.user_identities
                     WHERE user_id = $1 AND provider = 'apple'
                     FOR UPDATE
                    """,
                    user_id,
                )
                creds = (
                    _parse_jsonb_credentials(ident_row["revocation_credentials"])
                    if ident_row is not None
                    else {}
                )

                await conn.execute(
                    "SELECT pg_advisory_xact_lock(hashtextextended('uts:' || $1::text, 0))",
                    user_id,
                )
                await conn.execute(
                    "DELETE FROM public.user_training_sets WHERE user_id = $1",
                    user_id,
                )
                await conn.execute(
                    "DELETE FROM public.sync_pending_states WHERE user_id = $1",
                    user_id,
                )
                await conn.execute(
                    "DELETE FROM public.sync_review_archives WHERE user_id = $1",
                    user_id,
                )
                await conn.execute(
                    "DELETE FROM public.sync_user_settings WHERE user_id = $1",
                    user_id,
                )
                await conn.execute(
                    "DELETE FROM public.sync_deleted_identities WHERE user_id = $1",
                    user_id,
                )
                await conn.execute(
                    "DELETE FROM public.sync_trade_operations WHERE user_id = $1",
                    user_id,
                )
                await conn.execute(
                    "DELETE FROM public.sync_training_records WHERE user_id = $1",
                    user_id,
                )
                await conn.execute(
                    "DELETE FROM public.sync_training_epochs WHERE user_id = $1",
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

                for client_id, ct in sorted(creds.items()):
                    oid = await self._insert_outbox_row(
                        conn,
                        user_id=user_id,
                        apple_client_id=client_id,
                        token_ciphertext=ct,
                        now=now,
                    )
                    outbox_ids.append(oid)
        return outbox_ids

    async def enqueue_apple_revocation_handoff(
        self,
        *,
        user_id: str,
        apple_client_id: str,
        token_ciphertext: str,
        now: datetime,
    ) -> UUID:
        async with self._pool.acquire() as conn:
            async with conn.transaction():
                return await self._insert_outbox_row(
                    conn,
                    user_id=user_id,
                    apple_client_id=apple_client_id,
                    token_ciphertext=token_ciphertext,
                    now=now,
                )

    async def reap_abandoned_and_exhausted_apple_outbox(
        self,
        *,
        now: datetime,
        max_attempts: int,
    ) -> int:
        async with self._pool.acquire() as conn:
            async with conn.transaction():
                s1 = await conn.execute(
                    """
                    UPDATE public.apple_revocation_outbox
                       SET status = 'dead_letter',
                           lease_token = NULL,
                           lease_expires_at = NULL,
                           next_retry_at = NULL,
                           last_error_code = COALESCE(last_error_code, 'max_attempts_reached'),
                           updated_at = $1
                     WHERE status = 'pending_retry'
                       AND attempt_count >= $2
                       AND (lease_token IS NULL OR lease_expires_at <= $1)
                    """,
                    now,
                    max_attempts,
                )
                s2 = await conn.execute(
                    """
                    UPDATE public.apple_revocation_outbox
                       SET lease_token = NULL,
                           lease_expires_at = NULL,
                           next_retry_at = $1,
                           last_error_code = COALESCE(last_error_code, 'lease_expired'),
                           updated_at = $1
                     WHERE status = 'pending_retry'
                       AND attempt_count < $2
                       AND lease_token IS NOT NULL
                       AND lease_expires_at <= $1
                    """,
                    now,
                    max_attempts,
                )
        return _pg_affected_rows(s1) + _pg_affected_rows(s2)

    async def claim_apple_revocation_outbox_by_ids(
        self,
        outbox_ids: Sequence[UUID],
        *,
        lease_seconds: int,
        max_attempts: int,
        now: datetime,
    ) -> list[AppleOutboxItem]:
        if not outbox_ids:
            return []
        lease_expires_at = now + timedelta(seconds=lease_seconds)
        async with self._pool.acquire() as conn:
            async with conn.transaction():
                rows = await conn.fetch(
                    """
                    WITH candidate AS (
                        SELECT id
                          FROM public.apple_revocation_outbox
                         WHERE id = ANY($1::uuid[])
                           AND status = 'pending_retry'
                           AND next_retry_at IS NOT NULL
                           AND next_retry_at <= $2
                           AND (lease_token IS NULL OR lease_expires_at <= $2)
                           AND attempt_count < $3
                         ORDER BY created_at ASC, id ASC
                         FOR UPDATE SKIP LOCKED
                    )
                    UPDATE public.apple_revocation_outbox o
                       SET lease_token = gen_random_uuid(),
                           lease_expires_at = $4,
                           attempt_count = o.attempt_count + 1,
                           updated_at = $2
                      FROM candidate c
                     WHERE o.id = c.id
                    RETURNING o.id, o.user_id, o.provider, o.apple_client_id,
                              o.token_ciphertext, o.status, o.attempt_count,
                              o.lease_token, o.lease_expires_at, o.next_retry_at,
                              o.last_http_status, o.last_error_code,
                              o.created_at, o.updated_at
                    """,
                    list(outbox_ids),
                    now,
                    max_attempts,
                    lease_expires_at,
                )
        return [_row_to_outbox_item(r) for r in rows]

    async def claim_due_apple_revocation_outbox(
        self,
        *,
        limit: int,
        lease_seconds: int,
        max_attempts: int,
        now: datetime,
    ) -> list[AppleOutboxItem]:
        if limit <= 0:
            return []
        lease_expires_at = now + timedelta(seconds=lease_seconds)
        async with self._pool.acquire() as conn:
            async with conn.transaction():
                rows = await conn.fetch(
                    """
                    WITH candidate AS (
                        SELECT id
                          FROM public.apple_revocation_outbox
                         WHERE status = 'pending_retry'
                           AND next_retry_at <= $1
                           AND (lease_token IS NULL OR lease_expires_at <= $1)
                           AND attempt_count < $2
                         ORDER BY next_retry_at ASC, created_at ASC, id ASC
                         LIMIT $3
                         FOR UPDATE SKIP LOCKED
                    )
                    UPDATE public.apple_revocation_outbox o
                       SET lease_token = gen_random_uuid(),
                           lease_expires_at = $4,
                           attempt_count = o.attempt_count + 1,
                           updated_at = $1
                      FROM candidate c
                     WHERE o.id = c.id
                    RETURNING o.id, o.user_id, o.provider, o.apple_client_id,
                              o.token_ciphertext, o.status, o.attempt_count,
                              o.lease_token, o.lease_expires_at, o.next_retry_at,
                              o.last_http_status, o.last_error_code,
                              o.created_at, o.updated_at
                    """,
                    now,
                    max_attempts,
                    limit,
                    lease_expires_at,
                )
        return [_row_to_outbox_item(r) for r in rows]

    async def complete_apple_revocation_attempt(
        self,
        outbox_id: UUID,
        *,
        lease_token: UUID,
        new_status: str,
        http_status: Optional[int],
        error_code: Optional[str],
        next_retry_at: Optional[datetime],
        now: datetime,
    ) -> bool:
        async with self._pool.acquire() as conn:
            async with conn.transaction():
                if new_status == "succeeded":
                    status_tag = await conn.execute(
                        """
                        UPDATE public.apple_revocation_outbox
                           SET status = 'succeeded',
                               token_ciphertext = NULL,
                               lease_token = NULL,
                               lease_expires_at = NULL,
                               next_retry_at = NULL,
                               last_http_status = $3,
                               last_error_code = NULL,
                               updated_at = $4
                         WHERE id = $1
                           AND lease_token = $2
                           AND status = 'pending_retry'
                        """,
                        outbox_id,
                        lease_token,
                        http_status,
                        now,
                    )
                elif new_status == "pending_retry":
                    if next_retry_at is None:
                        raise ValueError("next_retry_at is required for pending_retry")
                    status_tag = await conn.execute(
                        """
                        UPDATE public.apple_revocation_outbox
                           SET status = 'pending_retry',
                               lease_token = NULL,
                               lease_expires_at = NULL,
                               next_retry_at = $3,
                               last_http_status = $4,
                               last_error_code = $5,
                               updated_at = $6
                         WHERE id = $1
                           AND lease_token = $2
                           AND status = 'pending_retry'
                        """,
                        outbox_id,
                        lease_token,
                        next_retry_at,
                        http_status,
                        error_code,
                        now,
                    )
                elif new_status == "dead_letter":
                    status_tag = await conn.execute(
                        """
                        UPDATE public.apple_revocation_outbox
                           SET status = 'dead_letter',
                               lease_token = NULL,
                               lease_expires_at = NULL,
                               next_retry_at = NULL,
                               last_http_status = $3,
                               last_error_code = $4,
                               updated_at = $5
                         WHERE id = $1
                           AND lease_token = $2
                           AND status = 'pending_retry'
                        """,
                        outbox_id,
                        lease_token,
                        http_status,
                        error_code,
                        now,
                    )
                else:
                    raise ValueError(f"Unsupported outbox status: {new_status!r}")
        return _pg_affected_rows(status_tag) == 1

    async def get_apple_revocation_outbox_statuses(
        self,
        outbox_ids: Sequence[UUID],
    ) -> dict[UUID, AppleOutboxItem]:
        if not outbox_ids:
            return {}
        async with self._pool.acquire() as conn:
            rows = await conn.fetch(
                """
                SELECT id, user_id, provider, apple_client_id, token_ciphertext,
                       status, attempt_count, lease_token, lease_expires_at,
                       next_retry_at, last_http_status, last_error_code,
                       created_at, updated_at
                  FROM public.apple_revocation_outbox
                 WHERE id = ANY($1::uuid[])
                """,
                list(outbox_ids),
            )
        return {row["id"]: _row_to_outbox_item(row) for row in rows}

    async def count_unresolved_apple_revocation_outbox(self) -> int:
        async with self._pool.acquire() as conn:
            cnt = await conn.fetchval(
                """
                SELECT count(*)
                  FROM public.apple_revocation_outbox
                 WHERE status IN ('pending_retry', 'dead_letter')
                """
            )
        return int(cnt or 0)
