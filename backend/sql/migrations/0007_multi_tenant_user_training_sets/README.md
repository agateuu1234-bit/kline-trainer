# Migration 0007 · 多租户稀疏租约表 `public.user_training_sets`

> **Spec 依据**：[`docs/superpowers/specs/2026-12-12-p0-2-backend-cloud-ready-infra-design.md`](../../../../docs/superpowers/specs/2026-12-12-p0-2-backend-cloud-ready-infra-design.md) §5.1、§5.4  
> **M0.1 触发**：A 类（新增 PostgreSQL 表/约束/索引 + OpenAPI 1.5）→ `CONTRACT_VERSION` `"1.19"` → `"1.20"`

## 变更摘要

1. 新建多租户稀疏租约表 `public.user_training_sets`（未出现行即等价于该租户未抽取 `unsent`）：
   - 主键 `PRIMARY KEY (user_id, training_set_id)`；
   - 外键 `training_set_id REFERENCES public.training_sets(id) ON DELETE RESTRICT`；
   - 4 条 `CHECK` 约束：`ck_user_training_sets_user_id`（`^[A-Za-z0-9._:@-]{1,128}$`）、`ck_user_training_sets_status`、`ck_user_training_sets_time_order`、`ck_user_training_sets_state_invariant`；
   - 3 条索引：`idx_user_training_sets_lease_expire`（部分索引 `WHERE status = 'reserved'`）、`idx_user_training_sets_user_status`、`idx_user_training_sets_training_set_id`。
2. 保留 `public.training_sets` 历史租约列结构不动（遵循 M0.1 Wave 1+ 不可逆删列禁令），但**停止写入**并取消双写；自 `0007` 提交起，`public.user_training_sets` 为唯一权威租约状态真源。
3. 将 `public.training_sets` 中所有 `status IN ('reserved', 'sent')` 历史进度无损回填至 `public.user_training_sets`（`leased_at = COALESCE(reserved_at, NOW())`）。

## 参数化 `kline.legacy_tenant` 与单源一致约束

`forward.sql` 与 `rollback.sql` 均通过会话 GUC 参数动态解析历史单租户归属：

```sql
COALESCE(NULLIF(current_setting('kline.legacy_tenant', true), ''), 'anonymous_default')
```

并在事务起始处的 `DO $$` 块中校验其严格匹配 `^[A-Za-z0-9._:@-]{1,128}$`（非法字符或超长立即 `RAISE EXCEPTION`）。

- **默认场景**：未设置 `kline.legacy_tenant` 时自动使用 `'anonymous_default'`（对应应用默认 `DEFAULT_TENANT_ID`）。
- **自定义租户场景**：若现网自定义了非默认值 `DEFAULT_TENANT_ID`（例如 `'nas_legacy_01'`），操作员在执行 `forward.sql` **与** `rollback.sql` 时**必须**传入完全相同的参数：

```bash
PGOPTIONS="-c kline.legacy_tenant=nas_legacy_01" \
  psql -v ON_ERROR_STOP=1 -f backend/sql/migrations/0007_multi_tenant_user_training_sets/forward.sql
```

若回滚时传入的 `kline.legacy_tenant` 与现有行不匹配，`rollback.sql` 将触发 fail-closed 拦截并中止事务。

## 受控停机切换顺序（严禁新旧混跑或双写）

1. 停止旧版 `api` 与旧版 `b4-scheduler`（确认无残留事务写者）；
2. 备份当前 PostgreSQL 数据卷/逻辑备份；
3. 执行 `0007/forward.sql`（若自定义默认租户则显式绑定 `PGOPTIONS="-c kline.legacy_tenant=..."`）；
4. 执行 HEAD `docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql` 门禁确认 5 表结构全过（`46 列 + 22 约束 + 13 索引 = 81 项 PASS`）；
5. 启动新版 `api` 与新版 `b4-scheduler`（二者均在 startup 门禁检查 `to_regclass('public.user_training_sets') IS NOT NULL`）。

## Fail-Closed 回滚边界

`0007/rollback.sql` 在回写 `public.training_sets` 或 `DROP TABLE public.user_training_sets` **之前**执行两项无损拦截，任一命中即 `RAISE EXCEPTION` 中止整事务：
1. 存在任意 `user_id <> <legacy_tenant>` 的多租户或异名租户行；
2. 存在任意 `status = 'completed'` 的终态行（旧表无 `completed` 状态与 `completed_at` 列，无法无损回写）。

仅当确认库中至多只存在 `<legacy_tenant>` 的 `reserved`/`sent` 行时，才将租约状态精准对齐回写 `public.training_sets`（已在 `0007` 期间过期回收的行同步复原为 `unsent` + 三列 NULL），再执行 `DROP TABLE public.user_training_sets`。回滚后须以 `506f9c80` 基线 `P6b`（63 项）核验通过后再启回旧版镜像。

## 本地 Docker PostgreSQL 15.12 演练

```bash
# 全量 5 场景演练（默认租户 / 定制 kline.legacy_tenant / 非遗留租户阻断 / completed 阻断 / 安全回滚与再迁移 + 5 表指纹三方对齐）
./backend/sql/migrations/0007_multi_tenant_user_training_sets/rehearse.sh

# 辅助生成当前 schema.sql 的 5 表指纹与 P6b 81 项快照定义
./backend/sql/migrations/0007_multi_tenant_user_training_sets/rehearse.sh --generate-snapshot
```
