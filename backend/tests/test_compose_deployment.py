# backend/tests/test_compose_deployment.py
"""C1-3 / C1-3b / C1-4 / C1-5 / C1-8 / C1-9 / P0-2：本地与生产部署编排及 Caddy 安全守卫。"""
from __future__ import annotations

import ipaddress
import os
from pathlib import Path
import shutil
import subprocess

import pytest
import yaml

BACKEND_DIR = Path(__file__).resolve().parents[1]
COMPOSE_PATH = BACKEND_DIR / "docker-compose.yml"
PROD_COMPOSE_PATH = BACKEND_DIR / "docker-compose.prod.yml"
CADDYFILE_PATH = BACKEND_DIR / "Caddyfile"

TRAINING_SETS_CONTAINER_PATH = "/data/training-sets"


def _compose(path: Path = COMPOSE_PATH) -> dict:
    return yaml.safe_load(path.read_text(encoding="utf-8"))


def _services(path: Path = COMPOSE_PATH) -> dict:
    return _compose(path)["services"]


def _pull_type_services(path: Path = COMPOSE_PATH) -> dict:
    """拉取型 = 有 image、无 build。"""
    return {n: s for n, s in _services(path).items() if "image" in s and "build" not in s}


def _build_type_services(path: Path = COMPOSE_PATH) -> dict:
    """构建型 = 有 build。"""
    return {n: s for n, s in _services(path).items() if "build" in s}


_COMPOSE_SCRUB_PREFIXES = (
    "AUTH_",
    "APPLE_",
    "LEGACY_",
    "ALLOW_LEGACY_",
    "POSTGRES_",
    "S3_",
    "SYNC_",
    "RATE_LIMIT_",
    "TRAINING_SETS_",
    "MINIO_",
)
_COMPOSE_SCRUB_EXACT = {
    "DATABASE_URL",
    "DEFAULT_TENANT_ID",
    "STORAGE_BACKEND",
    "SCHEDULER_MODE",
    "MAX_RATE_LIMIT_BUCKETS",
    "LEASE_RECLAIM_INTERVAL_SECONDS",
    "CADDY_SITE_ADDRESS",
    "TRAINING_SET_CACHE_POLICY",
}


def _compose_cli(tmp_path: Path) -> tuple[list[str], dict[str, str]]:
    """返回可用的 compose CLI 命令及隔离宿主机环境变量的运行环境（无 daemon 依赖）。"""
    env = {
        k: v
        for k, v in os.environ.items()
        if k not in _COMPOSE_SCRUB_EXACT and not k.startswith(_COMPOSE_SCRUB_PREFIXES)
    }
    env["DOCKER_HOST"] = "unix:///nonexistent-compose-config.sock"
    docker_bin = shutil.which("docker")
    if docker_bin:
        probe = subprocess.run(
            [docker_bin, "compose", "version"],
            capture_output=True,
            text=True,
            env=env,
        )
        if probe.returncode == 0:
            return [docker_bin, "compose"], env

    dc_bin = shutil.which("docker-compose")
    if dc_bin:
        docker_cfg = tmp_path / "docker-cfg"
        docker_cfg.mkdir(exist_ok=True)
        env["DOCKER_CONFIG"] = str(docker_cfg)
        return [dc_bin], env

    pytest.fail("Neither 'docker compose' nor 'docker-compose' CLI is available")


# ── 本地 NAS docker-compose.yml 守卫 ──────────────────────────────────────


def test_both_service_classes_are_non_empty():
    assert _pull_type_services(), "没有拉取型服务 —— digest 判据会恒真通过"
    assert _build_type_services(), "没有构建型服务 —— 反向 digest 判据会恒真通过"


def test_service_classes_cover_every_service():
    services = set(_services())
    covered = set(_pull_type_services()) | set(_build_type_services())
    assert covered == services, (
        "有服务既不算拉取型也不算构建型，两条 digest 判据都够不着: "
        f"{sorted(services - covered)!r}"
    )


def test_project_name_is_explicit():
    assert _compose().get("name") == "kline-trainer"


def test_api_service_exists():
    assert "api" in _services()


def test_db_has_healthcheck():
    assert "healthcheck" in _services()["db"]


def test_api_depends_on_db_being_healthy():
    depends = _services()["api"]["depends_on"]
    assert isinstance(depends, dict), f"depends_on 必须是映射形式，实际: {depends!r}"
    assert depends["db"]["condition"] == "service_healthy"


def test_api_has_restart_policy():
    assert "restart" in _services()["api"]


def test_api_host_port_is_hardbound_to_loopback():
    ports = _services()["api"]["ports"]
    assert [str(p) for p in ports] == ["127.0.0.1:8010:8000"], (
        f"api 的宿主端口必须硬绑定为 127.0.0.1:8010:8000（禁止环境变量放开），实际: {ports!r}"
    )


def test_every_published_host_port_defaults_to_loopback():
    examined: list[str] = []
    for name, svc in _services().items():
        for entry in svc.get("ports") or []:
            text = str(entry)
            examined.append(text)
            is_hardbound = text.startswith("127.0.0.1:")
            is_loopback_default = text.startswith("${") and ":-127.0.0.1}:" in text
            assert is_hardbound or is_loopback_default, (
                f"服务 {name} 的宿主端口绑定默认值不是 127.0.0.1: {text!r}"
            )
    assert examined, "没有任何服务发布宿主端口 —— 本条判据恒真通过，已失效"


def test_local_compose_ignores_hostile_api_bind_host_and_forwards_default_tenant_id(
    tmp_path: Path,
):
    """本地 Compose 必须忽略恶意 API_BIND_HOST=0.0.0.0 并把 DEFAULT_TENANT_ID 透传进 api 容器。"""
    cli, run_env = _compose_cli(tmp_path)
    compose_copy = tmp_path / "docker-compose.yml"
    compose_copy.write_text(COMPOSE_PATH.read_text(encoding="utf-8"), encoding="utf-8")
    ts_dir = tmp_path / "training-sets"
    ts_dir.mkdir()
    env_file = _write_env_file(
        tmp_path / ".env",
        {
            "POSTGRES_USER": "kline",
            "POSTGRES_PASSWORD": "strong_pg_password_123",
            "POSTGRES_DB": "kline_trainer",
            "DATABASE_URL": "postgresql://kline:strong_pg_password_123@db:5432/kline_trainer",
            "TRAINING_SETS_HOST_DIR": str(ts_dir),
            "API_BIND_HOST": "0.0.0.0",
            "DEFAULT_TENANT_ID": "nas_legacy_01",
        },
    )

    proc = subprocess.run(
        [*cli, "--env-file", str(env_file), "-f", str(compose_copy), "config"],
        capture_output=True,
        text=True,
        env=run_env,
    )
    assert proc.returncode == 0, f"local compose config 失败: {proc.stderr}"

    rendered = yaml.safe_load(proc.stdout)
    api_svc = rendered["services"]["api"]
    ports = api_svc["ports"]
    assert len(ports) == 1
    assert ports[0]["host_ip"] == "127.0.0.1"
    assert str(ports[0]["published"]) == "8010"
    assert int(ports[0]["target"]) == 8000
    assert api_svc["environment"].get("DEFAULT_TENANT_ID") == "nas_legacy_01"


def test_training_sets_mount_is_readonly_at_fixed_container_path():
    volumes = _services()["api"]["volumes"]
    matching = [
        v
        for v in volumes
        if isinstance(v, dict)
        and v.get("type") == "bind"
        and v.get("target") == TRAINING_SETS_CONTAINER_PATH
    ]
    assert matching, (
        f"api 没有长格式 bind 挂载到 {TRAINING_SETS_CONTAINER_PATH}: {volumes!r}"
    )
    for entry in matching:
        assert entry.get("read_only") is True, f"训练组挂载不是只读: {entry!r}"
        bind_opts = entry.get("bind")
        assert isinstance(bind_opts, dict) and bind_opts.get("create_host_path") is False, (
            f"训练组 bind 挂载必须显式设置 bind.create_host_path: false: {entry!r}"
        )


def test_pull_type_images_are_digest_pinned():
    for name, svc in _pull_type_services().items():
        assert "@sha256:" in str(svc["image"]), (
            f"拉取型服务 {name} 的 image 没有 @sha256: digest: {svc['image']!r}"
        )


def test_build_type_services_have_no_digest_in_image():
    for name, svc in _build_type_services().items():
        image = str(svc.get("image", ""))
        assert "@sha256:" not in image, (
            f"构建型服务 {name} 的 image 带了 digest —— docker compose build 会直接失败"
        )


def test_no_latest_tag_anywhere():
    for name, svc in _services().items():
        image = str(svc.get("image", ""))
        assert ":latest" not in image, f"服务 {name} 用了 :latest: {image!r}"


def test_database_url_uses_required_variable_syntax():
    value = str(_services()["api"]["environment"]["DATABASE_URL"])
    assert value.startswith("${DATABASE_URL:?"), (
        f"DATABASE_URL 没有用必需变量语法: {value!r}"
    )
    assert value.endswith("}")
    assert "${DATABASE_URL:-" not in value, "用了默认值语法 —— 挡不住空串"


def test_training_sets_host_dir_uses_required_variable_syntax():
    volumes = _services()["api"]["volumes"]
    matching = [
        v
        for v in volumes
        if isinstance(v, dict)
        and v.get("type") == "bind"
        and v.get("target") == TRAINING_SETS_CONTAINER_PATH
    ]
    assert matching, "找不到训练组长格式 bind 挂载项"
    for entry in matching:
        source = str(entry.get("source", ""))
        assert source.startswith("${TRAINING_SETS_HOST_DIR:?"), (
            f"训练组宿主目录没有用必需变量语法: {source!r}"
        )
        assert source.endswith("}"), f"训练组宿主目录变量语法未闭合: {source!r}"
        assert "${TRAINING_SETS_HOST_DIR:-" not in source, (
            "用了默认值语法 —— 挡不住空串"
        )


def test_api_sets_fixed_training_sets_dir_env():
    env = _services()["api"]["environment"]
    assert env.get("TRAINING_SETS_DIR") == TRAINING_SETS_CONTAINER_PATH, (
        f"api environment.TRAINING_SETS_DIR 必须固定为 {TRAINING_SETS_CONTAINER_PATH!r}，"
        f"实际: {env.get('TRAINING_SETS_DIR')!r}"
    )


def test_local_compose_explicitly_binds_legacy_compat_flags():
    """本地 NAS Compose 必须显式声明 legacy_compat 与兼容开关，且仅绑定 127.0.0.1。"""
    env = _services()["api"]["environment"]
    assert env.get("AUTH_MODE") == "legacy_compat"
    assert env.get("LEGACY_COMPAT_ACKNOWLEDGED") == "true"
    assert env.get("ALLOW_LEGACY_GET_META") == "true"
    assert env.get("ALLOW_LEGACY_LEASELESS_DOWNLOAD") == "true"


def test_local_compose_db_no_env_file_and_api_forwards_wp_b1_auth_vars(tmp_path: Path):
    """本地 Compose 的 db 不得挂 env_file，api 必须显式透传 AUTH_* 且支持 default 300 与 override 45。"""
    services = _services()
    db_svc = services["db"]
    assert "env_file" not in db_svc
    assert set((db_svc.get("environment") or {}).keys()) == {
        "POSTGRES_USER",
        "POSTGRES_PASSWORD",
        "POSTGRES_DB",
    }

    api_env_raw = services["api"]["environment"]
    expected_auth_vars = {
        "AUTH_JWT_SECRET": "${AUTH_JWT_SECRET:-}",
        "AUTH_JWT_ISSUER": "${AUTH_JWT_ISSUER:-}",
        "AUTH_JWT_AUDIENCE": "${AUTH_JWT_AUDIENCE:-}",
        "AUTH_JWT_LEEWAY_SECONDS": "${AUTH_JWT_LEEWAY_SECONDS:-30}",
        "AUTH_ACCESS_TOKEN_TTL_SECONDS": "${AUTH_ACCESS_TOKEN_TTL_SECONDS:-900}",
        "AUTH_REFRESH_TOKEN_TTL_SECONDS": "${AUTH_REFRESH_TOKEN_TTL_SECONDS:-2592000}",
        "AUTH_DELETE_REAUTH_MAX_AGE_SECONDS": "${AUTH_DELETE_REAUTH_MAX_AGE_SECONDS:-300}",
        "AUTH_SCRYPT_MAX_WORKERS": "${AUTH_SCRYPT_MAX_WORKERS:-2}",
        "AUTH_SCRYPT_MAX_INFLIGHT": "${AUTH_SCRYPT_MAX_INFLIGHT:-8}",
        "AUTH_RATE_LIMIT_IP_MAX_REQUESTS": "${AUTH_RATE_LIMIT_IP_MAX_REQUESTS:-20}",
        "AUTH_RATE_LIMIT_EMAIL_MAX_REQUESTS": "${AUTH_RATE_LIMIT_EMAIL_MAX_REQUESTS:-10}",
    }
    for k, expr in expected_auth_vars.items():
        assert api_env_raw.get(k) == expr, f"{k} expected {expr!r}, got {api_env_raw.get(k)!r}"

    cli, run_env = _compose_cli(tmp_path)
    compose_copy = tmp_path / "docker-compose.yml"
    compose_copy.write_text(COMPOSE_PATH.read_text(encoding="utf-8"), encoding="utf-8")
    ts_dir = tmp_path / "training-sets"
    ts_dir.mkdir()

    base_vals = {
        "POSTGRES_USER": "kline",
        "POSTGRES_PASSWORD": "strong_pg_password_123",
        "POSTGRES_DB": "kline_trainer",
        "DATABASE_URL": "postgresql://kline:strong_pg_password_123@db:5432/kline_trainer",
        "TRAINING_SETS_HOST_DIR": str(ts_dir),
    }

    default_env = _write_env_file(tmp_path / "default.env", dict(base_vals))
    p_def = subprocess.run(
        [*cli, "--env-file", str(default_env), "-f", str(compose_copy), "config"],
        capture_output=True,
        text=True,
        env=run_env,
    )
    assert p_def.returncode == 0, p_def.stderr
    rendered_def = yaml.safe_load(p_def.stdout)["services"]["api"]["environment"]
    assert rendered_def["AUTH_DELETE_REAUTH_MAX_AGE_SECONDS"] == "300"

    override_vals = dict(base_vals, AUTH_DELETE_REAUTH_MAX_AGE_SECONDS="45")
    override_env = _write_env_file(tmp_path / "override.env", override_vals)
    p_ovr = subprocess.run(
        [*cli, "--env-file", str(override_env), "-f", str(compose_copy), "config"],
        capture_output=True,
        text=True,
        env=run_env,
    )
    assert p_ovr.returncode == 0, p_ovr.stderr
    rendered_ovr = yaml.safe_load(p_ovr.stdout)["services"]["api"]["environment"]
    assert rendered_ovr["AUTH_DELETE_REAUTH_MAX_AGE_SECONDS"] == "45"


def test_local_compose_apple_vars_default_safe_and_never_forward_secrets(tmp_path: Path):
    """本地 Compose：db 与 api 均不透传 Apple 私钥/加密密钥环，且 api 固定 APPLE_AUTH_ENABLED=false。"""
    services = _services()
    db_env_raw = services["db"].get("environment") or {}
    assert not any(k.startswith("APPLE_") or k.startswith("AUTH_") for k in db_env_raw)

    api_env_raw = services["api"]["environment"]
    assert api_env_raw.get("APPLE_AUTH_ENABLED") == "false"
    for forbidden_secret in (
        "APPLE_PRIVATE_KEY_PEM",
        "APPLE_TOKEN_ENCRYPTION_KEYS",
        "APPLE_TOKEN_ENCRYPTION_ACTIVE_KEY_ID",
        "APPLE_TEAM_ID",
        "APPLE_KEY_ID",
        "APPLE_STATIC_JWKS_JSON",
    ):
        assert forbidden_secret not in api_env_raw, f"local api must not auto-forward {forbidden_secret}"

    cli, run_env = _compose_cli(tmp_path)
    compose_copy = tmp_path / "docker-compose.yml"
    compose_copy.write_text(COMPOSE_PATH.read_text(encoding="utf-8"), encoding="utf-8")
    ts_dir = tmp_path / "training-sets"
    ts_dir.mkdir()

    env_file = _write_env_file(
        tmp_path / "apple_hostile.env",
        {
            "POSTGRES_USER": "kline",
            "POSTGRES_PASSWORD": "strong_pg_password_123",
            "POSTGRES_DB": "kline_trainer",
            "DATABASE_URL": "postgresql://kline:strong_pg_password_123@db:5432/kline_trainer",
            "TRAINING_SETS_HOST_DIR": str(ts_dir),
            "APPLE_AUTH_ENABLED": "true",
            "APPLE_PRIVATE_KEY_PEM": "prod-private-key-must-never-enter-local-api",
            "APPLE_TOKEN_ENCRYPTION_KEYS": "k1:prod-encryption-key-must-not-enter-local-api",
            "APPLE_TOKEN_ENCRYPTION_ACTIVE_KEY_ID": "k1",
        },
    )
    proc = subprocess.run(
        [*cli, "--env-file", str(env_file), "-f", str(compose_copy), "config"],
        capture_output=True,
        text=True,
        env=run_env,
    )
    assert proc.returncode == 0, proc.stderr
    rendered_api_env = yaml.safe_load(proc.stdout)["services"]["api"]["environment"]
    assert str(rendered_api_env["APPLE_AUTH_ENABLED"]).lower() == "false"
    assert rendered_api_env["APPLE_ALLOWED_ORIGIN"] == "https://appleid.apple.com"
    assert rendered_api_env["APPLE_JWKS_URL"] == "https://appleid.apple.com/auth/keys"
    for forbidden_secret in (
        "APPLE_PRIVATE_KEY_PEM",
        "APPLE_TOKEN_ENCRYPTION_KEYS",
        "APPLE_TOKEN_ENCRYPTION_ACTIVE_KEY_ID",
    ):
        assert forbidden_secret not in rendered_api_env


# ── 生产 docker-compose.prod.yml & Caddyfile 守卫 ─────────────────────────


def test_prod_compose_exists_and_pins_project_and_digests():
    assert PROD_COMPOSE_PATH.is_file(), "缺少 backend/docker-compose.prod.yml"
    doc = _compose(PROD_COMPOSE_PATH)
    assert doc.get("name") == "kline-trainer-prod"
    assert "version" not in doc

    services = _services(PROD_COMPOSE_PATH)
    assert {"db", "api", "scheduler", "caddy", "minio"} <= set(services)

    pull_svcs = _pull_type_services(PROD_COMPOSE_PATH)
    build_svcs = _build_type_services(PROD_COMPOSE_PATH)
    assert set(pull_svcs) == {"db", "caddy", "minio"}
    assert set(build_svcs) == {"api", "scheduler"}
    assert set(pull_svcs) | set(build_svcs) == set(services)

    for name, svc in pull_svcs.items():
        image = str(svc["image"])
        assert "@sha256:" in image, f"prod 拉取型服务 {name} 必须固定 @sha256: digest: {image!r}"
        assert ":latest" not in image, f"prod 服务 {name} 禁止使用 :latest: {image!r}"

    for name, svc in build_svcs.items():
        image = str(svc.get("image", ""))
        assert "@sha256:" not in image
        assert ":latest" not in image


def test_prod_compose_exposes_only_caddy_80_443_and_loopback_local_s3():
    """生产模板 db/api/scheduler 禁止任何宿主 ports 映射；仅 caddy 开放 80/443；minio 仅限 127.0.0.1。"""
    services = _services(PROD_COMPOSE_PATH)
    for internal_svc in ("db", "api", "scheduler"):
        assert not services[internal_svc].get("ports"), (
            f"生产内部服务 {internal_svc} 严禁暴露宿主端口: {services[internal_svc].get('ports')!r}"
        )

    caddy_ports = [str(p) for p in (services["caddy"].get("ports") or [])]
    assert caddy_ports == ["80:80", "443:443"], f"caddy 端口须仅开放 80/443，实际: {caddy_ports!r}"

    minio_svc = services["minio"]
    assert minio_svc.get("profiles") == ["local-s3"]
    minio_ports = [str(p) for p in (minio_svc.get("ports") or [])]
    assert minio_ports, "minio local-s3 应绑定 127.0.0.1 调试端口"
    for entry in minio_ports:
        assert entry.startswith("127.0.0.1:"), f"minio 端口必须仅绑 127.0.0.1: {entry!r}"


def test_prod_compose_internal_subnet_matches_api_trusted_proxies():
    """内部代理网段 CIDR 必须显式配置并与 api RATE_LIMIT_TRUSTED_PROXIES 精确一致。"""
    doc = _compose(PROD_COMPOSE_PATH)
    networks = doc.get("networks") or {}
    assert "internal" in networks and "public" in networks and "egress" in networks
    internal_net = networks["internal"]
    assert internal_net.get("driver") == "bridge"
    assert internal_net.get("internal") is True
    assert (internal_net.get("driver_opts") or {}).get("com.docker.network.bridge.gateway_mode_ipv4") == "isolated"
    egress_net = networks["egress"]
    assert egress_net.get("driver") == "bridge"
    assert egress_net.get("internal") is not True
    ipam_cfg = (internal_net.get("ipam") or {}).get("config") or []
    assert len(ipam_cfg) == 1 and "subnet" in ipam_cfg[0]
    subnet = str(ipam_cfg[0]["subnet"])
    # 校验为合法 RFC1918/IPv4 CIDR
    ipaddress.ip_network(subnet, strict=True)

    services = _services(PROD_COMPOSE_PATH)
    assert list(services["db"].get("networks") or []) == ["internal"], (
        f"db 只能挂载 internal 网络，实际: {services['db'].get('networks')!r}"
    )
    for svc_name in ("api", "scheduler"):
        assert set(services[svc_name].get("networks") or []) == {"internal", "egress"}, (
            f"{svc_name} 只能挂载 internal 与 egress 网络，实际: {services[svc_name].get('networks')!r}"
        )
    assert set(services["caddy"].get("networks") or []) == {"public", "internal"}, (
        f"caddy 只能挂载 public 与 internal 网络，实际: {services['caddy'].get('networks')!r}"
    )
    assert set(services["caddy"].get("networks") or []) == {"public", "internal"}

    trusted = str(services["api"]["environment"].get("RATE_LIMIT_TRUSTED_PROXIES", ""))
    assert trusted == subnet, (
        f"api RATE_LIMIT_TRUSTED_PROXIES={trusted!r} 与 internal subnet={subnet!r} 不匹配"
    )


def test_prod_compose_api_runs_single_worker_uvicorn():
    """单进程限流器要求生产模板显式以单 worker 启动 uvicorn。"""
    cmd = _services(PROD_COMPOSE_PATH)["api"].get("command")
    if isinstance(cmd, list):
        tokens = [str(t) for t in cmd]
    else:
        tokens = str(cmd or "").split()
    assert "uvicorn" in tokens and "app.main:app" in tokens
    assert "--workers=1" in tokens or (
        "--workers" in tokens and tokens[tokens.index("--workers") + 1] == "1"
    ), f"api 必须显式设置单 worker (--workers 1)，实际 command: {cmd!r}"


def test_prod_compose_scheduler_runs_reclaim_only_without_training_sets_dir():
    """生产 scheduler 仅执行 S3 reclaim_only 过期租约回收，不得挂载或要求 TRAINING_SETS_DIR。"""
    sched = _services(PROD_COMPOSE_PATH)["scheduler"]
    cmd = sched.get("command")
    cmd_str = " ".join(str(x) for x in cmd) if isinstance(cmd, list) else str(cmd or "")
    assert "app.scheduler_main" in cmd_str
    env = sched.get("environment") or {}
    assert env.get("SCHEDULER_MODE") == "reclaim_only"
    assert env.get("STORAGE_BACKEND") == "s3"
    assert "TRAINING_SETS_DIR" not in env
    assert not sched.get("volumes")


def test_caddyfile_disables_trusted_proxies_and_overwrites_untrusted_xff():
    """Caddyfile 必须显式清空 trusted_proxies、覆写 X-Forwarded-For、剥离 X-Real-IP，且强制 https:// 监听。"""
    assert CADDYFILE_PATH.is_file(), "缺少 backend/Caddyfile"
    raw = CADDYFILE_PATH.read_text(encoding="utf-8")
    lines = [ln.strip() for ln in raw.splitlines() if ln.strip() and not ln.strip().startswith("#")]
    joined = "\n".join(lines)

    assert "trusted_proxies static" in lines, "Caddyfile 必须包含独立的 `trusted_proxies static`（空可信代理列表）"
    assert "reverse_proxy api:8000" in joined
    assert "header_up X-Forwarded-For {remote_host}" in joined
    assert "header_up -X-Real-IP" in joined
    import re

    assert "https://{$CADDY_SITE_ADDRESS}" in joined
    assert "{$CADDY_SITE_ADDRESS:" not in joined
    assert re.search(r":80(?!\d)", joined) is None


def test_prod_compose_and_caddyfile_have_no_plaintext_80_fallback():
    """prod Compose 与 Caddyfile 均严禁包含 :80 默认回退；CADDY_SITE_ADDRESS 必须为必填变量。"""
    caddy_env = str(_services(PROD_COMPOSE_PATH)["caddy"]["environment"]["CADDY_SITE_ADDRESS"])
    assert caddy_env.startswith("${CADDY_SITE_ADDRESS:?"), (
        f"CADDY_SITE_ADDRESS 必须使用必填语法 :?，实际: {caddy_env!r}"
    )
    assert ":-:80" not in caddy_env
    assert ":-:80" not in PROD_COMPOSE_PATH.read_text(encoding="utf-8")
    assert "::80" not in CADDYFILE_PATH.read_text(encoding="utf-8")


def test_caddyfile_validates_and_adapts_to_https_only_with_caddy():
    """使用 caddy:2.9.1-alpine 实测 validate + adapt，证明 :80 无直接反代路由且 HTTPS 代理至 api:8000。"""
    import json

    docker_bin = shutil.which("docker")
    assert docker_bin, "需要 docker CLI 运行 Caddy validate/adapt"
    caddy_image = str(_services(PROD_COMPOSE_PATH)["caddy"]["image"])
    caddyfile_text = CADDYFILE_PATH.read_text(encoding="utf-8")
    proc = subprocess.run(
        [
            docker_bin,
            "run",
            "--rm",
            "-i",
            "-e",
            "CADDY_SITE_ADDRESS=api.example.com",
            caddy_image,
            "sh",
            "-c",
            (
                "cat > /tmp/Caddyfile && "
                "caddy validate --config /tmp/Caddyfile --adapter caddyfile >/dev/null && "
                "caddy adapt --config /tmp/Caddyfile --adapter caddyfile"
            ),
        ],
        input=caddyfile_text,
        capture_output=True,
        text=True,
    )
    assert proc.returncode == 0, f"caddy validate/adapt 失败:\nstdout={proc.stdout}\nstderr={proc.stderr}"

    adapted = json.loads(proc.stdout)
    servers = adapted["apps"]["http"]["servers"]
    assert servers, "adapted Caddy JSON 缺少 HTTP server"
    found_https_proxy = False
    for srv_name, srv in servers.items():
        listens = srv.get("listen") or []
        assert all(":80" not in addr for addr in listens), (
            f"Caddy server {srv_name} 不得定义 :80 直接路由监听: {listens!r}"
        )
        assert srv.get("trusted_proxies") == {"source": "static"}
        for route in srv.get("routes") or []:
            for sub in route.get("handle") or []:
                for inner_route in sub.get("routes") or [route]:
                    for handler in inner_route.get("handle") or []:
                        if handler.get("handler") == "reverse_proxy":
                            upstreams = handler.get("upstreams") or []
                            assert upstreams == [{"dial": "api:8000"}]
                            req_headers = (handler.get("headers") or {}).get("request") or {}
                            assert req_headers.get("delete") == ["X-Real-IP"]
                            assert req_headers.get("set") == {
                                "X-Forwarded-For": ["{http.request.remote.host}"]
                            }
                            found_https_proxy = True
    assert found_https_proxy, f"adapted Caddy JSON 未找到 api:8000 reverse_proxy 路由: {adapted!r}"


def test_deploy_cloud_python_snippets_parse_cleanly_and_have_no_headobject_iam():
    """DEPLOY_CLOUD.md 禁止虚构 s3:HeadObject 权限、须说明 403 vs 404，且内联 Python 片段全部通过 ast.parse。"""
    import ast
    import re
    import textwrap

    deploy_md = BACKEND_DIR / "DEPLOY_CLOUD.md"
    text = deploy_md.read_text(encoding="utf-8")
    assert "s3:HeadObject" not in text, "AWS IAM 不存在 s3:HeadObject，必须改为 s3:GetObject"
    assert "s3:GetObject" in text
    assert "s3:ListBucket" in text
    assert "403" in text and "404" in text

    py_snippets = re.findall(r"python3 -c '\n(.*?)\n[ \t]*'", text, re.DOTALL)
    assert len(py_snippets) >= 2, f"DEPLOY_CLOUD.md 中预期至少 2 段 python3 -c 脚本，实测 {len(py_snippets)}"
    for idx, raw_snippet in enumerate(py_snippets, start=1):
        snippet = textwrap.dedent(raw_snippet)
        ast.parse(snippet, filename=f"DEPLOY_CLOUD.md#snippet-{idx}")
        assert '.lstrip("/")' not in snippet, "脚本不得用 .lstrip('/') 静默放行带前导斜杠的非法 file_path"
    audit_snippet = textwrap.dedent(py_snippets[0])
    assert "ClientError" in audit_snippet
    assert "BotoCoreError" in audit_snippet
    assert "404" in audit_snippet and "NoSuchKey" in audit_snippet
    assert "raise SystemExit" in audit_snippet


def test_deploy_cloud_covers_403_404_consistency_and_both_target_db_cutover_paths(
    monkeypatch: pytest.MonkeyPatch,
    tmp_path: Path,
):
    """DEPLOY_CLOUD.md §3.2 须脱离宿主机直连 DB 改为 compose exec 导出 CATALOG_FILE + checksum/head 对账，§7 须覆盖路径 A/B 导出对账与 0007 租户 0 行/单行语义。"""
    import ast
    from contextlib import redirect_stdout
    import hashlib
    import io
    import re
    import textwrap
    import zipfile
    import zlib

    import boto3
    from botocore.exceptions import ClientError
    from botocore.response import StreamingBody

    deploy_md = BACKEND_DIR / "DEPLOY_CLOUD.md"
    text = deploy_md.read_text(encoding="utf-8")
    assert 'psql "$DATABASE_URL"' not in text, "DEPLOY_CLOUD.md 禁止出现裸 psql \"$DATABASE_URL\" 参数"

    sec32 = re.search(r"### 3\.2 [\s\S]*?(?=\n---|\n## 4\.)", text)
    assert sec32, "DEPLOY_CLOUD.md 缺少 §3.2 章节"
    s32_text = sec32.group(0)
    assert "404 NoSuchKey" in s32_text
    assert "403 AccessDenied" in s32_text and "s3:ListBucket" in s32_text
    assert "EMPTY_CATALOG" in s32_text
    assert "TRUNCATED_CATALOG" in s32_text
    assert "END_OF_CATALOG" in s32_text
    assert "AUDITED_ROWS=" in s32_text
    assert "CHECKSUM_MISMATCHES:" in s32_text
    assert "CATALOG_FILE" in s32_text
    assert "AUDIT_MODE" in s32_text and "checksum" in s32_text and "head" in s32_text
    assert "SOURCE_ZIP_DIR" in s32_text

    # 解析 §3.2 宿主机对账脚本：严禁依赖 asyncpg 或宿主机直连 DATABASE_URL
    snippet_m = re.search(r"python3 -c '\n(.*?)\n[ \t]*'", s32_text, re.DOTALL)
    assert snippet_m, "§3.2 缺少内联 python3 对账脚本"
    step2_intro = s32_text[: snippet_m.start()]
    for required_cred_token in (
        "ADMIN_S3_ACCESS_KEY_ID",
        "ADMIN_S3_SECRET_ACCESS_KEY",
        "export ADMIN_S3_ACCESS_KEY_ID",
        "export ADMIN_S3_SECRET_ACCESS_KEY",
        "backend/.env",
        ".env.example",
        "s3:ListBucket",
        "s3:GetObject",
    ):
        assert required_cred_token in step2_intro, (
            f"§3.2 Step 2 必须明确说明单独导出离线审计凭据 ({required_cred_token!r})"
        )

    audit_src = textwrap.dedent(snippet_m.group(1))
    ast.parse(audit_src, filename="DEPLOY_CLOUD.md#sec32")
    assert "asyncpg" not in audit_src, "§3.2 宿主机脚本严禁依赖 asyncpg 直连内置 db"
    assert "DATABASE_URL" not in audit_src, "§3.2 宿主机脚本严禁读取 DATABASE_URL 直连内置 db"
    assert "CATALOG_FILE" in audit_src

    def _make_zip(payload: bytes) -> tuple[bytes, str]:
        buf = io.BytesIO()
        with zipfile.ZipFile(buf, mode="w", compression=zipfile.ZIP_DEFLATED) as zf:
            zf.writestr("bars.sqlite", payload)
        raw = buf.getvalue()
        return raw, f"{zlib.crc32(raw) & 0xFFFFFFFF:08x}"

    zip1_bytes, zip1_crc32 = _make_zip(b"valid-training-set-1")
    corrupt_bytes, _ = _make_zip(b"corrupted-training-set")
    other_src_bytes, _ = _make_zip(b"different-source-zip")

    catalog_file = tmp_path / "catalog.tsv"
    source_dir = tmp_path / "source_zips"
    source_dir.mkdir()
    sample_fp = "000001.SZ_1756656000.zip"
    sample_key = f"prod/v3/{sample_fp}"

    monkeypatch.delenv("DATABASE_URL", raising=False)
    monkeypatch.setenv("CATALOG_FILE", str(catalog_file))
    monkeypatch.setenv("S3_ENDPOINT_URL", "https://s3.example.com")
    monkeypatch.setenv("ADMIN_S3_ACCESS_KEY_ID", "AKIA_ADMIN")
    monkeypatch.setenv("ADMIN_S3_SECRET_ACCESS_KEY", "SECRET_ADMIN")
    monkeypatch.setenv("S3_BUCKET", "kline-prod-sets")
    monkeypatch.setenv("S3_KEY_PREFIX", "prod/v3/")
    monkeypatch.setenv("AUDIT_MODE", "checksum")
    monkeypatch.setenv("SOURCE_ZIP_DIR", str(source_dir))

    # 1a. 缺失 CATALOG_FILE（模拟 exec/psql 在 mv 前失败）-> INVALID CATALOG_FILE
    missing_catalog = tmp_path / "missing_catalog.tsv"
    assert not missing_catalog.exists()
    monkeypatch.setenv("CATALOG_FILE", str(missing_catalog))
    with pytest.raises(SystemExit, match="INVALID CATALOG_FILE"):
        exec(compile(audit_src, "DEPLOY_CLOUD.md#sec32-missing-file", "exec"), {"__name__": "__main__"})

    # 1a-bis. 未设置/空串/纯空白 CATALOG_FILE -> INVALID CATALOG_FILE: empty or unset
    monkeypatch.delenv("CATALOG_FILE", raising=False)
    with pytest.raises(SystemExit, match="INVALID CATALOG_FILE: empty or unset"):
        exec(compile(audit_src, "DEPLOY_CLOUD.md#sec32-unset-env", "exec"), {"__name__": "__main__"})
    for blank_val in ("", "   \t "):
        monkeypatch.setenv("CATALOG_FILE", blank_val)
        with pytest.raises(SystemExit, match="INVALID CATALOG_FILE: empty or unset"):
            exec(compile(audit_src, "DEPLOY_CLOUD.md#sec32-blank-env", "exec"), {"__name__": "__main__"})
    monkeypatch.setenv("CATALOG_FILE", str(catalog_file))

    # 1b. 截断/缺尾标/行数不匹配/伪造尾标 -> TRUNCATED_CATALOG；合法 0 行尾标 -> EMPTY_CATALOG
    for truncated_body in (
        "",
        f"1|{sample_fp}|{zip1_crc32}\n",
        f"1|{sample_fp}|{zip1_crc32}\nEND_OF_CATALOG\n",
        "END_OF_CATALOG|abc\n",
        "END_OF_CATALOG|1|2\n",
        f"1|{sample_fp}|{zip1_crc32}\nEND_OF_CATALOG|2\n",
        f"1|{sample_fp}|{zip1_crc32}\nEND_OF_CATALOG|1\n2|{sample_fp}|{zip1_crc32}\nEND_OF_CATALOG|3\n",
    ):
        catalog_file.write_text(truncated_body, encoding="utf-8")
        with pytest.raises(SystemExit, match="TRUNCATED_CATALOG"):
            exec(compile(audit_src, "DEPLOY_CLOUD.md#sec32-truncated", "exec"), {"__name__": "__main__"})

    catalog_file.write_text("END_OF_CATALOG|0\n", encoding="utf-8")
    with pytest.raises(SystemExit, match="EMPTY_CATALOG"):
        exec(compile(audit_src, "DEPLOY_CLOUD.md#sec32-empty", "exec"), {"__name__": "__main__"})

    for bad_line, err_pat in (
        ("1|000001.SZ_1756656000.zip\n", "MALFORMED_CATALOG_LINE"),
        ("abc|000001.SZ_1756656000.zip|12345678\n", "INVALID catalog id"),
        ("0|000001.SZ_1756656000.zip|12345678\n", "INVALID catalog id"),
        ("1|../escape.zip|12345678\n", "INVALID file_path"),
        ("1|000001.SZ_1756656000.zip|DEADBEEF\n", "INVALID content_hash"),
    ):
        catalog_file.write_text(f"{bad_line}END_OF_CATALOG|1\n", encoding="utf-8")
        with pytest.raises(SystemExit, match=err_pat):
            exec(compile(audit_src, "DEPLOY_CLOUD.md#sec32-bad-line", "exec"), {"__name__": "__main__"})

    # 2. AUDIT_MODE 未显式设置时默认走 checksum（+ SOURCE_ZIP_DIR 命中一致对象）-> 通过
    monkeypatch.delenv("AUDIT_MODE", raising=False)
    catalog_file.write_text(f"1|{sample_fp}|{zip1_crc32}\nEND_OF_CATALOG|1\n", encoding="utf-8")
    (source_dir / sample_fp).write_bytes(zip1_bytes)

    s3_actions: dict[str, object] = {}

    class _FakeS3:
        def get_object(self, *, Bucket, Key):
            assert Bucket == "kline-prod-sets"
            handler = s3_actions["get_object"]
            return handler(Key)

        def head_object(self, *, Bucket, Key):
            assert Bucket == "kline-prod-sets"
            handler = s3_actions["head_object"]
            return handler(Key)

    monkeypatch.setattr(boto3, "client", lambda *a, **kw: _FakeS3())

    s3_actions["get_object"] = lambda key: {
        "Body": StreamingBody(io.BytesIO(zip1_bytes), len(zip1_bytes))
    }
    s3_actions["head_object"] = lambda key: (_ for _ in ()).throw(
        AssertionError("默认 AUDIT_MODE 必须为 checksum，不得静默降级为 head_object")
    )
    buf = io.StringIO()
    with redirect_stdout(buf):
        exec(compile(audit_src, "DEPLOY_CLOUD.md#sec32-ok", "exec"), {"__name__": "__main__"})
    assert "AUDITED_ROWS=1" in buf.getvalue()
    assert "MISSING_OBJECTS: []" in buf.getvalue()
    assert "CHECKSUM_MISMATCHES: []" in buf.getvalue()
    assert hashlib.sha256(zip1_bytes).hexdigest()  # sanity
    monkeypatch.setenv("AUDIT_MODE", "checksum")

    # 3a. 目标键被错误/损坏 zip 覆盖 -> fail-closed (CHECKSUM_MISMATCH / SystemExit)
    s3_actions["get_object"] = lambda key: {
        "Body": StreamingBody(io.BytesIO(corrupt_bytes), len(corrupt_bytes))
    }
    buf_corrupt = io.StringIO()
    with redirect_stdout(buf_corrupt), pytest.raises(SystemExit):
        exec(compile(audit_src, "DEPLOY_CLOUD.md#sec32-corrupt", "exec"), {"__name__": "__main__"})
    assert "MISSING_OBJECTS: []" in buf_corrupt.getvalue()
    assert "CHECKSUM_MISMATCHES: [(1, " in buf_corrupt.getvalue()
    assert sample_key in buf_corrupt.getvalue()

    # 3b. S3 对象与目录 CRC32 一致但与 SOURCE_ZIP_DIR 本地源包 SHA-256/长度不一致 -> fail-closed
    (source_dir / sample_fp).write_bytes(other_src_bytes)
    s3_actions["get_object"] = lambda key: {
        "Body": StreamingBody(io.BytesIO(zip1_bytes), len(zip1_bytes))
    }
    buf_src_mismatch = io.StringIO()
    with redirect_stdout(buf_src_mismatch), pytest.raises(SystemExit):
        exec(compile(audit_src, "DEPLOY_CLOUD.md#sec32-src-mismatch", "exec"), {"__name__": "__main__"})
    assert "CHECKSUM_MISMATCHES: [(1, " in buf_src_mismatch.getvalue()
    (source_dir / sample_fp).write_bytes(zip1_bytes)

    # 4. 缺包 (404 NoSuchKey) -> fail-closed 并归入 MISSING_OBJECTS
    def _raise_404(_key: str):
        raise ClientError(
            {
                "ResponseMetadata": {"HTTPStatusCode": 404},
                "Error": {"Code": "NoSuchKey", "Message": "The specified key does not exist."},
            },
            "GetObject",
        )

    s3_actions["get_object"] = _raise_404
    buf_missing = io.StringIO()
    with redirect_stdout(buf_missing), pytest.raises(SystemExit):
        exec(compile(audit_src, "DEPLOY_CLOUD.md#sec32-missing", "exec"), {"__name__": "__main__"})
    assert f"MISSING_OBJECTS: [(1, {sample_key!r})]" in buf_missing.getvalue()

    # 5. 403 AccessDenied -> 立即以 AUDIT ABORTED 中止（绝不混入 MISSING_OBJECTS）
    def _raise_403(_key: str):
        raise ClientError(
            {
                "ResponseMetadata": {"HTTPStatusCode": 403},
                "Error": {"Code": "AccessDenied", "Message": "Access Denied"},
            },
            "GetObject",
        )

    s3_actions["get_object"] = _raise_403
    with pytest.raises(SystemExit, match="AUDIT ABORTED"):
        exec(compile(audit_src, "DEPLOY_CLOUD.md#sec32-403", "exec"), {"__name__": "__main__"})

    # 6. AUDIT_MODE=head 仅走 head_object 存在性快速巡检，并拒绝非法 AUDIT_MODE
    monkeypatch.setenv("AUDIT_MODE", "head")
    s3_actions["head_object"] = lambda key: {"ContentLength": len(zip1_bytes)}
    s3_actions["get_object"] = lambda key: (_ for _ in ()).throw(
        AssertionError("AUDIT_MODE=head 不应调用 get_object")
    )
    buf_head = io.StringIO()
    with redirect_stdout(buf_head):
        exec(compile(audit_src, "DEPLOY_CLOUD.md#sec32-head", "exec"), {"__name__": "__main__"})
    assert "AUDITED_ROWS=1" in buf_head.getvalue()
    assert "MISSING_OBJECTS: []" in buf_head.getvalue()
    assert "CHECKSUM_MISMATCHES: []" in buf_head.getvalue()

    monkeypatch.setenv("AUDIT_MODE", "bogus")
    with pytest.raises(SystemExit, match="AUDIT_MODE"):
        exec(compile(audit_src, "DEPLOY_CLOUD.md#sec32-bad-mode", "exec"), {"__name__": "__main__"})

    sec7 = re.search(r"## 7\. [\s\S]*?(?=\n## 8\.)", text)
    assert sec7, "DEPLOY_CLOUD.md 缺少 §7 Cutover Checklist 章节"
    s7_text = sec7.group(0)

    # 路径 A（全新云端建库）必须在启动 api/scheduler 前初始化目标 db 与 P6b，且严格先导库再跑 §3.2
    assert "路径 A" in s7_text and "backend/sql/schema.sql" in s7_text
    assert "up -d --wait db" in s7_text
    assert "docker compose -f backend/docker-compose.prod.yml exec -T db psql" in s7_text

    # 路径 B（仅适用本模板内置 db / pgdata_prod 卷）
    assert "路径 B" in s7_text and "pgdata_prod" in s7_text
    assert "pg_dump" in s7_text
    assert "0007_multi_tenant_user_training_sets/forward.sql" in s7_text
    assert "332/332" in s7_text
    assert "docker compose -f backend/docker-compose.prod.yml config --quiet" in s7_text

    # §7.0 共享三阶段闭环启动顺序：api -> scheduler -> caddy
    pos_stage_api = s7_text.find("up -d --wait api")
    pos_stage_sched = s7_text.find("up -d scheduler")
    pos_stage_caddy = s7_text.find("up -d caddy")
    assert 0 <= pos_stage_api < pos_stage_sched < pos_stage_caddy

    # 顺序与拓扑校验
    path_a_m = re.search(r"### 路径 A[\s\S]*?(?=\n### 路径 B)", s7_text)
    path_b_m = re.search(r"### 路径 B[\s\S]*\Z", s7_text)
    assert path_a_m and path_b_m
    path_a = path_a_m.group(0)
    path_b = path_b_m.group(0)

    # §3.2 Step 1、§7 路径 A Step 5、§7 路径 B Step 7 三处目录导出均须使用私有 mktemp -d + trap + 原子暂存 mv + 仅成功后发布 CATALOG_FILE
    expected_export_block = "\n".join(
        [
            "unset CATALOG_DIR CATALOG_FILE",
            'CATALOG_DIR="$(mktemp -d)" \\',
            '  && [ -n "$CATALOG_DIR" ] && [ -d "$CATALOG_DIR" ] \\',
            '  && trap \'[ -n "${CATALOG_DIR:-}" ] && rm -rf -- "$CATALOG_DIR"\' EXIT \\',
            '  && docker compose -f backend/docker-compose.prod.yml exec -T -e PGOPTIONS="-c search_path=public" db \\',
            "    psql -q -U \"$POSTGRES_USER\" -d \"$POSTGRES_DB\" -v ON_ERROR_STOP=1 -AtF '|' \\",
            '    -c "BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY;" \\',
            '    -c "SELECT id, file_path, content_hash FROM public.training_sets ORDER BY id;" \\',
            '    -c "SELECT \'END_OF_CATALOG\', count(*) FROM public.training_sets;" \\',
            '    -c "COMMIT;" > "$CATALOG_DIR/catalog.tmp" \\',
            '  && mv -f -- "$CATALOG_DIR/catalog.tmp" "$CATALOG_DIR/catalog.tsv" \\',
            '  && CATALOG_FILE="$CATALOG_DIR/catalog.tsv"',
        ]
    )
    required_export_tokens = (
        "unset CATALOG_DIR CATALOG_FILE",
        'CATALOG_DIR="$(mktemp -d)"',
        '[ -n "$CATALOG_DIR" ] && [ -d "$CATALOG_DIR" ]',
        "trap '[ -n \"${CATALOG_DIR:-}\" ] && rm -rf -- \"$CATALOG_DIR\"' EXIT",
        'docker compose -f backend/docker-compose.prod.yml exec -T -e PGOPTIONS="-c search_path=public" db',
        "psql -q -U \"$POSTGRES_USER\" -d \"$POSTGRES_DB\" -v ON_ERROR_STOP=1 -AtF '|'",
        'BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY;',
        'SELECT id, file_path, content_hash FROM public.training_sets ORDER BY id;',
        "SELECT 'END_OF_CATALOG', count(*) FROM public.training_sets;",
        'COMMIT;" > "$CATALOG_DIR/catalog.tmp"',
        'mv -f -- "$CATALOG_DIR/catalog.tmp" "$CATALOG_DIR/catalog.tsv"',
        'CATALOG_FILE="$CATALOG_DIR/catalog.tsv"',
    )
    for sec_name, sec_body in (("§3.2 Step 1", s32_text), ("§7 路径 A Step 5", path_a), ("§7 路径 B Step 7", path_b)):
        assert '> "$CATALOG_FILE"' not in sec_body, f"{sec_name} 禁止直接覆盖写入 CATALOG_FILE"
        assert "CATALOG_TMP=" not in sec_body, f"{sec_name} 不得使用旧版共享 TMP 目录 CATALOG_TMP"
        for tok in required_export_tokens:
            assert tok in sec_body, f"{sec_name} 缺少私有目录原子快照导出关键片段: {tok!r}"
        sec_bash_blocks = [
            textwrap.dedent(blk).strip()
            for blk in re.findall(
                r"(?m)^[ \t]*(?:>[ \t]*)?```bash[ \t]*\n(.*?)\n[ \t]*(?:>[ \t]*)?```[ \t]*$",
                sec_body,
                re.DOTALL,
            )
        ]
        export_blocks = [
            blk for blk in sec_bash_blocks if "BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY;" in blk
        ]
        assert export_blocks == [expected_export_block], (
            f"{sec_name} 的目录导出代码块必须与私有 mktemp -d 原子管道完全一致:\n{export_blocks!r}"
        )

    required_gate_expr = (
        'CATALOG_FILE="${CATALOG_FILE:?CATALOG_FILE unset: run Step 1 catalog export successfully first}"'
    )
    assert 'CATALOG_FILE="$CATALOG_FILE"' not in s32_text
    assert 'CATALOG_FILE="$CATALOG_FILE"' not in path_a
    assert 'CATALOG_FILE="$CATALOG_FILE"' not in path_b
    assert required_gate_expr in s32_text[: snippet_m.start()], (
        "§3.2 Step 2 必须使用 ${CATALOG_FILE:?...} 强制门禁"
    )
    assert required_gate_expr in path_a, "§7 路径 A Step 5 后续说明必须显式携带 ${CATALOG_FILE:?...} 门禁"
    assert required_gate_expr in path_b, "§7 路径 B Step 7 后续说明必须显式携带 ${CATALOG_FILE:?...} 门禁"

    # 路径 A 必须拆分 Step 4 (Object-First 上传与导入前清单核验，禁止空表跑 §3.2) 与 Step 5 (Catalog-Second 落库后 compose exec 导出 + AUDIT_MODE=checksum 对账) -> Step 6 (up -d)
    assert "严禁在空表状态执行" in path_a and "3.2" in path_a
    pos_schema = path_a.find("backend/sql/schema.sql")
    pos_p6b_a = path_a.find("P6b")
    pos_obj_first = path_a.find("Object-First")
    pos_cat_second = path_a.find("Catalog-Second")
    pos_export_a = path_a.find("exec -T -e PGOPTIONS=\"-c search_path=public\" db", pos_cat_second)
    pos_s32_post = path_a.find("第 3.2 节对账脚本", pos_cat_second)
    pos_chk_a = path_a.find("AUDIT_MODE=checksum", pos_cat_second)
    pos_src_a = path_a.find("SOURCE_ZIP_DIR=", pos_cat_second)
    pos_up_a = path_a.find("§7.0 三阶段闭环启动")
    assert -1 not in (
        pos_schema,
        pos_p6b_a,
        pos_obj_first,
        pos_cat_second,
        pos_export_a,
        pos_s32_post,
        pos_chk_a,
        pos_src_a,
        pos_up_a,
    )
    assert pos_schema < pos_p6b_a < pos_obj_first < pos_cat_second < pos_export_a < pos_up_a
    assert pos_cat_second < pos_s32_post < pos_up_a
    assert pos_cat_second < pos_chk_a < pos_up_a
    assert pos_cat_second < pos_src_a < pos_up_a
    assert "CHECKSUM_MISMATCHES: []" in path_a
    followup_a = path_a[pos_export_a:pos_up_a]
    assert "Step 1" in followup_a and "0" in followup_a and "CATALOG_FILE" in followup_a
    assert required_gate_expr in followup_a

    # 路径 B 必须显式限定内置 db / pgdata_prod 拓扑、加载 .env、绑定 LEGACY_TENANT 进 kline.legacy_tenant、校验 DISTINCT user_id（接受 0 行全 unsent 或仅 LEGACY_TENANT 一行）、compose exec 导出 + checksum 对账，再起 api -> scheduler -> caddy
    path_b_heading = path_b.splitlines()[0]
    assert "内置" in path_b_heading and "pgdata_prod" in path_b_heading
    assert "外部托管 PG" not in path_b_heading
    assert "set -a && source backend/.env && set +a" in path_b
    assert 'LEGACY_TENANT="${DEFAULT_TENANT_ID:-anonymous_default}"' in path_b
    assert "POSTGRES_USER" in path_b and "POSTGRES_DB" in path_b
    assert (
        'docker compose -f backend/docker-compose.prod.yml exec -T -e PGOPTIONS="-c search_path=public -c kline.legacy_tenant=${LEGACY_TENANT}" db psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -v ON_ERROR_STOP=1 < backend/sql/migrations/0007_multi_tenant_user_training_sets/forward.sql'
        in path_b
    )
    assert "SELECT DISTINCT user_id FROM public.user_training_sets" in path_b
    assert "0 行" in path_b and "unsent" in path_b and "${LEGACY_TENANT}" in path_b
    assert 'exec -T -e PGOPTIONS="-c search_path=public" db' in path_b
    assert "CATALOG_FILE" in path_b
    assert "AUDIT_MODE=checksum" in path_b
    assert "SOURCE_ZIP_DIR=" in path_b
    assert "CHECKSUM_MISMATCHES: []" in path_b
    pos_cfg_b = path_b.find("docker compose -f backend/docker-compose.prod.yml config --format json")
    pos_env_b = path_b.find("set -a && source backend/.env && set +a")
    pos_leg_b = path_b.find('LEGACY_TENANT="${DEFAULT_TENANT_ID:-anonymous_default}"')
    pos_db_b = path_b.find("up -d --wait db")
    pos_0007_b = path_b.find("0007_multi_tenant_user_training_sets/forward.sql")
    pos_chk_b = path_b.find("SELECT DISTINCT user_id FROM public.user_training_sets")
    pos_p6b_b = path_b.find("docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql", pos_chk_b)
    pos_export_b = path_b.find('exec -T -e PGOPTIONS="-c search_path=public" db', pos_p6b_b)
    pos_audit_b = path_b.find("AUDIT_MODE=checksum", pos_export_b)
    pos_up_b = path_b.find("§7.0 三阶段闭环启动", pos_audit_b)
    assert -1 not in (
        pos_cfg_b,
        pos_env_b,
        pos_leg_b,
        pos_db_b,
        pos_0007_b,
        pos_chk_b,
        pos_p6b_b,
        pos_export_b,
        pos_audit_b,
        pos_up_b,
    )
    assert pos_cfg_b < pos_db_b < pos_0007_b < pos_chk_b < pos_p6b_b < pos_export_b < pos_audit_b < pos_up_b
    assert pos_env_b < pos_leg_b < pos_0007_b
    followup_b = path_b[pos_export_b:pos_up_b]
    assert "Step 1" in followup_b and "0" in followup_b and "CATALOG_FILE" in followup_b
    assert required_gate_expr in followup_b

    # §7 必须明确说明 docker-compose.prod.yml 为 internal: true + depends_on db，外部托管 PG 须另写 Compose override
    assert "internal: true" in s7_text
    assert "depends_on" in s7_text and "service_healthy" in s7_text
    assert "override" in s7_text and ("RDS" in s7_text or "外部托管 PostgreSQL" in s7_text)
    assert "VPC" in s7_text or "私有" in s7_text


def _extract_deploy_cloud_sec32_shell_blocks() -> tuple[str, str]:
    import re
    import textwrap

    text = (BACKEND_DIR / "DEPLOY_CLOUD.md").read_text(encoding="utf-8")
    sec32_m = re.search(r"### 3\.2 [\s\S]*?(?=\n---|\n## 4\.)", text)
    assert sec32_m is not None, "DEPLOY_CLOUD.md 缺少 §3.2"
    s32_text = sec32_m.group(0)

    bash_blocks = [
        textwrap.dedent(blk).strip()
        for blk in re.findall(
            r"(?m)^[ \t]*(?:>[ \t]*)?```bash[ \t]*\n(.*?)\n[ \t]*(?:>[ \t]*)?```[ \t]*$",
            s32_text,
            re.DOTALL,
        )
    ]
    export_blocks = [
        blk for blk in bash_blocks if "BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY;" in blk
    ]
    assert len(export_blocks) == 1, f"预期 §3.2 仅有 1 个导出 bash 块，实测 {len(export_blocks)}"

    step2_blocks = [blk for blk in bash_blocks if "python3 -c '" in blk]
    assert len(step2_blocks) == 1, f"预期 §3.2 仅有 1 个对账 bash 块，实测 {len(step2_blocks)}"
    gate_m = re.search(
        r"(CATALOG_FILE=\"\$\{CATALOG_FILE:\?[^\n]+\}\"\s*\\\n\s*AUDIT_MODE=[^\n]+?\s+)python3 -c '",
        step2_blocks[0],
    )
    assert gate_m is not None, "§3.2 Step 2 缺少 CATALOG_FILE:? 门禁前缀"
    return export_blocks[0], gate_m.group(1)


def test_deploy_cloud_step1_export_and_step2_shell_gate_in_bash(tmp_path: Path):
    """在无 -e 的真实 bash 中执行提取出的 §3.2 Step 1 导出块 + Step 2 门禁：验证 mktemp 失败、docker/psql 中途失败与成功路径。"""
    import re
    import sys

    step1_block, step2_gate_prefix = _extract_deploy_cloud_sec32_shell_blocks()
    bash_bin = shutil.which("bash") or "/bin/bash"
    venv_bin = str(Path(sys.executable).parent)
    sentinel_body = "1|000001_1756659600.zip|01234567\nEND_OF_CATALOG|1\n"

    def _build_bash_script(step2_py_code: str) -> str:
        return (
            'case "$-" in *e*) echo "ERR_SET_E_ACTIVE";; *) echo "BASH_NO_E";; esac\n'
            f"{step1_block}\n"
            "STEP1_RC=$?\n"
            'echo "STEP1_RC=$STEP1_RC"\n'
            'echo "CATALOG_DIR_STATE=${CATALOG_DIR:-<EMPTY>}"\n'
            'echo "CATALOG_FILE_STATE=${CATALOG_FILE-<UNSET>}"\n'
            'if [ -n "${CATALOG_DIR:-}" ] && [ -e "$CATALOG_DIR/catalog.tmp" ]; then echo "CATALOG_TMP_EXISTS=1"; else echo "CATALOG_TMP_EXISTS=0"; fi\n'
            'if [ -n "${CATALOG_DIR:-}" ] && [ -e "$CATALOG_DIR/catalog.tsv" ]; then echo "CATALOG_TSV_EXISTS=1"; else echo "CATALOG_TSV_EXISTS=0"; fi\n'
            f'{step2_gate_prefix}python3 -c "{step2_py_code}"\n'
        )

    # 1. mktemp 失败路径：清除陈旧 CATALOG_FILE、Step 1 返回非零、Step 2 在 python3 前中止、CWD sentinel .tsv 未被触碰
    cwd_mktemp = tmp_path / "cwd_mktemp_fail"
    cwd_mktemp.mkdir()
    sentinel_mktemp = cwd_mktemp / "catalog.tsv"
    sentinel_mktemp.write_text(sentinel_body, encoding="utf-8")
    stale_dir = tmp_path / "stale_catalog_dir"
    stale_dir.mkdir()

    stub_mktemp = tmp_path / "stubs_mktemp_fail"
    stub_mktemp.mkdir()
    mktemp_bin = stub_mktemp / "mktemp"
    mktemp_bin.write_text("#!/bin/sh\nexit 1\n", encoding="utf-8")
    mktemp_bin.chmod(0o755)
    docker_spy = stub_mktemp / "docker"
    docker_spy.write_text('#!/bin/sh\necho "DOCKER_SHOULD_NOT_RUN" >&2\nexit 99\n', encoding="utf-8")
    docker_spy.chmod(0o755)

    env_mktemp = {
        "PATH": f"{stub_mktemp}:{venv_bin}:{os.environ.get('PATH', '/usr/bin:/bin')}",
        "POSTGRES_USER": "kline",
        "POSTGRES_DB": "kline_trainer",
        "CATALOG_DIR": str(stale_dir),
        "CATALOG_FILE": str(sentinel_mktemp),
    }
    proc_mktemp = subprocess.run(
        [bash_bin, "-c", _build_bash_script("print('RECONCILE_STARTED')")],
        cwd=cwd_mktemp,
        env=env_mktemp,
        capture_output=True,
        text=True,
    )
    assert "BASH_NO_E" in proc_mktemp.stdout
    step1_rc_m = re.search(r"^STEP1_RC=(\d+)$", proc_mktemp.stdout, re.MULTILINE)
    assert step1_rc_m and int(step1_rc_m.group(1)) != 0, proc_mktemp.stdout
    assert "CATALOG_DIR_STATE=<EMPTY>" in proc_mktemp.stdout
    assert "CATALOG_FILE_STATE=<UNSET>" in proc_mktemp.stdout
    assert proc_mktemp.returncode != 0
    assert "RECONCILE_STARTED" not in proc_mktemp.stdout
    assert "DOCKER_SHOULD_NOT_RUN" not in proc_mktemp.stderr
    assert "CATALOG_FILE unset: run Step 1 catalog export successfully first" in proc_mktemp.stderr
    assert sentinel_mktemp.is_file() and sentinel_mktemp.read_text(encoding="utf-8") == sentinel_body
    assert stale_dir.is_dir(), "mktemp 失败时不得注册删除外部陈旧 CATALOG_DIR 的 trap"

    # 2. psql/docker 中途失败路径：真实 mktemp -d 成功、docker 吐出 1 行后 exit 1 -> catalog.tsv 未创建、CATALOG_FILE 未设置、Step 2 中止、EXIT trap 删除 CATALOG_DIR
    cwd_docker = tmp_path / "cwd_docker_fail"
    cwd_docker.mkdir()
    sentinel_docker = cwd_docker / "catalog.tsv"
    sentinel_docker.write_text(sentinel_body, encoding="utf-8")

    stub_docker = tmp_path / "stubs_docker_fail"
    stub_docker.mkdir()
    docker_fail_bin = stub_docker / "docker"
    docker_fail_bin.write_text(
        "#!/bin/sh\nprintf '1|000001_1756659600.zip|01234567\\n'\nexit 1\n",
        encoding="utf-8",
    )
    docker_fail_bin.chmod(0o755)

    env_docker = {
        "PATH": f"{stub_docker}:{venv_bin}:{os.environ.get('PATH', '/usr/bin:/bin')}",
        "POSTGRES_USER": "kline",
        "POSTGRES_DB": "kline_trainer",
        "CATALOG_FILE": str(sentinel_docker),
    }
    proc_docker = subprocess.run(
        [bash_bin, "-c", _build_bash_script("print('RECONCILE_STARTED')")],
        cwd=cwd_docker,
        env=env_docker,
        capture_output=True,
        text=True,
    )
    assert "BASH_NO_E" in proc_docker.stdout
    step1_rc_d = re.search(r"^STEP1_RC=(\d+)$", proc_docker.stdout, re.MULTILINE)
    assert step1_rc_d and int(step1_rc_d.group(1)) != 0, proc_docker.stdout
    dir_m = re.search(r"^CATALOG_DIR_STATE=(.+)$", proc_docker.stdout, re.MULTILINE)
    assert dir_m is not None
    created_catalog_dir = Path(dir_m.group(1))
    assert created_catalog_dir.is_absolute()
    assert created_catalog_dir != cwd_docker and created_catalog_dir.parent != cwd_docker
    assert "CATALOG_TMP_EXISTS=1" in proc_docker.stdout
    assert "CATALOG_TSV_EXISTS=0" in proc_docker.stdout
    assert "CATALOG_FILE_STATE=<UNSET>" in proc_docker.stdout
    assert proc_docker.returncode != 0
    assert "RECONCILE_STARTED" not in proc_docker.stdout
    assert "CATALOG_FILE unset: run Step 1 catalog export successfully first" in proc_docker.stderr
    assert not created_catalog_dir.exists(), "shell 退出后 EXIT trap 必须清理私有 CATALOG_DIR"
    assert sentinel_docker.is_file() and sentinel_docker.read_text(encoding="utf-8") == sentinel_body

    # 3. 导出成功路径：docker 返回完整目录 + END_OF_CATALOG -> Step 1 exit 0、Step 2 执行并读取私有 catalog.tsv、EXIT trap 退出清理
    cwd_ok = tmp_path / "cwd_ok"
    cwd_ok.mkdir()
    sentinel_ok = cwd_ok / "catalog.tsv"
    sentinel_ok.write_text(sentinel_body, encoding="utf-8")

    stub_ok = tmp_path / "stubs_ok"
    stub_ok.mkdir()
    docker_ok_bin = stub_ok / "docker"
    docker_ok_bin.write_text(
        "#!/bin/sh\nprintf '1|000001_1756659600.zip|01234567\\nEND_OF_CATALOG|1\\n'\nexit 0\n",
        encoding="utf-8",
    )
    docker_ok_bin.chmod(0o755)

    env_ok = {
        "PATH": f"{stub_ok}:{venv_bin}:{os.environ.get('PATH', '/usr/bin:/bin')}",
        "POSTGRES_USER": "kline",
        "POSTGRES_DB": "kline_trainer",
    }
    proc_ok = subprocess.run(
        [
            bash_bin,
            "-c",
            _build_bash_script("import os; print('RECONCILE_STARTED', os.environ['CATALOG_FILE'])"),
        ],
        cwd=cwd_ok,
        env=env_ok,
        capture_output=True,
        text=True,
    )
    assert proc_ok.returncode == 0, f"stdout={proc_ok.stdout}\nstderr={proc_ok.stderr}"
    assert "BASH_NO_E" in proc_ok.stdout
    assert "STEP1_RC=0" in proc_ok.stdout
    assert "CATALOG_TSV_EXISTS=1" in proc_ok.stdout
    dir_ok_m = re.search(r"^CATALOG_DIR_STATE=(.+)$", proc_ok.stdout, re.MULTILINE)
    assert dir_ok_m is not None
    ok_catalog_dir = Path(dir_ok_m.group(1))
    assert ok_catalog_dir.is_absolute()
    assert ok_catalog_dir != cwd_ok and ok_catalog_dir.parent != cwd_ok
    assert f"CATALOG_FILE_STATE={ok_catalog_dir / 'catalog.tsv'}" in proc_ok.stdout
    assert f"RECONCILE_STARTED {ok_catalog_dir / 'catalog.tsv'}" in proc_ok.stdout
    assert not ok_catalog_dir.exists()
    assert sentinel_ok.is_file() and sentinel_ok.read_text(encoding="utf-8") == sentinel_body


def _write_env_file(path: Path, values: dict[str, str]) -> Path:
    path.write_text(
        "\n".join(f"{k}={v}" for k, v in values.items()) + "\n",
        encoding="utf-8",
    )
    return path


def _base_prod_env() -> dict[str, str]:
    return {
        "POSTGRES_USER": "kline",
        "POSTGRES_PASSWORD": "strong_pg_password_123",
        "POSTGRES_DB": "kline_trainer",
        "DATABASE_URL": "postgresql://kline:strong_pg_password_123@db:5432/kline_trainer",
        "AUTH_JWT_SECRET": "0123456789abcdef0123456789abcdef",
        "S3_ENDPOINT_URL": "https://s3.example.com",
        "S3_BUCKET": "kline-prod-sets",
        "S3_ACCESS_KEY_ID": "AKIA_TEST_READONLY",
        "S3_SECRET_ACCESS_KEY": "secret_test_readonly_key",
        "CADDY_SITE_ADDRESS": "api.example.com",
    }


@pytest.mark.parametrize("caddy_addr_mode", ["absent", "empty"])
def test_prod_compose_config_fails_when_caddy_site_address_missing_or_empty(
    tmp_path: Path, caddy_addr_mode: str
):
    """CADDY_SITE_ADDRESS 缺失或为空串时，`docker compose -f docker-compose.prod.yml config` 必须失败。"""
    cli, run_env = _compose_cli(tmp_path)
    values = _base_prod_env()
    if caddy_addr_mode == "absent":
        values.pop("CADDY_SITE_ADDRESS")
    else:
        values["CADDY_SITE_ADDRESS"] = ""
    env_file = _write_env_file(tmp_path / "missing_caddy.env", values)

    proc = subprocess.run(
        [*cli, "--env-file", str(env_file), "-f", str(PROD_COMPOSE_PATH), "config"],
        capture_output=True,
        text=True,
        env=run_env,
    )
    assert proc.returncode != 0, "CADDY_SITE_ADDRESS 缺失/为空时 compose config 绝不能成功"
    combined = proc.stdout + proc.stderr
    assert "CADDY_SITE_ADDRESS" in combined


@pytest.mark.parametrize("jwt_secret_mode", ["absent", "empty"])
def test_prod_compose_config_fails_when_auth_jwt_secret_missing_or_empty(
    tmp_path: Path, jwt_secret_mode: str
):
    """AUTH_JWT_SECRET 缺失或为空串时，`docker compose -f docker-compose.prod.yml config` 必须失败。"""
    cli, run_env = _compose_cli(tmp_path)
    values = _base_prod_env()
    if jwt_secret_mode == "absent":
        values.pop("AUTH_JWT_SECRET")
    else:
        values["AUTH_JWT_SECRET"] = ""
    env_file = _write_env_file(tmp_path / "missing_jwt.env", values)

    proc = subprocess.run(
        [*cli, "--env-file", str(env_file), "-f", str(PROD_COMPOSE_PATH), "config"],
        capture_output=True,
        text=True,
        env=run_env,
    )
    assert proc.returncode != 0, "AUTH_JWT_SECRET 缺失/为空时 compose config 绝不能成功"
    combined = proc.stdout + proc.stderr
    assert "AUTH_JWT_SECRET" in combined


def test_prod_compose_config_blocks_hostile_env_downgrade(tmp_path: Path):
    """即使 .env 恶意注入降级开关，渲染后的 docker-compose.prod.yml 仍保持严格安全硬编码。"""
    cli, run_env = _compose_cli(tmp_path)
    values = _base_prod_env()
    values.update(
        {
            "AUTH_MODE": "legacy_compat",
            "ALLOW_LEGACY_GET_META": "true",
            "ALLOW_LEGACY_LEASELESS_DOWNLOAD": "true",
            "LEGACY_COMPAT_ACKNOWLEDGED": "true",
            "RATE_LIMIT_ENABLED": "false",
            "S3_ALLOW_INSECURE_HTTP": "true",
            "SCHEDULER_MODE": "full",
            "STORAGE_BACKEND": "local",
            "RATE_LIMIT_TRUSTED_PROXIES": "0.0.0.0/0",
        }
    )
    hostile_env = _write_env_file(tmp_path / "hostile.env", values)

    proc = subprocess.run(
        [*cli, "--env-file", str(hostile_env), "-f", str(PROD_COMPOSE_PATH), "config"],
        capture_output=True,
        text=True,
        env=run_env,
    )
    assert proc.returncode == 0, f"compose config 失败: {proc.stderr}"

    rendered = yaml.safe_load(proc.stdout)
    api_env = rendered["services"]["api"]["environment"]
    assert api_env["AUTH_MODE"] == "strict"
    assert str(api_env["LEGACY_COMPAT_ACKNOWLEDGED"]).lower() == "false"
    assert str(api_env["ALLOW_LEGACY_GET_META"]).lower() == "false"
    assert str(api_env["ALLOW_LEGACY_LEASELESS_DOWNLOAD"]).lower() == "false"
    assert str(api_env["RATE_LIMIT_ENABLED"]).lower() == "true"
    assert str(api_env["S3_ALLOW_INSECURE_HTTP"]).lower() == "false"
    assert api_env["STORAGE_BACKEND"] == "s3"

    subnet = rendered["networks"]["internal"]["ipam"]["config"][0]["subnet"]
    assert api_env["RATE_LIMIT_TRUSTED_PROXIES"] == subnet

    sched_env = rendered["services"]["scheduler"]["environment"]
    assert sched_env["SCHEDULER_MODE"] == "reclaim_only"
    assert sched_env["STORAGE_BACKEND"] == "s3"
