"""Validate backend/openapi.yaml against OpenAPI 3.0 spec + M0.2 contract invariants.

Local layer of the two-layer validation (see Plan 1b Architecture).
CI layer in .github/workflows/openapi-smoke.yml runs the same tests on Ubuntu.
"""
from __future__ import annotations

import json
import re
from pathlib import Path

import yaml
from openapi_spec_validator import validate

SPEC_PATH = Path(__file__).parent.parent / "openapi.yaml"


def _load_spec() -> dict:
    with SPEC_PATH.open("r", encoding="utf-8") as f:
        return yaml.safe_load(f)


def test_openapi_yaml_is_valid_openapi3():
    """Spec must pass official OpenAPI 3.0 schema validation."""
    validate(_load_spec())


def test_openapi_1_5_endpoints_and_security_present():
    """OpenAPI 1.10 必须完整登记 21 条路径（含 A 路 /sync/settled/* 与 B 路 /sync/state*）与 Bearer JWT。"""
    spec = _load_spec()
    assert spec["info"]["version"] == "1.10"
    schemes = spec["components"]["securitySchemes"]
    assert schemes["bearerAuth"]["type"] == "http"
    assert schemes["bearerAuth"]["scheme"] == "bearer"
    paths = set(spec["paths"].keys())
    assert paths == {
        "/auth/register",
        "/auth/login",
        "/auth/refresh",
        "/auth/logout",
        "/auth/me",
        "/auth/account",
        "/auth/apple/challenge",
        "/auth/apple",
        "/auth/apple/link",
        "/sync/settled/push",
        "/sync/settled/pull",
        "/sync/state",
        "/sync/state/settings",
        "/sync/state/review-archives/{archive_id}",
        "/sync/state/pending/{slot}",
        "/training-sets/meta",
        "/training-set/{id}/download",
        "/training-set/{id}/confirm",
        "/health",
        "/healthz",
        "/readyz",
    }, f"unexpected paths: {paths}"


def test_meta_count_query_has_bounds():
    """POST/GET /training-sets/meta count 必须 1..100；GET 标记 deprecated 且文档化 405。"""
    spec = _load_spec()
    meta_item = spec["paths"]["/training-sets/meta"]
    assert "post" in meta_item and "get" in meta_item

    for method in ("post", "get"):
        params = meta_item[method]["parameters"]
        count_param = next(p for p in params if p["name"] == "count")
        assert count_param["required"] is True
        assert count_param["schema"]["minimum"] == 1
        assert count_param["schema"]["maximum"] == 100
        for code in ("200", "401", "422", "429", "503"):
            assert code in meta_item[method]["responses"]

    assert meta_item["post"]["security"] == [{"bearerAuth": []}]
    assert meta_item["get"].get("deprecated") is True
    assert "Deprecation" in meta_item["get"]["responses"]["200"]["headers"]
    assert "405" in meta_item["get"]["responses"]
    assert "Allow" in meta_item["get"]["responses"]["405"]["headers"]


def test_confirm_requires_lease_id_as_uuid():
    """M0.2 关键契约约束 1: confirm 必带 lease_id；spec 要求 UUID v4 format."""
    spec = _load_spec()
    params = spec["paths"]["/training-set/{id}/confirm"]["post"]["parameters"]
    lease_param = next((p for p in params if p["name"] == "lease_id"), None)
    assert lease_param is not None, "lease_id parameter missing"
    assert lease_param["required"] is True
    assert lease_param["schema"]["format"] == "uuid"


def test_confirm_returns_200_409_404():
    """confirm 响应码覆盖 200/401/404/409/422/429/503。"""
    spec = _load_spec()
    confirm_op = spec["paths"]["/training-set/{id}/confirm"]["post"]
    assert confirm_op["security"] == [{"bearerAuth": []}]
    responses = confirm_op["responses"]
    assert set(responses.keys()) == {"200", "401", "404", "409", "422", "429", "503"}


def test_confirm_200_has_ok_boolean():
    """200 response body = { ok: true }."""
    spec = _load_spec()
    ok_prop = (
        spec["paths"]["/training-set/{id}/confirm"]["post"]["responses"]["200"]
        ["content"]["application/json"]["schema"]["properties"]["ok"]
    )
    assert ok_prop["type"] == "boolean"


def test_content_hash_pattern_matches_sql_check():
    """content_hash 必须 `^[0-9a-f]{8}$`（与 Plan 1 PostgreSQL ck_content_hash_crc32_lowercase 对齐）."""
    spec = _load_spec()
    ch = spec["components"]["schemas"]["TrainingSetMetaItem"]["properties"]["content_hash"]
    assert ch["minLength"] == 8
    assert ch["maxLength"] == 8
    assert ch["pattern"] == r"^[0-9a-f]{8}$"


def test_error_response_enum_is_exact():
    """ErrorResponse.error enum 必须与 OpenAPI 1.7 错误码全集严格一致。"""
    spec = _load_spec()
    err_enum = spec["components"]["schemas"]["ErrorResponse"]["properties"]["error"]["enum"]
    assert set(err_enum) == {
        "lease_expired",
        "not_found",
        "unauthorized",
        "validation_error",
        "rate_limited",
        "method_not_allowed",
        "internal_error",
        "email_already_registered",
        "invalid_credentials",
        "reauth_required",
        "payload_too_large",
        "service_unavailable",
        "apple_identity_conflict",
    }


def test_lease_response_required_fields():
    """LeaseResponse 必含 lease_id / expires_at / sets 三字段。"""
    spec = _load_spec()
    lr = spec["components"]["schemas"]["LeaseResponse"]
    assert set(lr["required"]) == {"lease_id", "expires_at", "sets"}
    assert lr["properties"]["lease_id"]["format"] == "uuid"
    assert lr["properties"]["expires_at"]["format"] == "date-time"


def test_training_set_meta_item_required_fields():
    """TrainingSetMetaItem 必含 id/stock_code/stock_name/filename/schema_version/content_hash。"""
    spec = _load_spec()
    item = spec["components"]["schemas"]["TrainingSetMetaItem"]
    assert set(item["required"]) == {
        "id", "stock_code", "stock_name",
        "filename", "schema_version", "content_hash",
    }


def test_download_has_content_md5_header():
    """download 响应文档化 Content-MD5、SHA256、Cache-Policy、307 重定向及 mode=json。"""
    spec = _load_spec()
    op = spec["paths"]["/training-set/{id}/download"]["get"]
    assert op["security"] == [{"bearerAuth": []}]
    params = {p["name"]: p for p in op["parameters"]}
    assert params["lease_id"]["schema"]["format"] == "uuid"
    assert set(params["mode"]["schema"]["enum"]) == {"stream", "json"}

    resp_200 = op["responses"]["200"]
    headers = resp_200["headers"]
    assert "Content-MD5" in headers
    assert "X-Content-SHA256" in headers
    assert "X-Training-Set-Cache-Policy" in headers
    assert "application/zip" in resp_200["content"]
    assert "application/json" in resp_200["content"]

    resp_307 = op["responses"]["307"]
    assert "Location" in resp_307["headers"]
    assert "Cache-Control" in resp_307["headers"]
    assert "Vary" in resp_307["headers"]

    for code in ("401", "404", "409", "422", "429", "503"):
        assert code in op["responses"]


CONTRACT_FIXTURES_DIR = (
    Path(__file__).parent.parent.parent / "tests" / "contract-fixtures"
)


def _load_fixture(name: str) -> dict:
    with (CONTRACT_FIXTURES_DIR / f"{name}.json").open("r", encoding="utf-8") as f:
        return json.load(f)


def _assert_matches_lease_response(spec: dict, instance: dict) -> None:
    """Assert instance has all required fields + content_hash matches the frozen pattern (presence + pattern check, not full type validation)."""
    lr = spec["components"]["schemas"]["LeaseResponse"]
    for req in lr["required"]:
        assert req in instance, f"LeaseResponse missing required field {req}"
    item = spec["components"]["schemas"]["TrainingSetMetaItem"]
    pattern = item["properties"]["content_hash"]["pattern"]
    assert isinstance(instance["sets"], list)
    for s in instance["sets"]:
        for req in item["required"]:
            assert req in s, f"TrainingSetMetaItem missing required field {req}"
        assert re.fullmatch(pattern, s["content_hash"]), s["content_hash"]


def test_meta_sets_allows_empty_array():
    """contract-freeze: LeaseResponse.sets 无 minItems → 空数组合法（partial-200）。"""
    spec = _load_spec()
    sets_schema = spec["components"]["schemas"]["LeaseResponse"]["properties"]["sets"]
    assert "minItems" not in sets_schema


def test_meta_description_freezes_partial_behavior():
    """meta description 必须冻结库存不足 = partial-200（不再 defer 到 B3）。"""
    spec = _load_spec()
    for method in ("post", "get"):
        desc = spec["paths"]["/training-sets/meta"][method]["description"]
        assert "partial fulfillment" in desc.lower()
        assert "未在本契约冻结" not in desc


def test_full_lease_fixture_matches_schema():
    _assert_matches_lease_response(_load_spec(), _load_fixture("lease_response_full"))


def test_partial_lease_fixture_matches_schema():
    inst = _load_fixture("lease_response_partial")
    assert len(inst["sets"]) >= 1
    _assert_matches_lease_response(_load_spec(), inst)


def test_empty_lease_fixture_matches_schema():
    inst = _load_fixture("lease_response_empty")
    assert inst["sets"] == []
    _assert_matches_lease_response(_load_spec(), inst)


def test_error_fixtures_match_error_enum():
    spec = _load_spec()
    allowed = set(spec["components"]["schemas"]["ErrorResponse"]["properties"]["error"]["enum"])
    assert _load_fixture("error_lease_expired")["error"] in allowed
    assert _load_fixture("error_not_found")["error"] in allowed


def test_confirm_ok_fixture_shape():
    assert _load_fixture("confirm_ok") == {"ok": True}


def test_download_documents_404_not_found():
    """codex R5：download 404（id 不存在/journal 损坏）须在契约文档化（P1 映射 terminal fileNotFound）。"""
    spec = _load_spec()
    responses = spec["paths"]["/training-set/{id}/download"]["get"]["responses"]
    assert "404" in responses


def test_probe_endpoints_documented_in_openapi_1_5():
    """OpenAPI 1.5 文档化 /health、/healthz、/readyz 三探针。"""
    spec = _load_spec()
    assert "200" in spec["paths"]["/health"]["get"]["responses"]
    assert "200" in spec["paths"]["/healthz"]["get"]["responses"]
    readyz_responses = spec["paths"]["/readyz"]["get"]["responses"]
    assert {"200", "503"} <= set(readyz_responses.keys())


def test_auth_core_endpoints_and_bodyless_delete_in_openapi_1_6():
    """OpenAPI 1.7 文档化所有 /auth/* 与 Apple 路由、DELETE 200/202/204 及 DTO schema。"""
    spec = _load_spec()
    for p, method, codes in (
        ("/auth/register", "post", {"201", "409", "413", "422", "429", "503"}),
        ("/auth/login", "post", {"200", "401", "413", "422", "429", "503"}),
        ("/auth/refresh", "post", {"200", "401", "413", "422", "429", "503"}),
        ("/auth/logout", "post", {"204", "413", "422", "429", "503"}),
        ("/auth/me", "get", {"200", "401", "413", "429", "503"}),
        ("/auth/account", "delete", {"200", "202", "204", "401", "403", "413", "422", "429", "503"}),
        ("/auth/apple/challenge", "post", {"200", "401", "413", "422", "429", "503"}),
        ("/auth/apple", "post", {"200", "401", "413", "422", "429", "503"}),
        ("/auth/apple/link", "post", {"200", "401", "409", "413", "422", "429", "503"}),
    ):
        op = spec["paths"][p][method]
        assert codes <= set(op["responses"].keys()), f"{p} {method} missing responses"

    del_op = spec["paths"]["/auth/apple/challenge"]["post"]
    assert del_op["security"] == [{}, {"bearerAuth": []}]
    assert "login" in del_op["description"] and "link" in del_op["description"]

    del_op = spec["paths"]["/auth/account"]["delete"]
    assert "requestBody" not in del_op
    assert del_op["security"] == [{"bearerAuth": []}]
    confirm_hdr = next(
        p for p in del_op["parameters"] if p["in"] == "header" and p["name"] == "X-Confirm-Account-Deletion"
    )
    assert confirm_hdr["required"] is True

    schemas = spec["components"]["schemas"]
    assert set(schemas["AuthSessionResponse"]["required"]) == {"user", "tokens"}
    assert set(schemas["UserMeResponse"]["required"]) == {"user"}
    user_prof = schemas["UserProfile"]
    assert "password_hash" not in user_prof["properties"]
    assert user_prof["properties"]["email"].get("nullable") is True
    assert "linked_providers" in user_prof["required"]
    lp_schema = user_prof["properties"]["linked_providers"]
    assert lp_schema["type"] == "array"
    assert lp_schema["items"]["enum"] == ["apple"]

    link_req = schemas["AppleLinkRequest"]
    assert {"password", "identity_token", "authorization_code"} <= set(link_req["required"])
    assert "AppleChallengeRequest" in schemas
    assert "AppleChallengeResponse" in schemas
    assert "AppleAuthRequest" in schemas
    assert "AccountDeletionPendingResponse" in schemas
    assert "AccountDeletionDeadLetterResponse" in schemas


def test_sync_settled_endpoints_and_strict_schemas_in_openapi_1_8():
    """OpenAPI 1.8 strictly defines A-Path sync DTOs, discriminated push ops, and SyncErrorResponse."""
    spec = _load_spec()
    push_op = spec["paths"]["/sync/settled/push"]["post"]
    pull_op = spec["paths"]["/sync/settled/pull"]["get"]
    assert push_op["security"] == [{"bearerAuth": []}]
    assert pull_op["security"] == [{"bearerAuth": []}]
    assert {"200", "401", "409", "413", "422", "429", "500", "503"} <= set(push_op["responses"].keys())
    assert {"200", "401", "422", "429", "500", "503"} <= set(pull_op["responses"].keys())

    pull_params = {p["name"]: p for p in pull_op["parameters"]}
    assert set(pull_params.keys()) >= {"since_seq", "limit", "active_epoch_id"}
    assert pull_params["limit"]["schema"]["minimum"] == 1
    assert pull_params["limit"]["schema"]["maximum"] == 500
    assert pull_params["active_epoch_id"]["schema"]["format"] == "uuid"

    schemas = spec["components"]["schemas"]
    push_req = schemas["SettledPushRequest"]
    op_ref = push_req["properties"]["ops"]["items"]["$ref"]
    op_schema = schemas[op_ref.rsplit("/", 1)[-1]]
    assert len(op_schema["oneOf"]) == 6
    assert op_schema["discriminator"]["propertyName"] == "kind"

    # payloadVersion: 1 on Entity items ONLY; omitted on DeletedIdentityItem and SettledPullResponse
    for item_name in ("EpochItem", "RecordItem", "TradeOpItem"):
        item_schema = schemas[item_name]
        assert "payloadVersion" in item_schema["required"]
        assert item_schema["properties"]["payloadVersion"]["enum"] == [1]

    for no_pv_name in ("DeletedIdentityItem", "SettledPullResponse"):
        no_pv = schemas[no_pv_name]
        assert "payloadVersion" not in no_pv["properties"]

    sync_err_enum = set(schemas["SyncErrorResponse"]["properties"]["error"]["enum"])
    assert sync_err_enum == {
        "unauthorized",
        "validation_error",
        "rate_limited",
        "payload_too_large",
        "not_found",
        "method_not_allowed",
        "internal_error",
        "service_unavailable",
        "sync_quota_exceeded",
        "identity_tombstoned",
        "epoch_id_conflict",
        "epoch_transition_forbidden",
        "epoch_number_conflict",
        "epoch_not_found",
        "epoch_version_conflict",
        "epoch_not_active",
        "epoch_not_empty",
        "cannot_delete_active_epoch",
        "record_id_conflict",
        "epoch_archived",
        "stale_epoch_revision",
        "zero_opening_capital",
        "capital_chain_conflict",
    }


def test_sync_state_endpoints_and_strict_schemas_in_openapi_1_9():
    """OpenAPI 1.9 strictly defines B-path routes, Swift-fidelity DTOs, and disjoint 409 error schemas."""
    spec = _load_spec()
    schemas = spec["components"]["schemas"]

    pull_op = spec["paths"]["/sync/state"]["get"]
    settings_op = spec["paths"]["/sync/state/settings"]["put"]
    archive_op = spec["paths"]["/sync/state/review-archives/{archive_id}"]["put"]
    pending_op = spec["paths"]["/sync/state/pending/{slot}"]["put"]

    for op in (pull_op, settings_op, archive_op, pending_op):
        assert op["security"] == [{"bearerAuth": []}]

    assert {"200", "401", "409", "422", "429", "500", "503"} <= set(pull_op["responses"].keys())
    for put_op in (settings_op, archive_op, pending_op):
        assert {"200", "401", "409", "413", "422", "429", "500", "503"} <= set(put_op["responses"].keys())

    # Pending put request is strictly discriminated (pendingTraining vs pendingReplay + clear)
    for req_name in (
        "SettingsPutRequest",
        "SettingsPutResponse",
        "ReviewArchivePutRequest",
        "ReviewArchivePutResponse",
        "PendingTrainingPutRequest",
        "PendingReplayPutRequest",
        "PendingStatePutResponse",
        "PullStateResponse",
        "SyncSettingsPayload",
        "SyncSettingsItem",
        "SyncReviewArchivePayload",
        "SyncReviewArchiveItem",
        "SyncPendingTrainingPayload",
        "SyncPendingReplayPayload",
        "SyncPendingStateItem",
        "PendingClearPutRequest",
        "SyncNullableNull",
        "SyncStateSnapshotExpiredResponse",
        "SyncStateSettingsConflictResponse",
        "SyncStateArchiveConflictResponse",
        "SyncStatePendingConflictResponse",
        "SyncQuotaExceededErrorResponse",
    ):
        assert req_name in schemas, f"missing OpenAPI schema {req_name}"

    # Verify all 3 PUT endpoints use unambiguous 409 oneOf error responses
    arch_409 = archive_op["responses"]["409"]["content"]["application/json"]["schema"]
    assert "oneOf" in arch_409
    settings_409 = settings_op["responses"]["409"]["content"]["application/json"]["schema"]
    assert "oneOf" in settings_409
    pending_409 = pending_op["responses"]["409"]["content"]["application/json"]["schema"]
    assert "oneOf" in pending_409
    assert (
        pull_op["responses"]["409"]["content"]["application/json"]["schema"]["$ref"]
        == "#/components/schemas/SyncStateSnapshotExpiredResponse"
    )


def test_sync_state_openapi_schemas_validate_real_clears_nulls_and_reject_omission():
    """Real OAS30Validator checks confirm clear/tombstone/empty-pull/absent-current valid & omission rejected."""
    import json
    import pytest
    from openapi_schema_validator import OAS30Validator

    spec = _load_spec()

    def _walk_check_nullable_composition(node: object, path: str = "") -> None:
        if isinstance(node, dict):
            if node.get("nullable") is True and any(k in node for k in ("allOf", "oneOf", "anyOf")) and "type" not in node:
                raise AssertionError(f"OAS3 nullable+composition without type at {path}: {node!r}")
            for k, v in node.items():
                _walk_check_nullable_composition(v, f"{path}.{k}")
        elif isinstance(node, list):
            for idx, item in enumerate(node):
                _walk_check_nullable_composition(item, f"{path}[{idx}]")

    _walk_check_nullable_composition(spec)

    fx = json.loads((SPEC_PATH.parent / "tests" / "fixtures" / "sync_state_v1.json").read_text(encoding="utf-8"))

    def _validate(schema_fragment: dict, instance: object) -> None:
        root_doc = {"$schema": "http://json-schema.org/draft-04/schema#", **schema_fragment, "components": spec["components"]}
        OAS30Validator(root_doc).validate(instance)

    # 1) Archive clear valid, omission rejected
    _validate({"$ref": "#/components/schemas/ReviewArchivePutRequest"}, {"expectedVersion": 1, "payload": None})
    with pytest.raises(Exception):
        _validate({"$ref": "#/components/schemas/ReviewArchivePutRequest"}, {"expectedVersion": 1})

    # 2) Pending slot requestBody oneOf validates live training, live replay, and explicit null clear; rejects omission
    pending_req_schema = spec["paths"]["/sync/state/pending/{slot}"]["put"]["requestBody"]["content"]["application/json"]["schema"]
    _validate(pending_req_schema, {"expectedVersion": 0, "payload": fx["validPendingTrainingPayload"]})
    _validate(pending_req_schema, {"expectedVersion": 0, "payload": fx["validPendingReplayPayload"]})
    _validate(pending_req_schema, {"expectedVersion": 1, "payload": None})
    with pytest.raises(Exception):
        _validate(pending_req_schema, {"expectedVersion": 1})

    # 3) Null-capable responses & conflict current: null
    _validate(
        {"$ref": "#/components/schemas/ReviewArchivePutResponse"},
        {
            "archiveId": "11111111-1111-4111-8111-111111111111",
            "version": 2,
            "stateSeq": 3,
            "deletedAt": "2026-12-15T10:00:00Z",
            "updatedAt": "2026-12-15T10:00:00Z",
            "changed": True,
            "settledSeqWatermark": 1,
            "stateSeqWatermark": 3,
            "payload": None,
        },
    )
    _validate(
        {"$ref": "#/components/schemas/PendingStatePutResponse"},
        {
            "slot": "pending_training",
            "version": 0,
            "stateSeq": None,
            "trainingSetFilename": None,
            "trainingSetSchemaVersion": None,
            "updatedAt": None,
            "changed": False,
            "settledSeqWatermark": 0,
            "stateSeqWatermark": 0,
            "payload": None,
        },
    )
    _validate(
        {"$ref": "#/components/schemas/PullStateResponse"},
        {
            "settings": None,
            "pendingStates": [],
            "reviewArchives": [],
            "hasMore": False,
            "nextCursor": None,
            "latestStateSeq": 0,
            "settledSeqWatermark": 0,
            "snapshotMaxStateSeq": 0,
            "commitStateSeq": None,
        },
    )
    for err_schema, code in (
        ("SyncStateSettingsConflictResponse", "version_conflict"),
        ("SyncStateArchiveConflictResponse", "settled_record_not_found"),
        ("SyncStatePendingConflictResponse", "epoch_not_found"),
    ):
        _validate(
            {"$ref": f"#/components/schemas/{err_schema}"},
            {"error": code, "currentVersion": 0, "current": None},
        )

    # 4) SyncReviewArchivePayload requires working and/or saved non-null
    _validate(
        {"$ref": "#/components/schemas/SyncReviewArchivePayload"},
        {"working": fx["validReviewArchivePayload"]["working"], "saved": None},
    )
    _validate(
        {"$ref": "#/components/schemas/SyncReviewArchivePayload"},
        {"working": None, "saved": fx["validReviewArchivePayload"]["saved"]},
    )
    for bad_arch in ({"working": None, "saved": None}, {}):
        with pytest.raises(Exception):
            _validate({"$ref": "#/components/schemas/SyncReviewArchivePayload"}, bad_arch)


def test_openapi_versioned_ledger_b3_b4_schemas():
    """Verify B3/B4 optional nullable strict fields under OAS30Validator."""
    from jsonschema import ValidationError as JsonSchemaValidationError
    from openapi_schema_validator import OAS30Validator
    import pytest

    spec = _load_spec()
    state_fx = json.loads(
        (SPEC_PATH.parent / "tests" / "fixtures" / "sync_state_v1.json").read_text(
            encoding="utf-8"
        )
    )
    settled_fx = json.loads(
        (SPEC_PATH.parent / "tests" / "fixtures" / "sync_settled_v1.json").read_text(
            encoding="utf-8"
        )
    )

    def _validate(schema_fragment: dict, instance: object) -> None:
        root_doc = {
            "$schema": "http://json-schema.org/draft-04/schema#",
            **schema_fragment,
            "components": spec["components"],
        }
        OAS30Validator(root_doc).validate(instance)

    base_rec = dict(settled_fx["negativeDrawdownRecord"]["record"])
    _validate({"$ref": "#/components/schemas/RecordPayload"}, base_rec)
    _validate(
        {"$ref": "#/components/schemas/RecordPayload"},
        {**base_rec, "closingCash": None, "writerVersion": None},
    )
    _validate(
        {"$ref": "#/components/schemas/RecordPayload"},
        {**base_rec, "closingCash": 99.95, "writerVersion": 1},
    )
    for bad_rec in (
        {**base_rec, "closingCash": -0.01, "writerVersion": 1},
        {**base_rec, "closingCash": "99.95", "writerVersion": 1},
        {**base_rec, "closingCash": 99.95, "writerVersion": 2},
        {**base_rec, "closingCash": 99.95, "writerVersion": "1"},
        {**base_rec, "closingCash": 99.95, "writerVersion": True},
    ):
        with pytest.raises(JsonSchemaValidationError):
            _validate({"$ref": "#/components/schemas/RecordPayload"}, bad_rec)

    pt = state_fx["validPendingTrainingPayload"]
    _validate({"$ref": "#/components/schemas/SyncPendingTrainingPayload"}, {**pt, "writerVersion": None})
    _validate({"$ref": "#/components/schemas/SyncPendingTrainingPayload"}, {**pt, "writerVersion": 1})
    for bad_pt in (
        {**pt, "writerVersion": 2},
        {**pt, "writerVersion": "1"},
        {**pt, "writerVersion": True},
    ):
        with pytest.raises(JsonSchemaValidationError):
            _validate({"$ref": "#/components/schemas/SyncPendingTrainingPayload"}, bad_pt)

    pr = state_fx["validPendingReplayPayload"]
    _validate(
        {"$ref": "#/components/schemas/SyncPendingReplayPayload"},
        {**pr, "writerVersion": None, "replaySessionKey": None},
    )
    _validate(
        {"$ref": "#/components/schemas/SyncPendingReplayPayload"},
        {**pr, "writerVersion": 1, "replaySessionKey": "replay-sess-1"},
    )
    for bad_pr in (
        {**pr, "writerVersion": 0, "replaySessionKey": "k"},
        {**pr, "writerVersion": 1, "replaySessionKey": ""},
        {**pr, "writerVersion": 1, "replaySessionKey": 123},
    ):
        with pytest.raises(JsonSchemaValidationError):
            _validate({"$ref": "#/components/schemas/SyncPendingReplayPayload"}, bad_pr)
