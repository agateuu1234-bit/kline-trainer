# backend/tests/test_env_example_coverage.py
"""C1-6 / T2 / P0-2：`.env.example` 必须覆盖「消费 backend/.env 的那一族」环境变量。

覆盖范围：
  1. `backend/**/*.py`（排除 `backend/tests/`）：AST 扫描 `os.environ`、`environ`、
     `os.getenv` / `getenv` 及 `load_settings_from_env` 中的 `env` 别名读取（含 `in` 成员检查）；
  2. `backend/**/*.sh` 与 `scripts/**/*.sh`：扫描 `source .env` 脚本声明的必需变量列表；
  3. `backend/docker-compose.yml` 与 `backend/docker-compose.prod.yml`：解析 YAML 标量中的
     `${VAR}` / `${VAR:-d}` / `${VAR-d}` / `${VAR:?e}` / `${VAR?e}` / `${VAR:+a}` / `${VAR+a}` / `$VAR`
     并排除容器运行时双美元转义 `$${...}`；
  4. `backend/Caddyfile`：解析 `{$VAR}` 与 `{$VAR:default}`（忽略注释与非 `$` 占位符如 `{remote_host}`）。

判据形状（spec T2-1）：
  ① discovered == ENV_FILE_KEYS | OUT_OF_SCOPE_KEYS  （精确相等，两个方向同时成立）
  ② ENV_FILE_KEYS <= `.env.example` 里解析出的 KEY 集合
"""
from __future__ import annotations

import ast
import re
from pathlib import Path

import yaml

# backend/tests/<本文件> → parents[0]=tests, [1]=backend, [2]=仓库根
REPO_ROOT = Path(__file__).resolve().parents[2]
BACKEND_DIR = REPO_ROOT / "backend"
ENV_EXAMPLE = BACKEND_DIR / ".env.example"
COMPOSE_FILES = (
    BACKEND_DIR / "docker-compose.yml",
    BACKEND_DIR / "docker-compose.prod.yml",
)
CADDYFILE_PATH = BACKEND_DIR / "Caddyfile"

# ── 分类表 ──────────────────────────────────────────────────────────────
# 该进 `.env.example` 的：部署时可由 backend/.env 提供。
ENV_FILE_KEYS = {
    # PostgreSQL 与 Compose 基础端口/路径
    "POSTGRES_USER",
    "POSTGRES_PASSWORD",
    "POSTGRES_DB",
    "NAS_HOST",
    "DB_URL",             # 宿主侧管理用 DSN；scripts/nas-preflight.sh 的必需变量循环读
    "DATABASE_URL",       # 后端代码读；容器内走 compose 内网 db:5432
    "DB_BIND_HOST",       # docker-compose.yml DB 端口绑定地址（默认 127.0.0.1）
    "TRAINING_SETS_HOST_DIR",  # docker-compose.yml 训练组宿主目录 bind source
    "TRAINING_SETS_DIR",       # 训练组根目录（compose 容器固定注入 /data/training-sets；宿主跑进程需设为宿主目录）
    # 认证与 JWT
    "AUTH_MODE",
    "LEGACY_COMPAT_ACKNOWLEDGED",
    "ALLOW_LEGACY_GET_META",
    "ALLOW_LEGACY_LEASELESS_DOWNLOAD",
    "DEFAULT_TENANT_ID",
    "AUTH_JWT_SECRET",
    "AUTH_JWT_ISSUER",
    "AUTH_JWT_AUDIENCE",
    "AUTH_JWT_LEEWAY_SECONDS",
    "AUTH_ACCESS_TOKEN_TTL_SECONDS",
    "AUTH_REFRESH_TOKEN_TTL_SECONDS",
    "AUTH_DELETE_REAUTH_MAX_AGE_SECONDS",
    "AUTH_SCRYPT_MAX_WORKERS",
    "AUTH_SCRYPT_MAX_INFLIGHT",
    "AUTH_RATE_LIMIT_IP_MAX_REQUESTS",
    "AUTH_RATE_LIMIT_EMAIL_MAX_REQUESTS",
    # WP-B2 Sign in with Apple 与加密吊销 Outbox
    "APPLE_AUTH_ENABLED",
    "APPLE_ISSUER",
    "APPLE_ALLOWED_AUDIENCES",
    "APPLE_ALLOWED_ORIGIN",
    "APPLE_JWKS_URL",
    "APPLE_TOKEN_URL",
    "APPLE_REVOKE_URL",
    "APPLE_TEAM_ID",
    "APPLE_KEY_ID",
    "APPLE_PRIVATE_KEY_PEM",
    "APPLE_TOKEN_ENCRYPTION_KEYS",
    "APPLE_TOKEN_ENCRYPTION_ACTIVE_KEY_ID",
    "APPLE_CHALLENGE_TTL_SECONDS",
    "APPLE_JWKS_CACHE_TTL_SECONDS",
    "APPLE_HTTP_TIMEOUT_SECONDS",
    "APPLE_HTTP_MAX_INFLIGHT",
    "APPLE_REVOCATION_POLL_INTERVAL_SECONDS",
    "APPLE_REVOCATION_LEASE_SECONDS",
    "APPLE_REVOCATION_MAX_ATTEMPTS",
    # WP-B3 跨设备同步 A 路
    "SYNC_MAX_OPS_PER_PUSH",
    "SYNC_MAX_OPS_PER_RECORD",
    "SYNC_MAX_PULL_LIMIT",
    "SYNC_MAX_PULL_TRADE_OPS",
    "SYNC_MAX_PAYLOAD_BYTES",
    "SYNC_MAX_LIVE_EPOCHS",
    "SYNC_MAX_LIVE_RECORDS",
    "SYNC_MAX_LIVE_TRADE_OPS",
    # WP-B4 跨设备同步 B 路
    "SYNC_STATE_MAX_ROW_BYTES",
    "SYNC_MAX_LIVE_REVIEW_ARCHIVES",
    "SYNC_MAX_TOTAL_REVIEW_ARCHIVES",
    "SYNC_CURSOR_HMAC_SECRET",
    # 存储与 S3 / MinIO local-s3
    "STORAGE_BACKEND",
    "TRAINING_SET_CACHE_POLICY",
    "S3_ENDPOINT_URL",
    "S3_BUCKET",
    "S3_REGION",
    "S3_ACCESS_KEY_ID",
    "S3_SECRET_ACCESS_KEY",
    "S3_ADDRESSING_STYLE",
    "S3_KEY_PREFIX",
    "S3_PRESIGN_TTL_SECONDS",
    "S3_ALLOW_INSECURE_HTTP",
    "MINIO_ROOT_USER",
    "MINIO_ROOT_PASSWORD",
    # 调度器
    "SCHEDULER_MODE",
    "LEASE_RECLAIM_INTERVAL_SECONDS",
    # 限流与 Caddy 反向代理
    "RATE_LIMIT_ENABLED",
    "RATE_LIMIT_WINDOW_SECONDS",
    "RATE_LIMIT_IP_MAX_REQUESTS",
    "RATE_LIMIT_USER_MAX_REQUESTS",
    "MAX_RATE_LIMIT_BUCKETS",
    "RATE_LIMIT_TRUSTED_PROXIES",
    "CADDY_SITE_ADDRESS",
}

# 明确**不**进 `.env.example` 的，每条都要有理由（spec §2.5-a 实测全表）。
OUT_OF_SCOPE_KEYS = {
    # 人工验证脚本的 DSN：每次在命令行显式传，从不读 .env。
    "DSN",
    # 破坏性开关：故意要求每次手打，写进配置样例等于给它发通行证。
    "QMT_VERIFY_ALLOW_DESTRUCTIVE",
    # 离线/破坏性 Pilot PG 凭据：与在线服务物理隔离，绝不混入在线 .env.example。
    "PILOT_DATABASE_URL",
    "PILOT_ADMIN_DATABASE_URL",
}


class _EnvKeyVisitor(ast.NodeVisitor):
    """收集环境变量读取点的**字面量**键名（AST 精确解析，不误伤字符串示例）。"""

    _ENVIRON_METHODS = ("get", "setdefault", "pop")

    def __init__(self) -> None:
        self.keys: set[str] = set()
        self._environ_aliases: set[str] = set()

    @staticmethod
    def _literal(node: ast.expr) -> str | None:
        if isinstance(node, ast.Constant) and isinstance(node.value, str):
            return node.value
        return None

    def _is_environ(self, node: ast.expr) -> bool:
        """`os.environ`、裸 `environ` 或同作用域绑定自它们的局部别名（如 `config.py` 中的 `env`）。"""
        if isinstance(node, ast.Attribute):
            return node.attr == "environ"
        return isinstance(node, ast.Name) and (
            node.id == "environ" or node.id in self._environ_aliases
        )

    def _expr_references_environ(self, node: ast.expr) -> bool:
        if self._is_environ(node):
            return True
        if isinstance(node, ast.IfExp):
            return self._expr_references_environ(node.body) or self._expr_references_environ(
                node.orelse
            )
        if isinstance(node, ast.BoolOp):
            return any(self._expr_references_environ(v) for v in node.values)
        return False

    def visit_FunctionDef(self, node: ast.FunctionDef) -> None:
        saved = set(self._environ_aliases)
        try:
            self.generic_visit(node)
        finally:
            self._environ_aliases = saved

    def visit_AsyncFunctionDef(self, node: ast.AsyncFunctionDef) -> None:
        saved = set(self._environ_aliases)
        try:
            self.generic_visit(node)
        finally:
            self._environ_aliases = saved

    def visit_Assign(self, node: ast.Assign) -> None:
        if self._expr_references_environ(node.value):
            for target in node.targets:
                if isinstance(target, ast.Name):
                    self._environ_aliases.add(target.id)
        self.generic_visit(node)

    def visit_Call(self, node: ast.Call) -> None:
        func = node.func
        if isinstance(func, ast.Attribute):
            hit = (
                func.attr in self._ENVIRON_METHODS and self._is_environ(func.value)
            ) or (
                func.attr == "getenv"
                and isinstance(func.value, ast.Name)
                and func.value.id == "os"
            )
        else:
            hit = isinstance(func, ast.Name) and func.id == "getenv"
        if hit and node.args:
            key = self._literal(node.args[0])
            if key is not None:
                self.keys.add(key)
        self.generic_visit(node)

    def visit_Subscript(self, node: ast.Subscript) -> None:
        if isinstance(node.ctx, ast.Load) and self._is_environ(node.value):
            key = self._literal(node.slice)
            if key is not None:
                self.keys.add(key)
        self.generic_visit(node)

    def visit_Compare(self, node: ast.Compare) -> None:
        if (
            len(node.ops) == 1
            and isinstance(node.ops[0], (ast.In, ast.NotIn))
            and len(node.comparators) == 1
            and self._is_environ(node.comparators[0])
        ):
            key = self._literal(node.left)
            if key is not None:
                self.keys.add(key)
        self.generic_visit(node)


def _python_consumer_files() -> list[Path]:
    """backend/ 下的全部 .py，排除测试与字节码缓存。"""
    out: list[Path] = []
    for path in sorted(BACKEND_DIR.rglob("*.py")):
        rel = path.relative_to(REPO_ROOT).as_posix()
        if rel.startswith("backend/tests/") or "__pycache__" in rel:
            continue
        out.append(path)
    return out


def _scan_python_keys() -> set[str]:
    keys: set[str] = set()
    for path in _python_consumer_files():
        visitor = _EnvKeyVisitor()
        visitor.visit(ast.parse(path.read_text(encoding="utf-8"), filename=str(path)))
        keys |= visitor.keys
    return keys


_SOURCES_DOTENV_RE = re.compile(r"^\s*(?:source|\.)\s+\S*\.env\b", re.MULTILINE)
_LOOSE_DOTENV_RE = re.compile(
    r"(?:^|[;&|(){}]|\b(?:then|else|do)\b)[ \t]*"
    r"(?:source|\.)[ \t]+[\"']?\S*?(?:\.env\b|\$\w)",
    re.MULTILINE,
)
_REQUIRED_LOOP_RE = re.compile(r"for\s+var\s+in\s+([A-Za-z0-9_\s]+?);\s*do")


def _strip_comment_lines(text: str) -> str:
    return "\n".join(
        "" if line.lstrip().startswith("#") else line for line in text.splitlines()
    )


def _shell_consumer_files() -> list[Path]:
    return sorted(
        list(BACKEND_DIR.rglob("*.sh")) + list((REPO_ROOT / "scripts").rglob("*.sh"))
    )


def _scan_shell_keys() -> set[str]:
    keys: set[str] = set()
    for path in _shell_consumer_files():
        scannable = _strip_comment_lines(path.read_text(encoding="utf-8"))
        if not _SOURCES_DOTENV_RE.search(scannable):
            loose = _LOOSE_DOTENV_RE.search(scannable)
            if loose is None:
                continue
            line_no = scannable[: loose.start()].count("\n") + 1
            line_text = scannable.splitlines()[line_no - 1].strip()
            raise AssertionError(
                f"{path.relative_to(REPO_ROOT)}:{line_no} 看起来在 source 一个 .env / "
                f"一个变量路径，但本扫描器的严格式认不出来：\n    {line_text}\n"
                "请把该脚本改成 `source <路径>/.env` 的行首写法，或者把本扫描器改宽"
                "（不要让它静默漏扫——漏扫时 discovered 和分类表会一起缩水、判据①照样绿）。"
            )
        matches = list(_REQUIRED_LOOP_RE.finditer(scannable))
        if not matches:
            raise AssertionError(
                f"{path.relative_to(REPO_ROOT)} source 了 .env 却没有 "
                "`for var in ...; do` 必需变量声明 —— 本扫描器够不到它读了哪些名字。"
                "请在该脚本里补上必需变量循环，或改本扫描器（不要让它静默漏扫）。"
            )
        for match in matches:
            keys |= set(match.group(1).split())
    return keys


_COMPOSE_BRACED_RE = re.compile(r"\$\{([A-Za-z_][A-Za-z0-9_]*)(?::[-?+]|[-?+]|\})")
_COMPOSE_BARE_RE = re.compile(r"\$([A-Za-z_][A-Za-z0-9_]*)\b")
_CADDY_PLACEHOLDER_RE = re.compile(r"\{\$([A-Za-z_][A-Za-z0-9_]*)(?::[^}]*)?\}")


def _walk_yaml_strings(node: object) -> list[str]:
    if isinstance(node, str):
        return [node]
    if isinstance(node, list):
        out: list[str] = []
        for item in node:
            out.extend(_walk_yaml_strings(item))
        return out
    if isinstance(node, dict):
        out = []
        for val in node.values():
            out.extend(_walk_yaml_strings(val))
        return out
    return []


def _extract_compose_keys_from_text(text: str) -> set[str]:
    """从 Compose YAML 文本提取全部宿主插值变量，忽略 YAML 注释与 `$$` 运行时转义。"""
    parsed = yaml.safe_load(text)
    if parsed is None:
        return set()
    keys: set[str] = set()
    for scalar in _walk_yaml_strings(parsed):
        unescaped = scalar.replace("$$", "\x00")
        keys.update(_COMPOSE_BRACED_RE.findall(unescaped))
        keys.update(_COMPOSE_BARE_RE.findall(unescaped))
    return keys


def _scan_compose_keys() -> set[str]:
    keys: set[str] = set()
    for path in COMPOSE_FILES:
        keys |= _extract_compose_keys_from_text(path.read_text(encoding="utf-8"))
    return keys


def _extract_caddy_keys_from_text(text: str) -> set[str]:
    """从 Caddyfile 文本提取 `{$VAR}` 与 `{$VAR:default}`，忽略注释与非 `$` 占位符。"""
    stripped = _strip_comment_lines(text)
    return set(_CADDY_PLACEHOLDER_RE.findall(stripped))


def _scan_caddy_keys() -> set[str]:
    return _extract_caddy_keys_from_text(CADDYFILE_PATH.read_text(encoding="utf-8"))


def _env_example_keys() -> set[str]:
    keys: set[str] = set()
    for line in ENV_EXAMPLE.read_text(encoding="utf-8").splitlines():
        stripped = line.strip()
        if not stripped or stripped.startswith("#"):
            continue
        match = re.match(r"^([A-Za-z_][A-Za-z0-9_]*)=", stripped)
        if match:
            keys.add(match.group(1))
    return keys


def test_classification_table_is_disjoint():
    """两张分类表不得重叠——重叠会让判据①的语义变得含混。"""
    overlap = ENV_FILE_KEYS & OUT_OF_SCOPE_KEYS
    assert overlap == set(), f"同一个名字同时出现在两张分类表里: {sorted(overlap)}"


def test_compose_scanner_extracts_all_modifier_forms_and_ignores_runtime_escapes():
    """单测夹具：覆盖 Compose 全形态插值修饰符并严格忽略 `$${...}` 与注释。"""
    sample_compose = """
services:
  db:
    environment:
      POSTGRES_USER: ${PLAIN_VAR}
      BIND: "${DB_BIND_HOST:-127.0.0.1}:5433:5432"
      DASH_NO_COLON: "${PLAIN_DASH-fallback}"
      REQ_COLON: "${DATABASE_URL:?missing}"
      REQ_NO_COLON: "${PLAIN_Q?missing}"
      ALT_COLON: "${COLON_PLUS:+alt}"
      ALT_NO_COLON: "${PLAIN_PLUS+alt}"
      BARE: "prefix-$BARE_VAR-suffix"
      ESCAPED_THEN_REAL: "$$${AFTER_ESCAPED_DOLLAR}"
      HOST_DIR: "${TRAINING_SETS_HOST_DIR:?missing}"
      API_BIND: "${API_BIND_HOST:-127.0.0.1}:8010:8000"
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -h 127.0.0.1 -U $${POSTGRES_USER} -d $${POSTGRES_DB} && echo $$ESCAPED_BARE"]
    # 注释中的 ${COMMENTED_ONLY} 与 $COMMENTED_BARE 绝不能被扫出
"""
    extracted = _extract_compose_keys_from_text(sample_compose)
    assert extracted == {
        "PLAIN_VAR",
        "DB_BIND_HOST",
        "PLAIN_DASH",
        "DATABASE_URL",
        "PLAIN_Q",
        "COLON_PLUS",
        "PLAIN_PLUS",
        "BARE_VAR",
        "AFTER_ESCAPED_DOLLAR",
        "TRAINING_SETS_HOST_DIR",
        "API_BIND_HOST",
    }
    assert "POSTGRES_USER" not in extracted
    assert "POSTGRES_DB" not in extracted
    assert "ESCAPED_BARE" not in extracted
    assert "COMMENTED_ONLY" not in extracted


def test_compose_scanner_catches_real_compose_variables():
    """真实 Compose 文件扫描必须检出关键绑定与必填变量，确认移除 API_BIND_HOST，并忽略 `$${POSTGRES_USER}` 等转义。"""
    compose_keys = _scan_compose_keys()
    assert {"DB_BIND_HOST", "DEFAULT_TENANT_ID", "DATABASE_URL", "TRAINING_SETS_HOST_DIR"} <= compose_keys
    assert "API_BIND_HOST" not in compose_keys


def test_caddy_scanner_extracts_placeholders_and_defaults():
    """单测夹具与真实文件扫描：识别 `{$VAR}` / `{$VAR:default}` 并忽略 `{remote_host}` 与注释。"""
    sample_caddy = """
# {$COMMENTED_CADDY_VAR}
{$CADDY_PLAIN} {
    reverse_proxy api:8000 {
        header_up X-Forwarded-For {remote_host}
    }
}
{$CADDY_WITH_DEFAULT::80} {
    respond "ok"
}
"""
    extracted = _extract_caddy_keys_from_text(sample_caddy)
    assert extracted == {"CADDY_PLAIN", "CADDY_WITH_DEFAULT"}
    assert "remote_host" not in extracted
    assert "COMMENTED_CADDY_VAR" not in extracted

    real_caddy_keys = _scan_caddy_keys()
    assert "CADDY_SITE_ADDRESS" in real_caddy_keys


def test_python_scanner_handles_environ_alias_and_in_membership():
    """单测夹具：覆盖 `env = os.environ if environ is None else environ` 别名、`in` 检查与忽略写入。"""
    sample_py = """
import os
def loader(environ=None):
    env = os.environ if environ is None else environ
    if "IN_CHECK_VAR" in env:
        a = env["SUBSCRIPT_VAR"]
    b = env.get("GET_VAR")
    env["WRITE_ONLY_VAR"] = "x"
"""
    visitor = _EnvKeyVisitor()
    visitor.visit(ast.parse(sample_py))
    assert visitor.keys == {"IN_CHECK_VAR", "SUBSCRIPT_VAR", "GET_VAR"}


def test_discovered_keys_match_classification():
    """判据① —— Python/Shell/Compose/Caddy 扫描全集与分类表精确相等（两个方向）。"""
    discovered = (
        _scan_python_keys()
        | _scan_shell_keys()
        | _scan_compose_keys()
        | _scan_caddy_keys()
    )
    expected = ENV_FILE_KEYS | OUT_OF_SCOPE_KEYS
    assert discovered == expected, (
        f"扫描全集与分类表不符\n"
        f"  扫到但没归类: {sorted(discovered - expected)}\n"
        f"  归类了但没扫到: {sorted(expected - discovered)}"
    )


def test_env_file_keys_are_all_defined_in_env_example():
    """判据② —— 该进配置样例的名字，每一个都要有同名 `KEY=` 行。"""
    defined = _env_example_keys()
    missing = ENV_FILE_KEYS - defined
    assert missing == set(), (
        f".env.example 缺少这些消费者读取的名字: {sorted(missing)}"
        f"（已定义: {sorted(defined)}）"
    )


def test_wp_b4_sync_state_config_bounds_and_cursor_hmac_fallback():
    """WP-B4 配置范围校验与游标 HMAC 密钥派生稳定性。"""
    import dataclasses
    import pytest
    from app.config import ConfigError, load_settings_from_env

    base_env = {"AUTH_MODE": "legacy_compat", "LEGACY_COMPAT_ACKNOWLEDGED": "true"}
    default_s = load_settings_from_env(base_env)
    assert default_s.sync_state_max_row_bytes == 524_288
    assert default_s.sync_max_live_review_archives == 20_000
    assert default_s.sync_max_total_review_archives == 50_000
    assert default_s.effective_sync_cursor_hmac_key() == load_settings_from_env(base_env).effective_sync_cursor_hmac_key()

    custom_s = load_settings_from_env({**base_env, "SYNC_CURSOR_HMAC_SECRET": "b4-cursor-secret-override-123456"})
    assert custom_s.effective_sync_cursor_hmac_key() != default_s.effective_sync_cursor_hmac_key()
    assert "b4-cursor-secret-override-123456" not in repr(custom_s)

    for bad_env in (
        {"SYNC_STATE_MAX_ROW_BYTES": "65535"},
        {"SYNC_STATE_MAX_ROW_BYTES": "1048577"},
        {"SYNC_MAX_LIVE_REVIEW_ARCHIVES": "0"},
        {"SYNC_MAX_LIVE_REVIEW_ARCHIVES": "1000001"},
        {"SYNC_MAX_TOTAL_REVIEW_ARCHIVES": "0"},
        {"SYNC_MAX_TOTAL_REVIEW_ARCHIVES": "5000001"},
        {"SYNC_CURSOR_HMAC_SECRET": "short"},
    ):
        with pytest.raises(ConfigError):
            load_settings_from_env({**base_env, **bad_env})

    for bad_field in (
        {"sync_state_max_row_bytes": True},
        {"sync_max_live_review_archives": 0},
        {"sync_max_total_review_archives": 5_000_001},
    ):
        with pytest.raises(ConfigError):
            dataclasses.replace(default_s, **bad_field)
