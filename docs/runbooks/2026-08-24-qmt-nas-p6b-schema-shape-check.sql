-- docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql
-- P6b 硬门（spec §7）：直接查数据库的**实际形状**，不看建表语句的返回值。
--
-- 为什么需要：backend/sql/schema.sql 建表建索引全是 IF NOT EXISTS —— 旧卷/漂移卷
-- 会让它静默什么都不修，而 \dt 照样列出 4 张表。
--
-- ⚠️ 本文件 R3 版。两轮 codex 评审各挖出一条 high，两条都实测坐实：
--   R1：只比对约束**名字**，不看所属表也不看定义 → 「同名改定义」与「同名换表」
--       两种漂移实测都被放行（退出码 0）。后者会让 klines 的价格排序约束整个消失。
--   R2：只查 6 个选定列 + 只看 CHECK/UNIQUE（contype IN ('c','u')）→ 主键、外键、
--       索引、可空性、默认值、其余列类型**全部不查**。少了 klines→stocks 的外键会产生
--       孤儿行；少了两条 lease 部分索引会让预占查询退化；主键缺失会产生重复身份。
--
-- 现在的判据 = **完整 schema 契约**，三类各自双向集合相等（缺、多、漂移都红）：
--   ① 列：每张表每一列的 format_type（含长度/精度）、可空性、默认值表达式；
--   ② 约束：PRIMARY KEY / FOREIGN KEY / UNIQUE / CHECK 全部四类，按 (所属表, 名字)
--      匹配、比对 pg_get_constraintdef() 完整定义，限定 connamespace='public'；
--   ③ 索引：pg_indexes 的完整 indexdef（**含部分索引的 WHERE 谓词与有序列**）；
--   ④ 表持久性：十七张应用表必须均为常规持久表（relpersistence = 'p'，严禁 UNLOGGED）。
--
-- ⚠️ 本文件是 backend/sql/schema.sql 在 PostgreSQL 15.12 上产出形状的**快照**：
--    schema.sql md5 = cf73b3d7b73bb693eff7a17f6a96adc2
--    若 schema.sql 变了，本文件必须重新生成（症状：在**全新空卷**上本门也会红 ——
--    全新卷还红就说明是快照过期，不是部署有问题）。
--
-- 判别力已逐档实测（2026-08-24，本机真 PostgreSQL 15.12），见 runbook 的 P6b 一节。

\set ON_ERROR_STOP on

CREATE TEMP VIEW p6b_want_col(tbl, col, want_type, want_null, want_default) AS VALUES
    ('apple_auth_challenges', 'nonce_hash', $p6b$character(64)$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('apple_auth_challenges', 'purpose', $p6b$character varying(16)$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('apple_auth_challenges', 'user_id', $p6b$text$p6b$, $p6b$NULL$p6b$, $p6b$$p6b$),
    ('apple_auth_challenges', 'expires_at', $p6b$timestamp with time zone$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('apple_auth_challenges', 'consumed_at', $p6b$timestamp with time zone$p6b$, $p6b$NULL$p6b$, $p6b$$p6b$),
    ('apple_auth_challenges', 'created_at', $p6b$timestamp with time zone$p6b$, $p6b$NOT NULL$p6b$, $p6b$now()$p6b$),
    ('apple_revocation_outbox', 'id', $p6b$uuid$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('apple_revocation_outbox', 'user_id', $p6b$text$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('apple_revocation_outbox', 'provider', $p6b$character varying(32)$p6b$, $p6b$NOT NULL$p6b$, $p6b$'apple'::character varying$p6b$),
    ('apple_revocation_outbox', 'apple_client_id', $p6b$text$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('apple_revocation_outbox', 'token_ciphertext', $p6b$text$p6b$, $p6b$NULL$p6b$, $p6b$$p6b$),
    ('apple_revocation_outbox', 'status', $p6b$character varying(32)$p6b$, $p6b$NOT NULL$p6b$, $p6b$'pending_retry'::character varying$p6b$),
    ('apple_revocation_outbox', 'attempt_count', $p6b$integer$p6b$, $p6b$NOT NULL$p6b$, $p6b$0$p6b$),
    ('apple_revocation_outbox', 'lease_token', $p6b$uuid$p6b$, $p6b$NULL$p6b$, $p6b$$p6b$),
    ('apple_revocation_outbox', 'lease_expires_at', $p6b$timestamp with time zone$p6b$, $p6b$NULL$p6b$, $p6b$$p6b$),
    ('apple_revocation_outbox', 'next_retry_at', $p6b$timestamp with time zone$p6b$, $p6b$NULL$p6b$, $p6b$$p6b$),
    ('apple_revocation_outbox', 'last_http_status', $p6b$integer$p6b$, $p6b$NULL$p6b$, $p6b$$p6b$),
    ('apple_revocation_outbox', 'last_error_code', $p6b$text$p6b$, $p6b$NULL$p6b$, $p6b$$p6b$),
    ('apple_revocation_outbox', 'created_at', $p6b$timestamp with time zone$p6b$, $p6b$NOT NULL$p6b$, $p6b$now()$p6b$),
    ('apple_revocation_outbox', 'updated_at', $p6b$timestamp with time zone$p6b$, $p6b$NOT NULL$p6b$, $p6b$now()$p6b$),
    ('klines', 'id', $p6b$bigint$p6b$, $p6b$NOT NULL$p6b$, $p6b$nextval('klines_id_seq'::regclass)$p6b$),
    ('klines', 'stock_code', $p6b$character varying(10)$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('klines', 'period', $p6b$character varying(10)$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('klines', 'datetime', $p6b$bigint$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('klines', 'open', $p6b$double precision$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('klines', 'high', $p6b$double precision$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('klines', 'low', $p6b$double precision$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('klines', 'close', $p6b$double precision$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('klines', 'volume', $p6b$bigint$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('klines', 'amount', $p6b$numeric(16,2)$p6b$, $p6b$NULL$p6b$, $p6b$$p6b$),
    ('klines', 'ticket_index', $p6b$integer$p6b$, $p6b$NULL$p6b$, $p6b$$p6b$),
    ('klines', 'ma66', $p6b$numeric(10,4)$p6b$, $p6b$NULL$p6b$, $p6b$$p6b$),
    ('klines', 'boll_upper', $p6b$numeric(10,4)$p6b$, $p6b$NULL$p6b$, $p6b$$p6b$),
    ('klines', 'boll_mid', $p6b$numeric(10,4)$p6b$, $p6b$NULL$p6b$, $p6b$$p6b$),
    ('klines', 'boll_lower', $p6b$numeric(10,4)$p6b$, $p6b$NULL$p6b$, $p6b$$p6b$),
    ('klines', 'macd_diff', $p6b$numeric(10,6)$p6b$, $p6b$NULL$p6b$, $p6b$$p6b$),
    ('klines', 'macd_dea', $p6b$numeric(10,6)$p6b$, $p6b$NULL$p6b$, $p6b$$p6b$),
    ('klines', 'macd_bar', $p6b$numeric(10,6)$p6b$, $p6b$NULL$p6b$, $p6b$$p6b$),
    ('refresh_tokens', 'token_hash', $p6b$character(64)$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('refresh_tokens', 'user_id', $p6b$text$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('refresh_tokens', 'family_id', $p6b$uuid$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('refresh_tokens', 'device_info', $p6b$text$p6b$, $p6b$NULL$p6b$, $p6b$$p6b$),
    ('refresh_tokens', 'auth_time', $p6b$timestamp with time zone$p6b$, $p6b$NOT NULL$p6b$, $p6b$now()$p6b$),
    ('refresh_tokens', 'expires_at', $p6b$timestamp with time zone$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('refresh_tokens', 'revoked_at', $p6b$timestamp with time zone$p6b$, $p6b$NULL$p6b$, $p6b$$p6b$),
    ('refresh_tokens', 'replaced_by_hash', $p6b$character(64)$p6b$, $p6b$NULL$p6b$, $p6b$$p6b$),
    ('refresh_tokens', 'created_at', $p6b$timestamp with time zone$p6b$, $p6b$NOT NULL$p6b$, $p6b$now()$p6b$),
    ('stock_coverage', 'stock_code', $p6b$text$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('stock_coverage', 'dense_1m_start_date', $p6b$date$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('stock_coverage', 'dense_1m_end_date', $p6b$date$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('stock_coverage', 'dropped_1m_dates', $p6b$jsonb$p6b$, $p6b$NOT NULL$p6b$, $p6b$'[]'::jsonb$p6b$),
    ('stock_coverage', 'dense_day_count', $p6b$integer$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('stocks', 'code', $p6b$character varying(10)$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('stocks', 'name', $p6b$character varying(50)$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('sync_deleted_identities', 'user_id', $p6b$text$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('sync_deleted_identities', 'entity_type', $p6b$character varying(24)$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('sync_deleted_identities', 'entity_id', $p6b$uuid$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('sync_deleted_identities', 'cascade_parent_epoch_id', $p6b$uuid$p6b$, $p6b$NULL$p6b$, $p6b$$p6b$),
    ('sync_deleted_identities', 'deleted_seq', $p6b$bigint$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('sync_deleted_identities', 'deleted_at', $p6b$timestamp with time zone$p6b$, $p6b$NOT NULL$p6b$, $p6b$now()$p6b$),
    ('sync_pending_states', 'user_id', $p6b$text$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('sync_pending_states', 'slot', $p6b$character varying(32)$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('sync_pending_states', 'version', $p6b$bigint$p6b$, $p6b$NOT NULL$p6b$, $p6b$1$p6b$),
    ('sync_pending_states', 'state_seq', $p6b$bigint$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('sync_pending_states', 'payload', $p6b$jsonb$p6b$, $p6b$NULL$p6b$, $p6b$$p6b$),
    ('sync_pending_states', 'training_set_filename', $p6b$text$p6b$, $p6b$NULL$p6b$, $p6b$$p6b$),
    ('sync_pending_states', 'training_set_schema_version', $p6b$integer$p6b$, $p6b$NULL$p6b$, $p6b$$p6b$),
    ('sync_pending_states', 'payload_bytes', $p6b$integer$p6b$, $p6b$NOT NULL$p6b$, $p6b$0$p6b$),
    ('sync_pending_states', 'updated_at', $p6b$timestamp with time zone$p6b$, $p6b$NOT NULL$p6b$, $p6b$now()$p6b$),
    ('sync_review_archives', 'user_id', $p6b$text$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('sync_review_archives', 'archive_id', $p6b$uuid$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('sync_review_archives', 'version', $p6b$bigint$p6b$, $p6b$NOT NULL$p6b$, $p6b$1$p6b$),
    ('sync_review_archives', 'state_seq', $p6b$bigint$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('sync_review_archives', 'payload', $p6b$jsonb$p6b$, $p6b$NULL$p6b$, $p6b$$p6b$),
    ('sync_review_archives', 'payload_bytes', $p6b$integer$p6b$, $p6b$NOT NULL$p6b$, $p6b$0$p6b$),
    ('sync_review_archives', 'created_at', $p6b$timestamp with time zone$p6b$, $p6b$NOT NULL$p6b$, $p6b$now()$p6b$),
    ('sync_review_archives', 'updated_at', $p6b$timestamp with time zone$p6b$, $p6b$NOT NULL$p6b$, $p6b$now()$p6b$),
    ('sync_review_archives', 'deleted_at', $p6b$timestamp with time zone$p6b$, $p6b$NULL$p6b$, $p6b$$p6b$),
    ('sync_trade_operations', 'user_id', $p6b$text$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('sync_trade_operations', 'op_id', $p6b$uuid$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('sync_trade_operations', 'record_id', $p6b$uuid$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('sync_trade_operations', 'op_index', $p6b$integer$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('sync_trade_operations', 'sync_seq', $p6b$bigint$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('sync_trade_operations', 'payload', $p6b$jsonb$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('sync_trade_operations', 'payload_bytes', $p6b$integer$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('sync_trade_operations', 'created_at', $p6b$timestamp with time zone$p6b$, $p6b$NOT NULL$p6b$, $p6b$now()$p6b$),
    ('sync_training_epochs', 'user_id', $p6b$text$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('sync_training_epochs', 'epoch_id', $p6b$uuid$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('sync_training_epochs', 'epoch_number', $p6b$integer$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('sync_training_epochs', 'epoch_version', $p6b$integer$p6b$, $p6b$NOT NULL$p6b$, $p6b$1$p6b$),
    ('sync_training_epochs', 'revision', $p6b$integer$p6b$, $p6b$NOT NULL$p6b$, $p6b$1$p6b$),
    ('sync_training_epochs', 'status', $p6b$character varying(16)$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('sync_training_epochs', 'created_seq', $p6b$bigint$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('sync_training_epochs', 'archived_seq', $p6b$bigint$p6b$, $p6b$NULL$p6b$, $p6b$$p6b$),
    ('sync_training_epochs', 'supersedes_epoch_id', $p6b$uuid$p6b$, $p6b$NULL$p6b$, $p6b$$p6b$),
    ('sync_training_epochs', 'current_capital', $p6b$double precision$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('sync_training_epochs', 'last_record_id', $p6b$uuid$p6b$, $p6b$NULL$p6b$, $p6b$$p6b$),
    ('sync_training_epochs', 'last_op_digest', $p6b$character(64)$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('sync_training_epochs', 'sync_seq', $p6b$bigint$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('sync_training_epochs', 'payload', $p6b$jsonb$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('sync_training_epochs', 'payload_bytes', $p6b$integer$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('sync_training_epochs', 'created_at', $p6b$timestamp with time zone$p6b$, $p6b$NOT NULL$p6b$, $p6b$now()$p6b$),
    ('sync_training_epochs', 'updated_at', $p6b$timestamp with time zone$p6b$, $p6b$NOT NULL$p6b$, $p6b$now()$p6b$),
    ('sync_training_epochs', 'deleted_at', $p6b$timestamp with time zone$p6b$, $p6b$NULL$p6b$, $p6b$$p6b$),
    ('sync_training_records', 'user_id', $p6b$text$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('sync_training_records', 'record_id', $p6b$uuid$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('sync_training_records', 'epoch_id', $p6b$uuid$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('sync_training_records', 'epoch_revision', $p6b$integer$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('sync_training_records', 'sync_seq', $p6b$bigint$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('sync_training_records', 'payload', $p6b$jsonb$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('sync_training_records', 'payload_bytes', $p6b$integer$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('sync_training_records', 'created_at', $p6b$timestamp with time zone$p6b$, $p6b$NOT NULL$p6b$, $p6b$now()$p6b$),
    ('sync_user_settings', 'user_id', $p6b$text$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('sync_user_settings', 'version', $p6b$bigint$p6b$, $p6b$NOT NULL$p6b$, $p6b$1$p6b$),
    ('sync_user_settings', 'state_seq', $p6b$bigint$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('sync_user_settings', 'payload', $p6b$jsonb$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('sync_user_settings', 'payload_bytes', $p6b$integer$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('sync_user_settings', 'updated_at', $p6b$timestamp with time zone$p6b$, $p6b$NOT NULL$p6b$, $p6b$now()$p6b$),
    ('training_sets', 'id', $p6b$integer$p6b$, $p6b$NOT NULL$p6b$, $p6b$nextval('training_sets_id_seq'::regclass)$p6b$),
    ('training_sets', 'stock_code', $p6b$character varying(10)$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('training_sets', 'stock_name', $p6b$character varying(50)$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('training_sets', 'start_datetime', $p6b$bigint$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('training_sets', 'end_datetime', $p6b$bigint$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('training_sets', 'schema_version', $p6b$integer$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('training_sets', 'file_path', $p6b$text$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('training_sets', 'content_hash', $p6b$character(8)$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('training_sets', 'created_at', $p6b$timestamp without time zone$p6b$, $p6b$NULL$p6b$, $p6b$now()$p6b$),
    ('training_sets', 'status', $p6b$character varying(10)$p6b$, $p6b$NOT NULL$p6b$, $p6b$'unsent'::character varying$p6b$),
    ('training_sets', 'lease_id', $p6b$uuid$p6b$, $p6b$NULL$p6b$, $p6b$$p6b$),
    ('training_sets', 'lease_expires_at', $p6b$timestamp with time zone$p6b$, $p6b$NULL$p6b$, $p6b$$p6b$),
    ('training_sets', 'reserved_at', $p6b$timestamp with time zone$p6b$, $p6b$NULL$p6b$, $p6b$$p6b$),
    ('user_identities', 'id', $p6b$bigint$p6b$, $p6b$NOT NULL$p6b$, $p6b$nextval('user_identities_id_seq'::regclass)$p6b$),
    ('user_identities', 'user_id', $p6b$text$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('user_identities', 'provider', $p6b$character varying(32)$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('user_identities', 'provider_subject', $p6b$text$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('user_identities', 'email', $p6b$text$p6b$, $p6b$NULL$p6b$, $p6b$$p6b$),
    ('user_identities', 'revocation_credentials', $p6b$jsonb$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('user_identities', 'created_at', $p6b$timestamp with time zone$p6b$, $p6b$NOT NULL$p6b$, $p6b$now()$p6b$),
    ('user_identities', 'updated_at', $p6b$timestamp with time zone$p6b$, $p6b$NOT NULL$p6b$, $p6b$now()$p6b$),
    ('user_training_sets', 'user_id', $p6b$text$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('user_training_sets', 'training_set_id', $p6b$integer$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('user_training_sets', 'status', $p6b$character varying(16)$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('user_training_sets', 'lease_id', $p6b$uuid$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('user_training_sets', 'leased_at', $p6b$timestamp with time zone$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('user_training_sets', 'lease_expires_at', $p6b$timestamp with time zone$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('user_training_sets', 'completed_at', $p6b$timestamp with time zone$p6b$, $p6b$NULL$p6b$, $p6b$$p6b$),
    ('user_training_sets', 'updated_at', $p6b$timestamp with time zone$p6b$, $p6b$NOT NULL$p6b$, $p6b$now()$p6b$),
    ('users', 'user_id', $p6b$text$p6b$, $p6b$NOT NULL$p6b$, $p6b$$p6b$),
    ('users', 'email', $p6b$text$p6b$, $p6b$NULL$p6b$, $p6b$$p6b$),
    ('users', 'password_hash', $p6b$text$p6b$, $p6b$NULL$p6b$, $p6b$$p6b$),
    ('users', 'display_name', $p6b$text$p6b$, $p6b$NULL$p6b$, $p6b$$p6b$),
    ('users', 'status', $p6b$character varying(16)$p6b$, $p6b$NOT NULL$p6b$, $p6b$'active'::character varying$p6b$),
    ('users', 'created_at', $p6b$timestamp with time zone$p6b$, $p6b$NOT NULL$p6b$, $p6b$now()$p6b$),
    ('users', 'updated_at', $p6b$timestamp with time zone$p6b$, $p6b$NOT NULL$p6b$, $p6b$now()$p6b$),
    ('users', 'sync_payload_bytes', $p6b$bigint$p6b$, $p6b$NOT NULL$p6b$, $p6b$0$p6b$),
    ('users', 'sync_live_epochs', $p6b$bigint$p6b$, $p6b$NOT NULL$p6b$, $p6b$0$p6b$),
    ('users', 'sync_total_epochs', $p6b$bigint$p6b$, $p6b$NOT NULL$p6b$, $p6b$0$p6b$),
    ('users', 'sync_live_records', $p6b$bigint$p6b$, $p6b$NOT NULL$p6b$, $p6b$0$p6b$),
    ('users', 'sync_deleted_records', $p6b$bigint$p6b$, $p6b$NOT NULL$p6b$, $p6b$0$p6b$),
    ('users', 'sync_live_trade_ops', $p6b$bigint$p6b$, $p6b$NOT NULL$p6b$, $p6b$0$p6b$),
    ('users', 'sync_deleted_trade_ops', $p6b$bigint$p6b$, $p6b$NOT NULL$p6b$, $p6b$0$p6b$),
    ('users', 'settled_seq_watermark', $p6b$bigint$p6b$, $p6b$NOT NULL$p6b$, $p6b$0$p6b$),
    ('users', 'sync_live_review_archives', $p6b$bigint$p6b$, $p6b$NOT NULL$p6b$, $p6b$0$p6b$),
    ('users', 'sync_total_review_archives', $p6b$bigint$p6b$, $p6b$NOT NULL$p6b$, $p6b$0$p6b$),
    ('users', 'state_seq_watermark', $p6b$bigint$p6b$, $p6b$NOT NULL$p6b$, $p6b$0$p6b$);

CREATE TEMP VIEW p6b_want_con(tbl, conname, want_def) AS VALUES
    ('apple_auth_challenges', 'apple_auth_challenges_pkey', $p6b$PRIMARY KEY (nonce_hash)$p6b$),
    ('apple_auth_challenges', 'apple_auth_challenges_user_id_fkey', $p6b$FOREIGN KEY (user_id) REFERENCES users(user_id) ON DELETE CASCADE$p6b$),
    ('apple_auth_challenges', 'ck_apple_challenges_hash_hex', $p6b$CHECK ((nonce_hash ~ '^[0-9a-f]{64}$'::text))$p6b$),
    ('apple_auth_challenges', 'ck_apple_challenges_purpose', $p6b$CHECK (((purpose)::text = ANY ((ARRAY['login'::character varying, 'link'::character varying])::text[])))$p6b$),
    ('apple_auth_challenges', 'ck_apple_challenges_purpose_user', $p6b$CHECK (((((purpose)::text = 'login'::text) AND (user_id IS NULL)) OR (((purpose)::text = 'link'::text) AND (user_id IS NOT NULL))))$p6b$),
    ('apple_auth_challenges', 'ck_apple_challenges_time_order', $p6b$CHECK ((expires_at > created_at))$p6b$),
    ('apple_revocation_outbox', 'apple_revocation_outbox_pkey', $p6b$PRIMARY KEY (id)$p6b$),
    ('apple_revocation_outbox', 'ck_apple_outbox_attempt_count', $p6b$CHECK ((attempt_count >= 0))$p6b$),
    ('apple_revocation_outbox', 'ck_apple_outbox_ciphertext_state', $p6b$CHECK (((((status)::text = 'succeeded'::text) AND (token_ciphertext IS NULL)) OR (((status)::text = ANY ((ARRAY['pending_retry'::character varying, 'dead_letter'::character varying])::text[])) AND (token_ciphertext IS NOT NULL) AND (token_ciphertext ~ '^v1:[A-Za-z0-9._-]{1,64}:[A-Za-z0-9_-]{16}:[A-Za-z0-9_-]+$'::text) AND ((char_length(token_ciphertext) >= 44) AND (char_length(token_ciphertext) <= 8192)))))$p6b$),
    ('apple_revocation_outbox', 'ck_apple_outbox_client_id_nonempty', $p6b$CHECK ((((length(btrim(apple_client_id)) >= 1) AND (length(btrim(apple_client_id)) <= 255)) AND (apple_client_id = btrim(apple_client_id))))$p6b$),
    ('apple_revocation_outbox', 'ck_apple_outbox_last_error_code_len', $p6b$CHECK (((last_error_code IS NULL) OR ((length(last_error_code) >= 1) AND (length(last_error_code) <= 128))))$p6b$),
    ('apple_revocation_outbox', 'ck_apple_outbox_last_http_status', $p6b$CHECK (((last_http_status IS NULL) OR ((last_http_status >= 100) AND (last_http_status <= 599))))$p6b$),
    ('apple_revocation_outbox', 'ck_apple_outbox_lease_pair', $p6b$CHECK ((((lease_token IS NULL) AND (lease_expires_at IS NULL)) OR ((lease_token IS NOT NULL) AND (lease_expires_at IS NOT NULL))))$p6b$),
    ('apple_revocation_outbox', 'ck_apple_outbox_provider', $p6b$CHECK (((provider)::text = 'apple'::text))$p6b$),
    ('apple_revocation_outbox', 'ck_apple_outbox_state_schedule', $p6b$CHECK (((((status)::text = 'pending_retry'::text) AND (next_retry_at IS NOT NULL)) OR (((status)::text = ANY ((ARRAY['succeeded'::character varying, 'dead_letter'::character varying])::text[])) AND (lease_token IS NULL) AND (lease_expires_at IS NULL) AND (next_retry_at IS NULL))))$p6b$),
    ('apple_revocation_outbox', 'ck_apple_outbox_status', $p6b$CHECK (((status)::text = ANY ((ARRAY['pending_retry'::character varying, 'succeeded'::character varying, 'dead_letter'::character varying])::text[])))$p6b$),
    ('apple_revocation_outbox', 'ck_apple_outbox_user_id', $p6b$CHECK ((user_id ~ '^usr_[0-9a-f]{32}$'::text))$p6b$),
    ('klines', 'ck_klines_price_finite_positive', $p6b$CHECK (((open > (0)::double precision) AND (open <> 'NaN'::double precision) AND (open <> 'Infinity'::double precision) AND (high > (0)::double precision) AND (high <> 'NaN'::double precision) AND (high <> 'Infinity'::double precision) AND (low > (0)::double precision) AND (low <> 'NaN'::double precision) AND (low <> 'Infinity'::double precision) AND (close > (0)::double precision) AND (close <> 'NaN'::double precision) AND (close <> 'Infinity'::double precision)))$p6b$),
    ('klines', 'ck_klines_price_ordering', $p6b$CHECK (((high >= low) AND (high >= GREATEST(open, close)) AND (low <= LEAST(open, close))))$p6b$),
    ('klines', 'klines_pkey', $p6b$PRIMARY KEY (id)$p6b$),
    ('klines', 'klines_stock_code_fkey', $p6b$FOREIGN KEY (stock_code) REFERENCES stocks(code)$p6b$),
    ('klines', 'klines_stock_code_period_datetime_key', $p6b$UNIQUE (stock_code, period, datetime)$p6b$),
    ('refresh_tokens', 'ck_refresh_tokens_device_info_len', $p6b$CHECK (((device_info IS NULL) OR (length(device_info) <= 256)))$p6b$),
    ('refresh_tokens', 'ck_refresh_tokens_hash_hex', $p6b$CHECK ((token_hash ~ '^[0-9a-f]{64}$'::text))$p6b$),
    ('refresh_tokens', 'ck_refresh_tokens_replaced_hash', $p6b$CHECK (((replaced_by_hash IS NULL) OR (replaced_by_hash ~ '^[0-9a-f]{64}$'::text)))$p6b$),
    ('refresh_tokens', 'ck_refresh_tokens_replaced_implies_revoked', $p6b$CHECK (((replaced_by_hash IS NULL) OR (revoked_at IS NOT NULL)))$p6b$),
    ('refresh_tokens', 'ck_refresh_tokens_time_order', $p6b$CHECK ((expires_at > created_at))$p6b$),
    ('refresh_tokens', 'refresh_tokens_pkey', $p6b$PRIMARY KEY (token_hash)$p6b$),
    ('refresh_tokens', 'refresh_tokens_user_id_fkey', $p6b$FOREIGN KEY (user_id) REFERENCES users(user_id) ON DELETE CASCADE$p6b$),
    ('stock_coverage', 'ck_stock_coverage_day_count', $p6b$CHECK ((dense_day_count >= 0))$p6b$),
    ('stock_coverage', 'ck_stock_coverage_dropped_is_array', $p6b$CHECK ((jsonb_typeof(dropped_1m_dates) = 'array'::text))$p6b$),
    ('stock_coverage', 'ck_stock_coverage_range', $p6b$CHECK ((dense_1m_start_date <= dense_1m_end_date))$p6b$),
    ('stock_coverage', 'stock_coverage_pkey', $p6b$PRIMARY KEY (stock_code)$p6b$),
    ('stocks', 'stocks_pkey', $p6b$PRIMARY KEY (code)$p6b$),
    ('sync_deleted_identities', 'ck_sync_deleted_entity_type', $p6b$CHECK (((entity_type)::text = ANY ((ARRAY['epoch'::character varying, 'record'::character varying, 'trade_operation'::character varying])::text[])))$p6b$),
    ('sync_deleted_identities', 'ck_sync_deleted_root_shape', $p6b$CHECK (((((entity_type)::text = 'epoch'::text) AND (cascade_parent_epoch_id IS NULL)) OR (((entity_type)::text = ANY ((ARRAY['record'::character varying, 'trade_operation'::character varying])::text[])) AND (cascade_parent_epoch_id IS NOT NULL))))$p6b$),
    ('sync_deleted_identities', 'ck_sync_deleted_seq', $p6b$CHECK ((deleted_seq >= 1))$p6b$),
    ('sync_deleted_identities', 'sync_deleted_identities_pkey', $p6b$PRIMARY KEY (user_id, entity_type, entity_id)$p6b$),
    ('sync_deleted_identities', 'sync_deleted_identities_user_id_fkey', $p6b$FOREIGN KEY (user_id) REFERENCES users(user_id) ON DELETE CASCADE$p6b$),
    ('sync_pending_states', 'ck_sync_pending_states_payload_bytes', $p6b$CHECK ((payload_bytes >= 0))$p6b$),
    ('sync_pending_states', 'ck_sync_pending_states_slot', $p6b$CHECK (((slot)::text = ANY ((ARRAY['pending_training'::character varying, 'pending_replay'::character varying])::text[])))$p6b$),
    ('sync_pending_states', 'ck_sync_pending_states_state_seq', $p6b$CHECK ((state_seq >= 1))$p6b$),
    ('sync_pending_states', 'ck_sync_pending_states_triple', $p6b$CHECK ((((payload IS NULL) AND (training_set_filename IS NULL) AND (training_set_schema_version IS NULL) AND (payload_bytes = 0)) OR ((payload IS NOT NULL) AND (jsonb_typeof(payload) = 'object'::text) AND (training_set_filename IS NOT NULL) AND ((length(training_set_filename) >= 5) AND (length(training_set_filename) <= 255)) AND (training_set_filename = btrim(training_set_filename)) AND (training_set_schema_version IS NOT NULL) AND (training_set_schema_version >= 1) AND (payload_bytes > 0))))$p6b$),
    ('sync_pending_states', 'ck_sync_pending_states_version', $p6b$CHECK ((version >= 1))$p6b$),
    ('sync_pending_states', 'sync_pending_states_pkey', $p6b$PRIMARY KEY (user_id, slot)$p6b$),
    ('sync_pending_states', 'sync_pending_states_user_id_fkey', $p6b$FOREIGN KEY (user_id) REFERENCES users(user_id) ON DELETE CASCADE$p6b$),
    ('sync_review_archives', 'ck_sync_review_archives_payload_bytes', $p6b$CHECK ((payload_bytes >= 0))$p6b$),
    ('sync_review_archives', 'ck_sync_review_archives_state_seq', $p6b$CHECK ((state_seq >= 1))$p6b$),
    ('sync_review_archives', 'ck_sync_review_archives_tombstone_state', $p6b$CHECK ((((deleted_at IS NULL) AND (payload IS NOT NULL) AND (jsonb_typeof(payload) = 'object'::text) AND (payload_bytes > 0)) OR ((deleted_at IS NOT NULL) AND (payload IS NULL) AND (payload_bytes = 0))))$p6b$),
    ('sync_review_archives', 'ck_sync_review_archives_version', $p6b$CHECK ((version >= 1))$p6b$),
    ('sync_review_archives', 'sync_review_archives_pkey', $p6b$PRIMARY KEY (user_id, archive_id)$p6b$),
    ('sync_review_archives', 'sync_review_archives_user_id_fkey', $p6b$FOREIGN KEY (user_id) REFERENCES users(user_id) ON DELETE CASCADE$p6b$),
    ('sync_trade_operations', 'ck_sync_trade_ops_index', $p6b$CHECK ((op_index >= 0))$p6b$),
    ('sync_trade_operations', 'ck_sync_trade_ops_payload_bytes', $p6b$CHECK ((payload_bytes > 0))$p6b$),
    ('sync_trade_operations', 'ck_sync_trade_ops_payload_obj', $p6b$CHECK ((jsonb_typeof(payload) = 'object'::text))$p6b$),
    ('sync_trade_operations', 'ck_sync_trade_ops_sync_seq', $p6b$CHECK ((sync_seq >= 1))$p6b$),
    ('sync_trade_operations', 'fk_sync_trade_ops_record', $p6b$FOREIGN KEY (user_id, record_id) REFERENCES sync_training_records(user_id, record_id) ON DELETE CASCADE$p6b$),
    ('sync_trade_operations', 'sync_trade_operations_pkey', $p6b$PRIMARY KEY (user_id, op_id)$p6b$),
    ('sync_trade_operations', 'sync_trade_operations_user_id_fkey', $p6b$FOREIGN KEY (user_id) REFERENCES users(user_id) ON DELETE CASCADE$p6b$),
    ('sync_trade_operations', 'uq_sync_trade_ops_record_index', $p6b$UNIQUE (user_id, record_id, op_index)$p6b$),
    ('sync_training_epochs', 'ck_sync_epochs_archived_seq', $p6b$CHECK (((archived_seq IS NULL) OR (archived_seq >= created_seq)))$p6b$),
    ('sync_training_epochs', 'ck_sync_epochs_created_seq', $p6b$CHECK ((created_seq >= 1))$p6b$),
    ('sync_training_epochs', 'ck_sync_epochs_current_capital', $p6b$CHECK (((current_capital >= (0)::double precision) AND (current_capital <> 'NaN'::double precision) AND (current_capital <> 'Infinity'::double precision)))$p6b$),
    ('sync_training_epochs', 'ck_sync_epochs_deleted_archived', $p6b$CHECK (((deleted_at IS NULL) OR ((status)::text = 'archived'::text)))$p6b$),
    ('sync_training_epochs', 'ck_sync_epochs_last_op_digest', $p6b$CHECK ((last_op_digest ~ '^[0-9a-f]{64}$'::text))$p6b$),
    ('sync_training_epochs', 'ck_sync_epochs_number', $p6b$CHECK ((epoch_number >= 1))$p6b$),
    ('sync_training_epochs', 'ck_sync_epochs_payload_bytes', $p6b$CHECK ((payload_bytes > 0))$p6b$),
    ('sync_training_epochs', 'ck_sync_epochs_payload_obj', $p6b$CHECK ((jsonb_typeof(payload) = 'object'::text))$p6b$),
    ('sync_training_epochs', 'ck_sync_epochs_revision', $p6b$CHECK ((revision >= 1))$p6b$),
    ('sync_training_epochs', 'ck_sync_epochs_status', $p6b$CHECK (((status)::text = ANY ((ARRAY['active'::character varying, 'archived'::character varying])::text[])))$p6b$),
    ('sync_training_epochs', 'ck_sync_epochs_status_archived_seq', $p6b$CHECK (((((status)::text = 'active'::text) AND (archived_seq IS NULL)) OR (((status)::text = 'archived'::text) AND (archived_seq IS NOT NULL))))$p6b$),
    ('sync_training_epochs', 'ck_sync_epochs_sync_seq', $p6b$CHECK ((sync_seq >= created_seq))$p6b$),
    ('sync_training_epochs', 'ck_sync_epochs_version', $p6b$CHECK ((epoch_version >= 1))$p6b$),
    ('sync_training_epochs', 'sync_training_epochs_pkey', $p6b$PRIMARY KEY (user_id, epoch_id)$p6b$),
    ('sync_training_epochs', 'sync_training_epochs_user_id_fkey', $p6b$FOREIGN KEY (user_id) REFERENCES users(user_id) ON DELETE CASCADE$p6b$),
    ('sync_training_records', 'ck_sync_records_payload_bytes', $p6b$CHECK ((payload_bytes > 0))$p6b$),
    ('sync_training_records', 'ck_sync_records_payload_obj', $p6b$CHECK ((jsonb_typeof(payload) = 'object'::text))$p6b$),
    ('sync_training_records', 'ck_sync_records_revision', $p6b$CHECK ((epoch_revision >= 1))$p6b$),
    ('sync_training_records', 'ck_sync_records_sync_seq', $p6b$CHECK ((sync_seq >= 1))$p6b$),
    ('sync_training_records', 'fk_sync_records_epoch', $p6b$FOREIGN KEY (user_id, epoch_id) REFERENCES sync_training_epochs(user_id, epoch_id) ON DELETE CASCADE$p6b$),
    ('sync_training_records', 'sync_training_records_pkey', $p6b$PRIMARY KEY (user_id, record_id)$p6b$),
    ('sync_training_records', 'sync_training_records_user_id_fkey', $p6b$FOREIGN KEY (user_id) REFERENCES users(user_id) ON DELETE CASCADE$p6b$),
    ('sync_user_settings', 'ck_sync_user_settings_payload_bytes', $p6b$CHECK ((payload_bytes > 0))$p6b$),
    ('sync_user_settings', 'ck_sync_user_settings_payload_obj', $p6b$CHECK ((jsonb_typeof(payload) = 'object'::text))$p6b$),
    ('sync_user_settings', 'ck_sync_user_settings_state_seq', $p6b$CHECK ((state_seq >= 1))$p6b$),
    ('sync_user_settings', 'ck_sync_user_settings_version', $p6b$CHECK ((version >= 1))$p6b$),
    ('sync_user_settings', 'sync_user_settings_pkey', $p6b$PRIMARY KEY (user_id)$p6b$),
    ('sync_user_settings', 'sync_user_settings_user_id_fkey', $p6b$FOREIGN KEY (user_id) REFERENCES users(user_id) ON DELETE CASCADE$p6b$),
    ('training_sets', 'ck_content_hash_crc32_lowercase', $p6b$CHECK ((content_hash ~ '^[0-9a-f]{8}$'::text))$p6b$),
    ('training_sets', 'ck_lease_state_invariant', $p6b$CHECK (((((status)::text = 'unsent'::text) AND (lease_id IS NULL) AND (lease_expires_at IS NULL) AND (reserved_at IS NULL)) OR (((status)::text = ANY ((ARRAY['reserved'::character varying, 'sent'::character varying])::text[])) AND (lease_id IS NOT NULL) AND (lease_expires_at IS NOT NULL) AND (reserved_at IS NOT NULL))))$p6b$),
    ('training_sets', 'ck_status_enum', $p6b$CHECK (((status)::text = ANY ((ARRAY['unsent'::character varying, 'reserved'::character varying, 'sent'::character varying])::text[])))$p6b$),
    ('training_sets', 'ck_training_sets_file_path_relative', $p6b$CHECK (((file_path ~ '^[A-Za-z0-9][A-Za-z0-9._-]*\.zip$'::text) AND (POSITION(('..'::text) IN (file_path)) = 0) AND (char_length(file_path) <= 255)))$p6b$),
    ('training_sets', 'training_sets_pkey', $p6b$PRIMARY KEY (id)$p6b$),
    ('training_sets', 'uq_stock_start', $p6b$UNIQUE (stock_code, start_datetime)$p6b$),
    ('user_identities', 'ck_user_identities_email_normalized', $p6b$CHECK (((email IS NULL) OR ((email = lower(btrim(email))) AND ((length(email) >= 3) AND (length(email) <= 254)) AND (POSITION(('@'::text) IN (email)) > 1))))$p6b$),
    ('user_identities', 'ck_user_identities_provider', $p6b$CHECK (((provider)::text = 'apple'::text))$p6b$),
    ('user_identities', 'ck_user_identities_revocation_credentials', $p6b$CHECK (is_valid_apple_revocation_credentials(revocation_credentials))$p6b$),
    ('user_identities', 'ck_user_identities_subject_nonempty', $p6b$CHECK ((((length(btrim(provider_subject)) >= 1) AND (length(btrim(provider_subject)) <= 255)) AND (provider_subject = btrim(provider_subject))))$p6b$),
    ('user_identities', 'uq_user_identities_provider_subject', $p6b$UNIQUE (provider, provider_subject)$p6b$),
    ('user_identities', 'uq_user_identities_user_provider', $p6b$UNIQUE (user_id, provider)$p6b$),
    ('user_identities', 'user_identities_pkey', $p6b$PRIMARY KEY (id)$p6b$),
    ('user_identities', 'user_identities_user_id_fkey', $p6b$FOREIGN KEY (user_id) REFERENCES users(user_id) ON DELETE CASCADE$p6b$),
    ('user_training_sets', 'ck_user_training_sets_state_invariant', $p6b$CHECK (((((status)::text = ANY ((ARRAY['reserved'::character varying, 'sent'::character varying])::text[])) AND (completed_at IS NULL)) OR (((status)::text = 'completed'::text) AND (completed_at IS NOT NULL))))$p6b$),
    ('user_training_sets', 'ck_user_training_sets_status', $p6b$CHECK (((status)::text = ANY ((ARRAY['reserved'::character varying, 'sent'::character varying, 'completed'::character varying])::text[])))$p6b$),
    ('user_training_sets', 'ck_user_training_sets_time_order', $p6b$CHECK ((lease_expires_at >= leased_at))$p6b$),
    ('user_training_sets', 'ck_user_training_sets_user_id', $p6b$CHECK ((user_id ~ '^[A-Za-z0-9._:@-]{1,128}$'::text))$p6b$),
    ('user_training_sets', 'user_training_sets_pkey', $p6b$PRIMARY KEY (user_id, training_set_id)$p6b$),
    ('user_training_sets', 'user_training_sets_training_set_id_fkey', $p6b$FOREIGN KEY (training_set_id) REFERENCES training_sets(id) ON DELETE RESTRICT$p6b$),
    ('users', 'ck_users_display_name_len', $p6b$CHECK (((display_name IS NULL) OR ((length(display_name) >= 1) AND (length(display_name) <= 64))))$p6b$),
    ('users', 'ck_users_email_normalized', $p6b$CHECK (((email IS NULL) OR ((email = lower(btrim(email))) AND ((length(email) >= 3) AND (length(email) <= 254)) AND (POSITION(('@'::text) IN (email)) > 1))))$p6b$),
    ('users', 'ck_users_email_password_pair', $p6b$CHECK (((email IS NULL) = (password_hash IS NULL)))$p6b$),
    ('users', 'ck_users_password_hash_nonempty', $p6b$CHECK (((password_hash IS NULL) OR (length(password_hash) > 0)))$p6b$),
    ('users', 'ck_users_status', $p6b$CHECK (((status)::text = ANY ((ARRAY['active'::character varying, 'disabled'::character varying])::text[])))$p6b$),
    ('users', 'ck_users_sync_archives_total_ge_live', $p6b$CHECK ((sync_total_review_archives >= sync_live_review_archives))$p6b$),
    ('users', 'ck_users_sync_epochs_total_ge_live', $p6b$CHECK ((sync_total_epochs >= sync_live_epochs))$p6b$),
    ('users', 'ck_users_sync_settled_nonneg', $p6b$CHECK (((sync_payload_bytes >= 0) AND (sync_live_epochs >= 0) AND (sync_total_epochs >= 0) AND (sync_live_records >= 0) AND (sync_deleted_records >= 0) AND (sync_live_trade_ops >= 0) AND (sync_deleted_trade_ops >= 0) AND (settled_seq_watermark >= 0)))$p6b$),
    ('users', 'ck_users_sync_state_nonneg', $p6b$CHECK (((sync_live_review_archives >= 0) AND (sync_total_review_archives >= 0) AND (state_seq_watermark >= 0)))$p6b$),
    ('users', 'ck_users_user_id', $p6b$CHECK ((user_id ~ '^usr_[0-9a-f]{32}$'::text))$p6b$),
    ('users', 'users_pkey', $p6b$PRIMARY KEY (user_id)$p6b$);

CREATE TEMP VIEW p6b_want_idx(tbl, idxname, want_def) AS VALUES
    ('apple_auth_challenges', 'apple_auth_challenges_pkey', $p6b$CREATE UNIQUE INDEX apple_auth_challenges_pkey ON public.apple_auth_challenges USING btree (nonce_hash)$p6b$),
    ('apple_auth_challenges', 'idx_apple_auth_challenges_expires_at', $p6b$CREATE INDEX idx_apple_auth_challenges_expires_at ON public.apple_auth_challenges USING btree (expires_at) WHERE (consumed_at IS NULL)$p6b$),
    ('apple_auth_challenges', 'idx_apple_auth_challenges_user_id', $p6b$CREATE INDEX idx_apple_auth_challenges_user_id ON public.apple_auth_challenges USING btree (user_id) WHERE (user_id IS NOT NULL)$p6b$),
    ('apple_revocation_outbox', 'apple_revocation_outbox_pkey', $p6b$CREATE UNIQUE INDEX apple_revocation_outbox_pkey ON public.apple_revocation_outbox USING btree (id)$p6b$),
    ('apple_revocation_outbox', 'idx_apple_revocation_outbox_due', $p6b$CREATE INDEX idx_apple_revocation_outbox_due ON public.apple_revocation_outbox USING btree (next_retry_at, created_at) WHERE ((status)::text = 'pending_retry'::text)$p6b$),
    ('klines', 'idx_klines_lookup', $p6b$CREATE INDEX idx_klines_lookup ON public.klines USING btree (stock_code, period, datetime)$p6b$),
    ('klines', 'klines_pkey', $p6b$CREATE UNIQUE INDEX klines_pkey ON public.klines USING btree (id)$p6b$),
    ('klines', 'klines_stock_code_period_datetime_key', $p6b$CREATE UNIQUE INDEX klines_stock_code_period_datetime_key ON public.klines USING btree (stock_code, period, datetime)$p6b$),
    ('refresh_tokens', 'idx_refresh_tokens_expires_at', $p6b$CREATE INDEX idx_refresh_tokens_expires_at ON public.refresh_tokens USING btree (expires_at) WHERE (revoked_at IS NULL)$p6b$),
    ('refresh_tokens', 'idx_refresh_tokens_family_id', $p6b$CREATE INDEX idx_refresh_tokens_family_id ON public.refresh_tokens USING btree (family_id)$p6b$),
    ('refresh_tokens', 'idx_refresh_tokens_user_id', $p6b$CREATE INDEX idx_refresh_tokens_user_id ON public.refresh_tokens USING btree (user_id)$p6b$),
    ('refresh_tokens', 'refresh_tokens_pkey', $p6b$CREATE UNIQUE INDEX refresh_tokens_pkey ON public.refresh_tokens USING btree (token_hash)$p6b$),
    ('stock_coverage', 'stock_coverage_pkey', $p6b$CREATE UNIQUE INDEX stock_coverage_pkey ON public.stock_coverage USING btree (stock_code)$p6b$),
    ('stocks', 'stocks_pkey', $p6b$CREATE UNIQUE INDEX stocks_pkey ON public.stocks USING btree (code)$p6b$),
    ('sync_deleted_identities', 'idx_sync_deleted_identities_pull_seq', $p6b$CREATE INDEX idx_sync_deleted_identities_pull_seq ON public.sync_deleted_identities USING btree (user_id, deleted_seq, entity_type, entity_id) WHERE (cascade_parent_epoch_id IS NULL)$p6b$),
    ('sync_deleted_identities', 'sync_deleted_identities_pkey', $p6b$CREATE UNIQUE INDEX sync_deleted_identities_pkey ON public.sync_deleted_identities USING btree (user_id, entity_type, entity_id)$p6b$),
    ('sync_pending_states', 'idx_sync_pending_states_user_seq', $p6b$CREATE INDEX idx_sync_pending_states_user_seq ON public.sync_pending_states USING btree (user_id, state_seq, slot)$p6b$),
    ('sync_pending_states', 'sync_pending_states_pkey', $p6b$CREATE UNIQUE INDEX sync_pending_states_pkey ON public.sync_pending_states USING btree (user_id, slot)$p6b$),
    ('sync_review_archives', 'idx_sync_review_archives_live', $p6b$CREATE INDEX idx_sync_review_archives_live ON public.sync_review_archives USING btree (user_id, archive_id) WHERE (deleted_at IS NULL)$p6b$),
    ('sync_review_archives', 'idx_sync_review_archives_user_seq', $p6b$CREATE INDEX idx_sync_review_archives_user_seq ON public.sync_review_archives USING btree (user_id, state_seq, archive_id)$p6b$),
    ('sync_review_archives', 'sync_review_archives_pkey', $p6b$CREATE UNIQUE INDEX sync_review_archives_pkey ON public.sync_review_archives USING btree (user_id, archive_id)$p6b$),
    ('sync_trade_operations', 'idx_sync_trade_operations_user_seq', $p6b$CREATE INDEX idx_sync_trade_operations_user_seq ON public.sync_trade_operations USING btree (user_id, sync_seq, record_id, op_index)$p6b$),
    ('sync_trade_operations', 'sync_trade_operations_pkey', $p6b$CREATE UNIQUE INDEX sync_trade_operations_pkey ON public.sync_trade_operations USING btree (user_id, op_id)$p6b$),
    ('sync_trade_operations', 'uq_sync_trade_ops_record_index', $p6b$CREATE UNIQUE INDEX uq_sync_trade_ops_record_index ON public.sync_trade_operations USING btree (user_id, record_id, op_index)$p6b$),
    ('sync_training_epochs', 'idx_sync_training_epochs_user_number', $p6b$CREATE INDEX idx_sync_training_epochs_user_number ON public.sync_training_epochs USING btree (user_id, epoch_number DESC)$p6b$),
    ('sync_training_epochs', 'idx_sync_training_epochs_user_seq', $p6b$CREATE INDEX idx_sync_training_epochs_user_seq ON public.sync_training_epochs USING btree (user_id, sync_seq, epoch_id) WHERE (deleted_at IS NULL)$p6b$),
    ('sync_training_epochs', 'sync_training_epochs_pkey', $p6b$CREATE UNIQUE INDEX sync_training_epochs_pkey ON public.sync_training_epochs USING btree (user_id, epoch_id)$p6b$),
    ('sync_training_epochs', 'uq_sync_training_epochs_live_number', $p6b$CREATE UNIQUE INDEX uq_sync_training_epochs_live_number ON public.sync_training_epochs USING btree (user_id, epoch_number) WHERE (deleted_at IS NULL)$p6b$),
    ('sync_training_epochs', 'uq_sync_training_epochs_single_active', $p6b$CREATE UNIQUE INDEX uq_sync_training_epochs_single_active ON public.sync_training_epochs USING btree (user_id) WHERE (((status)::text = 'active'::text) AND (deleted_at IS NULL))$p6b$),
    ('sync_training_records', 'idx_sync_training_records_epoch_lookup', $p6b$CREATE INDEX idx_sync_training_records_epoch_lookup ON public.sync_training_records USING btree (user_id, epoch_id, epoch_revision)$p6b$),
    ('sync_training_records', 'idx_sync_training_records_user_seq', $p6b$CREATE INDEX idx_sync_training_records_user_seq ON public.sync_training_records USING btree (user_id, sync_seq, record_id)$p6b$),
    ('sync_training_records', 'sync_training_records_pkey', $p6b$CREATE UNIQUE INDEX sync_training_records_pkey ON public.sync_training_records USING btree (user_id, record_id)$p6b$),
    ('sync_user_settings', 'idx_sync_user_settings_seq', $p6b$CREATE INDEX idx_sync_user_settings_seq ON public.sync_user_settings USING btree (user_id, state_seq)$p6b$),
    ('sync_user_settings', 'sync_user_settings_pkey', $p6b$CREATE UNIQUE INDEX sync_user_settings_pkey ON public.sync_user_settings USING btree (user_id)$p6b$),
    ('training_sets', 'idx_training_sets_lease', $p6b$CREATE INDEX idx_training_sets_lease ON public.training_sets USING btree (lease_id) WHERE (lease_id IS NOT NULL)$p6b$),
    ('training_sets', 'idx_training_sets_lease_expire', $p6b$CREATE INDEX idx_training_sets_lease_expire ON public.training_sets USING btree (lease_expires_at) WHERE ((status)::text = 'reserved'::text)$p6b$),
    ('training_sets', 'training_sets_pkey', $p6b$CREATE UNIQUE INDEX training_sets_pkey ON public.training_sets USING btree (id)$p6b$),
    ('training_sets', 'uq_stock_start', $p6b$CREATE UNIQUE INDEX uq_stock_start ON public.training_sets USING btree (stock_code, start_datetime)$p6b$),
    ('user_identities', 'idx_user_identities_user_id', $p6b$CREATE INDEX idx_user_identities_user_id ON public.user_identities USING btree (user_id)$p6b$),
    ('user_identities', 'uq_user_identities_provider_subject', $p6b$CREATE UNIQUE INDEX uq_user_identities_provider_subject ON public.user_identities USING btree (provider, provider_subject)$p6b$),
    ('user_identities', 'uq_user_identities_user_provider', $p6b$CREATE UNIQUE INDEX uq_user_identities_user_provider ON public.user_identities USING btree (user_id, provider)$p6b$),
    ('user_identities', 'user_identities_pkey', $p6b$CREATE UNIQUE INDEX user_identities_pkey ON public.user_identities USING btree (id)$p6b$),
    ('user_training_sets', 'idx_user_training_sets_lease_expire', $p6b$CREATE INDEX idx_user_training_sets_lease_expire ON public.user_training_sets USING btree (lease_expires_at) WHERE ((status)::text = 'reserved'::text)$p6b$),
    ('user_training_sets', 'idx_user_training_sets_training_set_id', $p6b$CREATE INDEX idx_user_training_sets_training_set_id ON public.user_training_sets USING btree (training_set_id)$p6b$),
    ('user_training_sets', 'idx_user_training_sets_user_status', $p6b$CREATE INDEX idx_user_training_sets_user_status ON public.user_training_sets USING btree (user_id, status, lease_expires_at)$p6b$),
    ('user_training_sets', 'user_training_sets_pkey', $p6b$CREATE UNIQUE INDEX user_training_sets_pkey ON public.user_training_sets USING btree (user_id, training_set_id)$p6b$),
    ('users', 'uq_users_email_lower', $p6b$CREATE UNIQUE INDEX uq_users_email_lower ON public.users USING btree (lower(email)) WHERE (email IS NOT NULL)$p6b$),
    ('users', 'users_pkey', $p6b$CREATE UNIQUE INDEX users_pkey ON public.users USING btree (user_id)$p6b$);

CREATE TEMP VIEW p6b_got_col AS
SELECT c.relname AS tbl, a.attname AS col,
       format_type(a.atttypid, a.atttypmod) AS got_type,
       CASE WHEN a.attnotnull THEN 'NOT NULL' ELSE 'NULL' END AS got_null,
       COALESCE(pg_get_expr(d.adbin, d.adrelid), '') AS got_default
FROM pg_attribute a
JOIN pg_class c     ON c.oid = a.attrelid
JOIN pg_namespace n ON n.oid = c.relnamespace
LEFT JOIN pg_attrdef d ON d.adrelid = a.attrelid AND d.adnum = a.attnum
WHERE n.nspname = 'public' AND c.relkind = 'r' AND a.attnum > 0 AND NOT a.attisdropped;

CREATE TEMP VIEW p6b_got_con AS
SELECT c.relname AS tbl, con.conname, pg_get_constraintdef(con.oid) AS got_def
FROM pg_constraint con
JOIN pg_class c     ON c.oid = con.conrelid
JOIN pg_namespace n ON n.oid = c.relnamespace
WHERE n.nspname = 'public' AND con.contype IN ('p', 'f', 'u', 'c');

CREATE TEMP VIEW p6b_got_idx AS
SELECT tablename AS tbl, indexname AS idxname, indexdef AS got_def
FROM pg_indexes WHERE schemaname = 'public';

-- ① 列：缺 / 类型漂移 / 可空性漂移 / 默认值漂移
CREATE TEMP VIEW p6b_col_report AS
SELECT 'col' AS kind, w.tbl || '.' || w.col AS name,
       w.want_type || ' | ' || w.want_null || ' | ' || w.want_default AS expected,
       COALESCE(g.got_type || ' | ' || g.got_null || ' | ' || g.got_default, '<<MISSING>>') AS actual,
       CASE WHEN g.col IS NULL              THEN 'FAIL-missing'
            WHEN g.got_type    <> w.want_type    THEN 'FAIL-type-mismatch'
            WHEN g.got_null    <> w.want_null    THEN 'FAIL-nullability-drift'
            WHEN g.got_default <> w.want_default THEN 'FAIL-default-drift'
            ELSE 'pass' END AS verdict
FROM p6b_want_col w LEFT JOIN p6b_got_col g ON g.tbl = w.tbl AND g.col = w.col
UNION ALL
SELECT 'col', g.tbl || '.' || g.col, '<<NOT EXPECTED>>', g.got_type, 'FAIL-unexpected'
FROM p6b_got_col g LEFT JOIN p6b_want_col w ON w.tbl = g.tbl AND w.col = g.col
WHERE w.col IS NULL;

-- ② 约束：PK / FK / UNIQUE / CHECK 四类全覆盖
CREATE TEMP VIEW p6b_con_report AS
SELECT 'con' AS kind, w.tbl || '.' || w.conname AS name, w.want_def AS expected,
       COALESCE(g.got_def, '<<MISSING>>') AS actual,
       CASE WHEN g.conname IS NULL      THEN 'FAIL-missing'
            WHEN g.got_def <> w.want_def THEN 'FAIL-definition-drift'
            ELSE 'pass' END AS verdict
FROM p6b_want_con w LEFT JOIN p6b_got_con g ON g.tbl = w.tbl AND g.conname = w.conname
UNION ALL
SELECT 'con', g.tbl || '.' || g.conname, '<<NOT EXPECTED>>', g.got_def, 'FAIL-unexpected'
FROM p6b_got_con g LEFT JOIN p6b_want_con w ON w.tbl = g.tbl AND w.conname = g.conname
WHERE w.conname IS NULL;

-- ③ 索引：含部分索引的 WHERE 谓词与有序列
CREATE TEMP VIEW p6b_idx_report AS
SELECT 'idx' AS kind, w.tbl || '.' || w.idxname AS name, w.want_def AS expected,
       COALESCE(g.got_def, '<<MISSING>>') AS actual,
       CASE WHEN g.idxname IS NULL      THEN 'FAIL-missing'
            WHEN g.got_def <> w.want_def THEN 'FAIL-definition-drift'
            ELSE 'pass' END AS verdict
FROM p6b_want_idx w LEFT JOIN p6b_got_idx g ON g.tbl = w.tbl AND g.idxname = w.idxname
UNION ALL
SELECT 'idx', g.tbl || '.' || g.idxname, '<<NOT EXPECTED>>', g.got_def, 'FAIL-unexpected'
FROM p6b_got_idx g LEFT JOIN p6b_want_idx w ON w.tbl = g.tbl AND w.idxname = g.idxname
WHERE w.idxname IS NULL;

CREATE TEMP VIEW p6b AS
SELECT * FROM p6b_col_report
UNION ALL SELECT * FROM p6b_con_report
UNION ALL SELECT * FROM p6b_idx_report;

-- 只打印不合格项（合格项 332 条，全打出来会淹没结论）
SELECT kind, name, verdict, left(expected, 70) AS expected_head, left(actual, 70) AS actual_head
FROM p6b WHERE verdict <> 'pass' ORDER BY kind, name;

DO $$
DECLARE bad int; n_col int; n_con int; n_idx int; n_pass int; unlogged_tbls text;
BEGIN
    SELECT count(*) INTO n_col FROM p6b_want_col;
    SELECT count(*) INTO n_con FROM p6b_want_con;
    SELECT count(*) INTO n_idx FROM p6b_want_idx;
    IF n_col <> 165 OR n_con <> 119 OR n_idx <> 48 THEN
        RAISE EXCEPTION 'P6b GATE FAIL: 期望表被改坏了（列 %/165，约束 %/119，索引 %/48）', n_col, n_con, n_idx;
    END IF;
    SELECT count(*) FILTER (WHERE verdict <> 'pass'), count(*) FILTER (WHERE verdict = 'pass')
      INTO bad, n_pass FROM p6b;
    IF bad > 0 THEN
        RAISE EXCEPTION 'P6b GATE FAIL: % 条不符（见上表）—— 停止，不得往下插数据；全新空卷经授权后走 P6-RESET 重建，已有生产卷严禁销毁，请转 0005/0006/0007 只读分诊与迁移恢复', bad;
    END IF;
    SELECT string_agg(c.relname || '(' || c.relpersistence::text || ')', ', ' ORDER BY c.relname)
      INTO unlogged_tbls
      FROM pg_class c
      JOIN pg_namespace n ON n.oid = c.relnamespace
     WHERE n.nspname = 'public'
       AND c.relkind = 'r'
       AND c.relname IN ('apple_auth_challenges', 'apple_revocation_outbox', 'klines', 'refresh_tokens', 'stock_coverage', 'stocks', 'sync_deleted_identities', 'sync_pending_states', 'sync_review_archives', 'sync_trade_operations', 'sync_training_epochs', 'sync_training_records', 'sync_user_settings', 'training_sets', 'user_identities', 'user_training_sets', 'users')
       AND c.relpersistence <> 'p';
    IF unlogged_tbls IS NOT NULL THEN
        RAISE EXCEPTION 'P6b GATE FAIL: 业务表非持久 logged 表（relpersistence <> p）：% —— 停止，不得往下插数据；全新空卷经授权后走 P6-RESET 重建，已有生产卷严禁销毁，请人工只读排查恢复', unlogged_tbls;
    END IF;
    IF n_pass <> 332 THEN
        RAISE EXCEPTION 'P6b GATE FAIL: 合格项 % 条，期望 332 条 —— 判据本身没跑满', n_pass;
    END IF;
    RAISE NOTICE 'P6b GATE PASS: 165 列 + 119 约束（含主键/外键）+ 48 索引，逐条吻合且无多余项';
END $$;
