-- docs/runbooks/2026-12-02-qmt-nas-p11c-relativize-file-path.sql
-- P11c：存量 3 行第 2 代训练组 file_path 容器绝对路径 → 规范相对文件名 单事务迁移。
--
-- Spec: docs/superpowers/specs/2026-12-02-trainingset-relative-file-path-design.md §3.5.1
--
-- ⛔ 非幂等脚本：身份闸按【旧】容器路径七元组校验，成功提交一次后库里已是【新】相对文件名七元组，
--    禁止无条件重跑；若不确定当前状态或遇断点中断，必须先只读执行
--    backend/sql/migrations/0006_training_sets_relative_file_path/triage.sql 五态分诊后再处置。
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
    new_file_path         text,
    prev_status           varchar(10),
    prev_lease_id         uuid,
    prev_lease_expires_at timestamptz,
    prev_reserved_at      timestamptz
) ON COMMIT DROP;

DO $$
DECLARE
    n_old int;
    n_new int;
    n_paired int;
    n_total int;
    n_extra int;
    n_missing int;
BEGIN
    SELECT count(*) INTO n_old FROM p11c_old_expected;
    SELECT count(*) INTO n_new FROM p11c_new_expected;
    IF n_old <> 3 OR n_new <> 3 THEN
        RAISE EXCEPTION 'P11C GATE FAIL: 期望表行数被改坏（old=%, new=%，应各为 3 行）',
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
        RAISE EXCEPTION 'P11C GATE FAIL: 新旧期望表六元组或容器前缀配对不完整（仅 % 对）',
            n_paired;
    END IF;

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

    IF n_total <> 3 OR n_extra <> 0 OR n_missing <> 0 THEN
        RAISE EXCEPTION
            'P11C GATE FAIL: 表内容不是「恰好待相对化的容器路径 3 行」，拒绝更新，一行都没动。'
            ' 表内共 % 行；表里多出 % 行不在旧期望中；旧期望里有 % 行表里没有。'
            ' 若为重跑或断点恢复，请先执行 0006/triage.sql 只读分诊。',
            n_total, n_extra, n_missing;
    END IF;
END $$;

INSERT INTO p11c_targets
    (id, new_file_path,
     prev_status, prev_lease_id, prev_lease_expires_at, prev_reserved_at)
SELECT t.id,
       n.file_path,
       t.status,
       t.lease_id,
       t.lease_expires_at,
       t.reserved_at
  FROM public.training_sets t
  JOIN p11c_old_expected o
    ON  o.stock_code     = t.stock_code
    AND o.stock_name     = t.stock_name
    AND o.start_datetime = t.start_datetime
    AND o.end_datetime   = t.end_datetime
    AND o.schema_version = t.schema_version
    AND o.file_path      = t.file_path
    AND o.content_hash   = t.content_hash
  JOIN p11c_new_expected n
    ON  n.stock_code     = o.stock_code
    AND n.stock_name     = o.stock_name
    AND n.start_datetime = o.start_datetime
    AND n.end_datetime   = o.end_datetime
    AND n.schema_version = o.schema_version
    AND n.content_hash   = o.content_hash
   AND o.file_path       = '/data/training-sets/' || n.file_path;

DO $$
DECLARE n int; n_distinct int;
BEGIN
    SELECT count(*), count(DISTINCT id) INTO n, n_distinct FROM p11c_targets;
    IF n <> 3 OR n_distinct <> 3 THEN
        RAISE EXCEPTION 'P11C GATE FAIL: 精确匹配到 % 行 / % 个互异主键，期望 3 个',
            n, n_distinct;
    END IF;
END $$;

UPDATE public.training_sets t
   SET file_path = x.new_file_path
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
               schema_version, file_path, content_hash FROM p11c_new_expected
    ) AS x;

    SELECT count(*) INTO n_missing FROM (
        SELECT stock_code, stock_name, start_datetime, end_datetime,
               schema_version, file_path, content_hash FROM p11c_new_expected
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
            'P11C GATE FAIL: 更新后表内容与新相对路径期望不符（共 % 行；多 % 行；缺 % 行）',
            n_total, n_extra, n_missing;
    END IF;
    IF n_lifecycle_changed <> 0 THEN
        RAISE EXCEPTION
            'P11C GATE FAIL: % 行的生命周期列（status / lease_*）在更新中意外发生变化',
            n_lifecycle_changed;
    END IF;
    RAISE NOTICE 'P11C GATE PASS: 恰好 3 行已按主键迁移为规范相对文件名且生命周期列完好';
END $$;

COMMIT;
