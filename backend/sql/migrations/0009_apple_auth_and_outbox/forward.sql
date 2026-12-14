-- Migration 0009: Sign in with Apple (RS256) 身份绑定、一次性防重放 Challenge 与持久化加密吊销 Outbox
--
-- 前置条件（fail-closed）：
--   1. 库处于 0008_auth_core (a145a51e) 完成态（public.users / public.refresh_tokens / public.user_training_sets）；
--   2. 目标 3 表（public.user_identities / public.apple_auth_challenges / public.apple_revocation_outbox）
--      与函数 public.is_valid_apple_revocation_credentials(jsonb) 尚未存在；
--   3. 严禁 IF NOT EXISTS —— 已存在即中止并回滚事务。
--
-- 切流与回滚纪律详见同目录 README.md。

BEGIN;

DO $$
DECLARE
    v_email_nullable    text;
    v_pw_nullable       text;
    v_uq_pred           text;
    v_col_count         int;
BEGIN
    IF to_regclass('public.user_identities') IS NOT NULL
       OR to_regclass('public.apple_auth_challenges') IS NOT NULL
       OR to_regclass('public.apple_revocation_outbox') IS NOT NULL
       OR to_regprocedure('public.is_valid_apple_revocation_credentials(jsonb)') IS NOT NULL THEN
        RAISE EXCEPTION '0009 preflight failed: one or more target Apple auth objects already exist';
    END IF;

    IF to_regclass('public.users') IS NULL
       OR to_regclass('public.refresh_tokens') IS NULL
       OR to_regclass('public.user_training_sets') IS NULL THEN
        RAISE EXCEPTION '0009 preflight failed: missing 0008 baseline tables (users / refresh_tokens / user_training_sets)';
    END IF;

    SELECT is_nullable INTO v_email_nullable
      FROM information_schema.columns
     WHERE table_schema = 'public' AND table_name = 'users' AND column_name = 'email';
    SELECT is_nullable INTO v_pw_nullable
      FROM information_schema.columns
     WHERE table_schema = 'public' AND table_name = 'users' AND column_name = 'password_hash';
    IF v_email_nullable IS DISTINCT FROM 'NO' OR v_pw_nullable IS DISTINCT FROM 'NO' THEN
        RAISE EXCEPTION '0009 preflight failed: drifted public.users nullability (email=%, password_hash=%)',
            v_email_nullable, v_pw_nullable;
    END IF;

    SELECT pg_get_expr(i.indpred, i.indrelid) INTO v_uq_pred
      FROM pg_index i
      JOIN pg_class idx ON idx.oid = i.indexrelid
      JOIN pg_namespace ns ON ns.oid = idx.relnamespace
     WHERE ns.nspname = 'public' AND idx.relname = 'uq_users_email_lower';
    IF NOT FOUND OR v_uq_pred IS NOT NULL THEN
        RAISE EXCEPTION '0009 preflight failed: expected non-partial public.uq_users_email_lower on 0008 baseline';
    END IF;

    SELECT count(*) INTO v_col_count
      FROM information_schema.columns
     WHERE table_schema = 'public' AND table_name = 'users';
    IF v_col_count <> 7 THEN
        RAISE EXCEPTION '0009 preflight failed: expected 7 columns on public.users, got %', v_col_count;
    END IF;
END $$;

ALTER TABLE public.users
    DROP CONSTRAINT ck_users_email_normalized,
    DROP CONSTRAINT ck_users_password_hash_nonempty,
    ALTER COLUMN email DROP NOT NULL,
    ALTER COLUMN password_hash DROP NOT NULL,
    ADD CONSTRAINT ck_users_email_normalized CHECK (
        email IS NULL OR (
            email = lower(btrim(email))
            AND length(email) BETWEEN 3 AND 254
            AND position('@' IN email) > 1
        )
    ),
    ADD CONSTRAINT ck_users_password_hash_nonempty CHECK (
        password_hash IS NULL OR length(password_hash) > 0
    ),
    ADD CONSTRAINT ck_users_email_password_pair CHECK (
        (email IS NULL) = (password_hash IS NULL)
    );

DROP INDEX public.uq_users_email_lower;
CREATE UNIQUE INDEX uq_users_email_lower
  ON public.users (lower(email)) WHERE email IS NOT NULL;

CREATE FUNCTION public.is_valid_apple_revocation_credentials(creds jsonb)
RETURNS boolean
LANGUAGE sql
IMMUTABLE
STRICT
PARALLEL SAFE
AS $$
    SELECT jsonb_typeof(creds) = 'object'
       AND NOT EXISTS (
           SELECT 1
             FROM jsonb_each(creds) AS e(k, v)
            WHERE length(btrim(e.k)) NOT BETWEEN 1 AND 255
               OR e.k <> btrim(e.k)
               OR jsonb_typeof(e.v) <> 'string'
               OR (e.v #>> '{}') !~ '^v1:[A-Za-z0-9._-]{1,64}:[A-Za-z0-9_-]{16}:[A-Za-z0-9_-]+$'
               OR char_length(e.v #>> '{}') NOT BETWEEN 44 AND 8192
       );
$$;

CREATE TABLE public.user_identities (
    id                     BIGSERIAL PRIMARY KEY,
    user_id                TEXT NOT NULL REFERENCES public.users(user_id) ON DELETE CASCADE,
    provider               VARCHAR(32) NOT NULL,
    provider_subject       TEXT NOT NULL,
    email                  TEXT NULL,
    revocation_credentials JSONB NOT NULL DEFAULT '{}'::jsonb,
    created_at             TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at             TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    CONSTRAINT ck_user_identities_provider CHECK (provider IN ('apple')),
    CONSTRAINT ck_user_identities_subject_nonempty CHECK (
        length(btrim(provider_subject)) BETWEEN 1 AND 255
        AND provider_subject = btrim(provider_subject)
    ),
    CONSTRAINT ck_user_identities_email_normalized CHECK (
        email IS NULL OR (
            email = lower(btrim(email))
            AND length(email) BETWEEN 3 AND 254
            AND position('@' IN email) > 1
        )
    ),
    CONSTRAINT ck_user_identities_revocation_credentials CHECK (
        public.is_valid_apple_revocation_credentials(revocation_credentials)
    ),
    CONSTRAINT uq_user_identities_provider_subject UNIQUE (provider, provider_subject),
    CONSTRAINT uq_user_identities_user_provider UNIQUE (user_id, provider)
);

CREATE INDEX idx_user_identities_user_id
  ON public.user_identities (user_id);

CREATE TABLE public.apple_auth_challenges (
    nonce_hash  CHAR(64) PRIMARY KEY,
    purpose     VARCHAR(16) NOT NULL,
    user_id     TEXT NULL REFERENCES public.users(user_id) ON DELETE CASCADE,
    expires_at  TIMESTAMPTZ NOT NULL,
    consumed_at TIMESTAMPTZ NULL,
    created_at  TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    CONSTRAINT ck_apple_challenges_hash_hex CHECK (nonce_hash ~ '^[0-9a-f]{64}$'),
    CONSTRAINT ck_apple_challenges_purpose CHECK (purpose IN ('login', 'link')),
    CONSTRAINT ck_apple_challenges_purpose_user CHECK (
        (purpose = 'login' AND user_id IS NULL)
        OR (purpose = 'link' AND user_id IS NOT NULL)
    ),
    CONSTRAINT ck_apple_challenges_time_order CHECK (expires_at > created_at)
);

CREATE INDEX idx_apple_auth_challenges_expires_at
  ON public.apple_auth_challenges (expires_at) WHERE consumed_at IS NULL;

CREATE INDEX idx_apple_auth_challenges_user_id
  ON public.apple_auth_challenges (user_id) WHERE user_id IS NOT NULL;

CREATE TABLE public.apple_revocation_outbox (
    id               UUID PRIMARY KEY,
    user_id          TEXT NOT NULL,
    provider         VARCHAR(32) NOT NULL DEFAULT 'apple',
    apple_client_id  TEXT NOT NULL,
    token_ciphertext TEXT NULL,
    status           VARCHAR(32) NOT NULL DEFAULT 'pending_retry',
    attempt_count    INTEGER NOT NULL DEFAULT 0,
    lease_token      UUID NULL,
    lease_expires_at TIMESTAMPTZ NULL,
    next_retry_at    TIMESTAMPTZ NULL,
    last_http_status INTEGER NULL,
    last_error_code  TEXT NULL,
    created_at       TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at       TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    CONSTRAINT ck_apple_outbox_user_id CHECK (user_id ~ '^usr_[0-9a-f]{32}$'),
    CONSTRAINT ck_apple_outbox_provider CHECK (provider IN ('apple')),
    CONSTRAINT ck_apple_outbox_client_id_nonempty CHECK (
        length(btrim(apple_client_id)) BETWEEN 1 AND 255
        AND apple_client_id = btrim(apple_client_id)
    ),
    CONSTRAINT ck_apple_outbox_status CHECK (status IN ('pending_retry', 'succeeded', 'dead_letter')),
    CONSTRAINT ck_apple_outbox_attempt_count CHECK (attempt_count >= 0),
    CONSTRAINT ck_apple_outbox_last_http_status CHECK (
        last_http_status IS NULL OR last_http_status BETWEEN 100 AND 599
    ),
    CONSTRAINT ck_apple_outbox_last_error_code_len CHECK (
        last_error_code IS NULL OR length(last_error_code) BETWEEN 1 AND 128
    ),
    CONSTRAINT ck_apple_outbox_ciphertext_state CHECK (
        (status = 'succeeded' AND token_ciphertext IS NULL)
        OR (
            status IN ('pending_retry', 'dead_letter')
            AND token_ciphertext IS NOT NULL
            AND token_ciphertext ~ '^v1:[A-Za-z0-9._-]{1,64}:[A-Za-z0-9_-]{16}:[A-Za-z0-9_-]+$'
            AND char_length(token_ciphertext) BETWEEN 44 AND 8192
        )
    ),
    CONSTRAINT ck_apple_outbox_lease_pair CHECK (
        (lease_token IS NULL AND lease_expires_at IS NULL)
        OR (lease_token IS NOT NULL AND lease_expires_at IS NOT NULL)
    ),
    CONSTRAINT ck_apple_outbox_state_schedule CHECK (
        (status = 'pending_retry' AND next_retry_at IS NOT NULL)
        OR (
            status IN ('succeeded', 'dead_letter')
            AND lease_token IS NULL
            AND lease_expires_at IS NULL
            AND next_retry_at IS NULL
        )
    )
);

CREATE INDEX idx_apple_revocation_outbox_due
  ON public.apple_revocation_outbox (next_retry_at, created_at) WHERE status = 'pending_retry';

COMMIT;
