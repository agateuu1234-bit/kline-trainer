"""Unit tests for WP-B2 Apple revocation outbox delivery and supervised worker."""
from __future__ import annotations

import asyncio
import inspect
from datetime import datetime, timedelta, timezone
from typing import Optional
from uuid import UUID, uuid4

import pytest

from app.apple_auth import (
    AppleTokenCipher,
    RevokeRetryableFailure,
    RevokeSucceeded,
    RevokeTerminalFailure,
)
from app.auth_repo import AppleOutboxItem, InMemoryAuthRepository

NOW = datetime(2026, 12, 14, 12, 0, 0, tzinfo=timezone.utc)


def _cipher() -> AppleTokenCipher:
    return AppleTokenCipher(
        keyring={"k1": b"\x11" * 32},
        active_key_id="k1",
    )


class _StubAppleAuthService:
    def __init__(
        self,
        cipher: AppleTokenCipher,
        *,
        capacity: int = 4,
        outcomes: Optional[dict[str, object]] = None,
    ) -> None:
        self._cipher = cipher
        self._capacity = capacity
        self.outcomes = outcomes or {}
        self.revoked_calls: list[tuple[str, str]] = []

    @property
    def cipher(self) -> AppleTokenCipher:
        return self._cipher

    def available_http_capacity(self) -> int:
        return self._capacity

    async def revoke_refresh_token(self, refresh_token: str, *, client_id: str):
        self.revoked_calls.append((client_id, refresh_token))
        res = self.outcomes.get(client_id)
        if callable(res):
            out = res(refresh_token, client_id)
            return await out if inspect.isawaitable(out) else out
        if res is not None:
            return res
        return RevokeSucceeded(http_status=200)


async def _seed_user_with_apple(
    repo: InMemoryAuthRepository,
    cipher: AppleTokenCipher,
    *,
    subject: str = "apple-sub-1",
    client_tokens: dict[str, str] | None = None,
) -> tuple[str, list[UUID]]:
    tokens = client_tokens or {"com.kline.app": "rt-secret-1"}
    cand_uid = f"usr_{uuid4().hex}"
    encrypted = {
        aud: cipher.encrypt(tok, user_id=cand_uid, apple_client_id=aud)
        for aud, tok in tokens.items()
    }
    first_aud = next(iter(tokens))
    auth_res = await repo.authenticate_or_create_apple_user(
        provider_subject=subject,
        apple_client_id=first_aud,
        email="user@privaterelay.appleid.com",
        display_name="Apple User",
        known_user_id=None,
        candidate_new_user_id=cand_uid,
        encrypted_refresh_token=encrypted[first_aud],
        refresh_ttl_seconds=604800,
        now=NOW,
    )
    uid = auth_res.user.user_id
    # Merge any additional audience tokens under real user_id AAD
    for aud, ct in encrypted.items():
        if aud == first_aud:
            continue
        await repo.authenticate_or_create_apple_user(
            provider_subject=subject,
            apple_client_id=aud,
            email="user@privaterelay.appleid.com",
            display_name="Apple User",
            known_user_id=uid,
            candidate_new_user_id=None,
            encrypted_refresh_token=ct,
            refresh_ttl_seconds=604800,
            now=NOW,
        )
    oids = await repo.delete_user_account_and_enqueue_apple_revocations(uid, now=NOW)
    return uid, list(oids)


def test_deliver_outbox_disabled_never_claims_or_increments() -> None:
    from app.apple_outbox import deliver_outbox_items

    async def _run() -> None:
        repo = InMemoryAuthRepository()
        cipher = _cipher()
        _uid, oids = await _seed_user_with_apple(repo, cipher)
        svc = _StubAppleAuthService(cipher)

        results = await deliver_outbox_items(
            repo,
            svc,
            outbox_ids=oids,
            enabled=False,
            now_fn=lambda: NOW,
        )
        assert results == []
        assert svc.revoked_calls == []
        row = (await repo.get_apple_revocation_outbox_statuses(oids))[oids[0]]
        assert row.status == "pending_retry"
        assert row.attempt_count == 0
        assert row.lease_token is None

    asyncio.run(_run())


def test_deliver_outbox_success_scrubs_ciphertext_and_clears_lease() -> None:
    from app.apple_outbox import deliver_outbox_items

    async def _run() -> None:
        for code in (200, 202, 204):
            repo = InMemoryAuthRepository()
            cipher = _cipher()
            _uid, oids = await _seed_user_with_apple(repo, cipher)
            svc = _StubAppleAuthService(cipher, outcomes={"com.kline.app": RevokeSucceeded(http_status=code)})

            results = await deliver_outbox_items(
                repo,
                svc,
                outbox_ids=oids,
                enabled=True,
                lease_seconds=30,
                max_attempts=8,
                now_fn=lambda: NOW,
            )
            assert len(results) == 1
            assert results[0].final_status == "succeeded"
            assert results[0].applied is True
            assert svc.revoked_calls == [("com.kline.app", "rt-secret-1")]

            row = (await repo.get_apple_revocation_outbox_statuses(oids))[oids[0]]
            assert row.status == "succeeded"
            assert row.token_ciphertext is None
            assert row.lease_token is None
            assert row.lease_expires_at is None
            assert row.next_retry_at is None
            assert row.last_http_status == code
            assert row.last_error_code is None

    asyncio.run(_run())


def test_deliver_outbox_retryable_backoff_retry_after_and_max_attempts_dead_letter() -> None:
    from app.apple_outbox import deliver_outbox_items

    async def _run() -> None:
        repo = InMemoryAuthRepository()
        cipher = _cipher()
        _uid, oids = await _seed_user_with_apple(repo, cipher)

        clock = NOW

        # Attempt 1: unexpected HTTP 201 -> retryable with 30s backoff
        svc = _StubAppleAuthService(
            cipher,
            outcomes={"com.kline.app": RevokeRetryableFailure(error_code="unexpected_http_201", http_status=201)},
        )
        r1 = await deliver_outbox_items(
            repo, svc, outbox_ids=oids, enabled=True, max_attempts=3, now_fn=lambda: clock
        )
        assert r1[0].final_status == "pending_retry"
        row = (await repo.get_apple_revocation_outbox_statuses(oids))[oids[0]]
        assert row.status == "pending_retry"
        assert row.attempt_count == 1
        assert row.next_retry_at == NOW + timedelta(seconds=30)
        assert row.token_ciphertext is not None

        # Attempt 2: 429 with Retry-After > backoff (120s) -> honors 120s (capped at 3600)
        clock = NOW + timedelta(seconds=31)
        svc.outcomes["com.kline.app"] = RevokeRetryableFailure(
            error_code="rate_limited", http_status=429, retry_after_seconds=120
        )
        r2 = await deliver_outbox_items(
            repo, svc, enabled=True, max_attempts=3, now_fn=lambda: clock
        )
        assert r2[0].final_status == "pending_retry"
        row = (await repo.get_apple_revocation_outbox_statuses(oids))[oids[0]]
        assert row.attempt_count == 2
        assert row.next_retry_at == clock + timedelta(seconds=120)

        # Attempt 3 (= max_attempts): 503 -> transitions to dead_letter retaining ciphertext
        clock = clock + timedelta(seconds=121)
        svc.outcomes["com.kline.app"] = RevokeRetryableFailure(
            error_code="http_503", http_status=503
        )
        r3 = await deliver_outbox_items(
            repo, svc, enabled=True, max_attempts=3, now_fn=lambda: clock
        )
        assert r3[0].final_status == "dead_letter"
        row = (await repo.get_apple_revocation_outbox_statuses(oids))[oids[0]]
        assert row.status == "dead_letter"
        assert row.attempt_count == 3
        assert row.lease_token is None
        assert row.next_retry_at is None
        assert row.token_ciphertext is not None

    asyncio.run(_run())


def test_deliver_outbox_terminal_and_cipher_failures_go_dead_letter_immediately() -> None:
    from app.apple_outbox import deliver_outbox_items

    async def _run() -> None:
        # 1. Terminal 400 invalid_client -> immediate dead_letter
        repo1 = InMemoryAuthRepository()
        cipher = _cipher()
        _uid1, oids1 = await _seed_user_with_apple(repo1, cipher)
        svc1 = _StubAppleAuthService(
            cipher,
            outcomes={"com.kline.app": RevokeTerminalFailure(error_code="invalid_client", http_status=400)},
        )
        res1 = await deliver_outbox_items(
            repo1, svc1, outbox_ids=oids1, enabled=True, max_attempts=8, now_fn=lambda: NOW
        )
        assert res1[0].final_status == "dead_letter"
        row1 = (await repo1.get_apple_revocation_outbox_statuses(oids1))[oids1[0]]
        assert row1.status == "dead_letter"
        assert row1.attempt_count == 1
        assert row1.last_http_status == 400
        assert row1.last_error_code == "invalid_client"
        assert row1.token_ciphertext is not None

        # 2. Cipher decryption failure (wrong keyring) -> immediate dead_letter without calling Apple
        repo2 = InMemoryAuthRepository()
        _uid2, oids2 = await _seed_user_with_apple(repo2, cipher)
        wrong_cipher = AppleTokenCipher(keyring={"k2": b"\x22" * 32}, active_key_id="k2")
        svc2 = _StubAppleAuthService(wrong_cipher)
        res2 = await deliver_outbox_items(
            repo2, svc2, outbox_ids=oids2, enabled=True, max_attempts=8, now_fn=lambda: NOW
        )
        assert res2[0].final_status == "dead_letter"
        assert svc2.revoked_calls == []
        row2 = (await repo2.get_apple_revocation_outbox_statuses(oids2))[oids2[0]]
        assert row2.status == "dead_letter"
        assert row2.last_error_code == "token_decryption_failed"
        assert row2.token_ciphertext is not None

    asyncio.run(_run())


def test_worker_first_429_backoff_skips_foreground_by_id_claim() -> None:
    from app.apple_outbox import deliver_outbox_items

    async def _run() -> None:
        repo = InMemoryAuthRepository()
        cipher = _cipher()
        _uid, oids = await _seed_user_with_apple(repo, cipher)

        svc_429 = _StubAppleAuthService(
            cipher,
            outcomes={
                "com.kline.app": RevokeRetryableFailure(
                    error_code="apple_http_429",
                    http_status=429,
                    retry_after_seconds=120,
                )
            },
        )
        first = await deliver_outbox_items(
            repo, svc_429, batch_limit=4, enabled=True, max_attempts=8, now_fn=lambda: NOW
        )
        assert len(first) == 1 and first[0].final_status == "pending_retry"
        row = (await repo.get_apple_revocation_outbox_statuses(oids))[oids[0]]
        assert row.attempt_count == 1
        assert row.next_retry_at == NOW + timedelta(seconds=120)

        # Foreground by-ID claim before next_retry_at must skip this item without calling Apple
        svc_ok = _StubAppleAuthService(cipher)
        fg_early = await deliver_outbox_items(
            repo,
            svc_ok,
            outbox_ids=oids,
            enabled=True,
            max_attempts=8,
            now_fn=lambda: NOW + timedelta(seconds=10),
        )
        assert fg_early == []
        assert svc_ok.revoked_calls == []

        # Once next_retry_at is reached, claim succeeds cleanly
        fg_due = await deliver_outbox_items(
            repo,
            svc_ok,
            outbox_ids=oids,
            enabled=True,
            max_attempts=8,
            now_fn=lambda: NOW + timedelta(seconds=120),
        )
        assert len(fg_due) == 1 and fg_due[0].final_status == "succeeded"
        assert svc_ok.revoked_calls == [("com.kline.app", "rt-secret-1")]

    asyncio.run(_run())


def test_deliver_outbox_cancels_sibling_tasks_on_unexpected_error() -> None:
    from app.apple_outbox import deliver_outbox_items

    async def _run() -> None:
        repo = InMemoryAuthRepository()
        cipher = _cipher()
        _uid, oids = await _seed_user_with_apple(
            repo,
            cipher,
            client_tokens={"com.kline.app": "rt-app", "com.kline.ipad": "rt-ipad"},
        )
        sibling_started = asyncio.Event()
        sibling_cancelled = False
        sibling_finished = False

        async def _boom(_rt: str, _cid: str):
            await sibling_started.wait()
            raise RuntimeError("unexpected transport failure")

        async def _slow_sibling(_rt: str, _cid: str):
            nonlocal sibling_cancelled, sibling_finished
            sibling_started.set()
            try:
                await asyncio.Event().wait()
                sibling_finished = True
                return RevokeSucceeded(http_status=200)
            except asyncio.CancelledError:
                sibling_cancelled = True
                raise

        svc = _StubAppleAuthService(
            cipher,
            outcomes={"com.kline.app": _boom, "com.kline.ipad": _slow_sibling},
        )
        with pytest.raises(RuntimeError, match="unexpected transport failure"):
            await deliver_outbox_items(
                repo, svc, outbox_ids=oids, enabled=True, max_attempts=8, now_fn=lambda: NOW
            )
        assert sibling_started.is_set()
        assert sibling_cancelled is True
        assert sibling_finished is False

    asyncio.run(_run())


def test_deliver_outbox_fencing_blocks_stale_worker_overwrite() -> None:
    from app.apple_outbox import deliver_outbox_items

    async def _run() -> None:
        repo = InMemoryAuthRepository()
        cipher = _cipher()
        _uid, oids = await _seed_user_with_apple(repo, cipher)

        async def _slow_and_stolen(_rt: str, _cid: str):
            # Simulate worker B reclaiming after lease expiry and winning with HTTP 200
            later = NOW + timedelta(seconds=60)
            claimed_b = await repo.claim_apple_revocation_outbox_by_ids(
                oids, lease_seconds=30, max_attempts=8, now=later
            )
            assert len(claimed_b) == 1
            won = await repo.complete_apple_revocation_attempt(
                claimed_b[0].id,
                lease_token=claimed_b[0].lease_token,
                new_status="succeeded",
                http_status=200,
                error_code=None,
                next_retry_at=None,
                now=later,
            )
            assert won is True
            # Stale worker A wakes up later with a terminal/retryable error
            return RevokeRetryableFailure(error_code="upstream_timeout")

        svc = _StubAppleAuthService(cipher, outcomes={"com.kline.app": _slow_and_stolen})
        results = await deliver_outbox_items(
            repo, svc, outbox_ids=oids, enabled=True, lease_seconds=10, max_attempts=8, now_fn=lambda: NOW
        )
        assert results[0].applied is False
        row = (await repo.get_apple_revocation_outbox_statuses(oids))[oids[0]]
        assert row.status == "succeeded"
        assert row.token_ciphertext is None

    asyncio.run(_run())


def test_worker_cycle_bounds_claim_by_available_http_capacity_and_handles_disabled_pause() -> None:
    from app.apple_outbox import run_apple_outbox_cycle

    async def _run() -> None:
        repo = InMemoryAuthRepository()
        cipher = _cipher()
        await repo.create_apple_challenge(
            purpose="login",
            user_id=None,
            expires_at=NOW - timedelta(hours=2),
            now=NOW - timedelta(hours=3),
        )
        assert len(repo._challenges) == 1
        _uid, oids = await _seed_user_with_apple(
            repo,
            cipher,
            client_tokens={"aud.1": "t1", "aud.2": "t2", "aud.3": "t3"},
        )
        assert len(oids) == 3

        # 1. Disabled pause: prunes challenges, never claims/reaps outbox rows
        await run_apple_outbox_cycle(
            repo,
            None,
            enabled=False,
            lease_seconds=30,
            max_attempts=8,
            now_fn=lambda: NOW,
        )
        assert len(repo._challenges) == 0
        statuses_disabled = await repo.get_apple_revocation_outbox_statuses(oids)
        assert all(item.attempt_count == 0 and item.status == "pending_retry" for item in statuses_disabled.values())

        # 2. Saturated HTTP capacity (0 available) -> skips claiming without incrementing attempt_count
        svc_full = _StubAppleAuthService(cipher, capacity=0)
        await run_apple_outbox_cycle(
            repo,
            svc_full,
            enabled=True,
            lease_seconds=30,
            max_attempts=8,
            now_fn=lambda: NOW,
        )
        assert svc_full.revoked_calls == []
        statuses_zero = await repo.get_apple_revocation_outbox_statuses(oids)
        assert all(item.attempt_count == 0 for item in statuses_zero.values())

        # 3. Capacity=2 -> claims & completes at most 2 items, leaves 3rd pending with attempt_count=0
        svc_two = _StubAppleAuthService(cipher, capacity=2)
        await run_apple_outbox_cycle(
            repo,
            svc_two,
            enabled=True,
            lease_seconds=30,
            max_attempts=8,
            now_fn=lambda: NOW,
        )
        assert len(svc_two.revoked_calls) == 2
        statuses_two = await repo.get_apple_revocation_outbox_statuses(oids)
        succeeded_count = sum(1 for item in statuses_two.values() if item.status == "succeeded")
        untouched_count = sum(1 for item in statuses_two.values() if item.attempt_count == 0)
        assert succeeded_count == 2
        assert untouched_count == 1

        # 4. Lowered max_attempts across restart reaps previously-failed exhausted row
        last_id = next(oid for oid, item in statuses_two.items() if item.status == "pending_retry")
        svc_fail = _StubAppleAuthService(
            cipher,
            capacity=4,
            outcomes={"aud.1": RevokeRetryableFailure("http_500", 500), "aud.2": RevokeRetryableFailure("http_500", 500), "aud.3": RevokeRetryableFailure("http_500", 500)},
        )
        await run_apple_outbox_cycle(
            repo,
            svc_fail,
            enabled=True,
            lease_seconds=30,
            max_attempts=5,
            now_fn=lambda: NOW,
        )
        # Advance clock to abandoned lease after lowering max_attempts=1
        await run_apple_outbox_cycle(
            repo,
            _StubAppleAuthService(cipher, capacity=4),
            enabled=True,
            lease_seconds=30,
            max_attempts=1,
            now_fn=lambda: NOW + timedelta(minutes=10),
        )
        final_row = (await repo.get_apple_revocation_outbox_statuses([last_id]))[last_id]
        assert final_row.status == "dead_letter"

    asyncio.run(_run())
