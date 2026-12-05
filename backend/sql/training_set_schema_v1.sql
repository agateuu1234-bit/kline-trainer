-- Kline Trainer 训练组 SQLite schema (file kept at v1 path for continuity; v3 user_version=3)
-- 每个训练组生成为独立 .db 文件，PRAGMA user_version=3 标识版本
-- 不支持 rollback：schema 变更时 bump user_version，旧 version reader 直接拒收
-- v1 -> v2 (2026-09-01)：end_global_index 语义按 datetime 标注分流后反算
-- v2 -> v3 (2026-12-05)：原子周期从 3m 下沉至 1m (240/日)、覆盖 9 周期 (新增 1m/5m/30m)

PRAGMA user_version = 3;

CREATE TABLE meta (
    stock_code TEXT NOT NULL,
    stock_name TEXT NOT NULL,
    start_datetime INTEGER NOT NULL,
    end_datetime INTEGER NOT NULL
);

CREATE TABLE klines (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    period TEXT NOT NULL,
    datetime INTEGER NOT NULL,
    open REAL NOT NULL,
    high REAL NOT NULL,
    low REAL NOT NULL,
    close REAL NOT NULL,
    volume INTEGER NOT NULL,
    amount REAL,
    ma66 REAL,
    boll_upper REAL,
    boll_mid REAL,
    boll_lower REAL,
    macd_diff REAL,
    macd_dea REAL,
    macd_bar REAL,
    global_index INTEGER,
    end_global_index INTEGER NOT NULL
);

CREATE INDEX idx_period_endidx ON klines(period, end_global_index);
CREATE INDEX idx_period_datetime ON klines(period, datetime);
