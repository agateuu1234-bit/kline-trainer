-- backend/sql/migrations/0010_sync_settled_stream/forward.sql
-- WP-B3: 跨设备同步 A 路（已结算不可变增量流 + 级联墓碑 + O(1) 配额列 + 独立序列）
--
-- 严格范围：
--   - public.users 新增 8 个 A 路 O(1) 计数/水位列 + 2 条 CHECK 约束
--   - 新增 1 个独立序列 public.sync_settled_seq
--   - 新增 4 张业务表：sync_training_epochs / sync_training_records /
--     sync_trade_operations / sync_deleted_identities
--   - 仅限 A 路，不含任何可变状态同步对象

BEGIN;

SET LOCAL search_path = pg_catalog, public;

DO $$
DECLARE
    v_missing_0009 TEXT;
    v_existing_0010 TEXT;
    v_existing_cols TEXT;
BEGIN
    SELECT string_agg(t, ', ' ORDER BY t)
      INTO v_missing_0009
      FROM unnest(ARRAY[
          'public.users',
          'public.refresh_tokens',
          'public.user_identities',
          'public.apple_auth_challenges',
          'public.apple_revocation_outbox',
          'public.user_training_sets'
      ]) AS t
     WHERE to_regclass(t) IS NULL;
    IF v_missing_0009 IS NOT NULL THEN
        RAISE EXCEPTION '0010/forward.sql preflight 失败：缺少 0009 基线表 %', v_missing_0009;
    END IF;

    SELECT string_agg(obj, ', ' ORDER BY obj)
      INTO v_existing_0010
      FROM unnest(ARRAY[
          'public.sync_training_epochs',
          'public.sync_training_records',
          'public.sync_trade_operations',
          'public.sync_deleted_identities',
          'public.sync_settled_seq'
      ]) AS obj
     WHERE to_regclass(obj) IS NOT NULL;
    IF v_existing_0010 IS NOT NULL THEN
        RAISE EXCEPTION '0010/forward.sql preflight 失败：目标对象已存在（疑似重复执行或半状态）%', v_existing_0010;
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
           'sync_payload_bytes',
           'sync_live_epochs',
           'sync_total_epochs',
           'sync_live_records',
           'sync_deleted_records',
           'sync_live_trade_ops',
           'sync_deleted_trade_ops',
           'settled_seq_watermark'
       ]);
    IF v_existing_cols IS NOT NULL THEN
        RAISE EXCEPTION '0010/forward.sql preflight 失败：public.users 已存在 0010 同期列 %', v_existing_cols;
    END IF;
END $$;

LOCK TABLE public.users IN ACCESS EXCLUSIVE MODE;

DO $$
DECLARE
    v_drift TEXT;
BEGIN
    -- 1) 验证 public.users 精确 7 列（PR#292 0009 完成态）
    WITH expected_cols(col, want_type, want_notnull, want_default) AS (
        VALUES
            ('user_id', 'text', true, ''),
            ('email', 'text', false, ''),
            ('password_hash', 'text', false, ''),
            ('display_name', 'text', false, ''),
            ('status', 'character varying(16)', true, '''active''::character varying'),
            ('created_at', 'timestamp with time zone', true, 'now()'),
            ('updated_at', 'timestamp with time zone', true, 'now()')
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
        RAISE EXCEPTION '0010/forward.sql preflight 失败：public.users 列结构非 0009 基线：%', v_drift;
    END IF;

    -- 2) 验证 public.users 精确 7 条已验证（convalidated = true）约束
    WITH expected_cons(conname, want_def, want_valid) AS (
        VALUES
            ('users_pkey', 'PRIMARY KEY (user_id)', true),
            ('ck_users_display_name_len', 'CHECK (((display_name IS NULL) OR ((length(display_name) >= 1) AND (length(display_name) <= 64))))', true),
            ('ck_users_email_normalized', 'CHECK (((email IS NULL) OR ((email = lower(btrim(email))) AND ((length(email) >= 3) AND (length(email) <= 254)) AND (POSITION((''@''::text) IN (email)) > 1))))', true),
            ('ck_users_email_password_pair', 'CHECK (((email IS NULL) = (password_hash IS NULL)))', true),
            ('ck_users_password_hash_nonempty', 'CHECK (((password_hash IS NULL) OR (length(password_hash) > 0)))', true),
            ('ck_users_status', 'CHECK (((status)::text = ANY ((ARRAY[''active''::character varying, ''disabled''::character varying])::text[])))', true),
            ('ck_users_user_id', 'CHECK ((user_id ~ ''^usr_[0-9a-f]{32}$''::text))', true)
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
        RAISE EXCEPTION '0010/forward.sql preflight 失败：public.users 约束非 0009 已验证基线（含 NOT VALID 检测）：%', v_drift;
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
        RAISE EXCEPTION '0010/forward.sql preflight 失败：public.users 索引非 0009 有效基线（含 INVALID 检测）：%', v_drift;
    END IF;
END $$;

ALTER TABLE public.users
    ADD COLUMN sync_payload_bytes BIGINT NOT NULL DEFAULT 0,
    ADD COLUMN sync_live_epochs BIGINT NOT NULL DEFAULT 0,
    ADD COLUMN sync_total_epochs BIGINT NOT NULL DEFAULT 0,
    ADD COLUMN sync_live_records BIGINT NOT NULL DEFAULT 0,
    ADD COLUMN sync_deleted_records BIGINT NOT NULL DEFAULT 0,
    ADD COLUMN sync_live_trade_ops BIGINT NOT NULL DEFAULT 0,
    ADD COLUMN sync_deleted_trade_ops BIGINT NOT NULL DEFAULT 0,
    ADD COLUMN settled_seq_watermark BIGINT NOT NULL DEFAULT 0,
    ADD CONSTRAINT ck_users_sync_settled_nonneg CHECK (
        sync_payload_bytes >= 0
        AND sync_live_epochs >= 0
        AND sync_total_epochs >= 0
        AND sync_live_records >= 0
        AND sync_deleted_records >= 0
        AND sync_live_trade_ops >= 0
        AND sync_deleted_trade_ops >= 0
        AND settled_seq_watermark >= 0
    ),
    ADD CONSTRAINT ck_users_sync_epochs_total_ge_live CHECK (sync_total_epochs >= sync_live_epochs);

CREATE SEQUENCE public.sync_settled_seq
    AS BIGINT
    START WITH 1
    INCREMENT BY 1
    MINVALUE 1
    NO MAXVALUE
    CACHE 1;

CREATE TABLE public.sync_training_epochs (
    user_id             TEXT NOT NULL REFERENCES public.users(user_id) ON DELETE CASCADE,
    epoch_id            UUID NOT NULL,
    epoch_number        INTEGER NOT NULL CONSTRAINT ck_sync_epochs_number CHECK (epoch_number >= 1),
    epoch_version       INTEGER NOT NULL DEFAULT 1 CONSTRAINT ck_sync_epochs_version CHECK (epoch_version >= 1),
    revision            INTEGER NOT NULL DEFAULT 1 CONSTRAINT ck_sync_epochs_revision CHECK (revision >= 1),
    status              VARCHAR(16) NOT NULL CONSTRAINT ck_sync_epochs_status CHECK (status IN ('active', 'archived')),
    created_seq         BIGINT NOT NULL CONSTRAINT ck_sync_epochs_created_seq CHECK (created_seq >= 1),
    archived_seq        BIGINT NULL CONSTRAINT ck_sync_epochs_archived_seq CHECK (archived_seq IS NULL OR archived_seq >= created_seq),
    supersedes_epoch_id UUID NULL,
    current_capital     DOUBLE PRECISION NOT NULL CONSTRAINT ck_sync_epochs_current_capital CHECK (
        current_capital >= 0
        AND current_capital <> 'NaN'::double precision
        AND current_capital <> 'Infinity'::double precision
    ),
    last_record_id      UUID NULL,
    last_op_digest      CHAR(64) NOT NULL CONSTRAINT ck_sync_epochs_last_op_digest CHECK (last_op_digest ~ '^[0-9a-f]{64}$'),
    sync_seq            BIGINT NOT NULL CONSTRAINT ck_sync_epochs_sync_seq CHECK (sync_seq >= created_seq),
    payload             JSONB NOT NULL CONSTRAINT ck_sync_epochs_payload_obj CHECK (jsonb_typeof(payload) = 'object'),
    payload_bytes       INTEGER NOT NULL CONSTRAINT ck_sync_epochs_payload_bytes CHECK (payload_bytes > 0),
    created_at          TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at          TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    deleted_at          TIMESTAMPTZ NULL,
    PRIMARY KEY (user_id, epoch_id),
    CONSTRAINT ck_sync_epochs_deleted_archived CHECK (deleted_at IS NULL OR status = 'archived'),
    CONSTRAINT ck_sync_epochs_status_archived_seq CHECK (
        (status = 'active' AND archived_seq IS NULL)
        OR
        (status = 'archived' AND archived_seq IS NOT NULL)
    )
);

CREATE UNIQUE INDEX uq_sync_training_epochs_single_active
    ON public.sync_training_epochs (user_id)
    WHERE status = 'active' AND deleted_at IS NULL;

CREATE UNIQUE INDEX uq_sync_training_epochs_live_number
    ON public.sync_training_epochs (user_id, epoch_number)
    WHERE deleted_at IS NULL;

CREATE INDEX idx_sync_training_epochs_user_number
    ON public.sync_training_epochs (user_id, epoch_number DESC);

CREATE INDEX idx_sync_training_epochs_user_seq
    ON public.sync_training_epochs (user_id, sync_seq, epoch_id)
    WHERE deleted_at IS NULL;

CREATE TABLE public.sync_training_records (
    user_id         TEXT NOT NULL REFERENCES public.users(user_id) ON DELETE CASCADE,
    record_id       UUID NOT NULL,
    epoch_id        UUID NOT NULL,
    epoch_revision  INTEGER NOT NULL CONSTRAINT ck_sync_records_revision CHECK (epoch_revision >= 1),
    sync_seq        BIGINT NOT NULL CONSTRAINT ck_sync_records_sync_seq CHECK (sync_seq >= 1),
    payload         JSONB NOT NULL CONSTRAINT ck_sync_records_payload_obj CHECK (jsonb_typeof(payload) = 'object'),
    payload_bytes   INTEGER NOT NULL CONSTRAINT ck_sync_records_payload_bytes CHECK (payload_bytes > 0),
    created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    PRIMARY KEY (user_id, record_id),
    CONSTRAINT fk_sync_records_epoch FOREIGN KEY (user_id, epoch_id)
        REFERENCES public.sync_training_epochs (user_id, epoch_id) ON DELETE CASCADE
);

CREATE INDEX idx_sync_training_records_user_seq
    ON public.sync_training_records (user_id, sync_seq, record_id);

CREATE INDEX idx_sync_training_records_epoch_lookup
    ON public.sync_training_records (user_id, epoch_id, epoch_revision);

CREATE TABLE public.sync_trade_operations (
    user_id         TEXT NOT NULL REFERENCES public.users(user_id) ON DELETE CASCADE,
    op_id           UUID NOT NULL,
    record_id       UUID NOT NULL,
    op_index        INTEGER NOT NULL CONSTRAINT ck_sync_trade_ops_index CHECK (op_index >= 0),
    sync_seq        BIGINT NOT NULL CONSTRAINT ck_sync_trade_ops_sync_seq CHECK (sync_seq >= 1),
    payload         JSONB NOT NULL CONSTRAINT ck_sync_trade_ops_payload_obj CHECK (jsonb_typeof(payload) = 'object'),
    payload_bytes   INTEGER NOT NULL CONSTRAINT ck_sync_trade_ops_payload_bytes CHECK (payload_bytes > 0),
    created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    PRIMARY KEY (user_id, op_id),
    CONSTRAINT fk_sync_trade_ops_record FOREIGN KEY (user_id, record_id)
        REFERENCES public.sync_training_records (user_id, record_id) ON DELETE CASCADE,
    CONSTRAINT uq_sync_trade_ops_record_index UNIQUE (user_id, record_id, op_index)
);

CREATE INDEX idx_sync_trade_operations_user_seq
    ON public.sync_trade_operations (user_id, sync_seq, record_id, op_index);

CREATE TABLE public.sync_deleted_identities (
    user_id                 TEXT NOT NULL REFERENCES public.users(user_id) ON DELETE CASCADE,
    entity_type             VARCHAR(24) NOT NULL CONSTRAINT ck_sync_deleted_entity_type CHECK (
        entity_type IN ('epoch', 'record', 'trade_operation')
    ),
    entity_id               UUID NOT NULL,
    cascade_parent_epoch_id UUID NULL,
    deleted_seq             BIGINT NOT NULL CONSTRAINT ck_sync_deleted_seq CHECK (deleted_seq >= 1),
    deleted_at              TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    PRIMARY KEY (user_id, entity_type, entity_id),
    CONSTRAINT ck_sync_deleted_root_shape CHECK (
        (entity_type = 'epoch' AND cascade_parent_epoch_id IS NULL)
        OR
        (entity_type IN ('record', 'trade_operation') AND cascade_parent_epoch_id IS NOT NULL)
    )
);

CREATE INDEX idx_sync_deleted_identities_pull_seq
    ON public.sync_deleted_identities (user_id, deleted_seq, entity_type, entity_id)
    WHERE cascade_parent_epoch_id IS NULL;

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
            'public.sync_training_epochs, public.sync_training_records, '
            'public.sync_trade_operations, public.sync_deleted_identities TO %I',
            v_role_name
        );
        EXECUTE format(
            'GRANT USAGE, SELECT ON SEQUENCE public.sync_settled_seq TO %I',
            v_role_name
        );
    END LOOP;
END $$;

COMMIT;
