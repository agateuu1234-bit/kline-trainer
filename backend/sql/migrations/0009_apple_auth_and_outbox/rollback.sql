-- Rollback 0009: 撤销 Sign in with Apple 三表与 users 可空放宽，严格还原 0008_auth_core (a145a51e) 形状
--
-- 锁序（严格与运行时写序同向，杜绝 40P01 死锁）：
--   users -> refresh_tokens -> user_identities -> apple_auth_challenges -> apple_revocation_outbox (ACCESS EXCLUSIVE)
--   -> user_training_sets (SHARE ROW EXCLUSIVE)
--
-- 两级 fail-closed 确认：
--   1. 若存在未完结吊销义务（pending_retry 或 dead_letter）：必须同时设置
--      kline.rollback_confirm = 'ALLOW_DROP_POPULATED_APPLE_AUTH'
--      与 kline.rollback_discard_unresolved_revocations = 'CONFIRM_DISCARD_UNRESOLVED_APPLE_REVOCATIONS'；
--   2. 若仅存在纯 Apple 无密码用户、user_identities、challenge 或 succeeded outbox 行：必须设置
--      kline.rollback_confirm = 'ALLOW_DROP_POPULATED_APPLE_AUTH'。
--   确认回滚时会清理无密码用户及其托管租约，同时完整保留邮箱+密码用户及其实体租约与 refresh_tokens。

BEGIN;

LOCK TABLE public.users IN ACCESS EXCLUSIVE MODE;
LOCK TABLE public.refresh_tokens IN ACCESS EXCLUSIVE MODE;
LOCK TABLE public.user_identities IN ACCESS EXCLUSIVE MODE;
LOCK TABLE public.apple_auth_challenges IN ACCESS EXCLUSIVE MODE;
LOCK TABLE public.apple_revocation_outbox IN ACCESS EXCLUSIVE MODE;
LOCK TABLE public.user_training_sets IN SHARE ROW EXCLUSIVE MODE;

DO $$
DECLARE
    v_confirm            text := current_setting('kline.rollback_confirm', true);
    v_discard_unresolved text := current_setting('kline.rollback_discard_unresolved_revocations', true);
    v_unresolved_cnt     bigint;
    v_pwless_users_cnt   bigint;
    v_identities_cnt     bigint;
    v_challenges_cnt     bigint;
    v_outbox_cnt         bigint;
BEGIN
    SELECT count(*) INTO v_unresolved_cnt
      FROM public.apple_revocation_outbox
     WHERE status IN ('pending_retry', 'dead_letter');

    IF v_unresolved_cnt > 0 THEN
        IF v_confirm IS DISTINCT FROM 'ALLOW_DROP_POPULATED_APPLE_AUTH'
           OR v_discard_unresolved IS DISTINCT FROM 'CONFIRM_DISCARD_UNRESOLVED_APPLE_REVOCATIONS' THEN
            RAISE EXCEPTION
                'unresolved apple revocation outbox obligations detected (%): set both kline.rollback_confirm=ALLOW_DROP_POPULATED_APPLE_AUTH and kline.rollback_discard_unresolved_revocations=CONFIRM_DISCARD_UNRESOLVED_APPLE_REVOCATIONS to confirm discarding unresolved Apple revocation obligations',
                v_unresolved_cnt;
        END IF;
    END IF;

    SELECT count(*) INTO v_pwless_users_cnt
      FROM public.users
     WHERE email IS NULL OR password_hash IS NULL;
    SELECT count(*) INTO v_identities_cnt FROM public.user_identities;
    SELECT count(*) INTO v_challenges_cnt FROM public.apple_auth_challenges;
    SELECT count(*) INTO v_outbox_cnt FROM public.apple_revocation_outbox;

    IF v_pwless_users_cnt > 0
       OR v_identities_cnt > 0
       OR v_challenges_cnt > 0
       OR v_outbox_cnt > 0 THEN
        IF v_confirm IS DISTINCT FROM 'ALLOW_DROP_POPULATED_APPLE_AUTH' THEN
            RAISE EXCEPTION
                'populated apple auth state detected (passwordless_users=%, identities=%, challenges=%, outbox=%): stop API/scheduler, drain or export obligations, and set kline.rollback_confirm=ALLOW_DROP_POPULATED_APPLE_AUTH to confirm rollback',
                v_pwless_users_cnt, v_identities_cnt, v_challenges_cnt, v_outbox_cnt;
        END IF;

        IF v_pwless_users_cnt > 0 THEN
            DELETE FROM public.user_training_sets uts
             USING public.users u
             WHERE uts.user_id = u.user_id
               AND (u.email IS NULL OR u.password_hash IS NULL);

            DELETE FROM public.users
             WHERE email IS NULL OR password_hash IS NULL;
        END IF;
    END IF;
END $$;

DROP TABLE public.apple_revocation_outbox;
DROP TABLE public.apple_auth_challenges;
DROP TABLE public.user_identities;
DROP FUNCTION public.is_valid_apple_revocation_credentials(jsonb);

DROP INDEX public.uq_users_email_lower;
ALTER TABLE public.users
    DROP CONSTRAINT ck_users_email_password_pair,
    DROP CONSTRAINT ck_users_email_normalized,
    DROP CONSTRAINT ck_users_password_hash_nonempty,
    ALTER COLUMN email SET NOT NULL,
    ALTER COLUMN password_hash SET NOT NULL,
    ADD CONSTRAINT ck_users_email_normalized CHECK (
        email = lower(btrim(email))
        AND length(email) BETWEEN 3 AND 254
        AND position('@' IN email) > 1
    ),
    ADD CONSTRAINT ck_users_password_hash_nonempty CHECK (length(password_hash) > 0);

CREATE UNIQUE INDEX uq_users_email_lower
  ON public.users (lower(email));

COMMIT;
