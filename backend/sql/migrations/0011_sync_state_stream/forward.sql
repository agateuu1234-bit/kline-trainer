-- backend/sql/migrations/0011_sync_state_stream/forward.sql
-- WP-B4: 跨设备同步 B 路（可变状态、画线载体、乐观锁版本与 1 个独立序列）
--
-- 严格范围：
--   - public.users 新增 3 个 B 路计数/水位列 + 2 条 CHECK 约束
--   - 新增 1 个独立序列 public.sync_state_seq
--   - 新增 3 张业务表：sync_user_settings / sync_review_archives / sync_pending_states
--   - 仅限 B 路可变状态对象

BEGIN;

SET LOCAL search_path = pg_catalog, public;

DO $$
DECLARE
    v_missing_0010 TEXT;
    v_existing_0011 TEXT;
    v_existing_cols TEXT;
BEGIN
    SELECT string_agg(t, ', ' ORDER BY t)
      INTO v_missing_0010
      FROM unnest(ARRAY[
          'public.users',
          'public.refresh_tokens',
          'public.user_identities',
          'public.apple_auth_challenges',
          'public.apple_revocation_outbox',
          'public.user_training_sets',
          'public.sync_training_epochs',
          'public.sync_training_records',
          'public.sync_trade_operations',
          'public.sync_deleted_identities',
          'public.sync_settled_seq'
      ]) AS t
     WHERE to_regclass(t) IS NULL;
    IF v_missing_0010 IS NOT NULL THEN
        RAISE EXCEPTION '0011/forward.sql preflight 失败：缺少 0010 基线对象 %', v_missing_0010;
    END IF;

    SELECT string_agg(obj, ', ' ORDER BY obj)
      INTO v_existing_0011
      FROM unnest(ARRAY[
          'public.sync_user_settings',
          'public.sync_review_archives',
          'public.sync_pending_states',
          'public.sync_state_seq'
      ]) AS obj
     WHERE to_regclass(obj) IS NOT NULL;
    IF v_existing_0011 IS NOT NULL THEN
        RAISE EXCEPTION '0011/forward.sql preflight 失败：目标对象已存在（疑似重复执行或半状态）%', v_existing_0011;
    END IF;

    SELECT string_agg(a.attname, ', ' ORDER BY a.attname)
      INTO v_existing_cols
      FROM pg_catalog.pg_attribute a
      JOIN pg_catalog.pg_class c     ON c.oid = a.attrelid
      JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
     WHERE n.nspname = 'public'
       AND c.relname = 'users'
       AND a.attnum > 0
       AND NOT a.attisdropped
       AND a.attname = ANY(ARRAY[
           'sync_live_review_archives',
           'sync_total_review_archives',
           'state_seq_watermark'
       ]);
    IF v_existing_cols IS NOT NULL THEN
        RAISE EXCEPTION '0011/forward.sql preflight 失败：public.users 已存在 0011 同期列 %', v_existing_cols;
    END IF;
END $$;

LOCK TABLE public.users IN ACCESS EXCLUSIVE MODE;

DO $$
DECLARE
    v_drift TEXT;
BEGIN
    -- 1) 验证 public.users 精确 15 列（PR#294 0010 完成态）
    WITH expected_cols(col, want_type, want_notnull, want_default) AS (
        VALUES
            ('user_id', 'text', true, ''),
            ('email', 'text', false, ''),
            ('password_hash', 'text', false, ''),
            ('display_name', 'text', false, ''),
            ('status', 'character varying(16)', true, '''active''::character varying'),
            ('created_at', 'timestamp with time zone', true, 'now()'),
            ('updated_at', 'timestamp with time zone', true, 'now()'),
            ('sync_payload_bytes', 'bigint', true, '0'),
            ('sync_live_epochs', 'bigint', true, '0'),
            ('sync_total_epochs', 'bigint', true, '0'),
            ('sync_live_records', 'bigint', true, '0'),
            ('sync_deleted_records', 'bigint', true, '0'),
            ('sync_live_trade_ops', 'bigint', true, '0'),
            ('sync_deleted_trade_ops', 'bigint', true, '0'),
            ('settled_seq_watermark', 'bigint', true, '0')
    ),
    got_cols AS (
        SELECT a.attname AS col,
               pg_catalog.format_type(a.atttypid, a.atttypmod) AS got_type,
               a.attnotnull AS got_notnull,
               COALESCE(pg_catalog.pg_get_expr(d.adbin, d.adrelid), '') AS got_default
          FROM pg_catalog.pg_attribute a
          JOIN pg_catalog.pg_class c     ON c.oid = a.attrelid
          JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
          LEFT JOIN pg_catalog.pg_attrdef d ON d.adrelid = a.attrelid AND d.adnum = a.attnum
         WHERE n.nspname = 'public'
           AND c.relname = 'users'
           AND a.attnum > 0
           AND NOT a.attisdropped
    ),
    diff AS (
        (SELECT 'col: ' || col || '|' || want_type || '|' || want_notnull || '|' || want_default AS msg FROM expected_cols
         EXCEPT
         SELECT 'col: ' || col || '|' || got_type || '|' || got_notnull || '|' || got_default FROM got_cols)
        UNION ALL
        (SELECT 'col: ' || col || '|' || got_type || '|' || got_notnull || '|' || got_default FROM got_cols
         EXCEPT
         SELECT 'col: ' || col || '|' || want_type || '|' || want_notnull || '|' || want_default FROM expected_cols)
    )
    SELECT string_agg(msg, '; ' ORDER BY msg) INTO v_drift FROM diff;
    IF v_drift IS NOT NULL THEN
        RAISE EXCEPTION '0011/forward.sql preflight 失败：public.users 列结构非 0010 基线：%', v_drift;
    END IF;

    -- 2) 验证 public.users 精确 9 条已验证（convalidated = true）约束
    WITH expected_cons(conname, want_def, want_valid) AS (
        VALUES
            ('users_pkey', 'PRIMARY KEY (user_id)', true),
            ('ck_users_display_name_len', 'CHECK (((display_name IS NULL) OR ((length(display_name) >= 1) AND (length(display_name) <= 64))))', true),
            ('ck_users_email_normalized', 'CHECK (((email IS NULL) OR ((email = lower(btrim(email))) AND ((length(email) >= 3) AND (length(email) <= 254)) AND (POSITION((''@''::text) IN (email)) > 1))))', true),
            ('ck_users_email_password_pair', 'CHECK (((email IS NULL) = (password_hash IS NULL)))', true),
            ('ck_users_password_hash_nonempty', 'CHECK (((password_hash IS NULL) OR (length(password_hash) > 0)))', true),
            ('ck_users_status', 'CHECK (((status)::text = ANY ((ARRAY[''active''::character varying, ''disabled''::character varying])::text[])))', true),
            ('ck_users_user_id', 'CHECK ((user_id ~ ''^usr_[0-9a-f]{32}$''::text))', true),
            ('ck_users_sync_settled_nonneg', 'CHECK (((sync_payload_bytes >= 0) AND (sync_live_epochs >= 0) AND (sync_total_epochs >= 0) AND (sync_live_records >= 0) AND (sync_deleted_records >= 0) AND (sync_live_trade_ops >= 0) AND (sync_deleted_trade_ops >= 0) AND (settled_seq_watermark >= 0)))', true),
            ('ck_users_sync_epochs_total_ge_live', 'CHECK ((sync_total_epochs >= sync_live_epochs))', true)
    ),
    got_cons AS (
        SELECT con.conname,
               pg_catalog.pg_get_constraintdef(con.oid) AS got_def,
               con.convalidated AS got_valid
          FROM pg_catalog.pg_constraint con
          JOIN pg_catalog.pg_class c     ON c.oid = con.conrelid
          JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
         WHERE n.nspname = 'public'
           AND c.relname = 'users'
           AND con.contype IN ('p', 'f', 'u', 'c')
    ),
    diff AS (
        (SELECT 'con: ' || conname || '|' || want_def || '|valid=' || want_valid AS msg FROM expected_cons
         EXCEPT
         SELECT 'con: ' || conname || '|' || got_def || '|valid=' || got_valid FROM got_cons)
        UNION ALL
        (SELECT 'con: ' || conname || '|' || got_def || '|valid=' || got_valid FROM got_cons
         EXCEPT
         SELECT 'con: ' || conname || '|' || want_def || '|valid=' || want_valid FROM expected_cons)
    )
    SELECT string_agg(msg, '; ' ORDER BY msg) INTO v_drift FROM diff;
    IF v_drift IS NOT NULL THEN
        RAISE EXCEPTION '0011/forward.sql preflight 失败：public.users 约束非 0010 已验证基线（含 NOT VALID 检测）：%', v_drift;
    END IF;

    -- 3) 验证 public.users 精确 2 条有效且就绪（indisvalid AND indisready）索引
    WITH expected_idxs(idxname, want_def, want_ready) AS (
        VALUES
            ('users_pkey', 'CREATE UNIQUE INDEX users_pkey ON public.users USING btree (user_id)', true),
            ('uq_users_email_lower', 'CREATE UNIQUE INDEX uq_users_email_lower ON public.users USING btree (lower(email)) WHERE (email IS NOT NULL)', true)
    ),
    got_idxs AS (
        SELECT ci.relname AS idxname,
               pg_catalog.pg_get_indexdef(ci.oid) AS got_def,
               (idx.indisvalid AND idx.indisready) AS got_ready
          FROM pg_catalog.pg_index idx
          JOIN pg_catalog.pg_class ct    ON ct.oid = idx.indrelid
          JOIN pg_catalog.pg_namespace n ON n.oid = ct.relnamespace
          JOIN pg_catalog.pg_class ci    ON ci.oid = idx.indexrelid
         WHERE n.nspname = 'public'
           AND ct.relname = 'users'
    ),
    diff AS (
        (SELECT 'idx: ' || idxname || '|' || want_def || '|ready=' || want_ready AS msg FROM expected_idxs
         EXCEPT
         SELECT 'idx: ' || idxname || '|' || got_def || '|ready=' || got_ready FROM got_idxs)
        UNION ALL
        (SELECT 'idx: ' || idxname || '|' || got_def || '|ready=' || got_ready FROM got_idxs
         EXCEPT
         SELECT 'idx: ' || idxname || '|' || want_def || '|ready=' || want_ready FROM expected_idxs)
    )
    SELECT string_agg(msg, '; ' ORDER BY msg) INTO v_drift FROM diff;
    IF v_drift IS NOT NULL THEN
        RAISE EXCEPTION '0011/forward.sql preflight 失败：public.users 索引非 0010 有效基线（含 INVALID 检测）：%', v_drift;
    END IF;
END $$;

ALTER TABLE public.users
    ADD COLUMN sync_live_review_archives BIGINT NOT NULL DEFAULT 0,
    ADD COLUMN sync_total_review_archives BIGINT NOT NULL DEFAULT 0,
    ADD COLUMN state_seq_watermark BIGINT NOT NULL DEFAULT 0,
    ADD CONSTRAINT ck_users_sync_state_nonneg CHECK (
        sync_live_review_archives >= 0
        AND sync_total_review_archives >= 0
        AND state_seq_watermark >= 0
    ),
    ADD CONSTRAINT ck_users_sync_archives_total_ge_live CHECK (sync_total_review_archives >= sync_live_review_archives);

CREATE SEQUENCE public.sync_state_seq
    AS BIGINT
    START WITH 1
    INCREMENT BY 1
    MINVALUE 1
    NO MAXVALUE
    CACHE 1;

CREATE TABLE public.sync_user_settings (
    user_id       TEXT PRIMARY KEY REFERENCES public.users(user_id) ON DELETE CASCADE,
    version       BIGINT NOT NULL DEFAULT 1 CONSTRAINT ck_sync_user_settings_version CHECK (version >= 1),
    state_seq     BIGINT NOT NULL CONSTRAINT ck_sync_user_settings_state_seq CHECK (state_seq >= 1),
    payload       JSONB NOT NULL CONSTRAINT ck_sync_user_settings_payload_obj CHECK (jsonb_typeof(payload) = 'object'),
    payload_bytes INTEGER NOT NULL CONSTRAINT ck_sync_user_settings_payload_bytes CHECK (payload_bytes > 0),
    updated_at    TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX idx_sync_user_settings_seq
    ON public.sync_user_settings (user_id, state_seq);

CREATE TABLE public.sync_review_archives (
    user_id       TEXT NOT NULL REFERENCES public.users(user_id) ON DELETE CASCADE,
    archive_id    UUID NOT NULL,
    version       BIGINT NOT NULL DEFAULT 1 CONSTRAINT ck_sync_review_archives_version CHECK (version >= 1),
    state_seq     BIGINT NOT NULL CONSTRAINT ck_sync_review_archives_state_seq CHECK (state_seq >= 1),
    payload       JSONB NULL,
    payload_bytes INTEGER NOT NULL DEFAULT 0 CONSTRAINT ck_sync_review_archives_payload_bytes CHECK (payload_bytes >= 0),
    created_at    TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at    TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    deleted_at    TIMESTAMPTZ NULL,
    PRIMARY KEY (user_id, archive_id),
    CONSTRAINT ck_sync_review_archives_tombstone_state CHECK (
        (deleted_at IS NULL AND payload IS NOT NULL AND jsonb_typeof(payload) = 'object' AND payload_bytes > 0)
        OR
        (deleted_at IS NOT NULL AND payload IS NULL AND payload_bytes = 0)
    )
);

CREATE INDEX idx_sync_review_archives_user_seq
    ON public.sync_review_archives (user_id, state_seq, archive_id);

CREATE INDEX idx_sync_review_archives_live
    ON public.sync_review_archives (user_id, archive_id)
    WHERE deleted_at IS NULL;

CREATE TABLE public.sync_pending_states (
    user_id                     TEXT NOT NULL REFERENCES public.users(user_id) ON DELETE CASCADE,
    slot                        VARCHAR(32) NOT NULL CONSTRAINT ck_sync_pending_states_slot CHECK (slot IN ('pending_training', 'pending_replay')),
    version                     BIGINT NOT NULL DEFAULT 1 CONSTRAINT ck_sync_pending_states_version CHECK (version >= 1),
    state_seq                   BIGINT NOT NULL CONSTRAINT ck_sync_pending_states_state_seq CHECK (state_seq >= 1),
    payload                     JSONB NULL,
    training_set_filename       TEXT NULL,
    training_set_schema_version INTEGER NULL,
    payload_bytes               INTEGER NOT NULL DEFAULT 0 CONSTRAINT ck_sync_pending_states_payload_bytes CHECK (payload_bytes >= 0),
    updated_at                  TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    PRIMARY KEY (user_id, slot),
    CONSTRAINT ck_sync_pending_states_triple CHECK (
        (
            payload IS NULL
            AND training_set_filename IS NULL
            AND training_set_schema_version IS NULL
            AND payload_bytes = 0
        )
        OR (
            payload IS NOT NULL
            AND jsonb_typeof(payload) = 'object'
            AND training_set_filename IS NOT NULL
            AND length(training_set_filename) BETWEEN 5 AND 255
            AND training_set_filename = btrim(training_set_filename)
            AND training_set_schema_version IS NOT NULL
            AND training_set_schema_version >= 1
            AND payload_bytes > 0
        )
    )
);

CREATE INDEX idx_sync_pending_states_user_seq
    ON public.sync_pending_states (user_id, state_seq, slot);

DO $$
DECLARE
    v_role_name TEXT;
    v_users_owner OID;
    v_rt_owner OID;
BEGIN
    SELECT relowner INTO v_users_owner FROM pg_catalog.pg_class WHERE oid = 'public.users'::regclass;
    SELECT relowner INTO v_rt_owner FROM pg_catalog.pg_class WHERE oid = 'public.refresh_tokens'::regclass;

    FOR v_role_name IN
        SELECT r.rolname
          FROM pg_catalog.pg_roles r
         WHERE NOT r.rolsuper
           AND r.oid <> v_users_owner
           AND r.oid <> v_rt_owner
           AND pg_catalog.has_table_privilege(r.oid, 'public.users'::regclass, 'SELECT')
           AND pg_catalog.has_table_privilege(r.oid, 'public.users'::regclass, 'INSERT')
           AND pg_catalog.has_table_privilege(r.oid, 'public.users'::regclass, 'UPDATE')
           AND pg_catalog.has_table_privilege(r.oid, 'public.users'::regclass, 'DELETE')
           AND pg_catalog.has_table_privilege(r.oid, 'public.refresh_tokens'::regclass, 'SELECT')
           AND pg_catalog.has_table_privilege(r.oid, 'public.refresh_tokens'::regclass, 'INSERT')
           AND pg_catalog.has_table_privilege(r.oid, 'public.refresh_tokens'::regclass, 'UPDATE')
           AND pg_catalog.has_table_privilege(r.oid, 'public.refresh_tokens'::regclass, 'DELETE')
         ORDER BY r.rolname
    LOOP
        EXECUTE format(
            'GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE '
            'public.sync_user_settings, public.sync_review_archives, '
            'public.sync_pending_states TO %I',
            v_role_name
        );
        EXECUTE format(
            'GRANT USAGE, SELECT ON SEQUENCE public.sync_state_seq TO %I',
            v_role_name
        );
    END LOOP;
END $$;

COMMIT;
