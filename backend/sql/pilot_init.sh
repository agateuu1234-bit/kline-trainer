#!/usr/bin/env bash
set -euo pipefail

# Pilot PostgreSQL 15.12 容器首次初始化脚本：
#   1) 依次灌入仓库权威 DDL：schema.sql + pilot_schema.sql
#   2) 写入 public.pilot_meta 哨兵 ('role'='pilot', 'tool'='qmt_pilot_db')
#   3) 创建最小权限运行时角色 kline_pilot_app（仅业务表+pilot_stock_source DML、
#      序列权限、pilot_meta 只读 SELECT；撤销 schema public CREATE 与库级 TEMPORARY）

export PILOT_APP_USER="${PILOT_APP_USER:-kline_pilot_app}"
export PILOT_APP_PASSWORD="${PILOT_APP_PASSWORD:-pilot_local_app}"

psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname "$POSTGRES_DB" -f /pilot-sql/schema.sql
psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname "$POSTGRES_DB" -f /pilot-sql/pilot_schema.sql

psql -v ON_ERROR_STOP=1 \
  --username "$POSTGRES_USER" \
  --dbname "$POSTGRES_DB" \
  -v db_name="$POSTGRES_DB" <<'SQL'
\getenv app_user PILOT_APP_USER
\getenv app_password PILOT_APP_PASSWORD

INSERT INTO public.pilot_meta (key, value)
VALUES ('role', 'pilot'), ('tool', 'qmt_pilot_db')
ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value;

SELECT NOT EXISTS (
    SELECT 1 FROM pg_catalog.pg_roles WHERE rolname = :'app_user'
) AS need_create \gset
\if :need_create
CREATE ROLE :"app_user" LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT NOREPLICATION;
\else
ALTER ROLE :"app_user" LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT NOREPLICATION;
\endif

SET log_statement = 'none';
SET log_min_error_statement = 'fatal';
ALTER ROLE :"app_user" PASSWORD :'app_password';
RESET log_min_error_statement;
RESET log_statement;

REVOKE CREATE ON SCHEMA public FROM PUBLIC;
REVOKE CREATE, TEMPORARY ON DATABASE :"db_name" FROM PUBLIC;
REVOKE CREATE ON SCHEMA public FROM :"app_user";
REVOKE CREATE, TEMPORARY ON DATABASE :"db_name" FROM :"app_user";
REVOKE ALL ON TABLE public.pilot_meta FROM PUBLIC;
REVOKE ALL ON TABLE public.pilot_meta FROM :"app_user";

GRANT CONNECT ON DATABASE :"db_name" TO :"app_user";
GRANT USAGE ON SCHEMA public TO :"app_user";
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE
    public.stocks,
    public.klines,
    public.stock_coverage,
    public.training_sets,
    public.user_training_sets,
    public.users,
    public.refresh_tokens,
    public.user_identities,
    public.apple_auth_challenges,
    public.apple_revocation_outbox,
    public.pilot_stock_source,
    public.sync_training_epochs,
    public.sync_training_records,
    public.sync_trade_operations,
    public.sync_deleted_identities,
    public.sync_user_settings,
    public.sync_review_archives,
    public.sync_pending_states
    TO :"app_user";
GRANT USAGE, SELECT ON SEQUENCE
    public.klines_id_seq,
    public.training_sets_id_seq,
    public.user_identities_id_seq,
    public.sync_settled_seq,
    public.sync_state_seq
    TO :"app_user";
GRANT EXECUTE ON FUNCTION public.is_valid_apple_revocation_credentials(jsonb) TO :"app_user";
GRANT SELECT ON TABLE public.pilot_meta TO :"app_user";
SQL
