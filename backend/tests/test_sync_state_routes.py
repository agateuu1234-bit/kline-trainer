"""HTTP route and middleware tests for WP-B4 Sync State Stream (B-path)."""
from __future__ import annotations

import json
import socket
import threading
import time
from pathlib import Path
from typing import Any

import pytest
from fastapi.testclient import TestClient

from app import auth_routes, main as app_main, routes, sync_settled_routes, sync_state_routes
from app.auth_repo import InMemoryAuthRepository
from app.config import load_settings_from_env
from app.sync_settled_repo import InMemorySyncSettledRepository
from app.sync_state_repo import AsyncpgSyncStateRepository, InMemorySyncStateRepository

STATE_FIXTURE = Path(__file__).parent / "fixtures" / "sync_state_v1.json"
SETTLED_FIXTURE = Path(__file__).parent / "fixtures" / "sync_settled_v1.json"


def _load_state_fx() -> dict[str, Any]:
    return json.loads(STATE_FIXTURE.read_text(encoding="utf-8"))


def _load_settled_fx() -> dict[str, Any]:
    return json.loads(SETTLED_FIXTURE.read_text(encoding="utf-8"))


def _managed_settings(**extra: str):
    env = {
        "AUTH_MODE": "strict",
        "AUTH_JWT_SECRET": "b4-routes-test-secret-0123456789abcdef0123456789abcdef",
        "AUTH_JWT_ACCESS_TTL_SECONDS": "900",
        "AUTH_JWT_REFRESH_TTL_SECONDS": "2592000",
        "RATE_LIMIT_ENABLED": "false",
    }
    env.update(extra)
    return load_settings_from_env(env)


def _compat_settings():
    return load_settings_from_env(
        {
            "AUTH_MODE": "legacy_compat",
            "LEGACY_COMPAT_ACKNOWLEDGED": "true",
            "DEFAULT_TENANT_ID": "default",
            "RATE_LIMIT_ENABLED": "false",
        }
    )


@pytest.fixture
def isolated_app(monkeypatch):
    monkeypatch.setenv("AUTH_MODE", "strict")
    monkeypatch.setenv("AUTH_JWT_SECRET", "b4-routes-test-secret-0123456789abcdef0123456789abcdef")

    mem_auth = InMemoryAuthRepository()
    mem_settled = InMemorySyncSettledRepository(auth_repo=mem_auth)
    mem_state = InMemorySyncStateRepository(auth_repo=mem_auth, settled_repo=mem_settled)
    settings = _managed_settings()
    orig_overrides = dict(app_main.app.dependency_overrides)

    app_main.app.dependency_overrides[routes.get_settings] = lambda: settings
    app_main.app.dependency_overrides[auth_routes.get_auth_repository] = lambda: mem_auth
    app_main.app.dependency_overrides[sync_settled_routes.get_sync_repo] = lambda: mem_settled
    app_main.app.dependency_overrides[sync_state_routes.get_state_repo] = lambda: mem_state

    try:
        client = TestClient(app_main.app, raise_server_exceptions=False)
        yield client, mem_auth, mem_settled, mem_state, settings
    finally:
        app_main.app.dependency_overrides.clear()
        app_main.app.dependency_overrides.update(orig_overrides)


def _register_and_headers(client: TestClient, email: str = "b4user@example.com") -> dict[str, str]:
    resp = client.post(
        "/auth/register",
        json={"email": email, "password": "StrongPassword!123", "display_name": "B4User"},
    )
    assert resp.status_code == 201, resp.text
    token = resp.json()["tokens"]["access_token"]
    return {"Authorization": f"Bearer {token}"}


def _seed_settled_epoch_and_record(
    client: TestClient,
    headers: dict[str, str],
    *,
    epoch_id: str = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
    record_id: str = "11111111-1111-4111-8111-111111111111",
) -> None:
    fx = _load_settled_fx()
    r1 = client.post(
        "/sync/settled/push",
        headers=headers,
        json={
            "ops": [
                {
                    "kind": "epoch_create",
                    "payloadVersion": 1,
                    "epoch_id": epoch_id,
                    "payload": fx["validActiveEpoch"],
                }
            ]
        },
    )
    assert r1.status_code == 200, r1.text

    rec_base = dict(fx["negativeDrawdownRecord"])
    rec_payload = {**rec_base["record"], "epochId": epoch_id}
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
    r2 = client.post(
        "/sync/settled/push",
        headers=headers,
        json={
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
    )
    assert r2.status_code == 200, r2.text


def test_b_path_rejects_anonymous_legacy_compat_and_sets_no_store(isolated_app):
    client, _auth, _settled, _state, _cfg = isolated_app
    compat = _compat_settings()
    app_main.app.dependency_overrides[routes.get_settings] = lambda: compat
    fx = _load_state_fx()
    rid = "11111111-1111-4111-8111-111111111111"

    responses = [
        client.get("/sync/state"),
        client.put("/sync/state/settings", json={"expectedVersion": 0, "payload": fx["validSettingsPayload"]}),
        client.put(f"/sync/state/review-archives/{rid}", json={"expectedVersion": 0, "payload": None}),
        client.put("/sync/state/pending/pending_training", json={"expectedVersion": 0, "payload": None}),
    ]
    for r in responses:
        assert r.status_code == 401
        assert r.json() == {"error": "unauthorized"}
        assert r.headers.get("cache-control") == "no-store"
        assert r.headers.get("pragma") == "no-cache"


def test_settings_put_422_409_conflict_snapshot_and_account_delete_wipe(isolated_app):
    client, _auth, _settled, state_repo, _cfg = isolated_app
    headers = _register_and_headers(client)
    fx = _load_state_fx()

    # Duplicate JSON key rejected via strict raw JSON scanner
    dup_resp = client.put(
        "/sync/state/settings",
        headers={**headers, "content-type": "application/json"},
        content=b'{"expectedVersion":0,"expectedVersion":1,"payload":null}',
    )
    assert dup_resp.status_code == 422
    assert dup_resp.json() == {"error": "validation_error"}

    # Absent settings expectedVersion=1 -> 409 version_conflict (0, null)
    bad_ver = client.put(
        "/sync/state/settings",
        headers=headers,
        json={"expectedVersion": 1, "payload": fx["validSettingsPayload"]},
    )
    assert bad_ver.status_code == 409
    assert bad_ver.json() == {"error": "version_conflict", "currentVersion": 0, "current": None}
    assert bad_ver.headers.get("cache-control") == "no-store"

    # First write -> version=1
    ok1 = client.put(
        "/sync/state/settings",
        headers=headers,
        json={"expectedVersion": 0, "payload": fx["validSettingsPayload"]},
    )
    assert ok1.status_code == 200, ok1.text
    b1 = ok1.json()
    assert b1["version"] == 1
    assert b1["stateSeq"] == 1
    assert b1["changed"] is True

    # Stale write -> 409 carrying latest authoritative current snapshot
    stale = client.put(
        "/sync/state/settings",
        headers=headers,
        json={"expectedVersion": 0, "payload": fx["validSettingsPayload"]},
    )
    assert stale.status_code == 409
    stale_body = stale.json()
    assert stale_body["error"] == "version_conflict"
    assert stale_body["currentVersion"] == 1
    assert stale_body["current"]["stateSeq"] == 1
    assert stale_body["current"]["payload"] == fx["validSettingsPayload"]

    uid = client.get("/auth/me", headers=headers).json()["user"]["user_id"]
    # Account delete wipes all B rows and rejects subsequent calls with 401
    del_resp = client.delete(
        "/auth/account",
        headers={**headers, "X-Confirm-Account-Deletion": "DELETE"},
    )
    assert del_resp.status_code == 204
    after_del = client.get("/sync/state", headers=headers)
    assert after_del.status_code == 401
    assert not state_repo.has_any_rows_for_user(uid)


def test_review_archive_pending_cross_stream_pull_and_precedence(isolated_app):
    client, _auth, _settled, _state, _cfg = isolated_app
    headers = _register_and_headers(client)
    fx = _load_state_fx()
    rid = "11111111-1111-4111-8111-111111111111"

    # Invalid path params -> 422
    assert client.put(
        "/sync/state/review-archives/NOT-A-UUID",
        headers=headers,
        json={"expectedVersion": 0, "payload": None},
    ).status_code == 422
    assert client.put(
        "/sync/state/pending/pending_unknown",
        headers=headers,
        json={"expectedVersion": 0, "payload": None},
    ).status_code == 422

    # Missing settled record precedence over expectedVersion != 0
    miss_arch = client.put(
        f"/sync/state/review-archives/{rid}",
        headers=headers,
        json={"expectedVersion": 4, "payload": fx["validReviewArchivePayload"]},
    )
    assert miss_arch.status_code == 409
    assert miss_arch.json() == {"error": "settled_record_not_found", "currentVersion": 0, "current": None}

    _seed_settled_epoch_and_record(client, headers, record_id=rid)

    # Put settings, pending_training, review_archive
    assert (
        client.put(
            "/sync/state/settings",
            headers=headers,
            json={"expectedVersion": 0, "payload": fx["validSettingsPayload"]},
        ).status_code
        == 200
    )
    assert (
        client.put(
            "/sync/state/pending/pending_training",
            headers=headers,
            json={"expectedVersion": 0, "payload": fx["validPendingTrainingPayload"]},
        ).status_code
        == 200
    )
    assert (
        client.put(
            f"/sync/state/review-archives/{rid}",
            headers=headers,
            json={"expectedVersion": 0, "payload": fx["validReviewArchivePayload"]},
        ).status_code
        == 200
    )
    # Tombstone review archive, then test stale expectedVersion -> 409 version_conflict
    del_arch = client.put(
        f"/sync/state/review-archives/{rid}",
        headers=headers,
        json={"expectedVersion": 1, "payload": None},
    )
    assert del_arch.status_code == 200
    stale_revive = client.put(
        f"/sync/state/review-archives/{rid}",
        headers=headers,
        json={"expectedVersion": 1, "payload": fx["validReviewArchivePayload"]},
    )
    assert stale_revive.status_code == 409
    assert stale_revive.json()["error"] == "version_conflict"
    assert stale_revive.json()["currentVersion"] == 2
    assert stale_revive.json()["current"]["payload"] is None

    # Pull first page with limit=2 across settings -> pending_states -> review_archives
    p1 = client.get("/sync/state?since_state_seq=0&limit=2", headers=headers)
    assert p1.status_code == 200, p1.text
    b1 = p1.json()
    assert b1["settings"]["stateSeq"] == 1
    assert len(b1["pendingStates"]) == 1
    assert b1["reviewArchives"] == []
    assert b1["hasMore"] is True
    assert b1["commitStateSeq"] is None
    assert isinstance(b1["nextCursor"], str)
    cur = b1["nextCursor"]

    # Page 0 max_state_seq expired -> 409 snapshot_expired with watermarks
    expired_p0 = client.get("/sync/state?since_state_seq=0&max_state_seq=1&limit=10", headers=headers)
    assert expired_p0.status_code == 409
    assert expired_p0.json()["error"] == "snapshot_expired"
    assert expired_p0.json()["settledSeqWatermark"] >= 2
    assert expired_p0.json()["stateSeqWatermark"] == 4

    # Page 0 at_settled_seq mismatch -> 409 snapshot_expired
    expired_settled = client.get("/sync/state?since_state_seq=0&at_settled_seq=999&limit=10", headers=headers)
    assert expired_settled.status_code == 409
    assert expired_settled.json()["error"] == "snapshot_expired"

    # Validation errors MUST precede 409 snapshot_expired even when snapshot is expired!
    bad_cursor_with_expired = client.get(
        "/sync/state?since_state_seq=0&max_state_seq=1&cursor=not-a-valid-cursor",
        headers=headers,
    )
    assert bad_cursor_with_expired.status_code == 422
    assert bad_cursor_with_expired.json() == {"error": "validation_error"}

    unknown_param = client.get("/sync/state?since_state_seq=0&extra=1", headers=headers)
    assert unknown_param.status_code == 422

    # Concurrent B write expires cursor -> 409 snapshot_expired
    assert (
        client.put(
            "/sync/state/settings",
            headers=headers,
            json={"expectedVersion": 1, "payload": {**fx["validSettingsPayload"], "commissionRate": 0.0004}},
        ).status_code
        == 200
    )
    cur_expired = client.get("/sync/state", params={"since_state_seq": 0, "limit": 2, "cursor": cur}, headers=headers)
    assert cur_expired.status_code == 409
    assert cur_expired.json()["error"] == "snapshot_expired"

    # Filtered namespace pull preserves global latest_state_seq while returning commitStateSeq = None
    flt = client.get(
        "/sync/state?since_state_seq=0&namespaces=pending_states",
        headers=headers,
    )
    assert flt.status_code == 200
    fb = flt.json()
    assert fb["latestStateSeq"] == 5
    assert fb["commitStateSeq"] is None
    assert fb["settings"] is None and fb["reviewArchives"] == [] and len(fb["pendingStates"]) == 1

    # since_state_seq > state_seq_watermark does not regress commitStateSeq
    ahead = client.get("/sync/state?since_state_seq=999", headers=headers)
    assert ahead.status_code == 200
    assert ahead.json()["commitStateSeq"] == 999

    # Non-ASCII cursor MUST return 422 (not 500) even when snapshot is stale
    for bad_cur in ("中文.sig", "abc.中文", "!" * 10 + ".sig"):
        r_cur = client.get(
            "/sync/state",
            params={"since_state_seq": 0, "max_state_seq": 0, "cursor": bad_cur},
            headers=headers,
        )
        assert r_cur.status_code == 422
        assert r_cur.json() == {"error": "validation_error"}

    # Omitting payload on PUT archive / PUT pending MUST return 422 without mutating server state
    snap_before = client.get("/sync/state?since_state_seq=0&namespaces=pending_states", headers=headers).json()
    assert client.put(f"/sync/state/review-archives/{rid}", headers=headers, json={"expectedVersion": 2}).status_code == 422
    assert client.put("/sync/state/pending/pending_training", headers=headers, json={"expectedVersion": 1}).status_code == 422
    snap_after = client.get("/sync/state?since_state_seq=0&namespaces=pending_states", headers=headers).json()
    assert snap_after["latestStateSeq"] == snap_before["latestStateSeq"]
    assert snap_after["pendingStates"] == snap_before["pendingStates"]


def test_review_archive_exact_single_row_524288_vs_524289_http_boundary(isolated_app):
    client, _auth, _settled, _state, _cfg = isolated_app
    headers = _register_and_headers(client, email="boundary@example.com")
    fx = _load_state_fx()
    rid = "11111111-1111-4111-8111-111111111111"
    _seed_settled_epoch_and_record(client, headers, record_id=rid)

    from app.sync_settled_models import canonical_json_bytes_text
    from app.sync_state_retypers import (
        canonical_review_archive_payload_to_dict,
        parse_review_archive_put_request,
    )

    base = dict(fx["validReviewArchivePayload"])
    base["saved"] = dict(base["saved"])
    base["saved"]["unknownTopLevel"] = [{"key": "pad", "rawValue": '""'}]
    req0 = parse_review_archive_put_request(json.dumps({"expectedVersion": 0, "payload": base}).encode("utf-8"))
    _, base_len = canonical_json_bytes_text(canonical_review_archive_payload_to_dict(req0.payload))
    pad_ok = "a" * (524288 - base_len)
    base["saved"]["unknownTopLevel"] = [{"key": "pad", "rawValue": json.dumps(pad_ok)}]

    ok_resp = client.put(
        f"/sync/state/review-archives/{rid}",
        headers=headers,
        json={"expectedVersion": 0, "payload": base},
    )
    assert ok_resp.status_code == 200, ok_resp.text

    base["saved"]["unknownTopLevel"] = [{"key": "pad", "rawValue": json.dumps(pad_ok + "b")}]
    too_big_resp = client.put(
        f"/sync/state/review-archives/{rid}",
        headers=headers,
        json={"expectedVersion": 1, "payload": base},
    )
    assert too_big_resp.status_code == 413
    assert too_big_resp.json() == {"error": "payload_too_large"}
    assert too_big_resp.headers.get("cache-control") == "no-store"


def test_503_service_unavailable_when_state_pg_down(isolated_app):
    client, _auth, _settled, _state, _cfg = isolated_app
    headers = _register_and_headers(client)

    class _DownConn:
        def transaction(self, *args, **kwargs):
            raise ConnectionError("db down")

    class _DownAcq:
        async def __aenter__(self):
            return _DownConn()

        async def __aexit__(self, *a):
            return False

    class _DownPool:
        def acquire(self):
            return _DownAcq()

    app_main.app.dependency_overrides[sync_state_routes.get_state_repo] = (
        lambda: AsyncpgSyncStateRepository(_DownPool())
    )
    r = client.get("/sync/state", headers=headers)
    assert r.status_code == 503
    assert r.json() == {"error": "service_unavailable"}


def test_real_local_tcp_sync_state_2mib_body_limit_middleware(isolated_app):
    """Over real localhost TCP uvicorn, >2 MiB body on /sync/state/settings returns 413."""
    import uvicorn

    client, _auth, _settled, _state, _cfg = isolated_app
    headers = _register_and_headers(client)

    config = uvicorn.Config(app_main.app, host="127.0.0.1", port=0, log_level="error")
    server = uvicorn.Server(config)
    sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    sock.bind(("127.0.0.1", 0))
    port = sock.getsockname()[1]
    sock.close()
    config.port = port

    th = threading.Thread(target=server.run, daemon=True)
    th.start()
    try:
        deadline = time.monotonic() + 5.0
        while not server.started and time.monotonic() < deadline:
            time.sleep(0.02)
        assert server.started

        big = b'{"expectedVersion":0,"payload":' + b'"' + (b"x" * 2_097_200) + b'"}'
        req_hdrs = (
            f"PUT /sync/state/settings HTTP/1.1\r\n"
            f"Host: 127.0.0.1:{port}\r\n"
            f"Authorization: {headers['Authorization']}\r\n"
            f"Content-Type: application/json\r\n"
            f"Content-Length: {len(big)}\r\n"
            f"Connection: close\r\n\r\n"
        ).encode("ascii")
        with socket.create_connection(("127.0.0.1", port), timeout=5.0) as s:
            s.sendall(req_hdrs + big[:65536])
            chunks = []
            while True:
                data = s.recv(4096)
                if not data:
                    break
                chunks.append(data)
        raw_resp = b"".join(chunks).decode("latin-1")
        assert "413" in raw_resp.splitlines()[0]
        assert "payload_too_large" in raw_resp
        assert "no-store" in raw_resp.lower()
    finally:
        server.should_exit = True
        th.join(timeout=5.0)


def test_http_unhashable_chart_and_pane_enum_values_return_422_and_full_swift_fixture_roundtrips(isolated_app):
    """HTTP PUT /sync/state/settings must return 422 (never 500) on []/{} enum values and roundtrip full Swift fixture."""
    fx = _load_state_fx()
    client, _auth, _settled, _state, _cfg = isolated_app
    headers = _register_and_headers(client)

    for unhashable in ([], {}):
        for mut_target in ("lineStyle_dash", "maSlot_dash", "vwap_mode"):
            mut_cfg = json.loads(fx["validSettingsPayload"]["chartIndicatorConfigRaw"])
            if mut_target == "lineStyle_dash":
                mut_cfg["main"]["boll"]["upperStyle"]["dashStyle"] = unhashable
            elif mut_target == "maSlot_dash":
                mut_cfg["main"]["maLines"][0]["dashStyle"] = unhashable
            else:
                mut_cfg["main"]["vwap"]["mode"] = unhashable
            resp = client.put(
                "/sync/state/settings",
                headers=headers,
                json={
                    "expectedVersion": 0,
                    "payload": {**fx["validSettingsPayload"], "chartIndicatorConfigRaw": json.dumps(mut_cfg)},
                },
            )
            assert resp.status_code == 422, (mut_target, unhashable, resp.text)

        mut_pane = json.loads(fx["validSettingsPayload"]["periodPaneConfigRaw"])
        mut_pane["defaultDualPair"]["upper"] = unhashable
        resp_pane = client.put(
            "/sync/state/settings",
            headers=headers,
            json={
                "expectedVersion": 0,
                "payload": {**fx["validSettingsPayload"], "periodPaneConfigRaw": json.dumps(mut_pane)},
            },
        )
        assert resp_pane.status_code == 422

    ok_put = client.put(
        "/sync/state/settings",
        headers=headers,
        json={"expectedVersion": 0, "payload": fx["validSettingsPayload"]},
    )
    assert ok_put.status_code == 200
    pulled = client.get("/sync/state", headers=headers)
    assert pulled.status_code == 200
    pulled_payload = pulled.json()["settings"]["payload"]
    assert pulled_payload == ok_put.json()["payload"]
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
        assert pulled_payload[scalar_key] == expected_settings[scalar_key]
    for raw_key in (
        "drawingGlobalDefaultsRaw",
        "chartIndicatorConfigRaw",
        "periodPaneConfigRaw",
        "unknownFieldsRaw",
    ):
        assert json.loads(pulled_payload[raw_key]) == json.loads(expected_settings[raw_key])
    cfg_back = json.loads(pulled_payload["chartIndicatorConfigRaw"])
    assert len(cfg_back["main"]["maLines"]) == 6
    assert len(cfg_back["subChartParams"]) == 22


def test_b4_http_put_get_selective_null_omission_and_versioned_pending_validation(isolated_app):
    client, _auth, _settled, _state, _settings = isolated_app
    headers = _register_and_headers(client, "b4-versioned-pending@example.com")
    _seed_settled_epoch_and_record(client, headers)
    fx = _load_state_fx()

    # 1) Legacy PUT with explicit null on new fields omits them on PUT+GET while preserving existing explicit null fields
    pt_leg_in = {
        **fx["validPendingTrainingPayload"],
        "drawingDefaultStyle": None,
        "periodPaneStateRaw": None,
        "unknownFieldsRaw": None,
        "epochClientId": None,
        "epochRevision": None,
        "writerVersion": None,
    }
    put_pt_leg = client.put(
        "/sync/state/pending/pending_training",
        headers=headers,
        json={"expectedVersion": 0, "payload": pt_leg_in},
    )
    assert put_pt_leg.status_code == 200, put_pt_leg.text
    pt_leg_body = put_pt_leg.json()["payload"]
    assert "writerVersion" not in pt_leg_body
    for k in ("drawingDefaultStyle", "periodPaneStateRaw", "unknownFieldsRaw", "epochClientId", "epochRevision"):
        assert k in pt_leg_body and pt_leg_body[k] is None

    pr_leg_in = {
        **fx["validPendingReplayPayload"],
        "drawingDefaultStyle": None,
        "periodPaneStateRaw": None,
        "unknownFieldsRaw": None,
        "writerVersion": None,
        "replaySessionKey": None,
    }
    put_pr_leg = client.put(
        "/sync/state/pending/pending_replay",
        headers=headers,
        json={"expectedVersion": 0, "payload": pr_leg_in},
    )
    assert put_pr_leg.status_code == 200, put_pr_leg.text
    pr_leg_body = put_pr_leg.json()["payload"]
    assert "writerVersion" not in pr_leg_body and "replaySessionKey" not in pr_leg_body
    for k in ("drawingDefaultStyle", "periodPaneStateRaw", "unknownFieldsRaw"):
        assert k in pr_leg_body and pr_leg_body[k] is None

    pull_leg = client.get("/sync/state", headers=headers)
    assert pull_leg.status_code == 200, pull_leg.text
    slots_leg = {row["slot"]: row["payload"] for row in pull_leg.json()["pendingStates"]}
    assert "writerVersion" not in slots_leg["pending_training"]
    assert slots_leg["pending_training"]["drawingDefaultStyle"] is None
    assert "writerVersion" not in slots_leg["pending_replay"]
    assert "replaySessionKey" not in slots_leg["pending_replay"]
    assert slots_leg["pending_replay"]["unknownFieldsRaw"] is None

    # 2) Versioned v1 PUT/GET roundtrips keep writerVersion=1 and replaySessionKey; invalid payloads return 422
    put_pt_v1 = client.put(
        "/sync/state/pending/pending_training",
        headers=headers,
        json={"expectedVersion": 1, "payload": {**fx["validPendingTrainingPayload"], "writerVersion": 1}},
    )
    assert put_pt_v1.status_code == 200, put_pt_v1.text
    assert put_pt_v1.json()["payload"]["writerVersion"] == 1

    put_pr_v1 = client.put(
        "/sync/state/pending/pending_replay",
        headers=headers,
        json={
            "expectedVersion": 1,
            "payload": {
                **fx["validPendingReplayPayload"],
                "writerVersion": 1,
                "replaySessionKey": "replay-session-abc",
            },
        },
    )
    assert put_pr_v1.status_code == 200, put_pr_v1.text
    assert put_pr_v1.json()["payload"]["writerVersion"] == 1
    assert put_pr_v1.json()["payload"]["replaySessionKey"] == "replay-session-abc"

    pull_v1 = client.get("/sync/state", headers=headers)
    assert pull_v1.status_code == 200, pull_v1.text
    slots_v1 = {row["slot"]: row["payload"] for row in pull_v1.json()["pendingStates"]}
    assert slots_v1["pending_training"]["writerVersion"] == 1
    assert slots_v1["pending_replay"]["writerVersion"] == 1
    assert slots_v1["pending_replay"]["replaySessionKey"] == "replay-session-abc"

    for bad_slot, bad_payload in (
        ("pending_training", {**fx["validPendingTrainingPayload"], "writerVersion": 2}),
        ("pending_training", {**fx["validPendingTrainingPayload"], "writerVersion": 1, "trainingSetSchemaVersion": 2}),
        ("pending_replay", {**fx["validPendingReplayPayload"], "writerVersion": 1}),
        ("pending_replay", {**fx["validPendingReplayPayload"], "writerVersion": 1, "replaySessionKey": "  "}),
        ("pending_replay", {**fx["validPendingReplayPayload"], "writerVersion": 1, "replaySessionKey": 123}),
    ):
        r_bad = client.put(
            f"/sync/state/pending/{bad_slot}",
            headers=headers,
            json={"expectedVersion": 2, "payload": bad_payload},
        )
        assert r_bad.status_code == 422, (bad_slot, r_bad.text)
