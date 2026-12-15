"""Live PostgreSQL 15.12 integration suite for WP-B4 Cross-Device Sync B-Path.

Intentionally named without `test_*.py` prefix so unit CI without live PG does not
collect it; executed explicitly in isolated PostgreSQL 15.12 verification.
"""
from __future__ import annotations

import asyncio
from datetime import datetime, timezone
import json
from pathlib import Path
import sys
from typing import Any

TESTS_DIR = Path(__file__).resolve().parent
REPO_ROOT = TESTS_DIR.parents[1]
BACKEND_DIR = REPO_ROOT / "backend"
for _p in (str(TESTS_DIR), str(BACKEND_DIR)):
    if _p not in sys.path:
        sys.path.insert(0, _p)

import asyncpg  # noqa: E402
import httpx  # noqa: E402
import pytest  # noqa: E402

from app import auth_routes, main, routes, sync_settled_routes, sync_state_routes  # noqa: E402
from app.auth import mint_access_token  # noqa: E402
from app.auth_repo import AsyncpgAuthRepository  # noqa: E402
from app.rate_limit import BoundedSlidingWindowRateLimiter  # noqa: E402
from app.sync_settled_models import SyncError, canonical_json_bytes_text, parse_push_request  # noqa: E402
from app.sync_settled_repo import AsyncpgSyncSettledRepository  # noqa: E402
from app.sync_state_retypers import (  # noqa: E402
    canonical_review_archive_payload_to_dict,
    parse_pending_put_request,
    parse_review_archive_put_request,
    parse_settings_put_request,
)
from app.sync_state_repo import AsyncpgSyncStateRepository  # noqa: E402
from qmt_pilot_db import CANONICAL_BUSINESS_CATALOG_SHA256, verify_business_catalog_fingerprint  # noqa: E402

from sync_settled_pg_integration import (  # noqa: E402
    _create_pg_user,
    _load_fixture as _load_settled_fixture,
    _make_settings,
    _temp_pg_db,
)

STATE_FIXTURE_PATH = REPO_ROOT / "backend" / "tests" / "fixtures" / "sync_state_v1.json"


def _load_state_fixture() -> dict[str, Any]:
    return json.loads(STATE_FIXTURE_PATH.read_text(encoding="utf-8"))


def _const_dep(val: Any) -> Any:
    return lambda: val


async def _seed_settled_epoch_and_record(
    settled_repo: AsyncpgSyncSettledRepository,
    user_id: str,
    *,
    epoch_id: str,
    record_id: str,
    settings,
    create_epoch: bool = True,
    epoch_number: int = 1,
    epoch_revision: int = 1,
) -> None:
    s_fx = _load_settled_fixture()
    if create_epoch:
        ep_req = parse_push_request(
            {
                "ops": [
                    {
                        "kind": "epoch_create",
                        "payloadVersion": 1,
                        "epoch_id": epoch_id,
                        "payload": {**s_fx["validActiveEpoch"], "epochNumber": epoch_number},
                    }
                ]
            },
            max_ops_per_push=settings.sync_max_ops_per_push,
        )
        await settled_repo.push_ops(user_id, ep_req, settings=settings)

    rec_base = dict(s_fx["negativeDrawdownRecord"])
    rec_payload = {**rec_base["record"], "epochId": epoch_id, "epochRevision": epoch_revision}
    ops_items = [
        {
            **item,
            "op_id": (
                f"{item['op_id'][:8]}{epoch_id[8:]}"
                if epoch_id != "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
                else item["op_id"]
            ),
        }
        for item in rec_base["trade_operations"]
    ]
    rec_req = parse_push_request(
        {
            "ops": [
                {
                    "kind": "record_create",
                    "payloadVersion": 1,
                    "record_id": record_id,
                    "epoch_id": epoch_id,
                    "epoch_revision": epoch_revision,
                    "record": rec_payload,
                    "trade_operations": ops_items,
                }
            ]
        },
        max_ops_per_push=settings.sync_max_ops_per_push,
    )
    await settled_repo.push_ops(user_id, rec_req, settings=settings)


def test_pg_state_01_fresh_vs_migrated_parity_and_lossy_roundtrip_524288_boundary() -> None:
    """Verify 17-table/5-seq catalog parity in fresh & migrated DBs plus JSONB roundtrip and 524288/524289 cap."""

    async def scenario() -> None:
        settings = _make_settings()
        fx = _load_state_fixture()
        e1 = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
        r1 = "11111111-1111-4111-8111-111111111111"

        for mode in ("fresh", "migrated"):
            async with _temp_pg_db(setup_mode=mode) as (admin_dsn, role_dsn, _role_name):
                adm_conn = await asyncpg.connect(admin_dsn)
                role_pool = await asyncpg.create_pool(role_dsn, min_size=1, max_size=4)
                orig_overrides = dict(main.app.dependency_overrides)
                try:
                    sha = await verify_business_catalog_fingerprint(adm_conn)
                    assert sha == CANONICAL_BUSINESS_CATALOG_SHA256

                    auth_repo = AsyncpgAuthRepository(role_pool)
                    settled_repo = AsyncpgSyncSettledRepository(role_pool)
                    state_repo = AsyncpgSyncStateRepository(role_pool)
                    limiter = BoundedSlidingWindowRateLimiter(
                        enabled=False,
                        window_seconds=60,
                        ip_max_requests=100,
                        user_max_requests=100,
                        auth_ip_max_requests=100,
                        auth_email_max_requests=100,
                    )
                    main.app.dependency_overrides[routes.get_settings] = _const_dep(settings)
                    main.app.dependency_overrides[routes.get_rate_limiter] = _const_dep(limiter)
                    main.app.dependency_overrides[auth_routes.get_auth_repository] = _const_dep(
                        auth_repo
                    )
                    main.app.dependency_overrides[sync_settled_routes.get_sync_repo] = _const_dep(
                        settled_repo
                    )
                    main.app.dependency_overrides[sync_state_routes.get_state_repo] = _const_dep(
                        state_repo
                    )

                    uid = await _create_pg_user(auth_repo, f"state-{mode}@example.com")
                    await _seed_settled_epoch_and_record(
                        settled_repo, uid, epoch_id=e1, record_id=r1, settings=settings
                    )
                    tok = mint_access_token(
                        settings,
                        user_id=uid,
                        auth_time=int(datetime.now(timezone.utc).timestamp()),
                    )
                    hdrs = {"Authorization": f"Bearer {tok}"}

                    transport = httpx.ASGITransport(app=main.app)
                    async with httpx.AsyncClient(transport=transport, base_url="http://testserver") as client:
                        # 1) Full Swift ChartIndicatorConfig PUT + GET readback over HTTP -> PG
                        s_put = await client.put(
                            "/sync/state/settings",
                            headers=hdrs,
                            json={"expectedVersion": 0, "payload": fx["validSettingsPayload"]},
                        )
                        assert s_put.status_code == 200
                        assert s_put.json()["version"] == 1
                        s_pull = await client.get("/sync/state?since_state_seq=0&limit=10", headers=hdrs)
                        assert s_pull.status_code == 200
                        pulled_settings_payload = s_pull.json()["settings"]["payload"]
                        assert pulled_settings_payload == s_put.json()["payload"]
                        expected_settings = fx["validSettingsPayload"]
                        for scalar_key in (
                            "commissionRate",
                            "minCommissionEnabled",
                            "displayMode",
                            "initialCapital",
                            "candleGlyphStyle",
                            "subChartBarStyle",
                            "chartSkin",
                            "copySanitizationMode",
                        ):
                            assert pulled_settings_payload[scalar_key] == expected_settings[scalar_key]
                        for raw_key in (
                            "drawingGlobalDefaultsRaw",
                            "chartIndicatorConfigRaw",
                            "periodPaneConfigRaw",
                            "unknownFieldsRaw",
                        ):
                            assert json.loads(pulled_settings_payload[raw_key]) == json.loads(expected_settings[raw_key])
                        cfg_pulled = json.loads(pulled_settings_payload["chartIndicatorConfigRaw"])
                        assert len(cfg_pulled["main"]["maLines"]) == 6
                        assert len(cfg_pulled["subChartParams"]) == 22

                        # 2) Boundary test on review_archive: exact 524288 PUT/GET/409/413 over HTTP against real PG
                        base = dict(fx["validReviewArchivePayload"])
                        base["saved"] = dict(base["saved"])
                        base["saved"]["unknownTopLevel"] = [{"key": "pad", "rawValue": '""'}]
                        req_probe = parse_review_archive_put_request(
                            json.dumps({"expectedVersion": 0, "payload": base}).encode("utf-8")
                        )
                        _, base_bytes = canonical_json_bytes_text(
                            canonical_review_archive_payload_to_dict(req_probe.payload)
                        )
                        pad_str = "a" * (524288 - base_bytes)
                        base["saved"]["unknownTopLevel"] = [{"key": "pad", "rawValue": json.dumps(pad_str)}]
                        put_ok = await client.put(
                            f"/sync/state/review-archives/{r1}",
                            headers=hdrs,
                            json={"expectedVersion": 0, "payload": base},
                        )
                        assert put_ok.status_code == 200
                        ok_body = put_ok.json()
                        assert ok_body["version"] == 1
                        assert ok_body["payload"]["working"]["unknownTopLevel"][0]["key"] == r"\u0066utureKey"
                        assert "futureExperimentalTool" in ok_body["payload"]["working"]["lossyRaw"]

                        # 3) HTTP GET /sync/state readback from PG JSONB preserves exact 524,288 bytes
                        pulled = await client.get(
                            "/sync/state?since_state_seq=0&limit=10&namespaces=review_archives",
                            headers=hdrs,
                        )
                        assert pulled.status_code == 200
                        pulled_body = pulled.json()
                        assert len(pulled_body["reviewArchives"]) == 1
                        pulled_arch = pulled_body["reviewArchives"][0]
                        assert pulled_arch["version"] == 1
                        _, pulled_bytes = canonical_json_bytes_text(pulled_arch["payload"])
                        assert pulled_bytes == 524_288
                        assert pulled_arch["payload"] == ok_body["payload"]

                        # 4) Stale HTTP PUT -> FastAPI 409 serializer returns exact 524,288-byte current snapshot
                        resp_409 = await client.put(
                            f"/sync/state/review-archives/{r1}",
                            headers=hdrs,
                            json={"expectedVersion": 0, "payload": base},
                        )
                        assert resp_409.status_code == 409
                        body_409 = resp_409.json()
                        assert body_409["error"] == "version_conflict"
                        assert body_409["currentVersion"] == 1
                        assert body_409["current"]["payload"] == ok_body["payload"]
                        _, conflict_bytes = canonical_json_bytes_text(body_409["current"]["payload"])
                        assert conflict_bytes == 524_288

                        before_413_row = await role_pool.fetchrow(
                            "SELECT * FROM public.sync_review_archives WHERE user_id = $1 AND archive_id = $2",
                            uid,
                            r1,
                        )
                        before_413_user = await role_pool.fetchrow(
                            "SELECT sync_payload_bytes, sync_live_review_archives, sync_total_review_archives, state_seq_watermark FROM public.users WHERE user_id = $1",
                            uid,
                        )
                        before_413_seq = await role_pool.fetchrow(
                            "SELECT last_value, is_called FROM public.sync_state_seq"
                        )

                        # 5) Exact 524,289-byte HTTP PUT -> 413 payload_too_large with zero row/counter/sequence mutation
                        base["saved"]["unknownTopLevel"] = [{"key": "pad", "rawValue": json.dumps(pad_str + "b")}]
                        resp_413 = await client.put(
                            f"/sync/state/review-archives/{r1}",
                            headers=hdrs,
                            json={"expectedVersion": 1, "payload": base},
                        )
                        assert resp_413.status_code == 413
                        assert resp_413.json()["error"] == "payload_too_large"

                        after_413_row = await role_pool.fetchrow(
                            "SELECT * FROM public.sync_review_archives WHERE user_id = $1 AND archive_id = $2",
                            uid,
                            r1,
                        )
                        after_413_user = await role_pool.fetchrow(
                            "SELECT sync_payload_bytes, sync_live_review_archives, sync_total_review_archives, state_seq_watermark FROM public.users WHERE user_id = $1",
                            uid,
                        )
                        after_413_seq = await role_pool.fetchrow(
                            "SELECT last_value, is_called FROM public.sync_state_seq"
                        )
                        assert dict(after_413_row) == dict(before_413_row)
                        assert dict(after_413_user) == dict(before_413_user)
                        assert dict(after_413_seq) == dict(before_413_seq)

                        # 6) Untrimmed pending trainingSetFilename -> 422 before PG write/sequence alloc
                        before_ws_pending = await role_pool.fetch(
                            "SELECT slot, version, payload FROM public.sync_pending_states WHERE user_id = $1",
                            uid,
                        )
                        before_ws_user = await role_pool.fetchrow(
                            "SELECT sync_payload_bytes, sync_live_review_archives, "
                            "sync_total_review_archives, state_seq_watermark "
                            "FROM public.users WHERE user_id = $1",
                            uid,
                        )
                        before_ws_seq = await role_pool.fetchrow(
                            "SELECT last_value, is_called FROM public.sync_state_seq"
                        )
                        for slot_name, bad_name, fx_key in (
                            ("pending_training", " train.zip", "validPendingTrainingPayload"),
                            ("pending_replay", "train.zip ", "validPendingReplayPayload"),
                        ):
                            bad_payload = {**fx[fx_key], "trainingSetFilename": bad_name}
                            if slot_name == "pending_replay":
                                bad_payload["recordClientId"] = r1
                            resp_ws = await client.put(
                                f"/sync/state/pending/{slot_name}",
                                headers=hdrs,
                                json={"expectedVersion": 0, "payload": bad_payload},
                            )
                            assert resp_ws.status_code == 422
                            assert resp_ws.json()["error"] == "validation_error"
                        after_ws_pending = await role_pool.fetch(
                            "SELECT slot, version, payload FROM public.sync_pending_states WHERE user_id = $1",
                            uid,
                        )
                        after_ws_user = await role_pool.fetchrow(
                            "SELECT sync_payload_bytes, sync_live_review_archives, "
                            "sync_total_review_archives, state_seq_watermark "
                            "FROM public.users WHERE user_id = $1",
                            uid,
                        )
                        after_ws_seq = await role_pool.fetchrow(
                            "SELECT last_value, is_called FROM public.sync_state_seq"
                        )
                        assert after_ws_pending == before_ws_pending
                        assert dict(after_ws_user) == dict(before_ws_user)
                        assert dict(after_ws_seq) == dict(before_ws_seq)
                finally:
                    main.app.dependency_overrides.clear()
                    main.app.dependency_overrides.update(orig_overrides)
                    await role_pool.close()
                    await adm_conn.close()

    asyncio.run(scenario())


def test_pg_state_02_concurrent_put_optimistic_lock_409_and_quota_atomicity() -> None:
    """Verify two concurrent PG writers racing expectedVersion produce exactly 1 success + 1 409 latest snapshot."""

    async def scenario() -> None:
        settings = _make_settings()
        fx = _load_state_fixture()
        async with _temp_pg_db(setup_mode="fresh") as (_admin_dsn, role_dsn, _role_name):
            role_pool = await asyncpg.create_pool(role_dsn, min_size=2, max_size=6)
            try:
                auth_repo = AsyncpgAuthRepository(role_pool)
                state_repo = AsyncpgSyncStateRepository(role_pool)
                uid = await _create_pg_user(auth_repo, "race@example.com")

                req_a = parse_settings_put_request(
                    json.dumps(
                        {
                            "expectedVersion": 0,
                            "payload": {**fx["validSettingsPayload"], "commissionRate": 0.0003},
                        }
                    ).encode("utf-8")
                )
                req_b = parse_settings_put_request(
                    json.dumps(
                        {
                            "expectedVersion": 0,
                            "payload": {**fx["validSettingsPayload"], "commissionRate": 0.0004},
                        }
                    ).encode("utf-8")
                )

                results = await asyncio.gather(
                    state_repo.put_settings(uid, req_a, settings=settings),
                    state_repo.put_settings(uid, req_b, settings=settings),
                    return_exceptions=True,
                )
                ok_res = [r for r in results if not isinstance(r, BaseException)]
                err_res = [r for r in results if isinstance(r, SyncError)]
                assert len(ok_res) == 1
                assert len(err_res) == 1
                winner = ok_res[0]
                loser = err_res[0]
                assert loser.status_code == 409
                assert loser.code == "version_conflict"
                assert loser.extra is not None
                assert loser.extra["currentVersion"] == winner.version == 1
                assert loser.extra["current"]["stateSeq"] == winner.stateSeq
                assert loser.extra["current"]["payload"] == winner.payload

                # Quota exceeded must not advance state_seq or change payload
                tight = _make_settings(sync_max_payload_bytes=50)
                pre_wm = await role_pool.fetchval(
                    "SELECT state_seq_watermark FROM public.users WHERE user_id = $1", uid
                )
                pre_seq = await role_pool.fetchval("SELECT last_value FROM public.sync_state_seq")
                with pytest.raises(SyncError) as exc_q:
                    await state_repo.put_settings(
                        uid,
                        parse_settings_put_request(
                            json.dumps(
                                {
                                    "expectedVersion": 1,
                                    "payload": {
                                        **fx["validSettingsPayload"],
                                        "commissionRate": 0.000512345,
                                    },
                                }
                            ).encode("utf-8")
                        ),
                        settings=tight,
                    )
                assert exc_q.value.status_code == 409
                assert exc_q.value.code == "sync_quota_exceeded"
                assert (
                    await role_pool.fetchval(
                        "SELECT state_seq_watermark FROM public.users WHERE user_id = $1", uid
                    )
                    == pre_wm
                )
                assert await role_pool.fetchval("SELECT last_value FROM public.sync_state_seq") == pre_seq
            finally:
                await role_pool.close()

    asyncio.run(scenario())


def test_pg_state_03_a_to_b_cascade_clears_all_3_columns_and_preserves_other_tenant() -> None:
    """Verify A-path epoch_reset_empty & epoch_delete cascade B-path in same PG transaction without leaking across tenants."""

    async def scenario() -> None:
        settings = _make_settings()
        fx = _load_state_fixture()
        s_fx = _load_settled_fixture()
        ep1 = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
        ep2 = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
        r2 = "22222222-2222-4222-8222-222222222222"

        async with _temp_pg_db(setup_mode="migrated") as (_admin_dsn, role_dsn, _role_name):
            role_pool = await asyncpg.create_pool(role_dsn, min_size=1, max_size=4)
            try:
                auth_repo = AsyncpgAuthRepository(role_pool)
                settled_repo = AsyncpgSyncSettledRepository(role_pool)
                state_repo = AsyncpgSyncStateRepository(role_pool)
                u1 = await _create_pg_user(auth_repo, "tenant1@example.com")
                u2 = await _create_pg_user(auth_repo, "tenant2@example.com")

                # 1. Seed u1 active ep1 + pending_training -> epoch_reset_empty clears all 3 nullable cols
                await settled_repo.push_ops(
                    u1,
                    parse_push_request(
                        {
                            "ops": [
                                {
                                    "kind": "epoch_create",
                                    "payloadVersion": 1,
                                    "epoch_id": ep1,
                                    "payload": s_fx["validActiveEpoch"],
                                }
                            ]
                        },
                        max_ops_per_push=settings.sync_max_ops_per_push,
                    ),
                    settings=settings,
                )
                await state_repo.put_pending_state(
                    u1,
                    "pending_training",
                    parse_pending_put_request(
                        "pending_training",
                        json.dumps({"expectedVersion": 0, "payload": fx["validPendingTrainingPayload"]}).encode(
                            "utf-8"
                        ),
                    ),
                    settings=settings,
                )
                await settled_repo.push_ops(
                    u1,
                    parse_push_request(
                        {
                            "ops": [
                                {
                                    "kind": "epoch_reset_empty",
                                    "payloadVersion": 1,
                                    "epoch_id": ep1,
                                    "base_epoch_version": 1,
                                    "started_at": 1730000099000,
                                    "initial_capital": 120000.0,
                                    "custom_name": "Reset",
                                    "note": None,
                                }
                            ]
                        },
                        max_ops_per_push=settings.sync_max_ops_per_push,
                    ),
                    settings=settings,
                )
                row_pt = await role_pool.fetchrow(
                    """
                    SELECT version, state_seq, payload, training_set_filename,
                           training_set_schema_version, payload_bytes
                      FROM public.sync_pending_states
                     WHERE user_id = $1 AND slot = 'pending_training'
                    """,
                    u1,
                )
                assert int(row_pt["version"]) == 2
                assert int(row_pt["payload_bytes"]) == 0
                assert row_pt["payload"] is None
                assert row_pt["training_set_filename"] is None
                assert row_pt["training_set_schema_version"] is None

                # 2. Seed ep2 + r2 on both u1 (via rollover from ep1) and u2 (direct epoch_create)
                await settled_repo.push_ops(
                    u1,
                    parse_push_request(
                        {
                            "ops": [
                                {
                                    "kind": "epoch_rollover",
                                    "payloadVersion": 1,
                                    "retire_epoch_id": ep1,
                                    "base_epoch_version": 2,
                                    "ended_at": 1730000200000,
                                    "new_epoch_id": ep2,
                                    "new_payload": {
                                        **s_fx["validActiveEpoch"],
                                        "epochNumber": 2,
                                        "startedAt": 1730000200000,
                                    },
                                }
                            ]
                        },
                        max_ops_per_push=settings.sync_max_ops_per_push,
                    ),
                    settings=settings,
                )
                await _seed_settled_epoch_and_record(
                    settled_repo,
                    u1,
                    epoch_id=ep2,
                    record_id=r2,
                    settings=settings,
                    create_epoch=False,
                    epoch_revision=1,
                )
                await _seed_settled_epoch_and_record(
                    settled_repo,
                    u2,
                    epoch_id=ep2,
                    record_id=r2,
                    settings=settings,
                    create_epoch=True,
                )

                await state_repo.put_review_archive(
                    u1,
                    r2,
                    parse_review_archive_put_request(
                        json.dumps({"expectedVersion": 0, "payload": fx["validReviewArchivePayload"]}).encode("utf-8")
                    ),
                    settings=settings,
                )
                await state_repo.put_pending_state(
                    u1,
                    "pending_replay",
                    parse_pending_put_request(
                        "pending_replay",
                        json.dumps(
                            {
                                "expectedVersion": 0,
                                "payload": {**fx["validPendingReplayPayload"], "recordClientId": r2},
                            }
                        ).encode("utf-8"),
                    ),
                    settings=settings,
                )
                await state_repo.put_review_archive(
                    u2,
                    r2,
                    parse_review_archive_put_request(
                        json.dumps({"expectedVersion": 0, "payload": fx["validReviewArchivePayload"]}).encode("utf-8")
                    ),
                    settings=settings,
                )

                # Retire ep2 on u1 then delete ep2 -> cascades u1 B archive + pending_replay, preserves u2!
                ep3 = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
                await settled_repo.push_ops(
                    u1,
                    parse_push_request(
                        {
                            "ops": [
                                {
                                    "kind": "epoch_rollover",
                                    "payloadVersion": 1,
                                    "retire_epoch_id": ep2,
                                    "base_epoch_version": 1,
                                    "ended_at": 1730000500000,
                                    "new_epoch_id": ep3,
                                    "new_payload": {
                                        **s_fx["validActiveEpoch"],
                                        "epochNumber": 3,
                                        "startedAt": 1730000500000,
                                    },
                                },
                                {
                                    "kind": "epoch_delete",
                                    "payloadVersion": 1,
                                    "epoch_id": ep2,
                                    "base_epoch_version": 2,
                                },
                            ]
                        },
                        max_ops_per_push=settings.sync_max_ops_per_push,
                    ),
                    settings=settings,
                )

                assert (
                    await role_pool.fetchval(
                        "SELECT count(*) FROM public.sync_review_archives WHERE user_id = $1", u1
                    )
                    == 0
                )
                u1_counters = await role_pool.fetchrow(
                    """
                    SELECT sync_live_review_archives, sync_total_review_archives, sync_payload_bytes
                      FROM public.users WHERE user_id = $1
                    """,
                    u1,
                )
                assert int(u1_counters["sync_live_review_archives"]) == 0
                assert int(u1_counters["sync_total_review_archives"]) == 0

                u1_replay = await role_pool.fetchrow(
                    """
                    SELECT payload, training_set_filename, training_set_schema_version, payload_bytes
                      FROM public.sync_pending_states WHERE user_id = $1 AND slot = 'pending_replay'
                    """,
                    u1,
                )
                assert u1_replay["payload"] is None
                assert u1_replay["training_set_filename"] is None
                assert u1_replay["training_set_schema_version"] is None
                assert int(u1_replay["payload_bytes"]) == 0

                # u2 MUST remain completely intact
                assert (
                    await role_pool.fetchval(
                        "SELECT count(*) FROM public.sync_review_archives WHERE user_id = $1 AND deleted_at IS NULL",
                        u2,
                    )
                    == 1
                )
            finally:
                await role_pool.close()

    asyncio.run(scenario())


def test_pg_state_04_http_cross_stream_watermark_and_account_delete_zero_residual() -> None:
    """End-to-end FastAPI Asyncpg test for cross-stream pull, 422 before 409, snapshot_expired, and account delete."""

    async def scenario() -> None:
        settings = _make_settings(rate_limit_enabled=False)
        fx = _load_state_fixture()
        ep1 = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
        r1 = "11111111-1111-4111-8111-111111111111"

        async with _temp_pg_db(setup_mode="fresh") as (_admin_dsn, role_dsn, _role_name):
            role_pool = await asyncpg.create_pool(role_dsn, min_size=1, max_size=4)
            orig_overrides = dict(main.app.dependency_overrides)
            try:
                auth_repo = AsyncpgAuthRepository(role_pool)
                settled_repo = AsyncpgSyncSettledRepository(role_pool)
                state_repo = AsyncpgSyncStateRepository(role_pool)
                limiter = BoundedSlidingWindowRateLimiter(
                    enabled=False,
                    window_seconds=60,
                    ip_max_requests=100,
                    user_max_requests=100,
                    auth_ip_max_requests=100,
                    auth_email_max_requests=100,
                )
                main.app.dependency_overrides[routes.get_settings] = lambda: settings
                main.app.dependency_overrides[routes.get_rate_limiter] = lambda: limiter
                main.app.dependency_overrides[auth_routes.get_auth_repository] = lambda: auth_repo
                main.app.dependency_overrides[sync_settled_routes.get_sync_repo] = lambda: settled_repo
                main.app.dependency_overrides[sync_state_routes.get_state_repo] = lambda: state_repo

                uid = await _create_pg_user(auth_repo, "http-b4@example.com")
                tok = mint_access_token(
                    settings,
                    user_id=uid,
                    auth_time=int(datetime.now(timezone.utc).timestamp()),
                )
                hdrs = {"Authorization": f"Bearer {tok}"}

                transport = httpx.ASGITransport(app=main.app)
                async with httpx.AsyncClient(transport=transport, base_url="http://testserver") as client:
                    await _seed_settled_epoch_and_record(
                        settled_repo, uid, epoch_id=ep1, record_id=r1, settings=settings
                    )
                    assert (
                        await client.put(
                            "/sync/state/settings",
                            headers=hdrs,
                            json={"expectedVersion": 0, "payload": fx["validSettingsPayload"]},
                        )
                    ).status_code == 200
                    assert (
                        await client.put(
                            "/sync/state/pending/pending_training",
                            headers=hdrs,
                            json={"expectedVersion": 0, "payload": fx["validPendingTrainingPayload"]},
                        )
                    ).status_code == 200
                    assert (
                        await client.put(
                            f"/sync/state/review-archives/{r1}",
                            headers=hdrs,
                            json={"expectedVersion": 0, "payload": fx["validReviewArchivePayload"]},
                        )
                    ).status_code == 200

                    # Page 1 (limit=2) -> settings + pending_training
                    p1 = await client.get("/sync/state?since_state_seq=0&limit=2", headers=hdrs)
                    assert p1.status_code == 200
                    d1 = p1.json()
                    assert d1["hasMore"] is True and d1["settings"] is not None and len(d1["pendingStates"]) == 1
                    cur1 = d1["nextCursor"]

                    # Page 2 succeeds cleanly when watermarks match
                    p2 = await client.get(
                        "/sync/state",
                        params={"since_state_seq": 0, "limit": 2, "cursor": cur1},
                        headers=hdrs,
                    )
                    assert p2.status_code == 200
                    d2 = p2.json()
                    assert d2["hasMore"] is False and len(d2["reviewArchives"]) == 1
                    assert d2["commitStateSeq"] == d2["latestStateSeq"]

                    # Concurrent A write during cursor pagination -> 409 snapshot_expired
                    await settled_repo.push_ops(
                        uid,
                        parse_push_request(
                            {
                                "ops": [
                                    {
                                        "kind": "epoch_update",
                                        "payloadVersion": 1,
                                        "epoch_id": ep1,
                                        "base_epoch_version": 1,
                                        "custom_name": "Changed",
                                        "note": None,
                                    }
                                ]
                            },
                            max_ops_per_push=settings.sync_max_ops_per_push,
                        ),
                        settings=settings,
                    )
                    p2_exp = await client.get(
                        "/sync/state",
                        params={"since_state_seq": 0, "limit": 2, "cursor": cur1},
                        headers=hdrs,
                    )
                    assert p2_exp.status_code == 409
                    assert p2_exp.json()["error"] == "snapshot_expired"

                    # Deterministic concurrent commit INSIDE page-1 REPEATABLE READ window (after users watermark read, before row SELECTs)
                    race_fired = {"done": False}

                    async def _commit_concurrent_write_mid_page1() -> None:
                        await state_repo.put_settings(
                            uid,
                            parse_settings_put_request(
                                json.dumps(
                                    {
                                        "expectedVersion": 1,
                                        "payload": {**fx["validSettingsPayload"], "commissionRate": 0.00077},
                                    }
                                ).encode("utf-8")
                            ),
                            settings=settings,
                        )
                        await settled_repo.push_ops(
                            uid,
                            parse_push_request(
                                {
                                    "ops": [
                                        {
                                            "kind": "epoch_update",
                                            "payloadVersion": 1,
                                            "epoch_id": ep1,
                                            "base_epoch_version": 2,
                                            "custom_name": "MidPage1",
                                            "note": None,
                                        }
                                    ]
                                },
                                max_ops_per_push=settings.sync_max_ops_per_push,
                            ),
                            settings=settings,
                        )
                        race_fired["done"] = True

                    class _RaceConn:
                        def __init__(self, inner: asyncpg.Connection) -> None:
                            self._inner = inner

                        def __getattr__(self, name: str) -> Any:
                            return getattr(self._inner, name)

                        async def fetchrow(self, query: str, *args: Any, **kwargs: Any) -> Any:
                            row = await self._inner.fetchrow(query, *args, **kwargs)
                            if (
                                "settled_seq_watermark, state_seq_watermark" in query
                                and not race_fired["done"]
                            ):
                                await _commit_concurrent_write_mid_page1()
                            return row

                    class _RaceAcq:
                        def __init__(self, inner_acq: Any) -> None:
                            self._inner_acq = inner_acq

                        async def __aenter__(self) -> _RaceConn:
                            conn = await self._inner_acq.__aenter__()
                            return _RaceConn(conn)

                        async def __aexit__(self, *args: Any) -> Any:
                            return await self._inner_acq.__aexit__(*args)

                    class _RacePool:
                        def __init__(self, inner_pool: Any) -> None:
                            self._inner_pool = inner_pool

                        def __getattr__(self, name: str) -> Any:
                            return getattr(self._inner_pool, name)

                        def acquire(self) -> _RaceAcq:
                            return _RaceAcq(self._inner_pool.acquire())

                    raced_repo = AsyncpgSyncStateRepository(_RacePool(role_pool))
                    main.app.dependency_overrides[sync_state_routes.get_state_repo] = lambda: raced_repo
                    race_p1 = await client.get("/sync/state?since_state_seq=0&limit=2", headers=hdrs)
                    assert race_p1.status_code == 200
                    assert race_fired["done"] is True
                    rd1 = race_p1.json()
                    # REPEATABLE READ froze page 1 at pre-race watermarks and pre-race commissionRate (0.00025)!
                    assert rd1["settings"]["payload"]["commissionRate"] == 0.00025
                    assert rd1["hasMore"] is True
                    race_cur = rd1["nextCursor"]

                    # Resuming with page-1 cursor sees post-race committed watermarks -> 409 snapshot_expired
                    main.app.dependency_overrides[sync_state_routes.get_state_repo] = lambda: state_repo
                    race_p2 = await client.get(
                        "/sync/state",
                        params={"since_state_seq": 0, "limit": 2, "cursor": race_cur},
                        headers=hdrs,
                    )
                    assert race_p2.status_code == 409
                    assert race_p2.json()["error"] == "snapshot_expired"
                    assert race_p2.json()["settledSeqWatermark"] > rd1["settledSeqWatermark"]
                    assert race_p2.json()["stateSeqWatermark"] > rd1["snapshotMaxStateSeq"]

                    # 422 invalid/non-ASCII cursor precedence over 409 snapshot_expired
                    for bad_cur in ("bad", "中文.sig"):
                        bad_422 = await client.get(
                            "/sync/state",
                            params={"since_state_seq": 0, "limit": 2, "max_state_seq": 0, "cursor": bad_cur},
                            headers=hdrs,
                        )
                        assert bad_422.status_code == 422

                    # Account delete removes all rows across all 3 B tables
                    del_r = await client.delete(
                        "/auth/account",
                        headers={**hdrs, "X-Confirm-Account-Deletion": "DELETE"},
                    )
                    assert del_r.status_code == 204
                    for tbl in ("sync_user_settings", "sync_review_archives", "sync_pending_states"):
                        assert (
                            await role_pool.fetchval(
                                f"SELECT count(*) FROM public.{tbl} WHERE user_id = $1", uid
                            )
                            == 0
                        )
            finally:
                main.app.dependency_overrides.clear()
                main.app.dependency_overrides.update(orig_overrides)
                await role_pool.close()

    asyncio.run(scenario())
