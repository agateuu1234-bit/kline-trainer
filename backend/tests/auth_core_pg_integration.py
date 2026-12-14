"""Live PostgreSQL 15.12 concurrency & durability integration suite for WP-B1 auth core.

Intentionally named without `test_*.py` prefix so unit CI without live PG does not
collect it; executed explicitly in isolated PostgreSQL 15.12 verification.
"""

from __future__ import annotations

import asyncio
from datetime import datetime, timedelta, timezone
import os
import re
import threading
import time
from urllib.parse import urlparse
from uuid import uuid4

import asyncpg
import httpx
import pytest

from app import routes
from app.auth import mint_access_token
from app.auth_repo import AsyncpgAuthRepository, hash_refresh_token
from app.config import load_settings_from_env
from app.lease_repo import AsyncpgLeaseRepository
from app.main import app
from app.rate_limit import BoundedSlidingWindowRateLimiter
from app.scrypt_pool import BoundedScryptPool, hash_password_sync


_SAFE_TEST_DB_RE = re.compile(r"\A(?:kt_auth_int(?:_[a-z0-9_]+)?|test_wp_b1_[a-z0-9_]+)\Z")


def _db_url() -> str:
    url = os.environ.get("AUTH_TEST_DATABASE_URL", "").strip()
    if not url:
        raise RuntimeError(
            "AUTH_TEST_DATABASE_URL must be explicitly set to a dedicated disposable test database "
            "(DATABASE_URL fallback is prohibited)."
        )
    db_name = urlparse(url).path.lstrip("/")
    if not _SAFE_TEST_DB_RE.fullmatch(db_name):
        raise RuntimeError(
            f"Refusing to run destructive auth integration suite against non-test database {db_name!r}"
        )
    return url


async def _reset_all(pool: asyncpg.Pool) -> None:
    async with pool.acquire() as conn:
        info = await conn.fetchrow(
            "SELECT current_database() AS db_name, to_regclass('public.pilot_meta') AS pilot_meta"
        )
        db_name = info["db_name"] if info is not None else ""
        if not _SAFE_TEST_DB_RE.fullmatch(db_name) or (info is not None and info["pilot_meta"] is not None):
            raise RuntimeError(
                f"Refusing TRUNCATE CASCADE on unsafe/non-disposable database db={db_name!r}"
            )
        await conn.execute(
            "TRUNCATE public.refresh_tokens, public.user_training_sets, public.users, public.training_sets RESTART IDENTITY CASCADE"
        )
        for i in range(1, 5):
            await conn.execute(
                """
                INSERT INTO public.training_sets (
                    stock_code, stock_name, start_datetime, end_datetime,
                    schema_version, file_path, content_hash
                )
                VALUES ($1, $2, $3, $4, 3, $5, $6)
                """,
                f"60051{i}",
                f"Stock{i}",
                1700000000000 + i * 1000,
                1700000000500 + i * 1000,
                f"60051{i}.zip",
                f"0000000{i}",
            )


def _wire_pg_app(pool: asyncpg.Pool, *, max_workers: int = 2, max_inflight: int = 8):
    settings = load_settings_from_env(
        {
            "AUTH_MODE": "strict",
            "AUTH_JWT_SECRET": "x" * 64,
            "DEFAULT_TENANT_ID": "default",
            "DATABASE_URL": _db_url(),
            "TRAINING_SETS_DIR": "/tmp",
            "AUTH_SCRYPT_MAX_WORKERS": str(max_workers),
            "AUTH_SCRYPT_MAX_INFLIGHT": str(max_inflight),
        }
    )
    auth_repo = AsyncpgAuthRepository(pool)
    lease_repo = AsyncpgLeaseRepository(pool)
    scrypt_pool = BoundedScryptPool(max_workers=max_workers, max_inflight=max_inflight)
    limiter = BoundedSlidingWindowRateLimiter(
        window_seconds=60,
        ip_max_requests=500,
        user_max_requests=500,
        auth_ip_max_requests=500,
        auth_email_max_requests=500,
        max_buckets=1000,
    )

    import app.auth_routes as auth_routes

    app.dependency_overrides[routes.get_settings] = lambda: settings
    app.dependency_overrides[routes.get_repository] = lambda: lease_repo
    app.dependency_overrides[routes.get_rate_limiter] = lambda: limiter
    app.dependency_overrides[auth_routes.get_auth_repository] = lambda: auth_repo
    app.dependency_overrides[auth_routes.get_scrypt_pool] = lambda: scrypt_pool
    return auth_repo, lease_repo, scrypt_pool, settings


def test_pg_register_login_reserve_confirm_and_concurrent_refresh_reuse() -> None:
    async def scenario() -> None:
        pool = await asyncpg.create_pool(_db_url())
        scrypt_pool: BoundedScryptPool | None = None
        try:
            await _reset_all(pool)
            _ar, _lr, scrypt_pool, _settings = _wire_pg_app(pool)

            transport = httpx.ASGITransport(app=app)
            async with httpx.AsyncClient(transport=transport, base_url="http://pg-test") as ac:
                r_reg = await ac.post(
                    "/auth/register",
                    json={"email": "pguser@example.com", "password": "StrongPassword123!"},
                )
                assert r_reg.status_code == 201
                tokens1 = r_reg.json()["tokens"]

                r_login = await ac.post(
                    "/auth/login",
                    json={"email": "PGUSER@example.com", "password": "StrongPassword123!"},
                )
                assert r_login.status_code == 200
                tokens2 = r_login.json()["tokens"]

                # Reserve + confirm using Bearer JWT
                r_meta = await ac.post(
                    "/training-sets/meta",
                    params={"count": 1},
                    headers={"Authorization": f"Bearer {tokens2['access_token']}"},
                )
                assert r_meta.status_code == 200
                lease_id = r_meta.json()["lease_id"]
                item_id = r_meta.json()["sets"][0]["id"]

                r_conf = await ac.post(
                    f"/training-set/{item_id}/confirm",
                    params={"lease_id": lease_id},
                    headers={"Authorization": f"Bearer {tokens2['access_token']}"},
                )
                assert r_conf.status_code == 200

                # Concurrent refresh race on same token: exactly 1 succeeds (200), others 401 + family revoked!
                resps = await asyncio.gather(
                    *[
                        ac.post("/auth/refresh", json={"refresh_token": tokens2["refresh_token"]})
                        for _ in range(4)
                    ]
                )
                statuses = sorted(r.status_code for r in resps)
                assert statuses == [200, 401, 401, 401]
                winner = next(r for r in resps if r.status_code == 200)
                child_tok = winner.json()["tokens"]["refresh_token"]

                # Child token is also revoked after concurrent replay hit 401!
                r_child = await ac.post("/auth/refresh", json={"refresh_token": child_tok})
                assert r_child.status_code == 401

                # Logout revokes tokens1 family cleanly
                r_out = await ac.post("/auth/logout", json={"refresh_token": tokens1["refresh_token"]})
                assert r_out.status_code == 204
                assert (
                    await ac.post("/auth/refresh", json={"refresh_token": tokens1["refresh_token"]})
                ).status_code == 401
        finally:
            app.dependency_overrides.clear()
            if scrypt_pool is not None:
                scrypt_pool.shutdown(wait=True)
            await pool.close()

    asyncio.run(scenario())


def test_pg_scrypt_saturation_503_and_queued_cancel_recovery(
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    from app import scrypt_pool as sp_mod

    entered = threading.Event()
    release = threading.Event()
    real_scrypt = sp_mod.hashlib.scrypt

    def slow_scrypt(password: bytes, *, salt: bytes, n: int, r: int, p: int, maxmem: int = 0, dklen: int = 64) -> bytes:
        entered.set()
        if not release.is_set():
            release.wait(timeout=5.0)
        return real_scrypt(password, salt=salt, n=n, r=r, p=p, maxmem=maxmem, dklen=dklen)

    async def scenario() -> None:
        pool = await asyncpg.create_pool(_db_url())
        scrypt_pool: BoundedScryptPool | None = None
        try:
            await _reset_all(pool)
            _ar, _lr, scrypt_pool, _settings = _wire_pg_app(pool, max_workers=1, max_inflight=2)
            transport = httpx.ASGITransport(app=app)
            async with httpx.AsyncClient(transport=transport, base_url="http://pg-test") as ac:
                with monkeypatch.context() as mp:
                    mp.setattr(sp_mod.hashlib, "scrypt", slow_scrypt)
                    t1 = asyncio.create_task(
                        ac.post(
                            "/auth/register",
                            json={"email": "q1@example.com", "password": "StrongPassword123!"},
                        )
                    )
                    await asyncio.to_thread(entered.wait, 5.0)
                    t2 = asyncio.create_task(
                        ac.post(
                            "/auth/register",
                            json={"email": "q2@example.com", "password": "StrongPassword123!"},
                        )
                    )
                    await asyncio.sleep(0.03)
                    r_sat = await ac.post(
                        "/auth/register",
                        json={"email": "q3@example.com", "password": "StrongPassword123!"},
                    )
                    assert r_sat.status_code == 503
                    assert r_sat.headers.get("retry-after") == "1"

                    t2.cancel()
                    with pytest.raises(asyncio.CancelledError):
                        await t2

                    # Queued slot freed cleanly; release worker and confirm new request succeeds
                    release.set()
                    r1 = await t1
                    assert r1.status_code == 201
                    r4 = await ac.post(
                        "/auth/register",
                        json={"email": "q4@example.com", "password": "StrongPassword123!"},
                    )
                    assert r4.status_code == 201
        finally:
            app.dependency_overrides.clear()
            if scrypt_pool is not None:
                scrypt_pool.shutdown(wait=True)
            await pool.close()

    asyncio.run(scenario())


def test_pg_managed_liveness_delete_isolation_and_concurrency_races() -> None:
    """Seed directly via repos/SQL so liveness & DELETE races work cleanly across tests."""

    async def scenario() -> None:
        pool = await asyncpg.create_pool(_db_url())
        try:
            await _reset_all(pool)
            settings = load_settings_from_env(
                {
                    "AUTH_MODE": "strict",
                    "AUTH_JWT_SECRET": "x" * 64,
                    "DEFAULT_TENANT_ID": "default",
                    "DATABASE_URL": _db_url(),
                    "TRAINING_SETS_DIR": "/tmp",
                }
            )
            auth_repo = AsyncpgAuthRepository(pool)
            lease_repo = AsyncpgLeaseRepository(pool)
            limiter = BoundedSlidingWindowRateLimiter(
                window_seconds=60, ip_max_requests=500, user_max_requests=500, max_buckets=1000
            )
            app.dependency_overrides[routes.get_settings] = lambda: settings
            app.dependency_overrides[routes.get_repository] = lambda: lease_repo
            app.dependency_overrides[routes.get_rate_limiter] = lambda: limiter

            now_dt = datetime.now(timezone.utc)
            ua, _ra, _fa, _ea = await auth_repo.create_user_with_refresh_session(
                email="live_a@example.com",
                password_hash=hash_password_sync("Password123!"),
                display_name="A",
                now=now_dt,
                refresh_ttl_seconds=3600,
            )
            ub, _rb, _fb, _eb = await auth_repo.create_user_with_refresh_session(
                email="live_b@example.com",
                password_hash=hash_password_sync("Password123!"),
                display_name="B",
                now=now_dt,
                refresh_ttl_seconds=3600,
            )
            now_unix = int(time.time())
            tok_a = mint_access_token(settings, user_id=ua.user_id, auth_time=now_unix, now=now_unix)
            tok_b = mint_access_token(settings, user_id=ub.user_id, auth_time=now_unix, now=now_unix)

            await lease_repo.reserve_meta(1, uuid4(), now_dt + timedelta(minutes=10), now_dt, user_id=ua.user_id)
            await lease_repo.reserve_meta(1, uuid4(), now_dt + timedelta(minutes=10), now_dt, user_id=ub.user_id)

            # Delete user A directly in DB -> unexpired tok_a MUST fail HTTP routes with 401 immediately!
            await auth_repo.delete_account_atomic(ua.user_id)

            transport = httpx.ASGITransport(app=app)
            async with httpx.AsyncClient(transport=transport, base_url="http://pg-test") as ac:
                r_ghost_meta = await ac.post(
                    "/training-sets/meta",
                    params={"count": 1},
                    headers={"Authorization": f"Bearer {tok_a}"},
                )
                assert r_ghost_meta.status_code == 401

                # User B's leases and catalog remain untouched
                r_b_meta = await ac.post(
                    "/training-sets/meta",
                    params={"count": 1},
                    headers={"Authorization": f"Bearer {tok_b}"},
                )
                assert r_b_meta.status_code == 200
        finally:
            app.dependency_overrides.clear()
            await pool.close()

    asyncio.run(scenario())


def test_pg_concurrent_delete_vs_leases_reclaim_and_intervening_disable() -> None:
    async def scenario() -> None:
        pool = await asyncpg.create_pool(_db_url())
        scrypt_pool: BoundedScryptPool | None = None
        try:
            await _reset_all(pool)
            auth_repo, lease_repo, scrypt_pool, settings = _wire_pg_app(pool)

            now_dt = datetime.now(timezone.utc)
            uc, _rc, _fc, _ec = await auth_repo.create_user_with_refresh_session(
                email="race_c@example.com",
                password_hash=hash_password_sync("Password123!"),
                display_name=None,
                now=now_dt,
                refresh_ttl_seconds=3600,
            )
            ud, _rd, _fd, _ed = await auth_repo.create_user_with_refresh_session(
                email="disable_d@example.com",
                password_hash=hash_password_sync("Password123!"),
                display_name=None,
                now=now_dt,
                refresh_ttl_seconds=3600,
            )
            # Active/expired leases for uc & active lease for ud
            lease_c = uuid4()
            res_c_active = await lease_repo.reserve_meta(1, lease_c, now_dt + timedelta(minutes=10), now_dt, user_id=uc.user_id)
            assert len(res_c_active) == 1
            active_ts_id_c = res_c_active[0]["id"]
            active_lease_id_c = str(lease_c)
            await lease_repo.reserve_meta(1, uuid4(), now_dt - timedelta(minutes=5), now_dt - timedelta(minutes=15), user_id=uc.user_id)
            await lease_repo.reserve_meta(1, uuid4(), now_dt + timedelta(minutes=10), now_dt, user_id=ud.user_id)

            now_unix = int(time.time())
            tok_c = mint_access_token(settings, user_id=uc.user_id, auth_time=now_unix, now=now_unix)
            tok_d = mint_access_token(settings, user_id=ud.user_id, auth_time=now_unix, now=now_unix)

            transport = httpx.ASGITransport(app=app)
            async with httpx.AsyncClient(transport=transport, base_url="http://pg-test") as ac:
                # 1. Intervening disable via deterministic barrier: route liveness succeeds, THEN ud is disabled BEFORE FOR UPDATE
                entered_delete = asyncio.Event()
                allow_delete = asyncio.Event()
                orig_delete = auth_repo.delete_user_account_and_enqueue_apple_revocations

                async def gated_delete(uid: str, *, now=None):
                    if uid == ud.user_id:
                        entered_delete.set()
                        await allow_delete.wait()
                    return await orig_delete(uid, now=now)

                auth_repo.delete_user_account_and_enqueue_apple_revocations = gated_delete  # type: ignore[method-assign]
                try:
                    del_task = asyncio.create_task(
                        ac.delete(
                            "/auth/account",
                            headers={
                                "Authorization": f"Bearer {tok_d}",
                                "X-Confirm-Account-Deletion": "DELETE",
                            },
                        )
                    )
                    await asyncio.wait_for(entered_delete.wait(), timeout=5.0)
                    async with pool.acquire() as conn:
                        await conn.execute("UPDATE public.users SET status = 'disabled' WHERE user_id = $1", ud.user_id)
                    allow_delete.set()
                    r_dis = await del_task
                finally:
                    auth_repo.delete_user_account_and_enqueue_apple_revocations = orig_delete  # type: ignore[method-assign]

                assert entered_delete.is_set()
                assert r_dis.status_code == 401
                async with pool.acquire() as conn:
                    cnt_d = await conn.fetchval(
                        "SELECT COUNT(*) FROM public.user_training_sets WHERE user_id = $1",
                        ud.user_id,
                    )
                    assert cnt_d == 1

                # 2. Concurrent double DELETE + reserve_meta + confirm + rollback_expired: zero 40P01 deadlocks, 204 + 401 losers
                results = await asyncio.gather(
                    ac.delete(
                        "/auth/account",
                        headers={
                            "Authorization": f"Bearer {tok_c}",
                            "X-Confirm-Account-Deletion": "DELETE",
                        },
                    ),
                    ac.delete(
                        "/auth/account",
                        headers={
                            "Authorization": f"Bearer {tok_c}",
                            "X-Confirm-Account-Deletion": "DELETE",
                        },
                    ),
                    ac.post(
                        "/training-sets/meta",
                        params={"count": 1},
                        headers={"Authorization": f"Bearer {tok_c}"},
                    ),
                    ac.post(
                        f"/training-set/{active_ts_id_c}/confirm",
                        params={"lease_id": active_lease_id_c},
                        headers={"Authorization": f"Bearer {tok_c}"},
                    ),
                    lease_repo.rollback_expired(now_dt),
                    return_exceptions=False,
                )
                del_statuses = sorted([results[0].status_code, results[1].status_code])
                assert del_statuses == [204, 401]
                assert results[2].status_code in (200, 401)
                assert results[3].status_code in (200, 401)
                async with pool.acquire() as conn:
                    assert await conn.fetchval("SELECT COUNT(*) FROM public.users WHERE user_id = $1", uc.user_id) == 0
                    assert await conn.fetchval("SELECT COUNT(*) FROM public.refresh_tokens WHERE user_id = $1", uc.user_id) == 0
                    assert await conn.fetchval("SELECT COUNT(*) FROM public.user_training_sets WHERE user_id = $1", uc.user_id) == 0
        finally:
            app.dependency_overrides.clear()
            if scrypt_pool is not None:
                scrypt_pool.shutdown(wait=True)
            await pool.close()

    asyncio.run(scenario())


def test_pg_legacy_compat_non_regression() -> None:
    async def scenario() -> None:
        pool = await asyncpg.create_pool(_db_url())
        try:
            await _reset_all(pool)
            compat = load_settings_from_env(
                {
                    "AUTH_MODE": "legacy_compat",
                    "LEGACY_COMPAT_ACKNOWLEDGED": "true",
                    "ALLOW_LEGACY_GET_META": "true",
                    "DEFAULT_TENANT_ID": "default",
                    "DATABASE_URL": _db_url(),
                    "TRAINING_SETS_DIR": "/tmp",
                }
            )
            lease_repo = AsyncpgLeaseRepository(pool)
            app.dependency_overrides[routes.get_settings] = lambda: compat
            app.dependency_overrides[routes.get_repository] = lambda: lease_repo

            transport = httpx.ASGITransport(app=app)
            async with httpx.AsyncClient(transport=transport, base_url="http://pg-test") as ac:
                r_meta = await ac.get("/training-sets/meta", params={"count": 1})
                assert r_meta.status_code == 200
                assert r_meta.headers.get("deprecation") == "true"
                lid = r_meta.json()["lease_id"]
                item_id = r_meta.json()["sets"][0]["id"]
                assert (
                    await ac.post(f"/training-set/{item_id}/confirm", params={"lease_id": lid})
                ).status_code == 200
        finally:
            app.dependency_overrides.clear()
            await pool.close()

    asyncio.run(scenario())


def test_pg_refresh_waits_on_family_lock_rejects_intervening_disable_and_preserves_reuse_first() -> None:
    async def scenario() -> None:
        pool = await asyncpg.create_pool(_db_url())
        scrypt_pool: BoundedScryptPool | None = None
        try:
            await _reset_all(pool)
            auth_repo, _lease_repo, scrypt_pool, _settings = _wire_pg_app(pool)

            now_dt = datetime.now(timezone.utc)
            u_ref, rt_ref, fam_ref, _exp_ref = await auth_repo.create_user_with_refresh_session(
                email="ref_disable@example.com",
                password_hash=hash_password_sync("Password123!"),
                display_name=None,
                now=now_dt,
                refresh_ttl_seconds=3600,
            )
            u_reuse, rt_reuse_1, fam_reuse, _exp_reuse = await auth_repo.create_user_with_refresh_session(
                email="reuse_disable@example.com",
                password_hash=hash_password_sync("Password123!"),
                display_name=None,
                now=now_dt,
                refresh_ttl_seconds=3600,
            )

            transport = httpx.ASGITransport(app=app)
            async with httpx.AsyncClient(transport=transport, base_url="http://pg-test") as ac:
                # 1. Hold rtfam advisory lock, block /auth/refresh waiting on it, commit status='disabled'
                # while waiting (allowed by FOR KEY SHARE), release lock -> refresh must return 401 and mint nothing.
                async with pool.acquire() as conn_lock:
                    async with conn_lock.transaction():
                        await conn_lock.execute(
                            "SELECT pg_advisory_xact_lock(hashtextextended('rtfam:' || $1::text, 0))",
                            str(fam_ref),
                        )
                        refresh_task = asyncio.create_task(
                            ac.post("/auth/refresh", json={"refresh_token": rt_ref})
                        )

                        # Wait until PG genuinely blocks refresh_task on the rtfam advisory lock
                        deadline = time.monotonic() + 5.0
                        waiter_seen = False
                        while time.monotonic() < deadline:
                            async with pool.acquire() as conn_obs:
                                cnt_wait = await conn_obs.fetchval(
                                    """
                                    SELECT COUNT(*)
                                    FROM pg_locks l
                                    JOIN pg_stat_activity a ON a.pid = l.pid
                                    WHERE l.locktype = 'advisory'
                                      AND NOT l.granted
                                      AND a.query LIKE '%rtfam:%'
                                    """
                                )
                                if cnt_wait and cnt_wait >= 1:
                                    waiter_seen = True
                                    break
                            await asyncio.sleep(0.01)
                        assert waiter_seen, "refresh_task did not block on rtfam advisory lock"

                        async with pool.acquire() as conn_admin:
                            await conn_admin.execute(
                                "UPDATE public.users SET status = 'disabled' WHERE user_id = $1",
                                u_ref.user_id,
                            )

                    r_blocked = await asyncio.wait_for(refresh_task, timeout=5.0)

                assert r_blocked.status_code == 401
                assert r_blocked.json() == {"error": "unauthorized"}
                async with pool.acquire() as conn:
                    assert (
                        await conn.fetchval(
                            "SELECT COUNT(*) FROM public.refresh_tokens WHERE family_id = $1",
                            fam_ref,
                        )
                        == 1
                    )

                # 2. Reuse-before-inactive: rotate rt_reuse_1 -> rt_reuse_2, disable u_reuse, replay rt_reuse_1 ->
                # entire family (including rt_reuse_2) must be revoked in DB.
                r_rot = await ac.post("/auth/refresh", json={"refresh_token": rt_reuse_1})
                assert r_rot.status_code == 200
                async with pool.acquire() as conn:
                    await conn.execute(
                        "UPDATE public.users SET status = 'disabled' WHERE user_id = $1",
                        u_reuse.user_id,
                    )
                r_replay = await ac.post("/auth/refresh", json={"refresh_token": rt_reuse_1})
                assert r_replay.status_code == 401
                async with pool.acquire() as conn:
                    unrevoked = await conn.fetchval(
                        "SELECT COUNT(*) FROM public.refresh_tokens WHERE family_id = $1 AND revoked_at IS NULL",
                        fam_reuse,
                    )
                    assert unrevoked == 0
        finally:
            app.dependency_overrides.clear()
            if scrypt_pool is not None:
                scrypt_pool.shutdown(wait=True)
            await pool.close()

    asyncio.run(scenario())
