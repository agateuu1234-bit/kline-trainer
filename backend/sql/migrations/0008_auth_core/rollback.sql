-- Rollback Migration 0008: auth_core (WP-B1)
-- 仅在停机切流窗口执行（先停全部 API 流量再回滚）。
-- 全局加锁顺序：public.users (ACCESS EXCLUSIVE) -> public.refresh_tokens (ACCESS EXCLUSIVE) -> public.user_training_sets (SHARE ROW EXCLUSIVE)

BEGIN;

LOCK TABLE public.users IN ACCESS EXCLUSIVE MODE;
LOCK TABLE public.refresh_tokens IN ACCESS EXCLUSIVE MODE;
LOCK TABLE public.user_training_sets IN SHARE ROW EXCLUSIVE MODE;

DO $$
DECLARE
    v_users_cnt bigint;
    v_rt_cnt bigint;
    v_uts_managed_cnt bigint;
    v_confirm text;
BEGIN
    SELECT count(*) INTO v_users_cnt FROM public.users;
    SELECT count(*) INTO v_rt_cnt FROM public.refresh_tokens;
    SELECT count(*) INTO v_uts_managed_cnt
      FROM public.user_training_sets
     WHERE user_id ~ '^usr_[0-9a-f]{32}$';

    v_confirm := COALESCE(current_setting('kline.rollback_confirm', true), '');

    IF (v_users_cnt > 0 OR v_rt_cnt > 0 OR v_uts_managed_cnt > 0)
       AND v_confirm <> 'ALLOW_DROP_POPULATED_AUTH_CORE' THEN
        RAISE EXCEPTION
            '0008 rollback aborted (fail-closed): populated auth state detected (users=%, refresh_tokens=%, managed_user_training_sets=%). Stop all API traffic and re-run with PGOPTIONS="-c kline.rollback_confirm=ALLOW_DROP_POPULATED_AUTH_CORE" after preparing AUTH_JWT_SECRET rotation or P0-2 hotfix.',
            v_users_cnt, v_rt_cnt, v_uts_managed_cnt;
    END IF;

    IF v_uts_managed_cnt > 0 THEN
        DELETE FROM public.user_training_sets
         WHERE user_id ~ '^usr_[0-9a-f]{32}$';
    END IF;
END $$;

DROP TABLE public.refresh_tokens;
DROP TABLE public.users;

COMMIT;
