"""Apple revocation outbox delivery and supervised background worker."""

from __future__ import annotations

import asyncio
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from typing import Callable, Optional, Sequence
from uuid import UUID

from app.apple_auth import (
    AppleAuthService,
    AppleTokenDecryptionError,
    RevokeRetryableFailure,
    RevokeSucceeded,
    RevokeTerminalFailure,
)
from app.auth_repo import AppleOutboxItem, AuthRepository

_MAX_RETRY_BACKOFF_SECONDS = 3600
_BASE_RETRY_BACKOFF_SECONDS = 30


@dataclass(frozen=True)
class AppleOutboxDeliveryResult:
    outbox_id: UUID
    final_status: str
    applied: bool
    http_status: Optional[int]
    error_code: Optional[str]


def _utc_now() -> datetime:
    return datetime.now(timezone.utc)


def compute_retry_backoff_seconds(
    attempt_count: int,
    *,
    retry_after_seconds: Optional[int] = None,
) -> int:
    """Compute bounded exponential retry delay honoring upstream Retry-After up to 3600s."""
    exp_shift = max(0, min(16, int(attempt_count) - 1))
    base = min(_MAX_RETRY_BACKOFF_SECONDS, _BASE_RETRY_BACKOFF_SECONDS * (1 << exp_shift))
    if retry_after_seconds is not None and retry_after_seconds > 0:
        return min(_MAX_RETRY_BACKOFF_SECONDS, max(base, int(retry_after_seconds)))
    return base


async def _deliver_claimed_item(
    item: AppleOutboxItem,
    *,
    repo: AuthRepository,
    apple_auth_service: AppleAuthService,
    max_attempts: int,
    now_fn: Callable[[], datetime],
) -> AppleOutboxDeliveryResult:
    if not item.token_ciphertext:
        new_status = "dead_letter"
        http_status: Optional[int] = None
        error_code: Optional[str] = "token_decryption_failed"
        next_retry_at: Optional[datetime] = None
    else:
        try:
            plaintext = apple_auth_service.cipher.decrypt(
                item.token_ciphertext,
                user_id=item.user_id,
                apple_client_id=item.apple_client_id,
            )
        except (AppleTokenDecryptionError, ValueError):
            new_status = "dead_letter"
            http_status = None
            error_code = "token_decryption_failed"
            next_retry_at = None
        else:
            outcome = await apple_auth_service.revoke_refresh_token(
                plaintext,
                client_id=item.apple_client_id,
            )
            if isinstance(outcome, RevokeSucceeded):
                new_status = "succeeded"
                http_status = outcome.http_status
                error_code = None
                next_retry_at = None
            elif isinstance(outcome, RevokeTerminalFailure):
                new_status = "dead_letter"
                http_status = outcome.http_status
                error_code = outcome.error_code
                next_retry_at = None
            else:
                assert isinstance(outcome, RevokeRetryableFailure)
                http_status = outcome.http_status
                error_code = outcome.error_code
                if item.attempt_count >= max_attempts:
                    new_status = "dead_letter"
                    next_retry_at = None
                else:
                    delay_seconds = compute_retry_backoff_seconds(
                        item.attempt_count,
                        retry_after_seconds=outcome.retry_after_seconds,
                    )
                    new_status = "pending_retry"
                    next_retry_at = now_fn() + timedelta(seconds=delay_seconds)

    applied = await repo.complete_apple_revocation_attempt(
        item.id,
        lease_token=item.lease_token,
        new_status=new_status,
        http_status=http_status,
        error_code=error_code,
        next_retry_at=next_retry_at,
        now=now_fn(),
    )
    return AppleOutboxDeliveryResult(
        outbox_id=item.id,
        final_status=new_status,
        applied=applied,
        http_status=http_status,
        error_code=error_code,
    )


async def deliver_outbox_items(
    repo: AuthRepository,
    apple_auth_service: Optional[AppleAuthService],
    *,
    outbox_ids: Optional[Sequence[UUID]] = None,
    enabled: bool = True,
    lease_seconds: int = 30,
    max_attempts: int = 8,
    batch_limit: Optional[int] = None,
    now_fn: Callable[[], datetime] = _utc_now,
) -> list[AppleOutboxDeliveryResult]:
    """Claim and deliver Apple revocation outbox rows outside any DB transaction."""
    if not enabled or apple_auth_service is None:
        return []

    claim_now = now_fn()
    if outbox_ids is not None:
        if not outbox_ids:
            return []
        claimed = await repo.claim_apple_revocation_outbox_by_ids(
            outbox_ids,
            lease_seconds=lease_seconds,
            max_attempts=max_attempts,
            now=claim_now,
        )
    else:
        available = apple_auth_service.available_http_capacity()
        if batch_limit is not None:
            available = min(available, max(0, int(batch_limit)))
        if available <= 0:
            return []
        claimed = await repo.claim_due_apple_revocation_outbox(
            limit=available,
            lease_seconds=lease_seconds,
            max_attempts=max_attempts,
            now=claim_now,
        )

    if not claimed:
        return []

    tasks = [
        asyncio.create_task(
            _deliver_claimed_item(
                item,
                repo=repo,
                apple_auth_service=apple_auth_service,
                max_attempts=max_attempts,
                now_fn=now_fn,
            )
        )
        for item in claimed
    ]
    try:
        results = await asyncio.gather(*tasks)
    except BaseException:
        pending = [task for task in tasks if not task.done()]
        for task in pending:
            task.cancel()
        if pending:
            await asyncio.gather(*pending, return_exceptions=True)
        raise
    return list(results)


async def run_apple_outbox_cycle(
    repo: AuthRepository,
    apple_auth_service: Optional[AppleAuthService],
    *,
    enabled: bool,
    lease_seconds: int = 30,
    max_attempts: int = 8,
    now_fn: Callable[[], datetime] = _utc_now,
) -> list[AppleOutboxDeliveryResult]:
    """Prune expired Apple challenges, then reap & deliver due outbox rows if enabled."""
    await repo.prune_expired_apple_challenges(now=now_fn())
    if not enabled or apple_auth_service is None:
        return []
    await repo.reap_abandoned_and_exhausted_apple_outbox(
        now=now_fn(),
        max_attempts=max_attempts,
    )
    return await deliver_outbox_items(
        repo,
        apple_auth_service,
        enabled=True,
        lease_seconds=lease_seconds,
        max_attempts=max_attempts,
        now_fn=now_fn,
    )


async def run_apple_outbox_worker(
    repo: AuthRepository,
    apple_auth_service: Optional[AppleAuthService],
    *,
    enabled: bool,
    poll_interval_seconds: int = 10,
    lease_seconds: int = 30,
    max_attempts: int = 8,
    stop_event: Optional[asyncio.Event] = None,
    now_fn: Callable[[], datetime] = _utc_now,
) -> None:
    """Supervised outbox polling loop; surfaces unexpected exceptions to the caller."""
    interval = max(1, int(poll_interval_seconds))
    while True:
        await run_apple_outbox_cycle(
            repo,
            apple_auth_service,
            enabled=enabled,
            lease_seconds=lease_seconds,
            max_attempts=max_attempts,
            now_fn=now_fn,
        )
        if stop_event is None:
            await asyncio.sleep(interval)
        else:
            try:
                await asyncio.wait_for(stop_event.wait(), timeout=interval)
                return
            except asyncio.TimeoutError:
                continue
