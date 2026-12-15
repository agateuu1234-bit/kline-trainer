from __future__ import annotations

from datetime import datetime, timezone
import json
from pathlib import Path

import pytest

from app.auth_repo import InMemoryAuthRepository
from app.config import load_settings_from_env
from app.sync_settled_models import SyncError, parse_push_request
from app.sync_settled_repo import InMemorySyncSettledRepository
from app.sync_state_models import (
    parse_pending_put_request,
    parse_review_archive_put_request,
    parse_settings_put_request,
)
from app.sync_state_repo import InMemorySyncStateRepository

FIXTURE_SETTLED = Path(__file__).parent / "fixtures" / "sync_settled_v1.json"
FIXTURE_STATE = Path(__file__).parent / "fixtures" / "sync_state_v1.json"


def _load_settled_fx() -> dict:
    return json.loads(FIXTURE_SETTLED.read_text(encoding="utf-8"))


def _load_state_fx() -> dict:
    return json.loads(FIXTURE_STATE.read_text(encoding="utf-8"))


def _settings(**overrides):
    base = load_settings_from_env(
        {
            "AUTH_MODE": "legacy_compat",
            "LEGACY_COMPAT_ACKNOWLEDGED": "true",
        }
    )
    if not overrides:
        return base
    import dataclasses

    return dataclasses.replace(base, **overrides)


async def _seed_user(auth_repo: InMemoryAuthRepository, email: str = "u1@example.com") -> str:
    now = datetime.now(timezone.utc)
    user, _, _, _ = await auth_repo.create_user_with_refresh_session(
        email=email,
        password_hash="scrypt$dummy",
        display_name="Tester",
        now=now,
        refresh_ttl_seconds=3600,
    )
    return user.user_id


async def _seed_epoch_and_record(
    settled_repo: InMemorySyncSettledRepository,
    user_id: str,
    *,
    epoch_id: str = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
    record_id: str = "11111111-1111-4111-8111-111111111111",
    create_epoch: bool = True,
    settings,
):
    fx = _load_settled_fx()
    epoch_payload = dict(fx["validActiveEpoch"])
    if create_epoch:
        ep_req = parse_push_request(
            {
                "ops": [
                    {
                        "kind": "epoch_create",
                        "payloadVersion": 1,
                        "epoch_id": epoch_id,
                        "payload": epoch_payload,
                    }
                ]
            },
            max_ops_per_push=settings.sync_max_ops_per_push,
        )
        await settled_repo.push_ops(user_id, ep_req, settings=settings)

    rec_base = dict(fx["negativeDrawdownRecord"])
    rec_payload = {**rec_base["record"], "epochId": epoch_id}
    ops_items = [
        {
            **item,
            "op_id": f"{item['op_id'][:8]}{epoch_id[8:]}" if epoch_id != "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa" else item["op_id"],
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
                    "epoch_revision": 1,
                    "record": rec_payload,
                    "trade_operations": ops_items,
                }
            ]
        },
        max_ops_per_push=settings.sync_max_ops_per_push,
    )
    await settled_repo.push_ops(user_id, rec_req, settings=settings)


@pytest.mark.anyio
async def test_settings_optimistic_lock_and_quota():
    auth_repo = InMemoryAuthRepository()
    settled_repo = InMemorySyncSettledRepository(auth_repo=auth_repo)
    state_repo = InMemorySyncStateRepository(auth_repo=auth_repo, settled_repo=settled_repo)
    uid = await _seed_user(auth_repo)
    cfg = _settings()
    fx = _load_state_fx()

    # Absent with expectedVersion=1 -> 409 version_conflict (0, null)
    bad_req = parse_settings_put_request(
        json.dumps({"expectedVersion": 1, "payload": fx["validSettingsPayload"]}).encode("utf-8")
    )
    with pytest.raises(SyncError) as exc0:
        await state_repo.put_settings(uid, bad_req, settings=cfg)
    assert exc0.value.status_code == 409
    assert exc0.value.code == "version_conflict"
    assert exc0.value.extra == {"currentVersion": 0, "current": None}

    # Insert version=1
    req0 = parse_settings_put_request(
        json.dumps({"expectedVersion": 0, "payload": fx["validSettingsPayload"]}).encode("utf-8")
    )
    res1 = await state_repo.put_settings(uid, req0, settings=cfg)
    assert res1.version == 1
    assert res1.stateSeq == 1
    assert res1.changed is True
    assert res1.stateSeqWatermark == 1

    # Stale update -> 409 returning authoritative latest snapshot
    with pytest.raises(SyncError) as exc1:
        await state_repo.put_settings(uid, req0, settings=cfg)
    assert exc1.value.status_code == 409
    assert exc1.value.extra is not None
    assert exc1.value.extra["currentVersion"] == 1
    assert exc1.value.extra["current"]["stateSeq"] == 1

    # Quota exceeded leaves state untouched
    tight_cfg = _settings(sync_max_payload_bytes=50)
    up_req = parse_settings_put_request(
        json.dumps(
            {
                "expectedVersion": 1,
                "payload": {**fx["validSettingsPayload"], "commissionRate": 0.000512345},
            }
        ).encode("utf-8")
    )
    with pytest.raises(SyncError) as exc_q:
        await state_repo.put_settings(uid, up_req, settings=tight_cfg)
    assert exc_q.value.status_code == 409
    assert exc_q.value.code == "sync_quota_exceeded"
    assert state_repo.get_seq_counter() == 1


@pytest.mark.anyio
async def test_review_archive_transitions_settled_precedence_and_idempotent_clear():
    auth_repo = InMemoryAuthRepository()
    settled_repo = InMemorySyncSettledRepository(auth_repo=auth_repo)
    state_repo = InMemorySyncStateRepository(auth_repo=auth_repo, settled_repo=settled_repo)
    uid = await _seed_user(auth_repo)
    cfg = _settings()
    fx = _load_state_fx()
    rec_id = "11111111-1111-4111-8111-111111111111"
    ep_id = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"

    # Absent archive + missing settled record -> settled_record_not_found BEFORE version conflict
    live_req_bad_ver = parse_review_archive_put_request(
        json.dumps({"expectedVersion": 3, "payload": fx["validReviewArchivePayload"]}).encode("utf-8")
    )
    with pytest.raises(SyncError) as exc_missing:
        await state_repo.put_review_archive(uid, rec_id, live_req_bad_ver, settings=cfg)
    assert exc_missing.value.code == "settled_record_not_found"
    assert exc_missing.value.extra == {"currentVersion": 0, "current": None}

    # Clear absent archive -> no-op at version 0; 409 at expectedVersion > 0
    clear_0 = parse_review_archive_put_request(b'{"expectedVersion":0,"payload":null}')
    res_abs = await state_repo.put_review_archive(uid, rec_id, clear_0, settings=cfg)
    assert res_abs.version == 0 and res_abs.stateSeq is None and res_abs.changed is False

    clear_1 = parse_review_archive_put_request(b'{"expectedVersion":1,"payload":null}')
    with pytest.raises(SyncError) as exc_abs_v1:
        await state_repo.put_review_archive(uid, rec_id, clear_1, settings=cfg)
    assert exc_abs_v1.value.code == "version_conflict"

    # Seed settled epoch + record
    await _seed_epoch_and_record(settled_repo, uid, epoch_id=ep_id, record_id=rec_id, settings=cfg)

    # Create live archive
    live_0 = parse_review_archive_put_request(
        json.dumps({"expectedVersion": 0, "payload": fx["validReviewArchivePayload"]}).encode("utf-8")
    )
    a1 = await state_repo.put_review_archive(uid, rec_id, live_0, settings=cfg)
    assert a1.version == 1 and a1.stateSeq == 1 and a1.changed is True
    counters = settled_repo.get_user_counters(uid)
    assert counters.sync_live_review_archives == 1
    assert counters.sync_total_review_archives == 1

    # Clear live -> tombstoned (v=2)
    a2 = await state_repo.put_review_archive(uid, rec_id, clear_1, settings=cfg)
    assert a2.version == 2 and a2.deletedAt is not None and a2.changed is True
    assert state_repo.get_seq_counter() == 2
    counters = settled_repo.get_user_counters(uid)
    assert counters.sync_live_review_archives == 0
    assert counters.sync_total_review_archives == 1

    # Idempotent clear at v=2 AND v=1 burns ZERO state_seq
    for exp_v in (2, 1):
        retry_res = await state_repo.put_review_archive(
            uid,
            rec_id,
            parse_review_archive_put_request(json.dumps({"expectedVersion": exp_v, "payload": None}).encode("utf-8")),
            settings=cfg,
        )
        assert retry_res.version == 2 and retry_res.changed is False and retry_res.stateSeq == a2.stateSeq
        assert state_repo.get_seq_counter() == 2

    # Stale clear at expectedVersion=0 conflicts
    with pytest.raises(SyncError) as exc_tomb:
        await state_repo.put_review_archive(uid, rec_id, clear_0, settings=cfg)
    assert exc_tomb.value.code == "version_conflict"
    assert exc_tomb.value.extra["currentVersion"] == 2

    # Reactivate tombstoned -> live += 1, total stays 1
    live_v2 = parse_review_archive_put_request(
        json.dumps({"expectedVersion": 2, "payload": fx["validReviewArchivePayload"]}).encode("utf-8")
    )
    a3 = await state_repo.put_review_archive(uid, rec_id, live_v2, settings=cfg)
    assert a3.version == 3 and a3.deletedAt is None and a3.changed is True
    counters = settled_repo.get_user_counters(uid)
    assert counters.sync_live_review_archives == 1
    assert counters.sync_total_review_archives == 1


@pytest.mark.anyio
async def test_pending_states_preconditions_clear_and_pull_pagination():
    auth_repo = InMemoryAuthRepository()
    settled_repo = InMemorySyncSettledRepository(auth_repo=auth_repo)
    state_repo = InMemorySyncStateRepository(auth_repo=auth_repo, settled_repo=settled_repo)
    uid = await _seed_user(auth_repo)
    uid2 = await _seed_user(auth_repo, email="u2@example.com")
    cfg = _settings()
    fx = _load_state_fx()

    await _seed_epoch_and_record(settled_repo, uid, settings=cfg)
    # Write settings, archive, pending_training, pending_replay (4 state rows -> multi-page traversal)
    await state_repo.put_settings(
        uid,
        parse_settings_put_request(json.dumps({"expectedVersion": 0, "payload": fx["validSettingsPayload"]}).encode("utf-8")),
        settings=cfg,
    )
    await state_repo.put_pending_state(
        uid,
        "pending_training",
        parse_pending_put_request("pending_training", json.dumps({"expectedVersion": 0, "payload": fx["validPendingTrainingPayload"]}).encode("utf-8")),
        settings=cfg,
    )
    await state_repo.put_pending_state(
        uid,
        "pending_replay",
        parse_pending_put_request("pending_replay", json.dumps({"expectedVersion": 0, "payload": fx["validPendingReplayPayload"]}).encode("utf-8")),
        settings=cfg,
    )
    await state_repo.put_review_archive(
        uid,
        "11111111-1111-4111-8111-111111111111",
        parse_review_archive_put_request(json.dumps({"expectedVersion": 0, "payload": fx["validReviewArchivePayload"]}).encode("utf-8")),
        settings=cfg,
    )

    # Multi-page traversal with limit=1
    collected = []
    cursor = None
    while True:
        page = await state_repo.pull_state(
            uid,
            since_state_seq=0,
            limit=1,
            namespaces=("settings", "pending_states", "review_archives"),
            at_settled_seq=None,
            max_state_seq=None,
            cursor=cursor,
            settings=cfg,
        )
        if page.settings is not None:
            collected.append(("settings", page.settings.stateSeq))
        for p in page.pendingStates:
            collected.append((f"pending:{p.slot}", p.stateSeq))
        for a in page.reviewArchives:
            collected.append((f"archive:{a.archiveId}", a.stateSeq))
        if not page.hasMore:
            assert page.commitStateSeq == 4
            assert page.latestStateSeq == 4
            break
        assert page.commitStateSeq is None
        assert page.nextCursor is not None
        cursor = page.nextCursor

    assert [k for k, _ in collected] == [
        "settings",
        "pending:pending_training",
        "pending:pending_replay",
        "archive:11111111-1111-4111-8111-111111111111",
    ]

    # Cross-user cursor -> 422 before 409
    page1 = await state_repo.pull_state(
        uid,
        since_state_seq=0,
        limit=1,
        namespaces=("settings", "pending_states", "review_archives"),
        at_settled_seq=None,
        max_state_seq=None,
        cursor=None,
        settings=cfg,
    )
    with pytest.raises(SyncError) as exc_cu:
        await state_repo.pull_state(
            uid2,
            since_state_seq=0,
            limit=1,
            namespaces=("settings", "pending_states", "review_archives"),
            at_settled_seq=999,
            max_state_seq=0,
            cursor=page1.nextCursor,
            settings=cfg,
        )
    assert exc_cu.value.status_code == 422

    # Partial namespaces -> latestStateSeq global (4), commitStateSeq=None
    partial_page = await state_repo.pull_state(
        uid,
        since_state_seq=0,
        limit=10,
        namespaces=("settings",),
        at_settled_seq=None,
        max_state_seq=None,
        cursor=None,
        settings=cfg,
    )
    assert partial_page.latestStateSeq == 4
    assert partial_page.commitStateSeq is None

    # since_state_seq > watermark -> no rewind
    no_rewind = await state_repo.pull_state(
        uid,
        since_state_seq=10,
        limit=10,
        namespaces=("settings", "pending_states", "review_archives"),
        at_settled_seq=None,
        max_state_seq=None,
        cursor=None,
        settings=cfg,
    )
    assert no_rewind.commitStateSeq == 10
    assert no_rewind.latestStateSeq == 4


@pytest.mark.anyio
async def test_a_to_b_cascade_atomicity_and_account_delete():
    auth_repo = InMemoryAuthRepository()
    settled_repo = InMemorySyncSettledRepository(auth_repo=auth_repo)
    state_repo = InMemorySyncStateRepository(auth_repo=auth_repo, settled_repo=settled_repo)
    uid1 = await _seed_user(auth_repo, email="t1@example.com")
    uid2 = await _seed_user(auth_repo, email="t2@example.com")
    cfg = _settings()
    fx = _load_state_fx()
    settled_fx = _load_settled_fx()

    ep1 = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
    rec1 = "11111111-1111-4111-8111-111111111111"
    ep2 = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
    rec2 = "22222222-2222-4222-8222-222222222222"

    # Seed uid1 with active epoch + empty pending_training, plus uid2 with identical epoch/record IDs
    await settled_repo.push_ops(
        uid1,
        parse_push_request(
            {"ops": [{"kind": "epoch_create", "payloadVersion": 1, "epoch_id": ep1, "payload": settled_fx["validActiveEpoch"]}]},
            max_ops_per_push=cfg.sync_max_ops_per_push,
        ),
        settings=cfg,
    )
    await state_repo.put_pending_state(
        uid1,
        "pending_training",
        parse_pending_put_request("pending_training", json.dumps({"expectedVersion": 0, "payload": fx["validPendingTrainingPayload"]}).encode("utf-8")),
        settings=cfg,
    )
    # epoch_reset_empty clears matching live pending_training
    await settled_repo.push_ops(
        uid1,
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
            max_ops_per_push=cfg.sync_max_ops_per_push,
        ),
        settings=cfg,
    )
    pull_after_reset = await state_repo.pull_state(
        uid1,
        since_state_seq=0,
        limit=10,
        namespaces=("settings", "pending_states", "review_archives"),
        at_settled_seq=None,
        max_state_seq=None,
        cursor=None,
        settings=cfg,
    )
    assert len(pull_after_reset.pendingStates) == 1
    assert pull_after_reset.pendingStates[0].slot == "pending_training"
    assert pull_after_reset.pendingStates[0].payload is None
    assert pull_after_reset.pendingStates[0].trainingSetFilename is None
    assert pull_after_reset.pendingStates[0].trainingSetSchemaVersion is None
    assert pull_after_reset.pendingStates[0].version == 2

    # Rollover ep1 -> ep2 + rec2 on uid1; create ep2 + rec2 on uid2; retire uid1's ep2, add B-path archive+pending for both
    await settled_repo.push_ops(
        uid1,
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
                            **settled_fx["validActiveEpoch"],
                            "epochNumber": 2,
                            "startedAt": 1730000200000,
                        },
                    }
                ]
            },
            max_ops_per_push=cfg.sync_max_ops_per_push,
        ),
        settings=cfg,
    )
    await _seed_epoch_and_record(
        settled_repo, uid1, epoch_id=ep2, record_id=rec2, create_epoch=False, settings=cfg
    )
    await _seed_epoch_and_record(settled_repo, uid2, epoch_id=ep2, record_id=rec2, settings=cfg)
    await state_repo.put_review_archive(
        uid1, rec2, parse_review_archive_put_request(json.dumps({"expectedVersion": 0, "payload": fx["validReviewArchivePayload"]}).encode("utf-8")), settings=cfg
    )
    await state_repo.put_pending_state(
        uid1,
        "pending_replay",
        parse_pending_put_request(
            "pending_replay",
            json.dumps({"expectedVersion": 0, "payload": {**fx["validPendingReplayPayload"], "recordClientId": rec2}}).encode("utf-8"),
        ),
        settings=cfg,
    )
    await state_repo.put_review_archive(
        uid2, rec2, parse_review_archive_put_request(json.dumps({"expectedVersion": 0, "payload": fx["validReviewArchivePayload"]}).encode("utf-8")), settings=cfg
    )
    # Retire uid1 ep2 -> deleted failed batch test + succeeding delete
    await settled_repo.push_ops(
        uid1,
        parse_push_request(
            {
                "ops": [
                    {
                        "kind": "epoch_rollover",
                        "payloadVersion": 1,
                        "retire_epoch_id": ep2,
                        "base_epoch_version": 1,
                        "ended_at": 1730000500000,
                        "new_epoch_id": "cccccccc-cccc-4ccc-8ccc-cccccccccccc",
                        "new_payload": {
                            **settled_fx["validActiveEpoch"],
                            "epochNumber": 3,
                            "startedAt": 1730000500000,
                        },
                    }
                ]
            },
            max_ops_per_push=cfg.sync_max_ops_per_push,
        ),
        settings=cfg,
    )

    # Mid-batch failure after epoch_delete must roll back B mutations + counters atomically
    pre_counters = settled_repo.get_user_counters(uid1)
    with pytest.raises(SyncError):
        await settled_repo.push_ops(
            uid1,
            parse_push_request(
                {
                    "ops": [
                        {"kind": "epoch_delete", "payloadVersion": 1, "epoch_id": ep2, "base_epoch_version": 2},
                        {"kind": "epoch_delete", "payloadVersion": 1, "epoch_id": "dddddddd-dddd-4ddd-8ddd-dddddddddddd", "base_epoch_version": 1},
                    ]
                },
                max_ops_per_push=cfg.sync_max_ops_per_push,
            ),
            settings=cfg,
        )
    assert settled_repo.get_user_counters(uid1) == pre_counters

    # Actual delete on uid1 cascades uid1 B state cleanly while leaving uid2 intact
    await settled_repo.push_ops(
        uid1,
        parse_push_request(
            {"ops": [{"kind": "epoch_delete", "payloadVersion": 1, "epoch_id": ep2, "base_epoch_version": 2}]},
            max_ops_per_push=cfg.sync_max_ops_per_push,
        ),
        settings=cfg,
    )
    p1 = await state_repo.pull_state(
        uid1,
        since_state_seq=0,
        limit=10,
        namespaces=("settings", "pending_states", "review_archives"),
        at_settled_seq=None,
        max_state_seq=None,
        cursor=None,
        settings=cfg,
    )
    assert p1.reviewArchives == []
    assert any(x.slot == "pending_replay" and x.payload is None for x in p1.pendingStates)
    p2 = await state_repo.pull_state(
        uid2,
        since_state_seq=0,
        limit=10,
        namespaces=("settings", "pending_states", "review_archives"),
        at_settled_seq=None,
        max_state_seq=None,
        cursor=None,
        settings=cfg,
    )
    assert len(p2.reviewArchives) == 1 and p2.reviewArchives[0].payload is not None

    # Account deletion wipes B state
    await auth_repo.delete_user_account_and_enqueue_apple_revocations(
        user_id=uid2, now=datetime.now(timezone.utc)
    )
    assert not state_repo.has_any_rows_for_user(uid2)
