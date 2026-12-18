# Kline Trainer 后端云部署与安全运维指南（`DEPLOY_CLOUD.md`）

> **非部署授权与零云消费声明（Non-Deployment-Authorization & Zero-Spend Notice）**
>
> 本文档以及 [`backend/docker-compose.prod.yml`](./docker-compose.prod.yml)、[`backend/Caddyfile`](./Caddyfile)、[`backend/.env.example`](./.env.example) 在 **`WP-B5` 阶段（`CONTRACT_VERSION = "1.24"`、OpenAPI `1.9`、Schema `0011`：17 张持久化应用表 + 5 个序列〔含 `0009..0011` 新增 3 个序列〕、`P6b` `332/332 PASS`）完成生产出网隔离、全量配置接线与升级/回滚门禁加固**，但**不构成任何云主机/域名/对象存储的采购授权，也不构成真实公网部署或对飞牛 NAS 生产库的破坏性操作授权**。
> 在 `WP-B5` 阶段严禁产生任何云费用或发起真实公网部署；全部验证均仅在本地 Docker / PostgreSQL 15.12 / 受控 mock 环境中执行。真实公网部署统一留待最终 **`WP-L1`** 依正式立项审批执行。

---

## 1. 生产拓扑与容器编排概览

生产编排模板 [`backend/docker-compose.prod.yml`](./docker-compose.prod.yml) 采用最小暴露面与出网隔离设计（对齐 `0011_sync_state_stream`、`CONTRACT_VERSION = "1.24"`、`schema.sql` md5 `cf73b3d7b73bb693eff7a17f6a96adc2`、`p6b-schema-shape-check.sql` md5 `2f18793daf9c9573cb5e78541c5ad43c`）：

- **显式项目名与供应链钉死**：`kline-trainer-prod`（无 `version:` 键）；全部拉取型镜像（`postgres:15.12`、`caddy:2.9.1-alpine`、本地联调 `coollabsio/minio:RELEASE.2025-04-22T22-12-26Z`）均锁定精确版本 tag 与多架构 `@sha256:` digest。
- **硬部署前置（Docker Engine >= 28.0 主机网桥隔离）**：生产宿主机**必须**运行支持 `com.docker.network.bridge.gateway_mode_ipv4=isolated` 的 Docker Engine `>= 28.0`，并在建网/升级阶段硬校验 `docker network inspect kline-trainer-prod_internal` 返回 `Internal: true` 且 `Options["com.docker.network.bridge.gateway_mode_ipv4"] == "isolated"`（严禁在未满足该隔离门禁的旧版引擎上放行外部流量）。
- **最小权限三网分段与端口隔离**：
  - `db` **严格仅挂于 `internal` 网络**（`internal: true` + `gateway_mode_ipv4: isolated`，显式子网 `172.30.240.0/24`）：**零宿主 `ports:`、零外部出网、零宿主网桥网关可达性**；仅显式接收 `POSTGRES_USER` / `POSTGRES_PASSWORD` / `POSTGRES_DB`（严禁通过 `env_file` 将 `AUTH_JWT_SECRET`、`APPLE_PRIVATE_KEY_PEM`、`APPLE_TOKEN_ENCRYPTION_KEYS` 或 S3 密钥注入 `db`）。
  - `api` 与 `scheduler` 同时挂于 `internal`（访问 `db:5432`）与独立出站网络 `egress`（仅用于向 `https://appleid.apple.com` JWKS/Token/Revoke 及 HTTPS 对象存储 S3/R2 发起出站 TLS 连接），且**零宿主机入站 `ports:` 暴露**。
  - 仅 `caddy` 挂于 `public` + `internal` 并开放 `80`/`443` 将 HTTPS 流量反代至 `api:8000`（`caddy` 不挂 `egress`，且 `environment` 仅收 `CADDY_SITE_ADDRESS`）。
- **Fail-Closed 运行时硬编码与 `0008..0011` 接线**：
  - `api` 硬编码 `AUTH_MODE=strict`、`LEGACY_COMPAT_ACKNOWLEDGED=false`、`ALLOW_LEGACY_GET_META=false`、`ALLOW_LEGACY_LEASELESS_DOWNLOAD=false`、`STORAGE_BACKEND=s3`、`S3_ALLOW_INSECURE_HTTP=false`、`RATE_LIMIT_ENABLED=true`、`RATE_LIMIT_TRUSTED_PROXIES=172.30.240.0/24`，并以 `--workers 1` 运行；同时完整接线 `0008`（`AUTH_*`）、`0009`（19 项 `APPLE_*`，`APPLE_AUTH_ENABLED` 默认 `false`）、`0010`（8 项 `SYNC_*`）与 `0011`（`SYNC_STATE_MAX_ROW_BYTES`、`SYNC_MAX_LIVE_REVIEW_ARCHIVES`、`SYNC_MAX_TOTAL_REVIEW_ARCHIVES`、`SYNC_CURSOR_HMAC_SECRET`）。
  - `AUTH_JWT_SECRET` 为必填且须 ≥ 32 字节强随机密钥；`APPLE_TOKEN_ENCRYPTION_KEYS`（支持 `<kid>:<secret>` 多版本轮换）严禁与 `AUTH_JWT_SECRET` 复用。
  - `scheduler` 硬编码 `STORAGE_BACKEND=s3` 与 `SCHEDULER_MODE=reclaim_only`，**不依赖 `TRAINING_SETS_DIR`**，仅接收 `DATABASE_URL`、`LEASE_RECLAIM_INTERVAL_SECONDS` 与 19 项 `APPLE_*` 变量（不透传 `AUTH_JWT_SECRET`、`S3_*`、`SYNC_*` 或 `POSTGRES_PASSWORD`），同时承担过期租约回收与 `apple_revocation_outbox` 后台吊销。

---

## 2. 私有桶、最小权限 IAM 与预签名 URL 安全边界

### 2.1 私有桶与最小前缀只读 IAM 策略

1. **严格私有桶**：对象存储桶必须关闭 `public-read`、公共 ACL 与匿名 `ListBucket`（未鉴权 HTTP GET 必须返回 `403 Forbidden`）。
2. **最小权限凭证**：API 运行时所使用的 `S3_ACCESS_KEY_ID` / `S3_SECRET_ACCESS_KEY` 仅授予目标前缀 `<S3_KEY_PREFIX>*` 的 `s3:GetObject` 只读权限（AWS IAM 中 `s3:GetObject` 同时覆盖 `GET` 与 `HEAD` / `HeadObject` API 操作，不存在单独的 HeadObject IAM Action），严禁授予 `s3:PutObject`、`s3:DeleteObject`、`s3:ListBucket` 或管理员密钥。
   - **省略 `s3:ListBucket` 时的 `403` vs `404` 语义**：在 AWS S3 中，当凭据仅拥有 `s3:GetObject` 而未授予 `s3:ListBucket` 时，对**不存在**的 Key 发起 `GetObject`/`HeadObject` 会返回 `403 AccessDenied`（而非 `404 NoSuchKey`），以避免枚举对象存在性；由于 API 运行期仅本地签发预签名 URL、不在热路径调用 `HeadObject`，省略 `s3:ListBucket` 是有意且安全的最小权限边界（仅离线对账凭据需额外授予桶级 `s3:ListBucket` 以精确区分 `404` 缺包与 `403` 鉴权失败）。

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "KlineTrainerPresignReadOnly",
      "Effect": "Allow",
      "Action": ["s3:GetObject"],
      "Resource": ["arn:aws:s3:::YOUR_PRIVATE_BUCKET/prod/training-sets/*"]
    }
  ]
}
```

### 2.2 预签名 URL 安全警告与零热路径 `HeadObject` 披露

- **可转发、不可撤销的临时 Bearer 凭证（Transferable & Irrevocable Warning）**：预签名 URL 一旦签发并返回客户端，任何持有该 URL 的转发方在有效期内均可直接向对象存储下载对应 `.zip`，**后端在签发后无法主动撤销或对对象存储上的 GET 请求二次鉴权**。因此：
  - 将 `S3_PRESIGN_TTL_SECONDS` 控制在合理短窗口（默认 `300` 秒，合法区间 `30..900`）；单次签发有效时间同时受当前租约剩余时间硬截断：`effective_ttl = min(S3_PRESIGN_TTL_SECONDS, floor(lease_expires_at - now))`。
  - 严禁在服务端日志、客户端崩溃上报或监控中打印包含 `X-Amz-Signature` / `X-Amz-Credential` / `X-Amz-Security-Token` 的完整预签名 URL。
  - 客户端一旦调用 `POST /training-set/{id}/confirm` 将租约转为 `sent`，后续对 `/download` 的请求一律固定返回 `409 {"error": "lease_expired"}`，彻底阻断无限续签。
- **热路径零 `HeadObject` 声明（Zero Hot-Path `HeadObject` Disclosure）**：
  - `S3CompatibleStorageProvider.resolve_download()` 在签发预签名 URL 时**完全本地执行 SigV4 签名，不向对象存储发起 `HeadObject` 或 `ListObjects` 网络请求**（既消除额外 RTT 延迟，也保证仅持 `s3:GetObject` 最小权限即可正常工作）。
  - 同理，`GET /readyz` 仅校验证书/端点/桶/凭据配置形态并诚实返回 `"storage": "s3_configured"`，**不作为远端对象存储网络可达性或对象存在性的实时探针**。

---

## 3. 离线发布顺序（Object-First → Catalog-Second）与缺包对账 Runbook

### 3.1 强制两阶段离线发布顺序

向 `STORAGE_BACKEND=s3` 环境导入新训练组时，**严禁先写数据库再补传对象**（否则已抽题用户拿到 `307` 后会从 S3 收到 `404 NoSuchKey`）：

1. **Object-First（先传对象并核验）**：
   - 本地完成 `.zip` 生成与 v3 / CRC32 / SHA-256 校验；
   - 使用独立离线管理员/发布凭证上传至私有桶目标键 `<S3_KEY_PREFIX><file_path>`；
   - 核验远端对象已存在且 `ContentLength` / 校验和与导出清单逐字节一致。
2. **Catalog-Second（后写数据库目录）**：
   - 确认 S3 对象就绪后，再向 `public.training_sets` 插入/导入对应目录行。

### 3.2 缺包（`404 NoSuchKey` / `403 AccessDenied`）失败处理与目录对账 Runbook

- **运行期表现**：若因人工误删桶对象导致 DB 目录存在而 S3 缺失对应 Key，客户端在跟随 `307`（或请求 `mode=json` 中的 `download_url`）向 S3 拉包时会收到 `404 NoSuchKey`（或在 AWS S3 上因按 §2.1 省略 `s3:ListBucket` 而返回 `403 AccessDenied`）且不会调用 `/confirm`；该租约将在到期后由 `scheduler`（`SCHEDULER_MODE=reclaim_only`）自动回收。
- **离线对账与清理步骤**（使用具备 `s3:ListBucket`〔桶级，建议配合 `s3:prefix` 条件〕+ `s3:GetObject`〔对象前缀级；在 AWS S3 IAM 中 `s3:GetObject` 同时覆盖 `GET` 与 `HEAD` / `HeadObject` API 操作；若缺少 `s3:ListBucket`，对不存在对象的 `HeadObject` 会返回 `403` 而非 `404`〕的**离线运维凭证**，非 API 只读 Key）：
  > **模式选择与切库门禁要求**：`AUDIT_MODE` 默认为 `"checksum"`，**路径 A / 路径 B 切换门禁必须使用 `AUDIT_MODE=checksum`**（本地源 `.zip` 可用时必须同时传入 `SOURCE_ZIP_DIR`，同时校验远端对象存在性、非空字节数、CRC32 与数据库 `content_hash` 一致性，以及与本地源 `.zip` 的精确字节数与 SHA-256 一致性）；`AUDIT_MODE=head` 仅用于日常快速存在性巡检（仅调用 `HeadObject` 校验存在与 `ContentLength > 0`），不得替代切库完整性门禁。因模板内置 `db` 服务仅位于 `internal` 网络且零宿主端口暴露，宿主机脚本**禁止**尝试直连 PostgreSQL 网络端口，必须先通过 `compose exec -T` 导出目录清单再在宿主机执行离线对账。
  1. 从模板内置 `db` 容器内以原子暂存文件 + `REPEATABLE READ READ ONLY` 快照事务导出所有有效目录行（`id|file_path|content_hash`）及 `END_OF_CATALOG|<count>` 完整性尾标到宿主机文件 `CATALOG_FILE`（需已加载 `backend/.env` 中的 `POSTGRES_USER` 与 `POSTGRES_DB`）：
     ```bash
     unset CATALOG_DIR CATALOG_FILE
     CATALOG_DIR="$(mktemp -d)" \
       && [ -n "$CATALOG_DIR" ] && [ -d "$CATALOG_DIR" ] \
       && trap '[ -n "${CATALOG_DIR:-}" ] && rm -rf -- "$CATALOG_DIR"' EXIT \
       && docker compose -f backend/docker-compose.prod.yml exec -T -e PGOPTIONS="-c search_path=public" db \
         psql -q -U "$POSTGRES_USER" -d "$POSTGRES_DB" -v ON_ERROR_STOP=1 -AtF '|' \
         -c "BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY;" \
         -c "SELECT id, file_path, content_hash FROM public.training_sets ORDER BY id;" \
         -c "SELECT 'END_OF_CATALOG', count(*) FROM public.training_sets;" \
         -c "COMMIT;" > "$CATALOG_DIR/catalog.tmp" \
       && mv -f -- "$CATALOG_DIR/catalog.tmp" "$CATALOG_DIR/catalog.tsv" \
       && CATALOG_FILE="$CATALOG_DIR/catalog.tsv"
     ```
  2. 在宿主机运行只读 S3 对账脚本读取 `CATALOG_FILE`（纯 `boto3` + Python 标准库，零 `asyncpg` 且零宿主机 DB 网络连接；严格校验 `END_OF_CATALOG|<count>` 完整性尾标防截断、`id`、`validate_relative_file_path`、`content_hash` 与 `_normalize_key_prefix` 语义，空目录立即 fail-closed；遇到 `403`、`5xx`、传输或未知异常立即中止，绝不混入 `MISSING_OBJECTS`）：

     > **离线对账凭据单独导出说明**：`backend/.env` 与 [`backend/.env.example`](./.env.example) 仅保存运行期最小权限（仅 `s3:GetObject`）的 API 凭据 `S3_ACCESS_KEY_ID` / `S3_SECRET_ACCESS_KEY`，**不包含**离线审计/管理密钥。运行下方脚本前，运维人员**必须**先在当前 Shell 中单独导出具备桶级 `s3:ListBucket` 与对象级 `s3:GetObject`（覆盖 `GET` / `HEAD`）权限的离线对账凭据：
     > ```bash
     > export ADMIN_S3_ACCESS_KEY_ID="<offline-audit-access-key>"
     > export ADMIN_S3_SECRET_ACCESS_KEY="<offline-audit-secret-key>"
     > ```

     ```bash
     # 切库门禁必须使用 AUDIT_MODE=checksum（有本地源 .zip 时同时传入 SOURCE_ZIP_DIR=/path/to/training-sets）
     CATALOG_FILE="${CATALOG_FILE:?CATALOG_FILE unset: run Step 1 catalog export successfully first}" \
       AUDIT_MODE="${AUDIT_MODE:-checksum}" SOURCE_ZIP_DIR="${SOURCE_ZIP_DIR:-}" python3 -c '
     import boto3, hashlib, os, re, zlib
     from pathlib import Path
     from botocore.config import Config
     from botocore.exceptions import BotoCoreError, ClientError

     REL_FILE_RE = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]*\.zip", re.ASCII)
     CRC32_HEX_RE = re.compile(r"[0-9a-f]{8}", re.ASCII)

     def normalize_key_prefix(raw: str) -> str:
         if "\x00" in raw or "\\" in raw:
             raise SystemExit(f"INVALID S3_KEY_PREFIX: {raw!r}")
         parts = [p for p in raw.strip("/").split("/") if p]
         if any(p in (".", "..") for p in parts):
             raise SystemExit(f"INVALID S3_KEY_PREFIX: {raw!r}")
         return ("/".join(parts) + "/") if parts else ""

     def validate_relative_file_path(fp: str) -> str:
         if not isinstance(fp, str) or not (1 <= len(fp) <= 255) or ".." in fp or REL_FILE_RE.fullmatch(fp) is None:
             raise SystemExit(f"INVALID file_path in catalog: {fp!r}")
         return fp

     def validate_crc32_hex(val: str) -> str:
         if not isinstance(val, str) or CRC32_HEX_RE.fullmatch(val) is None:
             raise SystemExit(f"INVALID content_hash in catalog: {val!r}")
         return val

     def load_catalog(path: Path) -> list[tuple[int, str, str]]:
         if not path.is_file():
             raise SystemExit(f"INVALID CATALOG_FILE: {path}")
         lines = [ln for ln in path.read_text(encoding="utf-8").splitlines() if ln.strip()]
         if not lines or not lines[-1].startswith("END_OF_CATALOG|"):
             raise SystemExit(f"TRUNCATED_CATALOG: missing END_OF_CATALOG footer in {path}")
         footer_parts = lines[-1].split("|")
         if len(footer_parts) != 2:
             raise SystemExit(f"TRUNCATED_CATALOG: invalid END_OF_CATALOG footer in {path}")
         marker, expected_count_str = footer_parts
         if marker != "END_OF_CATALOG" or not expected_count_str.isascii() or not expected_count_str.isdigit():
             raise SystemExit(f"TRUNCATED_CATALOG: invalid END_OF_CATALOG footer in {path}")
         expected_count = int(expected_count_str, 10)
         data_lines = lines[:-1]
         for ln in data_lines:
             if ln.startswith("END_OF_CATALOG|"):
                 raise SystemExit(f"TRUNCATED_CATALOG: unexpected END_OF_CATALOG marker before EOF in {path}")
         if len(data_lines) != expected_count:
             raise SystemExit(
                 f"TRUNCATED_CATALOG: expected {expected_count} rows before footer, got {len(data_lines)}"
             )
         if expected_count == 0 or not data_lines:
             raise SystemExit("EMPTY_CATALOG: public.training_sets has 0 rows; run §3.2 audit after Catalog-Second import")
         rows: list[tuple[int, str, str]] = []
         for ln in data_lines:
             parts = ln.split("|")
             if len(parts) != 3:
                 raise SystemExit(f"MALFORMED_CATALOG_LINE: {ln!r}")
             raw_id, raw_fp, raw_hash = parts
             if not raw_id.isascii() or not raw_id.isdigit():
                 raise SystemExit(f"INVALID catalog id: {raw_id!r}")
             row_id = int(raw_id, 10)
             if row_id <= 0:
                 raise SystemExit(f"INVALID catalog id (must be > 0): {row_id!r}")
             rows.append((row_id, validate_relative_file_path(raw_fp), validate_crc32_hex(raw_hash)))
         return rows

     def hash_local_file(src_path: Path) -> tuple[int, str]:
         sha = hashlib.sha256()
         total = 0
         with src_path.open("rb") as fh:
             while True:
                 chunk = fh.read(65536)
                 if not chunk:
                     break
                 sha.update(chunk)
                 total += len(chunk)
         return total, sha.hexdigest()

     def audit() -> None:
         audit_mode = os.environ.get("AUDIT_MODE", "checksum").strip().lower()
         if audit_mode not in ("checksum", "head"):
             raise SystemExit(f"INVALID AUDIT_MODE: {audit_mode!r} (expected checksum or head)")

         source_dir_raw = os.environ.get("SOURCE_ZIP_DIR", "").strip()
         source_dir: Path | None = None
         if audit_mode == "checksum" and source_dir_raw:
             source_dir = Path(source_dir_raw)
             if not source_dir.is_dir():
                 raise SystemExit(f"INVALID SOURCE_ZIP_DIR: {source_dir}")

         catalog_file_raw = os.environ.get("CATALOG_FILE", "").strip()
         if not catalog_file_raw:
             raise SystemExit("INVALID CATALOG_FILE: empty or unset")
         rows = load_catalog(Path(catalog_file_raw))
         s3 = boto3.client(
             "s3",
             endpoint_url=os.environ["S3_ENDPOINT_URL"],
             region_name=os.environ.get("S3_REGION", "us-east-1"),
             aws_access_key_id=os.environ["ADMIN_S3_ACCESS_KEY_ID"],
             aws_secret_access_key=os.environ["ADMIN_S3_SECRET_ACCESS_KEY"],
             config=Config(
                 signature_version="s3v4",
                 s3={"addressing_style": os.environ.get("S3_ADDRESSING_STYLE", "path")},
                 request_checksum_calculation="when_required",
                 response_checksum_validation="when_required",
             ),
         )
         prefix = normalize_key_prefix(os.environ.get("S3_KEY_PREFIX", ""))
         bucket = os.environ["S3_BUCKET"]
         missing: list[tuple[int, str]] = []
         mismatches: list[tuple[int, str, str]] = []

         for row_id, fp, want_crc32 in rows:
             key = f"{prefix}{fp}"
             if audit_mode == "head":
                 try:
                     head = s3.head_object(Bucket=bucket, Key=key)
                 except ClientError as exc:
                     status = exc.response.get("ResponseMetadata", {}).get("HTTPStatusCode")
                     code = str(exc.response.get("Error", {}).get("Code", ""))
                     if status == 404 or code in ("404", "NoSuchKey", "NotFound"):
                         missing.append((row_id, key))
                         continue
                     raise SystemExit(f"AUDIT ABORTED id={row_id} key={key}: status={status} code={code}") from exc
                 except (BotoCoreError, Exception) as exc:
                     raise SystemExit(f"AUDIT ABORTED id={row_id} key={key}: {type(exc).__name__}: {exc}") from exc
                 content_len = int(head.get("ContentLength") or 0)
                 if content_len <= 0:
                     mismatches.append((row_id, key, f"empty_object:content_length={content_len}"))
                 continue

             try:
                 resp = s3.get_object(Bucket=bucket, Key=key)
                 body = resp["Body"]
                 crc = 0
                 sha = hashlib.sha256()
                 total_bytes = 0
                 try:
                     if hasattr(body, "iter_chunks"):
                         for chunk in body.iter_chunks(chunk_size=65536):
                             if not chunk:
                                 continue
                             crc = zlib.crc32(chunk, crc)
                             sha.update(chunk)
                             total_bytes += len(chunk)
                     else:
                         while True:
                             chunk = body.read(65536)
                             if not chunk:
                                 break
                             crc = zlib.crc32(chunk, crc)
                             sha.update(chunk)
                             total_bytes += len(chunk)
                 finally:
                     if hasattr(body, "close"):
                         body.close()
             except ClientError as exc:
                 status = exc.response.get("ResponseMetadata", {}).get("HTTPStatusCode")
                 code = str(exc.response.get("Error", {}).get("Code", ""))
                 if status == 404 or code in ("404", "NoSuchKey", "NotFound"):
                     missing.append((row_id, key))
                     continue
                 raise SystemExit(f"AUDIT ABORTED id={row_id} key={key}: status={status} code={code}") from exc
             except (BotoCoreError, Exception) as exc:
                 raise SystemExit(f"AUDIT ABORTED id={row_id} key={key}: {type(exc).__name__}: {exc}") from exc

             got_crc32 = f"{crc & 0xffffffff:08x}"
             got_sha256 = sha.hexdigest()
             if total_bytes <= 0:
                 mismatches.append((row_id, key, f"empty_object:bytes={total_bytes}"))
             if got_crc32 != want_crc32:
                 mismatches.append((row_id, key, f"crc32_mismatch:got={got_crc32}:want={want_crc32}"))
             if source_dir is not None:
                 src_path = source_dir / fp
                 if src_path.is_symlink() or not src_path.is_file():
                     mismatches.append((row_id, key, f"source_missing_or_not_regular:{src_path}"))
                 else:
                     src_bytes, src_sha256 = hash_local_file(src_path)
                     if total_bytes != src_bytes or got_sha256 != src_sha256:
                         mismatches.append(
                             (row_id, key, f"source_mismatch:s3_bytes={total_bytes}:src_bytes={src_bytes}:s3_sha256={got_sha256}:src_sha256={src_sha256}")
                         )

         print(f"AUDITED_ROWS={len(rows)}")
         print("MISSING_OBJECTS:", missing)
         print("CHECKSUM_MISMATCHES:", mismatches)
         if missing or mismatches:
             raise SystemExit(f"AUDIT FAILED: missing={len(missing)} mismatches={len(mismatches)}")

     audit()
     '
     ```
  3. 对确认已永久丢失且无法补传的孤立行，先检查 `public.user_training_sets`（受 `ON DELETE RESTRICT` 外键保护）并补传原 `.zip`（首选）或按停机维护流程清理关联租约行后再移除孤立目录行。

---

## 4. 独立运维 S3 连通性与抽样取包冒烟校验命令

由于 `/readyz` 刻意不探测远端对象存储网络可达性，上线或变更 S3 凭据后须由运维独立执行一次**预签名 + 样本拉取**冒烟验证（使用与 API 相同的只读 `S3_ACCESS_KEY_ID` / `S3_SECRET_ACCESS_KEY`，需已存在至少一条已发布测试对象 `SAMPLE_FILE_PATH`）：

```bash
python3 -c '
import os, re, urllib.request
import boto3
from botocore.config import Config

REL_FILE_RE = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]*\.zip", re.ASCII)

def normalize_key_prefix(raw: str) -> str:
    if "\x00" in raw or "\\" in raw:
        raise SystemExit(f"INVALID S3_KEY_PREFIX: {raw!r}")
    parts = [p for p in raw.strip("/").split("/") if p]
    if any(p in (".", "..") for p in parts):
        raise SystemExit(f"INVALID S3_KEY_PREFIX: {raw!r}")
    return ("/".join(parts) + "/") if parts else ""

def validate_relative_file_path(fp: str) -> str:
    if not isinstance(fp, str) or not (1 <= len(fp) <= 255) or ".." in fp or REL_FILE_RE.fullmatch(fp) is None:
        raise SystemExit(f"INVALID SAMPLE_FILE_PATH: {fp!r}")
    return fp

s3 = boto3.client(
    "s3",
    endpoint_url=os.environ["S3_ENDPOINT_URL"],
    region_name=os.environ.get("S3_REGION", "us-east-1"),
    aws_access_key_id=os.environ["S3_ACCESS_KEY_ID"],
    aws_secret_access_key=os.environ["S3_SECRET_ACCESS_KEY"],
    config=Config(
        signature_version="s3v4",
        s3={"addressing_style": os.environ.get("S3_ADDRESSING_STYLE", "path")},
        request_checksum_calculation="when_required",
        response_checksum_validation="when_required",
    ),
)
prefix = normalize_key_prefix(os.environ.get("S3_KEY_PREFIX", ""))
sample = validate_relative_file_path(os.environ["SAMPLE_FILE_PATH"])
key = f"{prefix}{sample}"
url = s3.generate_presigned_url("get_object", Params={"Bucket": os.environ["S3_BUCKET"], "Key": key}, ExpiresIn=60)
with urllib.request.urlopen(url, timeout=10) as resp:
    data = resp.read()
    print(f"SMOKE OK: status={resp.status} bytes={len(data)} key={key}")
'
```

同时验证桶未公开：直接对 `https://<endpoint>/<bucket>/<key>` 发起不带签名的 `curl -I`，必须返回 `403`（而非 `200`）。

---

## 5. 非 MinIO 公有云标准 S3v4 参数模板（待 P0-4 实测 / pending P0-4 live verification）

P0-2 仅在本地 Docker MinIO（`local-s3` profile）与 Local/NAS 模式完成实测。以下第三方对象存储均为**标准 S3v4 协议参数模板，统一标记为 `pending P0-4 live verification`（待 P0-4 实测）**：

| 云厂商 | `S3_ENDPOINT_URL`（示例） | `S3_REGION` | `S3_ADDRESSING_STYLE` | 实测状态 |
|---|---|---|---|---|
| **AWS S3** | `https://s3.ap-southeast-1.amazonaws.com` | `ap-southeast-1` | `virtual` 或 `auto` | **pending P0-4 live verification（待 P0-4 实测）** |
| **阿里云 OSS** | `https://oss-cn-hangzhou.aliyuncs.com` | `oss-cn-hangzhou` | `virtual` | **pending P0-4 live verification（待 P0-4 实测）** |
| **腾讯云 COS** | `https://cos.ap-shanghai.myqcloud.com` | `ap-shanghai` | `virtual` | **pending P0-4 live verification（待 P0-4 实测）** |
| **Cloudflare R2** | `https://<ACCOUNT_ID>.r2.cloudflarestorage.com` | `auto` | `path` 或 `auto` | **pending P0-4 live verification（待 P0-4 实测）** |

> 注意：`docker-compose.prod.yml` 硬编码 `AUTH_MODE=strict` 与 `S3_ALLOW_INSECURE_HTTP=false`，因此所有非环回 `S3_ENDPOINT_URL` 必须使用 `https://`。

---

## 6. 限流边界、Caddy 代理与单 Worker 扩展限制

- **Caddy 边缘防伪造**：[`backend/Caddyfile`](./Caddyfile) 显式配置空 `trusted_proxies static`、在边缘用 `{remote_host}` 覆写 `X-Forwarded-For` 并删除 `X-Real-IP`；`api` 仅将 `docker-compose.prod.yml` 的内部网络子网 `172.30.240.0/24` 写入 `RATE_LIMIT_TRUSTED_PROXIES`。
- **单进程内存限流扩展边界（Single-Worker Rate-Limit Scaling Boundary）**：
  - 当前 `BoundedSlidingWindowRateLimiter` 为**单进程内存状态**（配 `MAX_RATE_LIMIT_BUCKETS` 上限与共享溢出桶防 OOM/驱逐）。
  - 因此 `docker-compose.prod.yml` 强制以 `--workers 1` 运行 `uvicorn`。**禁止在未外置限流状态前简单调高 `--workers > 1` 或水平扩容多实例**——否则有效限流阈值会按进程/副本数成倍放大且状态互不共享。多副本扩展时须在网关层（或后续引入共享状态存储）统一限流。

---

## 7. 云端首装（路径 A）与升级/NAS 停机切流核对清单（路径 B）

本手册对齐基线 **`0011_sync_state_stream`（`CONTRACT_VERSION = "1.24"`、OpenAPI `1.9`、17 张持久化应用表 + 5 个序列〔含 `0009..0011` 新增 3 个序列〕、HEAD `P6b` `332/332 PASS`）**。若源库曾自定义过 `DEFAULT_TENANT_ID`，迁移全程的 `kline.legacy_tenant` **必须与之一致**。无论是全新云端首装还是存量升级/从 NAS 迁移，**必须在打开 `caddy` 暴露 80/443 前**完成目标库校验、`332/332` `P6b` 门禁、对象存储对账及 `api` + `scheduler` 闭环就绪检查。

### 7.0 密钥生成、隔离规范与三阶段闭环启动协议

1. **密钥生成与严禁复用规范（适用于路径 A，且特别区分路径 B 带 `0009+` 存量密文源）**：
   - **JWT 密钥**：`AUTH_JWT_SECRET="$(openssl rand -hex 32)"`（UTF-8 >= 32 字节；严禁沿用测试占位符）。
   - **独立 Sign in with Apple 密钥环（严禁与 `AUTH_JWT_SECRET` 复用）**：
     - 生成多版本 `<kid>:<secret>` 键串（推荐 `openssl rand -base64 32`，即 `kid1:b64:<base64>,kid2:b64:<base64>`），设定 `APPLE_TOKEN_ENCRYPTION_ACTIVE_KEY_ID="kid1"`。
     - **⚠️ `0009+` 存量源库强制密钥继承（路径 B）**：若源库已启用过 `0009+`（即 `public.user_identities.revocation_credentials <> '{}'::jsonb` 或 `public.apple_revocation_outbox` 非空），**必须在启动目标 `api` 与 `scheduler` 前**迁入并保留数据中引用的全部历史 `<kid>` 密钥材料（可先用原密钥完成首启与轮换，严禁仅凭全新密钥环覆盖，否则待吊销记录将因 `token_decryption_failed` 全部坠入 `dead_letter`）。
   - **Apple P-256 私钥与 `.env` 权限**：开启 `APPLE_AUTH_ENABLED=true` 时，将 P-256 PKCS8 PEM 按 `\n` 单行转义写入 `chmod 600 backend/.env` 的 `APPLE_PRIVATE_KEY_PEM`（并完整填妥 `APPLE_TEAM_ID`、`APPLE_KEY_ID`、`APPLE_ALLOWED_AUDIENCES`）。
   - **可选游标签名密钥**：如需独立于 `AUTH_JWT_SECRET` 签发同步游标，设置 `SYNC_CURSOR_HMAC_SECRET`（>= 16 字节强随机值）。

2. **三阶段闭环启动门禁（路径 A 与路径 B 共用，未全过前严禁启动 `caddy`）**：
   - **Stage 1（先起 `api`，校验内部服务、`egress` 出站 HTTPS 与 `db` 零出网）**：
     ```bash
     docker compose -f backend/docker-compose.prod.yml up -d --wait api
     docker compose -f backend/docker-compose.prod.yml exec -T api \
       python -c '
     import urllib.request
     for path in ("http://127.0.0.1:8000/healthz", "http://127.0.0.1:8000/readyz"):
         with urllib.request.urlopen(path, timeout=5) as r:
             print(path, r.status, r.read().decode("utf-8"))
     with urllib.request.urlopen("https://appleid.apple.com/auth/keys", timeout=10) as r:
         print("apple_jwks_status", r.status)
     '
     ```
     同时核验 `db` 容器仅挂于 `kline-trainer-prod_internal`（`Internal=true` 且 `gateway_mode_ipv4=isolated`）且无任何外网出站能力。
   - **Stage 2（再起 `scheduler`，保持 `caddy` 停止，严格核验容器稳定、`pg_locks` 真实持有者与出站 TLS）**：
     ```bash
     docker compose -f backend/docker-compose.prod.yml up -d scheduler
     SCHED_CTR="$(docker compose -f backend/docker-compose.prod.yml ps -q scheduler)"
     SCHED_ID_0="$(docker inspect --format '{{.Id}}' "$SCHED_CTR")"
     SCHED_START_0="$(docker inspect --format '{{.State.StartedAt}}' "$SCHED_CTR")"
     SCHED_IP="$(docker inspect --format '{{(index .NetworkSettings.Networks "kline-trainer-prod_internal").IPAddress}}' "$SCHED_CTR")"
     sleep 12
     SCHED_ID_1="$(docker inspect --format '{{.Id}}' "$SCHED_CTR")"
     SCHED_START_1="$(docker inspect --format '{{.State.StartedAt}}' "$SCHED_CTR")"
     SCHED_RUNNING="$(docker inspect --format '{{.State.Running}}' "$SCHED_CTR")"
     SCHED_RESTARTS="$(docker inspect --format '{{.RestartCount}}' "$SCHED_CTR")"
     test -n "$SCHED_IP" && [ "$SCHED_ID_0" = "$SCHED_ID_1" ] && [ "$SCHED_START_0" = "$SCHED_START_1" ] \
       && [ "$SCHED_RUNNING" = "true" ] && [ "$SCHED_RESTARTS" = "0" ]
     docker compose -f backend/docker-compose.prod.yml exec -T -e PGOPTIONS="-c search_path=public" db \
       psql -q -U "$POSTGRES_USER" -d "$POSTGRES_DB" -v ON_ERROR_STOP=1 -AtF '|' \
       -c "SELECT l.pid, host(a.client_addr), a.backend_start FROM pg_locks l JOIN pg_stat_activity a ON a.pid = l.pid WHERE a.datname = current_database() AND l.locktype = 'advisory' AND l.objsubid = 1 AND l.granted = true AND ((l.classid::bigint << 32) | (l.objid::bigint & 4294967295)) = 1110727917 AND host(a.client_addr) = '${SCHED_IP}' AND a.backend_start >= '${SCHED_START_0}'::timestamptz;"
     docker compose -f backend/docker-compose.prod.yml logs --tail=50 scheduler
     docker compose -f backend/docker-compose.prod.yml exec -T scheduler \
       python -c '
     import urllib.request
     with urllib.request.urlopen("https://appleid.apple.com/auth/keys", timeout=10) as r:
         print("scheduler_apple_jwks_status", r.status)
     '
     ```
     - 上述 `pg_locks` 查证**必须**返回恰好 1 行非空结果（使用 `host(a.client_addr)`，因 PostgreSQL 15 中 `client_addr::text` 带 `/32` 后缀而 `docker inspect` IP 为裸 IPv4），且 `RestartCount = 0`、`scheduler` 日志无配置/Schema 致命报错。若任一项不通过，**严禁启动 `caddy`**。
   - **Stage 3（最后开 `caddy` 并跑公网入口 + S3 冒烟）**：
     ```bash
     docker compose -f backend/docker-compose.prod.yml up -d caddy
     ```
     确认 `https://${CADDY_SITE_ADDRESS}/healthz` 返回 `200` 并完成第 4 节独立 S3 冒烟脚本。

---

### 路径 A（全新云端建库，`0011` / `332/332`）

1. **宿主机 Docker 引擎版本校验、生产 `.env` 预检与变量加载**：
   - 核验 Docker Engine `>= 28.0`：
     `docker version --format '{{.Server.Version}}'`
   - 填写 `POSTGRES_*`、`DATABASE_URL`、`AUTH_JWT_SECRET`（≥32 字节强随机值）、`S3_*`、`CADDY_SITE_ADDRESS` 以及所需 `0008..0011`（`AUTH_*`、`APPLE_*`、`SYNC_*`）参数，执行 `chmod 600 backend/.env`。
   - 执行 `docker compose -f backend/docker-compose.prod.yml config --quiet` 确认无缺失/报错（`AUTH_MODE` 自动锁定为 `strict`，`SCHEDULER_MODE` 自动锁定为 `reclaim_only`）。
   - 加载 `.env` 并确认 `POSTGRES_USER`、`POSTGRES_DB` 非空：
     ```bash
     set -a && source backend/.env && set +a
     test -n "${POSTGRES_USER:-}" && test -n "${POSTGRES_DB:-}"
     ```
2. **启动目标 `db`、校验隔离网桥并初始化 `0011` Schema**：
   ```bash
   docker compose -f backend/docker-compose.prod.yml up -d --wait db
   docker network inspect kline-trainer-prod_internal --format '{{.Internal}} {{index .Options "com.docker.network.bridge.gateway_mode_ipv4"}}'
   docker compose -f backend/docker-compose.prod.yml exec -T db psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -v ON_ERROR_STOP=1 < backend/sql/schema.sql
   ```
   确认 `network inspect` 严格输出 `true isolated`。
3. **独立会话执行 HEAD `P6b` 结构门禁（确认共计 `332` 项：`332/332` 全部吻合）**：
   ```bash
   docker compose -f backend/docker-compose.prod.yml exec -T -e PGOPTIONS="-c search_path=public" db psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -v ON_ERROR_STOP=1 < docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql
   ```
   确认退出码为 `0` 且输出实际哨兵文字：`NOTICE:  P6b GATE PASS: 165 列 + 119 约束（含主键/外键）+ 48 索引，逐条吻合且无多余项`（总计 `332/332` 全部吻合）。
4. **Object-First 上传与导入前清单核验**：上传待发布 `.zip` 至私有桶 `<S3_KEY_PREFIX><file_path>`，并针对**待导入清单中的每个对象键**核验对象存在性、`ContentLength` 与校验和（严禁在空表状态执行第 3.2 节脚本替代导入前核验）。
5. **Catalog-Second 导入目录并执行 §3.2 落库后全量对账**：向 `public.training_sets` 导入目录行后，先从内置 `db` 容器以原子暂存文件 + `REPEATABLE READ READ ONLY` 快照事务导出目录清单到 `CATALOG_FILE`：
   ```bash
   unset CATALOG_DIR CATALOG_FILE
   CATALOG_DIR="$(mktemp -d)" \
     && [ -n "$CATALOG_DIR" ] && [ -d "$CATALOG_DIR" ] \
     && trap '[ -n "${CATALOG_DIR:-}" ] && rm -rf -- "$CATALOG_DIR"' EXIT \
     && docker compose -f backend/docker-compose.prod.yml exec -T -e PGOPTIONS="-c search_path=public" db \
       psql -q -U "$POSTGRES_USER" -d "$POSTGRES_DB" -v ON_ERROR_STOP=1 -AtF '|' \
       -c "BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY;" \
       -c "SELECT id, file_path, content_hash FROM public.training_sets ORDER BY id;" \
       -c "SELECT 'END_OF_CATALOG', count(*) FROM public.training_sets;" \
       -c "COMMIT;" > "$CATALOG_DIR/catalog.tmp" \
     && mv -f -- "$CATALOG_DIR/catalog.tmp" "$CATALOG_DIR/catalog.tsv" \
     && CATALOG_FILE="$CATALOG_DIR/catalog.tsv"
   ```
   确认上述 Step 1 目录导出以退出码 `0` 完成并发布 `CATALOG_FILE` 后，再在宿主机带上 `CATALOG_FILE="${CATALOG_FILE:?CATALOG_FILE unset: run Step 1 catalog export successfully first}" AUDIT_MODE=checksum SOURCE_ZIP_DIR=<本地源目录>` 运行第 3.2 节对账脚本（Step 2），确认已落库目录行数 `> 0`（输出 `AUDITED_ROWS=<N>`）、`MISSING_OBJECTS: []` 且 `CHECKSUM_MISMATCHES: []`。
6. **执行 §7.0 三阶段闭环启动（`api` → `scheduler` → `caddy`）并完成验收**。

---

### 路径 B（存量云端升级与静默 NAS-to-Cloud 切换，仅限内置 `db` / `pgdata_prod` 卷）

> 适用场景：**B-1 存量云端栈在线停服升级**（库内已有 `0007..0010` 数据，保卷补齐至 `0011` 并换装 `gateway_mode_ipv4=isolated` 网桥）与 **B-2 旧 NAS 停服切云端**（冷建全新 `pgdata_prod` / `POSTGRES_DB` 后导入经校验的 NAS 备份与 `.zip`）。两路严格按以下 7 步有序执行：

1. **Step 1 — 配置安全绑定校验、`minio` 状态捕获与停服静默**：
   - 验证 Docker Engine `>= 28.0`；加载 `.env` 并绑定 `LEGACY_TENANT`：
     ```bash
     set -a && source backend/.env && set +a
     test -n "${POSTGRES_USER:-}" && test -n "${POSTGRES_DB:-}"
     LEGACY_TENANT="${DEFAULT_TENANT_ID:-anonymous_default}"
     ```
   - 先执行 `docker compose -f backend/docker-compose.prod.yml config --quiet`，再将 rendered `--format json` 直接管道给 inline 校验器（**禁止把含密码的 JSON 或 DSN 回显至终端或日志**），核验 `name == "kline-trainer-prod"`、`pgdata_prod` 挂载、`gateway_mode_ipv4 == "isolated"`，且 `api` 与 `scheduler` 的 `DATABASE_URL` **均严格指向内置 `host == "db"`、`port == 5432`、目标库 `POSTGRES_DB` 与用户 `POSTGRES_USER`**（若指向外部主机或库名/用户名不匹配立即中止）：
     ```bash
     docker compose -f backend/docker-compose.prod.yml config --format json 2>/dev/null | python3 -c '
     import json, sys, urllib.parse
     cfg = json.load(sys.stdin)
     if cfg.get("name") != "kline-trainer-prod":
         raise SystemExit("bad compose project name")
     internal = (cfg.get("networks") or {}).get("internal") or {}
     opts = internal.get("driver_opts") or {}
     if not internal.get("internal") or opts.get("com.docker.network.bridge.gateway_mode_ipv4") != "isolated":
         raise SystemExit("internal network lacks internal=true + gateway_mode_ipv4=isolated")
     svcs = cfg.get("services") or {}
     db_env = (svcs.get("db") or {}).get("environment") or {}
     pg_db, pg_user = db_env.get("POSTGRES_DB"), db_env.get("POSTGRES_USER")
     if not pg_db or not pg_user:
         raise SystemExit("missing POSTGRES_DB or POSTGRES_USER")
     for sname in ("api", "scheduler"):
         dsn = ((svcs.get(sname) or {}).get("environment") or {}).get("DATABASE_URL", "")
         u = urllib.parse.urlsplit(dsn)
         port = u.port if u.port is not None else 5432
         path_db = u.path[1:] if u.path.startswith("/") else u.path
         if u.hostname != "db" or port != 5432 or path_db != pg_db or u.username != pg_user:
             raise SystemExit(f"{sname} DATABASE_URL does not bind to built-in db:5432/{pg_db}")
     print("COMPOSE_BINDING_OK")
     '
     ```
   - **停服前先记录 `local-s3` `minio` 先前状态**（`MINIO_WAS_ACTIVE=1` 若正在运行，否则 `0`），随后停掉全部业务写入方与入口并校核退出码与运行清单：
     ```bash
     MINIO_WAS_ACTIVE=0
     if [ -n "$(docker compose --profile local-s3 -f backend/docker-compose.prod.yml ps -q --status running minio)" ]; then
       MINIO_WAS_ACTIVE=1
     fi
     docker compose --profile local-s3 -f backend/docker-compose.prod.yml stop caddy api scheduler minio
     test $? -eq 0
     test -z "$(docker compose --profile local-s3 -f backend/docker-compose.prod.yml ps -q --status running caddy api scheduler minio)"
     ```
2. **Step 2A — 旧网桥在线安全替换（若现存 `kline-trainer-prod_internal` 未开启 `gateway_mode_ipv4=isolated`）**：
   - 若旧 `kline-trainer-prod_internal` 已存在但 `Options["com.docker.network.bridge.gateway_mode_ipv4"] != "isolated"`：
     1. 枚举挂载在 `kline-trainer-prod_internal` 的全部容器（含 `minio`），检查标签 `com.docker.compose.project == "kline-trainer-prod"`；**若存在任何未知外部容器，立即 fail-closed 中止**；
     2. 仅停止并移除已知项目容器（`docker compose --profile local-s3 -f backend/docker-compose.prod.yml stop caddy api scheduler db minio && docker compose --profile local-s3 -f backend/docker-compose.prod.yml rm -f caddy api scheduler db minio`——**严禁 `down -v`，确保完整保留命名卷 `pgdata_prod`、`minio_data`、`caddy_data`、`caddy_config`**）；
     3. 移除旧网桥 `docker network rm kline-trainer-prod_internal` 并重建隔离栈：`docker compose -f backend/docker-compose.prod.yml up -d --wait db`（仅当 `MINIO_WAS_ACTIVE=1` 时再按 `--profile local-s3 up -d minio`）。
3. **Step 2B — 无条件执行 `db` 启动后硬门禁（网桥替换与非替换路径均必跑，先于任何备份或恢复）**：
   - 执行 `docker compose -f backend/docker-compose.prod.yml up -d --wait db` 后逐项核验：
     1. `db` 容器标签 `com.docker.compose.project == "kline-trainer-prod"` 且实际挂载卷为 `kline-trainer-prod_pgdata_prod`；
     2. `db` 容器 `.NetworkSettings.Networks` 仅含 `kline-trainer-prod_internal`，且该网桥 `Internal == true`、`Options["com.docker.network.bridge.gateway_mode_ipv4"] == "isolated"`；
     3. 库内执行 `SELECT current_database(), current_user;` 与 Step 1 绑定的 `POSTGRES_DB` / `POSTGRES_USER` 一致；
     4. `pg_locks` 中针对 `objid = 1110727917`（`0x42345CED`）的已授锁数量 `= 0`；
     5. `pg_stat_activity` 中除当前查询会话外，`datname = current_database()` 的其余连接数 `= 0`。
4. **Step 3 — 备份前源库阶段定性、`-Fc` 备份核验与 NAS-to-Cloud 原生 `template0` 纯净检核 / 正规建表 + `--data-only` 换名切换**：
   - > ⚠️ **PostgreSQL 15 `pg_dump` 约束重反编译特性说明**：PostgreSQL 15 `pg_dump` 导出并重建 DDL 时，会将 15 条 `IN (...)` / `BETWEEN` CHECK 约束反编译为 `ARRAY[('...'::character varying)::text, ...]` 与展平括号，从而导致全量建表还原库在逐字比对 `pg_get_constraintdef()` 的 `P6b` 硬门上触发 `FAIL-definition-drift`。因此路径 B 全量采用 **`pg_dump -Fc --no-owner --no-privileges`** 归档：**备份验证库 `restore_check`** 先在源库通过 `STARTING_STAGE` `P6b`，再将 `backup.dump` 还原至 `restore_check`，并与源库 `pg_dump -Fc --schema-only` 往返一次还原出的 `_schema_rt_ref`（`TEMPLATE template0`）比对规范化 **`pg_dump --schema-only --no-owner --no-privileges` 逐字节对等**（零正则启发式，用完即 `DROP DATABASE`）；**生产目标暂存库 `${POSTGRES_DB}_staging`** 则先由受控 Git 基线 SQL 正规建表并过 `P6b`，再以 **`pg_restore --data-only --single-transaction --disable-triggers --no-owner --no-privileges --exit-on-error`** 导入数据与序列值，确保切换后的主库 `pg_constraint` 文本与 HEAD `332/332 PASS` 完全吻合。
   - **情况 B-1（存量云端升级）**：先以只读阶段探针（见 NAS 手册 `RP` 章节）定性源库所处阶段（`PRE_0007` / `AT_0007` / `AT_0008` / `AT_0009` / `AT_0010` / `AT_0011`；若 `PARTIAL_OR_DRIFT` 立即中止）并运行**源阶段对应 `git show <sha>:docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql`**；通过后先在 `umask 077` 下创建 `chmod 700` 备份目录，再执行 `pg_dump -Fc --no-owner --no-privileges -f backup.dump && chmod 600 backup.dump` 并按 NAS 手册「阶段感知全量备份核验（源库 `P6b` + `pg_restore` 还原 + `_schema_rt_ref` `pg_dump --schema-only` 逐字节对等 + 内容 md5 + 序列定义/`last_value`/`is_called` + `OWNED BY`）」验收备份可恢复。
   - **情况 B-2（旧 NAS 停服切云端）**：
     1. 停止 NAS 全部写入方（Compose `api`、任何单独部署的 NAS scheduler 容器/宿主机进程、Tailscale 对外端点、以及宿主机 B2 CLI 写进程），在 NAS 上先定性 `STARTING_STAGE` 并通过对应阶段 `P6b`，在 `umask 077` 创建的 `chmod 700` 目录下导 `pg_dump -Fc --no-owner --no-privileges -f nas-backup.dump && chmod 600 nas-backup.dump` 并完成阶段感知备份核验（含 `_schema_rt_ref` `pg_dump --schema-only` 对等）；**对于含 `0009+` 数据的源库，必须在启动目标端 `api` / `scheduler` 之前核对 `public.user_identities.revocation_credentials` 与 `public.apple_revocation_outbox` 引用的全部 `<kid>`，确保目标端 `APPLE_TOKEN_ENCRYPTION_KEYS` 完整包含每一枚被引用 `<kid>` 的原始密钥材料**；
     2. 在云端 `db` 上校验目标库 `POSTGRES_DB` 为**绝对纯净 `template0` 态且零大对象**并显式定义需保留/映射的库级元数据（先查 `SELECT count(*) FROM pg_largeobject_metadata;` 必须为 `0`；建临时对照库 `CREATE DATABASE _pristine_template0 TEMPLATE template0;` 并比对双方去掉注释/空行后的 `pg_dump --schema-only --no-owner --no-privileges` 必须逐字节相等；从 NAS 源库记录非默认库级配置 `pg_db_role_setting` 并按 NAS 源角色 → 云端 `"$POSTGRES_USER"` 显式映射，同时从云端目标 `POSTGRES_DB` 记录目标端所需的 `pg_db_role_setting` 与 `pg_database.datacl`）；
     3. 新建隔离暂存库 `CREATE DATABASE "${POSTGRES_DB}_staging" OWNER "$POSTGRES_USER" TEMPLATE template0;`，先以 `<starting_sha>` 受控 Git 迁移基线 SQL（`git show <starting_sha>:backend/sql/schema.sql`）正规初始化 `${POSTGRES_DB}_staging` 并通过 `STARTING_STAGE` 对应 `P6b`，再在单一事务内仅导入数据与序列状态（`pg_restore --data-only --single-transaction --disable-triggers --no-owner --no-privileges --exit-on-error -d "${POSTGRES_DB}_staging" nas-backup.dump`），确认任何恢复错误自动整事务回滚；按第 2 步映射规则把目标 ACL/GUC 应用至 `${POSTGRES_DB}_staging`，随后在 `${POSTGRES_DB}_staging` 上**同时核验通过**：(1) `STARTING_STAGE` 对应 `P6b`、(2) 表内容 md5 与序列定义/`last_value`/`is_called`/`OWNED BY`、(3) `pg_db_role_setting` 与 `pg_database.datacl` 元数据逐项对等；
     4. 从维护库 `postgres` 执行**单事务隔离库换名切换**：
        ```sql
        BEGIN;
        ALTER DATABASE kline_trainer RENAME TO kline_trainer_old_<opid>;
        ALTER DATABASE kline_trainer_staging RENAME TO kline_trainer;
        COMMIT;
        ```
        > **提交后、清理前中断恢复规则（幂等可重入）**：若事务提交后在清理辅助库前进程中断（即使 `_pristine_template0` 或 `${POSTGRES_DB}_old_<opid>` 已被部分删掉），重启后先核验 `${POSTGRES_DB}` 上 `STARTING_STAGE` 对应 `P6b` 与 `pg_db_role_setting` / `pg_database.datacl` 元数据对等全部通过，再执行下步 `IF EXISTS` 幂等清理。
     5. **必须**在切换后的主库 `${POSTGRES_DB}` 上再次核验 `STARTING_STAGE` `P6b` 及 `pg_db_role_setting` / `pg_database.datacl` 对等全部 PASS 后，方可执行幂等清理 **`DROP DATABASE IF EXISTS "${POSTGRES_DB}_old_<opid>"; DROP DATABASE IF EXISTS _pristine_template0;`**；随后上传全部 NAS `.zip` 训练包至私有 S3 桶 `<S3_KEY_PREFIX><file_path>`。
5. **Step 4 — 按基线顺序补齐未施迁移（Pending-Only）与 `332/332` HEAD `P6b` 门禁**：
   - **仅当 Step 3 判定起始基线为 `PRE_0007`（即 `0006`）时**，才执行 `0007` 迁移与单租户/0 行核验：
     ```bash
     docker compose -f backend/docker-compose.prod.yml exec -T -e PGOPTIONS="-c search_path=public -c kline.legacy_tenant=${LEGACY_TENANT}" db psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -v ON_ERROR_STOP=1 < backend/sql/migrations/0007_multi_tenant_user_training_sets/forward.sql
     docker compose -f backend/docker-compose.prod.yml exec -T -e PGOPTIONS="-c search_path=public" db psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -v ON_ERROR_STOP=1 -c "SELECT DISTINCT user_id FROM public.user_training_sets ORDER BY user_id;"
     ```
     确认此时 `SELECT DISTINCT user_id` 仅输出 **0 行（全 `unsent` 时正常）** 或 **仅 `${LEGACY_TENANT}` 一行**（存量 `0007+` 多租户云端库跳过敏感单行校验）。
   - 随后自当前基线起按严格顺序补齐其余未施迁移：`0008_auth_core/forward.sql` → `0009_apple_auth_and_outbox/forward.sql` → `0010_sync_settled_stream/forward.sql` → `0011_sync_state_stream/forward.sql`；
   - 在独立会话执行 HEAD `P6b` 结构门禁并确认 **`332/332 PASS`**（`165 列 + 119 约束（含主键/外键）+ 48 索引`）：
     ```bash
     docker compose -f backend/docker-compose.prod.yml exec -T -e PGOPTIONS="-c search_path=public" db psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -v ON_ERROR_STOP=1 < docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql
     ```
6. **Step 5 — Catalog/S3 `AUDIT_MODE=checksum` 全量对账**：从内置 `db` 容器以原子暂存文件 + `REPEATABLE READ READ ONLY` 快照事务导出目录清单到 `CATALOG_FILE`：
   ```bash
   unset CATALOG_DIR CATALOG_FILE
   CATALOG_DIR="$(mktemp -d)" \
     && [ -n "$CATALOG_DIR" ] && [ -d "$CATALOG_DIR" ] \
     && trap '[ -n "${CATALOG_DIR:-}" ] && rm -rf -- "$CATALOG_DIR"' EXIT \
     && docker compose -f backend/docker-compose.prod.yml exec -T -e PGOPTIONS="-c search_path=public" db \
       psql -q -U "$POSTGRES_USER" -d "$POSTGRES_DB" -v ON_ERROR_STOP=1 -AtF '|' \
       -c "BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY;" \
       -c "SELECT id, file_path, content_hash FROM public.training_sets ORDER BY id;" \
       -c "SELECT 'END_OF_CATALOG', count(*) FROM public.training_sets;" \
       -c "COMMIT;" > "$CATALOG_DIR/catalog.tmp" \
     && mv -f -- "$CATALOG_DIR/catalog.tmp" "$CATALOG_DIR/catalog.tsv" \
     && CATALOG_FILE="$CATALOG_DIR/catalog.tsv"
   ```
   确认上述 Step 1 目录导出以退出码 `0` 完成并发布 `CATALOG_FILE` 后，再在宿主机带上 `CATALOG_FILE="${CATALOG_FILE:?CATALOG_FILE unset: run Step 1 catalog export successfully first}" AUDIT_MODE=checksum SOURCE_ZIP_DIR=<本地导出的 training-sets 目录>` 运行第 3.2 节对账脚本（Step 2），确认输出 `AUDITED_ROWS=<N>`（`> 0`）、`MISSING_OBJECTS: []` 且 `CHECKSUM_MISMATCHES: []`。
7. **Step 6 — 执行 §7.0 三阶段闭环启动（`api` → `scheduler` → `caddy`）并验收**：
   - **客户端兼容性提示**：旧版无登录 iOS App（`1.19`）仅兼容内网 `legacy_compat`，切换至公网 `strict` 后须配合认证与同步客户端（`CONTRACT_VERSION = "1.24"`）接入。

> **架构拓扑范围说明**：[`backend/docker-compose.prod.yml`](./docker-compose.prod.yml) 将 `db` 隔离于 `internal: true`（`gateway_mode_ipv4: isolated`）且将 `api` / `scheduler` 显式配置为 `depends_on: db: condition: service_healthy`，因此上述路径 A / 路径 B 仅适用于内置 `db`（`pgdata_prod`）模板拓扑。若 `WP-L1` 采用外部托管 PostgreSQL（RDS / 私有 VPC 托管 DB），运维必须另行编写独立 Compose override 文件移除内置 `db` 与对应依赖，并为 `api` / `scheduler` 挂载私有 VPC 出站网络。

---

## 8. 生产全链路逆向回滚手册（`0011 → 0010 → 0009 → 0008 → 0007 → 0006`）

> ⛔ **停机窗口铁律与源码匹配警告**：HEAD（`app/main.py`）会 fail-closed 拒绝启动于低于 `0011` 的数据库之上。回滚前**必须先在宿主机构建并验证目标版本的不可变镜像，再执行任何破坏性回滚 DDL**。

### 8.1 回滚前不可变镜像验真与全栈停服备份

1. **Pre-DDL 目标版本不可变镜像准备与校验**：
   - 从受控 Git 目标基线 `<target_sha>`（见 §8.4 基线表）构建本地镜像并写入 OCI 修订标签：
     `docker build --label org.opencontainers.image.revision=<target_sha> -t kline-trainer-app:<target_sha> <clean_checkout_of_target_sha>/backend`
   - 获取并锁定不可变镜像 ID：
     `TARGET_IMAGE_ID="$(docker image inspect --format '{{.Id}}' kline-trainer-app:<target_sha>)"`
   - 核验 `docker image inspect --format '{{index .Config.Labels "org.opencontainers.image.revision"}}' "$TARGET_IMAGE_ID"` 严格等于 `<target_sha>`；准备回滚覆盖文件 `rollback-pin.override.yml`（清掉 `build:` 并禁止回源拉取，防止 Compose 静默重编 HEAD）：
     ```yaml
     services:
       api:
         build: !reset null
         image: "${TARGET_IMAGE_ID}"
         pull_policy: never
       scheduler:
         build: !reset null
         image: "${TARGET_IMAGE_ID}"
         pull_policy: never
     ```
2. **停服与回滚前备份**：
   ```bash
   docker compose -f backend/docker-compose.prod.yml stop caddy api scheduler
   test $? -eq 0
   test -z "$(docker compose -f backend/docker-compose.prod.yml ps -q --status running caddy api scheduler)"
   ```
   确认当前 `db` 阶段与对应 `P6b` 通过后，先在 `umask 077` 下创建 `chmod 700` 备份目录，执行全库 `pg_dump -Fc --no-owner --no-privileges -f rollback-pre.dump && chmod 600 rollback-pre.dump` 并完成阶段感知恢复验证（校验文件权限 `600` 后再写入记录），记录当前 `AUTH_JWT_SECRET` 的 SHA-256 指纹（用于 `0008 → 0007` 轮换证明）。

### 8.2 执行 `0009 → 0008` 前的 Outbox 排空与活跃凭据处置（双分支强制）

`app/scheduler_main.py` 在 `APPLE_AUTH_ENABLED=false` 时关闭 outbox worker，且 `auth_repo.py` **仅认领到期的 `pending_retry` 行（永远不会认领 `dead_letter`）**；`apple_outbox.py` 也**不会**主动吊销 `public.user_identities.revocation_credentials` 中尚在有效期内的账号解绑凭据。跨越 `0009 → 0008` 前必须逐项完成：

1. **只读清点待处理 obligations 与密钥 `<kid>` 覆盖**：
   ```sql
   SELECT status, count(*) FROM public.apple_revocation_outbox GROUP BY status ORDER BY status;
   SELECT count(*) FILTER (WHERE next_retry_at > now()) AS deferred_pending_retry FROM public.apple_revocation_outbox WHERE status = 'pending_retry';
   SELECT DISTINCT apple_client_id FROM public.apple_revocation_outbox ORDER BY apple_client_id;
   SELECT count(*) AS active_identity_creds FROM public.user_identities WHERE revocation_credentials <> '{}'::jsonb;
   ```
2. **有界 Outbox 排空（若需消化到期 `pending_retry`）**：
   - 使用 `>= 0009`（`649d7efc`..HEAD）的 `scheduler` 在保持 `caddy` 与 `api` 停止的情况下运行受限排空窗口（5–10 分钟），务必注入完整 `APPLE_*` 运行环境：`DATABASE_URL`、`STORAGE_BACKEND=s3`、`SCHEDULER_MODE=reclaim_only`、`APPLE_AUTH_ENABLED=true`、`APPLE_ALLOWED_AUDIENCES`（覆盖上面查出的全部 `apple_client_id`）、`APPLE_TEAM_ID`、`APPLE_KEY_ID`、`APPLE_PRIVATE_KEY_PEM`、`APPLE_TOKEN_ENCRYPTION_KEYS`（包含全部历史 `<kid>`）与合法 `APPLE_TOKEN_ENCRYPTION_ACTIVE_KEY_ID`。
3. **排空后重新强制停稳 `scheduler` 并校验零锁**：
   ```bash
   docker compose -f backend/docker-compose.prod.yml stop scheduler
   test $? -eq 0
   test -z "$(docker compose -f backend/docker-compose.prod.yml ps -q --status running scheduler)"
   ```
   并在 `db` 中核验 `pg_locks` 针对 `objid = 1110727917` 为 `0` 行。
4. **残留 `pending_retry`（含未到期 `next_retry_at > now()`）与 `dead_letter` 处置**：
   - 将全部 `status IN ('pending_retry', 'dead_letter')` 行导出至 `chmod 600` 离线安全文件（或签署书面放弃授权）。**注意**：导出不会删库内记录；只要 `apple_revocation_outbox` 仍存在任意未决行，`0009/rollback.sql` 就**必须**同时传入下述双 `PGOPTIONS` GUC。
5. **活跃 `user_identities.revocation_credentials` 独立处置（排空成功与直接丢弃两条分支均强制执行）**：
   - 二选一并落盘留证（独立于 `CONFIRM_DISCARD_UNRESOLVED_APPLE_REVOCATIONS`）：
     - **(A)** 只读导出全部 `revocation_credentials <> '{}'::jsonb` 记录至 `chmod 600` 离线文件，本地解密 `"v1:<kid>:..."` 并向 `https://appleid.apple.com/auth/revoke` 发起吊销校验；或
     - **(B)** 由运维负责人签署明确的活跃账号解绑凭据放弃授权书（知悉 `0009/rollback.sql` 将永久丢弃对应列/表）。

### 8.3 精确 PostgreSQL `PGOPTIONS` GUC 回滚指令序列（严禁 `psql -v`）

> ⚠️ `0007..0011` 回滚脚本读取的是 PostgreSQL 会话级自定义 GUC（`current_setting('kline.rollback_confirm', true)` 等），**必须**通过 `PGOPTIONS="-c ..."` 传入；仅传 `psql -v ...=YES` 无效且必然被脚本 fail-closed 拦截。

1. **`0011 → 0010`（回滚 B 路状态同步；按用户精确扣减 `sync_payload_bytes` B 路配额并保留 A 路）**：
   - 未设置 GUC 时，若 B 路三表非空或 B 路计数非零将 fail-closed 报错；确认销毁 B 路状态时执行：
     `PGOPTIONS="-c search_path=public -c kline.rollback_confirm=ALLOW_DROP_POPULATED_SYNC_STATE"` + `psql ... < backend/sql/migrations/0011_sync_state_stream/rollback.sql`
2. **`0010 → 0009`（回滚 A 路已结算同步与增量游标）**：
   - 确认销毁 A 路四表及 `users` A 路计数/水位列时执行：
     `PGOPTIONS="-c search_path=public -c kline.rollback_confirm=ALLOW_DROP_POPULATED_SYNC_SETTLED"` + `psql ... < backend/sql/migrations/0010_sync_settled_stream/rollback.sql`
   - 若降级后客户端仍可能重放本地状态，须提示客户端清理本地同步水位或重新全量拉取。
3. **`0009 → 0008`（回滚 Sign in with Apple 三表，保留邮箱+密码账号与租约）**：
   - 完成 §8.2 全部 5 步且确认 `scheduler` 已停稳后，传入对应 GUC：
     - 仅有无密码账号 / `user_identities` / challenges / `succeeded` outbox 行时：
       `PGOPTIONS="-c search_path=public -c kline.rollback_confirm=ALLOW_DROP_POPULATED_APPLE_AUTH"`
     - 若 `apple_revocation_outbox` 仍存在任意 `pending_retry` 或 `dead_letter` 行，**必须同时设置双 GUC**：
       `PGOPTIONS="-c search_path=public -c kline.rollback_confirm=ALLOW_DROP_POPULATED_APPLE_AUTH -c kline.rollback_discard_unresolved_revocations=CONFIRM_DISCARD_UNRESOLVED_APPLE_REVOCATIONS"`
     - 以上通过 `psql ... < backend/sql/migrations/0009_apple_auth_and_outbox/rollback.sql` 执行。
4. **`0008 → 0007`（回滚邮箱认证核心，清理受管 `^usr_[0-9a-f]{32}$` 租约行）**：
   - 确认销毁 `users` / `refresh_tokens` / 受管租约行时执行：
     `PGOPTIONS="-c search_path=public -c kline.rollback_confirm=ALLOW_DROP_POPULATED_AUTH_CORE"` + `psql ... < backend/sql/migrations/0008_auth_core/rollback.sql`
   - ⛔ **强制降级防护（`0008_auth_core/README.md` §3）**：因 `0007` 代码不查 `public.users` 校活，**重开入口前必须完成 `AUTH_JWT_SECRET` 轮换**（验证 `sha256(新密钥) != sha256(回滚前密钥)` 且 `>= 32` 字节；或改用显式拒绝 `^usr_[0-9a-f]{32}$` 的受修补 `P0-2` 构建）。
5. **`0007 → 0006`（回滚多租户表 `user_training_sets` 至单机 `training_sets`）**：
   - `PGOPTIONS="-c search_path=public -c kline.legacy_tenant=${LEGACY_TENANT}"` + `psql ... < backend/sql/migrations/0007_multi_tenant_user_training_sets/rollback.sql`
   - ⚠️ Fail-closed 拒滚条件：存在 `user_id <> ${LEGACY_TENANT}` 的多租户行或存在 `status = 'completed'` 终态行时，脚本将直接报错回滚。**并且 `0006` 仅适用于历史 NAS `local` 模式（`506f9c80`）；在以 S3 + `strict` 起步的云端生产栈中，`PRE_0007`（`0006`）属于关停入口的归档/恢复终态，严禁对 `0006` 启动公网 `caddy`**。

### 8.4 目标基线版本与放行前按阶段验真矩阵

每次回滚到达目标阶段 `<TARGET_STAGE>` 后，**必须**在独立会话通过对应 commit 的 `P6b`（`git show <target_sha>:docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql`）。**回滚启动全部三阶段自始至终必须持续携带 `-f rollback-pin.override.yml --no-build`**，防止 Compose 在启动后续依赖服务时将 `api` 静默重置回 HEAD 构建：
1. **Stage 1（`api`）**：`docker compose -f backend/docker-compose.prod.yml -f rollback-pin.override.yml up -d --no-build --wait api`；
2. **Stage 2（`scheduler`，如目标阶段启用，且 `caddy` 保持停止）**：`docker compose -f backend/docker-compose.prod.yml -f rollback-pin.override.yml up -d --no-build scheduler` 并过 §7.0 Stage 2 咨询锁与出网门禁；
3. **Stage 3（`caddy`）**：`docker compose -f backend/docker-compose.prod.yml -f rollback-pin.override.yml up -d --no-deps --no-build caddy`；
4. **开启入口后二次核验**：对**同时运行中的 `api` 与 `scheduler`** 复查 `.Image == "$TARGET_IMAGE_ID"` 与 OCI `revision == "<target_sha>"`（`caddy` 开启前及开启后均须成立）：

| 目标阶段 | Commit SHA | 目标 `P6b` 硬门 | 对应运行前门禁与路由冒烟（`caddy` 关闭下直检容器） |
|---|---|---|---|
| `AT_0010` | `025e4fc8` | `277/277 PASS` (`138+98+41`) | `/healthz` `200`、`/readyz` `200`、`/auth/me` `401`、`/sync/settled/pull` `401`、`GET /sync/state` **`404`**；`scheduler` Stage 2 通过后放行 `caddy` |
| `AT_0009` | `649d7efc` | `179/179 PASS` (`90+61+28`) | `/healthz` `200`、`/readyz` `200`、`/auth/me` `401`、`/sync/settled/pull` & `GET /sync/state` **`404`**；`scheduler` Stage 2 通过后放行 `caddy` |
| `AT_0008` | `a145a51e` | `116/116 PASS` (`62+35+19`) | `/healthz` `200`、`/readyz` `200`、`/auth/me` `401`、`APPLE_AUTH_ENABLED=false`、`/sync/settled/pull` & `GET /sync/state` **`404`**；`scheduler`（B4 回收器）正常后放行 `caddy` |
| `AT_0007` | `9c6069c9` | `81/81 PASS` (`46+22+13`) | 核验 `AUTH_JWT_SECRET` 已轮换（新旧 SHA-256 不同）；`APPLE_AUTH_ENABLED=false`；`/healthz` & `/readyz` `200`；受保护 `POST /training-sets/meta`（不带 `count`）：**用回滚前 `usr_<32hex>` 旧密钥 JWT 必须返回 `401`，用新密钥合法 JWT 必须返回 `422`（不占用租约）**；`/auth/me`、`/sync/settled/pull`、`GET /sync/state` 均 `404` |
| `PRE_0007` (`0006`) | `506f9c80` | `63/63 PASS` (`38+16+9`) | **云端归档/恢复终态**：严禁打开 `caddy`；仅作数据导出或重新前移升级 |

---

## 9. Apple 加密密钥轮换与 QMT Pilot Gate-1 `--reset` 要求

### 9.1 `APPLE_TOKEN_ENCRYPTION_KEYS` 零停机多 `<kid>` 轮换步骤

1. **双写准备（先扩容密钥环，不切 active key）**：保持现有 `old_kid` 不动，将新 `<new_kid>:<secret>` 追加到 `APPLE_TOKEN_ENCRYPTION_KEYS`（例如 `kid1:b64:...,kid2:b64:...`），同时更新并滚动重启 **`api` 与 `scheduler`** 两个服务，确认二者均以 `old_kid` 正常工作且能解密任意历史密钥。
2. **切换新加密槽位**：将 `APPLE_TOKEN_ENCRYPTION_ACTIVE_KEY_ID` 改为 `new_kid` 并重启 `api` 与 `scheduler`，使全部新签刷新令牌密文与新增 outbox 行落入 `v1:<new_kid>:...` 前缀。
3. **旧密钥退役硬门禁（未归零严禁移除 `old_kid`）**：
   - 在 `db` 内执行只读查验，确认两张持久化表对 `v1:<old_kid>:%` 的引用**同时严格为 `0`**：
     ```sql
     SELECT
       (SELECT count(*) FROM public.user_identities WHERE revocation_credentials::text LIKE '%v1:<old_kid>:%') AS active_old_refs,
       (SELECT count(*) FROM public.apple_revocation_outbox WHERE token_ciphertext LIKE 'v1:<old_kid>:%') AS outbox_old_refs;
     ```
   - 仅当 `active_old_refs = 0 AND outbox_old_refs = 0` 后，方可将 `old_kid` 从生产运行期 `APPLE_TOKEN_ENCRYPTION_KEYS` 移除并重启服务；同时**仍须在 `chmod 600` 离线备份保险库中保留 `old_kid`**，以支撑历史 `pg_dump` 备份恢复或 `dead_letter` 审计文件解密。

### 9.2 QMT Pilot Gate-1 `--reset` 强制要求

- 当前契约锚点为 **`CONTRACT_VERSION = "1.24"`**（[`backend/qmt_pilot_db.py`](./qmt_pilot_db.py)）与 OpenAPI `1.9`（[`backend/openapi.yaml`](./openapi.yaml)）。
- 凡部署升级涉及 `CONTRACT_VERSION` 变更或库表迁移补齐，重跑本地 QMT Pilot 门禁前**必须先通过 `qmt_pilot_db.py` 重置隔离 Pilot PG 库与源表，再做契约校验与运行 Pilot**（`python backend/qmt_pilot_db.py reset --pilot-admin-dsn "$PILOT_ADMIN_DSN" && python backend/qmt_pilot_db.py check --pilot-dsn "$PILOT_DSN"`，随后执行 `python backend/qmt_pilot.py --target ...`；注意：`qmt_pilot_db.py` 仅接受 `check` 与 `reset` 子命令，一次性隔离库亦不得残留旧契约状态）。

> **WP-A10 兼容性注记（`CONTRACT_VERSION = "1.25"`）**：WP-A10 仅在 iOS 本地 `app.sqlite` 新增 additive GRDB migration `0013_v1.25_immutable_cache_manifest`（`PRAGMA user_version = 11`），并将顶层 `CONTRACT_VERSION` 同步至 `"1.25"`；后端 PostgreSQL schema（`0011_sync_state_stream`）、OpenAPI（`1.9`）与 `P6b`（`332/332 PASS`）均保持不变。
>
> **WP-A10-VersionedLedger 兼容性注记（`CONTRACT_VERSION = "1.26"`）**：WP-A10-VersionedLedger 在 iOS 本地 `app.sqlite` 新增 additive GRDB migration `0014_v1.26_versioned_ledger`（`PRAGMA user_version = 12`）、将 Swift `M0.3` 同步至 `1.7`、并将后端 REST/OpenAPI 演进至 `1.10`（B3 `RecordPayload` 新增可选可空 `closingCash`/`writerVersion` 与精确 `v1` 折叠校验，B4 `PendingTraining`/`PendingReplay` 新增可选可空 `writerVersion` 与 `replaySessionKey`，并维持旧行 `None` 新字段选择性省略）；顶层 `CONTRACT_VERSION` 同步至 `"1.26"`，后端 PostgreSQL schema（`0011_sync_state_stream`）、`schema.sql` MD5、`P6b`（`332`）与既有云端运维步骤均保持不变。

