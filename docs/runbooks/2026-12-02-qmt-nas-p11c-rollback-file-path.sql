-- docs/runbooks/2026-12-02-qmt-nas-p11c-rollback-file-path.sql
-- P11c 对称回滚：将 3 行第 2 代训练组 file_path 从规范相对文件名恢复为容器路径。
--
-- Spec: docs/superpowers/specs/2026-12-02-trainingset-relative-file-path-design.md §3.5.1
--
-- ⛔ 前置次序铁律：必须先执行 backend/sql/migrations/0006_training_sets_relative_file_path/rollback.sql
--    移除 ck_training_sets_file_path_relative 约束后再执行本脚本；前置 DO 块会显式检查 pg_constraint。
-- ⚠️ 只 UPDATE file_path 一列，绝不动 status / lease_id / lease_expires_at / reserved_at 四列。

\set ON_ERROR_STOP on

BEGIN;

LOCK TABLE public.training_sets IN ACCESS EXCLUSIVE MODE;

CREATE TEMP TABLE p11c_old_expected (
    stock_code     varchar(10),
    stock_name     varchar(50),
    start_datetime bigint,
    end_datetime   bigint,
    schema_version integer,
    file_path      text,
    content_hash   char(8)
) ON COMMIT DROP;

INSERT INTO p11c_old_expected VALUES
    ('000001.SZ', '000001.SZ', 1756656000, 1777996799, 2,
     '/data/training-sets/000001.SZ_1756656000.zip', 'd05c7a27'),
    ('600519.SH', '600519.SH', 1762099200, 1782835199, 2,
     '/data/training-sets/600519.SH_1762099200.zip', '3ed63584'),
    ('000001.SZ', '000001.SZ', 1762099200, 1782835199, 2,
     '/data/training-sets/000001.SZ_1762099200.zip', '3b487658');

CREATE TEMP TABLE p11c_new_expected (
    stock_code     varchar(10),
    stock_name     varchar(50),
    start_datetime bigint,
    end_datetime   bigint,
    schema_version integer,
    file_path      text,
    content_hash   char(8)
) ON COMMIT DROP;

INSERT INTO p11c_new_expected VALUES
    ('000001.SZ', '000001.SZ', 1756656000, 1777996799, 2,
     '000001.SZ_1756656000.zip', 'd05c7a27'),
    ('600519.SH', '600519.SH', 1762099200, 1782835199, 2,
     '600519.SH_1762099200.zip', '3ed63584'),
    ('000001.SZ', '000001.SZ', 1762099200, 1782835199, 2,
     '000001.SZ_1762099200.zip', '3b487658');

CREATE TEMP TABLE p11c_targets (
    id                    integer,
    old_file_path         text,
    prev_status           varchar(10),
    prev_lease_id         uuid,
    prev_lease_expires_at timestamptz,
    prev_reserved_at      timestamptz
) ON COMMIT DROP;

DO $$
DECLARE
    n_constraint int;
    n_old int;
    n_new int;
    n_paired int;
    n_total int;
    n_extra int;
    n_missing int;
BEGIN
    SELECT count(*) INTO n_constraint
      FROM pg_constraint con
      JOIN pg_class c     ON c.oid = con.conrelid
      JOIN pg_namespace n ON n.oid = c.relnamespace
     WHERE n.nspname = 'public'
       AND c.relname = 'training_sets'
       AND con.conname = 'ck_training_sets_file_path_relative';
    IF n_constraint <> 0 THEN
        RAISE EXCEPTION
            'P11C ROLLBACK GATE FAIL: 约束 ck_training_sets_file_path_relative 仍存在（% 条），'
            '必须先执行 0006/rollback.sql 移除约束，再执行 p11c-rollback。',
            n_constraint;
    END IF;

    SELECT count(*) INTO n_old FROM p11c_old_expected;
    SELECT count(*) INTO n_new FROM p11c_new_expected;
    IF n_old <> 3 OR n_new <> 3 THEN
        RAISE EXCEPTION 'P11C ROLLBACK GATE FAIL: 期望表行数被改坏（old=%, new=%，应各为 3 行）',
            n_old, n_new;
    END IF;

    SELECT count(*) INTO n_paired
      FROM p11c_old_expected o
      JOIN p11c_new_expected n
        ON  o.stock_code     = n.stock_code
        AND o.stock_name     = n.stock_name
        AND o.start_datetime = n.start_datetime
        AND o.end_datetime   = n.end_datetime
        AND o.schema_version = n.schema_version
        AND o.content_hash   = n.content_hash
     WHERE o.file_path = '/data/training-sets/' || n.file_path;
    IF n_paired <> 3 THEN
        RAISE EXCEPTION 'P11C ROLLBACK GATE FAIL: 新旧期望表六元组或容器前缀配对不完整（仅 % 对）',
            n_paired;
    END IF;

    SELECT count(*) INTO n_total FROM public.training_sets;

    SELECT count(*) INTO n_extra FROM (
        SELECT stock_code, stock_name, start_datetime, end_datetime,
               schema_version, file_path, content_hash FROM public.training_sets
        EXCEPT ALL
        SELECT stock_code, stock_name, start_datetime, end_datetime,
               schema_version, file_path, content_hash FROM p11c_new_expected
    ) AS x;

    SELECT count(*) INTO n_missing FROM (
        SELECT stock_code, stock_name, start_datetime, end_datetime,
               schema_version, file_path, content_hash FROM p11c_new_expected
        EXCEPT ALL
        SELECT stock_code, stock_name, start_datetime, end_datetime,
               schema_version, file_path, content_hash FROM public.training_sets
    ) AS x;

    IF n_total <> 3 OR n_extra <> 0 OR n_missing <> 0 THEN
        RAISE EXCEPTION
            'P11C ROLLBACK GATE FAIL: 表内容不是「恰好待回滚的相对路径 3 行」，拒绝回滚，一行都没动。'
            ' 表内共 % 行；表里多出 % 行不在相对路径期望中；相对路径期望里有 % 行表里没有。',
            n_total, n_extra, n_missing;
    END IF;
END $$;

INSERT INTO p11c_targets
    (id, old_file_path,
     prev_status, prev_lease_id, prev_lease_expires_at, prev_reserved_at)
SELECT t.id,
       o.file_path,
       t.status,
       t.lease_id,
       t.lease_expires_at,
       t.reserved_at
  FROM public.training_sets t
  JOIN p11c_new_expected n
    ON  n.stock_code     = t.stock_code
    AND n.stock_name     = t.stock_name
    AND n.start_datetime = t.start_datetime
    AND n.end_datetime   = t.end_datetime
    AND n.schema_version = t.schema_version
    AND n.file_path      = t.file_path
    AND n.content_hash   = t.content_hash
  JOIN p11c_old_expected o
    ON  o.stock_code     = n.stock_code
    AND o.stock_name     = n.stock_name
    AND o.start_datetime = n.start_datetime
    AND o.end_datetime   = n.end_datetime
    AND o.schema_version = n.schema_version
    AND o.content_hash   = n.content_hash
   AND o.file_path       = '/data/training-sets/' || n.file_path;

DO $$
DECLARE n int; n_distinct int;
BEGIN
    SELECT count(*), count(DISTINCT id) INTO n, n_distinct FROM p11c_targets;
    IF n <> 3 OR n_distinct <> 3 THEN
        RAISE EXCEPTION 'P11C ROLLBACK GATE FAIL: 精确匹配到 % 行 / % 个互异主键，期望 3 个',
            n, n_distinct;
    END IF;
END $$;

UPDATE public.training_sets t
   SET file_path = x.old_file_path
  FROM p11c_targets x
 WHERE t.id = x.id;

DO $$
DECLARE
    n_total int;
    n_extra int;
    n_missing int;
    n_lifecycle_changed int;
BEGIN
    SELECT count(*) INTO n_total FROM public.training_sets;

    SELECT count(*) INTO n_extra FROM (
        SELECT stock_code, stock_name, start_datetime, end_datetime,
               schema_version, file_path, content_hash FROM public.training_sets
        EXCEPT ALL
        SELECT stock_code, stock_name, start_datetime, end_datetime,
               schema_version, file_path, content_hash FROM p11c_old_expected
    ) AS x;

    SELECT count(*) INTO n_missing FROM (
        SELECT stock_code, stock_name, start_datetime, end_datetime,
               schema_version, file_path, content_hash FROM p11c_old_expected
        EXCEPT ALL
        SELECT stock_code, stock_name, start_datetime, end_datetime,
               schema_version, file_path, content_hash FROM public.training_sets
    ) AS x;

    SELECT count(*) INTO n_lifecycle_changed
      FROM p11c_targets x
      LEFT JOIN public.training_sets t ON t.id = x.id
     WHERE t.id IS NULL
        OR t.status           IS DISTINCT FROM x.prev_status
        OR t.lease_id         IS DISTINCT FROM x.prev_lease_id
        OR t.lease_expires_at IS DISTINCT FROM x.prev_lease_expires_at
        OR t.reserved_at      IS DISTINCT FROM x.prev_reserved_at;

    IF n_total <> 3 OR n_extra <> 0 OR n_missing <> 0 THEN
        RAISE EXCEPTION
            'P11C ROLLBACK GATE FAIL: 回滚后表内容与旧容器路径期望不符（共 % 行；多 % 行；缺 % 行）',
            n_total, n_extra, n_missing;
    END IF;
    IF n_lifecycle_changed <> 0 THEN
        RAISE EXCEPTION
            'P11C ROLLBACK GATE FAIL: % 行的生命周期列（status / lease_*）在回滚中意外发生变化',
            n_lifecycle_changed;
    END IF;
    RAISE NOTICE 'P11C ROLLBACK GATE PASS: 恰好 3 行已按主键恢复为容器路径且生命周期列完好';
END $$;

COMMIT;
