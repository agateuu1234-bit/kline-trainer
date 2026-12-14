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
SET LOCAL search_path = pg_catalog, public;

DO $$
DECLARE
    v_col_drift         int;
    v_con_drift         int;
    v_rt_fk_ok          int;
    v_idx_drift         int;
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

    LOCK TABLE public.users IN ACCESS EXCLUSIVE MODE;
    LOCK TABLE public.refresh_tokens IN ACCESS EXCLUSIVE MODE;

    -- Exact a145a51e public.users columns (7 columns, types, nullability, defaults)
    WITH actual_cols AS (
        SELECT a.attname::text AS col_name,
               pg_catalog.format_type(a.atttypid, a.atttypmod) AS col_type,
               CASE WHEN a.attnotnull THEN 'NOT NULL' ELSE 'NULL' END AS col_null,
               COALESCE(pg_catalog.pg_get_expr(d.adbin, d.adrelid), '') AS col_default
          FROM pg_catalog.pg_attribute a
          JOIN pg_catalog.pg_class c ON c.oid = a.attrelid
          JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
          LEFT JOIN pg_catalog.pg_attrdef d ON d.adrelid = a.attrelid AND d.adnum = a.attnum
         WHERE n.nspname = 'public'
           AND c.relname = 'users'
           AND a.attnum > 0
           AND NOT a.attisdropped
    ),
    expected_cols(col_name, col_type, col_null, col_default) AS (
        VALUES
            ('user_id',       'text',                     'NOT NULL', ''),
            ('email',         'text',                     'NOT NULL', ''),
            ('password_hash', 'text',                     'NOT NULL', ''),
            ('display_name',  'text',                     'NULL',     ''),
            ('status',        'character varying(16)',    'NOT NULL', $exp$'active'::character varying$exp$),
            ('created_at',    'timestamp with time zone', 'NOT NULL', 'now()'),
            ('updated_at',    'timestamp with time zone', 'NOT NULL', 'now()')
    )
    SELECT count(*) INTO v_col_drift FROM (
        (SELECT * FROM actual_cols EXCEPT SELECT * FROM expected_cols)
        UNION ALL
        (SELECT * FROM expected_cols EXCEPT SELECT * FROM actual_cols)
    ) AS diff;
    IF v_col_drift <> 0 THEN
        RAISE EXCEPTION '0009 preflight failed: drifted public.users columns vs a145a51e baseline (diff=%)', v_col_drift;
    END IF;

    -- Exact a145a51e public.users constraints (6 validated constraints; fail-closed on NOT VALID drift)
    WITH actual_cons AS (
        SELECT con.conname::text AS con_name,
               pg_catalog.pg_get_constraintdef(con.oid) AS con_def,
               con.convalidated AS con_validated
          FROM pg_catalog.pg_constraint con
          JOIN pg_catalog.pg_class c ON c.oid = con.conrelid
          JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
         WHERE n.nspname = 'public'
           AND c.relname = 'users'
           AND con.contype IN ('p', 'f', 'u', 'c')
    ),
    expected_cons(con_name, con_def, con_validated) AS (
        VALUES
            ('ck_users_display_name_len',       $exp$CHECK (((display_name IS NULL) OR ((length(display_name) >= 1) AND (length(display_name) <= 64))))$exp$, true),
            ('ck_users_email_normalized',       $exp$CHECK (((email = lower(btrim(email))) AND ((length(email) >= 3) AND (length(email) <= 254)) AND (POSITION(('@'::text) IN (email)) > 1)))$exp$, true),
            ('ck_users_password_hash_nonempty', $exp$CHECK ((length(password_hash) > 0))$exp$, true),
            ('ck_users_status',                 $exp$CHECK (((status)::text = ANY ((ARRAY['active'::character varying, 'disabled'::character varying])::text[])))$exp$, true),
            ('ck_users_user_id',                $exp$CHECK ((user_id ~ '^usr_[0-9a-f]{32}$'::text))$exp$, true),
            ('users_pkey',                      $exp$PRIMARY KEY (user_id)$exp$, true)
    )
    SELECT count(*) INTO v_con_drift FROM (
        (SELECT * FROM actual_cons EXCEPT SELECT * FROM expected_cons)
        UNION ALL
        (SELECT * FROM expected_cons EXCEPT SELECT * FROM actual_cons)
    ) AS diff;
    IF v_con_drift <> 0 THEN
        RAISE EXCEPTION '0009 preflight failed: drifted public.users constraints vs a145a51e baseline (diff=%)', v_con_drift;
    END IF;

    -- Exact a145a51e public.refresh_tokens ON DELETE CASCADE FK check (account deletion depends on it)
    SELECT count(*) INTO v_rt_fk_ok
      FROM pg_catalog.pg_constraint con
      JOIN pg_catalog.pg_class c ON c.oid = con.conrelid
      JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
     WHERE n.nspname = 'public'
       AND c.relname = 'refresh_tokens'
       AND con.conname = 'refresh_tokens_user_id_fkey'
       AND con.contype = 'f'
       AND con.convalidated
       AND pg_catalog.pg_get_constraintdef(con.oid) = $exp$FOREIGN KEY (user_id) REFERENCES users(user_id) ON DELETE CASCADE$exp$;
    IF v_rt_fk_ok <> 1 THEN
        RAISE EXCEPTION '0009 preflight failed: missing or drifted public.refresh_tokens ON DELETE CASCADE FK vs a145a51e baseline';
    END IF;

    -- Exact a145a51e public.users indexes (2 valid & ready indexes)
    WITH actual_idxs AS (
        SELECT idx_c.relname::text AS idx_name,
               pg_catalog.pg_get_indexdef(idx_c.oid) AS idx_def,
               (i.indisvalid AND i.indisready) AS idx_usable
          FROM pg_catalog.pg_index i
          JOIN pg_catalog.pg_class tbl_c ON tbl_c.oid = i.indrelid
          JOIN pg_catalog.pg_namespace tbl_n ON tbl_n.oid = tbl_c.relnamespace
          JOIN pg_catalog.pg_class idx_c ON idx_c.oid = i.indexrelid
         WHERE tbl_n.nspname = 'public'
           AND tbl_c.relname = 'users'
    ),
    expected_idxs(idx_name, idx_def, idx_usable) AS (
        VALUES
            ('uq_users_email_lower', $exp$CREATE UNIQUE INDEX uq_users_email_lower ON public.users USING btree (lower(email))$exp$, true),
            ('users_pkey',           $exp$CREATE UNIQUE INDEX users_pkey ON public.users USING btree (user_id)$exp$, true)
    )
    SELECT count(*) INTO v_idx_drift FROM (
        (SELECT * FROM actual_idxs EXCEPT SELECT * FROM expected_idxs)
        UNION ALL
        (SELECT * FROM expected_idxs EXCEPT SELECT * FROM actual_idxs)
    ) AS diff;
    IF v_idx_drift <> 0 THEN
        RAISE EXCEPTION '0009 preflight failed: drifted public.users indexes vs a145a51e baseline (diff=%)', v_idx_drift;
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
       AND EXISTS (SELECT 1 FROM jsonb_each(creds))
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
    revocation_credentials JSONB NOT NULL,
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

-- Staged least-privilege grant propagation for existing non-superuser, non-owner runtime roles
-- holding full DML (SELECT/INSERT/UPDATE/DELETE) on BOTH public.users AND public.refresh_tokens.
DO $$
DECLARE
    v_role RECORD;
BEGIN
    FOR v_role IN
        WITH users_dml AS (
            SELECT acl.grantee
              FROM pg_catalog.pg_class c
              CROSS JOIN LATERAL pg_catalog.aclexplode(c.relacl) AS acl
             WHERE c.oid = 'public.users'::regclass
               AND acl.grantee <> 0
               AND acl.privilege_type IN ('SELECT', 'INSERT', 'UPDATE', 'DELETE')
             GROUP BY acl.grantee
            HAVING count(DISTINCT acl.privilege_type) = 4
        ),
        rt_dml AS (
            SELECT acl.grantee
              FROM pg_catalog.pg_class c
              CROSS JOIN LATERAL pg_catalog.aclexplode(c.relacl) AS acl
             WHERE c.oid = 'public.refresh_tokens'::regclass
               AND acl.grantee <> 0
               AND acl.privilege_type IN ('SELECT', 'INSERT', 'UPDATE', 'DELETE')
             GROUP BY acl.grantee
            HAVING count(DISTINCT acl.privilege_type) = 4
        )
        SELECT r.rolname
          FROM users_dml u
          JOIN rt_dml rt ON rt.grantee = u.grantee
          JOIN pg_catalog.pg_roles r ON r.oid = u.grantee
         WHERE NOT r.rolsuper
           AND r.oid <> (SELECT relowner FROM pg_catalog.pg_class WHERE oid = 'public.users'::regclass)
    LOOP
        EXECUTE format(
            'GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.user_identities, public.apple_auth_challenges, public.apple_revocation_outbox TO %I',
            v_role.rolname
        );
        EXECUTE format(
            'GRANT USAGE, SELECT ON SEQUENCE public.user_identities_id_seq TO %I',
            v_role.rolname
        );
        EXECUTE format(
            'GRANT EXECUTE ON FUNCTION public.is_valid_apple_revocation_credentials(jsonb) TO %I',
            v_role.rolname
        );
    END LOOP;
END
$$;

COMMIT;
