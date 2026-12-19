"""Unit tests for WP-B3 Cross-Device Sync A-Path models, UAX #29, repos, and HTTP routes."""
from __future__ import annotations

import asyncio
import json
from pathlib import Path
import sys
from typing import Any

import pytest

BACKEND_DIR = Path(__file__).resolve().parent.parent
if str(BACKEND_DIR) not in sys.path:
    sys.path.insert(0, str(BACKEND_DIR))

FIXTURE_PATH = BACKEND_DIR / "tests" / "fixtures" / "sync_settled_v1.json"


def _load_fixture() -> dict:
    return json.loads(FIXTURE_PATH.read_text(encoding="utf-8"))


def test_uax29_grapheme_clusters_match_unicode_16_and_swift():
    from app.uax29_grapheme import grapheme_clusters, grapheme_len

    fix = _load_fixture()
    for item in fix["uax29Vectors"]:
        assert grapheme_len(item["text"]) == item["expectedCount"], item
    # Tamil virama (U+0BCD) is InCB=Extend -> breaks before next consonant
    assert grapheme_len("क\u0BCDक") == 2
    # ZWNJ (U+200C) is GCB=Extend but InCB=None -> interrupts Indic conjunct
    assert grapheme_len("क\u094D\u200Cक") == 2
    # Halfwidth voiced sound mark U+FF9E is Unicode 16.0 GCB=Extend (not Other)
    assert grapheme_len("ｶﾞ") == 1

    # Official Unicode 16.0.0 GraphemeBreakTest.txt conformance vectors (all lines)
    uax_path = BACKEND_DIR / "tests" / "fixtures" / "uax29_grapheme_break_test_v16.txt"
    total_vectors = 0
    for raw in uax_path.read_text(encoding="utf-8").splitlines():
        data = raw.split("#", 1)[0].strip()
        if not data:
            continue
        total_vectors += 1
        expected: list[str] = []
        cur: list[int] = []
        text_cps: list[int] = []
        for tok in data.split()[1:]:
            if tok == "÷":
                if cur:
                    expected.append("".join(chr(x) for x in cur))
                    cur = []
            elif tok != "×":
                cp = int(tok, 16)
                cur.append(cp)
                text_cps.append(cp)
        assert grapheme_clusters("".join(chr(x) for x in text_cps)) == expected, raw
    assert total_vectors == 1093


def test_metadata_pipeline_trims_normalizes_newlines_and_enforces_limits():
    from app.sync_settled_models import SyncError, normalize_epoch_metadata_text

    assert normalize_epoch_metadata_text("  a\r\nb\rc  ", field_name="customName", max_graphemes=30, max_bytes=512) == "a\nb\nc"
    assert normalize_epoch_metadata_text(" \t\r\n\u3000 ", field_name="note", max_graphemes=120, max_bytes=2048) is None
    assert normalize_epoch_metadata_text("क्ष" * 30, field_name="customName", max_graphemes=30, max_bytes=512) == "क्ष" * 30
    assert normalize_epoch_metadata_text("ｶﾞ" * 30, field_name="customName", max_graphemes=30, max_bytes=512) == "ｶﾞ" * 30

    with pytest.raises(SyncError) as exc_len:
        normalize_epoch_metadata_text("क्ष" * 31, field_name="customName", max_graphemes=30, max_bytes=512)
    assert exc_len.value.status_code == 422

    with pytest.raises(SyncError) as exc_kana:
        normalize_epoch_metadata_text("ｶﾞ" * 31, field_name="customName", max_graphemes=30, max_bytes=512)
    assert exc_kana.value.status_code == 422

    # Multi-ZWJ family emoji: 21 graphemes (<= 30) yet 525 UTF-8 bytes (> 512)
    over_bytes = "👩\u200d👩\u200d👧\u200d👦" * 21
    assert len(over_bytes.encode("utf-8")) > 512
    with pytest.raises(SyncError) as exc_bytes:
        normalize_epoch_metadata_text(over_bytes, field_name="customName", max_graphemes=30, max_bytes=512)
    assert exc_bytes.value.status_code == 422

    for bad_ctrl in ("abc\x00def", "abc\x0bdef", "abc\x7fdef"):
        with pytest.raises(SyncError) as exc_ctrl:
            normalize_epoch_metadata_text(bad_ctrl, field_name="note", max_graphemes=120, max_bytes=2048)
        assert exc_ctrl.value.status_code == 422


def test_uuid_lowercase_bool_finiteness_and_jsonb_retyping():
    from app.sync_settled_models import (
        EpochCreateOp,
        SyncError,
        canonical_json_bytes,
        epoch_payload_to_canonical_dict,
        retype_epoch_payload_from_jsonb,
    )

    fix = _load_fixture()
    with pytest.raises(SyncError):
        EpochCreateOp.model_validate(
            {
                "kind": "epoch_create",
                "payloadVersion": 1,
                "epoch_id": "AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA",
                "payload": fix["validActiveEpoch"],
            }
        )

    # Reject bool for int/float & non-finite floats
    bad_epoch = dict(fix["validActiveEpoch"], revision=True)
    with pytest.raises(SyncError):
        EpochCreateOp.model_validate(
            {
                "kind": "epoch_create",
                "payloadVersion": 1,
                "epoch_id": "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
                "payload": bad_epoch,
            }
        )
    with pytest.raises(SyncError):
        EpochCreateOp.model_validate(
            {
                "kind": "epoch_create",
                "payloadVersion": 1,
                "epoch_id": "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
                "payload": dict(fix["validActiveEpoch"], initialCapital=float("inf")),
            }
        )

    # JSONB exponent float readback (int 100000000000000000000 -> float 1e20) preserves canonical bytes
    raw_in = dict(fix["exponentAndSignedZeroRoundtrip"]["epochPayloadFromJsonb"], initialCapital=1e20)
    op = EpochCreateOp.model_validate(
        {
            "kind": "epoch_create",
            "payloadVersion": 1,
            "epoch_id": "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
            "payload": raw_in,
        }
    )
    canon_in = epoch_payload_to_canonical_dict(op.payload)
    readback = retype_epoch_payload_from_jsonb(fix["exponentAndSignedZeroRoundtrip"]["epochPayloadFromJsonb"])
    assert type(readback["initialCapital"]) is float
    assert canonical_json_bytes(canon_in) == canonical_json_bytes(readback)

    # Signed zero normalization (-0.0 -> 0.0)
    readback_sz = retype_epoch_payload_from_jsonb(
        dict(fix["exponentAndSignedZeroRoundtrip"]["epochPayloadFromJsonb"], initialCapital=1e20)
    )
    assert type(readback_sz["initialCapital"]) is float
    neg_zero = retype_epoch_payload_from_jsonb(
        dict(fix["exponentAndSignedZeroRoundtrip"]["epochPayloadFromJsonb"], initialCapital=100.0)
    )
    assert neg_zero["initialCapital"] == 100.0


def test_epoch_update_requires_explicit_nullable_fields_and_record_fold_invariants():
    from app.sync_settled_models import (
        EpochItem,
        RecordCreateOp,
        SettledPullResponse,
        SyncError,
        canonical_json_bytes,
        retype_record_payload_from_jsonb,
        verify_record_and_fold,
    )

    from app.sync_settled_models import EpochUpdateOp

    # Omitting custom_name or note on epoch_update MUST fail 422
    with pytest.raises(SyncError) as exc_missing:
        EpochUpdateOp.model_validate(
            {
                "kind": "epoch_update",
                "payloadVersion": 1,
                "epoch_id": "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
                "base_epoch_version": 1,
                "custom_name": "ok",
            }
        )
    assert exc_missing.value.status_code == 422

    fix = _load_fixture()
    # Out-of-op_index chronological buy(op_index=1,tick=3) before sell(op_index=0,tick=12)
    neg = fix["negativeDrawdownRecord"]
    op_neg = RecordCreateOp.model_validate({"kind": "record_create", "payloadVersion": 1, **neg})
    next_cap = verify_record_and_fold(
        canonical_opening=100000.0,
        record=op_neg.record,
        trade_operations=op_neg.trade_operations,
        max_ops_per_record=2000,
    )
    assert next_cap == pytest.approx(100000.0 - 1009.0005, rel=0, abs=1e-9)
    # stampDuty -0.0 normalized to +0.0
    assert repr(op_neg.trade_operations[1].payload.stampDuty) == "0.0"

    # High notional where commission=2500.0 & minCommissionEnabled=True
    hi = fix["highNotionalMinCommRecord"]
    op_hi = RecordCreateOp.model_validate(
        {
            "kind": "record_create",
            "payloadVersion": 1,
            "record_id": hi["record_id"],
            "epoch_id": hi["epoch_id"],
            "epoch_revision": hi["epoch_revision"],
            "record": hi["record"],
            "trade_operations": hi["trade_operations"],
        }
    )
    assert verify_record_and_fold(
        canonical_opening=hi["openingCapital"],
        record=op_hi.record,
        trade_operations=op_hi.trade_operations,
        max_ops_per_record=2000,
    ) == 19990000.0

    # Low notional minCommissionEnabled=True rejects commission < 5.0
    bad_comm = json.loads(json.dumps(neg))
    bad_comm["trade_operations"][1]["payload"]["commission"] = 1.0
    bad_comm["trade_operations"][1]["payload"]["totalCost"] = 1001.0
    bad_op = RecordCreateOp.model_validate({"kind": "record_create", "payloadVersion": 1, **bad_comm})
    with pytest.raises(SyncError) as exc_comm:
        verify_record_and_fold(100000.0, bad_op.record, bad_op.trade_operations, max_ops_per_record=2000)
    assert exc_comm.value.status_code == 422

    # zero_opening_capital & capital_chain_conflict (409)
    with pytest.raises(SyncError) as exc_zero:
        verify_record_and_fold(0.0, op_neg.record, op_neg.trade_operations, max_ops_per_record=2000)
    assert exc_zero.value.status_code == 409 and exc_zero.value.code == "zero_opening_capital"

    with pytest.raises(SyncError) as exc_chain:
        verify_record_and_fold(99999.0, op_neg.record, op_neg.trade_operations, max_ops_per_record=2000)
    assert exc_chain.value.status_code == 409 and exc_chain.value.code == "capital_chain_conflict"

    # Consecutive large-loss binary64 transition 2^40 -> 1.99951171875
    loss = fix["consecutiveBinary64LargeLoss"]
    op_loss = RecordCreateOp.model_validate(
        {
            "kind": "record_create",
            "payloadVersion": 1,
            "record_id": "99999999-9999-4999-8999-999999999999",
            "epoch_id": "cccccccc-cccc-4ccc-8ccc-cccccccccccc",
            "epoch_revision": 1,
            "record": loss["record1"],
            "trade_operations": loss["ops1"],
        }
    )
    cap_after = verify_record_and_fold(loss["openingCapital"], op_loss.record, op_loss.trade_operations, max_ops_per_record=2000)
    assert cap_after == loss["expectedNextCapital"]

    # Float overflow in returnRate (tiny positive opening + large finite cash -> inf) yields 422
    tiny_op = json.loads(json.dumps(neg))
    tiny_op["record"]["totalCapital"] = 1e-308
    tiny_op["trade_operations"][1]["payload"]["price"] = 1e-311
    tiny_op["trade_operations"][1]["payload"]["commission"] = 0.0
    tiny_op["trade_operations"][1]["payload"]["totalCost"] = 1e-309
    tiny_op["trade_operations"][0]["payload"]["price"] = 1.0
    tiny_op["trade_operations"][0]["payload"]["commission"] = 0.0
    tiny_op["trade_operations"][0]["payload"]["stampDuty"] = 0.05
    tiny_op["trade_operations"][0]["payload"]["totalCost"] = 99.95
    tiny_op["record"]["feeSnapshot"] = {"commissionRate": 0.0, "minCommissionEnabled": False}
    tiny_op["record"]["profit"] = 99.95
    tiny_op["record"]["returnRate"] = 1e10
    parsed_tiny = RecordCreateOp.model_validate({"kind": "record_create", "payloadVersion": 1, **tiny_op})
    with pytest.raises(SyncError) as exc_ovf:
        verify_record_and_fold(1e-308, parsed_tiny.record, parsed_tiny.trade_operations, max_ops_per_record=2000)
    assert exc_ovf.value.status_code == 422

    # Signed zero / exponent float on JSONB record retype
    raw_rec = json.loads(json.dumps(neg["record"]))
    raw_rec["totalCapital"] = 100000
    raw_rec["profit"] = 0
    raw_rec["returnRate"] = -0.0
    raw_rec["maxDrawdown"] = -0.125
    retyped = retype_record_payload_from_jsonb(raw_rec)
    assert type(retyped["totalCapital"]) is float and repr(retyped["returnRate"]) == "0.0"
    assert canonical_json_bytes(retyped) > 0

    # Pull DTO schema check: payloadVersion ONLY on EpochItem/RecordItem/TradeOpItem
    empty_pull = SettledPullResponse(
        epochs=[],
        closure_epochs=[],
        records=[],
        trade_operations=[],
        deleted_identities=[],
        closure_deleted_identities=[],
        next_seq=0,
        settled_seq_watermark=0,
        has_more=False,
    ).model_dump()
    assert "payloadVersion" not in empty_pull
    assert "payloadVersion" in EpochItem.model_fields


def _make_settings(**overrides):
    from app.config import AppSettings

    kwargs = {"auth_jwt_secret": "test-jwt-secret-" + ("x" * 32)}
    kwargs.update(overrides)
    return AppSettings(**kwargs)


async def _create_test_user(auth_repo, email: str) -> str:
    from datetime import datetime, timezone

    user, _, _, _ = await auth_repo.create_user_with_refresh_session(
        email=email,
        password_hash="$2b$12$testtesttesttesttestteuQv5e2rB3n1k7pE8w9s0t1u2v3w4x5y",
        display_name="Tester",
        now=datetime.now(timezone.utc),
        refresh_ttl_seconds=3600,
    )
    return user.user_id


def test_inmemory_sync_lifecycle_retry_before_fold_reset_and_tombstones():
    asyncio.run(_test_inmemory_sync_lifecycle_retry_before_fold_reset_and_tombstones())


async def _test_inmemory_sync_lifecycle_retry_before_fold_reset_and_tombstones():
    from app.auth_repo import InMemoryAuthRepository
    from app.sync_settled_models import SyncError, parse_push_request
    from app.sync_settled_repo import InMemorySyncSettledRepository

    fix = _load_fixture()
    settings = _make_settings()
    auth_repo = InMemoryAuthRepository()
    sync_repo = InMemorySyncSettledRepository(auth_repo=auth_repo)
    uid = await _create_test_user(auth_repo, "sync-life@example.com")

    e1_id = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
    e2_id = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
    e3_id = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
    neg = fix["negativeDrawdownRecord"]
    op0_id = neg["trade_operations"][0]["op_id"]

    # 1. Create active epoch + update metadata + record_create + retry-before-fold + retry epoch_update AFTER record
    req1 = parse_push_request(
        {
            "ops": [
                {
                    "kind": "epoch_create",
                    "payloadVersion": 1,
                    "epoch_id": e1_id,
                    "payload": dict(fix["validActiveEpoch"], epochNumber=1, revision=1, initialCapital=100000.0),
                },
                {
                    "kind": "epoch_update",
                    "payloadVersion": 1,
                    "epoch_id": e1_id,
                    "base_epoch_version": 1,
                    "custom_name": "Updated Run",
                    "note": "line1\nline2",
                },
            ]
        },
        max_ops_per_push=settings.sync_max_ops_per_push,
    )
    res1 = await sync_repo.push_ops(uid, req1, settings=settings)
    assert [r.status for r in res1.results] == ["applied", "applied"]
    assert res1.results[1].epoch_version == 2

    rec_req = parse_push_request(
        {"ops": [{"kind": "record_create", "payloadVersion": 1, **neg}]},
        max_ops_per_push=settings.sync_max_ops_per_push,
    )
    res_rec = await sync_repo.push_ops(uid, rec_req, settings=settings)
    assert res_rec.results[0].status == "applied"

    # Retry SAME record_create even though epoch.current_capital already advanced; retry-before-fold MUST be idempotent
    res_rec_retry = await sync_repo.push_ops(uid, rec_req, settings=settings)
    assert res_rec_retry.results[0].status == "idempotent"
    assert res_rec_retry.results[0].sync_seq == res_rec.results[0].sync_seq

    # Retry SAME epoch_update EVEN AFTER record_create touched epoch.current_capital/last_record_id
    res_upd_retry = await sync_repo.push_ops(
        uid,
        parse_push_request(
            {
                "ops": [
                    {
                        "kind": "epoch_update",
                        "payloadVersion": 1,
                        "epoch_id": e1_id,
                        "base_epoch_version": 1,
                        "custom_name": "Updated Run",
                        "note": "line1\nline2",
                    }
                ]
            },
            max_ops_per_push=settings.sync_max_ops_per_push,
        ),
        settings=settings,
    )
    assert res_upd_retry.results[0].status == "idempotent"
    assert res_upd_retry.results[0].epoch_version == 2

    # Non-empty epoch cannot be reset
    with pytest.raises(SyncError) as exc_nonempty:
        await sync_repo.push_ops(
            uid,
            parse_push_request(
                {
                    "ops": [
                        {
                            "kind": "epoch_reset_empty",
                            "payloadVersion": 1,
                            "epoch_id": e1_id,
                            "base_epoch_version": 2,
                            "started_at": 1700001000,
                            "initial_capital": 50000.0,
                            "custom_name": None,
                            "note": None,
                        }
                    ]
                },
                max_ops_per_push=settings.sync_max_ops_per_push,
            ),
            settings=settings,
        )
    assert exc_nonempty.value.status_code == 409

    # 2. Rollover E1 -> E2, then reset empty E2 (revision 1 -> 2), reject stale epoch_revision=1 record
    res_roll = await sync_repo.push_ops(
        uid,
        parse_push_request(
            {
                "ops": [
                    {
                        "kind": "epoch_rollover",
                        "payloadVersion": 1,
                        "retire_epoch_id": e1_id,
                        "base_epoch_version": 2,
                            "ended_at": 1730002000000,
                            "new_epoch_id": e2_id,
                            "new_payload": dict(fix["validActiveEpoch"], epochNumber=2, revision=1, initialCapital=100000.0, startedAt=1730002000000),
                        },
                        {
                            "kind": "epoch_reset_empty",
                            "payloadVersion": 1,
                            "epoch_id": e2_id,
                            "base_epoch_version": 1,
                            "started_at": 1730002500000,
                        "initial_capital": 25000.0,
                        "custom_name": "Reset E2",
                        "note": None,
                    },
                ]
            },
            max_ops_per_push=settings.sync_max_ops_per_push,
        ),
        settings=settings,
    )
    assert res_roll.results[1].revision == 2
    assert res_roll.results[1].epoch_version == 2

    # Stale epoch_revision=1 rejected with 409
    stale_rec = json.loads(json.dumps(neg))
    stale_rec["record_id"] = "dddddddd-dddd-4ddd-8ddd-dddddddddddd"
    stale_rec["epoch_id"] = e2_id
    stale_rec["epoch_revision"] = 1
    stale_rec["record"]["epochId"] = e2_id
    stale_rec["record"]["epochRevision"] = 1
    stale_rec["record"]["totalCapital"] = 25000.0
    stale_rec["trade_operations"][0]["op_id"] = "11111111-1111-4111-8111-111111111111"
    stale_rec["trade_operations"][1]["op_id"] = "22222222-2222-4222-8222-222222222222"
    with pytest.raises(SyncError) as exc_rev:
        await sync_repo.push_ops(
            uid,
            parse_push_request({"ops": [{"kind": "record_create", "payloadVersion": 1, **stale_rec}]}, max_ops_per_push=settings.sync_max_ops_per_push),
            settings=settings,
        )
    assert exc_rev.value.status_code == 409

    # Rollover E2 -> E3 so active_epoch_id (E3) != supersedes_epoch_id (E2)
    res_roll2 = await sync_repo.push_ops(
        uid,
        parse_push_request(
            {
                "ops": [
                    {
                        "kind": "epoch_rollover",
                        "payloadVersion": 1,
                        "retire_epoch_id": e2_id,
                        "base_epoch_version": 2,
                        "ended_at": 1730003000000,
                        "new_epoch_id": e3_id,
                        "new_payload": dict(fix["validActiveEpoch"], epochNumber=3, revision=1, initialCapital=25000.0, startedAt=1730003000000),
                    }
                ]
            },
            max_ops_per_push=settings.sync_max_ops_per_push,
        ),
        settings=settings,
    )
    assert res_roll2.results[0].status == "applied"
    # Rollback/test Path (a): E3 arrived in epochs[]; supersede target E2 & active_epoch_id E1
    # Delete archived E1 first (cannot_delete_active_epoch checked on E3 too)
    with pytest.raises(SyncError) as exc_del_act:
        await sync_repo.push_ops(
            uid,
            parse_push_request({"ops": [{"kind": "epoch_delete", "payloadVersion": 1, "epoch_id": e3_id, "base_epoch_version": 1}]}, max_ops_per_push=settings.sync_max_ops_per_push),
            settings=settings,
        )
    assert exc_del_act.value.status_code == 409 and exc_del_act.value.code == "cannot_delete_active_epoch"

    # Delete E1 (cascade R1 + op0/op1) -> tombstones block UUID reuse with 409 identity_tombstoned, retry epoch_delete idempotent
    del_req = parse_push_request(
        {"ops": [{"kind": "epoch_delete", "payloadVersion": 1, "epoch_id": e1_id, "base_epoch_version": 3}]},
        max_ops_per_push=settings.sync_max_ops_per_push,
    )
    res_del = await sync_repo.push_ops(uid, del_req, settings=settings)
    assert res_del.results[0].status == "applied"
    assert (await sync_repo.push_ops(uid, del_req, settings=settings)).results[0].status == "idempotent"

    # Pull sees root deleted E1 in deleted_identities[] (child tombstones dominated by Spec §5)
    pull_del = await sync_repo.pull_since(uid, since_seq=res_del.results[0].sync_seq - 1, limit=50, settings=settings)
    assert [(d.entity_type, d.entity_id) for d in pull_del.deleted_identities] == [("epoch", e1_id)]

    # Path (a) & Path (b) closure verification with strictly distinct active_epoch_id != supersedes_epoch_id
    # Setup: record on E3 (R_e3), then epoch_update(E3) so R_e3 has sync_seq < E3.sync_seq
    r_e3 = json.loads(json.dumps(neg))
    r_e3["record_id"] = "eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee"
    r_e3["epoch_id"] = e3_id
    r_e3["epoch_revision"] = 1
    r_e3["record"]["epochId"] = e3_id
    r_e3["record"]["epochRevision"] = 1
    r_e3["record"]["totalCapital"] = 25000.0
    r_e3["record"]["returnRate"] = r_e3["record"]["profit"] / 25000.0
    r_e3["trade_operations"][0]["op_id"] = "55555555-5555-4555-8555-555555555555"
    r_e3["trade_operations"][1]["op_id"] = "66666666-6666-4666-8666-666666666666"
    res_re3 = await sync_repo.push_ops(
        uid,
        parse_push_request({"ops": [{"kind": "record_create", "payloadVersion": 1, **r_e3}]}, max_ops_per_push=settings.sync_max_ops_per_push),
        settings=settings,
    )
    seq_re3 = res_re3.results[0].sync_seq
    res_upd3 = await sync_repo.push_ops(
        uid,
        parse_push_request(
            {"ops": [{"kind": "epoch_update", "payloadVersion": 1, "epoch_id": e3_id, "base_epoch_version": 1, "custom_name": "E3 Newer", "note": None}]},
            max_ops_per_push=settings.sync_max_ops_per_push,
        ),
        settings=settings,
    )
    seq_upd3 = res_upd3.results[0].sync_seq
    assert seq_upd3 > seq_re3

    # Path (a): E3 arrives directly in epochs[] (since_seq=seq_re3), active_epoch_id=e1_id (tombstoned!), supersedes=e2_id (archived live)
    pull_a = await sync_repo.pull_since(uid, since_seq=seq_re3, limit=50, settings=settings, active_epoch_id=e1_id)
    assert [e.epoch_id for e in pull_a.epochs] == [e3_id]
    assert [e.epoch_id for e in pull_a.closure_epochs] == [e2_id]
    assert [(d.entity_type, d.entity_id) for d in pull_a.closure_deleted_identities] == [("epoch", e1_id)]

    # Path (b): R_e3 arrives at limit=1 (since_seq=seq_re3 - 1), E3 has newer seq_upd3 so E3 ONLY enters closure_epochs[];
    # active_epoch_id=e1_id (tombstoned -> closure_deleted_identities[]), supersedes=e2_id (archived -> closure_epochs[])
    # Note next_seq MUST remain page_max_seq == seq_re3 (NOT seq_upd3)!
    pull_b = await sync_repo.pull_since(uid, since_seq=seq_re3 - 1, limit=1, settings=settings, active_epoch_id=e1_id)
    assert pull_b.epochs == []
    assert [r.record_id for r in pull_b.records] == [r_e3["record_id"]]
    assert [e.epoch_id for e in pull_b.closure_epochs] == [e3_id, e2_id]
    assert [(d.entity_type, d.entity_id) for d in pull_b.closure_deleted_identities] == [("epoch", e1_id)]
    assert pull_b.next_seq == seq_re3
    assert pull_b.has_more is True

    # Live byte accounting excludes soft-deleted E1
    pull_all_live = await sync_repo.pull_since(uid, since_seq=0, limit=100, settings=settings)
    from app.sync_settled_models import canonical_json_bytes, epoch_payload_to_canonical_dict, record_payload_to_canonical_dict, trade_op_payload_to_canonical_dict
    expected_live_bytes = (
        sum(canonical_json_bytes(epoch_payload_to_canonical_dict(e.payload)) for e in pull_all_live.epochs)
        + sum(canonical_json_bytes(record_payload_to_canonical_dict(r.payload)) for r in pull_all_live.records)
        + sum(canonical_json_bytes(trade_op_payload_to_canonical_dict(t.payload)) for t in pull_all_live.trade_operations)
    )
    assert sync_repo.get_user_counters(uid).sync_payload_bytes == expected_live_bytes

    # Record creation against archived epoch -> 409 epoch_archived
    arch_rec = json.loads(json.dumps(stale_rec))
    arch_rec["record_id"] = "77777777-7777-4777-8777-777777777777"
    arch_rec["epoch_id"] = e2_id
    arch_rec["record"]["epochId"] = e2_id
    arch_rec["epoch_revision"] = 2
    arch_rec["record"]["epochRevision"] = 2
    arch_rec["trade_operations"][0]["op_id"] = "a1a1a1a1-a1a1-4a1a-8a1a-a1a1a1a1a1a1"
    arch_rec["trade_operations"][1]["op_id"] = "a2a2a2a2-a2a2-4a2a-8a2a-a2a2a2a2a2a2"
    with pytest.raises(SyncError) as exc_arch:
        await sync_repo.push_ops(uid, parse_push_request({"ops": [{"kind": "record_create", "payloadVersion": 1, **arch_rec}]}, max_ops_per_push=settings.sync_max_ops_per_push), settings=settings)
    assert exc_arch.value.status_code == 409 and exc_arch.value.code == "epoch_archived"

    # Subsequent epoch_create while live active epoch exists -> 409 epoch_transition_forbidden
    with pytest.raises(SyncError) as exc_trans:
        await sync_repo.push_ops(
            uid,
            parse_push_request({"ops": [{"kind": "epoch_create", "payloadVersion": 1, "epoch_id": "88888888-8888-4888-8888-888888888888", "payload": dict(fix["validActiveEpoch"], epochNumber=4)}]}, max_ops_per_push=settings.sync_max_ops_per_push),
            settings=settings,
        )
    assert exc_trans.value.status_code == 409 and exc_trans.value.code == "epoch_transition_forbidden"

    # Epoch rollover reusing historical/deleted epochNumber=1 -> 409 epoch_number_conflict
    with pytest.raises(SyncError) as exc_enum:
        await sync_repo.push_ops(
            uid,
            parse_push_request(
                {"ops": [{"kind": "epoch_rollover", "payloadVersion": 1, "retire_epoch_id": e3_id, "base_epoch_version": 2, "ended_at": 1730004000000, "new_epoch_id": "88888888-8888-4888-8888-888888888888", "new_payload": dict(fix["validActiveEpoch"], epochNumber=1, revision=1, startedAt=1730004000000)}]},
                max_ops_per_push=settings.sync_max_ops_per_push,
            ),
            settings=settings,
        )
    assert exc_enum.value.status_code == 409 and exc_enum.value.code == "epoch_number_conflict"

    # Deleted UUID reuse MUST fail 409 identity_tombstoned (epoch, record, op)
    for bad_op in (
        {"kind": "epoch_create", "payloadVersion": 1, "epoch_id": e1_id, "payload": dict(fix["validActiveEpoch"], epochNumber=4, status="archived", endedAt=1730004000000)},
        {"kind": "record_create", "payloadVersion": 1, **dict(neg, epoch_id=e3_id, epoch_revision=1, record=dict(neg["record"], epochId=e3_id, totalCapital=23990.9995))},
    ):
        with pytest.raises(SyncError) as exc_tomb:
            await sync_repo.push_ops(uid, parse_push_request({"ops": [bad_op]}, max_ops_per_push=settings.sync_max_ops_per_push), settings=settings)
        assert exc_tomb.value.status_code == 409 and exc_tomb.value.code == "identity_tombstoned"

    # Try reusing old op0_id with fresh record_id on live E3 -> 409 identity_tombstoned
    reuse_op = json.loads(json.dumps(stale_rec))
    reuse_op["epoch_id"] = e3_id
    reuse_op["epoch_revision"] = 1
    reuse_op["record"]["epochId"] = e3_id
    reuse_op["record"]["epochRevision"] = 1
    reuse_op["record"]["totalCapital"] = 23990.9995
    reuse_op["trade_operations"][0]["op_id"] = op0_id
    reuse_op["trade_operations"][1]["op_id"] = "b2b2b2b2-b2b2-4b2b-8b2b-b2b2b2b2b2b2"
    with pytest.raises(SyncError) as exc_op_tomb:
        await sync_repo.push_ops(uid, parse_push_request({"ops": [{"kind": "record_create", "payloadVersion": 1, **reuse_op}]}, max_ops_per_push=settings.sync_max_ops_per_push), settings=settings)
    assert exc_op_tomb.value.status_code == 409 and exc_op_tomb.value.code == "identity_tombstoned"


def test_inmemory_sync_bounded_pull_limit1_max_ops_watermark_and_quotas():
    asyncio.run(_test_inmemory_sync_bounded_pull_limit1_max_ops_watermark_and_quotas())


async def _test_inmemory_sync_bounded_pull_limit1_max_ops_watermark_and_quotas():
    from app.auth_repo import InMemoryAuthRepository
    from app.sync_settled_models import SyncError, parse_push_request
    from app.sync_settled_repo import InMemorySyncSettledRepository

    fix = _load_fixture()
    settings = _make_settings(sync_max_pull_trade_ops=1)
    auth_repo = InMemoryAuthRepository()
    sync_repo = InMemorySyncSettledRepository(auth_repo=auth_repo)
    uid = await _create_test_user(auth_repo, "pull-edge@example.com")

    e1 = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
    e2 = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
    loss = fix["consecutiveBinary64LargeLoss"]
    r1_payload = {
        "record_id": "11111111-1111-4111-8111-111111111111",
        "epoch_id": e1,
        "epoch_revision": 1,
        "record": dict(loss["record1"], epochId=e1),
        "trade_operations": loss["ops1"],
    }
    r2 = json.loads(json.dumps(fix["negativeDrawdownRecord"]))
    r2["record_id"] = "22222222-2222-4222-8222-222222222222"
    r2["epoch_id"] = e1
    r2["record"]["epochId"] = e1
    r2["record"]["totalCapital"] = loss["expectedNextCapital"]
    r2["trade_operations"][0]["op_id"] = "33333333-3333-4333-8333-333333333333"
    r2["trade_operations"][1]["op_id"] = "44444444-4444-4444-8444-444444444444"
    # Adjust prices so buy totalCost=1.0 + sell totalCost=-1.0005? Wait: use high opening=loss["expectedNextCapital"]? Actually keep 100000 after resetting? No, simpler: roll over or adjust expected profit:
    # Easier: create e1 with initialCapital=2^40 -> r1 leaves 1.99951171875; create r2 with tiny share buy price=0.01*100=1.0+5.0 comm doesn't fit 1.9995, so put r1 = negDrawdown on initial 100000, r2 = duplicate structure after rollover or use minCommissionEnabled=False for r2!
    r2["record"]["feeSnapshot"] = {"commissionRate": 0.0, "minCommissionEnabled": False}
    r2["trade_operations"][1]["payload"] = {**r2["trade_operations"][1]["payload"], "price": 0.01, "commission": 0.0, "stampDuty": 0.0, "totalCost": 1.0}
    r2["trade_operations"][0]["payload"] = {**r2["trade_operations"][0]["payload"], "price": 0.02, "commission": 0.0, "stampDuty": 0.001, "totalCost": 1.999}
    r2["record"]["profit"] = 0.999
    r2["record"]["returnRate"] = 0.999 / loss["expectedNextCapital"]

    await sync_repo.push_ops(
        uid,
        parse_push_request(
            {
                "ops": [
                    {"kind": "epoch_create", "payloadVersion": 1, "epoch_id": e1, "payload": dict(fix["validActiveEpoch"], initialCapital=loss["openingCapital"])},
                    {"kind": "record_create", "payloadVersion": 1, **r1_payload},
                    {"kind": "record_create", "payloadVersion": 1, **r2},
                    {
                        "kind": "epoch_rollover",
                        "payloadVersion": 1,
                        "retire_epoch_id": e1,
                        "base_epoch_version": 1,
                        "ended_at": 1730005000000,
                        "new_epoch_id": e2,
                        "new_payload": dict(fix["validActiveEpoch"], epochNumber=2, revision=1, initialCapital=1000.0, startedAt=1730005000000),
                    },
                ]
            },
            max_ops_per_push=settings.sync_max_ops_per_push,
        ),
        settings=settings,
    )

    # Pull with limit=10 & sync_max_pull_trade_ops=1: 1st record has 2 ops (>1) -> STILL admitted for progress!
    p1 = await sync_repo.pull_since(uid, since_seq=0, limit=10, settings=settings)
    assert [r.record_id for r in p1.records] == [r1_payload["record_id"]]
    assert len(p1.trade_operations) == 2
    assert p1.has_more is True

    # Pull with limit=1 cleanly steps through records and rollover epochs
    cursor = 0
    seen_rec_ids = []
    seen_ep_ids = []
    for _ in range(10):
        page = await sync_repo.pull_since(uid, since_seq=cursor, limit=1, settings=settings)
        seen_rec_ids.extend(r.record_id for r in page.records)
        seen_ep_ids.extend(e.epoch_id for e in page.epochs)
        # Never split a record from its 2 ops
        assert len(page.trade_operations) == 2 * len(page.records)
        if not page.has_more:
            cursor = page.next_seq
            break
        assert page.next_seq > cursor
        cursor = page.next_seq
    else:
        pytest.fail("limit=1 pull did not converge")

    assert seen_rec_ids == [r1_payload["record_id"], r2["record_id"]]
    assert e1 in seen_ep_ids and e2 in seen_ep_ids

    # since_seq > settled_seq_watermark MUST NOT regress cursor (returns next_seq == since_seq per Spec §5)
    ahead = await sync_repo.pull_since(uid, since_seq=cursor + 50, limit=10, settings=settings)
    assert ahead.has_more is False
    assert ahead.next_seq == cursor + 50
    assert ahead.settled_seq_watermark == cursor
    assert ahead.epochs == [] and ahead.records == [] and ahead.deleted_identities == []

    # Quota exceeded on multi-op push rolls back atomically (copy-on-write) -> 409 sync_quota_exceeded
    q_settings = _make_settings(sync_max_live_epochs=1)
    with pytest.raises(SyncError) as exc_q:
        await sync_repo.push_ops(
            uid,
            parse_push_request(
                {
                    "ops": [
                        {
                            "kind": "epoch_update",
                            "payloadVersion": 1,
                            "epoch_id": e2,
                            "base_epoch_version": 1,
                            "custom_name": "Should Rollback",
                            "note": None,
                        },
                        {
                            "kind": "epoch_rollover",
                            "payloadVersion": 1,
                            "retire_epoch_id": e2,
                            "base_epoch_version": 2,
                            "ended_at": 1730006000000,
                            "new_epoch_id": "cccccccc-cccc-4ccc-8ccc-cccccccccccc",
                            "new_payload": dict(fix["validActiveEpoch"], epochNumber=3, revision=1, initialCapital=1000.0, startedAt=1730006000000),
                        },
                    ]
                },
                max_ops_per_push=q_settings.sync_max_ops_per_push,
            ),
            settings=q_settings,
        )
    assert exc_q.value.status_code == 409 and exc_q.value.code == "sync_quota_exceeded"
    after_rb = await sync_repo.pull_since(uid, since_seq=cursor - 1, limit=10, settings=settings)
    assert all(e.payload.customName != "Should Rollback" for e in after_rb.epochs)

    # Idempotent retry at quota MUST still succeed (0 delta)
    idem_at_quota = await sync_repo.push_ops(
        uid,
        parse_push_request({"ops": [{"kind": "record_create", "payloadVersion": 1, **r1_payload}]}, max_ops_per_push=q_settings.sync_max_ops_per_push),
        settings=q_settings,
    )
    assert idem_at_quota.results[0].status == "idempotent"


def test_inmemory_dual_tenant_isolation_and_delete_race():
    asyncio.run(_test_inmemory_dual_tenant_isolation_and_delete_race())


async def _test_inmemory_dual_tenant_isolation_and_delete_race():
    from datetime import datetime, timezone
    from app.auth_repo import InMemoryAuthRepository
    from app.sync_settled_models import SyncError, parse_push_request
    from app.sync_settled_repo import InMemorySyncSettledRepository

    fix = _load_fixture()
    settings = _make_settings()
    auth_repo = InMemoryAuthRepository()
    sync_repo = InMemorySyncSettledRepository(auth_repo=auth_repo)
    uid_a = await _create_test_user(auth_repo, "tenant-a@example.com")
    uid_b = await _create_test_user(auth_repo, "tenant-b@example.com")

    same_e = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
    same_rec = json.loads(json.dumps(fix["negativeDrawdownRecord"]))
    create_and_rec = parse_push_request(
        {
            "ops": [
                {"kind": "epoch_create", "payloadVersion": 1, "epoch_id": same_e, "payload": dict(fix["validActiveEpoch"], initialCapital=100000.0)},
                {"kind": "record_create", "payloadVersion": 1, **same_rec},
            ]
        },
        max_ops_per_push=settings.sync_max_ops_per_push,
    )
    await sync_repo.push_ops(uid_a, create_and_rec, settings=settings)
    await sync_repo.push_ops(uid_b, create_and_rec, settings=settings)

    # Tenant A retires same_e via rollover, then deletes archived same_e; Tenant B's identical UUIDs remain untouched
    same_e2 = "f0f0f0f0-f0f0-4f0f-8f0f-f0f0f0f0f0f0"
    await sync_repo.push_ops(
        uid_a,
        parse_push_request(
            {
                "ops": [
                    {
                        "kind": "epoch_rollover",
                        "payloadVersion": 1,
                        "retire_epoch_id": same_e,
                        "base_epoch_version": 1,
                        "ended_at": 1730004000000,
                        "new_epoch_id": same_e2,
                        "new_payload": dict(fix["validActiveEpoch"], epochNumber=2, revision=1, initialCapital=100000.0, startedAt=1730004000000),
                    },
                    {"kind": "epoch_delete", "payloadVersion": 1, "epoch_id": same_e, "base_epoch_version": 2},
                ]
            },
            max_ops_per_push=settings.sync_max_ops_per_push,
        ),
        settings=settings,
    )
    pull_b = await sync_repo.pull_since(uid_b, since_seq=0, limit=50, settings=settings)
    assert [e.epoch_id for e in pull_b.epochs] == [same_e]
    assert len(pull_b.records) == 1 and len(pull_b.trade_operations) == 2

    # Concurrent push vs delete race under shared _lock
    from concurrent.futures import ThreadPoolExecutor
    import threading

    uid_c = await _create_test_user(auth_repo, "race-c@example.com")
    barrier = threading.Barrier(2)
    race_req = parse_push_request(
        {"ops": [{"kind": "epoch_create", "payloadVersion": 1, "epoch_id": "99999999-9999-4999-8999-999999999999", "payload": dict(fix["validActiveEpoch"], epochNumber=1)}]},
        max_ops_per_push=settings.sync_max_ops_per_push,
    )

    def _run_delete():
        barrier.wait(timeout=5)
        asyncio.run(auth_repo.delete_user_account_and_enqueue_apple_revocations(uid_c, now=datetime.now(timezone.utc)))

    def _run_push():
        barrier.wait(timeout=5)
        try:
            asyncio.run(sync_repo.push_ops(uid_c, race_req, settings=settings))
            return "applied"
        except SyncError as exc:
            return f"{exc.status_code}:{exc.code}"

    with ThreadPoolExecutor(max_workers=2) as pool:
        f_del = pool.submit(_run_delete)
        f_push = pool.submit(_run_push)
        f_del.result(timeout=5)
        push_outcome = f_push.result(timeout=5)
    assert push_outcome in ("applied", "401:unauthorized")
    assert not sync_repo.has_any_rows_for_user(uid_c)

    # Account delete purges Tenant A completely; subsequent push returns 401 unauthorized and creates 0 rows
    await auth_repo.delete_user_account_and_enqueue_apple_revocations(uid_a, now=datetime.now(timezone.utc))
    assert not sync_repo.has_any_rows_for_user(uid_a)
    with pytest.raises(SyncError) as exc_gone:
        await sync_repo.push_ops(
            uid_a,
            parse_push_request(
                {"ops": [{"kind": "epoch_create", "payloadVersion": 1, "epoch_id": "99999999-9999-4999-8999-999999999999", "payload": dict(fix["validActiveEpoch"], epochNumber=3)}]},
                max_ops_per_push=settings.sync_max_ops_per_push,
            ),
            settings=settings,
        )
    assert exc_gone.value.status_code == 401 and exc_gone.value.code == "unauthorized"
    assert not sync_repo.has_any_rows_for_user(uid_a)


def test_asyncpg_sync_repo_maps_db_unavailable_to_503():
    asyncio.run(_test_asyncpg_sync_repo_maps_db_unavailable_to_503())


async def _test_asyncpg_sync_repo_maps_db_unavailable_to_503():
    from app.sync_settled_models import SyncError, parse_push_request
    from app.sync_settled_repo import AsyncpgSyncSettledRepository

    class _DownPool:
        def acquire(self):
            raise ConnectionRefusedError("pg down")

    repo = AsyncpgSyncSettledRepository(_DownPool())
    settings = _make_settings()
    fix = _load_fixture()
    req = parse_push_request(
        {"ops": [{"kind": "epoch_create", "payloadVersion": 1, "epoch_id": "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa", "payload": fix["validActiveEpoch"]}]},
        max_ops_per_push=settings.sync_max_ops_per_push,
    )
    with pytest.raises(SyncError) as exc_push:
        await repo.push_ops("usr_" + "0" * 32, req, settings=settings)
    assert exc_push.value.status_code == 503 and exc_push.value.code == "service_unavailable"

    with pytest.raises(SyncError) as exc_pull:
        await repo.pull_since("usr_" + "0" * 32, since_seq=0, limit=50, settings=settings)
    assert exc_pull.value.status_code == 503 and exc_pull.value.code == "service_unavailable"


def _assert_no_store_headers(resp) -> None:
    assert resp.headers.get("cache-control") == "no-store"
    assert resp.headers.get("pragma") == "no-cache"


def test_http_sync_precedence_no_store_compat_reject_503_and_account_delete(monkeypatch: pytest.MonkeyPatch):
    import socket
    import threading
    import time
    from fastapi.testclient import TestClient
    import uvicorn

    from app import auth_routes, main, routes, sync_settled_routes
    from app.auth_repo import InMemoryAuthRepository
    from app.rate_limit import BoundedSlidingWindowRateLimiter
    from app.sync_settled_repo import AsyncpgSyncSettledRepository, InMemorySyncSettledRepository

    monkeypatch.setenv("AUTH_MODE", "strict")
    monkeypatch.setenv("AUTH_JWT_SECRET", "test-jwt-secret-" + ("z" * 32))

    settings = _make_settings()
    auth_repo = InMemoryAuthRepository()
    lease_repo = auth_routes.auth_repo if False else None
    from app.lease_repo import InMemoryLeaseRepository

    lease_repo = InMemoryLeaseRepository(auth_repo=auth_repo)
    auth_repo._lease_repo = lease_repo
    sync_repo = InMemorySyncSettledRepository(auth_repo=auth_repo)

    limiter = BoundedSlidingWindowRateLimiter(
        enabled=True,
        window_seconds=60,
        ip_max_requests=100,
        user_max_requests=100,
        auth_ip_max_requests=100,
        auth_email_max_requests=100,
    )
    main.app.dependency_overrides[routes.get_settings] = lambda: settings
    main.app.dependency_overrides[routes.get_rate_limiter] = lambda: limiter
    main.app.dependency_overrides[routes.get_repo] = lambda: lease_repo
    main.app.dependency_overrides[auth_routes.get_auth_repository] = lambda: auth_repo
    main.app.dependency_overrides[sync_settled_routes.get_sync_repo] = lambda: sync_repo

    try:
        client = TestClient(main.app, raise_server_exceptions=False)
        fix = _load_fixture()

        # 1. Precedence: 404/405 BEFORE 401; 401 BEFORE 422
        r404 = client.get("/sync/unknown")
        assert r404.status_code == 404 and r404.json() == {"error": "not_found"}
        _assert_no_store_headers(r404)

        r405 = client.delete("/sync/settled/push")
        assert r405.status_code == 405 and r405.json() == {"error": "method_not_allowed"}
        _assert_no_store_headers(r405)

        r401_bad_json = client.post("/sync/settled/push", content=b"{invalid json", headers={"content-type": "application/json"})
        assert r401_bad_json.status_code == 401 and r401_bad_json.json() == {"error": "unauthorized"}
        _assert_no_store_headers(r401_bad_json)

        # Register real managed user
        reg = client.post(
            "/auth/register",
            json={"email": "http-sync@example.com", "password": "StrongPassword123!", "display_name": "Syncer"},
        )
        assert reg.status_code == 201
        token = reg.json()["tokens"]["access_token"]
        user_id = reg.json()["user"]["user_id"]
        auth_hdr = {"Authorization": f"Bearer {token}"}

        # Authorized malformed payload -> 422 validation_error
        r422 = client.post("/sync/settled/push", json={"ops": []}, headers=auth_hdr)
        assert r422.status_code == 422 and r422.json() == {"error": "validation_error"}
        _assert_no_store_headers(r422)

        r422_pull = client.get("/sync/settled/pull?active_epoch_id=AAAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA", headers=auth_hdr)
        assert r422_pull.status_code == 422 and r422_pull.json() == {"error": "validation_error"}
        _assert_no_store_headers(r422_pull)

        # Valid 200 push & 409 conflict & 200 pull
        r200_push = client.post(
            "/sync/settled/push",
            json={
                "ops": [
                    {"kind": "epoch_create", "payloadVersion": 1, "epoch_id": "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa", "payload": fix["validActiveEpoch"]}
                ]
            },
            headers=auth_hdr,
        )
        assert r200_push.status_code == 200
        _assert_no_store_headers(r200_push)

        r409 = client.post(
            "/sync/settled/push",
            json={
                "ops": [
                    {"kind": "epoch_update", "payloadVersion": 1, "epoch_id": "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa", "base_epoch_version": 99, "custom_name": "x", "note": None}
                ]
            },
            headers=auth_hdr,
        )
        assert r409.status_code == 409 and r409.json() == {"error": "epoch_version_conflict"}
        _assert_no_store_headers(r409)

        r200_pull = client.get("/sync/settled/pull?since_seq=0&limit=10", headers=auth_hdr)
        assert r200_pull.status_code == 200
        _assert_no_store_headers(r200_pull)
        assert len(r200_pull.json()["epochs"]) == 1

        # Post-auth DB outage -> 503 service_unavailable (NOT 500)
        class _DownPool:
            def acquire(self):
                raise ConnectionRefusedError("db down")

        main.app.dependency_overrides[sync_settled_routes.get_sync_repo] = lambda: AsyncpgSyncSettledRepository(_DownPool())
        r503 = client.get("/sync/settled/pull?since_seq=0&limit=10", headers=auth_hdr)
        assert r503.status_code == 503 and r503.json() == {"error": "service_unavailable"}
        _assert_no_store_headers(r503)

        # Unhandled 500 on /sync/* still has JSON error & no-store headers
        class _BoomRepo:
            async def pull_since(self, *args, **kwargs):
                raise RuntimeError("boom")

        main.app.dependency_overrides[sync_settled_routes.get_sync_repo] = lambda: _BoomRepo()
        r500 = client.get("/sync/settled/pull?since_seq=0&limit=10", headers=auth_hdr)
        assert r500.status_code == 500 and r500.json() == {"error": "internal_error"}
        _assert_no_store_headers(r500)
        main.app.dependency_overrides[sync_settled_routes.get_sync_repo] = lambda: sync_repo

        # HTTP DELETE /auth/account cascades A-path data
        r_del = client.delete("/auth/account", headers={**auth_hdr, "X-Confirm-Account-Deletion": "DELETE"})
        assert r_del.status_code in (200, 202, 204)
        assert not sync_repo.has_any_rows_for_user(user_id)

        # Deleted token -> 401 unauthorized
        r_stale = client.get("/sync/settled/pull", headers=auth_hdr)
        assert r_stale.status_code == 401 and r_stale.json() == {"error": "unauthorized"}
        _assert_no_store_headers(r_stale)

        # Anonymous legacy_compat MUST be rejected 401 on BOTH endpoints
        compat_settings = _make_settings(
            auth_mode="legacy_compat",
            legacy_compat_acknowledged=True,
            allow_legacy_get_meta=True,
            allow_legacy_leaseless_download=True,
        )
        main.app.dependency_overrides[routes.get_settings] = lambda: compat_settings
        assert client.post("/sync/settled/push", json={"ops": []}).status_code == 401
        assert client.get("/sync/settled/pull").status_code == 401
        main.app.dependency_overrides[routes.get_settings] = lambda: settings

        # 429 > 413 precedence check
        tight_limiter = BoundedSlidingWindowRateLimiter(
            enabled=True, window_seconds=60, ip_max_requests=1, user_max_requests=1, auth_ip_max_requests=1, auth_email_max_requests=1
        )
        main.app.dependency_overrides[routes.get_rate_limiter] = lambda: tight_limiter
        _ = client.get("/sync/settled/pull")  # consume ip budget (1 req)
        r429_over_413 = client.post(
            "/sync/settled/push",
            content=b"{" + b"x" * (2_097_152 + 10) + b"}",
            headers={"content-type": "application/json"},
        )
        assert r429_over_413.status_code == 429 and r429_over_413.json() == {"error": "rate_limited"}
        _assert_no_store_headers(r429_over_413)
        main.app.dependency_overrides[routes.get_rate_limiter] = lambda: limiter

        # Real local TCP uvicorn test: 2 MiB Content-Length 413, chunked streaming 413, mismatched Content-Length 422
        sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        sock.bind(("127.0.0.1", 0))
        port = sock.getsockname()[1]
        sock.close()

        config = uvicorn.Config(main.app, host="127.0.0.1", port=port, log_level="warning")
        server = uvicorn.Server(config)
        thread = threading.Thread(target=server.run, daemon=True)
        thread.start()
        try:
            deadline = time.monotonic() + 5.0
            while not server.started:
                assert time.monotonic() < deadline
                time.sleep(0.02)

            def _send_raw(raw: bytes) -> str:
                import selectors

                with socket.create_connection(("127.0.0.1", port), timeout=5.0) as conn:
                    conn.setblocking(False)
                    sel = selectors.DefaultSelector()
                    sel.register(conn, selectors.EVENT_READ | selectors.EVENT_WRITE)
                    view = memoryview(raw)
                    sent = 0
                    write_done = False
                    chunks: list[bytes] = []
                    deadline = time.monotonic() + 5.0
                    try:
                        while time.monotonic() < deadline:
                            events = sel.select(timeout=0.5)
                            for _key, mask in events:
                                if mask & selectors.EVENT_READ:
                                    try:
                                        data = conn.recv(4096)
                                    except (BlockingIOError, InterruptedError):
                                        data = b""
                                    except ConnectionResetError:
                                        return b"".join(chunks).decode("utf-8", errors="replace")
                                    if data == b"":
                                        return b"".join(chunks).decode("utf-8", errors="replace")
                                    if data:
                                        chunks.append(data)
                                if (mask & selectors.EVENT_WRITE) and not write_done:
                                    try:
                                        n = conn.send(view[sent : sent + 65536])
                                        sent += n
                                        if sent >= len(view):
                                            write_done = True
                                            sel.modify(conn, selectors.EVENT_READ)
                                    except (BrokenPipeError, ConnectionResetError):
                                        write_done = True
                                        sel.modify(conn, selectors.EVENT_READ)
                                    except (BlockingIOError, InterruptedError):
                                        pass
                    finally:
                        sel.close()
                    return b"".join(chunks).decode("utf-8", errors="replace")

            over = b"{" + b"a" * 2_097_153 + b"}"
            res_cl = _send_raw(
                f"POST /sync/settled/push HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\n"
                f"Content-Length: {len(over)}\r\nConnection: close\r\n\r\n".encode("ascii") + over
            )
            assert "413" in res_cl.splitlines()[0]
            assert "cache-control: no-store" in res_cl.lower()
            assert "payload_too_large" in res_cl

            # Chunked streaming > 2 MiB -> 413 (note uvicorn parses chunked body and forwards stream)
            chunk = b"a" * 65536
            chunk_hex = f"{len(chunk):x}\r\n".encode("ascii")
            chunked_req = (
                f"POST /sync/settled/push HTTP/1.1\r\nHost: 127.0.0.1:{port}\r\n"
                f"Transfer-Encoding: chunked\r\nConnection: close\r\n\r\n".encode("ascii")
                + (chunk_hex + chunk + b"\r\n") * 33
                + b"0\r\n\r\n"
            )
            res_chunked = _send_raw(chunked_req)
            assert "413" in res_chunked.splitlines()[0]
            assert "payload_too_large" in res_chunked
        finally:
            server.should_exit = True
            thread.join(timeout=5.0)
    finally:
        main.app.dependency_overrides.clear()


def test_sync_body_limit_aborts_on_mismatch_and_disconnect_without_invoking_app():
    from app.sync_settled_routes import SyncBodyLimitMiddleware

    async def _run():
        called = False

        async def _downstream(scope, receive, send):
            nonlocal called
            called = True

        mw = SyncBodyLimitMiddleware(_downstream)

        async def _invoke(headers, events):
            sent_msgs = []
            idx = 0

            async def _receive():
                nonlocal idx
                if idx < len(events):
                    ev = events[idx]
                    idx += 1
                    return ev
                return {"type": "http.disconnect"}

            async def _send(msg):
                sent_msgs.append(msg)

            await mw({"type": "http", "path": "/sync/settled/push", "headers": headers}, _receive, _send)
            return sent_msgs

        # Mismatched Content-Length (declares 10 bytes, receives 2 bytes) -> 422 without invoking downstream
        msgs_mismatch = await _invoke(
            [(b"content-length", b"10")],
            [{"type": "http.request", "body": b"{}", "more_body": False}],
        )
        assert not called
        assert msgs_mismatch[0]["status"] == 422
        assert b"validation_error" in msgs_mismatch[1]["body"]

        # Partial disconnect before more_body=False -> 422 without invoking downstream
        msgs_disc = await _invoke(
            [],
            [{"type": "http.request", "body": b"{", "more_body": True}, {"type": "http.disconnect"}],
        )
        assert not called
        assert msgs_disc[0]["status"] == 422
        assert b"validation_error" in msgs_disc[1]["body"]

    asyncio.run(_run())


def test_lifespan_startup_gate_requires_0010_sync_objects(monkeypatch: pytest.MonkeyPatch):
    import sys
    import types
    from app import main

    monkeypatch.setenv("AUTH_MODE", "strict")
    monkeypatch.setenv("AUTH_JWT_SECRET", "test-jwt-secret-" + ("k" * 32))
    monkeypatch.setenv("STORAGE_BACKEND", "s3")
    monkeypatch.setenv("S3_BUCKET", "test-bucket")
    monkeypatch.setenv("S3_ENDPOINT_URL", "https://s3.example.com")
    monkeypatch.setenv("S3_REGION", "us-east-1")
    monkeypatch.setenv("S3_ACCESS_KEY_ID", "test-ak")
    monkeypatch.setenv("S3_SECRET_ACCESS_KEY", "test-sk")
    monkeypatch.setenv("DATABASE_URL", "postgresql://postgres:postgres@127.0.0.1:5432/kline")

    captured_sql = []

    class _FakeConn:
        async def fetchval(self, sql, *args):
            captured_sql.append(sql)
            return False

    class _FakePool:
        async def acquire(self):
            return _FakeConn()

        async def release(self, conn):
            return None

        async def close(self):
            return None

    fake_asyncpg = types.ModuleType("asyncpg")

    async def _create_pool(dsn):
        return _FakePool()

    fake_asyncpg.create_pool = _create_pool
    monkeypatch.setitem(sys.modules, "asyncpg", fake_asyncpg)

    async def _run():
        async with main.lifespan(main.app):
            pass

    with pytest.raises(RuntimeError) as exc_gate:
        asyncio.run(_run())
    assert "0010" in str(exc_gate.value)
    assert any("sync_settled_seq" in s and "sync_training_epochs" in s for s in captured_sql)


def test_review_ledger_fully_invested_boundary_retry_order_and_numeric_overflow_422():
    import httpx
    from app import auth_routes, main, routes, sync_settled_routes
    from app.auth import mint_access_token
    from app.auth_repo import InMemoryAuthRepository
    from app.lease_repo import InMemoryLeaseRepository
    from app.sync_settled_models import (
        RecordPayload,
        SyncError,
        TradeOpPushItem,
        parse_push_request,
        verify_record_and_fold,
    )
    from app.sync_settled_repo import InMemorySyncSettledRepository

    fix = _load_fixture()
    opening = 100_000_000.0
    base_rec = dict(
        fix["negativeDrawdownRecord"]["record"],
        totalCapital=opening,
        profit=0.0,
        returnRate=0.0,
        buyCount=1,
        sellCount=1,
        feeSnapshot={"commissionRate": 0.0, "minCommissionEnabled": False},
    )
    t_buy_tpl = fix["negativeDrawdownRecord"]["trade_operations"][0]["payload"]
    t_sell_tpl = fix["negativeDrawdownRecord"]["trade_operations"][1]["payload"]
    buy_over_cash = TradeOpPushItem.model_validate(
        {
            "op_id": "11111111-1111-4111-8111-111111111111",
            "op_index": 0,
            "payloadVersion": 1,
            "payload": dict(
                t_buy_tpl,
                direction="buy",
                globalTick=1,
                price=100.0,
                shares=1_000_000,
                commission=0.0,
                stampDuty=0.0,
                totalCost=100_000_000.00005,
                createdAt=1730000001000,
            ),
        }
    )
    sell_exact = TradeOpPushItem.model_validate(
        {
            "op_id": "22222222-2222-4222-8222-222222222222",
            "op_index": 1,
            "payloadVersion": 1,
            "payload": dict(
                t_sell_tpl,
                direction="sell",
                globalTick=2,
                price=100.0,
                shares=1_000_000,
                commission=0.0,
                stampDuty=50000.0,
                totalCost=99950000.0,
                createdAt=1730000002000,
            ),
        }
    )
    # 100_000_000.00005 passes 0.0001 quote tol yet makes Swift cash=-0.00005 < -1e-6 -> MUST 422!
    with pytest.raises(SyncError) as exc_swift:
        verify_record_and_fold(
            opening,
            RecordPayload.model_validate(
                dict(base_rec, profit=-50000.0, returnRate=-50000.0 / opening)
            ),
            [buy_over_cash, sell_exact],
            max_ops_per_record=100,
        )
    assert exc_swift.value.status_code == 422

    # Exact totalCost=100_000_000.0 at 100%-invested boundary succeeds cleanly
    buy_exact = TradeOpPushItem.model_validate(
        {
            "op_id": "11111111-1111-4111-8111-111111111111",
            "op_index": 0,
            "payloadVersion": 1,
            "payload": dict(buy_over_cash.payload.model_dump(), totalCost=100_000_000.0),
        }
    )
    next_cap = verify_record_and_fold(
        opening,
        RecordPayload.model_validate(
            dict(base_rec, profit=-50000.0, returnRate=-50000.0 / opening)
        ),
        [buy_exact, sell_exact],
        max_ops_per_record=100,
    )
    assert next_cap == opening - 50000.0

    # record.totalCapital drift within 1e-6 + buy totalCost within quote tol can still push Swift
    # cash (seeded from record.totalCapital) below -1e-6 while canonical cash stays >= -1e-6 -> 422.
    drift_opening = 10_000.0
    drift_rec_capital = drift_opening - 7.5e-7
    buy_drift = TradeOpPushItem.model_validate(
        {
            "op_id": "33333333-3333-4333-8333-333333333333",
            "op_index": 0,
            "payloadVersion": 1,
            "payload": dict(
                t_buy_tpl,
                direction="buy",
                globalTick=1,
                price=100.0,
                shares=100,
                commission=0.0,
                stampDuty=0.0,
                totalCost=10_000.0 + 5e-7,
                createdAt=1730000001000,
            ),
        }
    )
    sell_drift = TradeOpPushItem.model_validate(
        {
            "op_id": "44444444-4444-4444-8444-444444444444",
            "op_index": 1,
            "payloadVersion": 1,
            "payload": dict(
                t_sell_tpl,
                direction="sell",
                globalTick=2,
                price=100.0,
                shares=100,
                commission=0.0,
                stampDuty=5.0,
                totalCost=9995.0,
                createdAt=1730000002000,
            ),
        }
    )
    with pytest.raises(SyncError) as exc_swift_seed:
        verify_record_and_fold(
            drift_opening,
            RecordPayload.model_validate(
                dict(
                    base_rec,
                    totalCapital=drift_rec_capital,
                    profit=-5.0,
                    returnRate=-5.0 / drift_rec_capital,
                )
            ),
            [buy_drift, sell_drift],
            max_ops_per_record=100,
        )
    assert exc_swift_seed.value.status_code == 422

    # Altering returnRate by 5e-7 passes coarse 1e-6 tolerance yet breaches iOS 1e-7 endpoint guard -> 422.
    with pytest.raises(SyncError) as exc_swift_ret:
        verify_record_and_fold(
            opening,
            RecordPayload.model_validate(
                dict(base_rec, profit=-50000.0, returnRate=(-50000.0 / opening) + 5e-7)
            ),
            [buy_exact, sell_exact],
            max_ops_per_record=100,
        )
    assert exc_swift_ret.value.status_code == 422

    # Zero-trade record with unclamped totalCapital + profit < 0 passes loose tolerances yet fails TrainingEngine.make -> 422
    with pytest.raises(SyncError) as exc_neg_init_cash:
        verify_record_and_fold(
            1e-7,
            RecordPayload.model_validate(
                dict(base_rec, totalCapital=1e-7, buyCount=0, sellCount=0, profit=-2e-7, returnRate=0.0)
            ),
            [],
            max_ops_per_record=100,
        )
    assert exc_neg_init_cash.value.status_code == 422

    # Subnormal persisted totalCost=5e-324 on 100-share buy underflows swift_avg to 0.0 -> PositionManager invariant 422
    buy_underflow = TradeOpPushItem.model_validate(
        {
            "op_id": "55555555-5555-4555-8555-555555555555",
            "op_index": 0,
            "payloadVersion": 1,
            "payload": dict(
                t_buy_tpl,
                direction="buy",
                globalTick=1,
                price=1e-10,
                shares=100,
                commission=0.0,
                stampDuty=0.0,
                totalCost=5e-324,
                createdAt=1730000001000,
            ),
        }
    )
    sell_underflow = TradeOpPushItem.model_validate(
        {
            "op_id": "66666666-6666-4666-8666-666666666666",
            "op_index": 1,
            "payloadVersion": 1,
            "payload": dict(
                t_sell_tpl,
                direction="sell",
                globalTick=2,
                price=1e-10,
                shares=100,
                commission=0.0,
                stampDuty=0.0,
                totalCost=1e-8,
                createdAt=1730000002000,
            ),
        }
    )
    with pytest.raises(SyncError) as exc_underflow:
        verify_record_and_fold(
            100.0,
            RecordPayload.model_validate(dict(base_rec, totalCapital=100.0, profit=0.0, returnRate=0.0)),
            [buy_underflow, sell_underflow],
            max_ops_per_record=100,
        )
    assert exc_underflow.value.status_code == 422

    # Numeric overflow (10**400 -> OverflowError in float()) -> 422 validation_error
    with pytest.raises(SyncError) as exc_ov:
        parse_push_request(
            {
                "ops": [
                    {
                        "kind": "epoch_create",
                        "payloadVersion": 1,
                        "epoch_id": "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
                        "payload": dict(fix["validActiveEpoch"], initialCapital=10**400),
                    }
                ]
            },
            max_ops_per_push=10,
        )
    assert exc_ov.value.status_code == 422

    # Out-of-order contiguous [1, 0] trade_operations exact byte-for-byte retry -> idempotent
    async def _retry_reordered() -> None:
        settings = _make_settings()
        auth_repo = InMemoryAuthRepository()
        sync_repo = InMemorySyncSettledRepository(auth_repo=auth_repo)
        uid = await _create_test_user(auth_repo, "reorder-mem@example.com")
        neg = fix["negativeDrawdownRecord"]
        ep_id = neg["epoch_id"]
        await sync_repo.push_ops(
            uid,
            parse_push_request(
                {"ops": [{"kind": "epoch_create", "payloadVersion": 1, "epoch_id": ep_id, "payload": fix["validActiveEpoch"]}]},
                max_ops_per_push=settings.sync_max_ops_per_push,
            ),
            settings=settings,
        )
        reordered_rec = dict(
            neg,
            trade_operations=[neg["trade_operations"][1], neg["trade_operations"][0]],
        )
        req = parse_push_request(
            {"ops": [{"kind": "record_create", "payloadVersion": 1, **reordered_rec}]},
            max_ops_per_push=settings.sync_max_ops_per_push,
        )
        r1 = await sync_repo.push_ops(uid, req, settings=settings)
        r2 = await sync_repo.push_ops(uid, req, settings=settings)
        assert r1.results[0].status == "applied"
        assert r2.results[0].status == "idempotent"
        assert r2.results[0].sync_seq == r1.results[0].sync_seq

    asyncio.run(_retry_reordered())

    # HTTP route catches Python JSON integer digit-limit ValueError (>4300 digits) -> 422 no-store
    settings = _make_settings()
    auth_repo = InMemoryAuthRepository()
    sync_repo = InMemorySyncSettledRepository(auth_repo=auth_repo)
    lease_repo = InMemoryLeaseRepository()

    async def _mk_u() -> str:
        return await _create_test_user(auth_repo, "json-4500@example.com")

    uid = asyncio.run(_mk_u())
    import time
    tok = mint_access_token(settings, user_id=uid, auth_time=int(time.time()))
    main.app.dependency_overrides[routes.get_settings] = lambda: settings
    main.app.dependency_overrides[routes.get_rate_limiter] = lambda: None
    main.app.dependency_overrides[routes.get_repo] = lambda: lease_repo
    main.app.dependency_overrides[auth_routes.get_auth_repository] = lambda: auth_repo
    main.app.dependency_overrides[sync_settled_routes.get_sync_repo] = lambda: sync_repo
    try:
        async def _post_4500() -> None:
            transport = httpx.ASGITransport(app=main.app)
            async with httpx.AsyncClient(transport=transport, base_url="http://testserver") as client:
                huge_int_json = '{"ops":[{"kind":' + ("9" * 4500) + "}]}"
                resp = await client.post(
                    "/sync/settled/push",
                    content=huge_int_json.encode("utf-8"),
                    headers={"Authorization": f"Bearer {tok}", "Content-Type": "application/json"},
                )
                assert resp.status_code == 422 and resp.json()["error"] == "validation_error"
                assert resp.headers.get("cache-control") == "no-store"

                deep_json = ("[" * 1500) + ("]" * 1500)
                resp_deep = await client.post(
                    "/sync/settled/push",
                    content=deep_json.encode("utf-8"),
                    headers={"Authorization": f"Bearer {tok}", "Content-Type": "application/json"},
                )
                assert resp_deep.status_code == 422 and resp_deep.json()["error"] == "validation_error"
                assert resp_deep.headers.get("cache-control") == "no-store"

        asyncio.run(_post_4500())
    finally:
        main.app.dependency_overrides.clear()


def _make_v1_trade_op(
    *,
    op_id: str,
    op_index: int,
    global_tick: int,
    direction: str,
    price: float,
    shares: int,
    comm_rate: float,
    min_comm_enabled: bool,
    commission: float | None = None,
    stamp_duty: float | None = None,
    total_cost: float | None = None,
) -> dict:
    notional = price * shares
    exp_comm = max(5.0, notional * comm_rate) if min_comm_enabled else notional * comm_rate
    comm = exp_comm if commission is None else commission
    if direction == "buy":
        stamp = 0.0 if stamp_duty is None else stamp_duty
        tot = notional + comm if total_cost is None else total_cost
    else:
        exp_stamp = notional * 0.0005
        stamp = exp_stamp if stamp_duty is None else stamp_duty
        tot = (notional - comm) - stamp if total_cost is None else total_cost
    return {
        "op_id": op_id,
        "op_index": op_index,
        "payloadVersion": 1,
        "payload": {
            "globalTick": global_tick,
            "period": "daily",
            "direction": direction,
            "price": price,
            "shares": shares,
            "positionTier": "5/5",
            "commission": comm,
            "stampDuty": stamp,
            "totalCost": tot,
            "createdAt": 1730000001000 + op_index,
        },
    }


_UNSET = object()


def _make_v1_record_dict(
    *,
    epoch_id: str = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
    epoch_revision: int = 1,
    opening: float,
    closing: float,
    buy_count: int,
    sell_count: int,
    comm_rate: float,
    min_comm_enabled: bool,
    final_tick: int = 20,
    max_drawdown: float = 0.0,
    schema_version: int = 3,
    writer_version: int | None = 1,
    closing_cash: Any = _UNSET,
    profit: float | None = None,
    return_rate: float | None = None,
) -> dict:
    exp_profit = 0.0 if (closing - opening) == 0.0 else (closing - opening)
    exp_ret = 0.0 if (exp_profit / opening) == 0.0 else (exp_profit / opening)
    return {
        "trainingSetFilename": "000001.SZ_1756656000.ZIP",
        "trainingSetSchemaVersion": schema_version,
        "createdAt": 1730000010000,
        "stockCode": "000001.SZ",
        "stockName": "平安银行",
        "startYear": 2024,
        "startMonth": 6,
        "totalCapital": opening,
        "profit": exp_profit if profit is None else profit,
        "returnRate": exp_ret if return_rate is None else return_rate,
        "maxDrawdown": max_drawdown,
        "buyCount": buy_count,
        "sellCount": sell_count,
        "feeSnapshot": {
            "commissionRate": comm_rate,
            "minCommissionEnabled": min_comm_enabled,
        },
        "finalTick": final_tick,
        "epochId": epoch_id,
        "epochRevision": epoch_revision,
        "writerVersion": writer_version,
        "closingCash": closing if closing_cash is _UNSET else closing_cash,
    }


def test_b3_versioned_record_payload_guards_selective_omission_and_strict_retype():
    import hashlib
    from app.sync_settled_models import (
        EpochPayload,
        RecordPayload,
        SyncError,
        TradeOpPayload,
        canonical_json_bytes_text,
        epoch_payload_to_canonical_dict,
        record_payload_to_canonical_dict,
        retype_epoch_payload_from_jsonb,
        retype_record_payload_from_jsonb,
        retype_trade_op_payload_from_jsonb,
        trade_op_payload_to_canonical_dict,
    )
    from app.sync_settled_repo import _digest_record_create_inputs

    fix = _load_fixture()
    assert fix["contractVersion"] == "1.26"

    # Legacy fixture digests must match committed HEAD hashes byte-for-byte
    expected_digests = {
        "negativeDrawdownRecord": (
            "3c2a1a406fd54c5fc7ea194a58fb7bd4dbbb575fcfb9da3c3c7b179c26a3e664",
            "930ce22bb7479591a5095b90988e525de048f9798980775ae2185c10af7a0a64",
        ),
        "highNotionalMinCommRecord": (
            "0bbebe03fe5c6501b2d46f309f1d2d656006affe73b561771b8ea7c70a1f0a88",
            "4ebfe16c2da8374361add1e1b2cee1a436f0a142e269b228bb6f2ed5a651cc3d",
        ),
    }
    for key, (exp_rec_sha, exp_req_sha) in expected_digests.items():
        item = fix[key]
        rec = RecordPayload.model_validate(item["record"])
        rec_canon = record_payload_to_canonical_dict(rec)
        rec_text, _ = canonical_json_bytes_text(rec_canon)
        assert hashlib.sha256(rec_text.encode("utf-8")).hexdigest() == exp_rec_sha
        http_dump_text, _ = canonical_json_bytes_text(rec.model_dump())
        assert hashlib.sha256(http_dump_text.encode("utf-8")).hexdigest() == exp_rec_sha
        ops_canon = [
            (o["op_id"], o["op_index"], trade_op_payload_to_canonical_dict(TradeOpPayload.model_validate(o["payload"])))
            for o in item["trade_operations"]
        ]
        assert (
            _digest_record_create_inputs(item["record_id"], item["epoch_id"], item["epoch_revision"], rec_canon, ops_canon)
            == exp_req_sha
        )
        # Explicit null inputs on legacy new fields treated identically to omitted
        rec_explicit_null = RecordPayload.model_validate(
            {**item["record"], "closingCash": None, "writerVersion": None}
        )
        assert "closingCash" not in rec_explicit_null.model_dump()
        assert "writerVersion" not in rec_explicit_null.model_dump()
        assert "closingCash" not in rec_explicit_null.model_dump(mode="json")
        assert "writerVersion" not in rec_explicit_null.model_dump(mode="json")
        assert record_payload_to_canonical_dict(rec_explicit_null) == rec_canon
        # JSONB explicit null on new fields selectively omitted while preserving other explicit null keys
        retyped_with_null_new = retype_record_payload_from_jsonb(
            {**json.loads(rec_text), "closingCash": None, "writerVersion": None}
        )
        assert retyped_with_null_new == rec_canon

    # Existing explicit null keys (e.g. EpochPayload endedAt/customName/note) MUST NOT be stripped globally
    ep = EpochPayload.model_validate(fix["validActiveEpoch"])
    ep_dump = ep.model_dump()
    assert "endedAt" in ep_dump and ep_dump["endedAt"] is None
    ep_canon = epoch_payload_to_canonical_dict(ep)
    assert "endedAt" in ep_canon and ep_canon["endedAt"] is None
    ep_null = EpochPayload.model_validate({**fix["validActiveEpoch"], "customName": None, "note": None})
    assert ep_null.model_dump()["customName"] is None
    assert ep_null.model_dump()["note"] is None
    assert retype_epoch_payload_from_jsonb({"epochNumber": 1, "customName": None, "note": None, "initialCapital": 1000.0, "startedAt": 1, "endedAt": None, "status": "active", "revision": 1})["endedAt"] is None

    # Valid v1 RecordPayload (incl. closingCash == -0.0 -> normalized +0.0)
    base_v1 = _make_v1_record_dict(
        opening=100000.0,
        closing=-0.0,
        buy_count=0,
        sell_count=0,
        comm_rate=0.0,
        min_comm_enabled=False,
    )
    parsed_v1 = RecordPayload.model_validate(base_v1)
    dumped_v1 = parsed_v1.model_dump()
    assert dumped_v1["writerVersion"] == 1
    assert dumped_v1["closingCash"] == 0.0 and repr(dumped_v1["closingCash"]) == "0.0"

    # Pairing, schemaVersion==3, StrictInt, finite nonnegative closingCash guards
    bad_records = [
        {**base_v1, "closingCash": None},  # half-paired writerVersion=1 without closingCash
        {**base_v1, "writerVersion": None},  # half-paired closingCash without writerVersion
        {**base_v1, "trainingSetSchemaVersion": 2},  # v1 only allowed on schemaVersion=3
        {**base_v1, "writerVersion": True},  # bool rejected by StrictInt
        {**base_v1, "writerVersion": "1"},  # string rejected
        {**base_v1, "writerVersion": 1.0},  # float rejected
        {**base_v1, "writerVersion": 2},  # unsupported version
        {**base_v1, "writerVersion": 0},
        {**base_v1, "closingCash": -0.0001},
        {**base_v1, "closingCash": float("nan")},
        {**base_v1, "closingCash": float("inf")},
        {**base_v1, "closingCash": True},
        {**base_v1, "closingCash": "0.0"},
        {**base_v1, "maxDrawdown": -1.0 - 5e-7},  # v1 strict -1.0 <= maxDrawdown <= 0.0
    ]
    for bad in bad_records:
        with pytest.raises(SyncError) as exc_bad:
            RecordPayload.model_validate(bad)
        assert exc_bad.value.status_code == 422

    # Legacy maxDrawdown -1.0 - 5e-7 still accepted when writerVersion is None
    leg_dd = RecordPayload.model_validate(
        {
            **fix["negativeDrawdownRecord"]["record"],
            "maxDrawdown": -1.0 - 5e-7,
            "closingCash": None,
            "writerVersion": None,
        }
    )
    assert "closingCash" not in leg_dd.model_dump()

    # Strict raw JSONB retyping (no implicit coercion)
    valid_rec_jsonb = record_payload_to_canonical_dict(parsed_v1)
    assert retype_record_payload_from_jsonb(valid_rec_jsonb) == valid_rec_jsonb
    for bad_jsonb in (
        {**valid_rec_jsonb, "writerVersion": True},
        {**valid_rec_jsonb, "writerVersion": "1"},
        {**valid_rec_jsonb, "writerVersion": 1.0},
        {**valid_rec_jsonb, "writerVersion": 2},
        {**valid_rec_jsonb, "closingCash": "0.0"},
        {**valid_rec_jsonb, "closingCash": True},
        {**valid_rec_jsonb, "closingCash": -1.0},
        {**valid_rec_jsonb, "closingCash": None},  # half-paired in DB
        {**valid_rec_jsonb, "writerVersion": None},  # half-paired in DB
        {**valid_rec_jsonb, "trainingSetSchemaVersion": "3"},
        {**valid_rec_jsonb, "buyCount": True},
        {**valid_rec_jsonb, "feeSnapshot": {"commissionRate": 0.0, "minCommissionEnabled": "false"}},
        {**valid_rec_jsonb, "feeSnapshot": {"commissionRate": 0.0, "minCommissionEnabled": 1}},
    ):
        with pytest.raises((SyncError, ValueError)):
            retype_record_payload_from_jsonb(bad_jsonb)

    with pytest.raises((SyncError, ValueError)):
        retype_trade_op_payload_from_jsonb(
            {**fix["negativeDrawdownRecord"]["trade_operations"][0]["payload"], "shares": "100"}
        )


def test_b3_exact_v1_fold_c1_to_c5_and_tamper_guards():
    import math
    from app.sync_settled_models import (
        INT32_MAX,
        RecordPayload,
        SyncError,
        TradeOpPushItem,
        verify_record_and_fold,
    )

    # C1: 1e20 buy 1_000_000 @ 1e14 -> sell @ 0.0001 yields 99.95; @ 0.02 yields 19990.0
    for sell_price, expected_closing in ((0.0001, 99.95), (0.02, 19990.0)):
        opening = 1e20
        ops = [
            TradeOpPushItem.model_validate(
                _make_v1_trade_op(
                    op_id="30000000-0000-4000-8000-000000000001",
                    op_index=0,
                    global_tick=0,
                    direction="buy",
                    price=1e14,
                    shares=1_000_000,
                    comm_rate=0.0,
                    min_comm_enabled=False,
                )
            ),
            TradeOpPushItem.model_validate(
                _make_v1_trade_op(
                    op_id="30000000-0000-4000-8000-000000000002",
                    op_index=1,
                    global_tick=1,
                    direction="sell",
                    price=sell_price,
                    shares=1_000_000,
                    comm_rate=0.0,
                    min_comm_enabled=False,
                )
            ),
        ]
        rec = RecordPayload.model_validate(
            _make_v1_record_dict(
                opening=opening,
                closing=expected_closing,
                buy_count=1,
                sell_count=1,
                comm_rate=0.0,
                min_comm_enabled=False,
                final_tick=1,
                max_drawdown=-0.99,
            )
        )
        folded = verify_record_and_fold(opening, rec, ops, max_ops_per_record=2000)
        assert folded == expected_closing

    # C2: negative sell proceeds (100 @ 0.01, min_comm=5, stamp=0.0005 => proceeds=-4.0005)
    # opening=10015 -> after buy 100@100 (cost=10005) cash=10.0 -> after sell cash=5.9995 ACCEPT
    # opening=10007 -> after buy cash=2.0 -> after sell cash=-2.0005 REJECT 422
    c2_ops = [
        TradeOpPushItem.model_validate(
            _make_v1_trade_op(
                op_id="31000000-0000-4000-8000-000000000001",
                op_index=0,
                global_tick=0,
                direction="buy",
                price=100.0,
                shares=100,
                comm_rate=0.00025,
                min_comm_enabled=True,
            )
        ),
        TradeOpPushItem.model_validate(
            _make_v1_trade_op(
                op_id="31000000-0000-4000-8000-000000000002",
                op_index=1,
                global_tick=1,
                direction="sell",
                price=0.01,
                shares=100,
                comm_rate=0.00025,
                min_comm_enabled=True,
            )
        ),
    ]
    assert c2_ops[1].payload.totalCost == (1.0 - 5.0) - (1.0 * 0.0005)
    assert c2_ops[1].payload.totalCost < 0.0
    c2_ok_closing = 10.0 + c2_ops[1].payload.totalCost
    c2_ok_rec = RecordPayload.model_validate(
        _make_v1_record_dict(
            opening=10015.0,
            closing=c2_ok_closing,
            buy_count=1,
            sell_count=1,
            comm_rate=0.00025,
            min_comm_enabled=True,
            final_tick=1,
            max_drawdown=-0.99,
        )
    )
    assert verify_record_and_fold(10015.0, c2_ok_rec, c2_ops, max_ops_per_record=2000) == c2_ok_closing

    c2_bad_rec = RecordPayload.model_validate(
        _make_v1_record_dict(
            opening=10007.0,
            closing=0.0,
            buy_count=1,
            sell_count=1,
            comm_rate=0.00025,
            min_comm_enabled=True,
            final_tick=1,
            max_drawdown=-1.0,
        )
    )
    with pytest.raises(SyncError) as exc_c2:
        verify_record_and_fold(10007.0, c2_bad_rec, c2_ops, max_ops_per_record=2000)
    assert exc_c2.value.status_code == 422

    # C3: exact opening equality (reject 100000.nextDown & 5e-7 drift under v1, preserve legacy tolerance)
    c3_base = RecordPayload.model_validate(
        _make_v1_record_dict(
            opening=100_000.0,
            closing=100_000.0,
            buy_count=0,
            sell_count=0,
            comm_rate=0.0,
            min_comm_enabled=False,
        )
    )
    for bad_open in (math.nextafter(100_000.0, 0.0), 100_000.0 + 5e-7):
        with pytest.raises(SyncError) as exc_c3:
            verify_record_and_fold(bad_open, c3_base, [], max_ops_per_record=2000)
        assert exc_c3.value.status_code == 409 and exc_c3.value.code == "capital_chain_conflict"

    # C4: 2^40 -> 7*2^35 + 2^-14 exact 53-bit mantissa
    opening_c4 = float(1 << 40)
    buy_price_c4 = float(1 << 33)
    sell_price_c4 = ((2.0**-14) / (1.0 - 0.0005)) / 100.0
    ops_c4 = [
        TradeOpPushItem.model_validate(
            _make_v1_trade_op(
                op_id="32000000-0000-4000-8000-000000000001",
                op_index=0,
                global_tick=0,
                direction="buy",
                price=buy_price_c4,
                shares=100,
                comm_rate=0.0,
                min_comm_enabled=False,
            )
        ),
        TradeOpPushItem.model_validate(
            _make_v1_trade_op(
                op_id="32000000-0000-4000-8000-000000000002",
                op_index=1,
                global_tick=1,
                direction="sell",
                price=sell_price_c4,
                shares=100,
                comm_rate=0.0,
                min_comm_enabled=False,
            )
        ),
    ]
    target_c4 = 7.0 * float(1 << 35) + (2.0**-14)
    rec_c4 = RecordPayload.model_validate(
        _make_v1_record_dict(
            opening=opening_c4,
            closing=target_c4,
            buy_count=1,
            sell_count=1,
            comm_rate=0.0,
            min_comm_enabled=False,
            final_tick=1,
            max_drawdown=-0.5,
        )
    )
    assert verify_record_and_fold(opening_c4, rec_c4, ops_c4, max_ops_per_record=2000) == target_c4

    # C5: 0 ops valid with opening preserved and maxDrawdown == 0.0; forged drawdown != 0 rejected
    assert verify_record_and_fold(100_000.0, c3_base, [], max_ops_per_record=2000) == 100_000.0
    bad_zero_dd = RecordPayload.model_validate(
        _make_v1_record_dict(
            opening=100_000.0,
            closing=100_000.0,
            buy_count=0,
            sell_count=0,
            comm_rate=0.0,
            min_comm_enabled=False,
            max_drawdown=-0.01,
        )
    )
    with pytest.raises(SyncError) as exc_zdd:
        verify_record_and_fold(100_000.0, bad_zero_dd, [], max_ops_per_record=2000)
    assert exc_zdd.value.status_code == 422

    # Tamper checks on v1: forged closingCash (1 ULP), profit (1 ULP), returnRate (1 ULP), counts, fee (1e-9), tick > finalTick
    base_ops = [
        TradeOpPushItem.model_validate(
            _make_v1_trade_op(
                op_id="33000000-0000-4000-8000-000000000001",
                op_index=0,
                global_tick=1,
                direction="buy",
                price=10.0,
                shares=1000,
                comm_rate=0.00025,
                min_comm_enabled=True,
            )
        ),
        TradeOpPushItem.model_validate(
            _make_v1_trade_op(
                op_id="33000000-0000-4000-8000-000000000002",
                op_index=1,
                global_tick=5,
                direction="sell",
                price=12.0,
                shares=1000,
                comm_rate=0.00025,
                min_comm_enabled=True,
            )
        ),
    ]
    exact_closing = (100_000.0 - base_ops[0].payload.totalCost) + base_ops[1].payload.totalCost
    exact_profit = exact_closing - 100_000.0
    exact_ret = exact_profit / 100_000.0
    tamper_cases = [
        _make_v1_record_dict(
            opening=100_000.0,
            closing=math.nextafter(exact_closing, 0.0),
            profit=exact_profit,
            return_rate=exact_ret,
            buy_count=1,
            sell_count=1,
            comm_rate=0.00025,
            min_comm_enabled=True,
            final_tick=5,
        ),
        _make_v1_record_dict(
            opening=100_000.0,
            closing=exact_closing,
            profit=math.nextafter(exact_profit, 0.0),
            return_rate=exact_ret,
            buy_count=1,
            sell_count=1,
            comm_rate=0.00025,
            min_comm_enabled=True,
            final_tick=5,
        ),
        _make_v1_record_dict(
            opening=100_000.0,
            closing=exact_closing,
            profit=exact_profit,
            return_rate=math.nextafter(exact_ret, 0.0),
            buy_count=1,
            sell_count=1,
            comm_rate=0.00025,
            min_comm_enabled=True,
            final_tick=5,
        ),
        _make_v1_record_dict(
            opening=100_000.0,
            closing=exact_closing,
            buy_count=2,
            sell_count=0,
            comm_rate=0.00025,
            min_comm_enabled=True,
            final_tick=5,
        ),
        _make_v1_record_dict(
            opening=100_000.0,
            closing=exact_closing,
            buy_count=1,
            sell_count=1,
            comm_rate=0.00025,
            min_comm_enabled=True,
            final_tick=4,  # op.globalTick=5 > finalTick=4
        ),
    ]
    for bad_d in tamper_cases:
        with pytest.raises(SyncError) as exc_t:
            verify_record_and_fold(100_000.0, RecordPayload.model_validate(bad_d), base_ops, max_ops_per_record=2000)
        assert exc_t.value.status_code == 422

    # Tiny commission drift (1e-9) rejected under v1 exact mode
    drifted_buy = TradeOpPushItem.model_validate(
        _make_v1_trade_op(
            op_id="33000000-0000-4000-8000-000000000001",
            op_index=0,
            global_tick=1,
            direction="buy",
            price=10.0,
            shares=1000,
            comm_rate=0.00025,
            min_comm_enabled=True,
            commission=5.0 + 1e-9,
            total_cost=10005.0 + 1e-9,
        )
    )
    ok_rec = RecordPayload.model_validate(
        _make_v1_record_dict(
            opening=100_000.0,
            closing=exact_closing,
            buy_count=1,
            sell_count=1,
            comm_rate=0.00025,
            min_comm_enabled=True,
            final_tick=5,
        )
    )
    with pytest.raises(SyncError) as exc_fee:
        verify_record_and_fold(100_000.0, ok_rec, [drifted_buy, base_ops[1]], max_ops_per_record=2000)
    assert exc_fee.value.status_code == 422

    # INT32 share bound in TradeOpPayload & verify_record_and_fold
    with pytest.raises(SyncError) as exc_sh:
        TradeOpPushItem.model_validate(
            _make_v1_trade_op(
                op_id="34000000-0000-4000-8000-000000000001",
                op_index=0,
                global_tick=0,
                direction="buy",
                price=1.0,
                shares=INT32_MAX + 1,
                comm_rate=0.0,
                min_comm_enabled=False,
            )
        )
    assert exc_sh.value.status_code == 422

    # Left-associative exactness: (notional - commission) - stampDuty != notional - (commission + stampDuty)
    la_buy = TradeOpPushItem.model_validate(
        _make_v1_trade_op(
            op_id="36000000-0000-4000-8000-000000000001",
            op_index=0,
            global_tick=0,
            direction="buy",
            price=0.01,
            shares=100,
            comm_rate=0.00025,
            min_comm_enabled=False,
        )
    )
    la_sell_ok = TradeOpPushItem.model_validate(
        _make_v1_trade_op(
            op_id="36000000-0000-4000-8000-000000000002",
            op_index=1,
            global_tick=1,
            direction="sell",
            price=0.01,
            shares=100,
            comm_rate=0.00025,
            min_comm_enabled=False,
        )
    )
    left_val = (1.0 - (1.0 * 0.00025)) - (1.0 * 0.0005)
    right_val = 1.0 - ((1.0 * 0.00025) + (1.0 * 0.0005))
    assert left_val != right_val and la_sell_ok.payload.totalCost == left_val
    la_closing = (1000.0 - la_buy.payload.totalCost) + left_val
    la_rec = RecordPayload.model_validate(
        _make_v1_record_dict(
            opening=1000.0,
            closing=la_closing,
            buy_count=1,
            sell_count=1,
            comm_rate=0.00025,
            min_comm_enabled=False,
            final_tick=1,
        )
    )
    assert verify_record_and_fold(1000.0, la_rec, [la_buy, la_sell_ok], max_ops_per_record=2000) == la_closing
    la_sell_right = TradeOpPushItem.model_validate(
        _make_v1_trade_op(
            op_id="36000000-0000-4000-8000-000000000002",
            op_index=1,
            global_tick=1,
            direction="sell",
            price=0.01,
            shares=100,
            comm_rate=0.00025,
            min_comm_enabled=False,
            total_cost=right_val,
        )
    )
    with pytest.raises(SyncError) as exc_assoc:
        verify_record_and_fold(1000.0, la_rec, [la_buy, la_sell_right], max_ops_per_record=2000)
    assert exc_assoc.value.status_code == 422

    # Cumulative shares > INT32_MAX (4e9) accepted in v1 up to INT64_MAX; single-op > INT32_MAX still rejected.
    # Exact cross-language fixture matching Swift LedgerKernelTests (opening=1e12, zero commission, price=1.0).
    big_ops = [
        TradeOpPushItem.model_validate(
            _make_v1_trade_op(
                op_id="37000000-0000-4000-8000-000000000001",
                op_index=0,
                global_tick=0,
                direction="buy",
                price=1.0,
                shares=2_000_000_000,
                comm_rate=0.0,
                min_comm_enabled=False,
            )
        ),
        TradeOpPushItem.model_validate(
            _make_v1_trade_op(
                op_id="37000000-0000-4000-8000-000000000002",
                op_index=1,
                global_tick=1,
                direction="buy",
                price=1.0,
                shares=2_000_000_000,
                comm_rate=0.0,
                min_comm_enabled=False,
            )
        ),
        TradeOpPushItem.model_validate(
            _make_v1_trade_op(
                op_id="37000000-0000-4000-8000-000000000003",
                op_index=2,
                global_tick=2,
                direction="sell",
                price=1.0,
                shares=2_000_000_000,
                comm_rate=0.0,
                min_comm_enabled=False,
            )
        ),
        TradeOpPushItem.model_validate(
            _make_v1_trade_op(
                op_id="37000000-0000-4000-8000-000000000004",
                op_index=3,
                global_tick=3,
                direction="sell",
                price=1.0,
                shares=2_000_000_000,
                comm_rate=0.0,
                min_comm_enabled=False,
            )
        ),
    ]
    big_rec = RecordPayload.model_validate(
        _make_v1_record_dict(
            opening=1e12,
            closing=999_998_000_000.0,
            buy_count=2,
            sell_count=2,
            comm_rate=0.0,
            min_comm_enabled=False,
            final_tick=3,
            max_drawdown=-2e-6,
        )
    )
    assert verify_record_and_fold(1e12, big_rec, big_ops, max_ops_per_record=2000) == 999_998_000_000.0

    # Strict single-op shares > INT32_MAX rejected at payload validation
    with pytest.raises(SyncError) as exc_single_sh:
        TradeOpPushItem.model_validate(
            _make_v1_trade_op(
                op_id="37000000-0000-4000-8000-000000000005",
                op_index=0,
                global_tick=0,
                direction="buy",
                price=1.0,
                shares=INT32_MAX + 100,
                comm_rate=0.0,
                min_comm_enabled=False,
            )
        )
    assert exc_single_sh.value.status_code == 422

    # Cumulative INT64_MAX overflow guard preserved
    from app.sync_settled_models import INT64_MAX, _FoldTrackers, _apply_fold_buy_op

    near_max = _FoldTrackers(cash=1e12, swift_cash=1e12, shares=INT64_MAX - 100, average_cost=1.0, total_invested=1.0, swift_avg=1.0, swift_invested=1.0)
    near_op = TradeOpPushItem.model_validate(
        _make_v1_trade_op(
            op_id="37000000-0000-4000-8000-000000000006",
            op_index=0,
            global_tick=0,
            direction="buy",
            price=1.0,
            shares=200,
            comm_rate=0.0,
            min_comm_enabled=False,
        )
    ).payload
    with pytest.raises(SyncError) as exc_int64_ovf:
        _apply_fold_buy_op(near_max, near_op, 200.0, 0.0, exact_v1=True)
    assert exc_int64_ovf.value.status_code == 422 and exc_int64_ovf.value.code == "validation_error"

    # Non-finite terminal returnRate overflow check
    tiny_open = 1e-308
    zero_rec_bad = RecordPayload.model_validate(
        _make_v1_record_dict(
            opening=tiny_open,
            closing=tiny_open,
            buy_count=0,
            sell_count=0,
            comm_rate=0.0,
            min_comm_enabled=False,
            final_tick=1,
        )
    )
    assert verify_record_and_fold(tiny_open, zero_rec_bad, [], max_ops_per_record=2000) == tiny_open
    big_close_ops = [
        TradeOpPushItem.model_validate(
            _make_v1_trade_op(
                op_id="35000000-0000-4000-8000-000000000001",
                op_index=0,
                global_tick=0,
                direction="buy",
                price=tiny_open / 100.0,
                shares=100,
                comm_rate=0.0,
                min_comm_enabled=False,
                total_cost=tiny_open,
            )
        ),
        TradeOpPushItem.model_validate(
            _make_v1_trade_op(
                op_id="35000000-0000-4000-8000-000000000002",
                op_index=1,
                global_tick=1,
                direction="sell",
                price=1e10,
                shares=100,
                comm_rate=0.0,
                min_comm_enabled=False,
                stamp_duty=1e12 * 0.0005,
                total_cost=1e12 - (1e12 * 0.0005),
            )
        ),
    ]
    with pytest.raises(SyncError) as exc_nf:
        RecordPayload.model_validate(
            _make_v1_record_dict(
                opening=tiny_open,
                closing=big_close_ops[1].payload.totalCost,
                buy_count=1,
                sell_count=1,
                comm_rate=0.0,
                min_comm_enabled=False,
                final_tick=1,
            )
        )
    assert exc_nf.value.status_code == 422


def test_b3_http_post_get_v1_c1_explicit_null_and_version_mutation_digest_conflict():
    import time
    from fastapi.testclient import TestClient
    from app import auth_routes, main, routes, sync_settled_routes
    from app.auth_repo import InMemoryAuthRepository
    from app.auth import mint_access_token
    from app.sync_settled_repo import InMemorySyncSettledRepository
    from app.lease_repo import InMemoryLeaseRepository

    fix = _load_fixture()
    settings = _make_settings()
    auth_repo = InMemoryAuthRepository()
    sync_repo = InMemorySyncSettledRepository(auth_repo=auth_repo)
    lease_repo = InMemoryLeaseRepository()
    uid = asyncio.run(_create_test_user(auth_repo, "b3-v1-http@example.com"))
    tok = mint_access_token(settings, user_id=uid, auth_time=int(time.time()))
    headers = {"Authorization": f"Bearer {tok}"}

    orig = dict(main.app.dependency_overrides)
    main.app.dependency_overrides[routes.get_settings] = lambda: settings
    main.app.dependency_overrides[routes.get_rate_limiter] = lambda: None
    main.app.dependency_overrides[routes.get_repo] = lambda: lease_repo
    main.app.dependency_overrides[auth_routes.get_auth_repository] = lambda: auth_repo
    main.app.dependency_overrides[sync_settled_routes.get_sync_repo] = lambda: sync_repo
    try:
        client = TestClient(main.app, raise_server_exceptions=False)

        # 1) C1 HTTP POST/GET roundtrip: 1e20 -> 99.95 advances epoch capital without K-line files
        ep_c1 = "bbbbbbbb-bbbb-4bbb-8bbb-000000000001"
        r_ep = client.post(
            "/sync/settled/push",
            headers=headers,
            json={
                "ops": [
                    {
                        "kind": "epoch_create",
                        "payloadVersion": 1,
                        "epoch_id": ep_c1,
                        "payload": {**fix["validActiveEpoch"], "initialCapital": 1e20},
                    }
                ]
            },
        )
        assert r_ep.status_code == 200, r_ep.text
        c1_ops = [
            _make_v1_trade_op(
                op_id="40000000-0000-4000-8000-000000000001",
                op_index=0,
                global_tick=0,
                direction="buy",
                price=1e14,
                shares=1_000_000,
                comm_rate=0.0,
                min_comm_enabled=False,
            ),
            _make_v1_trade_op(
                op_id="40000000-0000-4000-8000-000000000002",
                op_index=1,
                global_tick=1,
                direction="sell",
                price=0.0001,
                shares=1_000_000,
                comm_rate=0.0,
                min_comm_enabled=False,
            ),
        ]
        c1_rec = _make_v1_record_dict(
            epoch_id=ep_c1,
            epoch_revision=1,
            opening=1e20,
            closing=99.95,
            buy_count=1,
            sell_count=1,
            comm_rate=0.0,
            min_comm_enabled=False,
            final_tick=1,
            max_drawdown=-0.99,
        )
        rec_c1_id = "41000000-0000-4000-8000-000000000001"
        r_push_c1 = client.post(
            "/sync/settled/push",
            headers=headers,
            json={
                "ops": [
                    {
                        "kind": "record_create",
                        "payloadVersion": 1,
                        "record_id": rec_c1_id,
                        "epoch_id": ep_c1,
                        "epoch_revision": 1,
                        "record": c1_rec,
                        "trade_operations": c1_ops,
                    }
                ]
            },
        )
        assert r_push_c1.status_code == 200, r_push_c1.text

        # Follow-up 0-op v1 record on same epoch proves authoritative opening capital advanced to 99.95!
        rec_c1_next_id = "41000000-0000-4000-8000-000000000002"
        r_push_next = client.post(
            "/sync/settled/push",
            headers=headers,
            json={
                "ops": [
                    {
                        "kind": "record_create",
                        "payloadVersion": 1,
                        "record_id": rec_c1_next_id,
                        "epoch_id": ep_c1,
                        "epoch_revision": 1,
                        "record": _make_v1_record_dict(
                            epoch_id=ep_c1,
                            epoch_revision=1,
                            opening=99.95,
                            closing=99.95,
                            buy_count=0,
                            sell_count=0,
                            comm_rate=0.0,
                            min_comm_enabled=False,
                            final_tick=1,
                            max_drawdown=0.0,
                        ),
                        "trade_operations": [],
                    }
                ]
            },
        )
        assert r_push_next.status_code == 200, r_push_next.text

        # Identical v1 retry -> idempotent; same-key version mutation (v1 -> legacy None) -> 409 record_id_conflict
        r_idem = client.post(
            "/sync/settled/push",
            headers=headers,
            json={
                "ops": [
                    {
                        "kind": "record_create",
                        "payloadVersion": 1,
                        "record_id": rec_c1_next_id,
                        "epoch_id": ep_c1,
                        "epoch_revision": 1,
                        "record": _make_v1_record_dict(
                            epoch_id=ep_c1,
                            epoch_revision=1,
                            opening=99.95,
                            closing=99.95,
                            buy_count=0,
                            sell_count=0,
                            comm_rate=0.0,
                            min_comm_enabled=False,
                            final_tick=1,
                            max_drawdown=0.0,
                        ),
                        "trade_operations": [],
                    }
                ]
            },
        )
        assert r_idem.status_code == 200 and r_idem.json()["results"][0]["status"] == "idempotent"

        r_mut = client.post(
            "/sync/settled/push",
            headers=headers,
            json={
                "ops": [
                    {
                        "kind": "record_create",
                        "payloadVersion": 1,
                        "record_id": rec_c1_next_id,
                        "epoch_id": ep_c1,
                        "epoch_revision": 1,
                        "record": _make_v1_record_dict(
                            epoch_id=ep_c1,
                            epoch_revision=1,
                            opening=99.95,
                            closing=99.95,
                            buy_count=0,
                            sell_count=0,
                            comm_rate=0.0,
                            min_comm_enabled=False,
                            final_tick=1,
                            max_drawdown=0.0,
                            writer_version=None,
                            closing_cash=None,
                        ),
                        "trade_operations": [],
                    }
                ]
            },
        )
        assert r_mut.status_code == 409 and r_mut.json()["error"] == "record_id_conflict"

        # 2) Legacy record pushed with explicit null writerVersion/closingCash -> pulled without those keys while epochs keep endedAt=null
        uid_leg = asyncio.run(_create_test_user(auth_repo, "b3-leg-http@example.com"))
        tok_leg = mint_access_token(settings, user_id=uid_leg, auth_time=int(time.time()))
        headers_leg = {"Authorization": f"Bearer {tok_leg}"}
        ep_leg = "bbbbbbbb-bbbb-4bbb-8bbb-000000000002"
        assert (
            client.post(
                "/sync/settled/push",
                headers=headers_leg,
                json={"ops": [{"kind": "epoch_create", "payloadVersion": 1, "epoch_id": ep_leg, "payload": fix["validActiveEpoch"]}]},
            ).status_code
            == 200
        )
        neg = fix["negativeDrawdownRecord"]
        r_leg = client.post(
            "/sync/settled/push",
            headers=headers_leg,
            json={
                "ops": [
                    {
                        "kind": "record_create",
                        "payloadVersion": 1,
                        "record_id": neg["record_id"],
                        "epoch_id": ep_leg,
                        "epoch_revision": 1,
                        "record": {**neg["record"], "epochId": ep_leg, "closingCash": None, "writerVersion": None},
                        "trade_operations": neg["trade_operations"],
                    }
                ]
            },
        )
        assert r_leg.status_code == 200, r_leg.text

        # Same-key version mutation (legacy None -> v1) MUST trigger 409 record_id_conflict
        r_mut2 = client.post(
            "/sync/settled/push",
            headers=headers_leg,
            json={
                "ops": [
                    {
                        "kind": "record_create",
                        "payloadVersion": 1,
                        "record_id": neg["record_id"],
                        "epoch_id": ep_leg,
                        "epoch_revision": 1,
                        "record": {
                            **neg["record"],
                            "epochId": ep_leg,
                            "closingCash": 100000.0 + neg["record"]["profit"],
                            "writerVersion": 1,
                        },
                        "trade_operations": neg["trade_operations"],
                    }
                ]
            },
        )
        assert r_mut2.status_code == 409 and r_mut2.json()["error"] == "record_id_conflict"

        # Real HTTP GET /sync/settled/pull check (v1 + legacy users)
        r_pull = client.get("/sync/settled/pull", headers=headers, params={"since_seq": 0, "limit": 50})
        assert r_pull.status_code == 200, r_pull.text
        by_rec = {item["record_id"]: item["payload"] for item in r_pull.json()["records"]}
        assert by_rec[rec_c1_id]["writerVersion"] == 1 and by_rec[rec_c1_id]["closingCash"] == 99.95

        r_pull_leg = client.get("/sync/settled/pull", headers=headers_leg, params={"since_seq": 0, "limit": 50})
        assert r_pull_leg.status_code == 200, r_pull_leg.text
        leg_body = r_pull_leg.json()
        by_rec_leg = {item["record_id"]: item["payload"] for item in leg_body["records"]}
        assert "writerVersion" not in by_rec_leg[neg["record_id"]]
        assert "closingCash" not in by_rec_leg[neg["record_id"]]
        by_ep = {item["epoch_id"]: item["payload"] for item in leg_body["epochs"]}
        assert "endedAt" in by_ep[ep_leg] and by_ep[ep_leg]["endedAt"] is None
        # 3) HTTP push/pull parity for 4e9 cumulative shares (1e12, zero commission, 2e9 buy x2 + sell x2 -> 999_998_000_000.0)
        uid_4e9 = asyncio.run(_create_test_user(auth_repo, "b3-4e9-http@example.com"))
        tok_4e9 = mint_access_token(settings, user_id=uid_4e9, auth_time=int(time.time()))
        headers_4e9 = {"Authorization": f"Bearer {tok_4e9}"}
        ep_4e9 = "bbbbbbbb-bbbb-4bbb-8bbb-000000000003"
        assert (
            client.post(
                "/sync/settled/push",
                headers=headers_4e9,
                json={"ops": [{"kind": "epoch_create", "payloadVersion": 1, "epoch_id": ep_4e9, "payload": {**fix["validActiveEpoch"], "initialCapital": 1e12}}]},
            ).status_code
            == 200
        )
        ops_4e9 = [
            _make_v1_trade_op(
                op_id="42000000-0000-4000-8000-000000000001",
                op_index=0, global_tick=0, direction="buy", price=1.0, shares=2_000_000_000, comm_rate=0.0, min_comm_enabled=False,
            ),
            _make_v1_trade_op(
                op_id="42000000-0000-4000-8000-000000000002",
                op_index=1, global_tick=1, direction="buy", price=1.0, shares=2_000_000_000, comm_rate=0.0, min_comm_enabled=False,
            ),
            _make_v1_trade_op(
                op_id="42000000-0000-4000-8000-000000000003",
                op_index=2, global_tick=2, direction="sell", price=1.0, shares=2_000_000_000, comm_rate=0.0, min_comm_enabled=False,
            ),
            _make_v1_trade_op(
                op_id="42000000-0000-4000-8000-000000000004",
                op_index=3, global_tick=3, direction="sell", price=1.0, shares=2_000_000_000, comm_rate=0.0, min_comm_enabled=False,
            ),
        ]
        rec_4e9_id = "42000000-0000-4000-8000-000000000099"
        r_push_4e9 = client.post(
            "/sync/settled/push",
            headers=headers_4e9,
            json={
                "ops": [
                    {
                        "kind": "record_create",
                        "payloadVersion": 1,
                        "record_id": rec_4e9_id,
                        "epoch_id": ep_4e9,
                        "epoch_revision": 1,
                        "record": _make_v1_record_dict(
                            epoch_id=ep_4e9,
                            epoch_revision=1,
                            opening=1e12,
                            closing=999_998_000_000.0,
                            buy_count=2,
                            sell_count=2,
                            comm_rate=0.0,
                            min_comm_enabled=False,
                            final_tick=3,
                            max_drawdown=-2e-6,
                        ),
                        "trade_operations": ops_4e9,
                    }
                ]
            },
        )
        assert r_push_4e9.status_code == 200, r_push_4e9.text

        r_pull_4e9 = client.get("/sync/settled/pull", headers=headers_4e9, params={"since_seq": 0, "limit": 10})
        assert r_pull_4e9.status_code == 200, r_pull_4e9.text
        pulled_4e9 = {item["record_id"]: item["payload"] for item in r_pull_4e9.json()["records"]}[rec_4e9_id]
        assert pulled_4e9["closingCash"] == 999_998_000_000.0
        assert pulled_4e9["buyCount"] == 2 and pulled_4e9["sellCount"] == 2

    finally:
        main.app.dependency_overrides.clear()
        main.app.dependency_overrides.update(orig)

