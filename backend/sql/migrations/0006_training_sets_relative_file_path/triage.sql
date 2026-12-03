-- 0006 唯一权威只读五态分诊 SQL（S-PRE0005 / S0 / S1 / S2 / S-UNKNOWN）
-- 禁止在 BEGIN READ ONLY 事务中使用 CREATE TEMP TABLE（PG15 会拒绝），全程仅用 CTE。
-- 判定优先级：S-UNKNOWN 严厉兜底优先，只有全部条件正相匹配才进入合法状态。

BEGIN READ ONLY;

WITH p11c_old_expected (
    stock_code, stock_name, start_datetime, end_datetime,
    schema_version, file_path, content_hash
) AS (
    VALUES
        ('000001.SZ'::varchar(10), '000001.SZ'::varchar(50), 1756656000::bigint, 1777996799::bigint,
         2::integer, '/data/training-sets/000001.SZ_1756656000.zip'::text, 'd05c7a27'::char(8)),
        ('600519.SH'::varchar(10), '600519.SH'::varchar(50), 1762099200::bigint, 1782835199::bigint,
         2::integer, '/data/training-sets/600519.SH_1762099200.zip'::text, '3ed63584'::char(8)),
        ('000001.SZ'::varchar(10), '000001.SZ'::varchar(50), 1762099200::bigint, 1782835199::bigint,
         2::integer, '/data/training-sets/000001.SZ_1762099200.zip'::text, '3b487658'::char(8))
),
p11c_new_expected (
    stock_code, stock_name, start_datetime, end_datetime,
    schema_version, file_path, content_hash
) AS (
    VALUES
        ('000001.SZ'::varchar(10), '000001.SZ'::varchar(50), 1756656000::bigint, 1777996799::bigint,
         2::integer, '000001.SZ_1756656000.zip'::text, 'd05c7a27'::char(8)),
        ('600519.SH'::varchar(10), '600519.SH'::varchar(50), 1762099200::bigint, 1782835199::bigint,
         2::integer, '600519.SH_1762099200.zip'::text, '3ed63584'::char(8)),
        ('000001.SZ'::varchar(10), '000001.SZ'::varchar(50), 1762099200::bigint, 1782835199::bigint,
         2::integer, '000001.SZ_1762099200.zip'::text, '3b487658'::char(8))
),
stats AS (
    SELECT
        (SELECT count(*) FROM public.training_sets) AS n_total,
        (SELECT count(*) FROM (
            SELECT stock_code, stock_name, start_datetime, end_datetime,
                   schema_version, file_path, content_hash FROM public.training_sets
            EXCEPT ALL
            SELECT stock_code, stock_name, start_datetime, end_datetime,
                   schema_version, file_path, content_hash FROM p11c_old_expected
        ) AS x) AS old_extra,
        (SELECT count(*) FROM (
            SELECT stock_code, stock_name, start_datetime, end_datetime,
                   schema_version, file_path, content_hash FROM p11c_old_expected
            EXCEPT ALL
            SELECT stock_code, stock_name, start_datetime, end_datetime,
                   schema_version, file_path, content_hash FROM public.training_sets
        ) AS x) AS old_missing,
        (SELECT count(*) FROM (
            SELECT stock_code, stock_name, start_datetime, end_datetime,
                   schema_version, file_path, content_hash FROM public.training_sets
            EXCEPT ALL
            SELECT stock_code, stock_name, start_datetime, end_datetime,
                   schema_version, file_path, content_hash FROM p11c_new_expected
        ) AS x) AS new_extra,
        (SELECT count(*) FROM (
            SELECT stock_code, stock_name, start_datetime, end_datetime,
                   schema_version, file_path, content_hash FROM p11c_new_expected
            EXCEPT ALL
            SELECT stock_code, stock_name, start_datetime, end_datetime,
                   schema_version, file_path, content_hash FROM public.training_sets
        ) AS x) AS new_missing
),
con_meta AS (
    SELECT count(*) AS con_any,
           count(*) FILTER (
               WHERE con.contype = 'c' AND con.convalidated = true
           ) AS con_valid
      FROM pg_constraint con
      JOIN pg_class c     ON c.oid = con.conrelid
      JOIN pg_namespace n ON n.oid = c.relnamespace
     WHERE n.nspname = 'public'
       AND c.relname = 'training_sets'
       AND con.conname = 'ck_training_sets_file_path_relative'
),
sv_meta AS (
    SELECT count(*) AS sv_col_count,
           max(pg_get_expr(d.adbin, d.adrelid)) AS sv_default
      FROM pg_attribute a
      JOIN pg_class c     ON c.oid = a.attrelid
      JOIN pg_namespace n ON n.oid = c.relnamespace
      LEFT JOIN pg_attrdef d
             ON d.adrelid = a.attrelid
            AND d.adnum   = a.attnum
     WHERE n.nspname = 'public'
       AND c.relname = 'training_sets'
       AND c.relkind = 'r'
       AND c.relpersistence = 'p'
       AND a.attname = 'schema_version'
       AND NOT a.attisdropped
)
SELECT s.n_total,
       s.old_extra,
       s.old_missing,
       s.new_extra,
       s.new_missing,
       cm.con_any,
       cm.con_valid,
       sm.sv_default,
       CASE
           WHEN s.n_total = 3
            AND s.old_extra = 0 AND s.old_missing = 0
            AND cm.con_any = 0 AND sm.sv_col_count = 1 AND sm.sv_default = '1'
               THEN 'S-PRE0005'
           WHEN s.n_total = 3
            AND s.old_extra = 0 AND s.old_missing = 0
            AND cm.con_any = 0 AND sm.sv_col_count = 1 AND sm.sv_default IS NULL
               THEN 'S0'
           WHEN s.n_total = 3
            AND s.new_extra = 0 AND s.new_missing = 0
            AND cm.con_any = 0 AND sm.sv_col_count = 1 AND sm.sv_default IS NULL
               THEN 'S1'
           WHEN s.n_total = 3
            AND s.new_extra = 0 AND s.new_missing = 0
            AND cm.con_any = 1 AND cm.con_valid = 1 AND sm.sv_col_count = 1 AND sm.sv_default IS NULL
               THEN 'S2'
           ELSE 'S-UNKNOWN'
       END AS state
  FROM stats s
  CROSS JOIN con_meta cm
  CROSS JOIN sv_meta sm;

ROLLBACK;
