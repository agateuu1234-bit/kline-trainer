-- backend/sql/migrations/0010_sync_settled_stream/rollback.sql
-- WP-B3: 0010_sync_settled_stream 回滚脚本（仅限离线维护窗口）
--
-- 安全契约：
--   1. 按 root-to-leaf 顺序加锁（users -> sync_training_epochs -> sync_training_records ->
--      sync_trade_operations -> sync_deleted_identities），与线上写事务锁序一致
--   2. 若 4 张 sync_* 表任一非空，或 public.users 任意 A 路计数/水位列非零，
--      未提供 kline.rollback_confirm='ALLOW_DROP_POPULATED_SYNC_SETTLED' 一律 fail-closed 中止
--   3. 严格禁止静默跳过缺失对象，按依赖叶到根精确逆序销毁并恢复 public.users 0009 基线

BEGIN;

SET LOCAL search_path = pg_catalog, public;

LOCK TABLE public.users IN ACCESS EXCLUSIVE MODE;
LOCK TABLE public.sync_training_epochs IN ACCESS EXCLUSIVE MODE;
LOCK TABLE public.sync_training_records IN ACCESS EXCLUSIVE MODE;
LOCK TABLE public.sync_trade_operations IN ACCESS EXCLUSIVE MODE;
LOCK TABLE public.sync_deleted_identities IN ACCESS EXCLUSIVE MODE;

DO $$
DECLARE
    v_has_data BOOLEAN := FALSE;
    v_confirm TEXT := COALESCE(pg_catalog.current_setting('kline.rollback_confirm', true), '');
BEGIN
    SELECT (
        EXISTS (SELECT 1 FROM public.sync_deleted_identities)
        OR EXISTS (SELECT 1 FROM public.sync_trade_operations)
        OR EXISTS (SELECT 1 FROM public.sync_training_records)
        OR EXISTS (SELECT 1 FROM public.sync_training_epochs)
        OR EXISTS (
            SELECT 1
              FROM public.users
             WHERE sync_payload_bytes <> 0
                OR sync_live_epochs <> 0
                OR sync_total_epochs <> 0
                OR sync_live_records <> 0
                OR sync_deleted_records <> 0
                OR sync_live_trade_ops <> 0
                OR sync_deleted_trade_ops <> 0
                OR settled_seq_watermark <> 0
        )
    ) INTO v_has_data;

    IF v_has_data AND v_confirm <> 'ALLOW_DROP_POPULATED_SYNC_SETTLED' THEN
        RAISE EXCEPTION
            '0010/rollback.sql fail-closed 中止：检测到 A 路同步数据或非零 public.users A 路计数/水位；'
            '如确需销毁，请设置 SET LOCAL kline.rollback_confirm = ''ALLOW_DROP_POPULATED_SYNC_SETTLED''';
    END IF;
END $$;

DROP TABLE public.sync_deleted_identities;
DROP TABLE public.sync_trade_operations;
DROP TABLE public.sync_training_records;
DROP TABLE public.sync_training_epochs;

DROP SEQUENCE public.sync_settled_seq;

ALTER TABLE public.users
    DROP CONSTRAINT ck_users_sync_epochs_total_ge_live,
    DROP CONSTRAINT ck_users_sync_settled_nonneg,
    DROP COLUMN settled_seq_watermark,
    DROP COLUMN sync_deleted_trade_ops,
    DROP COLUMN sync_live_trade_ops,
    DROP COLUMN sync_deleted_records,
    DROP COLUMN sync_live_records,
    DROP COLUMN sync_total_epochs,
    DROP COLUMN sync_live_epochs,
    DROP COLUMN sync_payload_bytes;

COMMIT;
