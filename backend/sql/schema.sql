-- Kline Trainer PostgreSQL schema v1.4 + migration 0004/0007/0008（QMT + 多租户 + 纯后端认证核心）
-- 覆盖范围：stocks / klines / stock_coverage / training_sets / user_training_sets / users / refresh_tokens
-- Baseline：v1.4 fresh state + 0004 + 0005 + 0006 + 0007 + 0008（纯后端邮箱认证核心）
-- 变更策略：加列只追加；破坏性变更走 migration forward/rollback（Wave 1 B3 owner）

BEGIN;

CREATE TABLE IF NOT EXISTS stocks (
    code VARCHAR(10) PRIMARY KEY,
    name VARCHAR(50) NOT NULL
);

CREATE TABLE IF NOT EXISTS klines (
    id BIGSERIAL PRIMARY KEY,
    stock_code VARCHAR(10) NOT NULL REFERENCES stocks(code),
    period VARCHAR(10) NOT NULL,
    datetime BIGINT NOT NULL,
    open DOUBLE PRECISION NOT NULL,
    high DOUBLE PRECISION NOT NULL,
    low DOUBLE PRECISION NOT NULL,
    close DOUBLE PRECISION NOT NULL,
    volume BIGINT NOT NULL,
    amount DECIMAL(16,2),
    ticket_index INTEGER,
    ma66 DECIMAL(10,4),
    boll_upper DECIMAL(10,4),
    boll_mid DECIMAL(10,4),
    boll_lower DECIMAL(10,4),
    macd_diff DECIMAL(10,6),
    macd_dea DECIMAL(10,6),
    macd_bar DECIMAL(10,6),
    UNIQUE(stock_code, period, datetime),
    -- 价格不变量下沉到 DB 层（codex R3-F1）：OHLC 改 DOUBLE PRECISION 后，PostgreSQL
    -- 会接受 NaN / ±Infinity，而下游把非有限蜡烛当损坏数据。仅靠 import_csv.clean()
    -- 过滤只保护 CSV 导入这一条路径——直接 SQL 写入 / 将来的 QMT writer / 人工修数据
    -- 都能绕过。故把 clean() 逐行执行的判据固化为 DB 契约，两层纵深。
    -- 写法说明：显式 `<> 'NaN'` / `<> 'Infinity'` 而不依赖 PostgreSQL 的 NaN 排序语义
    -- （PG 把 NaN 视为大于一切非-NaN 值，故 `NaN > 0` 为真、`> 0` 挡不住 NaN）。
    -- `> 0` 负责挡掉 -Infinity。
    CONSTRAINT ck_klines_price_finite_positive CHECK (
        open  > 0 AND open  <> 'NaN'::double precision AND open  <> 'Infinity'::double precision AND
        high  > 0 AND high  <> 'NaN'::double precision AND high  <> 'Infinity'::double precision AND
        low   > 0 AND low   <> 'NaN'::double precision AND low   <> 'Infinity'::double precision AND
        close > 0 AND close <> 'NaN'::double precision AND close <> 'Infinity'::double precision
    ),
    CONSTRAINT ck_klines_price_ordering CHECK (
        high >= low
        AND high >= greatest(open, close)
        AND low  <= least(open, close)
    )
);

CREATE INDEX IF NOT EXISTS idx_klines_lookup ON klines(stock_code, period, datetime);

-- D11（spec §4.3）：B1→B2 覆盖契约。B1 分钟级完整性判定后写入权威 dense 1m 覆盖，
-- B2 D2 从此表读 dense_dates（= [start,end] 交易日 − dropped_1m_dates），不从 klines 反推。
CREATE TABLE IF NOT EXISTS stock_coverage (
    stock_code          TEXT PRIMARY KEY,
    dense_1m_start_date DATE NOT NULL,
    dense_1m_end_date   DATE NOT NULL,
    dropped_1m_dates    JSONB NOT NULL DEFAULT '[]'::jsonb,
    dense_day_count     INTEGER NOT NULL,
    CONSTRAINT ck_stock_coverage_range CHECK (dense_1m_start_date <= dense_1m_end_date),
    CONSTRAINT ck_stock_coverage_dropped_is_array
        CHECK (jsonb_typeof(dropped_1m_dates) = 'array'),
    CONSTRAINT ck_stock_coverage_day_count CHECK (dense_day_count >= 0)
);

CREATE TABLE IF NOT EXISTS training_sets (
    id SERIAL PRIMARY KEY,
    stock_code VARCHAR(10) NOT NULL,
    stock_name VARCHAR(50) NOT NULL,
    start_datetime BIGINT NOT NULL,
    end_datetime BIGINT NOT NULL,
    schema_version INTEGER NOT NULL,
    file_path TEXT NOT NULL,
    content_hash CHAR(8) NOT NULL,
    created_at TIMESTAMP DEFAULT NOW(),
    status VARCHAR(10) NOT NULL DEFAULT 'unsent',
    lease_id UUID NULL,
    lease_expires_at TIMESTAMPTZ NULL,
    reserved_at TIMESTAMPTZ NULL,
    CONSTRAINT uq_stock_start UNIQUE (stock_code, start_datetime),
    -- v1.4 M0.1 runtime invariants (codex round 8 finding)
    CONSTRAINT ck_content_hash_crc32_lowercase CHECK (content_hash ~ '^[0-9a-f]{8}$'),
    CONSTRAINT ck_status_enum CHECK (status IN ('unsent', 'reserved', 'sent')),
    CONSTRAINT ck_training_sets_file_path_relative CHECK (
        file_path ~ '^[A-Za-z0-9][A-Za-z0-9._-]*\.zip$'
        AND position('..' in file_path) = 0
        AND char_length(file_path) <= 255
    ),
    CONSTRAINT ck_lease_state_invariant CHECK (
        (status = 'unsent'
            AND lease_id IS NULL
            AND lease_expires_at IS NULL
            AND reserved_at IS NULL)
        OR
        (status IN ('reserved', 'sent')
            AND lease_id IS NOT NULL
            AND lease_expires_at IS NOT NULL
            AND reserved_at IS NOT NULL)
    )
);

CREATE INDEX IF NOT EXISTS idx_training_sets_lease
  ON training_sets(lease_id) WHERE lease_id IS NOT NULL;

CREATE INDEX IF NOT EXISTS idx_training_sets_lease_expire
  ON training_sets(lease_expires_at) WHERE status = 'reserved';

COMMENT ON COLUMN training_sets.content_hash
  IS 'zip 文件 CRC32 十六进制（8 字符，小写），由 B2 生成、P2 校验。';
COMMENT ON COLUMN training_sets.status
  IS '状态机：unsent → reserved → sent（详见 modules v1.4 M0.1 状态机不变量表）。';
COMMENT ON COLUMN training_sets.file_path
  IS '相对训练组根目录的规范单层 .zip 文件名（如 000001.SZ_1756656000.zip）；禁止绝对路径、目录分隔符与 ..。';
COMMENT ON COLUMN training_sets.schema_version
  IS '产物代号。⛔ 刻意不设默认值：漏填必须当场失败，不能被静默标成第 1 代。';

-- P0-2（migration 0007）：多租户稀疏租约表。未出现行等价于该用户未抽取（unsent）。
-- 公共目录 public.training_sets 保留历史租约列不动（遵循 M0.1 Wave 1+ 禁删列约束），
-- 运行时租约状态以本表为唯一真相。
CREATE TABLE IF NOT EXISTS user_training_sets (
    user_id          TEXT NOT NULL,
    training_set_id  INTEGER NOT NULL REFERENCES public.training_sets(id) ON DELETE RESTRICT,
    status           VARCHAR(16) NOT NULL,
    lease_id         UUID NOT NULL,
    leased_at        TIMESTAMPTZ NOT NULL,
    lease_expires_at TIMESTAMPTZ NOT NULL,
    completed_at     TIMESTAMPTZ NULL,
    updated_at       TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    PRIMARY KEY (user_id, training_set_id),
    CONSTRAINT ck_user_training_sets_user_id CHECK (user_id ~ '^[A-Za-z0-9._:@-]{1,128}$'),
    CONSTRAINT ck_user_training_sets_status CHECK (status IN ('reserved', 'sent', 'completed')),
    CONSTRAINT ck_user_training_sets_time_order CHECK (lease_expires_at >= leased_at),
    CONSTRAINT ck_user_training_sets_state_invariant CHECK (
        (status IN ('reserved', 'sent') AND completed_at IS NULL)
        OR
        (status = 'completed' AND completed_at IS NOT NULL)
    )
);

CREATE INDEX IF NOT EXISTS idx_user_training_sets_lease_expire
  ON user_training_sets(lease_expires_at) WHERE status = 'reserved';

CREATE INDEX IF NOT EXISTS idx_user_training_sets_user_status
  ON user_training_sets(user_id, status, lease_expires_at);

CREATE INDEX IF NOT EXISTS idx_user_training_sets_training_set_id
  ON user_training_sets(training_set_id);

COMMENT ON COLUMN user_training_sets.user_id
  IS '租户标识（JWT sub 或兼容默认租户），须匹配 ^[A-Za-z0-9._:@-]{1,128}$。';
COMMENT ON COLUMN user_training_sets.status
  IS '租户级训练组状态：reserved / sent / completed（未出现行即未抽取）。';
COMMENT ON COLUMN user_training_sets.leased_at
  IS '租约创建时间（对应原 public.training_sets.reserved_at）。';
COMMENT ON COLUMN user_training_sets.lease_expires_at
  IS '租约过期时间戳（必须 >= leased_at）。';
COMMENT ON COLUMN user_training_sets.completed_at
  IS '训练完成时间戳：仅 status = completed 时非空。';
COMMENT ON COLUMN user_training_sets.updated_at
  IS '最近一次状态更新时间戳。';

-- WP-B1（migration 0008）：纯后端基础账号核心与 Refresh Token 族。
CREATE TABLE IF NOT EXISTS public.users (
    user_id       TEXT PRIMARY KEY,
    email         TEXT NULL,
    password_hash TEXT NULL,
    display_name  TEXT NULL,
    status                   VARCHAR(16) NOT NULL DEFAULT 'active',
    created_at               TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at               TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    sync_payload_bytes       BIGINT NOT NULL DEFAULT 0,
    sync_live_epochs         BIGINT NOT NULL DEFAULT 0,
    sync_total_epochs        BIGINT NOT NULL DEFAULT 0,
    sync_live_records        BIGINT NOT NULL DEFAULT 0,
    sync_deleted_records     BIGINT NOT NULL DEFAULT 0,
    sync_live_trade_ops      BIGINT NOT NULL DEFAULT 0,
    sync_deleted_trade_ops      BIGINT NOT NULL DEFAULT 0,
    settled_seq_watermark       BIGINT NOT NULL DEFAULT 0,
    sync_live_review_archives   BIGINT NOT NULL DEFAULT 0,
    sync_total_review_archives  BIGINT NOT NULL DEFAULT 0,
    state_seq_watermark         BIGINT NOT NULL DEFAULT 0,
    CONSTRAINT ck_users_user_id CHECK (user_id ~ '^usr_[0-9a-f]{32}$'),
    CONSTRAINT ck_users_email_normalized CHECK (
        email IS NULL OR (
            email = lower(btrim(email))
            AND length(email) BETWEEN 3 AND 254
            AND position('@' IN email) > 1
        )
    ),
    CONSTRAINT ck_users_password_hash_nonempty CHECK (
        password_hash IS NULL OR length(password_hash) > 0
    ),
    CONSTRAINT ck_users_email_password_pair CHECK (
        (email IS NULL) = (password_hash IS NULL)
    ),
    CONSTRAINT ck_users_display_name_len CHECK (
        display_name IS NULL OR length(display_name) BETWEEN 1 AND 64
    ),
    CONSTRAINT ck_users_status CHECK (status IN ('active', 'disabled')),
    CONSTRAINT ck_users_sync_settled_nonneg CHECK (
        sync_payload_bytes >= 0
        AND sync_live_epochs >= 0
        AND sync_total_epochs >= 0
        AND sync_live_records >= 0
        AND sync_deleted_records >= 0
        AND sync_live_trade_ops >= 0
        AND sync_deleted_trade_ops >= 0
        AND settled_seq_watermark >= 0
    ),
    CONSTRAINT ck_users_sync_epochs_total_ge_live CHECK (sync_total_epochs >= sync_live_epochs),
    CONSTRAINT ck_users_sync_state_nonneg CHECK (
        sync_live_review_archives >= 0
        AND sync_total_review_archives >= 0
        AND state_seq_watermark >= 0
    ),
    CONSTRAINT ck_users_sync_archives_total_ge_live CHECK (sync_total_review_archives >= sync_live_review_archives)
);

CREATE UNIQUE INDEX IF NOT EXISTS uq_users_email_lower
  ON public.users (lower(email)) WHERE email IS NOT NULL;

CREATE TABLE IF NOT EXISTS public.refresh_tokens (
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

CREATE INDEX IF NOT EXISTS idx_refresh_tokens_user_id
  ON public.refresh_tokens (user_id);

CREATE INDEX IF NOT EXISTS idx_refresh_tokens_family_id
  ON public.refresh_tokens (family_id);

CREATE INDEX IF NOT EXISTS idx_refresh_tokens_expires_at
  ON public.refresh_tokens (expires_at) WHERE revoked_at IS NULL;

CREATE OR REPLACE FUNCTION public.is_valid_apple_revocation_credentials(creds jsonb)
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

CREATE TABLE IF NOT EXISTS public.user_identities (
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

CREATE INDEX IF NOT EXISTS idx_user_identities_user_id
  ON public.user_identities (user_id);

CREATE TABLE IF NOT EXISTS public.apple_auth_challenges (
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

CREATE INDEX IF NOT EXISTS idx_apple_auth_challenges_expires_at
  ON public.apple_auth_challenges (expires_at) WHERE consumed_at IS NULL;

CREATE INDEX IF NOT EXISTS idx_apple_auth_challenges_user_id
  ON public.apple_auth_challenges (user_id) WHERE user_id IS NOT NULL;

CREATE TABLE IF NOT EXISTS public.apple_revocation_outbox (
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

CREATE INDEX IF NOT EXISTS idx_apple_revocation_outbox_due
  ON public.apple_revocation_outbox (next_retry_at, created_at) WHERE status = 'pending_retry';

-- WP-B3 (migration 0010): 跨设备同步 A 路（已结算不可变增量流 + 级联墓碑 + 1 个独立序列）

CREATE SEQUENCE IF NOT EXISTS public.sync_settled_seq
    AS BIGINT
    START WITH 1
    INCREMENT BY 1
    MINVALUE 1
    NO MAXVALUE
    CACHE 1;

CREATE TABLE IF NOT EXISTS public.sync_training_epochs (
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

CREATE UNIQUE INDEX IF NOT EXISTS uq_sync_training_epochs_single_active
  ON public.sync_training_epochs (user_id) WHERE status = 'active' AND deleted_at IS NULL;

CREATE UNIQUE INDEX IF NOT EXISTS uq_sync_training_epochs_live_number
  ON public.sync_training_epochs (user_id, epoch_number) WHERE deleted_at IS NULL;

CREATE INDEX IF NOT EXISTS idx_sync_training_epochs_user_number
  ON public.sync_training_epochs (user_id, epoch_number DESC);

CREATE INDEX IF NOT EXISTS idx_sync_training_epochs_user_seq
  ON public.sync_training_epochs (user_id, sync_seq, epoch_id) WHERE deleted_at IS NULL;

CREATE TABLE IF NOT EXISTS public.sync_training_records (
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

CREATE INDEX IF NOT EXISTS idx_sync_training_records_user_seq
  ON public.sync_training_records (user_id, sync_seq, record_id);

CREATE INDEX IF NOT EXISTS idx_sync_training_records_epoch_lookup
  ON public.sync_training_records (user_id, epoch_id, epoch_revision);

CREATE TABLE IF NOT EXISTS public.sync_trade_operations (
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

CREATE INDEX IF NOT EXISTS idx_sync_trade_operations_user_seq
  ON public.sync_trade_operations (user_id, sync_seq, record_id, op_index);

CREATE TABLE IF NOT EXISTS public.sync_deleted_identities (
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

CREATE INDEX IF NOT EXISTS idx_sync_deleted_identities_pull_seq
  ON public.sync_deleted_identities (user_id, deleted_seq, entity_type, entity_id)
  WHERE cascade_parent_epoch_id IS NULL;

-- WP-B4 (migration 0011): 跨设备同步 B 路（可变状态、画线载体、乐观锁版本与 1 个独立序列）

CREATE SEQUENCE IF NOT EXISTS public.sync_state_seq
    AS BIGINT
    START WITH 1
    INCREMENT BY 1
    MINVALUE 1
    NO MAXVALUE
    CACHE 1;

CREATE TABLE IF NOT EXISTS public.sync_user_settings (
    user_id       TEXT PRIMARY KEY REFERENCES public.users(user_id) ON DELETE CASCADE,
    version       BIGINT NOT NULL DEFAULT 1 CONSTRAINT ck_sync_user_settings_version CHECK (version >= 1),
    state_seq     BIGINT NOT NULL CONSTRAINT ck_sync_user_settings_state_seq CHECK (state_seq >= 1),
    payload       JSONB NOT NULL CONSTRAINT ck_sync_user_settings_payload_obj CHECK (jsonb_typeof(payload) = 'object'),
    payload_bytes INTEGER NOT NULL CONSTRAINT ck_sync_user_settings_payload_bytes CHECK (payload_bytes > 0),
    updated_at    TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_sync_user_settings_seq
  ON public.sync_user_settings (user_id, state_seq);

CREATE TABLE IF NOT EXISTS public.sync_review_archives (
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

CREATE INDEX IF NOT EXISTS idx_sync_review_archives_user_seq
  ON public.sync_review_archives (user_id, state_seq, archive_id);

CREATE INDEX IF NOT EXISTS idx_sync_review_archives_live
  ON public.sync_review_archives (user_id, archive_id)
  WHERE deleted_at IS NULL;

CREATE TABLE IF NOT EXISTS public.sync_pending_states (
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

CREATE INDEX IF NOT EXISTS idx_sync_pending_states_user_seq
  ON public.sync_pending_states (user_id, state_seq, slot);

COMMIT;
