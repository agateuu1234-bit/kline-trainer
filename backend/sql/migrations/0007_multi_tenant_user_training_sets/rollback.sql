-- Rollback for 0007_multi_tenant_user_training_sets
-- Spec: docs/superpowers/specs/2026-12-12-p0-2-backend-cloud-ready-infra-design.md §5.4
--
-- ⛔ Fail-Closed 无损回滚守卫：
--    在执行任何向 public.training_sets 的回写或 DROP TABLE 前，必须同时满足：
--      1. kline.legacy_tenant（默认 'anonymous_default'）符合 ^[A-Za-z0-9._:@-]{1,128}$；
--      2. 不存在任何 user_id <> <legacy_tenant> 的多租户/异名租户行；
--      3. 不存在任何 status = 'completed' 的终态行（旧表无 completed 状态与 completed_at 列）。
--    任一条件不满足立即 RAISE EXCEPTION 中止整事务，确保零静默数据丢失。
--    注意：若前向迁移时使用了自定义 kline.legacy_tenant，回滚时必须传入完全相同的值。

BEGIN;

LOCK TABLE public.training_sets, public.user_training_sets IN ACCESS EXCLUSIVE MODE;

DO $$
DECLARE
    v_legacy_tenant text := COALESCE(NULLIF(current_setting('kline.legacy_tenant', true), ''), 'anonymous_default');
BEGIN
    IF v_legacy_tenant !~ '^[A-Za-z0-9._:@-]{1,128}$' THEN
        RAISE EXCEPTION
            '0007 rollback aborted: invalid kline.legacy_tenant=% (must match ^[A-Za-z0-9._:@-]{1,128}$)',
            v_legacy_tenant;
    END IF;

    IF EXISTS (SELECT 1 FROM public.user_training_sets WHERE user_id <> v_legacy_tenant) THEN
        RAISE EXCEPTION
            '0007 rollback aborted: public.user_training_sets contains rows with user_id <> % (multi-tenant data or kline.legacy_tenant mismatch)',
            v_legacy_tenant;
    END IF;

    IF EXISTS (SELECT 1 FROM public.user_training_sets WHERE status = 'completed') THEN
        RAISE EXCEPTION
            '0007 rollback aborted: public.user_training_sets contains status = completed rows that cannot be losslessly restored to public.training_sets';
    END IF;
END $$;

UPDATE public.training_sets AS ts
   SET status           = uts.status,
       lease_id         = uts.lease_id,
       lease_expires_at = uts.lease_expires_at,
       reserved_at      = uts.leased_at
  FROM public.user_training_sets AS uts
 WHERE uts.training_set_id = ts.id
   AND uts.user_id = COALESCE(NULLIF(current_setting('kline.legacy_tenant', true), ''), 'anonymous_default');

UPDATE public.training_sets AS ts
   SET status           = 'unsent',
       lease_id         = NULL,
       lease_expires_at = NULL,
       reserved_at      = NULL
 WHERE NOT EXISTS (
     SELECT 1
       FROM public.user_training_sets AS uts
      WHERE uts.training_set_id = ts.id
 )
   AND (
       ts.status <> 'unsent'
       OR ts.lease_id IS NOT NULL
       OR ts.lease_expires_at IS NOT NULL
       OR ts.reserved_at IS NOT NULL
   );

DROP TABLE public.user_training_sets;

COMMIT;
