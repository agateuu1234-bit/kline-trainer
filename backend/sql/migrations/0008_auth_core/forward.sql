-- Migration 0008: auth_core (WP-B1)
-- 新增纯后端账号表 public.users 与 Refresh Token 族表 public.refresh_tokens（0 新序列）
-- 前置要求：库已处于 0007_multi_tenant_user_training_sets 完成态，且 user_training_sets 中无 ^usr_[0-9a-f]{32}$ 行。

BEGIN;

SET LOCAL search_path = public, pg_temp;

DO $$
DECLARE
    v_col_sig text;
    v_want_col_sig text;
    v_con_sig text;
    v_want_con_sig text;
    v_idx_sig text;
    v_want_idx_sig text;
    v_managed_cnt bigint;
BEGIN
    IF to_regclass('public.users') IS NOT NULL OR to_regclass('public.refresh_tokens') IS NOT NULL THEN
        RAISE EXCEPTION '0008 forward aborted (fail-closed): public.users or public.refresh_tokens already exists.';
    END IF;

    IF to_regclass('public.training_sets') IS NULL OR to_regclass('public.user_training_sets') IS NULL THEN
        RAISE EXCEPTION '0008 forward aborted (fail-closed): 0007 baseline tables (public.training_sets / public.user_training_sets) missing.';
    END IF;

    EXECUTE 'LOCK TABLE public.training_sets, public.user_training_sets IN SHARE MODE';

    SELECT string_agg(
               a.attname || ':' || format_type(a.atttypid, a.atttypmod) || ':' ||
               a.attnotnull::text || ':' || COALESCE(pg_get_expr(d.adbin, d.adrelid), ''),
               '|' ORDER BY a.attnum
           )
      INTO v_col_sig
      FROM pg_attribute a
      JOIN pg_class c ON c.oid = a.attrelid
      JOIN pg_namespace n ON n.oid = c.relnamespace
      LEFT JOIN pg_attrdef d ON d.adrelid = a.attrelid AND d.adnum = a.attnum
     WHERE n.nspname = 'public'
       AND c.relname = 'user_training_sets'
       AND a.attnum > 0
       AND NOT a.attisdropped;

    v_want_col_sig :=
        'user_id:text:true:|' ||
        'training_set_id:integer:true:|' ||
        'status:character varying(16):true:|' ||
        'lease_id:uuid:true:|' ||
        'leased_at:timestamp with time zone:true:|' ||
        'lease_expires_at:timestamp with time zone:true:|' ||
        'completed_at:timestamp with time zone:false:|' ||
        'updated_at:timestamp with time zone:true:now()';

    IF v_col_sig IS DISTINCT FROM v_want_col_sig THEN
        RAISE EXCEPTION '0008 forward aborted (fail-closed): 0007 public.user_training_sets columns drifted: %', COALESCE(v_col_sig, '<NULL>');
    END IF;

    SELECT string_agg(
               con.conname || '=' || con.convalidated::text || '=' || pg_get_constraintdef(con.oid, true),
               E'\n' ORDER BY con.conname
           )
      INTO v_con_sig
      FROM pg_constraint con
      JOIN pg_class c ON c.oid = con.conrelid
      JOIN pg_namespace n ON n.oid = c.relnamespace
     WHERE n.nspname = 'public'
       AND c.relname = 'user_training_sets'
       AND con.contype IN ('p', 'f', 'u', 'c');

    v_want_con_sig :=
        E'ck_user_training_sets_state_invariant=true=CHECK ((status::text = ANY (ARRAY[\'reserved\'::character varying, \'sent\'::character varying]::text[])) AND completed_at IS NULL OR status::text = \'completed\'::text AND completed_at IS NOT NULL)\n' ||
        E'ck_user_training_sets_status=true=CHECK (status::text = ANY (ARRAY[\'reserved\'::character varying, \'sent\'::character varying, \'completed\'::character varying]::text[]))\n' ||
        E'ck_user_training_sets_time_order=true=CHECK (lease_expires_at >= leased_at)\n' ||
        E'ck_user_training_sets_user_id=true=CHECK (user_id ~ \'^[A-Za-z0-9._:@-]{1,128}$\'::text)\n' ||
        E'user_training_sets_pkey=true=PRIMARY KEY (user_id, training_set_id)\n' ||
        'user_training_sets_training_set_id_fkey=true=FOREIGN KEY (training_set_id) REFERENCES training_sets(id) ON DELETE RESTRICT';

    IF v_con_sig IS DISTINCT FROM v_want_con_sig THEN
        RAISE EXCEPTION '0008 forward aborted (fail-closed): 0007 public.user_training_sets constraints drifted: %', COALESCE(v_con_sig, '<NULL>');
    END IF;

    SELECT string_agg(
               ic.relname || '|' || idx.indisvalid::text || '|' || idx.indisready::text || '|' ||
               idx.indislive::text || '|' || pg_get_indexdef(idx.indexrelid),
               E'\n' ORDER BY ic.relname
           )
      INTO v_idx_sig
      FROM pg_index idx
      JOIN pg_class c ON c.oid = idx.indrelid
      JOIN pg_namespace n ON n.oid = c.relnamespace
      JOIN pg_class ic ON ic.oid = idx.indexrelid
     WHERE n.nspname = 'public'
       AND c.relname = 'user_training_sets';

    v_want_idx_sig :=
        E'idx_user_training_sets_lease_expire|true|true|true|CREATE INDEX idx_user_training_sets_lease_expire ON public.user_training_sets USING btree (lease_expires_at) WHERE ((status)::text = \'reserved\'::text)\n' ||
        E'idx_user_training_sets_training_set_id|true|true|true|CREATE INDEX idx_user_training_sets_training_set_id ON public.user_training_sets USING btree (training_set_id)\n' ||
        E'idx_user_training_sets_user_status|true|true|true|CREATE INDEX idx_user_training_sets_user_status ON public.user_training_sets USING btree (user_id, status, lease_expires_at)\n' ||
        'user_training_sets_pkey|true|true|true|CREATE UNIQUE INDEX user_training_sets_pkey ON public.user_training_sets USING btree (user_id, training_set_id)';

    IF v_idx_sig IS DISTINCT FROM v_want_idx_sig THEN
        RAISE EXCEPTION '0008 forward aborted (fail-closed): 0007 public.user_training_sets indexes drifted: %', COALESCE(v_idx_sig, '<NULL>');
    END IF;

    SELECT count(*) INTO v_managed_cnt
      FROM public.user_training_sets
     WHERE user_id ~ '^usr_[0-9a-f]{32}$';
    IF v_managed_cnt > 0 THEN
        RAISE EXCEPTION '0008 forward aborted (fail-closed): found % orphan/legacy rows in public.user_training_sets matching ^usr_[0-9a-f]{32}$', v_managed_cnt;
    END IF;
END $$;

CREATE TABLE public.users (
    user_id       TEXT PRIMARY KEY,
    email         TEXT NOT NULL,
    password_hash TEXT NOT NULL,
    display_name  TEXT NULL,
    status        VARCHAR(16) NOT NULL DEFAULT 'active',
    created_at    TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at    TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    CONSTRAINT ck_users_user_id CHECK (user_id ~ '^usr_[0-9a-f]{32}$'),
    CONSTRAINT ck_users_email_normalized CHECK (
        email = lower(btrim(email))
        AND length(email) BETWEEN 3 AND 254
        AND position('@' IN email) > 1
    ),
    CONSTRAINT ck_users_password_hash_nonempty CHECK (length(password_hash) > 0),
    CONSTRAINT ck_users_display_name_len CHECK (
        display_name IS NULL OR length(display_name) BETWEEN 1 AND 64
    ),
    CONSTRAINT ck_users_status CHECK (status IN ('active', 'disabled'))
);

CREATE UNIQUE INDEX uq_users_email_lower
  ON public.users (lower(email));

CREATE TABLE public.refresh_tokens (
    token_hash       CHAR(64) PRIMARY KEY,
    user_id          TEXT NOT NULL REFERENCES public.users(user_id) ON DELETE CASCADE,
    family_id        UUID NOT NULL,
    device_info      TEXT NULL,
    auth_time        TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    expires_at       TIMESTAMPTZ NOT NULL,
    revoked_at       TIMESTAMPTZ NULL,
    replaced_by_hash CHAR(64) NULL,
    created_at       TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    CONSTRAINT ck_refresh_tokens_hash_hex CHECK (token_hash ~ '^[0-9a-f]{64}$'),
    CONSTRAINT ck_refresh_tokens_device_info_len CHECK (
        device_info IS NULL OR length(device_info) <= 256
    ),
    CONSTRAINT ck_refresh_tokens_time_order CHECK (expires_at > created_at),
    CONSTRAINT ck_refresh_tokens_replaced_hash CHECK (
        replaced_by_hash IS NULL OR replaced_by_hash ~ '^[0-9a-f]{64}$'
    ),
    CONSTRAINT ck_refresh_tokens_replaced_implies_revoked CHECK (
        replaced_by_hash IS NULL OR revoked_at IS NOT NULL
    )
);

CREATE INDEX idx_refresh_tokens_user_id
  ON public.refresh_tokens (user_id);

CREATE INDEX idx_refresh_tokens_family_id
  ON public.refresh_tokens (family_id);

CREATE INDEX idx_refresh_tokens_expires_at
  ON public.refresh_tokens (expires_at) WHERE revoked_at IS NULL;

COMMIT;
