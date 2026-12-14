# Migration `0009_apple_auth_and_outbox` — 切流、独立 Scheduler 启动与离线回滚运维手册

本迁移在 `0008_auth_core`（`a145a51e`）基础上放宽 `public.users` 可空约束以支持纯 Apple 登录，并严格新增 3 张持久化表：
- `public.user_identities`（含属主序列 `public.user_identities_id_seq`）
- `public.apple_auth_challenges`
- `public.apple_revocation_outbox`
以及 `IMMUTABLE` 校验函数 `public.is_valid_apple_revocation_credentials(jsonb)`。

---

## 一、两阶段前向切流规程（`WP-B1 -> WP-B2`，严禁乱序）

`WP-B1` 与 `WP-B2` 的 `scheduler_main` 共用同一数据库单例咨询锁 `SCHEDULER_LOCK_KEY`（`pg_try_advisory_lock`）。若旧 `WP-B1` `scheduler_main` 仍持有该锁，新启的 `WP-B2` `scheduler_main` 会打印告警并**立即退出**而不会启动 Apple 吊销 worker；此外若旧 `WP-B1` API 实例仍处理 `DELETE /auth/account`，会级联删光 `user_identities` 而**不写入** `apple_revocation_outbox`。因此生产/测试前向切流**必须**严格按以下五步顺序执行：

1. **停留在关闭状态执行迁移与最小权限授权**：保持所有运行中进程 `APPLE_AUTH_ENABLED=false`，执行 `forward.sql`（对 `WP-B1` 邮箱+密码接口 100% 向后兼容；注意新版邮箱登录会读取 `public.user_identities`，独立 `scheduler_main` 即使在 `APPLE_AUTH_ENABLED=false` 下也会清理过期 `public.apple_auth_challenges`）。
   - `forward.sql` 会自动向已同时持有 `public.users` 与 `public.refresh_tokens` 完整 DML（`SELECT, INSERT, UPDATE, DELETE`）的非超级用户/非属主运行时角色（如 `kline_pilot_app`）传播新表、序列与校验函数的最小权限。
   - 若部署使用了独立新建的受限运行时角色，须在切换步骤 2 前显式补齐最小权限：
     ```sql
     GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE
         public.user_identities,
         public.apple_auth_challenges,
         public.apple_revocation_outbox
         TO <runtime_app_role>;
     GRANT USAGE, SELECT ON SEQUENCE public.user_identities_id_seq TO <runtime_app_role>;
     GRANT EXECUTE ON FUNCTION public.is_valid_apple_revocation_credentials(jsonb) TO <runtime_app_role>;
     ```
2. **全量滚动升级 API 并排空旧删号处理器**：将全部 API 实例升级为 `WP-B2`（此时仍保持 `APPLE_AUTH_ENABLED=false`），并等待全部在途旧 `WP-B1` `DELETE /auth/account` 请求完全排空至零。
3. **停止 `WP-B1` `scheduler_main` 并确认释放 `SCHEDULER_LOCK_KEY`**：停止旧版独立调度器，核验 PostgreSQL 上 `SCHEDULER_LOCK_KEY` 对应的 `pg_try_advisory_lock` 已释放。
4. **启动 `WP-B2` `scheduler_main` 并核验就绪**：以一致的 `DATABASE_URL`、加密密钥与 `APPLE_AUTH_ENABLED=true` 启动 `WP-B2` `scheduler_main`（按 `STORAGE_BACKEND` / `SCHEDULER_MODE` 环境变量配置模式：`SCHEDULER_MODE=full` 时必须提供绝对路径 `TRAINING_SETS_DIR`；`STORAGE_BACKEND=s3` 时使用 `SCHEDULER_MODE=reclaim_only` 且跳过 `TRAINING_SETS_DIR`）：
   ```bash
   PYTHONPATH=backend DATABASE_URL=... STORAGE_BACKEND=local SCHEDULER_MODE=full \
     TRAINING_SETS_DIR=/abs/path/to/training_sets APPLE_AUTH_ENABLED=true ... \
     python -m app.scheduler_main
   ```
   确认其已成功取得 `SCHEDULER_LOCK_KEY` 且完成 `apple_auth_challenges` / `apple_revocation_outbox` 就绪检查。
5. **开启 API Apple 认证开关**：仅在步骤 2–4 全部核验完成后，将全部 `WP-B2` API 实例切换为 `APPLE_AUTH_ENABLED=true`。

> 若使用独立 TLS 测试自签 CA 运行独立 `scheduler_main` 进程，请通过标准 `SSL_CERT_FILE` 环境变量注入测试 CA PEM（严禁跳过证书校验）。
> 默认 `backend/docker-compose.yml` 硬锁定 `APPLE_AUTH_ENABLED: "false"` 且不透传私钥与加密密钥环；如确需在本地 Compose 联调开启 Sign in with Apple，须显式叠加 Compose override 文件注入所需的 `APPLE_*` 私钥/密钥环及 `APPLE_AUTH_ENABLED: "true"`。

---

## 二、离线回滚规程（Quiesced Rollback Cutover）

回滚前**必须**执行完整的停流排空，防止并发 `POST /auth/apple` / `POST /auth/apple/link` 换码请求与回滚互竞：
1. 切断并排空全部 API 入口流量（确认所有 `POST /auth/apple*` 与 `DELETE /auth/account` 请求结束）。
2. 停止独立 `scheduler_main` 进程。
3. 处理存量凭据与未决义务：
   - 排空、执行或安全导出全部 `public.apple_revocation_outbox` 中 `status IN ('pending_retry', 'dead_letter')` 的未决吊销记录；
   - **若决定永久停用 Sign in with Apple 能力**：在删表前还须读取并撤销 `public.user_identities` 中仍存续的活跃 Apple `revocation_credentials` 授权，避免静默丢弃尚有效的第三方授权凭据。
4. 执行 `rollback.sql`。

`rollback.sql` 按固定防死锁顺序获取表锁：
- `ACCESS EXCLUSIVE`：`public.users` → `public.refresh_tokens` → `public.user_identities` → `public.apple_auth_challenges` → `public.apple_revocation_outbox`
- `SHARE ROW EXCLUSIVE`：`public.user_training_sets`

两级 fail-closed 确认变量：
- 若存在 `pending_retry` 或 `dead_letter` 记录，必须**同时**传入：
  - `-c kline.rollback_confirm=ALLOW_DROP_POPULATED_APPLE_AUTH`
  - `-c kline.rollback_discard_unresolved_revocations=CONFIRM_DISCARD_UNRESOLVED_APPLE_REVOCATIONS`
- 若仅存在无密码 Apple 用户、`user_identities`、`apple_auth_challenges` 或已完结 `succeeded` 记录，必须传入：
  - `-c kline.rollback_confirm=ALLOW_DROP_POPULATED_APPLE_AUTH`

确认后 `rollback.sql` 会删除无密码用户的托管 `user_training_sets` 租约及对应 `users` 行，同时**完整保留邮箱+密码用户及其 `refresh_tokens` 与 `user_training_sets` 租约**，并准确恢复 `public.users` 为 `0008_auth_core`（`a145a51e`）结构。

> 注：Cloud / NAS 生产发布配置与手册改造归属后续 `WP-B5`，本 PR 严禁修改 `backend/docker-compose.prod.yml`、`backend/DEPLOY_CLOUD.md` 与 `docs/runbooks/2026-08-24-qmt-nas-deployment.md`。
