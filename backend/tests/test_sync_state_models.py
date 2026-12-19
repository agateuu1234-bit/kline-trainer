from __future__ import annotations

import json
from pathlib import Path

import pytest

from app.sync_settled_models import SyncError, canonical_json_bytes_text
from app.sync_state_models import (
    INT64_MAX,
    INT64_MIN,
    VALID_CANDLE_GLYPH_STYLES,
    VALID_SUB_CHART_BAR_STYLES,
    PendingStatePutRequest,
    ReviewArchivePutRequest,
    SettingsPutRequest,
    strict_json_loads,
    validate_lossy_drawing_array_raw,
)
from app.sync_state_retypers import (
    canonical_pending_payload_to_dict,
    canonical_review_archive_payload_to_dict,
    canonical_settings_payload_to_dict,
    parse_pending_put_request,
    parse_review_archive_put_request,
    parse_settings_put_request,
    retype_pending_payload_from_jsonb,
    retype_review_archive_payload_from_jsonb,
    retype_settings_payload_from_jsonb,
)

FIXTURE_PATH = Path(__file__).parent / "fixtures" / "sync_state_v1.json"


def _load_fixture() -> dict:
    return json.loads(FIXTURE_PATH.read_text(encoding="utf-8"))


class TestStrictJsonScanner:
    @pytest.mark.parametrize(
        "raw",
        [
            b'{"a": NaN}',
            b'{"a": Infinity}',
            b'{"a": -Infinity}',
            b'{"a": 1e309}',
            b'{"a": -1e309}',
            b'{"a": 1} trailing',
            rb'{"\ud800": 1}',
            rb'{"a": "\udfff"}',
            rb'{"a\u0000": 1}',
            rb'{"a": "bad\u0000val"}',
            b'\xff\xfe{"a": 1}',
            b'{"a": 9223372036854775808}',
            b'{"a": -9223372036854775809}',
            b'{"a": 1, "\\u0061": 2}',
            b'{"\\u00e9": 1, "e\\u0301": 2}',
        ],
    )
    def test_rejects_malformed_or_non_swift_json(self, raw: bytes):
        with pytest.raises(SyncError) as exc_info:
            strict_json_loads(raw)
        assert exc_info.value.status_code == 422
        assert exc_info.value.code == "validation_error"

    def test_accepts_int64_bounds_and_normalizes_negative_zero(self):
        parsed = strict_json_loads(
            f'{{"min":{INT64_MIN},"max":{INT64_MAX},"z":-0.0,"arr":[-0.0]}}'.encode("utf-8")
        )
        assert parsed["min"] == INT64_MIN
        assert parsed["max"] == INT64_MAX
        assert str(parsed["z"]) == "0.0"
        assert str(parsed["arr"][0]) == "0.0"


class TestLossyDrawingArrayAndUnknownTopLevel:
    def test_preserves_unknown_tooltype_verbatim_and_accepts_empty_anchors_or_period(self):
        elem_known = (
            '{"id":"legacy-idx-0","toolType":"trend","anchors":[],'
            '"isExtended":false,"panelPosition":0,"period":"","thickness":null}'
        )
        elem_future = '{"z_key":1e20,"toolType":"futureHarmonic","a_key":true,"anchors":[]}'
        raw = f"[{elem_known},{elem_future}]"
        validated = validate_lossy_drawing_array_raw(raw)
        assert validated == raw
        assert elem_future in validated

    @pytest.mark.parametrize(
        "bad_raw",
        [
            "{}",
            "[{}]",
            '[{"toolType":""}]',
            '[{"toolType":123}]',
            '[{"toolType":"trend","anchors":[{"period":"daily","candleIndex":1,"price":1e309}],"isExtended":false,"panelPosition":0}]',
            '[{"toolType":"trend","anchors":[],"isExtended":false,"panelPosition":true}]',
            '[{"toolType":"futureX","a":1,"\\u00e9":1,"e\\u0301":2}]',
            '[{"toolType":"futureX","text":"bad\\u0000"}]',
        ],
    )
    def test_rejects_invalid_lossy_raw(self, bad_raw: str):
        with pytest.raises(SyncError) as exc_info:
            validate_lossy_drawing_array_raw(bad_raw)
        assert exc_info.value.status_code == 422

    def test_review_archive_unknown_top_level_preserves_escaped_keys_and_rejects_nfc_collisions(self):
        fx = _load_fixture()
        body = {
            "expectedVersion": 0,
            "payload": {
                **fx["validReviewArchivePayload"],
                "working": {
                    **fx["validReviewArchivePayload"]["working"],
                    "unknownTopLevel": [
                        {"key": "", "rawValue": '{"v":1}'},
                        {"key": "\\u0066uture", "rawValue": "[1,1e20]"},
                    ],
                },
            },
        }
        req = parse_review_archive_put_request(json.dumps(body).encode("utf-8"))
        assert isinstance(req, ReviewArchivePutRequest)
        assert req.payload is not None
        assert req.payload.working is not None
        assert [e.key for e in req.payload.working.unknownTopLevel] == ["", "\\u0066uture"]
        assert [e.rawValue for e in req.payload.working.unknownTopLevel] == ['{"v":1}', "[1,1e20]"]

        # NFC duplicate rejection
        dup_body = {
            "expectedVersion": 0,
            "payload": {
                **fx["validReviewArchivePayload"],
                "saved": {
                    **fx["validReviewArchivePayload"]["saved"],
                    "unknownTopLevel": [
                        {"key": "\\u00e9", "rawValue": "1"},
                        {"key": "e\\u0301", "rawValue": "2"},
                    ],
                },
            },
        }
        with pytest.raises(SyncError) as exc_dup:
            parse_review_archive_put_request(json.dumps(dup_body).encode("utf-8"))
        assert exc_dup.value.status_code == 422

        # Reserved collision rejection (\u0064rawings)
        res_body = {
            "expectedVersion": 0,
            "payload": {
                **fx["validReviewArchivePayload"],
                "saved": {
                    **fx["validReviewArchivePayload"]["saved"],
                    "unknownTopLevel": [
                        {"key": "\\u0064rawings", "rawValue": "[]"},
                    ],
                },
            },
        }
        with pytest.raises(SyncError) as exc_res:
            parse_review_archive_put_request(json.dumps(res_body).encode("utf-8"))
        assert exc_res.value.status_code == 422


class TestSwiftDtoShapesAndByteDeterminism:
    def test_golden_fixture_validates_all_carriers(self):
        fx = _load_fixture()
        assert fx["contractVersion"] == "1.26"

        s_req = parse_settings_put_request(
            json.dumps({"expectedVersion": 0, "payload": fx["validSettingsPayload"]}).encode("utf-8")
        )
        assert isinstance(s_req, SettingsPutRequest)
        s_dict = canonical_settings_payload_to_dict(s_req.payload)
        s_text, s_bytes = canonical_json_bytes_text(s_dict)
        s_retyped = retype_settings_payload_from_jsonb(json.loads(s_text))
        s_retyped_text, s_retyped_bytes = canonical_json_bytes_text(s_retyped)
        assert s_retyped_text == s_text
        assert s_retyped_bytes == s_bytes

        a_req = parse_review_archive_put_request(
            json.dumps({"expectedVersion": 0, "payload": fx["validReviewArchivePayload"]}).encode("utf-8")
        )
        assert a_req.payload is not None
        a_dict = canonical_review_archive_payload_to_dict(a_req.payload)
        a_text, _ = canonical_json_bytes_text(a_dict)
        a_retyped_text, _ = canonical_json_bytes_text(retype_review_archive_payload_from_jsonb(json.loads(a_text)))
        assert a_retyped_text == a_text

        pt_req = parse_pending_put_request(
            "pending_training",
            json.dumps({"expectedVersion": 0, "payload": fx["validPendingTrainingPayload"]}).encode("utf-8"),
        )
        assert isinstance(pt_req, PendingStatePutRequest) and pt_req.payload is not None
        pt_dict = canonical_pending_payload_to_dict("pending_training", pt_req.payload)
        pt_text, _ = canonical_json_bytes_text(pt_dict)
        pt_retyped_text, _ = canonical_json_bytes_text(
            retype_pending_payload_from_jsonb("pending_training", json.loads(pt_text))
        )
        assert pt_retyped_text == pt_text

        pr_req = parse_pending_put_request(
            "pending_replay",
            json.dumps({"expectedVersion": 0, "payload": fx["validPendingReplayPayload"]}).encode("utf-8"),
        )
        assert pr_req.payload is not None
        pr_dict = canonical_pending_payload_to_dict("pending_replay", pr_req.payload)
        pr_text, _ = canonical_json_bytes_text(pr_dict)
        pr_retyped_text, _ = canonical_json_bytes_text(
            retype_pending_payload_from_jsonb("pending_replay", json.loads(pr_text))
        )
        assert pr_retyped_text == pr_text

    def test_enum_counts_and_nested_config_guards(self):
        assert len(VALID_CANDLE_GLYPH_STYLES) == 19
        assert len(VALID_SUB_CHART_BAR_STYLES) == 7

        fx = _load_fixture()
        # Reject selectedType in MainChartIndicatorStorage
        bad_ind = json.loads(fx["validSettingsPayload"]["chartIndicatorConfigRaw"])
        bad_ind["main"]["selectedType"] = "ma"
        bad_settings = {
            **fx["validSettingsPayload"],
            "chartIndicatorConfigRaw": json.dumps(bad_ind),
        }
        with pytest.raises(SyncError) as exc_sel:
            parse_settings_put_request(json.dumps({"expectedVersion": 0, "payload": bad_settings}).encode("utf-8"))
        assert exc_sel.value.status_code == 422

        # Reject missing singlePaneReturnSide in SessionPeriodPaneState
        bad_pane = json.loads(fx["validPendingTrainingPayload"]["periodPaneStateRaw"])
        del bad_pane["singlePaneReturnSide"]
        bad_pt = {
            **fx["validPendingTrainingPayload"],
            "periodPaneStateRaw": json.dumps(bad_pane),
        }
        with pytest.raises(SyncError) as exc_pane:
            parse_pending_put_request(
                "pending_training",
                json.dumps({"expectedVersion": 0, "payload": bad_pt}).encode("utf-8"),
            )
        assert exc_pane.value.status_code == 422

        # Reject slot/payload mismatch
        with pytest.raises(SyncError) as exc_slot:
            parse_pending_put_request(
                "pending_replay",
                json.dumps({"expectedVersion": 0, "payload": fx["validPendingTrainingPayload"]}).encode("utf-8"),
            )
        assert exc_slot.value.status_code == 422

        # Reject empty working + saved in non-null review archive
        with pytest.raises(SyncError) as exc_arch:
            parse_review_archive_put_request(
                json.dumps({"expectedVersion": 0, "payload": {"working": None, "saved": None}}).encode("utf-8")
            )
        assert exc_arch.value.status_code == 422

    def test_exact_524288_and_524289_canonical_byte_counting(self):
        fx = _load_fixture()
        base_payload = dict(fx["validPendingTrainingPayload"])
        elem = json.loads(base_payload["lossyRaw"])[0]
        base_text, base_bytes = canonical_json_bytes_text(
            canonical_pending_payload_to_dict(
                "pending_training",
                parse_pending_put_request(
                    "pending_training",
                    json.dumps({"expectedVersion": 0, "payload": base_payload}).encode("utf-8"),
                ).payload,
            )
        )
        # Pad text length via elem["text"] so canonical JSON bytes hits exactly 524,288 and 524,289
        elem_pad = {**elem, "text": ""}
        probe = {**base_payload, "lossyRaw": json.dumps([elem_pad], separators=(",", ":"))}
        probe_obj = parse_pending_put_request(
            "pending_training", json.dumps({"expectedVersion": 0, "payload": probe}).encode("utf-8")
        ).payload
        _, probe_bytes = canonical_json_bytes_text(canonical_pending_payload_to_dict("pending_training", probe_obj))
        delta = 524_288 - probe_bytes
        assert delta > 0
        exact_524288 = {
            **base_payload,
            "lossyRaw": json.dumps([{**elem, "text": "x" * delta}], separators=(",", ":")),
        }
        obj_524288 = parse_pending_put_request(
            "pending_training", json.dumps({"expectedVersion": 0, "payload": exact_524288}).encode("utf-8")
        ).payload
        text_524288, bytes_524288 = canonical_json_bytes_text(
            canonical_pending_payload_to_dict("pending_training", obj_524288)
        )
        assert bytes_524288 == 524_288

        retyped_text, retyped_bytes = canonical_json_bytes_text(
            retype_pending_payload_from_jsonb("pending_training", json.loads(text_524288))
        )
        assert retyped_text == text_524288
        assert retyped_bytes == 524_288

        over_524289 = {
            **base_payload,
            "lossyRaw": json.dumps([{**elem, "text": "x" * (delta + 1)}], separators=(",", ":")),
        }
        obj_524289 = parse_pending_put_request(
            "pending_training", json.dumps({"expectedVersion": 0, "payload": over_524289}).encode("utf-8")
        ).payload
        _, bytes_524289 = canonical_json_bytes_text(canonical_pending_payload_to_dict("pending_training", obj_524289))
        assert bytes_524289 == 524_289

    def test_l3_review_regressions_omitted_payload_future_period_indicator_types_and_depth(self):
        fx = _load_fixture()

        # 1) Omitting payload MUST raise 422 instead of defaulting to clear/tombstone
        with pytest.raises(SyncError) as exc_omitted_arch:
            parse_review_archive_put_request(b'{"expectedVersion":1}')
        assert exc_omitted_arch.value.status_code == 422

        for slot in ("pending_training", "pending_replay"):
            with pytest.raises(SyncError) as exc_omitted_pend:
                parse_pending_put_request(slot, b'{"expectedVersion":1}')
            assert exc_omitted_pend.value.status_code == 422

        # Explicit null clear still works cleanly
        assert parse_review_archive_put_request(b'{"expectedVersion":1,"payload":null}').payload is None
        assert parse_pending_put_request("pending_training", b'{"expectedVersion":1,"payload":null}').payload is None

        # 2) Future unknown drawing periods on anchor, known drawing, and tailAnchor are preserved verbatim
        future_drawings = json.loads(fx["validReviewArchivePayload"]["saved"]["lossyRaw"])
        future_drawings[0]["period"] = "4h"
        future_drawings[0]["anchors"][0]["period"] = "4h"
        future_drawings[0]["tailAnchor"] = {"period": "12h", "candleIndex": 11, "price": 12.25}
        raw_future_fragment = json.dumps(future_drawings[0], separators=(",", ":"))
        future_arch = {
            **fx["validReviewArchivePayload"],
            "saved": {**fx["validReviewArchivePayload"]["saved"], "lossyRaw": f"[{raw_future_fragment}]"},
        }
        parsed_future = parse_review_archive_put_request(
            json.dumps({"expectedVersion": 0, "payload": future_arch}).encode("utf-8")
        )
        assert parsed_future.payload is not None and parsed_future.payload.saved is not None
        assert raw_future_fragment in parsed_future.payload.saved.lossyRaw

        # 3) Nested ChartIndicatorConfig field type/key errors rejected with 422
        bad_boll = json.loads(fx["validSettingsPayload"]["chartIndicatorConfigRaw"])
        bad_boll["main"]["boll"]["period"] = "20"
        with pytest.raises(SyncError) as exc_boll:
            parse_settings_put_request(
                json.dumps(
                    {
                        "expectedVersion": 0,
                        "payload": {**fx["validSettingsPayload"], "chartIndicatorConfigRaw": json.dumps(bad_boll)},
                    }
                ).encode("utf-8")
            )
        assert exc_boll.value.status_code == 422

        bad_lw = json.loads(fx["validSettingsPayload"]["chartIndicatorConfigRaw"])
        bad_lw["main"]["maLines"][0]["lineWidth"] = "standard"
        with pytest.raises(SyncError) as exc_lw:
            parse_settings_put_request(
                json.dumps(
                    {
                        "expectedVersion": 0,
                        "payload": {**fx["validSettingsPayload"], "chartIndicatorConfigRaw": json.dumps(bad_lw)},
                    }
                ).encode("utf-8")
            )
        assert exc_lw.value.status_code == 422

        # 4) Deeply nested JSON (>64 levels) fails cleanly with SyncError(422), never RecursionError
        deep_raw = ("[" * 120) + "0" + ("]" * 120)
        with pytest.raises(SyncError) as exc_depth_top:
            parse_settings_put_request(f'{{"expectedVersion":0,"payload":{deep_raw}}}'.encode("utf-8"))
        assert exc_depth_top.value.status_code == 422

        deep_lossy = '[{"anchors":[],"toolType":"futureTool","nested":' + deep_raw + "}]"
        bad_deep_arch = {
            **fx["validReviewArchivePayload"],
            "saved": {**fx["validReviewArchivePayload"]["saved"], "lossyRaw": deep_lossy},
        }
        with pytest.raises(SyncError) as exc_depth_lossy:
            parse_review_archive_put_request(
                json.dumps({"expectedVersion": 0, "payload": bad_deep_arch}).encode("utf-8")
            )
        assert exc_depth_lossy.value.status_code == 422

        # 5) Authentic full Swift ChartIndicatorConfig fixture shape (6 MA slots, 22 subChartParams)
        parsed_settings = parse_settings_put_request(
            json.dumps({"expectedVersion": 0, "payload": fx["validSettingsPayload"]}).encode("utf-8")
        )
        cfg_obj = json.loads(parsed_settings.payload.chartIndicatorConfigRaw)
        assert len(cfg_obj["main"]["maLines"]) == 6
        assert len(cfg_obj["subChartParams"]) == 22

        # 6) Unhashable enum field values ([] / {}) MUST raise 422, never TypeError/500
        for unhashable in ([], {}):
            for mutator_name in ("boll_dash", "ma_dash", "vwap_mode"):
                mut_cfg = json.loads(fx["validSettingsPayload"]["chartIndicatorConfigRaw"])
                if mutator_name == "boll_dash":
                    mut_cfg["main"]["boll"]["upperStyle"]["dashStyle"] = unhashable
                elif mutator_name == "ma_dash":
                    mut_cfg["main"]["maLines"][0]["dashStyle"] = unhashable
                else:
                    mut_cfg["main"]["vwap"]["mode"] = unhashable
                with pytest.raises(SyncError) as exc_enum:
                    parse_settings_put_request(
                        json.dumps(
                            {
                                "expectedVersion": 0,
                                "payload": {
                                    **fx["validSettingsPayload"],
                                    "chartIndicatorConfigRaw": json.dumps(mut_cfg),
                                },
                            }
                        ).encode("utf-8")
                    )
                assert exc_enum.value.status_code == 422


def test_pending_rejects_untrimmed_training_set_filename() -> None:
    fx = _load_fixture()
    for slot, payload_key in (
        ("pending_training", "validPendingTrainingPayload"),
        ("pending_replay", "validPendingReplayPayload"),
    ):
        for bad_name in (" train.zip", "train.zip ", "\ttrain.zip", " .zip"):
            payload = {**fx[payload_key], "trainingSetFilename": bad_name}
            raw = json.dumps({"expectedVersion": 0, "payload": payload}).encode("utf-8")
            with pytest.raises(SyncError) as exc_info:
                parse_pending_put_request(slot, raw)
            assert exc_info.value.status_code == 422
            assert exc_info.value.code == "validation_error"


class TestB4VersionedPendingModelsAndRetypers:
    def test_pending_writer_version_and_replay_session_key_guards(self):
        fx = _load_fixture()
        pt = fx["validPendingTrainingPayload"]
        pr = fx["validPendingReplayPayload"]

        # Valid legacy (omitted or explicit null)
        pt_nulls = {
            **pt,
            "drawingDefaultStyle": None,
            "periodPaneStateRaw": None,
            "unknownFieldsRaw": None,
            "epochClientId": None,
            "epochRevision": None,
        }
        for extras in ({}, {"writerVersion": None}):
            parsed_pt = parse_pending_put_request(
                "pending_training",
                json.dumps({"expectedVersion": 0, "payload": {**pt_nulls, **extras}}).encode("utf-8"),
            )
            assert parsed_pt.payload is not None
            d_pt = parsed_pt.payload.model_dump()
            assert "writerVersion" not in d_pt
            # Explicit null on old fields must stay preserved (never exclude_none)
            for k in ("drawingDefaultStyle", "periodPaneStateRaw", "unknownFieldsRaw", "epochClientId", "epochRevision"):
                assert k in d_pt and d_pt[k] is None

        pr_nulls = {**pr, "drawingDefaultStyle": None, "periodPaneStateRaw": None, "unknownFieldsRaw": None}
        for extras in ({}, {"writerVersion": None, "replaySessionKey": None}):
            parsed_pr = parse_pending_put_request(
                "pending_replay",
                json.dumps({"expectedVersion": 0, "payload": {**pr_nulls, **extras}}).encode("utf-8"),
            )
            assert parsed_pr.payload is not None
            d_pr = parsed_pr.payload.model_dump()
            assert "writerVersion" not in d_pr
            assert "replaySessionKey" not in d_pr
            for k in ("drawingDefaultStyle", "periodPaneStateRaw", "unknownFieldsRaw"):
                assert k in d_pr and d_pr[k] is None

        # Valid v1 training & replay (with schemaVersion == 3 and non-empty replaySessionKey)
        v1_pt = parse_pending_put_request(
            "pending_training",
            json.dumps({"expectedVersion": 0, "payload": {**pt, "writerVersion": 1}}).encode("utf-8"),
        )
        assert v1_pt.payload is not None and v1_pt.payload.model_dump()["writerVersion"] == 1
        assert canonical_pending_payload_to_dict("pending_training", v1_pt.payload)["writerVersion"] == 1

        v1_pr = parse_pending_put_request(
            "pending_replay",
            json.dumps(
                {"expectedVersion": 0, "payload": {**pr, "writerVersion": 1, "replaySessionKey": "replay-k1"}}
            ).encode("utf-8"),
        )
        assert v1_pr.payload is not None
        assert v1_pr.payload.model_dump()["writerVersion"] == 1
        assert v1_pr.payload.model_dump()["replaySessionKey"] == "replay-k1"
        assert canonical_pending_payload_to_dict("pending_replay", v1_pr.payload)["replaySessionKey"] == "replay-k1"

        # Invalid writerVersion / schemaVersion / replaySessionKey cases -> 422
        for bad_pt in (
            {**pt, "writerVersion": True},
            {**pt, "writerVersion": "1"},
            {**pt, "writerVersion": 1.0},
            {**pt, "writerVersion": 0},
            {**pt, "writerVersion": 2},
            {**pt, "trainingSetSchemaVersion": 2, "writerVersion": 1},
        ):
            with pytest.raises(SyncError) as exc:
                parse_pending_put_request("pending_training", json.dumps({"expectedVersion": 0, "payload": bad_pt}).encode("utf-8"))
            assert exc.value.status_code == 422

        for bad_pr in (
            {**pr, "writerVersion": True, "replaySessionKey": "k"},
            {**pr, "writerVersion": "1", "replaySessionKey": "k"},
            {**pr, "writerVersion": 1.0, "replaySessionKey": "k"},
            {**pr, "writerVersion": 2, "replaySessionKey": "k"},
            {**pr, "trainingSetSchemaVersion": 2, "writerVersion": 1, "replaySessionKey": "k"},
            {**pr, "writerVersion": 1},
            {**pr, "writerVersion": 1, "replaySessionKey": None},
            {**pr, "writerVersion": 1, "replaySessionKey": ""},
            {**pr, "writerVersion": 1, "replaySessionKey": "   \t "},
            {**pr, "writerVersion": 1, "replaySessionKey": 123},
            {**pr, "writerVersion": 1, "replaySessionKey": True},
            {**pr, "writerVersion": 1, "replaySessionKey": "bad\x00key"},
            {**pr, "writerVersion": None, "replaySessionKey": 123},
            {**pr, "writerVersion": None, "replaySessionKey": "   "},
        ):
            with pytest.raises(SyncError) as exc:
                parse_pending_put_request("pending_replay", json.dumps({"expectedVersion": 0, "payload": bad_pr}).encode("utf-8"))
            assert exc.value.status_code == 422

    def test_pending_strict_jsonb_retype_and_selective_omission_and_fixture_hash(self):
        import hashlib

        fx = _load_fixture()
        for slot, fx_key, expected_sha in (
            ("pending_training", "validPendingTrainingPayload", "ff7106ddc99cd7bf2e9b8a09d79fccab6a512c4aa9a89dcef22a8ed54358313d"),
            ("pending_replay", "validPendingReplayPayload", "9c7931445121689a81ed977cc7454a56be0dbf63df0d1b1586c7724b0f1c1383"),
        ):
            req = parse_pending_put_request(slot, json.dumps({"expectedVersion": 0, "payload": fx[fx_key]}).encode("utf-8"))
            assert req.payload is not None
            canon = canonical_pending_payload_to_dict(slot, req.payload)
            canon_text, _ = canonical_json_bytes_text(canon)
            assert hashlib.sha256(canon_text.encode("utf-8")).hexdigest() == expected_sha
            http_text, _ = canonical_json_bytes_text(req.payload.model_dump(mode="json"))
            assert hashlib.sha256(http_text.encode("utf-8")).hexdigest() == expected_sha

            # JSONB with explicit null on new fields omits them while keeping old explicit null fields
            retyped = retype_pending_payload_from_jsonb(
                slot,
                {**json.loads(canon_text), "writerVersion": None, **({"replaySessionKey": None} if slot == "pending_replay" else {})},
            )
            assert retyped == canon
            if slot == "pending_replay":
                assert retyped["drawingDefaultStyle"] is None
                assert retyped["unknownFieldsRaw"] is None

        # Strict JSONB retype rejects implicit coercion
        bad_jsonbs = [
            ("pending_training", {**fx["validPendingTrainingPayload"], "writerVersion": "1"}),
            ("pending_training", {**fx["validPendingTrainingPayload"], "writerVersion": True}),
            ("pending_training", {**fx["validPendingTrainingPayload"], "writerVersion": 1.0}),
            ("pending_training", {**fx["validPendingTrainingPayload"], "trainingSetSchemaVersion": "3"}),
            ("pending_training", {**fx["validPendingTrainingPayload"], "feeSnapshot": {"commissionRate": 0.0, "minCommissionEnabled": 1}}),
            ("pending_replay", {**fx["validPendingReplayPayload"], "writerVersion": 1, "replaySessionKey": 123}),
            ("pending_replay", {**fx["validPendingReplayPayload"], "writerVersion": 1, "replaySessionKey": ""}),
        ]
        for slot, raw in bad_jsonbs:
            with pytest.raises((SyncError, ValueError)):
                retype_pending_payload_from_jsonb(slot, raw)
