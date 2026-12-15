# 0010_sync_settled_stream 迁移与回滚运维说明（WP-B3）

本迁移在 PostgreSQL 15.12 上为跨设备同步 **A 路（已结算不可变增量流）** 新增：
- `public.users` 8 个 `BIGINT NOT NULL DEFAULT 0` A 路计数与水位列 + 2 条不变量约束（`ck_users_sync_settled_nonneg`、`ck_users_sync_epochs_total_ge_live`）
- 1 个独立序列：`public.sync_settled_seq`
- 4 张业务表：`public.sync_training_epochs`、`public.sync_training_records`、`public.sync_trade_operations`、`public.sync_deleted_identities`（全库业务表由 10 张增至 14 张）

## 前向升级（0009 -> 0010）

1. 先部署禁止流量或灰度下线 API 写入口前，确认当前库处于 `0009_apple_auth_and_outbox` 基线；`forward.sql` 会对 `public.users` 7 列 / 7 条已验证约束 / 2 条有效就绪索引做 fail-closed 预检。
2. `forward.sql` 以事务方式先获取 `public.users` 的 `ACCESS EXCLUSIVE` 锁，再创建 1 个序列与 4 张表，并将权限自动授予已在 `public.users` 持有读写权限的应用角色（例如 `kline_pilot_app`）。
3. 升级完成后可通过 `./rehearse.sh` 验证 fresh 14 表与 `0009 -> 0010 -> rollback -> 0010` 形状、目录指纹与 `public.users` `NOT VALID` / `INVALID` 预检拒止。

## 回滚契约（仅限离线维护窗口）

- **锁序契约**：`rollback.sql` 按 `public.users` (`ACCESS EXCLUSIVE`) -> `sync_deleted_identities` -> `sync_trade_operations` -> `sync_training_records` -> `sync_training_epochs` 顺序加锁，防止与线上用户级写事务逆序死锁。
- **有数据 fail-closed 保护**：若 4 张 `sync_*` 表任一非空，或 `public.users` 的任意 A 路配额/水位列非零（含仅剩计数、表为空的残留态），未显式设置：
  ```sql
  SET LOCAL kline.rollback_confirm = 'ALLOW_DROP_POPULATED_SYNC_SETTLED';
  ```
  一律拒止回滚。
- **回滚后客户端恢复语义**：若执行了 `0010` 回滚并在修复后重新升级 `0010`，服务端 `sync_settled_seq` 与全部 A 路数据重新从空开始，所有设备端同步游标应重置为 `since_seq = 0`（或经 `410/409` 全量重拉契约处理，严禁携带旧 `since_seq` 跳过新流数据）。
