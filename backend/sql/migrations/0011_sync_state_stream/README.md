# 0011_sync_state_stream 迁移与回滚运维说明（WP-B4）

本迁移在 PostgreSQL 15.12 上为跨设备同步 **B 路（可变状态、画线载体、乐观锁版本与跨流切面水位）** 新增：
- `public.users` 3 个 `BIGINT NOT NULL DEFAULT 0` B 路计数与水位列（`sync_live_review_archives`、`sync_total_review_archives`、`state_seq_watermark`）+ 2 条不变量约束（`ck_users_sync_state_nonneg`、`ck_users_sync_archives_total_ge_live`）
- 1 个独立序列：`public.sync_state_seq`
- 3 张业务表：`public.sync_user_settings`、`public.sync_review_archives`、`public.sync_pending_states`（全库业务表由 14 张增至 17 张，独立序列增至 5 个）

## 前向升级（0010 -> 0011）

1. 在离线维护窗口停止 API 写入口后，确认当前库处于 `0010_sync_settled_stream` 基线；`forward.sql` 会对 `public.users` 15 列 / 9 条已验证约束 / 2 条有效就绪索引及全部 `0010` 对象做 fail-closed 预检。
2. `forward.sql` 以事务方式先获取 `public.users` 的 `ACCESS EXCLUSIVE` 锁，再创建 `public.sync_state_seq` 与 3 张 B 路表，并将 DML/序列权限自动授予已在 `public.users` 与 `public.refresh_tokens` 持有完整读写权限的应用角色（例如 `kline_pilot_app`）。
3. 升级完成后可通过 `./rehearse.sh` 验证 fresh 17 表与 `0010 -> 0011 -> rollback -> 0011` 形状、目录指纹与 `public.users` 预检拒止。

## 回滚契约（仅限离线维护窗口）

- **锁序契约**：`rollback.sql` 按 `public.users` (`ACCESS EXCLUSIVE`) -> `sync_user_settings` -> `sync_review_archives` -> `sync_pending_states` 顺序加锁，防止与线上用户级写事务逆序死锁。
- **有数据 fail-closed 保护 & `sync_payload_bytes` 对账**：若 3 张 B 路表任一非空，或 `public.users` 任一 B 路计数/水位列非零（含仅剩计数、表为空的残留态），未显式设置：
  ```sql
  SET LOCAL kline.rollback_confirm = 'ALLOW_DROP_POPULATED_SYNC_STATE';
  ```
  一律拒止回滚。显式确认执行有数据回滚时，事务会在删表前汇总并从 `public.users.sync_payload_bytes` 中扣减每用户 B 路占用的字节数（保留 A 路配额占用准确不变）。
- **破坏性回滚后客户端恢复语义**：若在有 B 路数据后执行了 `0011` 回滚并在修复后重新升级 `0011`，服务端 `sync_state_seq` 与全部 B 路表已从空状态重建，不会为被整表删除的实体生成墓碑或恢复旧 `version`。客户端重连后**必须**执行整库快照替换恢复（Snapshot-Replacement Recovery）：
  1. 丢弃或显式标记本地待推送的回滚前 B 路变更，严禁直接携带回滚前的 `expectedVersion > 0` 重放写入；
  2. 重置本地持久化的 B 路游标与版本检查点（`since_state_seq = 0`、`cursor = null`、各实体服务端已确认 `version = 0`）；
  3. 发起完整的 B 路全量替换拉取（`GET /sync/state?since_state_seq=0`），以服务端返回的新切面完整覆盖本地同步态 `settings` / `review_archives` / `pending_states`（即使新切面为空）。
