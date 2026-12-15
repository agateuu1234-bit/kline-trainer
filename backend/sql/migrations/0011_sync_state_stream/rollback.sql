-- backend/sql/migrations/0011_sync_state_stream/rollback.sql
-- 回滚 0011_sync_state_stream：恢复到 PR#294 0010 基线结构
-- 锁序契约：必须严格先锁根节点 public.users，再按子表顺序加 ACCESS EXCLUSIVE 锁。
-- 安全开关：若 B 路任一表含行，或 public.users 任一 B 路计数/水位非零，
--   必须先在同事务内设置 SET LOCAL kline.rollback_confirm = 'ALLOW_DROP_POPULATED_SYNC_STATE'。

BEGIN;

SET LOCAL search_path = pg_catalog, public;

LOCK TABLE public.users IN ACCESS EXCLUSIVE MODE;
LOCK TABLE public.sync_user_settings IN ACCESS EXCLUSIVE MODE;
LOCK TABLE public.sync_review_archives IN ACCESS EXCLUSIVE MODE;
LOCK TABLE public.sync_pending_states IN ACCESS EXCLUSIVE MODE;

DO $$
DECLARE
    v_populated BOOLEAN;
BEGIN
    SELECT (
        EXISTS (SELECT 1 FROM public.sync_user_settings)
        OR EXISTS (SELECT 1 FROM public.sync_review_archives)
        OR EXISTS (SELECT 1 FROM public.sync_pending_states)
        OR EXISTS (
            SELECT 1
              FROM public.users
             WHERE sync_live_review_archives <> 0
                OR sync_total_review_archives <> 0
                OR state_seq_watermark <> 0
        )
    )
    INTO v_populated;

    IF v_populated
       AND COALESCE(pg_catalog.current_setting('kline.rollback_confirm', true), '') <> 'ALLOW_DROP_POPULATED_SYNC_STATE'
    THEN
        RAISE EXCEPTION
            '0011/rollback.sql abort: B-path tables or public.users B-path counters are non-empty; '
            'set LOCAL kline.rollback_confirm = ''ALLOW_DROP_POPULATED_SYNC_STATE'' to confirm destructive rollback.';
    END IF;
END $$;

WITH b_bytes_per_user AS (
    SELECT user_id, SUM(payload_bytes)::BIGINT AS total_b_bytes
      FROM (
          SELECT user_id, payload_bytes::BIGINT FROM public.sync_user_settings
          UNION ALL
          SELECT user_id, payload_bytes::BIGINT FROM public.sync_review_archives WHERE payload_bytes > 0
          UNION ALL
          SELECT user_id, payload_bytes::BIGINT FROM public.sync_pending_states WHERE payload_bytes > 0
      ) s
     GROUP BY user_id
)
UPDATE public.users u
   SET sync_payload_bytes = GREATEST(0, u.sync_payload_bytes - b.total_b_bytes)
  FROM b_bytes_per_user b
 WHERE u.user_id = b.user_id;

DROP TABLE public.sync_pending_states;
DROP TABLE public.sync_review_archives;
DROP TABLE public.sync_user_settings;
DROP SEQUENCE public.sync_state_seq;

ALTER TABLE public.users
    DROP CONSTRAINT ck_users_sync_archives_total_ge_live,
    DROP CONSTRAINT ck_users_sync_state_nonneg,
    DROP COLUMN state_seq_watermark,
    DROP COLUMN sync_total_review_archives,
    DROP COLUMN sync_live_review_archives;

COMMIT;
