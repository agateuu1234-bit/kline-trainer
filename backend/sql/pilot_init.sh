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

\o /dev/null
SELECT set_config('pilot.app_user', :'app_user', false);
SELECT set_config('pilot.app_password', :'app_password', false);
\o

DO $$
DECLARE
    v_user text := current_setting('pilot.app_user');
    v_pass text := current_setting('pilot.app_password');
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = v_user) THEN
        EXECUTE format(
            'CREATE ROLE %I LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT NOREPLICATION PASSWORD %L',
            v_user, v_pass
        );
    ELSE
        EXECUTE format(
            'ALTER ROLE %I LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT NOREPLICATION PASSWORD %L',
            v_user, v_pass
        );
    END IF;
END
$$;

SELECT set_config('pilot.app_password', '', false) \g /dev/null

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
    public.pilot_stock_source
    TO :"app_user";
GRANT USAGE, SELECT ON SEQUENCE public.klines_id_seq, public.training_sets_id_seq TO :"app_user";
GRANT SELECT ON TABLE public.pilot_meta TO :"app_user";
SQL
