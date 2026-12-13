# P0-2：后端云就绪代码基建设计规范

> **版本与日期**：Rev 3 · 2026-12-13（基于 L3 Spec Review Round 2 反馈完成消费者全清单、P15/0006 演练切换、Compose 扫描语法与平台测试口径收口）  
> **工作包**：`WP-P0-2` · 分支：`feat/p0-2-backend-cloud-ready-infra` · 基线：`origin/main@506f9c80`  
> **工作流与审查级别**：**W3 — Full**（`workflow-routing` V1.1.1）/ **L3 — Flagship**（`review-routing` V1.8.2）  
> **交付前置门禁**：本规范须通过 L3 独立 Spec Review 与用户确认后，方可进入 `writing-plans` 实施规划；在正式 Spec 获批前不修改任何业务代码、不采购任何云资源、不执行真实生产部署。

---

## 1. 背景、目标、非目标与硬性边界

### 1.1 问题陈述与目标

当前 Kline Trainer 后端按「单用户内网 NAS + 本地磁盘流式下载」语义设计（见 [`backend/openapi.yaml`](../../../backend/openapi.yaml) 与 [`backend/app/routes.py`](../../../backend/app/routes.py)）：

1. 租约状态（`status` / `lease_id` / `lease_expires_at` / `reserved_at`）直接存放在公共题库表 `public.training_sets` 上，无法隔离多用户抽题进度，存在跨用户消费同一题库互斥与相互覆盖风险。
2. 下载端点仅支持读取本地共享目录 `TRAINING_SETS_DIR` 并将完整 `.zip` 经 API 进程字节流转发；迁移公网后单台 API 服务器直接扛大流量分发存在明显带宽瓶颈。
3. 公网接入所需接口语义与防护缺失：批量预占使用非幂等 `GET /training-sets/meta`、下载未校验租约持有者、无入口限流、无真实就绪探针、无公网 HTTPS 反向代理与生产编排模板。

**P0-2 核心目标**：在保持**零新增现金支出**、**不修改 iOS UI/业务逻辑/网络与 `.github/scripts/catalyst-*-baseline.txt`**（仅按 M0.1 方案 B 受控同步顶层 `CONTRACT_VERSION` 常量及其直接版本断言）、且**现有无登录 iOS App 零改动直连 NAS 持续可用**的前提下，完成后端向公网多租户云架构演进的四项基建能力，并仅通过本地 Docker / PostgreSQL 15.12 / 本地 MinIO 完成全链路联调验证：

1. **多租户题库隔离**：公共只读 `public.training_sets` + 稀疏租户租约表 `public.user_training_sets` + 非破坏性迁移 `0007` + 并发事务一致性。
2. **可插拔对象存储抽象**：统一 `StorageProvider`（`LocalStorageProvider` 与 `S3CompatibleStorageProvider`），零改代码环境变量切换。
3. **公网 API 安全收口与限流**：`POST /training-sets/meta` 主入口、认证与受控兼容边界、`lease_id` 归属强制校验、轻量单进程限流、`/healthz` + `/readyz` 探针、下载校验与预留缓存防扒元数据位、OpenAPI 1.5 更新。
4. **生产容器编排与云部署文档**：`backend/Dockerfile` 依赖收口、`backend/docker-compose.prod.yml`（API + PostgreSQL + Caddy HTTPS 模板 + 可选 `local-s3` MinIO 联调 profile）、`backend/.env.example` 与 `backend/DEPLOY_CLOUD.md`。

### 1.2 硬性冲突隔离与作用域边界

| 维度 | 允许范围 | 禁止范围 |
|---|---|---|
| 代码与文档目录 | `backend/**`、`docs/**`、`kline_trainer_modules_v1.4.md`、经授权的 `.github/workflows/schema-smoke.yml`，以及 **M0.1 方案 B 有限授权的 `ios/Contracts/` 版本常量与直接关联测试断言**（见 §6.2 精确清单） | **严禁改动 iOS UI、业务逻辑、账号系统、客户端认证/下载行为、其他 P0-3 功能、`0012_v1.19_trainingset_clock` 历史迁移标识**、`.github/scripts/catalyst-*-baseline.txt`、其它无关 CI workflow |
| 平行工作区与现网 | 新建独立 worktree 与分支 `feat/p0-2-backend-cloud-ready-infra` | 严禁切换或修改 `轨道B`（`fix/device-ux-appearance-bounce-continuity`）、其他工作区、现有生产 NAS 实例/库 |
| 成本与生产部署 | 本地 Docker Compose / PG 15.12 / 本地 MinIO 联调测试 | 严禁购买云主机/域名/对象存储、严禁消耗未授权云赠金、严禁发起真实公网部署 |
| 守卫与契约 | 更新确实演化了的契约/基线测试并保持强断言 | 严禁削弱有效断言、禁测或制造「版本与行为不一致的假绿」；不得破坏 [`test_frozen_contract_texts.py`](../../../backend/tests/test_frozen_contract_texts.py) 与 v3 训练包数据契约 |

### 1.3 显式非目标（Non-Goals / 留交 P0-3 与 P0-4）

- **不包含 P0-3 完整账号系统**：P0-2 不实现用户注册、登录、密码哈希/找回、刷新令牌（Refresh Token）、OAuth 登录或独立 `users` 账户表，仅交付 JWT 校验中间件与 `TenantIdentity` 边界契约。
- **不包含重型分布式基础设施**：不提前引入 Redis、Kubernetes、分布式限流集群或消息队列。
- **不提前拆分多厂商专有存储子类**：只保留 `LocalStorageProvider` 与 `S3CompatibleStorageProvider` 两个最小抽象，不为阿里云 OSS / 腾讯云 COS / R2 分别实现专有 SDK 适配层。
- **不宣称未经实测的云厂商兼容**：P0-2 仅实测 Local/NAS 与本地 Docker MinIO；AWS S3、阿里云 OSS、腾讯云 COS、Cloudflare R2 仅提供标准 S3v4 协议参数模板并在 `DEPLOY_CLOUD.md` 中标明「待 P0-4 实测」。
- **不将生产模板等同于部署授权**：提供 `docker-compose.prod.yml` 与 `DEPLOY_CLOUD.md` 仅供 P0-4 按流程立项上线参考，不构成任何真实上线操作授权。

---

## 2. 关键架构选型与权衡

### 2.1 对象存储实现：选用精确锁定的 `boto3`

经核查仓内源码，`backend/` 下现有代码无任何 S3/MinIO 对象存储封装。同时核实 [`backend/tests/test_requirements_api.py`](../../../backend/tests/test_requirements_api.py#L4-L33) 中的「`requirements-api.txt` 恰好 3 个包」规则，来源是 Wave 1 NAS 部署时期的历史基线测试（核心目的是剔除带安装陷阱的 `pandas-ta` 并双向锁死运行时与测试依赖版本），并非不可变更的产品约束。

| 备选方案 | 安全性与协议完备性 | 维护与 CI 测试成本 | 镜像增量与依赖治理 | 结论 |
|---|---|---|---|---|
| **方案 A：`boto3`（精确 `==` pin）**（选定） | 成熟 AWS SigV4 实现，覆盖 URI 双编码、虚拟主机/路径风格寻址、STS Session Token、新版 `botocore` checksum 行为控制 | `generate_presigned_url` 为纯本地签名无网络 I/O，单测可完全离线并具有高确定性；MinIO 联调生态成熟 | 约增 `botocore` 等 60–80 MB 镜像体积；沿用现有直接依赖精确 pin 与跨文件一致性守卫 | **采纳** |
| 方案 B：`minio` Python SDK | 签名成熟，但封装偏向 MinIO 特性（默认易做自动 region 探测或特定端点假定） | 需为标准 S3v4 兼容调参绕开私有封装习惯 | 仍会引入加密/HTTP 传递依赖，收益低于 `boto3` | 放弃 |
| 方案 C：标准库手写 AWS SigV4 | **高风险**：手写签名规范极易在签名头规范化、query 排序编码、路径双编码与时钟边界引入安全缺陷 | 长期自维护密码学/协议细节，测试成本高，违背 KISS / Reuse First | 零第三方包 | **明确拒绝** |

- **依赖锁定机制（复用既有机制，不造新锁工具）**：在 `backend/requirements-api.txt`、`backend/requirements.txt`、`backend/requirements-test.txt` 中同步精确 `==` 锁定 `boto3` 与 `PyJWT`（以及 `PyJWT` 所需的 HMAC 依赖；无须 RSA/ECDSA 非对称加密可避免额外 C 扩展开销），同步更新 `test_requirements_api.py` 的 `EXPECTED_API_PACKAGES` 与注释。继续保持 `pandas-ta` 禁止、禁止版本区间与跨清单逐字一致检查；按 [`backend/Dockerfile`](../../../backend/Dockerfile#L13-L18) 既有约定如实记录「直接依赖由 `==` 锁定，传递依赖不新建独立 lock 系统」。

### 2.2 JWT 协议实现：选用精确锁定的 `PyJWT`

不手写 JWT 编码/HMAC 解析逻辑，避免时间恒定比较、header `alg` 混淆、`none` 算法攻击与声明（claim）校验遗漏风险。选用成熟轻量的 `PyJWT` 并精确锁定版本（HS256 对称签名不强制额外重型非对称加密扩展，保持最小依赖面）。

### 2.3 多租户数据模型与切换方式：稀疏关联表 + 受控停机切换

- **选中方案（稀疏 `public.user_training_sets` + 受控切换）**：未抽取的训练集在 `user_training_sets` 中无行，按用户按需写入；保留公共只读 `training_sets`；部署通过停旧起新与迁移单次切换（single source of truth），**不引入新旧表长期双写状态机**。
- **拒绝方案**：预生成「用户数 × 题库数」全量行会导致用户增长后的 O(U × N) 写放大与批量发题延迟；新旧表双写则会制造并发不一致和回滚歧义。

### 2.4 入口限流与公网模板：单进程有界限流 + Caddy + 可选 MinIO Profile

- 限流采用单机 API 进程内有界滑动窗口（零 Redis/分布式锁基础设施），在配置与文档明确多 worker / 多实例约束。
- 反向代理模板采用 Caddy v2（内建自动 HTTPS 与简洁配置），比手写 certbot + Nginx reload 编排更符合 KISS。

---

## 3. 可插拔对象存储（`StorageProvider`）设计与安全边界

### 3.1 最小抽象契约（`backend/app/storage.py`）

定义统一只读获取接口 `StorageProvider` 与返回结果类型，仅保留两个实现类（严禁提前构建多云厂商子类）：

1. **`LocalStorageProvider`**（`STORAGE_BACKEND=local`，开发与单机 NAS 默认）：
   - 严格复用 [`backend/app/training_set_paths.py`](../../../backend/app/training_set_paths.py) 的路径规范校验、防目录穿越及启动期 `root_identity` 设备/inode 一致性验证。
   - 仅定位/读取已通过租约与路径校验的单层相对 `.zip` 文件；返回字节流供路由层输出 HTTP `200 application/zip`、`Content-MD5`（保持 iOS 现有契约）、`X-Content-SHA256`（64 位小写十六进制 SHA-256）及预留缓存策略元数据头 `X-Training-Set-Cache-Policy`（默认 `standard-v1`，不改动 `.zip` 内部 SQLite 结构）。
2. **`S3CompatibleStorageProvider`**（`STORAGE_BACKEND=s3`）：
   - 通过注入或工厂创建的 `boto3` S3 Client 生成 `GET` 预签名下载 URL，显式配置：
     - `signature_version="s3v4"`
     - `endpoint_url`（支持自定义 S3 兼容网关与本地 MinIO，须校验 `http://` 或 `https://` scheme；**强制 HTTPS 边界**：`AUTH_MODE=strict` 下对所有非环回主机 `S3_ENDPOINT_URL` **强制要求 `https://`**，否则启动 fail-closed 拒绝运行；`http://` 仅限显式隔离的本地测试环境——即环回地址 `127.0.0.1` / `localhost` / `::1`，或仅在显式测试环境变量 `S3_ALLOW_INSECURE_HTTP=true` 开启时允许内部 Docker 网络如 `minio:9000`；`docker-compose.prod.yml` 对外生产配置硬编码 `S3_ALLOW_INSECURE_HTTP=false`，禁止生产环境降级为明文 HTTP）
     - `region_name`
     - `addressing_style`（配置项 `S3_ADDRESSING_STYLE`：`path` | `virtual` | `auto`，MinIO 默认兼容 `path`）
     - 显式控制 checksum 策略（`request_checksum_calculation="when_required"`、`response_checksum_validation="when_required"`，规避新版 `botocore` 默认自动追加专有校验参数导致部分非 AWS 兼容网关签名报错）。
   - 对象键规则：`key = f"{S3_KEY_PREFIX}{file_path}"`（先复用 `validate_relative_file_path(file_path)` 校验相对文件名，禁止 `..` 与前导斜杠逃逸出前缀）。

### 3.2 强制安全与正确性边界

P0-2 必须将以下 **9 项边界**固化为契约不变量并在单元测试中逐条验证：

1. **私有桶与最小权限凭据**：对象存储桶必须配置为私有（禁用 `public-read` / 匿名列表）。API 运行时 IAM/AccessKey 仅授予目标前缀下的最小 `s3:GetObject`（若 `/readyz` 不探测桶则无需 `ListBucket`），后端**永远不向客户端返回或透传** `S3_ACCESS_KEY_ID` / `S3_SECRET_ACCESS_KEY`。
2. **先鉴权 + 租约校验，后签发**：在请求到达 `StorageProvider` 签发预签名 URL **之前**，路由层必须已完成两级校验：① 租户身份解析成功（`strict` 下强认证通过），② 数据库事务中确认 `(user_id, training_set_id)` 持有有效可下载租约；任一环节失败立即中止，禁止未授权探测或签发 URL。
3. **预签名 URL 属于可转发临时 bearer 凭证（显式责任边界）**：规范与运维文档必须明确声明：预签名 URL 一旦生成并返回客户端，持有该 URL 的任意转发方在有效期内均可直接向对象存储拉取该 `.zip`，**后端在签发后无法撤销或对对象存储上的 GET 请求实施持续鉴权**。因此必须严控较短有效期并防日志泄露。
4. **TTL 上限受租约剩余时间硬截断**：配置项 `S3_PRESIGN_TTL_SECONDS` 默认 `300`，合法配置区间 `30..900` 秒（启动校验越界 fail-closed）。单次签发实际有效秒数必须同时受制于租约剩余时间：
   $$\text{effective\_ttl} = \min\big(\text{S3\_PRESIGN\_TTL\_SECONDS},\ \lfloor (\text{lease\_expires\_at} - \text{now}).\text{total\_seconds}() \rfloor\big)$$
   若 `lease_expires_at <= now`（或计算结果 `< 1` 秒），必须拒绝签发并返回 `409 {"error": "lease_expired"}`。
5. **`sent` 状态下载重试、续签与终止边界（防无限续签）**：
   - 在 `AUTH_MODE=strict` 及标准持 `lease_id` 请求下，只有处于活跃 `reserved` 状态且未过期（`lease_expires_at >= now`）的租约允许下载或重复重试下载（每次重试重新按上述公式取剩余 TTL，租约总生命周期仍受原始 10 分钟 `lease_expires_at` 硬封顶，**下载本身不延长 `lease_expires_at`**）。
   - 一旦客户端完成本地校验与入库并调用 `POST /training-set/{id}/confirm` 将租约转为 `sent`（或更后面的 `completed`），**再次请求 `/download` 一律终止放行并固定返回 `409 {"error": "lease_expired"}`**（即使原 10 分钟窗口尚未走完亦不继续签发新的预签名 URL），从而彻底切断已确认题库被无限次重新签发下载 URL 的路径。
   - **向后兼容例外与收敛**：在 `AUTH_MODE=legacy_compat` 且 `ALLOW_LEGACY_LEASELESS_DOWNLOAD=true` 时，旧版 [`DefaultAPIClient.swift`](../../../ios/Contracts/Sources/KlineTrainerPersistence/DefaultAPIClient.swift#L67-L80) 下载不携带 `lease_id`；为确保 NAS 迁移过渡期兼容，仅对 `anonymous_default` 放行尚未确认或兼容路径的下载，并明确记录该放宽严格绑定 `legacy_compat` 模式，禁止进入公网 `strict` 环境。
6. **日志严格脱敏**：API 访问日志、异常堆栈及调试日志**禁止记录**完整预签名 URL（特别是 query 中的 `X-Amz-Signature` / `X-Amz-Credential` / `X-Amz-Security-Token`）、`Authorization` 请求头、`Bearer` Token 与 S3 Secret。错误日志仅记录脱敏标识（`training_set_id`、`user_id`、`storage_backend`、无 query 的 object key）。
7. **HTTP `307` 重定向与跨端下载验证契约**：
   - `S3CompatibleStorageProvider` 下 `GET /training-set/{id}/download` 默认返回 `307 Temporary Redirect`：`Location` 为预签名 URL、`Cache-Control: no-store`、`Vary: Authorization`。选用 `307`（而非 `302`/`301`）以严格保留 `GET` 方法与不缓存语义。
   - **实测要求（MinIO 联调必测项）**：在开发验证阶段必须通过 HTTP 客户端（含遵循 `URLSession` 重定向与跨域凭据剥离行为模拟）实测验证：① `307` 跳转至跨源预签名地址时不向 MinIO 转发客户端 `Authorization: Bearer ...` 头（防止凭据泄漏到对象存储以及与 AWS SigV4 冲突报 400）；② 跨源下载失败重试在租约有效期内可重新向 API 取新 URL，过期则收到 `409`；③ 下载落盘文件与 `/meta` 返回的 8 位十六进制 CRC32 `content_hash`（及对象元数据中的 SHA-256 预期值）逐字节匹配。
   - 同时保留显式 JSON 模式 `GET /training-set/{id}/download?mode=json&lease_id=...`（返回 `200 {"download_url": ..., "expires_at": ..., "content_hash": ..., "sha256": ..., "cache_policy": ...}`，含 `Cache-Control: no-store`）供未来 `P0-3` 客户端按需选用，避免依赖平台重定向拦截细节。
8. **不假定 `307` 自定义校验头可到达最终下载响应**：HTTP 客户端跟随 `307` 后拿到的是对象存储直接返回的 `200 OK` 响应，API 在 `307` 响应上附带的 `X-Content-SHA256`、`X-Training-Set-Cache-Policy` 等自定义头**不会自动出现**在对象存储的 `200` 响应中（`X-Content-SHA256` 仅直接生效于 `LocalStorageProvider` 的同源 `200` 流式响应）。因此：
   - 现有客户端继续以 `/training-sets/meta` 下发的 `content_hash`（zip CRC32）作为权威完整性兜底；
   - `S3CompatibleStorageProvider` 若采用 `mode=json` 响应可随 JSON 返回 `sha256`（可选数据库列或对象侧预存字段，本阶段优先由后端对已知对象元数据或本地配置可选提供，未提供时不伪造空值）与 `cache_policy`；在 `307` 模式下不在设计上假设或断言最终 S3 200 响应携带 API 自定义头。
9. **本地测试凭据隔离与禁用真实云访问**：所有单测与本地 MinIO profile 均使用显式隔离的本地虚构凭据（例如 MinIO profile 使用专用 `minioadmin` 测试键值并明确标注仅限本地 `127.0.0.1`），单测禁止读取宿主机 `~/.aws/credentials` 或系统全局云环境变量（单元测试中清理/屏蔽默认凭据链），严禁意外访问任何真实公网 S3/OSS/COS/R2 桶。

### 3.3 S3 模式只读预签名分发、离线发布顺序与缺包失败处理

- **只读最小权限边界**：P0-2 中 `STORAGE_BACKEND=s3` 定位为**只读预签名分发**（API 进程仅需针对 `S3_KEY_PREFIX` 的最小 `s3:GetObject` 凭据）；**本阶段不建设云端自动产题与对象自动上传服务，亦不宣称 S3 模式支持自动补货**（详见 §5.2 B4 双模式划分）。
- **强制离线发布顺序（Object First → Catalog Second）**：在向采用 S3 存储的数据库导入离线生成的 `.zip` 训练包时，运维与发布脚本必须严格执行以下两阶段顺序：
  1. **先上传并核验对象**：在本地完成 `.zip` 生成与 v3/hash 校验 → 上传至私有 S3 桶 `S3_KEY_PREFIX + file_path` → 验证对象已存在且字节大小/校验和与导出清单匹配；
  2. **后写入数据库目录**：仅当 S3 对象核验通过后，才向 `public.training_sets` 插入/导入对应目录行，**严禁先写数据库记录再异步补传对象**（避免发出指向不存在 S3 Key 的预签名 URL）。
- **对象缺失时失败处理与对账**：若因外部人工误删桶对象导致 DB 目录存在而 S3 实际缺包，API 热路径不在签发前同步追加额外的 `HeadObject` 网络往返（保持零额外 RTT 延迟并兼容最小 `s3:GetObject` 权限）；当客户端跟随 `307` 或请求 `mode=json` 地址向 S3 拉包时将收到 S3 `404 NoSuchKey`、不会触发 `/confirm`，受影响租约随后在到期时由过期回收机制自动释放（见 §5.2）；`DEPLOY_CLOUD.md` 中同时提供离线目录与 S3 桶一致性核对/清理（reconciliation）运维步骤，用于检测并下线孤立 DB 目录行。

---

## 4. 认证模式、多租户授权边界与 OpenAPI v1.5 演进

### 4.1 双运行模式与防公网暴露设计

| 配置矩阵 | `AUTH_MODE=legacy_compat`（内网 NAS 过渡） | `AUTH_MODE=strict`（公网生产强制默认） |
|---|---|---|
| 核心用途 | 仅用于现有单用户 iOS App 零改动继续连接内网 NAS | 多租户公网接入、`docker-compose.prod.yml` **唯一允许默认值** |
| 未带 `Authorization` 头请求 | 仅在请求完全不携带 `Authorization` 头且 `LEGACY_COMPAT_ACKNOWLEDGED=true` 时映射至 `DEFAULT_TENANT_ID`（默认 `anonymous_default`）；仍记录告警日志 | **Fail-Closed**：直接返回 `401 {"error": "unauthorized"}` |
| 携带无效/空值/格式错/过期 `Authorization` 头 | **同样 Fail-Closed 返回 `401 {"error": "unauthorized"}`**（含空字符串头、空 `Bearer `），绝不静默回退 `anonymous_default` | **Fail-Closed** 返回 `401 {"error": "unauthorized"}` |
| `GET /training-sets/meta` | 仅当 `ALLOW_LEGACY_GET_META=true` 时允许（响应附 `Deprecation: true`） | **启动即拒绝配置**（组合非法 fail-closed）；运行时固定挂载该路由并返回 `405 {"error": "method_not_allowed"}` 与 `Allow: POST` 响应头 |
| 无 `lease_id` 的 `/download` | 仅当 `ALLOW_LEGACY_LEASELESS_DOWNLOAD=true` **且** 当前身份为无 token 回落的 `DEFAULT_TENANT_ID` 时兼容；持 JWT 认证用户即使处于 compat 期也**必须**传有效 `lease_id` | **启动即拒绝开启该开关**；`lease_id` 缺失或非法 UUID 返回 `422 {"error": "validation_error"}`，越权/失效返回 `409` |
| 禁止信任裸租户头 | 明确忽略客户端任意伪造的 `X-User-Id` 等未签名请求头 | 同左，仅认已验证签名的 JWT `sub` |

**防命名误用纵深防御（不单靠模式名保证公网不误露）**：
1. 应用启动期（`app/main.py`）校验：当 `AUTH_MODE=legacy_compat` 时，必须同时存在显式确认开关 `LEGACY_COMPAT_ACKNOWLEDGED=true`，否则拒绝启动（防止默认值或误配静默降级）。
2. 当 `AUTH_MODE=strict` 时，若 `ALLOW_LEGACY_GET_META=true`、`ALLOW_LEGACY_LEASELESS_DOWNLOAD=true` 或 `LEGACY_COMPAT_ACKNOWLEDGED=true`，启动直接抛 `RuntimeError` fail-closed 退出。
3. 编排隔离：[`backend/docker-compose.yml`](../../../backend/docker-compose.yml) 显式绑定 `AUTH_MODE=legacy_compat`、`LEGACY_COMPAT_ACKNOWLEDGED=true`、`ALLOW_LEGACY_GET_META=true`、`ALLOW_LEGACY_LEASELESS_DOWNLOAD=true` 并保持 `127.0.0.1` 回环绑定用于本地/NAS Tailscale 内网；而公网模板 `backend/docker-compose.prod.yml` 在编排文件中**直接硬编码** `AUTH_MODE: "strict"`、`ALLOW_LEGACY_GET_META: "false"`、`ALLOW_LEGACY_LEASELESS_DOWNLOAD: "false"`、`LEGACY_COMPAT_ACKNOWLEDGED: "false"`（禁止使用可被 `.env` 覆盖的 `${AUTH_MODE:?}`），并由有效渲染配置测试对抗恶意 `.env` 拦截降级。

### 4.2 JWT 校验规范（基于 `PyJWT`，严禁自研签名协议）

- **算法白名单**：硬编码仅允许 `algorithms=["HS256"]`；明确拒绝 `alg=none`、RS256 等一切白名单外算法（防密钥混淆攻击）。
- **密钥强度要求**：`AUTH_JWT_SECRET` 在 `strict` 模式下启动即强制校验——必须非空、不得命中常见占位符黑名单（如 `changeme` / `secret` / `dev-secret`），且 UTF-8 字节长度 **≥ 32 字节**；在 `legacy_compat` 模式下若配置了 `AUTH_JWT_SECRET`（用于同库本地双用户/模拟登录调试）同样执行该强校验，未配置时若收到任意 Bearer Token 直接按不可验签返回 `401`。
- **必检声明（Claims）**：
  - `exp`（必需，require `exp`，拒收无过期时间 Token；允许配置 `AUTH_JWT_LEEWAY_SECONDS`，默认 `30`，强制范围 `0..120` 秒，防超长时钟偏移削弱过期语义）；
  - `sub`（必需非空字符串，解析后经与 DB 一致的租户 ID 正则 `^[A-Za-z0-9._:@-]{1,128}$` 校验，非法即 `401`；不接收空白串或控制字符；**保留命名空间防碰撞**：禁止已认证 JWT 的 `sub` 精确等于服务端保留匿名标识 `DEFAULT_TENANT_ID`——默认 `anonymous_default`，命中即拒绝并返回 `401 {"error": "unauthorized"}`，彻底消除匿名兼容租户与未来真实账号的身份重叠与权限混淆风险）；
  - `iss` / `aud`（可选环境开关 `AUTH_JWT_ISSUER`、`AUTH_JWT_AUDIENCE`：一旦在服务端配置非空值，则强制要求 Token 精确匹配对应 `iss`/`aud`，缺省或不匹配一律 `401`；文档建议 `P0-3` 签发侧默认填充 `iss` 与 `aud`）。
- **生命周期与作用域boundary**：
  - P0-2 只做无状态 JWT 验签，推荐 P0-3 签发短寿命 Access Token（如 15–60 分钟），由 P0-3 独立实现签发、刷新、注销与用户表管理；P0-2 不自建 Token 黑名单、不设 Refresh 接口。
- **区分缺失认证与无效认证**：
  - 所有鉴权失败统一对客户端返回稳定 HTTP `401` + `{"error": "unauthorized"}` + `WWW-Authenticate: Bearer`（不向外部泄露「签名错 / 过期 / 算法不支持 / sub 非法」等内部细节以防探测）；
  - 内部结构化日志明确区分 `auth_missing` vs `auth_invalid_<reason>`（绝不记录 token 原文）；
  - **严格保证**：只要请求携带了 `Authorization` 请求头（无论是无效 scheme、空 Bearer、损坏签名还是过期 JWT），即使处于 `AUTH_MODE=legacy_compat`，也**必须返回 `401`**，绝对不允许回落为 `DEFAULT_TENANT_ID`。

### 4.3 `lease_id` 归属授权与防越权

针对所有带租约状态读取/变更的端点（`download` / `confirm`），授权主体始终为 `TenantIdentity(user_id=..., is_anonymous_compat=...)`：
- **租约归属闭环**：`lease_id` 不再仅校验「该题目是否有此 `lease_id`」，而是强制校验 `(user_id, training_set_id, lease_id)` 三元组同属于当前请求租户且状态合法：
  - 若租户 A 持租户 B 的 `lease_id` 调用 `/confirm` 或 `/download`，服务端在 `user_training_sets` 中以 `(user_id=A, training_set_id=id)` 查询不到或 `lease_id` 不匹配，统一返回 `409 {"error": "lease_expired"}`（不向租户 A 暴露租户 B 是否持有该题）。
  - 若旧 compat 客户端调用无 `lease_id` 的 `/download`，仅在 `legacy_compat` + `ALLOW_LEGACY_LEASELESS_DOWNLOAD=true` + 未携带认证头的 `DEFAULT_TENANT_ID` 下允许查询 `(user_id=DEFAULT_TENANT_ID, training_set_id=id)` 并要求存在非 `completed` 记录（或视现有 `sent`/`reserved` 兼容需求保留精确契约，在设计中限定仅限 `DEFAULT_TENANT_ID`）。**更安全的边界**：即使在 `legacy_compat` 无 `lease_id` 下，也要求题目存在于公共题库 `training_sets`（不存在返 `404`），且若已在 `user_training_sets` 中被该 `DEFAULT_TENANT_ID` 标记 `completed` 则拒绝。认证用户请求 `/download` 无论在哪种模式下都强制要求 `lease_id` 且校验 `reserved` + 未过期（`sent` 返回 `409`）。

### 4.4 OpenAPI v1.5 契约与兼容策略

诚实区分**真实外部 HTTP 契约**与**历史单测基线**：[`backend/openapi.yaml`](../../../backend/openapi.yaml#L9-L10) 本身已注明「公网迁移时 spec v1.5+ 收紧 GET 侧效应并补 `download` `lease_id`」。因此 P0-2 不应隐藏新接口，而应将 `openapi.yaml` 正式升级至 `version: "1.5"`，完整登记：

| 路径与方法 | 角色与状态 | 认证与关键参数 | 响应码与兼容契约 |
|---|---|---|---|
| `POST /training-sets/meta` | **主抽题接口**（规范状态变更语义） | Bearer（`strict` 必填）/ compat 可选；Query `count` (`1..100`) | `200 LeaseResponse`（**100% 保留 partial-200 契约**：库存不足返 `0..count` 项）、`401`、`422`（`count` 越界或类型错）、`429` |
| `GET /training-sets/meta` | **已弃用过渡别名**（`deprecated: true`） | 仅 `legacy_compat + ALLOW_LEGACY_GET_META` 开放；响应带 `Deprecation: true` | 复用同 `reserve_meta` 逻辑；`strict` 下固定返回 `405 {"error": "method_not_allowed"}` + `Allow: POST`；另含 `401`、`422`、`429` |
| `GET /training-set/{id}/download` | 下载预占训练集 `.zip` | Bearer（`strict` 必填）；Query `lease_id`（`strict` 必填，UUID；compat 期受控可选）、可选 `mode` (`stream`\|`json`) | `200`（本地字节流：`Content-MD5` + `X-Content-SHA256` + `X-Training-Set-Cache-Policy` 或 `mode=json` JSON）、`307`（S3 重定向 `Location` + `Cache-Control: no-store`）、`401`、`404`、`409`、`422`（`strict` 缺 `lease_id`、非法 UUID 或非法 `mode`）、`429` |
| `POST /training-set/{id}/confirm` | 幂等确认下载完成 (`reserved -> sent`) | Bearer（`strict` 必填）；Query `lease_id`（必填 UUID） | `200 {"ok": true}`、`401`、`404`、`409`、`422`（缺 `lease_id` 或非法 UUID）、`429` |
| `GET /health` | 既有部署身份端点（原契约冻结不动） | 免认证、免限流 | `200 {"status": "ok", "repository": "asyncpg"\|"inmemory"}`（供 [`DefaultAPIClient.swift`](../../../ios/Contracts/Sources/KlineTrainerPersistence/DefaultAPIClient.swift#L107-L140) 继续兼容） |
| `GET /healthz` | 容器/LB 存活探针 | 免认证、免限流 | `200 {"status": "ok"}` |
| `GET /readyz` | 依赖就绪探针 | 免认证、免限流 | `200`（PostgreSQL `SELECT 1` 正常 + 迁移表就绪 + 存储校验通过）/ `503` |

同步在 `main.py` 注册受控 `RequestValidationError` 异常处理（将 FastAPI 默认 `422 {"detail": ...}` 统一映射为规范 `ErrorResponse` 结构体 `422 {"error": "validation_error"}`，防止内部字段细节泄露与契约旁路），并升级 [`backend/tests/test_openapi.py`](../../../backend/tests/test_openapi.py)：将路径集合与错误码 enum 校验升级至 OpenAPI 1.5 全量接口（`lease_expired` / `not_found` / `unauthorized` / `validation_error` / `rate_limited` / `method_not_allowed` / `internal_error`），同时 **100% 保留并继续执行**所有 `tests/contract-fixtures/*.json`（`lease_response_{full,partial,empty}`, `confirm_ok`, `error_*`）与 `content_hash` `^[0-9a-f]{8}$` 冻结断言，绝不弱化既有契约。

### 4.5 为 P0-3 账号系统预留的接口契约

P0-2 在 `backend/app/auth.py` 中抽象 `TenantIdentity(user_id: str, is_anonymous_compat: bool)`。待 P0-3 上线用户表与登录签发后，只需使用与服务端一致的 `AUTH_JWT_SECRET`、`HS256` 算法及 `{sub, exp, iss, aud}` 声明结构签发 JWT，无需改动 P0-2 的路由、租约逻辑与 `user_training_sets` 数据模型即可平滑启用真多租户，并届时将 `AUTH_MODE` 切换为 `strict`。

---

## 5. 多租户数据库迁移（`0007`）、状态机与并发一致性

### 5.1 表结构设计与不变量（`schema.sql` + `0007_multi_tenant_user_training_sets/`）

**保留公共题库表 `public.training_sets`**：维持只读公共题库元数据（`id`, `stock_code`, `stock_name`, `start_datetime`, `end_datetime`, `schema_version`, `file_path`, `content_hash`, `created_at`）。依据 [`docs/governance/m01-schema-versioning-contract.md`](../../../docs/governance/m01-schema-versioning-contract.md#L134) 对 Wave 1+ 不可逆删列的禁令，**保留** `training_sets` 上历史 `status` / `lease_id` / `lease_expires_at` / `reserved_at` 列结构不动（避免破坏性删列迁移），但运行时租约状态全量迁移至新表，由受控切换（而非双写）保证状态单一真相。

**新增多租户租约表 `public.user_training_sets`**（稀疏关联表：未出现即等价 `unsent`）：

| 列名 | 类型与约束 | 说明 |
|---|---|---|
| `user_id` | `TEXT NOT NULL` | 租户标识，受 CHECK `user_id ~ '^[A-Za-z0-9._:@-]{1,128}$'` 约束 |
| `training_set_id` | `INTEGER NOT NULL REFERENCES public.training_sets(id) ON DELETE RESTRICT` | 外键指向公共题库，防误删已分发题记录 |
| `status` | `VARCHAR(16) NOT NULL` | 状态枚举 `IN ('reserved', 'sent', 'completed')` |
| `lease_id` | `UUID NOT NULL` | 当前/确认时持有的租约 UUID |
| `leased_at` | `TIMESTAMPTZ NOT NULL` | 租约创建时刻（对应原 `reserved_at`） |
| `lease_expires_at` | `TIMESTAMPTZ NOT NULL` | 租约过期时刻（`leased_at + 10m`） |
| `completed_at` | `TIMESTAMPTZ NULL` | 预留训练完成时间戳 |
| `updated_at` | `TIMESTAMPTZ NOT NULL DEFAULT NOW()` | 最近一次状态更新时间戳 |

**核心约束与索引**：
- `PRIMARY KEY (user_id, training_set_id)`（硬性防止同一用户对同一训练组产生多条进度记录）
- `CONSTRAINT ck_user_training_sets_user_id CHECK (user_id ~ '^[A-Za-z0-9._:@-]{1,128}$')`
- `CONSTRAINT ck_user_training_sets_status CHECK (status IN ('reserved', 'sent', 'completed'))`
- `CONSTRAINT ck_user_training_sets_time_order CHECK (lease_expires_at >= leased_at)`
- `CONSTRAINT ck_user_training_sets_state_invariant CHECK ((status IN ('reserved', 'sent') AND completed_at IS NULL) OR (status = 'completed' AND completed_at IS NOT NULL))`
- 索引：`idx_user_training_sets_lease_expire ON public.user_training_sets (lease_expires_at) WHERE status = 'reserved'`（供 B4 周期扫过期租约）；`idx_user_training_sets_user_status ON public.user_training_sets (user_id, status, lease_expires_at)`（加速单用户抽题排除与过期复用）；`idx_user_training_sets_training_set_id ON public.user_training_sets (training_set_id)`（支撑 `ON DELETE RESTRICT` FK 引用查询）。

### 5.2 状态转换、过期与幂等规则

```text
  [稀疏缺省: 未抽取] ──(POST/GET meta, 按 created_at, id 顺序选)──▶ [reserved]
         ▲                                                               │
         │ (B4 rollback_expired: status='reserved'                       ├─(POST /confirm: 匹配 lease_id 且 lease_expires_at >= now)──▶ [sent]
         │  AND lease_expires_at < now -> DELETE 行)                     │                                                              │
         └───────────────────────────────────────────────────────────────┘                                                        (未来扩展)
         ▲                                                               │                                                              ▼
         └───────(meta 再次抽题: 若原 reserved 且 lease_expires_at <= now, 覆写租约)                                            [completed]
```

**复用既有时间边界不变量**（对齐 [`backend/app/lease_logic.py`](../../../backend/app/lease_logic.py#L34-L57) 与 [`backend/app/scheduler_logic.py`](../../../backend/app/scheduler_logic.py#L17-L24)）：
- **`meta` 选行谓词**：对当前 `user_id`，候选集为公共 `training_sets` 中满足「`user_training_sets` 无行 **OR** (`status = 'reserved' AND lease_expires_at <= now`)」的题目，按稳定排序（`ts.created_at, ts.id`）取前 `<= count` 条并写入/更新为新 `reserved`（带统一新 `lease_id`, `leased_at=now`, `lease_expires_at=now+LEASE_TTL`）。
- **`confirm` 判定顺序（幂等优先于过期）**：① 行不存在 → `NOT_FOUND`（若公共表存在而该用户无租约行则对 `/confirm` 返回 `LEASE_INVALID -> 409`，公共表不存在返 `404`）；② `status == 'sent' AND lease_id == req.lease_id` → **`IDEMPOTENT_OK` (`200 {"ok": true}`)**（即使已过 10 分钟仍允许确认幂等成功）；③ `status != 'reserved' OR lease_id != req.lease_id OR lease_expires_at < now` → `LEASE_INVALID` (`409`)；④ 否则原子更新 `status = 'sent', updated_at = now` → `COMMIT_SENT` (`200`)。
- **`download` 门禁判定**：① `training_sets` 无 `id` → `404`；② `strict` / 带 `lease_id` 时：`user_training_sets` 需存在且 `lease_id == req.lease_id AND status == 'reserved' AND lease_expires_at >= now`，否则 `409`（`sent` 不再继续签发/下载以防无限续签）；③ `legacy_compat` 无 `lease_id` 且无 token 回落时：仅限 `DEFAULT_TENANT_ID`，要求 `user_training_sets` 非 `completed`（若存在记录且已 `completed` 则拒绝；并兼容旧 `reserved`/`sent` 单机重试场景）。
- **`rollback_expired`（B4 职责 1）**：全租户清理过期活跃租约——`DELETE FROM public.user_training_sets WHERE status = 'reserved' AND lease_expires_at < $1`（严格 `<`）。删除该稀疏记录使题组回归该用户「未抽取」状态，无残留过期锁行。
- **多租户库存余量计算与 `count_unsent(now)`（B4 职责 2）**：拒绝仅统计 `DEFAULT_TENANT_ID`（否则 `strict` 模式真实 JWT 用户已抽空题库时默认租户仍报满库、导致停止补货）。定义简明、可验证、无需用户活跃度系统的统计口径：
  - **可分发公共题库总量**：`T = COUNT(*) FROM public.training_sets`；
  - **活跃租户集合 `U`**：`SELECT DISTINCT user_id FROM public.user_training_sets`（当运行在 `legacy_compat` 模式时，隐式并入 `{DEFAULT_TENANT_ID}`；当 `U` 为空即零租户时，`max_consumed = 0`，余量 `remaining = T`）；
  - **单租户已消费/有效占用量**：`consumed(u) = COUNT(*) FROM public.user_training_sets WHERE user_id = u AND (status IN ('sent', 'completed') OR (status = 'reserved' AND lease_expires_at >= now))`（显式排除已过期 `reserved` 行，即使独立于 `rollback_expired` 调用亦保持口径一致；`run_sweep` 仍按既有顺序先执行 `rollback_expired`）；
  - **有效可用余量（由最紧张租户决定）**：
    $$\text{remaining} = \max\Big(0,\ T - \max_{u \in U}\big(\text{consumed}(u)\big)\Big)$$
  - **四类边界情形全覆盖**：
    1. *零租户*（`U = ∅`）：`remaining = T`；
    2. *单租户*（例如仅 `anonymous_default`）：等价继承原 NAS 单用户语义；
    3. *多租户*（例如租户 A 剩余 35 套、`<= THRESHOLD=40`，而租户 B 剩余 100 套）：由最紧张租户 A 的余量 `35` 触发 `compute_replenish_deficit(35) -> 65`，使先耗尽的高频用户不至于无题可抽；
    4. *完全耗尽*（某租户已消耗全部 `T` 套）：`remaining = 0`，`deficit = REPLENISH_TARGET`（`100`）；单测与仓储测试显式覆盖「双租户耗尽场景」。
- **B4（[`scheduler_main.py`](../../../backend/app/scheduler_main.py)）Local/NAS 与 S3 双模式分工（不新建复杂调度系统）**：
  - 复用现有 `scheduler_main.py`（进程级 `SCHEDULER_LOCK_KEY = 0x42345CED` 单例锁 + `AsyncIOScheduler`），引入配置项 `SCHEDULER_MODE`（`full` | `reclaim_only`；`STORAGE_BACKEND=local` 默认 `full`，`STORAGE_BACKEND=s3` 默认并强制 `reclaim_only`）：
    - **Local/NAS 模式（`STORAGE_BACKEND=local`, `SCHEDULER_MODE=full`）**：完整执行 `rollback_expired` + 多租户 `count_unsent` + 本地 `B2 generate_batch` 产题落盘至 `TRAINING_SETS_DIR`（需挂载共享训练包卷）；
    - **S3 模式（`STORAGE_BACKEND=s3`, `SCHEDULER_MODE=reclaim_only`）**：仅运行过期租约回收 `rollback_expired`（启动即跑 + 周期回收，例如可配 `LEASE_RECLAIM_INTERVAL_SECONDS`，复用现有 `AsyncIOScheduler`），**跳过 `count_unsent` 与 `generate_batch` 产题，且不校验、不依赖 `TRAINING_SETS_DIR`**。若运维误将 `STORAGE_BACKEND=s3` 与 `SCHEDULER_MODE=full` 组合，**`scheduler_main.py` 启动即 fail-closed 退出**（严禁本地产题与 S3 桶失步）；
    - **双层过期回收保障**：在 S3 模式下，B4 `reclaim_only` 定期物理清理不活跃用户的过期 `reserved` 行，叠加 `reserve_meta` 请求时对 `lease_expires_at <= now` 行的惰性原子覆写，保证过期租约 100% 可靠释放。
  - **S3 模式不宣称自动补货**：`DEPLOY_CLOUD.md` 与 Spec 明确声明 `STORAGE_BACKEND=s3` 仅支持**离线产题 → S3 先传后入库 → 线上预签名只读分发**（见 §3.3）。

### 5.3 并发控制与事务一致性说明

- **同用户抽题互斥**：`reserve_meta` 事务入口对目标租户获取 PostgreSQL **事务级咨询锁** `pg_advisory_xact_lock(hashtextextended('uts:' || $1, 0))`（单 64-bit 键带固定命名空间前缀 `'uts:'`，与进程锁 `0x42345CED..CF1` 均无静态冲突；仅同事务内有效并在 commit/rollback 时自动释放），防同一用户两条并发 `meta` 请求在 `SELECT` 间隙看到同一批未插入的稀疏缺省题而互相冲突或超额发题。
- **表约束与行锁兜底（纵深防御）**：除咨询锁外，所有写入路径（`reserve_meta` 使用 `INSERT ... ON CONFLICT (user_id, training_set_id) DO UPDATE ... WHERE status = 'reserved' AND lease_expires_at <= $now`；`confirm` 使用 `SELECT ... FROM public.user_training_sets ... FOR UPDATE`；`rollback_expired` 使用带条件的原子 `DELETE ... WHERE status = 'reserved' AND lease_expires_at < $1`）共同依靠 PostgreSQL 行锁、`PRIMARY KEY (user_id, training_set_id)` 及状态 `CHECK` 约束保证不出现双重激活或脏状态转换；即使发生 `reserve_meta` 过期覆写与 `rollback_expired` 并发碰撞，PostgreSQL 行级锁也确保其中一方安全序列化处理、绝不丢失已 `sent` 确认结果。
- **诚实边界声明**：`hashtextextended` 存在理论哈希碰撞概率（即不同 `user_id` 可能极罕见映射到同一 64-bit 锁键并发生短时串行等待，**仅影响轻微延迟、不影响数据正确性**），且所有用户仍共享同一连接池与共享缓冲池锁竞争，因此不宣称「不同用户绝对不存在任何锁键碰撞或数据库资源争用」。

### 5.4 迁移、回滚安全与部署切换顺序

1. **参数化合法遗留租户标识（前向与回滚单源一致）**：
   - `0007/forward.sql` 与 `0007/rollback.sql` 均通过会话 GUC 参数动态解析历史单租户归属（而非写死 `'anonymous_default'`）：
     `COALESCE(NULLIF(current_setting('kline.legacy_tenant', true), ''), 'anonymous_default')`，并在事务起始处以 `DO $$` 校验其严格匹配 `^[A-Za-z0-9._:@-]{1,128}$`（非法字符/超长立即 `RAISE EXCEPTION`）。
   - 并在 `0007/README.md`、`DEPLOY_CLOUD.md` 及运行期文档中显式约束：若现网定制了非默认值 `DEFAULT_TENANT_ID`，操作员在执行 `forward.sql` 与 `rollback.sql` 时**必须**通过同一 `kline.legacy_tenant` 参数（如 `PGOPTIONS="-c kline.legacy_tenant=..."` 或 `SET LOCAL`）绑定同一租户值；应用启动/回滚前若因参数错配留下不同 `user_id` 行，`rollback.sql` 将 fail-closed 拦截。
2. **非破坏性前向迁移（`0007/forward.sql`，无 `IF NOT EXISTS` fail-closed）**：
   - 创建 `public.user_training_sets` 及其全部约束、索引、列注释。
   - **历史进度无损回填**：将现网 `public.training_sets` 中所有 `status IN ('reserved', 'sent')` 行以解析得到的 `<legacy_tenant>` 回填插入 `public.user_training_sets`（`leased_at = COALESCE(reserved_at, NOW())`）。对新库仅含全 `unsent` 行，回填影响 0 行、零副作用。
3. **Fail-Closed 破坏前回滚守卫（`0007/rollback.sql`）**：
   - 在执行任何回写或 `DROP TABLE` 前，**同时核查两项无损边界**；任一命中即 `RAISE EXCEPTION` 中止整事务回滚：
     1. 存在非本次回滚目标遗留租户的数据：`EXISTS (SELECT 1 FROM public.user_training_sets WHERE user_id <> <legacy_tenant>)`（防静默丢失多用户进度或误用错误 `kline.legacy_tenant` 执行回滚）；
     2. 存在任何已进入 `completed` 终态的数据：`EXISTS (SELECT 1 FROM public.user_training_sets WHERE status = 'completed')`（因旧版 `public.training_sets` 无 `completed` 状态与 `completed_at` 列，无法无损写回，强行回滚会抹除完成历史或误恢复为可重抽状态）。
   - 仅当库中至多只存在 `<legacy_tenant>` 的 `reserved`/`sent` 行时，才将租约状态精准对齐回写 `public.training_sets`（其余行复原 `unsent`）后安全执行 `DROP TABLE public.user_training_sets`。
4. **无双写受控部署切换顺序**：
   - `user_training_sets` 上线即成为**唯一权威租约状态源**。
   - 切换顺序：停止旧版 `api` 与旧版 `b4-scheduler` → 备份 PostgreSQL → 执行 `0007/forward.sql` 与 P6b 结构门禁 → 启动新版 `api` 与新版 `b4-scheduler`。
   - **运行期 Schema 门禁（fail-closed）**：当设置 `DATABASE_URL` 时，`app/main.py` 与 `app/scheduler_main.py` 在 startup 阶段显式检查 `to_regclass('public.user_training_sets') IS NOT NULL`；未完成 `0007` 迁移时直接拒绝启动，彻底防止旧库配新代码、或新旧版服务混跑写入不一致表。
5. **真库演练 & Option A Schema Smoke CI / Pilot 5 表目录指纹同步**：
   - 新增 `0007/rehearse.sh`（遵守 [`test_migrations.py`](../../../backend/tests/test_migrations.py) `${VAR}` 花括号规范），使用真 `postgres:15.12` 容器完整演练 5 项场景：① 默认 `'anonymous_default'` 下 `0006` 混合状态（`unsent`/`reserved`/`sent`）无损 forward + P6b 通过 + 隔离查询校验；② 定制 `kline.legacy_tenant`（如 `'nas_legacy_01'`）的 forward 与配对无损 rollback 验证；③ 注入非遗留租户行验证 `rollback.sql` 明确 `RAISE EXCEPTION` 阻断；④ 即使仅在遗留租户下注入 `status = 'completed'` 行，同样验证 `rollback.sql` 在破坏性 DDL 前 fail-closed 阻断；⑤ 清理阻断条件后安全 rollback 回写对齐及二次 forward 幂等收口。
   - **Option A 同步范围**：在后续实施阶段同步更新：[`backend/sql/schema.sql`](../../../backend/sql/schema.sql)、[`docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql`](../../../docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql)、[`.github/workflows/schema-smoke.yml`](../../../.github/workflows/schema-smoke.yml)，以及 [`backend/qmt_pilot_db.py`](../../../backend/qmt_pilot_db.py) 与 [`backend/tests/fixtures/business_catalog_fingerprint.txt`](../../../backend/tests/fixtures/business_catalog_fingerprint.txt)：
     - **关键修复（5 表指纹全覆盖）**：必须将 `public.user_training_sets` 显式纳入 `qmt_pilot_db.py::_BUSINESS_CATALOG_FINGERPRINT_SQL` 的 `ARRAY[to_regclass(...)]` 检查集合（与既有 4 张业务表 `stocks`、`klines`、`stock_coverage`、`training_sets` 合并升级为 **5 张业务表契约**），并在 `PILOT_REQUIRED_TABLES` / `PILOT_RESET_TABLES`（截断序优先从表 `public.user_training_sets` 后置主表）与 `pilot_init.sh`（最小权限角色授权）同步纳入 `user_training_sets`；
     - 在真实 PostgreSQL 15.12 上重新计算 5 表 `CANONICAL_BUSINESS_CATALOG_SHA256` 与 `business_catalog_fingerprint.txt` 基准值，并新增单元测试/集成变异测试，确认篡改 `user_training_sets` 任意列、CHECK 约束、主键或索引定义都会改变指纹并触发 fail-closed 拦截。
6. **既有复位脚本（P15 / `generate_rebuild_sql.py` 家族）与 `0006` 演练切换边界**：
   - **P15 复位与 `generate_rebuild_sql.py` 家族**：同步升级 [`docs/runbooks/2026-08-24-qmt-nas-p15-reset-training-sets.sql`](../../../docs/runbooks/2026-08-24-qmt-nas-p15-reset-training-sets.sql) 与 [`backend/generate_rebuild_sql.py`](../../../backend/generate_rebuild_sql.py)（含对应 P15 SQL 生成模板、pglast AST 检验与单测）：
     - 当 `to_regclass('public.user_training_sets') IS NOT NULL`（即已迁移 `0007+` 库）时，事务首条锁定同时排他锁两张表：`LOCK TABLE public.training_sets, public.user_training_sets IN ACCESS EXCLUSIVE MODE;`；
     - **Fail-Closed 多租户与终态阻断**：按与 `0007` 相同且经正则校验的 `COALESCE(NULLIF(current_setting('kline.legacy_tenant', true), ''), 'anonymous_default')` 核查，若 `public.user_training_sets` 中存在任意 `user_id <> <legacy_tenant>` 或 `status = 'completed'` 行，**立即 `RAISE EXCEPTION` 整事务中止**（绝不允许历史 3 行复位脚本绕过从表或静默清除多用户/已完成记录）；
     - 通过七元组与守卫核验后，同步删除/清理 `public.user_training_sets` 中关联 `p15_targets` 的租约行并复位 `public.training_sets` 遗留租约列，断言两表均已安全归位后方输出 `P15 GATE PASS`；当 `to_regclass('public.user_training_sets') IS NULL` 时保留对纯 `0006` 历史库的兼容。同步更新 [`.github/workflows/schema-smoke.yml`](../../../.github/workflows/schema-smoke.yml) 的 `kt_p11_p15_smoke` 步骤，验证 `user_training_sets` 租约清理及多租户/`completed` 行 fail-closed 拦截。
   - **`0006` 演练基线锚定（沿用 `0006` 锚定 `b9ceb359` 的仓内先例）**：[`backend/sql/migrations/0006_training_sets_relative_file_path/rehearse.sh`](../../../backend/sql/migrations/0006_training_sets_relative_file_path/rehearse.sh) 与 `schema-smoke.yml` 的 `0006` 演练步骤将「post-0006 态」的 P6b（63 项）与 4 表目录指纹比对锚定至 `0006` 基线提交 `506f9c80`（通过 `git show 506f9c80:...` 检验，避免新 5 表 P6b/指纹与旧 4 表 `0006` 跨代报错或比较不同世代架构）；而 HEAD 当前 5 表 P6b、`business_catalog_fingerprint.txt` 与 `CANONICAL_BUSINESS_CATALOG_SHA256` 则由新增的 `0007/rehearse.sh` 与 `schema-smoke.yml` `0007` 演练步从 `506f9c80` 演进到 HEAD `schema.sql` 完整校验。

---

## 6. `CONTRACT_VERSION` M0.1 合规同步规范（方案 B）

### 6.1 基线核查与方案选型结论（无新增治理例外）

依据仓内权威契约 [`kline_trainer_modules_v1.4.md`](../../../kline_trainer_modules_v1.4.md#L135-L149) 与 [`docs/governance/m01-schema-versioning-contract.md`](../../../docs/governance/m01-schema-versioning-contract.md#L98-L119) §Bump 策略 A 类条款：**任何 PostgreSQL DDL（新表/新约束）或 OpenAPI REST 契约变更均必须同步升级顶层 `CONTRACT_VERSION`**。

经核实当前基线与并行工作区状态，采用**方案 B（遵循 M0.1 直接完整升级）**完全可行且无并行冲突：
1. **实际基线核验**：最新 `origin/main`（`506f9c80`）已包含 PR #281 合入，当前仓内 `CONTRACT_VERSION = "1.19"`，因此从真实基线递进的合法下一版本为 **`"1.20"`**（注：本版本号基于 `origin/main@506f9c80` 实测确定，不预占未来未定义 PR 的版本号）。
2. **并行工作区零冲突核验**：同仓库并行 `轨道B`（`fix/device-ux-appearance-bounce-continuity`）全部改动仅涉及 UI / Catalyst / 键盘翻页与 `.github/scripts/catalyst-*`，与 `Models.swift`、`m01-schema-versioning-contract.md`、`qmt_pilot_db.py` 及 `CONTRACT_VERSION` 测试断言**零文件交集**；同时用户已授予 `ios/**` 严格限定的方案 B 同步例外，因此**无需在 M0.1 新增任何临时并行隔离例外**。

### 6.2 `CONTRACT_VERSION` 全部真实消费者与授权边界（严禁漏改或越界）

实施方案 B 时，**必须一次性同步全部三方代码、测试断言与权威文档**（严禁仅改 `Models.swift` 或遗漏 `M01MatrixSyncGuardTests.swift` 等版本守卫）：

| 所属域 | 精确目标文件 | 同步变更内容 | 边界约束 |
|---|---|---|---|
| **Swift 契约与测试**（`ios/` 有限授权） | [`ios/Contracts/Sources/KlineTrainerContracts/Models/Models.swift`](../../../ios/Contracts/Sources/KlineTrainerContracts/Models/Models.swift) | `CONTRACT_VERSION = "1.19"` → `"1.20"` | **仅改此版本常量**；不触碰模型业务字段、UI、网络或 P0-3 代码 |
| | [`ios/Contracts/Tests/KlineTrainerContractsTests/ModelsTests.swift`](../../../ios/Contracts/Tests/KlineTrainerContractsTests/ModelsTests.swift)、`Drawing/CycleFibTimeRulerIntegrationTests.swift`、`Render/RenderStateBuilderTests.swift` | 直接引用/断言 `"1.19"` 的 `CONTRACT_VERSION` 测试期望同步为 `"1.20"` | 仅同步版本常量断言 |
| | [`ios/Contracts/Tests/KlineTrainerPersistenceTests/GoldenWavePersistenceRoundtripTests.swift`](../../../ios/Contracts/Tests/KlineTrainerPersistenceTests/GoldenWavePersistenceRoundtripTests.swift)、`PolylinePersistenceRoundtripTests.swift` | 同上 `"1.19"` → `"1.20"` | 仅同步版本常量断言 |
| | [`ios/Contracts/Tests/KlineTrainerPersistenceTests/M01MatrixSyncGuardTests.swift`](../../../ios/Contracts/Tests/KlineTrainerPersistenceTests/M01MatrixSyncGuardTests.swift) | 将期望矩阵字典中的顶层标识 `"\"1.19\""` → `"\"1.20\""`，PostgreSQL migration id → `0007_multi_tenant_user_training_sets` | 同步保持 Swift 与 Python 矩阵守卫双向真校验 |
| **明确禁改（Swift / CI）** | `AppDBMigrations.swift`、`Migration0012Tests.swift`、`SessionPeriodCoordinatorIntegrationTests.swift`、`.github/scripts/catalyst-*-baseline.txt` | **保持原样不动**：历史迁移 ID `0012_v1.19_trainingset_clock` 与 `v1.19` 历史数据夹具按 M0.1 永久冻结 | Swift `app.sqlite` DDL 未改变；不改变测试数量或 Catalyst 基线 |
| **后端与工具链**（`backend/`） | [`backend/qmt_pilot_db.py`](../../../backend/qmt_pilot_db.py) | `CONTRACT_VERSION = "1.20"` + 5 表目录指纹更新 | 同步更新 Pilot 闸门与 Reset 表清单 |
| | [`backend/publish_manifest.py`](../../../backend/publish_manifest.py) | docstring 版本示例注记同步 | 逻辑继续自动引用 `qmt_pilot_db.CONTRACT_VERSION` |
| | [`backend/tests/test_frozen_contract_texts.py`](../../../backend/tests/test_frozen_contract_texts.py)、`test_publish_bundle.py`、`test_qmt_pilot_db.py` | 同步 `EXPECTED_CONTRACT_VERSION = "1.20"`（`:40`）、`modules` live 声明断言 `CONTRACT_VERSION = "1.20"`（`:311`）、PG 迁移 id `0007_multi_tenant_user_training_sets`（`:315`）、自测矩阵/fixture（`:433-434,445` 等）与 bundle/pilot 测试断言；保留既有 C1.5 历史断言不变 | 保持全部 frozen text 与 v3 守卫强断言，零弱化 |
| **权威冻结文档** | [`docs/governance/m01-schema-versioning-contract.md`](../../../docs/governance/m01-schema-versioning-contract.md)、[`kline_trainer_modules_v1.4.md`](../../../kline_trainer_modules_v1.4.md) | 两份矩阵表同步升级为 `"1.20"` + `0007_multi_tenant_user_training_sets`；同步分类更新 `kline_trainer_modules_v1.4.md` 全部活态声明：**① `:144-145` 矩阵行**升级为 `"1.20"` / `0007_multi_tenant_user_training_sets`；**② `:146` `PRAGMA user_version=3` 备注**保留历史 C1.5 上下文同时标注当前已随 P0-2 升至 `"1.20"`（保持 `test_frozen_contract_texts.py:307` 的恰好 3 处 `v3` 引用计数不变）；**③ `:2239` 冻结清单 live 声明**升级为 `CONTRACT_VERSION = "1.20"`（保留 `[2, 3]` 与历史 C1.5 说明、补充 P0-2 演进备注）以真实满足 `:311` 守卫；`m01` 增补正式版本演进记录条目 | `APP_SCHEMA` (`0012_v1.19_trainingset_clock`)、训练包 `3` 与 Swift `M0.3=1.6` 维持原样 |

**Option B 消费者全集分类补充（严禁盲目全局替换 `"1.19"`）**：
- **动态引用无需改字面量的消费者**（自动随 `CONTRACT_VERSION` 常量生效）：`backend/publish_export.py`、`backend/qmt_pilot_report.py`、`backend/tests/p3_test_helpers.py`、`backend/tests/publish_compose_e2e.py`、`backend/tests/test_qmt_pilot.py`、以及 Swift `SettingsPanel+Recovery.swift`。
- **明确冻结保持原样的历史文本/夹具**：历史 GRDB migration id `0012_v1.19_trainingset_clock`、M0.1 既有版本演进历史条目、历史 C1.5 收敛叙事与旧验收报告、以及已采集的 Catalyst 基线夹具（不得误删或篡改历史记录）。

### 6.3 跨系统兼容矩阵、切换影响与 P0-3 后续范围

| 维度 | P0-2 升级后状态 | 运行期 / CI 真校验机制 | 对既有/后续组件兼容影响 |
|---|---|---|---|
| 顶层 `CONTRACT_VERSION` | **`"1.20"`**（M0.1 原生合规，无例外） | `Models.swift`、`qmt_pilot_db.py`、`m01`、`modules` 四方一致校验（Swift `M01MatrixSyncGuardTests` + Python `test_frozen_contract_texts.py`） | 全仓库版本契约单源真一致 |
| PostgreSQL DDL | **`0007_multi_tenant_user_training_sets`** | API / B4 启动校验 `user_training_sets`；P6b 5 表形态核查；`schema-smoke.yml` 真 PG 15.12 演练 | 须停服升级 `0007` 后启动新版服务 |
| OpenAPI 规范 | **`1.5`** | `test_openapi.py` 校验 3.0.3 合法性、Bearer / 422 / 429 / 405 与既有 fixtures | 公网多租户 API 完整入档 |
| 训练包 `.zip` / `app.sqlite` / `M0.3` | **`v3` / `0012_v1.19_trainingset_clock` / `1.6`（不变）** | 既有 v3 与 GRDB 守卫全保留 | 零用户本地数据迁移 |
| 现网已装 `"1.19"` iOS App（NAS） | **前向兼容、继续直连工作** | `DefaultAPIClient.swift` 不在 HTTP 报文发送或断言 `CONTRACT_VERSION` | 内网 `AUTH_MODE=legacy_compat` 下零改动无缝抽题下载；不可接入公网 `strict` |
| Pilot DB / Report / Bundle / Manifest | **Fail-Closed 切换**（同历史 `"1.17"->"1.18"` 切代策略） | `publish_export.py` 与 `publish_manifest.py` 拒绝 `"1.19"` 产物；旧 Pilot DB 因版本与 5 表 SHA 双重阻断 Fail-Closed | 重用旧 Pilot DB 时须由操作员显式执行 `--reset` 初始化 |

- **P0-3 后续收敛范围（已极简化）**：由于方案 B 已在 P0-2 依法完成顶层 `CONTRACT_VERSION` 与 `0007` 的合规同步，P0-3 启动后只需按 OpenAPI `1.5` 推进 iOS 客户端认证、注册/登录账号系统、`POST /training-sets/meta`、`lease_id` 携带、`307`/`mode=json` 适配及生产退役 `legacy_compat`，不再背负版本回填与治理例外还债包袱。

---

## 7. 生产级基础设施、限流、探针与安全配置

### 7.1 单进程内有界限流中间件

- **实现范围与定位**：在 API 进程内以轻量内存滑动窗口 / 固定窗口计数器实现（零 Redis 新增依赖），由环境变量开关（`RATE_LIMIT_ENABLED=true/false`）与限额配置控制（按客户端来源 IP 与已识别 `user_id` 双维度分别计数，`/health`、`/healthz`、`/readyz` 探针默认豁免以防被负载健康检查误杀）。超限统一返回 HTTP `429 {"error": "rate_limited"}` + `Retry-After`（与现有 iOS [`DefaultAPIClient.swift`](../../../ios/Contracts/Sources/KlineTrainerPersistence/DefaultAPIClient.swift) 把 `429` 映射为可重试错误保持兼容）。
- **防内存无限增长与饱和兜底策略（有界且不放行/不驱逐）**：限流状态桶采用带最大槽位上限（如 `MAX_RATE_LIMIT_BUCKETS` 默认 `10000`）与先过期回收机制。当已清理过期条目后活跃桶数仍达到 `MAX_RATE_LIMIT_BUCKETS` 上限时：**绝不驱逐活跃用户的现有计数桶**（防攻击者用海量伪造源 IP 冲刷重置正常/攻击IP限额），也**绝不静默放行未跟踪请求**——所有无法新建独立槽位的新键值一律归并至定容共享溢出桶（`__overflow_ip__` / `__overflow_user__`）执行保守共享配额，既把内存死死锁在 O(`MAX_RATE_LIMIT_BUCKETS`) 上限内，又防止高基数洪泛旁路限流。
- **可信代理源边界、Caddy 边缘拓扑与异常 XFF 防护（严禁仅凭布尔开关决定信任头）**：
  - 定义 `RATE_LIMIT_TRUSTED_PROXIES`（支持逗号分隔 IP/CIDR 白名单，**默认空**）。
  - **边界网关剥离（Caddy 拓扑）**：在 `backend/Caddyfile` 反向代理模板中保持 Caddy 默认空 `trusted_proxies`，由 Caddy 在公网边缘**覆写/剥离客户端自带不可信 `X-Forwarded-For`**并写入经验证的直连对端 IP 后再转发至内部 `api:8000`；`api` 容器仅将 Docker 内部代理网关网段纳入 `RATE_LIMIT_TRUSTED_PROXIES`。
  - **确定性解析与畸形/超长 `X-Forwarded-For` 处理**：
    - 当底层 TCP peer IP（`request.client.host`）不在 `RATE_LIMIT_TRUSTED_PROXIES` 时，**无条件忽略** `X-Forwarded-For` / `X-Real-IP` 并直接使用 TCP peer IP，彻底阻断公网直连或旁路请求伪造限流头绕过；
    - 当 TCP peer 命中可信代理网段时，先强制限制 `X-Forwarded-For` 总长（`<= 2048` 字节）与跳数（`<= 32` 跳），再自右向左跳过可信代理 CIDR 并校验首个非可信源为合法 IP 地址（`ipaddress.ip_address`）；一旦遇到**超长、超跳数、空值或无法解析的非法 IP 片段**，不崩溃、不放行、不将未校验原串作无限维度键，而是统一路由至基于可信 peer 的有界保守降级桶（`malformed_xff:<peer_ip>`）。
  - 单测须覆盖：正常放行与 429 触发、桶饱和时活跃桶不被驱逐、溢出桶保守限流、超长/畸形 `X-Forwarded-For` 处理，以及未命中白名单的恶意直连伪造头攻击。
- **多 Worker / 多实例明确限制**：必须在 Spec 与 `DEPLOY_CLOUD.md` 中明确标注——本实现为**单进程内存状态**；若启动多个 uvicorn worker（`--workers > 1`）或多副本容器，实际允许速率会按进程数乘倍且单进程状态不共享。因此 P0-2 `docker-compose.prod.yml` 默认配置单 worker 运行，并记录「多实例水平扩容时须外置限流存储或上移网关层限流」的已知限制。

### 7.2 三端点健康/就绪探针分工与诚实声明

- **`GET /health`**（既有保留）：维持 `200 {"status": "ok", "repository": "asyncpg" | "inmemory"}` 原样不变，保证现有客户端与 runbook 兼容。
- **`GET /healthz`**（新增 Liveness）：纯进程存活检查，不依赖数据库或磁盘，返回 `200 {"status": "ok"}`。
- **`GET /readyz`**（新增 Readiness）：
  - 启用 `DATABASE_URL` 时执行真实数据库探针（带短超时，如 2 秒）`SELECT 1` 并核验 `to_regclass('public.user_training_sets') IS NOT NULL`；未启用 DB（如本地测试 InMemory 模式）时如实报告 `"database": "inmemory"`。
  - **存储就绪检查的诚实边界**：
    - `LocalStorageProvider`：检查 `TRAINING_SETS_DIR` 已配置、可读且目录身份（device/inode）与启动期一致；
    - `S3CompatibleStorageProvider`：核验客户端配置参数（bucket / endpoint / region / presign TTL / 静态凭据结构 / strict 模式 HTTPS 校验）已完成合法初始化并标注 `"storage": "s3_configured"`。**绝不宣称 `/readyz` 验证了真实远端对象存储网络可达性或桶访问权限，亦不将其作为「S3 存储必定可下载」的流量放行门禁**——不在高频 `/readyz` 探针中触发远端 S3 `HeadBucket` 网络请求（避免高并发探针引入延迟抖动、云 API 请求计费或雪崩）。同时在 `DEPLOY_CLOUD.md` 中单独提供运维级 S3 连通与抽样取包冒烟校验命令，并在本地自动化测试中覆盖 MinIO 宕机时 `/readyz` 如实仅作配置态报告及下载路径的失败表现。
  - 任一检查项失败返回 `503 {"status": "not_ready", ...}`；全部满足返回 `200`。

### 7.3 容器编排、反向代理与 `.env` / 部署文档

- **保留 [`backend/docker-compose.yml`](../../../backend/docker-compose.yml) 兼容 NAS 现状**：继续兼容 `docker compose up`，`DATABASE_URL` 与 `TRAINING_SETS_HOST_DIR` 必填检查不变，在 `api` 服务环境变量中显式绑定过渡期兼容参数 `AUTH_MODE: "legacy_compat"`、`LEGACY_COMPAT_ACKNOWLEDGED: "true"`、`ALLOW_LEGACY_GET_META: "true"`、`ALLOW_LEGACY_LEASELESS_DOWNLOAD: "true"`，并严格维持 `127.0.0.1` 回环绑定（禁止暴露给公网）。
- **新增生产模板 `backend/docker-compose.prod.yml` + `backend/Caddyfile`**：
  - 显式 `name: kline-trainer-prod`；全部拉取型镜像（`postgres:15.12`、`caddy`、可选 MinIO）均使用**精确版本号 + 多架构 `@sha256:` digest** 锁定，禁用 `:latest`。
  - **网络隔离与安全硬编码（公网模板不可降级、不直接暴露 DB 与内部服务）**：`db`、`api` 与 S3 过期租约回收服务 `scheduler`（运行 `python -m app.scheduler_main`，硬编码 `SCHEDULER_MODE: "reclaim_only"`，无需挂载 `TRAINING_SETS_DIR`）仅挂载于内部 bridge 网络，**不配置任何 `ports:` 宿主机暴露**；仅 `caddy` 反向代理容器对宿主机开放 `80`/`443` 端口转发到内部 `api:8000`；在 `api` 环境区块中**直接硬编码** `AUTH_MODE: "strict"`、`ALLOW_LEGACY_GET_META: "false"`、`ALLOW_LEGACY_LEASELESS_DOWNLOAD: "false"`、`LEGACY_COMPAT_ACKNOWLEDGED: "false"`、`RATE_LIMIT_ENABLED: "true"`、`S3_ALLOW_INSECURE_HTTP: "false"`，强制校验 `AUTH_JWT_SECRET` 必填。除 YAML 结构测试外，必须通过 `docker compose -f docker-compose.prod.yml config` 对**恶意覆盖 `.env`**（如试图注入 `AUTH_MODE=legacy_compat` / `RATE_LIMIT_ENABLED=false`）验证最终渲染配置仍保持严格模式与限流开启。
  - **可选本地 S3 联调 Profile（`profiles: ["local-s3"]`）**：包含 digest 锁定的本地 MinIO 服务（端口**仅绑 `127.0.0.1`**）及配套本地初始化桶/验证脚本，零云花费实现 `StorageProvider=s3` 预签名 `307` 与 `mode=json` 端到端全链路测试。为守住 `docker-compose.prod.yml` 默认服务的 `S3_ALLOW_INSECURE_HTTP: "false"` 硬编码底线，宿主机侧 pytest/联调脚本通过环回 `http://127.0.0.1:9000` 访问 MinIO（符合 `strict` 模式环回本地例外），容器内全链路测试若需直连非环回 `http://minio:9000` 则必须使用独立仅限本地的 compose override（严禁在 `docker-compose.prod.yml` 默认配置开放 `S3_ALLOW_INSECURE_HTTP`）。
- **环境变量覆盖率扩展与部署文档**：
  - 扩展 [`backend/tests/test_env_example_coverage.py`](../../../backend/tests/test_env_example_coverage.py) 的发现扫描器，除扫描 Python/Shell 消费者外，**纳入扫描 `backend/docker-compose.yml`、`backend/docker-compose.prod.yml` 与 `backend/Caddyfile` 的全形态变量占位**：
    - Compose 文件：解析标准 `${VAR}` 以及全部常见默认值/必填校验/替代值修饰符形态 `${VAR:-default}`、`${VAR-default}`、`${VAR:?err}`、`${VAR?err}`、`${VAR:+alt}`、`${VAR+alt}`（及裸 `$VAR`），同时**显式剔除容器运行时双美元转义 `$${...}`**（如 `docker-compose.yml:52` 中的 `$${POSTGRES_USER}` / `$${POSTGRES_DB}`）；
    - Caddyfile：解析 `{$VAR}` 及带默认值形态 `{$VAR:default}`；
    - 并在 `test_env_example_coverage.py` 中新增专用扫描单测夹具，实际证明能检出 `DB_BIND_HOST`、`API_BIND_HOST`、`DATABASE_URL`、`TRAINING_SETS_HOST_DIR` 与 Caddy 默认占位变量，同时忽略 `$${POSTGRES_USER}` / `$${POSTGRES_DB}`；再将全部变量补齐至 [`backend/.env.example`](../../../backend/.env.example)（附中文注释）或 `OUT_OF_SCOPE_KEYS`，确保双向等式 `discovered == ENV_FILE_KEYS | OUT_OF_SCOPE_KEYS` 与 `ENV_FILE_KEYS <= env_example_keys` 严格成立。
  - 新增 [`backend/DEPLOY_CLOUD.md`](../../../backend/DEPLOY_CLOUD.md)：给出简洁的环境变量驱动部署步骤、明确声明本模板**不构成云资源采购或上线授权**、声明 S3 模式为只读预签名分发及先传对象后入库的离线发布顺序、给出独立 S3 连通冒烟校验方法、标明非 MinIO 厂商（阿里云 OSS / 腾讯云 COS / R2 / AWS S3）配置参数为协议模板待 `P0-4` 实测、并附上从单机 NAS 迁移到云的停机切换核对步骤。

---

## 8. 风险、验收标准与验证策略

### 8.1 关键风险与缓解

| 风险 | 严重度 | 缓解策略 |
|---|---|---|
| `legacy_compat` 或明文 HTTP S3 意外配置到公网导致无认证旁路或凭证暴露 | Critical | 双重门控（`LEGACY_COMPAT_ACKNOWLEDGED=true`）、生产 Compose 直接硬编码禁用 compat 并以有效渲染配置反制恶意 `.env`、`strict` 下强制非环回 S3 使用 HTTPS、任何无效/空 `Authorization` 头或 `sub == DEFAULT_TENANT_ID` 必返 `401` |
| `0007` 回滚参数错配或误删多用户/已 `completed` 进度 | Critical | `forward.sql` 与 `rollback.sql` 共用校验过格式的 `kline.legacy_tenant` 参数；`rollback.sql` 破坏前校验存在 `user_id <> <legacy_tenant>` 或 `status = 'completed'` 即 `RAISE EXCEPTION` 中止；`rehearse.sh` 全场景真库实测 |
| `S3` 预签名被已确认用户重签、或 DB 目录存在而 S3 缺包 | High | `sent`/`completed` 状态在标准下载路径一律返回 `409 lease_expired`；TTL 硬截断 `<= lease_expires_at - now`；强制「先传并校验 S3 对象、后写 DB」发布顺序；B4 `reclaim_only` + 惰性覆写保证过期释放 |
| `307` 重定向将 Bearer Token 带给第三方桶或头丢失导致验签失败 | High | 测试显式验证 `Authorization` 跨域剥离；不假定 S3 200 带自定义校验头，以 `/meta` CRC32 与显式 `mode=json` 为依据 |
| 新增 `user_training_sets` 缺乏 Pilot 目录指纹守卫或 FK 变更打断 Pilot | Medium | 按方案 A 将 `user_training_sets` 纳入 `_BUSINESS_CATALOG_FINGERPRINT_SQL`（5 表契约），在真 PG 15.12 重新生成 P6b、指纹、`qmt_pilot_db.py` 与 `schema-smoke.yml`，并加从表结构漂移变异测试 |
| `X-Forwarded-For` 畸形/超长伪造或限流表饱和绕过限流 | Medium | `Caddyfile` 边缘覆写 `XFF`、`RATE_LIMIT_TRUSTED_PROXIES` 默认空；超限饱和启用共享溢出桶（不驱逐活跃桶、不放行）；畸形/超长 `XFF` 落保守降级桶 |

### 8.2 可量化验收标准（Definition of Done）

1. **边界零越界与方案 B 合规**：`git diff --name-only origin/main...HEAD` 仅包含 `backend/**`、`docs/**`、`kline_trainer_modules_v1.4.md`、`.github/workflows/schema-smoke.yml` 及 **§6.2 明确列举的 `ios/Contracts/` 版本常量与直接关联测试断言文件**；绝对不修改 iOS UI/业务逻辑/账号/网络代码、`0012_v1.19_trainingset_clock`、`.github/scripts/catalyst-*`、其它无关 CI 与 `轨道B`。
2. **多租户隔离、并发与 B4 双模式**：pytest 单元测试与真实 PG 15.12 验证证明两用户抽取互不冲突、`PRIMARY KEY(user_id, training_set_id)` 生效、`confirm` 跨租户返 `409`、同 lease 幂等重入返 `200`、并发 `reserve_meta` 不超额发题；覆盖 **双租户耗尽触发补货** 测试、`STORAGE_BACKEND=s3` + `SCHEDULER_MODE=reclaim_only` 定期回收（无需 `TRAINING_SETS_DIR`）及 `s3 + full` 启动 fail-closed 测试；验证 **5 表 Pilot 目录指纹**在 `user_training_sets` 列/约束/索引被篡改时 fail-closed。
3. **存储抽象、HTTPS 边界与本地 MinIO 联调**：pytest 离线验证 `LocalStorageProvider` 与 `S3CompatibleStorageProvider` TTL 截断、`sent` 拒签、`strict` 非环回禁止 `http://`、日志零凭据/完整预签名 URL 泄露；本地 Docker MinIO 实测通过 `307` 重定向下载、跨域无 Bearer 泄露、端到端 `.zip` 字节与 `content_hash` 一致，以及 MinIO 不可达时 `/readyz` 诚实行为与下载失败处理。
4. **认证、限流与编排安全**：
   - `strict` 模式下仅在缺少认证或认证无效（含缺失 header、空字符串 header、空 `Bearer `、错签名、`alg=none`、过期、缺 `sub`、不匹配 `iss`/`aud`、非法字符 `sub`、`sub == DEFAULT_TENANT_ID`）均返 `401`，`GET /training-sets/meta` 返 `405` + `Allow: POST`，参数错/缺 `lease_id` 返规范 `422 {"error": "validation_error"}`；
   - `legacy_compat` 下**仅当请求完全不携带 `Authorization` 头时**映射至 `DEFAULT_TENANT_ID`，一旦携带任何空/格式错/无效 `Authorization` 头必返 `401`；并新增回归测试完整重放现有 [`DefaultAPIClient.swift`](../../../ios/Contracts/Sources/KlineTrainerPersistence/DefaultAPIClient.swift#L48-L80) HTTP 序列（`/health` → `GET /meta` → 无 `lease_id` `/download` → `/confirm`）；
   - 限流单测覆盖 429 触发、桶饱和时活跃桶不驱逐且进入溢出桶、畸形/超长 `X-Forwarded-For` 处理、可信代理 CIDR 与恶意直连伪造头拦截；
   - `docker compose -f backend/docker-compose.prod.yml config` 在注入恶意降级 `.env` 情况下仍输出硬编码 `AUTH_MODE: strict` 与 `RATE_LIMIT_ENABLED: "true"`；扩展后的 `test_env_example_coverage.py`（含 `:-` / `:?` / `{$VAR:default}` 扫描夹具与 `$${...}` 转义排除测试）双向精确通过；`/health`、`/healthz`、`/readyz` 行为与测试一致。
5. **迁移演练、P15/0006 兼容、契约验证与分平台 CI 口径**：`0007/rehearse.sh` 在真实 PG 15.12 上通过全部 5 项场景（默认租户、定制 `kline.legacy_tenant`、非遗留租户阻断回滚、`completed` 状态阻断回滚、安全回滚与再迁移）；`0006/rehearse.sh` 锚定 `506f9c80` 历史快照演练通过；P15 复位与 `generate_rebuild_sql.py` 校验通过（含从表清理与多租户/`completed` 阻断）；**Linux CI（`backend-tests.yml`，全特性环境）** 下全量 `pytest backend/tests/` **0 失败且 0 skipped**，**本地 macOS 工作区**下 `pytest backend/tests/` **0 失败且 skipped 仅限已登记的 `sys.platform != "linux"` 守卫**（如 `backend/tests/test_nas_expose_watchdog_flock.py`）；`swift test` 在 `ios/Contracts` 验证 `CONTRACT_VERSION = "1.20"` 与 `M01MatrixSyncGuardTests` 全绿；`./scripts/quality-check.sh --incremental --python --shell` 复核通过；PR 描述附带非程序员可执行中文验收清单。

### 8.3 遗留与后续收口项（Explicit Residuals）

- `P0-3` 账号系统与 iOS 客户端升级（按 OpenAPI `1.5` 接入认证、`POST /training-sets/meta`、`lease_id` 下载、`307`/`mode=json` 并在生产退役 `legacy_compat`；`CONTRACT_VERSION = "1.20"` 已在 `P0-2` 按 M0.1 完成同步，不再遗留版本债务）；
- 非 MinIO 公有云对象存储（阿里云 OSS / 腾讯云 COS / Cloudflare R2 / AWS S3）兼容性待 `P0-4` 实测确认；
- 单进程限流多副本扩容限制与直接依赖传递锁（lockfile）按既有约定留待后续按需演进。
