# Migration 0008: `0008_auth_core` (`WP-B1`)

本迁移新增纯后端基础邮箱账号核心所需两张持久化表（无新序列）：
- `public.users`
- `public.refresh_tokens`

> **生产/NAS 部署隔离声明**：云端与 NAS 生产切流方案、Compose 生产模板与运维演练统一归后续 `WP-B5` 独立包交付。在 `WP-B5` 合入并验收前，本仓库仍将 `9c6069c9` 作为 pre-`WP-B5` Cloud/NAS 发布源码基线；本文档仅描述 `0008_auth_core` 本身的前置条件、锁序与应急回滚不变量。

## 1. 切流前置条件（Issuer 命名空间隔离）

- 受管账号主键命名空间严格独占 `\Ausr_[0-9a-f]{32}\Z`。
- 外部 `P0-2` JWT 签发方严禁签发 `sub` 匹配 `\Ausr_[0-9a-f]{32}\Z` 的 Token；若历史库中 `public.user_training_sets.user_id` 已存在匹配 `^usr_[0-9a-f]{32}$` 的记录，必须在执行 `forward.sql` 前完成存量迁移。
- `forward.sql` 会 fail-closed 核验：
  1. `public.users` 与 `public.refresh_tokens` 均不存在（不使用 `IF NOT EXISTS`）；
  2. `public.training_sets` 存在；`public.user_training_sets` 严格符合 `0007` 基线（8 列、6 条经校验的约束、4 条 valid/ready/live 索引，含主键索引 `user_training_sets_pkey`）；
  3. `public.user_training_sets` 中不存在任何匹配 `^usr_[0-9a-f]{32}$` 的行。

## 2. 应急回滚操作契约与锁表顺序

执行 `rollback.sql` 为停机窗口应急操作：**必须先停止全部 API 流量再执行回滚**。

1. **锁顺序与锁模式**（全局 `users`-first 防止与在途事务死锁）：
   - `public.users`: `ACCESS EXCLUSIVE`
   - `public.refresh_tokens`: `ACCESS EXCLUSIVE`
   - `public.user_training_sets`: `SHARE ROW EXCLUSIVE`
2. **存量数据 fail-closed 保护**：
   - 若 `public.users`、`public.refresh_tokens` 或 `public.user_training_sets WHERE user_id ~ '^usr_[0-9a-f]{32}$'` 任一非空，未显式传参时直接 `RAISE EXCEPTION` 中止。
   - 仅当停流确认需销毁受管账号数据时，显式设置 PostgreSQL 会话参数：
     `PGOPTIONS="-c search_path=public -c kline.rollback_confirm=ALLOW_DROP_POPULATED_AUTH_CORE"`
     此时脚本会先清理 `public.user_training_sets` 中受管 `^usr_[0-9a-f]{32}$` 行，再按依赖顺序执行 `DROP TABLE public.refresh_tokens;` 与 `DROP TABLE public.users;`（不使用 `IF EXISTS`）。

## 3. 代码降级后重放窗口强制防护（Mandatory Downgrade Safeguard）

将库从 `0008` 回滚至 `0007`（`P0-2`）并把应用代码降级回 `P0-2` 时，旧版 `P0-2` 代码不会查询 `public.users` 校活。仅靠等待 JWT `TTL` 过期不足以保证安全（可能存在更长 TTL 签发的 Token、放宽的 `leeway`/时钟偏移、或在停流瞬间仍在途签出的 Token）。

**在执行 `0008/rollback.sql` + `P0-2` 代码降级后重新放开 API 流量前，必须二选一完成以下强制防护**：
1. **立即轮换 `AUTH_JWT_SECRET`**（使之前签发的所有 `usr_*` Access Token 立刻失效）；或
2. **先部署定向 `P0-2` 热修**：显式拒绝所有 `sub` 匹配 `\Ausr_[0-9a-f]{32}\Z` 的 Bearer Token，再恢复外部流量。
