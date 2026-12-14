# backend/tests/test_multi_tenant_leases.py
"""DB-free multi-tenant lease isolation, download authorization, and 4-case count_unsent tests."""
from __future__ import annotations

import asyncio
from datetime import datetime, timedelta, timezone
from uuid import UUID

from app.lease_logic import DEFAULT_TENANT_ID, ConfirmOutcome, DownloadOutcome
from app.lease_repo import (
    AsyncpgLeaseRepository,
    InMemoryLeaseRepository,
    MetaRow,
    UserLeaseState,
)
from app.scheduler_logic import compute_replenish_deficit

NOW = datetime(2026, 6, 1, 10, 0, 0, tzinfo=timezone.utc)
FUTURE = NOW + timedelta(minutes=10)
PAST = NOW - timedelta(minutes=1)
LEASE_A = UUID("aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa")
LEASE_B = UUID("bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb")


def _catalog(n: int) -> list[MetaRow]:
    return [
        MetaRow(
            id=i,
            stock_code="600519",
            stock_name="贵州茅台",
            filename=f"600519_{i}.zip",
            schema_version=3,
            content_hash=f"{i:08x}",
            status="unsent",
            lease_id=None,
            lease_expires_at=None,
            file_path=f"600519_{i}.zip",
        )
        for i in range(1, n + 1)
    ]


def test_two_users_independently_reserve_and_confirm_same_catalog_item():
    repo = InMemoryLeaseRepository(rows=_catalog(2))

    res_a = asyncio.run(repo.reserve_meta(1, LEASE_A, FUTURE, NOW, user_id="user_a"))
    res_b = asyncio.run(repo.reserve_meta(1, LEASE_B, FUTURE, NOW, user_id="user_b"))

    assert [r["id"] for r in res_a] == [1]
    assert [r["id"] for r in res_b] == [1]

    lease_a = repo.get_user_lease(1, user_id="user_a")
    lease_b = repo.get_user_lease(1, user_id="user_b")
    assert lease_a is not None and lease_a.lease_id == LEASE_A and lease_a.status == "reserved"
    assert lease_b is not None and lease_b.lease_id == LEASE_B and lease_b.status == "reserved"

    assert asyncio.run(repo.confirm(1, LEASE_A, NOW, user_id="user_a")) is ConfirmOutcome.COMMIT_SENT
    assert repo.get_user_lease(1, user_id="user_a").status == "sent"
    assert repo.get_user_lease(1, user_id="user_b").status == "reserved"

    # user_b 仍可独立确认其持有的 lease_b
    assert asyncio.run(repo.confirm(1, LEASE_B, NOW, user_id="user_b")) is ConfirmOutcome.COMMIT_SENT
    assert repo.get_user_lease(1, user_id="user_b").status == "sent"


def test_cross_tenant_lease_id_returns_lease_invalid():
    repo = InMemoryLeaseRepository(rows=_catalog(2))
    asyncio.run(repo.reserve_meta(1, LEASE_A, FUTURE, NOW, user_id="user_a"))

    # user_b 无行且持 user_a 的 lease_a → LEASE_INVALID（不暴露 user_a 持有情况）
    assert asyncio.run(repo.confirm(1, LEASE_A, NOW, user_id="user_b")) is ConfirmOutcome.LEASE_INVALID
    assert (
        asyncio.run(
            repo.authorize_download(1, lease_id=LEASE_A, user_id="user_b", now=NOW)
        ).outcome
        is DownloadOutcome.LEASE_INVALID
    )

    # 即使 user_b 也预占了同一题（持 LEASE_B），传 LEASE_A 依然 LEASE_INVALID
    asyncio.run(repo.reserve_meta(1, LEASE_B, FUTURE, NOW, user_id="user_b"))
    assert asyncio.run(repo.confirm(1, LEASE_A, NOW, user_id="user_b")) is ConfirmOutcome.LEASE_INVALID
    assert (
        asyncio.run(
            repo.authorize_download(1, lease_id=LEASE_A, user_id="user_b", now=NOW)
        ).outcome
        is DownloadOutcome.LEASE_INVALID
    )

    # 不存在公共目录 id 时仍返 NOT_FOUND
    assert asyncio.run(repo.confirm(999, LEASE_A, NOW, user_id="user_b")) is ConfirmOutcome.NOT_FOUND
    assert (
        asyncio.run(
            repo.authorize_download(999, lease_id=LEASE_A, user_id="user_b", now=NOW)
        ).outcome
        is DownloadOutcome.NOT_FOUND
    )


def test_same_user_confirm_idempotent_after_expiry_and_rejects_completed():
    repo = InMemoryLeaseRepository(
        rows=_catalog(2),
        leases=[
            UserLeaseState(
                user_id="user_a",
                training_set_id=1,
                status="sent",
                lease_id=LEASE_A,
                leased_at=PAST - timedelta(minutes=10),
                lease_expires_at=PAST,
            ),
            UserLeaseState(
                user_id="user_a",
                training_set_id=2,
                status="completed",
                lease_id=LEASE_B,
                leased_at=NOW,
                lease_expires_at=FUTURE,
                completed_at=NOW,
            ),
        ],
    )
    # 已 sent 且 lease_id 匹配，即使 lease_expires_at < now 仍幂等成功
    assert asyncio.run(repo.confirm(1, LEASE_A, NOW, user_id="user_a")) is ConfirmOutcome.IDEMPOTENT_OK
    # completed 终态即使 lease_id 匹配且未过期也不再接受 confirm
    assert asyncio.run(repo.confirm(2, LEASE_B, NOW, user_id="user_a")) is ConfirmOutcome.LEASE_INVALID


def test_authorize_download_blocks_sent_and_completed_while_permitting_controlled_leaseless_compat():
    repo = InMemoryLeaseRepository(
        rows=_catalog(4),
        leases=[
            UserLeaseState(
                user_id=DEFAULT_TENANT_ID,
                training_set_id=1,
                status="reserved",
                lease_id=LEASE_A,
                leased_at=NOW,
                lease_expires_at=FUTURE,
            ),
            UserLeaseState(
                user_id=DEFAULT_TENANT_ID,
                training_set_id=2,
                status="sent",
                lease_id=LEASE_A,
                leased_at=NOW,
                lease_expires_at=FUTURE,
            ),
            UserLeaseState(
                user_id=DEFAULT_TENANT_ID,
                training_set_id=3,
                status="completed",
                lease_id=LEASE_A,
                leased_at=NOW,
                lease_expires_at=FUTURE,
                completed_at=NOW,
            ),
            UserLeaseState(
                user_id="user_a",
                training_set_id=2,
                status="reserved",
                lease_id=LEASE_B,
                leased_at=NOW,
                lease_expires_at=FUTURE,
            ),
        ],
    )

    # 持 lease_id：reserved 放行，sent / completed 阻断
    ok_leased = asyncio.run(
        repo.authorize_download(1, lease_id=LEASE_A, user_id=DEFAULT_TENANT_ID, now=NOW)
    )
    assert ok_leased.outcome is DownloadOutcome.AUTHORIZED
    assert ok_leased.file_path == "600519_1.zip"
    assert ok_leased.content_hash == "00000001"
    assert ok_leased.lease_expires_at == FUTURE

    assert (
        asyncio.run(
            repo.authorize_download(2, lease_id=LEASE_A, user_id=DEFAULT_TENANT_ID, now=NOW)
        ).outcome
        is DownloadOutcome.LEASE_INVALID
    )
    assert (
        asyncio.run(
            repo.authorize_download(3, lease_id=LEASE_A, user_id=DEFAULT_TENANT_ID, now=NOW)
        ).outcome
        is DownloadOutcome.LEASE_INVALID
    )

    # 无 lease_id：allow_leaseless=True 仅对 DEFAULT_TENANT_ID 的非 completed 行放行
    assert (
        asyncio.run(
            repo.authorize_download(
                1, lease_id=None, user_id=DEFAULT_TENANT_ID, allow_leaseless=False, now=NOW
            )
        ).outcome
        is DownloadOutcome.LEASE_INVALID
    )
    assert (
        asyncio.run(
            repo.authorize_download(
                2, lease_id=None, user_id="user_a", allow_leaseless=True, now=NOW
            )
        ).outcome
        is DownloadOutcome.LEASE_INVALID
    )
    for non_completed_id in (1, 2, 4):  # reserved / sent / sparse unsent
        auth = asyncio.run(
            repo.authorize_download(
                non_completed_id,
                lease_id=None,
                user_id=DEFAULT_TENANT_ID,
                allow_leaseless=True,
                now=NOW,
            )
        )
        assert auth.outcome is DownloadOutcome.AUTHORIZED
    assert (
        asyncio.run(
            repo.authorize_download(
                3, lease_id=None, user_id=DEFAULT_TENANT_ID, allow_leaseless=True, now=NOW
            )
        ).outcome
        is DownloadOutcome.LEASE_INVALID
    )


def test_count_unsent_four_edge_cases_and_expired_exclusion():
    # Case 1：0 租户 → remaining = T = 100
    repo_zero = InMemoryLeaseRepository(rows=_catalog(100))
    assert asyncio.run(repo_zero.count_unsent(NOW)) == 100
    assert asyncio.run(repo_zero.count_unsent(NOW, include_default_tenant=True)) == 100
    assert compute_replenish_deficit(100) == 0

    # Case 2：单租户已消费 60 → remaining = 40 (<= threshold) → deficit = 60
    repo_one = InMemoryLeaseRepository(
        rows=_catalog(100),
        leases=[
            UserLeaseState(
                user_id=DEFAULT_TENANT_ID,
                training_set_id=i,
                status="sent",
                lease_id=LEASE_A,
                leased_at=NOW,
                lease_expires_at=FUTURE,
            )
            for i in range(1, 61)
        ]
        + [
            # 已过期 reserved 行即使未扫也不得计入 consumed
            UserLeaseState(
                user_id=DEFAULT_TENANT_ID,
                training_set_id=61,
                status="reserved",
                lease_id=LEASE_A,
                leased_at=PAST - timedelta(minutes=10),
                lease_expires_at=PAST,
            )
        ],
    )
    rem_one = asyncio.run(repo_one.count_unsent(NOW))
    assert rem_one == 40
    assert compute_replenish_deficit(rem_one) == 60

    # Case 3：多租户中 user_a 消耗 65（余 35 <= 40），user_b 消耗 0（余 100）→ 最紧张租户触发补货 65
    repo_tight = InMemoryLeaseRepository(
        rows=_catalog(100),
        leases=[
            UserLeaseState(
                user_id="user_a",
                training_set_id=i,
                status="reserved" if i == 65 else "sent",
                lease_id=LEASE_A,
                leased_at=NOW,
                lease_expires_at=NOW if i == 65 else FUTURE,  # 边界 == now 仍算活跃占用
            )
            for i in range(1, 66)
        ]
        + [
            # user_b 只有已过期租约 → consumed(user_b) == 0
            UserLeaseState(
                user_id="user_b",
                training_set_id=1,
                status="reserved",
                lease_id=LEASE_B,
                leased_at=PAST - timedelta(minutes=10),
                lease_expires_at=PAST,
            )
        ],
    )
    rem_tight = asyncio.run(repo_tight.count_unsent(NOW))
    assert rem_tight == 35
    assert compute_replenish_deficit(rem_tight) == 65

    # Case 4：双租户耗尽 → remaining = 0，deficit = 100
    repo_exhausted = InMemoryLeaseRepository(
        rows=_catalog(100),
        leases=[
            UserLeaseState(
                user_id=uid,
                training_set_id=i,
                status="completed" if uid == "user_a" else "sent",
                lease_id=LEASE_A,
                leased_at=NOW,
                lease_expires_at=FUTURE,
                completed_at=NOW if uid == "user_a" else None,
            )
            for uid in ("user_a", "user_b")
            for i in range(1, 101)
        ],
    )
    rem_exh = asyncio.run(repo_exhausted.count_unsent(NOW))
    assert rem_exh == 0
    assert compute_replenish_deficit(rem_exh) == 100


def test_rollback_expired_strict_lt_and_cross_tenant_cleanup():
    repo = InMemoryLeaseRepository(
        rows=_catalog(3),
        leases=[
            UserLeaseState("user_a", 1, "reserved", LEASE_A, PAST, PAST),
            UserLeaseState("user_b", 1, "reserved", LEASE_B, PAST, NOW),   # == now 不回滚（严格 `<`）
            UserLeaseState("user_b", 2, "sent", LEASE_B, PAST, PAST),       # sent 永不回滚
        ],
    )
    rolled = asyncio.run(repo.rollback_expired(NOW))
    assert rolled == [1]
    assert repo.get_user_lease(1, user_id="user_a") is None
    assert repo.get_user_lease(1, user_id="user_b").status == "reserved"
    assert repo.get_user_lease(2, user_id="user_b").status == "sent"


def test_asyncpg_repo_mock_pool_sql_contracts():
    calls: list[tuple[str, str, tuple]] = []

    class _FakeTx:
        async def __aenter__(self):
            return self

        async def __aexit__(self, *a):
            return False

    class _FakeConn:
        def transaction(self):
            return _FakeTx()

        async def execute(self, sql, *args):
            calls.append(("execute", sql, args))
            return "OK"

        async def fetch(self, sql, *args):
            calls.append(("fetch", sql, args))
            if "INSERT INTO public.user_training_sets" in sql:
                return [
                    {
                        "id": 1,
                        "stock_code": "600519",
                        "stock_name": "贵州茅台",
                        "file_path": "600519_1.zip",
                        "schema_version": 3,
                        "content_hash": "00000001",
                    }
                ]
            if "DELETE FROM public.user_training_sets" in sql:
                return [{"training_set_id": 1}, {"training_set_id": 2}]
            return []

        async def fetchrow(self, sql, *args):
            calls.append(("fetchrow", sql, args))
            if "FOR UPDATE" in sql:
                return {"status": "reserved", "lease_id": LEASE_A, "lease_expires_at": FUTURE}
            if "LEFT JOIN public.user_training_sets" in sql:
                return {
                    "file_path": "600519_1.zip",
                    "content_hash": "00000001",
                    "uts_status": "reserved",
                    "uts_lease_id": LEASE_A,
                    "uts_lease_expires_at": FUTURE,
                }
            return None

        async def fetchval(self, sql, *args):
            calls.append(("fetchval", sql, args))
            if "FROM public.training_sets WHERE id = $1" in sql:
                return True
            if "GREATEST(" in sql:
                return 35
            return None

    class _FakeAcq:
        async def __aenter__(self):
            return _FakeConn()

        async def __aexit__(self, *a):
            return False

    class _FakePool:
        def acquire(self):
            return _FakeAcq()

    repo = AsyncpgLeaseRepository(_FakePool())

    reserved = asyncio.run(repo.reserve_meta(1, LEASE_A, FUTURE, NOW, user_id="user_a"))
    assert reserved[0]["filename"] == "600519_1.zip"
    assert any(
        op == "execute" and "pg_advisory_xact_lock(hashtextextended('uts:' || $1" in sql and args == ("user_a",)
        for op, sql, args in calls
    )
    assert any(
        op == "fetch"
        and "ON CONFLICT (user_id, training_set_id) DO UPDATE" in sql
        and "public.user_training_sets.status = 'reserved'" in sql
        for op, sql, _args in calls
    )

    calls.clear()
    assert asyncio.run(repo.confirm(1, LEASE_A, NOW, user_id="user_a")) is ConfirmOutcome.COMMIT_SENT
    assert any(op == "fetchrow" and "FROM public.user_training_sets" in sql and "FOR UPDATE" in sql for op, sql, _ in calls)
    assert any(op == "execute" and "UPDATE public.user_training_sets" in sql for op, sql, _ in calls)

    calls.clear()
    dl = asyncio.run(repo.authorize_download(1, lease_id=LEASE_A, user_id="user_a", now=NOW))
    assert dl.outcome is DownloadOutcome.AUTHORIZED
    assert dl.content_hash == "00000001"

    calls.clear()
    assert asyncio.run(repo.count_unsent(NOW, include_default_tenant=True)) == 35
    assert any(op == "fetchval" and "public.user_training_sets" in sql and "public.training_sets" in sql for op, sql, _ in calls)

    calls.clear()
    assert asyncio.run(repo.rollback_expired(NOW)) == [1, 2]
    assert any(op == "fetch" and "DELETE FROM public.user_training_sets" in sql for op, sql, _ in calls)


def test_managed_user_liveness_and_asyncpg_users_first_lock_order() -> None:
    import pytest

    from app.auth_repo import InMemoryAuthRepository
    from app.lease_repo import ManagedUserInactiveError

    managed_uid = "usr_" + "b" * 32
    missing_uid = "usr_" + "c" * 32

    async def inmem_scenario() -> None:
        auth_repo = InMemoryAuthRepository()
        lease_repo = InMemoryLeaseRepository(_catalog(2), auth_repo=auth_repo)
        # Seed managed user
        from app.auth_repo import UserRecord

        auth_repo._users[managed_uid] = UserRecord(
            user_id=managed_uid,
            email="live@example.com",
            password_hash="hash",
            display_name=None,
            status="active",
            created_at=NOW,
            updated_at=NOW,
        )
        reserved = await lease_repo.reserve_meta(1, LEASE_A, FUTURE, NOW, user_id=managed_uid)
        assert len(reserved) == 1

        with pytest.raises(ManagedUserInactiveError):
            await lease_repo.reserve_meta(1, LEASE_B, FUTURE, NOW, user_id=missing_uid)
        with pytest.raises(ManagedUserInactiveError):
            await lease_repo.confirm(reserved[0]["id"], LEASE_A, NOW, user_id=missing_uid)
        with pytest.raises(ManagedUserInactiveError):
            await lease_repo.authorize_download(
                reserved[0]["id"], lease_id=LEASE_A, user_id=missing_uid, now=NOW
            )

        # Disabled user also rejected
        auth_repo._users[managed_uid].status = "disabled"
        with pytest.raises(ManagedUserInactiveError):
            await lease_repo.confirm(reserved[0]["id"], LEASE_A, NOW, user_id=managed_uid)

    asyncio.run(inmem_scenario())

    calls: list[tuple[str, str, tuple]] = []

    class _FakeTx:
        async def __aenter__(self):
            return self

        async def __aexit__(self, *a):
            return False

    class _FakeConn:
        def transaction(self):
            return _FakeTx()

        async def execute(self, sql, *args):
            calls.append(("execute", sql, args))
            return "OK"

        async def fetch(self, sql, *args):
            calls.append(("fetch", sql, args))
            return []

        async def fetchrow(self, sql, *args):
            calls.append(("fetchrow", sql, args))
            if "FROM public.users" in sql:
                return {"?column?": 1}
            return None

        async def fetchval(self, sql, *args):
            calls.append(("fetchval", sql, args))
            return True

    class _FakeAcq:
        async def __aenter__(self):
            return _FakeConn()

        async def __aexit__(self, *a):
            return False

    class _FakePool:
        def acquire(self):
            return _FakeAcq()

    asyncpg_repo = AsyncpgLeaseRepository(_FakePool())
    asyncio.run(asyncpg_repo.reserve_meta(1, LEASE_A, FUTURE, NOW, user_id=managed_uid))
    sql_seq = [sql for _op, sql, _args in calls]
    idx_u = next(i for i, s in enumerate(sql_seq) if "SELECT 1 FROM public.users WHERE user_id = $1 AND status = 'active' FOR KEY SHARE" in s)
    idx_adv = next(i for i, s in enumerate(sql_seq) if "pg_advisory_xact_lock(hashtextextended('uts:' || $1::text, 0))" in s)
    assert idx_u < idx_adv

    calls.clear()
    asyncio.run(asyncpg_repo.rollback_expired(NOW))
    rb_sql = next(s for _op, s, _args in calls if "DELETE FROM public.user_training_sets" in s)
    assert "FOR UPDATE SKIP LOCKED" in rb_sql
    assert "ORDER BY user_id, training_set_id" in rb_sql
