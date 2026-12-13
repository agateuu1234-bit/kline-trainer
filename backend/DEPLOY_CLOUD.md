# Kline Trainer 后端云部署与安全运维指南（`DEPLOY_CLOUD.md`）

> **非部署授权与零云消费声明（Non-Deployment-Authorization & Zero-Spend Notice）**
>
> 本文档以及 [`backend/docker-compose.prod.yml`](./docker-compose.prod.yml)、[`backend/Caddyfile`](./Caddyfile)、[`backend/.env.example`](./.env.example) **仅作为 P0-2 交付的架构模板与运维参考，不构成任何云主机/域名/对象存储的采购授权，也不构成真实生产环境上线操作授权**。
> 在 P0-2 阶段严禁产生任何云费用或发起真实公网部署；所有联调与验收均仅在本地 `127.0.0.1` Docker / PostgreSQL 15.12 / 本地 MinIO（`local-s3` profile）中完成。真实云上线须待 **P0-3**（账号系统与 iOS 客户端适配）与 **P0-4**（正式上线立项审批与多云厂商实测）完成后依流程执行。

---

## 1. 生产拓扑与容器编排概览

生产编排模板 [`backend/docker-compose.prod.yml`](./docker-compose.prod.yml) 采用最小暴露面设计：

- **显式项目名**：`kline-trainer-prod`（避免与本地 `kline-trainer` 或旧 `backend` 卷冲突），全部拉取型镜像（`postgres:15.12`、`caddy:2.9.1-alpine`、本地联调 `minio`）均锁定精确版本 tag 与多架构 `@sha256:` digest。
- **网络与端口隔离**：
  - `db`、`api`、`scheduler` 仅挂于 `internal` bridge 网络（显式子网 `172.30.240.0/24`），**零宿主 `ports:` 暴露**。
  - 仅 `caddy` 对宿主机暴露 `80`/`443`，将 HTTPS 流量反向代理至内部 `api:8000`。
- **Fail-Closed 运行时硬编码**：
  - `api` 硬编码 `AUTH_MODE=strict`、`LEGACY_COMPAT_ACKNOWLEDGED=false`、`ALLOW_LEGACY_GET_META=false`、`ALLOW_LEGACY_LEASELESS_DOWNLOAD=false`、`STORAGE_BACKEND=s3`、`S3_ALLOW_INSECURE_HTTP=false`、`RATE_LIMIT_ENABLED=true`；即使 `.env` 被注入降级参数，`docker compose config` 渲染结果仍保持严格锁定。
  - `AUTH_JWT_SECRET` 为必填且须 ≥ 32 字节强随机密钥（可用 `openssl rand -hex 32` 生成，禁止占位符）。
  - `scheduler` 硬编码 `STORAGE_BACKEND=s3` 与 `SCHEDULER_MODE=reclaim_only`，**不依赖 `TRAINING_SETS_DIR`**，仅定期清理过期 `reserved` 租约（S3 模式不运行自动 B2 产题）。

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
  1. 导出数据库中所有有效目录行：`SELECT id, file_path, content_hash FROM public.training_sets ORDER BY id;`
  2. 逐条核对 `<S3_KEY_PREFIX><file_path>` 是否存在于私有桶（与运行时 `validate_relative_file_path` + `_normalize_key_prefix` 语义一致；遇到 `403`、`5xx`、传输或未知异常立即中止，绝不混入 `MISSING_OBJECTS`）：
     ```bash
     python3 -c '
     import asyncio, asyncpg, boto3, os, re
     from botocore.config import Config
     from botocore.exceptions import BotoCoreError, ClientError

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
             raise SystemExit(f"INVALID file_path in catalog: {fp!r}")
         return fp

     async def audit():
         conn = await asyncpg.connect(os.environ["DATABASE_URL"])
         try:
             rows = await conn.fetch("SELECT id, file_path FROM public.training_sets ORDER BY id")
         finally:
             await conn.close()
         if not rows:
             raise SystemExit("EMPTY_CATALOG: public.training_sets has 0 rows; run §3.2 audit after Catalog-Second import")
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
         missing = []
         for r in rows:
             row_id = r["id"]
             fp = validate_relative_file_path(r["file_path"])
             key = f"{prefix}{fp}"
             try:
                 s3.head_object(Bucket=bucket, Key=key)
             except ClientError as exc:
                 status = exc.response.get("ResponseMetadata", {}).get("HTTPStatusCode")
                 code = str(exc.response.get("Error", {}).get("Code", ""))
                 if status == 404 or code in ("404", "NoSuchKey", "NotFound"):
                     missing.append((row_id, key))
                 else:
                     raise SystemExit(f"AUDIT ABORTED id={row_id} key={key}: status={status} code={code}") from exc
             except (BotoCoreError, Exception) as exc:
                 raise SystemExit(f"AUDIT ABORTED id={row_id} key={key}: {type(exc).__name__}: {exc}") from exc
         print(f"AUDITED_ROWS={len(rows)}")
         print("MISSING_OBJECTS:", missing)

     asyncio.run(audit())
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

## 7. NAS → 云端停机切换核对清单（Cutover Checklist）

P0-2 采用**无双写受控单次切换**（Single Source of Truth：`public.user_training_sets`）。若 NAS 曾自定义过 `DEFAULT_TENANT_ID`，迁移全程的 `kline.legacy_tenant` **必须与之一致**。无论是全新云端建库还是从旧 NAS 迁移，**必须在启动 `api` / `scheduler` / `caddy` 之前**完成目标数据库建库/恢复、`P6b` 81/81 结构门禁与对象存储对账：

### 路径 A（全新云端建库）

1. **准备生产 `.env`、预检渲染配置并导出环境变量**：
   - 填写 `POSTGRES_*`、`DATABASE_URL`、`AUTH_JWT_SECRET`（≥32 字节强随机值）、`S3_*`、`CADDY_SITE_ADDRESS`；
   - 执行 `docker compose -f backend/docker-compose.prod.yml config --quiet` 确认无缺失/报错（`AUTH_MODE` 将自动锁定为 `strict`）；
   - 加载 `.env` 并确认 `POSTGRES_USER`、`POSTGRES_DB` 非空：
     ```bash
     set -a && source backend/.env && set +a
     test -n "${POSTGRES_USER:-}" && test -n "${POSTGRES_DB:-}"
     ```
2. **启动目标 `db` 并初始化 Schema**：
   ```bash
   docker compose -f backend/docker-compose.prod.yml up -d --wait db
   docker compose -f backend/docker-compose.prod.yml exec -T db psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -v ON_ERROR_STOP=1 < backend/sql/schema.sql
   ```
3. **执行 `P6b` 结构门禁（确认 `81/81 PASS`）**：
   ```bash
   docker compose -f backend/docker-compose.prod.yml exec -T db psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -v ON_ERROR_STOP=1 < docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql
   ```
4. **Object-First 上传与导入前清单核验**：上传待发布 `.zip` 至私有桶 `<S3_KEY_PREFIX><file_path>`，并针对**待导入清单中的每个对象键**核验对象存在性、`ContentLength` 与校验和（严禁在空表状态执行第 3.2 节脚本替代导入前核验）。
5. **Catalog-Second 导入目录并执行 §3.2 落库后全量对账**：向 `public.training_sets` 导入目录行后，再运行第 3.2 节对账脚本确认已落库目录行数 `> 0`（输出 `AUDITED_ROWS=<N>`）且与 S3 私有桶零缺包（`MISSING_OBJECTS: []`）。
6. **启动 `api`、`scheduler`、`caddy` 并验收**：
   - 启动服务：`docker compose -f backend/docker-compose.prod.yml up -d api scheduler caddy`；
   - 验证 `GET /healthz`（`200`）、`GET /readyz`（`200` 且 `"storage": "s3_configured"`）以及第 4 节独立 S3 冒烟脚本。

### 路径 B（旧 NAS 迁移到本模板内置 `db` / `pgdata_prod` 卷）

1. **停服旧服务**：停止 NAS 上旧版 `api` 与旧版 `b4-scheduler`（确认无残留写入）。
2. **备份数据库**：使用 `pg_dump` 完成全库备份并校验备份可读。
3. **核对遗留租户标识**：确认现网 `DEFAULT_TENANT_ID`（默认 `anonymous_default`）；若为自定义值（如 `nas_legacy_01`），记录并在生产 `backend/.env`、下一步迁移及未来任何 `0007/rollback.sql` 中使用完全相同的 `kline.legacy_tenant`。
4. **准备生产 `backend/.env`、校验渲染配置并显式导出环境变量**：
   - 核验 `POSTGRES_*`、`DATABASE_URL`、`AUTH_JWT_SECRET`（≥32 字节强随机值）、`S3_*`、`CADDY_SITE_ADDRESS` 与 `DEFAULT_TENANT_ID`（须与现网一致）；
   - 在启动 `db` 前先执行 `docker compose -f backend/docker-compose.prod.yml config --quiet` 确认无缺失/报错（`AUTH_MODE` 将自动锁定为 `strict`）；
   - 在当前 Shell 显式加载 `.env`、校验非空 `POSTGRES_USER` / `POSTGRES_DB` 并绑定 `LEGACY_TENANT`：
     ```bash
     set -a && source backend/.env && set +a
     test -n "${POSTGRES_USER:-}" && test -n "${POSTGRES_DB:-}"
     LEGACY_TENANT="${DEFAULT_TENANT_ID:-anonymous_default}"
     ```
5. **启动内置 `db`（`pgdata_prod` 卷）并恢复备份**：
   ```bash
   docker compose -f backend/docker-compose.prod.yml up -d --wait db
   docker compose -f backend/docker-compose.prod.yml exec -T db psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -v ON_ERROR_STOP=1 < backup.sql
   ```
6. **在内置 `db` 容器内执行 `0007` 迁移、`P6b` 结构门禁（`81/81 PASS`）并核验租户归属**：
   ```bash
   docker compose -f backend/docker-compose.prod.yml exec -T -e PGOPTIONS="-c search_path=public -c kline.legacy_tenant=${LEGACY_TENANT}" db psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -v ON_ERROR_STOP=1 < backend/sql/migrations/0007_multi_tenant_user_training_sets/forward.sql
   docker compose -f backend/docker-compose.prod.yml exec -T -e PGOPTIONS="-c search_path=public" db psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -v ON_ERROR_STOP=1 < docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql
   docker compose -f backend/docker-compose.prod.yml exec -T -e PGOPTIONS="-c search_path=public" db psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -v ON_ERROR_STOP=1 -c "SELECT DISTINCT user_id FROM public.user_training_sets ORDER BY user_id;"
   ```
   - 立即确认 `SELECT DISTINCT user_id FROM public.user_training_sets;` 结果与 `${LEGACY_TENANT}` 一致（无误落入 `anonymous_default` 或其他意外租户行）。
7. **全量校验对象存储一致性（Object-First）**：将既有 `.zip` 训练包上传至私有 S3 桶 `<S3_KEY_PREFIX><file_path>`，并运行第 3.2 节对账脚本确认 `AUDITED_ROWS=<N>`（`> 0`）且 `MISSING_OBJECTS: []`。
8. **启动 `api`、`scheduler`、`caddy` 并验收**：
   - 启动服务：`docker compose -f backend/docker-compose.prod.yml up -d api scheduler caddy`；
   - 验证 `GET /healthz`（`200`）、`GET /readyz`（`200` 且 `"storage": "s3_configured"`）以及第 4 节独立 S3 冒烟脚本；
   - **客户端兼容性提示**：旧版无登录 iOS App（`1.19`）仅兼容内网 `legacy_compat`，切换至公网 `strict` 后须配合 P0-3 认证版客户端接入。

> **架构拓扑范围说明**：[`backend/docker-compose.prod.yml`](./docker-compose.prod.yml) 将 `api`、`scheduler` 与内置 `db` 隔离于 `internal: true` 网络且显式配置 `depends_on: db: condition: service_healthy`，因此上述路径 A / 路径 B 仅适用于该内置 `db`（`pgdata_prod`）模板拓扑。若 P0-4 采用外部托管 PostgreSQL（RDS / 托管 DB），运维必须另行编写独立的 Compose override 文件以移除内置 `db` 服务及依赖，并为 `api` / `scheduler` 挂载具备私有/VPC 出站可达性的网络，严禁直接运行此内置 `db` 模板。
