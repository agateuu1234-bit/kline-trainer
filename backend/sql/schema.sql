-- Kline Trainer PostgreSQL schema v1.4 + migration 0004（QMT：OHLC DOUBLE / file_path TEXT / stock_coverage）
-- 覆盖范围：stocks / klines / training_sets
-- Baseline：v1.4 fresh state（含 lease 三列 + content_hash CHAR(8) NOT NULL + UNIQUE）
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

COMMIT;
