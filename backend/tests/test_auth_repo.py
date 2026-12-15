"""Unit & SQL contract tests for backend.app.auth_repo."""

from __future__ import annotations

import asyncio
from datetime import datetime, timedelta, timezone
from uuid import uuid4

import pytest

from app.auth_repo import (
    AppleIdentityConflictError,
    AppleOutboxHandoffCommittedError,
    AsyncpgAuthRepository,
    EmailAlreadyExistsError,
    InMemoryAuthRepository,
    InvalidRefreshTokenError,
    UserNotFoundError,
    hash_apple_nonce,
    hash_refresh_token,
    normalize_email,
)
from app.lease_repo import InMemoryLeaseRepository, MetaRow

NOW = datetime(2026, 12, 14, 12, 0, 0, tzinfo=timezone.utc)


def test_email_normalization_and_unique_case_insensitive_in_memory() -> None:
    assert normalize_email("  Alice.Example+1@Foo.COM ") == "alice.example+1@foo.com"

    async def scenario() -> None:
        repo = InMemoryAuthRepository()
        u1, tok1, fam1, exp1 = await repo.create_user_with_refresh_session(
            email="  Alice@Example.com ",
            password_hash="scrypt$n=16384$r=8$p=1$aa$bb",
            display_name="Alice",
            now=NOW,
            refresh_ttl_seconds=3600,
        )
        assert u1.email == "alice@example.com"
        assert u1.user_id.startswith("usr_") and len(u1.user_id) == 36
        assert exp1 == NOW + timedelta(seconds=3600)
        assert fam1 is not None and tok1

        with pytest.raises(EmailAlreadyExistsError):
            await repo.create_user_with_refresh_session(
                email="ALICE@example.com",
                password_hash="scrypt$n=16384$r=8$p=1$cc$dd",
                display_name=None,
                now=NOW,
                refresh_ttl_seconds=3600,
            )

    asyncio.run(scenario())


def test_refresh_rotation_fixed_expiry_and_reuse_commits_family_revocation() -> None:
    async def scenario() -> None:
        repo = InMemoryAuthRepository()
        user, tok1, fam1, exp1 = await repo.create_user_with_refresh_session(
            email="rot@example.com",
            password_hash="scrypt$n=16384$r=8$p=1$aa$bb",
            display_name=None,
            now=NOW,
            refresh_ttl_seconds=3600,
        )

        # Rotate after 10 minutes: auth_time & expires_at stay anchored to original session!
        t_plus_10 = NOW + timedelta(minutes=10)
        res2 = await repo.rotate_refresh_token(tok1, now=t_plus_10)
        assert res2.user.user_id == user.user_id
        assert res2.family_id == fam1
        assert res2.auth_time == NOW
        assert res2.refresh_expires_at == exp1
        assert res2.new_refresh_token != tok1

        # Replaying tok1 revokes the ENTIRE family (including res2.new_refresh_token)
        with pytest.raises(InvalidRefreshTokenError):
            await repo.rotate_refresh_token(tok1, now=NOW + timedelta(minutes=11))

        with pytest.raises(InvalidRefreshTokenError):
            await repo.rotate_refresh_token(
                res2.new_refresh_token,
                now=NOW + timedelta(minutes=12),
            )

    asyncio.run(scenario())


def test_reuse_checked_before_expiry_on_expired_reused_token() -> None:
    async def scenario() -> None:
        repo = InMemoryAuthRepository()
        _u, tok1, _fam, exp1 = await repo.create_user_with_refresh_session(
            email="exp@example.com",
            password_hash="scrypt$n=16384$r=8$p=1$aa$bb",
            display_name=None,
            now=NOW,
            refresh_ttl_seconds=600,
        )
        res2 = await repo.rotate_refresh_token(tok1, now=NOW + timedelta(seconds=60))

        # Even past expiry AND when disabled, replaying tok1 must trigger reuse revocation on the family
        repo._users[res2.user.user_id].status = "disabled"
        past_exp = exp1 + timedelta(seconds=1)
        with pytest.raises(InvalidRefreshTokenError):
            await repo.rotate_refresh_token(tok1, now=past_exp)

        row2 = repo._tokens[hash_refresh_token(res2.new_refresh_token)]
        assert row2.revoked_at is not None

    asyncio.run(scenario())


def test_delete_account_atomic_isolates_other_tenants_and_catalog() -> None:
    async def scenario() -> None:
        leases = InMemoryLeaseRepository(
            [
                MetaRow(
                    id=1,
                    stock_code="600519",
                    stock_name="贵州茅台",
                    filename="600519_1.zip",
                    schema_version=3,
                    content_hash="00000001",
                )
            ]
        )
        repo = InMemoryAuthRepository(lease_repo=leases)
        leases.set_auth_repo(repo)

        ua, tok_a, _fa, _ea = await repo.create_user_with_refresh_session(
            email="a@example.com",
            password_hash="scrypt$n=16384$r=8$p=1$aa$bb",
            display_name=None,
            now=NOW,
            refresh_ttl_seconds=600,
        )
        ub, tok_b, _fb, _eb = await repo.create_user_with_refresh_session(
            email="b@example.com",
            password_hash="scrypt$n=16384$r=8$p=1$cc$dd",
            display_name=None,
            now=NOW,
            refresh_ttl_seconds=600,
        )

        await leases.reserve_meta(1, uuid4(), NOW + timedelta(minutes=5), NOW, user_id=ua.user_id)
        await leases.reserve_meta(1, uuid4(), NOW + timedelta(minutes=5), NOW, user_id=ub.user_id)

        await repo.delete_account_atomic(ua.user_id)

        assert await repo.get_user_by_id(ua.user_id) is None
        assert (ua.user_id, 1) not in leases._leases
        with pytest.raises(InvalidRefreshTokenError):
            await repo.rotate_refresh_token(tok_a, now=NOW + timedelta(seconds=10))

        # User B and public catalog remain untouched
        assert await repo.get_user_by_id(ub.user_id) is not None
        assert (ub.user_id, 1) in leases._leases
        assert len(leases._rows) == 1
        rot_b = await repo.rotate_refresh_token(tok_b, now=NOW + timedelta(seconds=10))
        assert rot_b.user.user_id == ub.user_id

        with pytest.raises(UserNotFoundError):
            await repo.delete_account_atomic(ua.user_id)

    asyncio.run(scenario())


def test_asyncpg_auth_repo_lock_order_and_reuse_commit_contracts() -> None:
    uid = "usr_" + "a" * 32
    fam = uuid4()
    tx_events: list[str] = []
    sql_log: list[tuple[str, str, tuple]] = []

    class _FakeTx:
        async def __aenter__(self):
            tx_events.append("begin")
            return self

        async def __aexit__(self, exc_type, exc, tb):
            tx_events.append("rollback" if exc_type is not None else "commit")
            return False

    lock_state = {"target_locked": False}

    class _FakeConn:
        def __init__(self, mode: str) -> None:
            self._mode = mode

        def transaction(self):
            return _FakeTx()

        async def execute(self, sql, *args):
            sql_log.append(("execute", sql, args))
            return "OK"

        async def fetch(self, sql, *args):
            sql_log.append(("fetch", sql, args))
            return []

        async def fetchrow(self, sql, *args):
            sql_log.append(("fetchrow", sql, args))
            if "FROM public.refresh_tokens" in sql and "FOR UPDATE" in sql:
                lock_state["target_locked"] = True
                if self._mode == "reuse":
                    return {
                        "token_hash": hash_refresh_token("reused-tok"),
                        "user_id": uid,
                        "family_id": fam,
                        "device_info": None,
                        "auth_time": NOW,
                        "expires_at": NOW + timedelta(minutes=30),
                        "revoked_at": NOW + timedelta(minutes=1),
                        "replaced_by_hash": "1" * 64,
                        "created_at": NOW,
                    }
                return {
                    "token_hash": hash_refresh_token("active-tok"),
                    "user_id": uid,
                    "family_id": fam,
                    "device_info": None,
                    "auth_time": NOW,
                    "expires_at": NOW + timedelta(minutes=30),
                    "revoked_at": None,
                    "replaced_by_hash": None,
                    "created_at": NOW,
                }
            if "FROM public.refresh_tokens" in sql and "FOR UPDATE" not in sql:
                return {"user_id": uid, "family_id": fam}
            if "FROM public.users" in sql and "FOR KEY SHARE" in sql:
                return {
                    "user_id": uid,
                    "email": "u@example.com",
                    "password_hash": "hash",
                    "display_name": None,
                    "status": "disabled" if self._mode in ("reuse", "reenabled_after_lock") else "active",
                    "created_at": NOW,
                    "updated_at": NOW,
                }
            if "FROM public.users" in sql and "FOR KEY SHARE" not in sql and "FOR UPDATE" not in sql:
                return {
                    "user_id": uid,
                    "email": "u@example.com",
                    "password_hash": "hash",
                    "display_name": None,
                    "status": "disabled" if self._mode in ("reuse", "disabled_after_lock") else "active",
                    "created_at": NOW,
                    "updated_at": NOW,
                }
            if "SELECT status FROM public.users WHERE user_id = $1 FOR UPDATE" in sql:
                return {"status": "active"}
            return None

        async def fetchval(self, sql, *args):
            sql_log.append(("fetchval", sql, args))
            if "DELETE FROM public.users" in sql:
                return uid
            if "SELECT status FROM public.users" in sql:
                return "disabled" if self._mode in ("reuse", "disabled_after_lock") else "active"
            return None

    class _FakeAcq:
        def __init__(self, mode: str) -> None:
            self._mode = mode

        async def __aenter__(self):
            return _FakeConn(self._mode)

        async def __aexit__(self, *a):
            return False

    class _FakePool:
        def __init__(self, mode: str) -> None:
            self._mode = mode

        def acquire(self):
            return _FakeAcq(self._mode)

    # 1. Reuse must lock users FOR KEY SHARE -> rtfam advisory -> refresh_tokens FOR UPDATE -> UPDATE revoked_at -> COMMIT -> raise
    reuse_repo = AsyncpgAuthRepository(_FakePool("reuse"))
    with pytest.raises(InvalidRefreshTokenError):
        asyncio.run(reuse_repo.rotate_refresh_token("reused-tok", now=NOW + timedelta(minutes=5)))

    assert tx_events == ["begin", "commit"]
    op_sqls = [sql for _op, sql, _args in sql_log]
    idx_pre_tx = next(i for i, s in enumerate(op_sqls) if "FROM public.refresh_tokens" in s and "FOR UPDATE" not in s)
    idx_users_lock = next(i for i, s in enumerate(op_sqls) if "FROM public.users" in s and "FOR KEY SHARE" in s)
    idx_rtfam = next(i for i, s in enumerate(op_sqls) if "pg_advisory_xact_lock(hashtextextended('rtfam:' || $1::text, 0))" in s)
    idx_rt_lock = next(
        i
        for i, s in enumerate(op_sqls)
        if "FROM public.refresh_tokens" in s and "WHERE token_hash = $1" in s and "FOR UPDATE" in s
    )
    assert not any("WHERE family_id = $1" in s and "FOR UPDATE" in s for s in op_sqls)
    idx_revoke = next(i for i, s in enumerate(op_sqls) if "UPDATE public.refresh_tokens" in s and "family_id = $1" in s)
    assert idx_pre_tx < idx_users_lock < idx_rtfam < idx_rt_lock < idx_revoke

    # 1a. Post-lock expiry & status checks:
    # now_fn only crosses expires_at AFTER WHERE token_hash = $1 FOR UPDATE runs
    sql_log.clear()
    lock_state["target_locked"] = False
    expiring_repo = AsyncpgAuthRepository(_FakePool("active"))
    with pytest.raises(InvalidRefreshTokenError, match="expired"):
        asyncio.run(
            expiring_repo.rotate_refresh_token(
                "active-tok",
                now_fn=lambda: NOW + timedelta(minutes=31 if lock_state["target_locked"] else 5),
            )
        )

    # Intervening status='disabled' read post-wait rejects rotation and commits cleanly without minting
    sql_log.clear()
    tx_events.clear()
    disabled_repo = AsyncpgAuthRepository(_FakePool("disabled_after_lock"))
    with pytest.raises(InvalidRefreshTokenError, match="inactive"):
        asyncio.run(disabled_repo.rotate_refresh_token("active-tok", now=NOW + timedelta(minutes=5)))
    assert tx_events == ["begin", "commit"]
    assert not any("INSERT INTO public.refresh_tokens" in s for _op, s, _args in sql_log)

    # Intervening re-enable read post-wait serializes active profile from live_user_row (not stale pre-wait row)
    sql_log.clear()
    tx_events.clear()
    reenabled_repo = AsyncpgAuthRepository(_FakePool("reenabled_after_lock"))
    rot_reenabled = asyncio.run(
        reenabled_repo.rotate_refresh_token("active-tok", now=NOW + timedelta(minutes=5))
    )
    assert tx_events == ["begin", "commit"]
    assert rot_reenabled.user.status == "active"

    # 1b. get_user_by_email uses lower(email) = $1
    sql_log.clear()
    asyncio.run(reuse_repo.get_user_by_email("  U@Example.com "))
    assert any("WHERE lower(email) = $1" in s and args == ("u@example.com",) for _op, s, args in sql_log)

    # 1c. revoke_refresh_token locks users FOR KEY SHARE -> rtfam advisory -> refresh_tokens FOR UPDATE -> UPDATE
    sql_log.clear()
    # Patch _FakeConn.fetchrow briefly by checking revoke_refresh_token sequence via dedicated fake
    class _RevokeConn(_FakeConn):
        async def fetchrow(self, sql, *args):
            sql_log.append(("fetchrow", sql, args))
            if "FROM public.refresh_tokens" in sql:
                return {"user_id": uid, "family_id": fam}
            if "FROM public.users" in sql and "FOR KEY SHARE" in sql:
                return {"status": "active"}
            return None

    class _RevokePool(_FakePool):
        def acquire(self):
            class _A:
                async def __aenter__(self_inner):
                    return _RevokeConn("revoke")
                async def __aexit__(self_inner, *a):
                    return False
            return _A()

    rev_repo = AsyncpgAuthRepository(_RevokePool("revoke"))
    assert asyncio.run(rev_repo.revoke_refresh_token("reused-tok", now=NOW)) is True
    rev_sqls = [sql for _op, sql, _args in sql_log]
    r_pre = next(i for i, s in enumerate(rev_sqls) if "FROM public.refresh_tokens" in s and "FOR UPDATE" not in s)
    r_u = next(i for i, s in enumerate(rev_sqls) if "FROM public.users" in s and "FOR KEY SHARE" in s)
    r_fam = next(i for i, s in enumerate(rev_sqls) if "pg_advisory_xact_lock(hashtextextended('rtfam:' || $1::text, 0))" in s)
    r_rt = next(i for i, s in enumerate(rev_sqls) if "FROM public.refresh_tokens" in s and "FOR UPDATE" in s)
    assert r_pre < r_u < r_fam < r_rt

    # 2. Delete must lock public.users FOR UPDATE BEFORE pg_advisory_xact_lock('uts:') -> DELETE uts -> DELETE users
    tx_events.clear()
    sql_log.clear()
    del_repo = AsyncpgAuthRepository(_FakePool("delete"))
    asyncio.run(del_repo.delete_account_atomic(uid))
    assert tx_events == ["begin", "commit"]
    del_sqls = [sql for _op, sql, _args in sql_log]
    i_u_lock = next(i for i, s in enumerate(del_sqls) if "SELECT status FROM public.users WHERE user_id = $1 FOR UPDATE" in s)
    i_adv = next(i for i, s in enumerate(del_sqls) if "pg_advisory_xact_lock(hashtextextended('uts:' || $1::text, 0))" in s)
    i_del_uts = next(i for i, s in enumerate(del_sqls) if "DELETE FROM public.user_training_sets WHERE user_id = $1" in s)
    i_del_u = next(i for i, s in enumerate(del_sqls) if "DELETE FROM public.users WHERE user_id = $1 RETURNING user_id" in s)
    assert i_u_lock < i_adv < i_del_uts < i_del_u


# ── WP-B2 Apple auth, challenges, identities, and outbox repo tests ───────────


def test_apple_challenges_single_use_purpose_and_prune_in_memory() -> None:
    async def scenario() -> None:
        repo = InMemoryAuthRepository()
        raw_login = await repo.create_apple_challenge(
            purpose="login",
            user_id=None,
            expires_at=NOW + timedelta(seconds=300),
            now=NOW,
        )
        assert hash_apple_nonce(raw_login) != raw_login
        # Link consume rejects login nonce
        assert (
            await repo.consume_apple_challenge(
                raw_login,
                purpose="link",
                user_id="usr_" + "a" * 32,
                now=NOW + timedelta(seconds=10),
            )
            is False
        )
        # First login consume succeeds; replay fails
        assert (
            await repo.consume_apple_challenge(
                raw_login,
                purpose="login",
                user_id=None,
                now=NOW + timedelta(seconds=10),
            )
            is True
        )
        assert (
            await repo.consume_apple_challenge(
                raw_login,
                purpose="login",
                user_id=None,
                now=NOW + timedelta(seconds=11),
            )
            is False
        )

        uid_a = "usr_" + "1" * 32
        uid_b = "usr_" + "2" * 32
        raw_link = await repo.create_apple_challenge(
            purpose="link",
            user_id=uid_a,
            expires_at=NOW + timedelta(seconds=300),
            now=NOW,
        )
        # Wrong user or login purpose rejected
        assert await repo.consume_apple_challenge(raw_link, purpose="login", user_id=None, now=NOW) is False
        assert await repo.consume_apple_challenge(raw_link, purpose="link", user_id=uid_b, now=NOW) is False
        # Expired challenge rejected
        assert (
            await repo.consume_apple_challenge(
                raw_link,
                purpose="link",
                user_id=uid_a,
                now=NOW + timedelta(seconds=301),
            )
            is False
        )
        pruned = await repo.prune_expired_apple_challenges(
            now=NOW + timedelta(seconds=5000),
            older_than_seconds=3600,
        )
        assert pruned == 2

    asyncio.run(scenario())


def test_apple_empty_refresh_token_rejected_and_returning_user_allowed() -> None:
    async def scenario() -> None:
        repo = InMemoryAuthRepository(lease_repo=InMemoryLeaseRepository())

        for bad_tok in (None, "", "   "):
            with pytest.raises(ValueError, match="encrypted_refresh_token"):
                await repo.authenticate_or_create_apple_user(
                    provider_subject="apple.sub.empty",
                    apple_client_id="com.kline.ios",
                    email=None,
                    display_name=None,
                    known_user_id=None,
                    candidate_new_user_id="usr_" + "e" * 32,
                    encrypted_refresh_token=bad_tok,
                    now=NOW,
                    refresh_ttl_seconds=3600,
                )
        assert await repo.get_user_by_apple_subject("apple.sub.empty") is None

        created = await repo.authenticate_or_create_apple_user(
            provider_subject="apple.sub.empty",
            apple_client_id="com.kline.ios",
            email=None,
            display_name="AppleOnly",
            known_user_id=None,
            candidate_new_user_id="usr_" + "e" * 32,
            encrypted_refresh_token="v1:k1:AAAAAAAAAAAAAAAA:ct_ok",
            now=NOW,
            refresh_ttl_seconds=3600,
        )
        assert created.created_new_user is True

        # Returning Apple user without a new authorization_code/token is allowed
        returning = await repo.authenticate_or_create_apple_user(
            provider_subject="apple.sub.empty",
            apple_client_id="com.kline.ios",
            email=None,
            display_name=None,
            known_user_id=None,
            candidate_new_user_id=None,
            encrypted_refresh_token=None,
            now=NOW + timedelta(minutes=1),
            refresh_ttl_seconds=3600,
        )
        assert returning.created_new_user is False
        assert returning.user.user_id == created.user.user_id

        # Blank supplied ciphertext is rejected on both known returning login and signup-race merge
        for bad_sup in ("", "   "):
            with pytest.raises(ValueError, match="encrypted_refresh_token"):
                await repo.authenticate_or_create_apple_user(
                    provider_subject="apple.sub.empty",
                    apple_client_id="com.kline.ios",
                    email=None,
                    display_name=None,
                    known_user_id=created.user.user_id,
                    candidate_new_user_id=None,
                    encrypted_refresh_token=bad_sup,
                    now=NOW + timedelta(minutes=2),
                    refresh_ttl_seconds=3600,
                )
        with pytest.raises(ValueError, match="encrypted_refresh_token"):
            await repo.authenticate_or_create_apple_user(
                provider_subject="apple.sub.empty",
                apple_client_id="com.kline.ios",
                email=None,
                display_name=None,
                known_user_id=None,
                candidate_new_user_id=None,
                encrypted_refresh_token="v1:k1:AAAAAAAAAAAAAAAA:ct_pre",
                now=NOW + timedelta(minutes=3),
                refresh_ttl_seconds=3600,
                reencrypt_for_user=lambda _uid: "   ",
            )
        assert (
            repo._identities_by_user[created.user.user_id].revocation_credentials["com.kline.ios"]
            == "v1:k1:AAAAAAAAAAAAAAAA:ct_ok"
        )

        email_user, _t, _f, _e = await repo.create_user_with_refresh_session(
            email="linkempty@example.com",
            password_hash="scrypt$n=16384$r=8$p=1$aa$bb",
            display_name="Owner",
            now=NOW,
            refresh_ttl_seconds=3600,
        )
        for bad_link_tok in ("", "   "):
            with pytest.raises(ValueError, match="encrypted_refresh_token"):
                await repo.link_apple_identity(
                    user_id=email_user.user_id,
                    provider_subject="apple.link.empty",
                    apple_client_id="com.kline.ios",
                    email=None,
                    encrypted_refresh_token=bad_link_tok,
                    now=NOW,
                )
        fetched = await repo.get_user_by_id(email_user.user_id)
        assert fetched is not None and fetched.linked_providers == ()

    asyncio.run(scenario())


def test_apple_signup_login_multi_aud_merge_link_and_deletion_outbox_in_memory() -> None:
    async def scenario() -> None:
        lease_repo = InMemoryLeaseRepository()
        repo = InMemoryAuthRepository(lease_repo=lease_repo)

        # Passwordless Apple signup
        res1 = await repo.authenticate_or_create_apple_user(
            provider_subject="apple.sub.1",
            apple_client_id="com.kline.ios",
            email="relay@privaterelay.appleid.com",
            display_name="AppleUser",
            known_user_id=None,
            candidate_new_user_id="usr_" + "a" * 32,
            encrypted_refresh_token="v1:k1:AAAAAAAAAAAAAAAA:ct_ios",
            now=NOW,
            refresh_ttl_seconds=3600,
            device_info="iPhone",
        )
        assert res1.created_new_user is True
        assert res1.user.email == "relay@privaterelay.appleid.com"
        assert res1.user.password_hash is None
        assert res1.user.linked_providers == ("apple",)

        # Passwordless user lookup preserves linked_providers
        fetched = await repo.get_user_by_apple_subject("apple.sub.1")
        assert fetched is not None
        assert fetched.user_id == res1.user.user_id
        assert fetched.linked_providers == ("apple",)

        # Multi-audience login merges new aud key without wiping com.kline.ios
        res2 = await repo.authenticate_or_create_apple_user(
            provider_subject="apple.sub.1",
            apple_client_id="com.kline.web",
            email=None,
            display_name=None,
            known_user_id=res1.user.user_id,
            candidate_new_user_id=None,
            encrypted_refresh_token="v1:k1:AAAAAAAAAAAAAAAA:ct_web",
            now=NOW + timedelta(minutes=1),
            refresh_ttl_seconds=3600,
        )
        assert res2.created_new_user is False
        assert res2.user.user_id == res1.user.user_id

        # Delete account enqueues 2 outbox items (one per client_id)
        outbox_ids = await repo.delete_user_account_and_enqueue_apple_revocations(
            res1.user.user_id, now=NOW + timedelta(minutes=2)
        )
        assert len(outbox_ids) == 2
        statuses = await repo.get_apple_revocation_outbox_statuses(outbox_ids)
        assert all(row.status == "pending_retry" for row in statuses.values())

        # Claim by IDs + fencing
        claimed = await repo.claim_apple_revocation_outbox_by_ids(
            outbox_ids,
            lease_seconds=60,
            max_attempts=8,
            now=NOW + timedelta(minutes=2),
        )
        assert len(claimed) == 2
        assert all(item.attempt_count == 1 and item.lease_token is not None for item in claimed)

        # Stale lease token rejected cleanly
        assert (
            await repo.complete_apple_revocation_attempt(
                claimed[0].id,
                lease_token=uuid4(),
                new_status="succeeded",
                http_status=200,
                error_code=None,
                next_retry_at=None,
                now=NOW + timedelta(minutes=3),
            )
            is False
        )
        # Valid lease token marks succeeded and scrubs token_ciphertext
        assert (
            await repo.complete_apple_revocation_attempt(
                claimed[0].id,
                lease_token=claimed[0].lease_token,
                new_status="succeeded",
                http_status=204,
                error_code=None,
                next_retry_at=None,
                now=NOW + timedelta(minutes=3),
            )
            is True
        )
        after_first = await repo.get_apple_revocation_outbox_statuses([claimed[0].id])
        assert after_first[claimed[0].id].status == "succeeded"
        assert after_first[claimed[0].id].token_ciphertext is None

        # Existing email user linking + same-sub merge + different-sub conflict + cross-user conflict
        email_user, _t, _f, _e = await repo.create_user_with_refresh_session(
            email="owner@example.com",
            password_hash="scrypt$n=16384$r=8$p=1$aa$bb",
            display_name="Owner",
            now=NOW,
            refresh_ttl_seconds=3600,
        )
        assert email_user.linked_providers == ()
        linked = await repo.link_apple_identity(
            user_id=email_user.user_id,
            provider_subject="apple.linked.sub",
            apple_client_id="com.kline.ios",
            email=None,
            encrypted_refresh_token="v1:k1:AAAAAAAAAAAAAAAA:ct_link_1",
            now=NOW,
        )
        assert linked.linked_providers == ("apple",)
        relinked = await repo.link_apple_identity(
            user_id=email_user.user_id,
            provider_subject="apple.linked.sub",
            apple_client_id="com.kline.web",
            email="other@privaterelay.appleid.com",
            encrypted_refresh_token="v1:k1:AAAAAAAAAAAAAAAA:ct_link_2",
            now=NOW,
        )
        assert relinked.linked_providers == ("apple",)

        with pytest.raises(AppleIdentityConflictError):
            await repo.link_apple_identity(
                user_id=email_user.user_id,
                provider_subject="apple.different.sub",
                apple_client_id="com.kline.ios",
                email=None,
                encrypted_refresh_token="v1:k1:AAAAAAAAAAAAAAAA:ct_bad",
                now=NOW,
            )

        other_user, _t2, _f2, _e2 = await repo.create_user_with_refresh_session(
            email="other@example.com",
            password_hash="scrypt$n=16384$r=8$p=1$aa$bb",
            display_name="Other",
            now=NOW,
            refresh_ttl_seconds=3600,
        )
        with pytest.raises(AppleIdentityConflictError):
            await repo.link_apple_identity(
                user_id=other_user.user_id,
                provider_subject="apple.linked.sub",
                apple_client_id="com.kline.ios",
                email=None,
                encrypted_refresh_token="v1:k1:AAAAAAAAAAAAAAAA:ct_cross",
                now=NOW,
            )

        # Deleted user after exchange commits outbox handoff before raising
        with pytest.raises(AppleOutboxHandoffCommittedError) as exc_info:
            await repo.link_apple_identity(
                user_id="usr_" + "f" * 32,
                provider_subject="apple.gone.sub",
                apple_client_id="com.kline.ios",
                email=None,
                encrypted_refresh_token="v1:k1:AAAAAAAAAAAAAAAA:ct_handoff",
                now=NOW,
            )
        assert await repo.count_unresolved_apple_revocation_outbox() >= 2
        handoff_row = await repo.get_apple_revocation_outbox_statuses([exc_info.value.outbox_id])
        assert handoff_row[exc_info.value.outbox_id].status == "pending_retry"

        # Exhausted reap transitions pending_retry with attempt_count >= max_attempts to dead_letter
        assert (
            await repo.complete_apple_revocation_attempt(
                claimed[1].id,
                lease_token=claimed[1].lease_token,
                new_status="pending_retry",
                http_status=503,
                error_code="upstream_503",
                next_retry_at=NOW + timedelta(seconds=1),
                now=NOW + timedelta(seconds=1),
            )
            is True
        )
        reaped = await repo.reap_abandoned_and_exhausted_apple_outbox(
            now=NOW + timedelta(minutes=10),
            max_attempts=1,
        )
        assert reaped == 1
        reaped_row = await repo.get_apple_revocation_outbox_statuses([claimed[1].id])
        assert reaped_row[claimed[1].id].status == "dead_letter"

    asyncio.run(scenario())

