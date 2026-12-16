"""WP-B5 生产容器隔离、Compose 渲染与云/NAS 运维手册防漂移守卫测试。"""
from __future__ import annotations

import ast
import hashlib
import json
import re
import subprocess
from pathlib import Path

import pglast
import pytest
import yaml
from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric import ec

import qmt_pilot_db
from app.config import load_apple_settings_from_env, load_settings_from_env
from qmt_pilot_db import CONTRACT_VERSION
from tests.test_compose_deployment import _compose_cli

REPO_ROOT = Path(__file__).resolve().parents[2]
BACKEND_DIR = REPO_ROOT / "backend"
PROD_COMPOSE_PATH = BACKEND_DIR / "docker-compose.prod.yml"
ENV_EXAMPLE_PATH = BACKEND_DIR / ".env.example"
DEPLOY_CLOUD_PATH = BACKEND_DIR / "DEPLOY_CLOUD.md"
NAS_RUNBOOK_PATH = REPO_ROOT / "docs" / "runbooks" / "2026-08-24-qmt-nas-deployment.md"
SCHEMA_SQL_PATH = BACKEND_DIR / "sql" / "schema.sql"
P6B_SQL_PATH = REPO_ROOT / "docs" / "runbooks" / "2026-08-24-qmt-nas-p6b-schema-shape-check.sql"
OPENAPI_YAML_PATH = BACKEND_DIR / "openapi.yaml"
CONFIG_PY_PATH = BACKEND_DIR / "app" / "config.py"

_MOCK_JWT_SECRET = "j" * 64
_MOCK_APPLE_KEY_B64 = "a2lkMS1zZWNyZXQtMzItYnl0ZXMtbWluaW11bS1va2F5"


def _ephemeral_test_p256_pem_escaped() -> str:
    priv = ec.generate_private_key(ec.SECP256R1())
    pem = priv.private_bytes(
        encoding=serialization.Encoding.PEM,
        format=serialization.PrivateFormat.PKCS8,
        encryption_algorithm=serialization.NoEncryption(),
    ).decode("ascii")
    return pem.strip().replace("\n", "\\n")


_SECRET_SUBSTRINGS = (
    "AUTH_JWT_SECRET",
    "APPLE_PRIVATE_KEY",
    "APPLE_TOKEN_ENCRYPTION",
    "S3_SECRET_ACCESS_KEY",
    "S3_ACCESS_KEY_ID",
    "SYNC_CURSOR_HMAC_SECRET",
    "POSTGRES_PASSWORD",
)
_EXPECTED_APPLE_VARS = {
    "APPLE_AUTH_ENABLED",
    "APPLE_ALLOWED_AUDIENCES",
    "APPLE_ALLOWED_ORIGIN",
    "APPLE_ISSUER",
    "APPLE_JWKS_URL",
    "APPLE_TOKEN_URL",
    "APPLE_REVOKE_URL",
    "APPLE_TEAM_ID",
    "APPLE_KEY_ID",
    "APPLE_PRIVATE_KEY_PEM",
    "APPLE_CHALLENGE_TTL_SECONDS",
    "APPLE_JWKS_CACHE_TTL_SECONDS",
    "APPLE_HTTP_TIMEOUT_SECONDS",
    "APPLE_HTTP_MAX_INFLIGHT",
    "APPLE_TOKEN_ENCRYPTION_KEYS",
    "APPLE_TOKEN_ENCRYPTION_ACTIVE_KEY_ID",
    "APPLE_REVOCATION_POLL_INTERVAL_SECONDS",
    "APPLE_REVOCATION_LEASE_SECONDS",
    "APPLE_REVOCATION_MAX_ATTEMPTS",
}


def _write_mock_prod_env(path: Path) -> None:
    lines = [
        "POSTGRES_USER=kline_prod",
        "POSTGRES_PASSWORD=pg_super_secret_32_bytes_minimum_value",
        "POSTGRES_DB=kline_trainer_prod_db",
        "DATABASE_URL=postgresql://kline_prod:pg_super_secret_32_bytes_minimum_value@db:5432/kline_trainer_prod_db",
        f"AUTH_JWT_SECRET={_MOCK_JWT_SECRET}",
        "AUTH_JWT_ISSUER=https://api.example.com",
        "AUTH_JWT_AUDIENCE=kline-trainer-app",
        "AUTH_JWT_LEEWAY_SECONDS=30",
        "AUTH_ACCESS_TOKEN_TTL_SECONDS=900",
        "AUTH_REFRESH_TOKEN_TTL_SECONDS=2592000",
        "AUTH_DELETE_REAUTH_MAX_AGE_SECONDS=300",
        "AUTH_SCRYPT_MAX_WORKERS=2",
        "AUTH_SCRYPT_MAX_INFLIGHT=16",
        "AUTH_RATE_LIMIT_IP_MAX_REQUESTS=30",
        "AUTH_RATE_LIMIT_EMAIL_MAX_REQUESTS=10",
        "DEFAULT_TENANT_ID=anonymous_default",
        "APPLE_AUTH_ENABLED=true",
        "APPLE_ALLOWED_AUDIENCES=com.example.kline",
        "APPLE_ALLOWED_ORIGIN=https://appleid.apple.com",
        "APPLE_ISSUER=https://appleid.apple.com",
        "APPLE_JWKS_URL=https://appleid.apple.com/auth/keys",
        "APPLE_TOKEN_URL=https://appleid.apple.com/auth/token",
        "APPLE_REVOKE_URL=https://appleid.apple.com/auth/revoke",
        "APPLE_TEAM_ID=TEAM123456",
        "APPLE_KEY_ID=KEY1234567",
        f'APPLE_PRIVATE_KEY_PEM="{_ephemeral_test_p256_pem_escaped()}"',
        "APPLE_CHALLENGE_TTL_SECONDS=300",
        "APPLE_JWKS_CACHE_TTL_SECONDS=3600",
        "APPLE_HTTP_TIMEOUT_SECONDS=5",
        "APPLE_HTTP_MAX_INFLIGHT=8",
        f"APPLE_TOKEN_ENCRYPTION_KEYS=kid1:b64:{_MOCK_APPLE_KEY_B64}",
        "APPLE_TOKEN_ENCRYPTION_ACTIVE_KEY_ID=kid1",
        "APPLE_REVOCATION_POLL_INTERVAL_SECONDS=30",
        "APPLE_REVOCATION_LEASE_SECONDS=60",
        "APPLE_REVOCATION_MAX_ATTEMPTS=12",
        "SYNC_CURSOR_HMAC_SECRET=" + ("s" * 48),
        "SYNC_MAX_LIVE_EPOCHS=2000",
        "SYNC_MAX_LIVE_RECORDS=50000",
        "SYNC_MAX_LIVE_TRADE_OPS=100000",
        "SYNC_MAX_OPS_PER_RECORD=200",
        "SYNC_MAX_OPS_PER_PUSH=500",
        "SYNC_MAX_PULL_LIMIT=500",
        "SYNC_MAX_PULL_TRADE_OPS=1000",
        "SYNC_MAX_PAYLOAD_BYTES=104857600",
        "SYNC_MAX_LIVE_REVIEW_ARCHIVES=5000",
        "SYNC_MAX_TOTAL_REVIEW_ARCHIVES=10000",
        "SYNC_STATE_MAX_ROW_BYTES=262144",
        "S3_ENDPOINT_URL=https://s3.example.com",
        "S3_REGION=auto",
        "S3_BUCKET=kline-prod-bucket",
        "S3_KEY_PREFIX=prod/v1/",
        "S3_ACCESS_KEY_ID=AKIA_MOCK_PROD",
        "S3_SECRET_ACCESS_KEY=secret_s3_prod_value",
        "S3_PRESIGN_TTL_SECONDS=180",
        "S3_ADDRESSING_STYLE=path",
        "RATE_LIMIT_WINDOW_SECONDS=60",
        "RATE_LIMIT_IP_MAX_REQUESTS=120",
        "RATE_LIMIT_USER_MAX_REQUESTS=60",
        "MAX_RATE_LIMIT_BUCKETS=50000",
        "LEASE_RECLAIM_INTERVAL_SECONDS=30",
        "CADDY_SITE_ADDRESS=api.example.com",
        "TRAINING_SET_CACHE_POLICY=no_store",
    ]
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")


def _render_prod_compose_json(
    tmp_path: Path,
    *,
    extra_compose_files: tuple[Path, ...] = (),
) -> dict:
    compose_cmd, env = _compose_cli(tmp_path)
    env_file = tmp_path / "prod.mock.env"
    if not env_file.exists():
        _write_mock_prod_env(env_file)

    cmd = [*compose_cmd, "-f", str(PROD_COMPOSE_PATH)]
    for cf in extra_compose_files:
        cmd.extend(["-f", str(cf)])
    cmd.extend(["--env-file", str(env_file), "config", "--format", "json"])
    proc = subprocess.run(
        cmd,
        cwd=REPO_ROOT,
        env=env,
        capture_output=True,
        text=True,
        check=False,
    )
    assert proc.returncode == 0, f"docker compose config 失败:\nstdout={proc.stdout}\nstderr={proc.stderr}"
    return json.loads(proc.stdout)


def test_rendered_prod_compose_isolation_pinning_and_scheduler_allowlist(tmp_path: Path) -> None:
    """验证渲染后的 docker-compose.prod.yml 满足隔离网桥、零密钥泄露、@sha256: 钉死、护栏与调度器白名单。"""
    cfg = _render_prod_compose_json(tmp_path)
    assert cfg["name"] == "kline-trainer-prod"

    networks = cfg["networks"]
    assert set(networks.keys()) == {"public", "internal", "egress"}
    assert networks["internal"].get("internal") is True
    assert (networks["internal"].get("driver_opts") or {}).get("com.docker.network.bridge.gateway_mode_ipv4") == "isolated"
    assert networks["egress"].get("internal") is not True
    assert networks["public"].get("internal") is not True

    services = cfg["services"]
    assert {"db", "api", "scheduler", "caddy"} <= set(services.keys())

    # 1. db 严格内部隔离且零业务密钥/零端口/零 env_file
    db = services["db"]
    assert set((db.get("networks") or {}).keys()) == {"internal"}
    assert not db.get("ports")
    assert not db.get("env_file")
    db_env = set((db.get("environment") or {}).keys())
    assert db_env == {"POSTGRES_USER", "POSTGRES_PASSWORD", "POSTGRES_DB"}

    # 2. api 与 scheduler 仅挂 internal + egress、零端口暴露、零 env_file
    for svc_name in ("api", "scheduler"):
        svc = services[svc_name]
        assert set((svc.get("networks") or {}).keys()) == {"internal", "egress"}
        assert not svc.get("ports")
        assert not svc.get("env_file")

    # 3. scheduler 严格只收允许白名单环境，绝不透传 AUTH_JWT_SECRET / S3_* / SYNC_* / POSTGRES_PASSWORD
    sched_env = services["scheduler"]["environment"]
    expected_sched_keys = {
        "DATABASE_URL",
        "STORAGE_BACKEND",
        "SCHEDULER_MODE",
        "LEASE_RECLAIM_INTERVAL_SECONDS",
        *_EXPECTED_APPLE_VARS,
    }
    assert set(sched_env.keys()) == expected_sched_keys
    assert sched_env["STORAGE_BACKEND"] == "s3"
    assert sched_env["SCHEDULER_MODE"] == "reclaim_only"
    for forbidden_key in sched_env:
        assert forbidden_key != "AUTH_JWT_SECRET"
        assert forbidden_key != "POSTGRES_PASSWORD"
        assert not forbidden_key.startswith("S3_")
        assert not forbidden_key.startswith("SYNC_")

    # 4. api 生产 fail-closed 护栏锁定
    api_env = services["api"]["environment"]
    assert api_env["AUTH_MODE"] == "strict"
    assert api_env["LEGACY_COMPAT_ACKNOWLEDGED"] == "false"
    assert api_env["ALLOW_LEGACY_GET_META"] == "false"
    assert api_env["ALLOW_LEGACY_LEASELESS_DOWNLOAD"] == "false"
    assert api_env["STORAGE_BACKEND"] == "s3"
    assert api_env["S3_ALLOW_INSECURE_HTTP"] == "false"
    assert api_env["RATE_LIMIT_ENABLED"] == "true"

    # 5. caddy 仅挂 public + internal，仅暴露 80/443，且零后端密钥
    caddy = services["caddy"]
    assert set((caddy.get("networks") or {}).keys()) == {"public", "internal"}
    published_ports = {int(p["published"]) for p in (caddy.get("ports") or [])}
    assert published_ports == {80, 443}
    for k in (caddy.get("environment") or {}):
        assert not any(s in k for s in _SECRET_SUBSTRINGS)

    # 6. 所有外部预构建镜像（含 profile local-s3）必须保留 @sha256: 精确摘要钉死
    raw_compose = yaml.safe_load(PROD_COMPOSE_PATH.read_text(encoding="utf-8"))
    for svc_name, raw_svc in raw_compose["services"].items():
        if "image" in raw_svc:
            assert "@sha256:" in raw_svc["image"], f"{svc_name} 镜像必须使用 @sha256: 摘要钉死"


def test_prod_compose_release_pin_override_renders_with_reset_null(tmp_path: Path) -> None:
    """验证 DEPLOY_CLOUD.md / NAS 手册使用的 build: !reset null + pull_policy: never 回滚锁定覆写可被 Compose 解析。"""
    override = tmp_path / "rollback-pin.override.yml"
    pinned_digest_id = "sha256:" + ("0" * 64)
    override.write_text(
        "\n".join(
            [
                "services:",
                "  api:",
                "    build: !reset null",
                f"    image: {pinned_digest_id}",
                "    pull_policy: never",
                "  scheduler:",
                "    build: !reset null",
                f"    image: {pinned_digest_id}",
                "    pull_policy: never",
            ]
        )
        + "\n",
        encoding="utf-8",
    )
    cfg = _render_prod_compose_json(tmp_path, extra_compose_files=(override,))
    for svc_name in ("api", "scheduler"):
        svc = cfg["services"][svc_name]
        assert "build" not in svc
        assert svc["image"] == pinned_digest_id
        assert svc["pull_policy"] == "never"


def test_config_ast_keys_wired_into_prod_and_runtime_loaders_enforce_isolation(tmp_path: Path) -> None:
    """用 AST 检查 config.py 全部环境键已接线到生产模板，并验证运行期加载器与密钥复用拦截。"""
    tree = ast.parse(CONFIG_PY_PATH.read_text(encoding="utf-8"))
    config_keys = {
        node.args[0].value
        for node in ast.walk(tree)
        if isinstance(node, ast.Call)
        and isinstance(node.func, ast.Attribute)
        and node.func.attr == "get"
        and node.args
        and isinstance(node.args[0], ast.Constant)
        and isinstance(node.args[0].value, str)
        and node.args[0].value.isupper()
    }
    cfg = _render_prod_compose_json(tmp_path)
    api_env = {k: str(v) for k, v in cfg["services"]["api"]["environment"].items()}
    sched_env = {k: str(v) for k, v in cfg["services"]["scheduler"]["environment"].items()}

    # 仅本地目录与纯 scheduler 参数允许不在 api 中
    assert config_keys - {"TRAINING_SETS_DIR", "SCHEDULER_MODE", "LEASE_RECLAIM_INTERVAL_SECONDS"} <= set(api_env.keys())
    assert {"SCHEDULER_MODE", "LEASE_RECLAIM_INTERVAL_SECONDS"} <= set(sched_env.keys())

    # 运行期 loaders 对渲染环境必须直接可用
    app_settings = load_settings_from_env(api_env)
    assert app_settings.auth_mode == "strict"
    assert app_settings.apple_auth_enabled is True
    assert app_settings.apple_token_encryption_active_key_id == "kid1"
    apple_settings = load_apple_settings_from_env(sched_env)
    assert apple_settings.apple_auth_enabled is True
    assert "kid1" in apple_settings.apple_token_encryption_keys

    # 验证多 <kid> 轮换 + fail-closed 禁止复用 AUTH_JWT_SECRET
    rotated_env = dict(api_env)
    rotated_env["APPLE_TOKEN_ENCRYPTION_KEYS"] = f"kid1:b64:{_MOCK_APPLE_KEY_B64},kid2:hex:{'ab' * 32}"
    rotated_env["APPLE_TOKEN_ENCRYPTION_ACTIVE_KEY_ID"] = "kid2"
    rotated_settings = load_settings_from_env(rotated_env)
    assert set(rotated_settings.apple_token_encryption_keys.keys()) == {"kid1", "kid2"}

    reused_env = dict(api_env)
    reused_env["APPLE_TOKEN_ENCRYPTION_KEYS"] = f"kid1:{_MOCK_JWT_SECRET}"
    with pytest.raises(ValueError, match="AUTH_JWT_SECRET"):
        load_settings_from_env(reused_env)

    # 验证 ENV_EXAMPLE_PATH 不含真实 secret 占位且含关键同步/Apple 说明
    env_example = ENV_EXAMPLE_PATH.read_text(encoding="utf-8")
    assert "SYNC_CURSOR_HMAC_SECRET=" in env_example
    assert "APPLE_TOKEN_ENCRYPTION_KEYS=" in env_example


def test_cloud_and_nas_runbooks_sync_with_code_and_close_m1() -> None:
    """动态校验 DEPLOY_CLOUD.md 与 NAS 手册跟代码真相（1.24 / 1.9 / schema md5 / p6b md5 / 332）及 Round 1-8 + Pre-PR 门禁一致。"""
    deploy_cloud = DEPLOY_CLOUD_PATH.read_text(encoding="utf-8")
    nas_runbook = NAS_RUNBOOK_PATH.read_text(encoding="utf-8")
    schema_sql = SCHEMA_SQL_PATH.read_text(encoding="utf-8")
    p6b_sql = P6B_SQL_PATH.read_text(encoding="utf-8")
    openapi = yaml.safe_load(OPENAPI_YAML_PATH.read_text(encoding="utf-8"))

    schema_md5 = hashlib.md5(schema_sql.encode("utf-8")).hexdigest()
    p6b_md5 = hashlib.md5(p6b_sql.encode("utf-8")).hexdigest()
    openapi_version = str(openapi["info"]["version"])
    table_count = len(re.findall(r"(?im)^CREATE TABLE\b", schema_sql))
    explicit_seq_count = len(re.findall(r"(?im)^CREATE SEQUENCE\b", schema_sql))
    serial_seq_count = len(re.findall(r"\b(?:BIGSERIAL|SERIAL|SMALLSERIAL)\b", schema_sql))
    seq_count = explicit_seq_count + serial_seq_count
    assert table_count == 17 and seq_count == 5
    assert schema_md5 in p6b_sql
    assert "P6b GATE PASS: 165 列 + 119 约束（含主键/外键）+ 48 索引" in p6b_sql

    for doc_name, doc in (("DEPLOY_CLOUD.md", deploy_cloud), ("NAS runbook", nas_runbook)):
        assert CONTRACT_VERSION in doc, f"{doc_name} 缺少 CONTRACT_VERSION={CONTRACT_VERSION}"
        assert openapi_version in doc, f"{doc_name} 缺少 OpenAPI version={openapi_version}"
        assert schema_md5 in doc, f"{doc_name} 缺少 schema.sql md5 {schema_md5}"
        assert p6b_md5 in doc, f"{doc_name} 缺少 HEAD p6b md5 {p6b_md5}"
        assert "165 列 + 119 约束（含主键/外键）+ 48 索引" in doc, f"{doc_name} 缺少 332 项组成"
        assert "332/332" in doc, f"{doc_name} 缺少 332/332 统计"
        assert "POST /training-sets/meta" in doc, f"{doc_name} 缺少 AT_0007 JWT 401/422 验证路由"
        assert "umask 077" in doc, f"{doc_name} 缺少 umask 077 私有备份要求"

    # DEPLOY_CLOUD.md 关键硬门禁
    for token in (
        "gateway_mode_ipv4: isolated",
        "MINIO_WAS_ACTIVE",
        'u.hostname != "db" or port != 5432',
        "pg_largeobject_metadata",
        "_pristine_template0",
        "pg_db_role_setting",
        "pg_database.datacl",
        "pg_dump -Fc --no-owner --no-privileges",
        "pg_restore --data-only --single-transaction --disable-triggers",
        "pg_dump --schema-only",
        "_schema_rt_ref",
        'DROP DATABASE IF EXISTS "${POSTGRES_DB}_old_<opid>"',
        "up -d --no-deps --no-build caddy",
        "-f rollback-pin.override.yml",
        "ALTER DATABASE kline_trainer RENAME TO",
        "public.user_identities.revocation_credentials",
        "public.apple_revocation_outbox",
        "host(a.client_addr)",
        "1110727917",
        "CONFIRM_DISCARD_UNRESOLVED_APPLE_REVOCATIONS",
        "qmt_pilot_db.py reset",
        "qmt_pilot_db.py check",
    ):
        assert token in deploy_cloud, f"DEPLOY_CLOUD.md 缺少关键门禁文本: {token!r}"
    assert "gate-1 --reset" not in deploy_cloud
    # 验证真实的 qmt_pilot_db CLI 子命令确实仅支持 reset 与 check（与 DEPLOY_CLOUD.md §9.2 一致）
    parser = qmt_pilot_db._build_parser()
    assert parser.parse_args(["reset"]).cmd == "reset"
    assert parser.parse_args(["check"]).cmd == "check"

    # NAS runbook 与 SD-R8-OPEN-Major-M1 关闭硬门禁
    for token in (
        "Pre-Check 0",
        "RP-5",
        "RP-1",
        "RP-2",
        "RP-4",
        "RP-3",
        "EVER_EXPOSED=0|1",
        "EVER_EXPOSED=1",
        "POST_OPEN_BACKUP_FILE",
        "SD-R8-OPEN-Major-M1: CLOSED",
        "生产 NAS / Cloud 升级与切流许可",
        "boot-guard-status",
        "BOOT_GUARD_OK",
        "GET /sync/state",
        "GET /training-set/<known_id>/download",
        "AUTH_MODE=legacy_compat",
        "app.scheduler_main",
        "nas-apple-drain",
        "CONFIRM_DISCARD_UNRESOLVED_APPLE_REVOCATIONS",
        "pg_dump -Fc --no-owner --no-privileges",
        "pg_restore --data-only --single-transaction --disable-triggers",
        "pg_dump --schema-only",
        "_schema_rt_ref",
        "cache_size",
        "last_value, is_called",
        "OWNED BY",
        "live-3-row",
        "non-3-row",
    ):
        assert token in nas_runbook, f"NAS runbook 缺少关键文本: {token!r}"
    assert "app.scheduler_main --once" not in nas_runbook, "scheduler_main 不支持 --once 参数，必须使用命名容器超时停止"
    for drain_token in (
        "docker run -d --name nas-apple-drain --network kline-trainer_default --env-file",
        "objid=1110727917",
        "next_retry_at <= NOW()",
        "State.Running",
    ):
        assert drain_token in nas_runbook, f"NAS 0009 排空缺少关键门禁文本: {drain_token!r}"

    # 验证 RP-5 Step 5B-1 单调保留 EVER_EXPOSED=1、同一活动 OP_ID 且不在写保护下跑 P15，且 Step 5B-2 完整拷贝 BACKUP_SHA256
    rp5_pos = nas_runbook.find("| **`RP-5`")
    rp1_pos = nas_runbook.find("| **`RP-1`")
    assert 0 <= rp5_pos < rp1_pos
    rp5_row = nas_runbook[rp5_pos:rp1_pos]
    assert "同一活动 `OP_ID`" in rp5_row
    assert "永远保持 `EVER_EXPOSED=1`" in rp5_row
    assert "POST_OPEN_BACKUP_FILE" in rp5_row
    assert "BACKUP_SHA256=$POST_OPEN_BACKUP_SHA256" in rp5_row
    assert "严禁**在写保护的 `RP-5B-1` 下自动运行破坏性 `P15`" in rp5_row


def test_rp_classifier_ever_exposed_prevents_regression_to_rp4() -> None:
    """行为校验：EVER_EXPOSED=1 与 RP-5B-2 交接 BACKUP_SHA256 状态机路径。"""
    def classify(*, ever_exposed: bool, cutover_attempted: bool, cutover_opened: bool, ingress_active: bool, api_running: bool, backup_ok: bool, schema_stage: str, starting_stage: str, target_stage: str) -> str:
        if cutover_opened and not cutover_attempted:
            return "HARD_STOP"
        same_target = schema_stage == target_stage
        same_start = schema_stage == starting_stage
        if schema_stage != starting_stage and not ever_exposed and not cutover_attempted and not cutover_opened and not backup_ok:
            return "HARD_STOP"
        if ever_exposed or cutover_opened or cutover_attempted or (ingress_active and same_target):
            return "RP-5"
        if same_start and (ingress_active or api_running or not backup_ok):
            return "RP-1"
        if same_start and not ingress_active and not api_running and backup_ok:
            return "RP-2"
        if same_target and not ingress_active and backup_ok:
            return "RP-4"
        if not ingress_active and backup_ok:
            return "RP-3A"
        return "RP-3B"

    # Step 5B-1 清零本轮 CUTOVER_ATTEMPTED=0 但单调保留 EVER_EXPOSED=1 时中断 -> 必须命中 RP-5，而非 RP-4
    assert classify(ever_exposed=True, cutover_attempted=False, cutover_opened=False, ingress_active=False, api_running=True, backup_ok=True, schema_stage="AT_0011", starting_stage="AT_0007", target_stage="AT_0011") == "RP-5"
    # 重设 CUTOVER_ATTEMPTED=1 后再次中断 -> 同样命中 RP-5
    assert classify(ever_exposed=True, cutover_attempted=True, cutover_opened=False, ingress_active=False, api_running=True, backup_ok=True, schema_stage="AT_0011", starting_stage="AT_0007", target_stage="AT_0011") == "RP-5"
    # 首次切流前未曾暴露的 api 烟测中断 -> 命中 RP-4
    assert classify(ever_exposed=False, cutover_attempted=False, cutover_opened=False, ingress_active=False, api_running=True, backup_ok=True, schema_stage="AT_0011", starting_stage="AT_0007", target_stage="AT_0011") == "RP-4"
    # RP-5B-2 拷贝 BACKUP_SHA256=$POST_OPEN_BACKUP_SHA256 (backup_ok=True) 后中途中断 -> 到达 RP-3A / RP-4
    assert classify(ever_exposed=False, cutover_attempted=False, cutover_opened=False, ingress_active=False, api_running=False, backup_ok=True, schema_stage="AT_0010", starting_stage="AT_0011", target_stage="AT_0008") == "RP-3A"
    assert classify(ever_exposed=False, cutover_attempted=False, cutover_opened=False, ingress_active=False, api_running=False, backup_ok=True, schema_stage="AT_0008", starting_stage="AT_0011", target_stage="AT_0008") == "RP-4"
    # RP-5B-2 遗漏或错配 BACKUP_SHA256 (backup_ok=False) -> 在 Pre-Check 0 #4 硬阻断
    assert classify(ever_exposed=False, cutover_attempted=False, cutover_opened=False, ingress_active=False, api_running=False, backup_ok=False, schema_stage="AT_0010", starting_stage="AT_0011", target_stage="AT_0008") == "HARD_STOP"
    assert classify(ever_exposed=False, cutover_attempted=False, cutover_opened=False, ingress_active=False, api_running=False, backup_ok=False, schema_stage="AT_0008", starting_stage="AT_0011", target_stage="AT_0008") == "HARD_STOP"


def test_nas_catalog_probe_sql_parses_cleanly_with_pglast() -> None:
    """使用真实 PostgreSQL 解析器 (pglast) 验证 NAS 手册内提取出的只读目录探针 SQL 语法无误。"""
    nas_runbook = NAS_RUNBOOK_PATH.read_text(encoding="utf-8")
    m = re.search(r"```sql\n(BEGIN READ ONLY;\nWITH flags AS[\s\S]*?\nROLLBACK;)\n```", nas_runbook)
    assert m, "NAS runbook 缺少只读目录探针 SQL 代码块"
    stmts = pglast.parse_sql(m.group(1))
    assert len(stmts) == 3  # BEGIN READ ONLY; SELECT ...; ROLLBACK;
