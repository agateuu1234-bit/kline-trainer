-- docs/runbooks/2026-08-24-qmt-nas-p11b-update-training-sets.sql
-- P11b：第 1 代 → 第 2 代训练组元数据单事务就地更新（spec §3.4 R3 / R5）。
--
-- ⛔ 非幂等脚本：身份闸按【旧】七元组校验，成功提交一次后库里已是【新】七元组，
--    不可无条件重跑；若未打印成功，须先按 spec §3.4 三态分诊后再处置。
-- ⚠️ 只 UPDATE schema_version 与 content_hash 两列，绝不动 status / lease_* 三列。

\set ON_ERROR_STOP on

BEGIN;

LOCK TABLE training_sets IN ACCESS EXCLUSIVE MODE;

CREATE TEMP TABLE p11b_old_expected (
    stock_code     varchar(10),
    stock_name     varchar(50),
    start_datetime bigint,
    end_datetime   bigint,
    schema_version integer,
    file_path      text,
    content_hash   char(8)
) ON COMMIT DROP;

INSERT INTO p11b_old_expected VALUES
    ('000001.SZ', '000001.SZ', 1756656000, 1777996799, 1,
     '/data/training-sets/000001.SZ_1756656000.zip', '851f9444'),
    ('600519.SH', '600519.SH', 1762099200, 1782835199, 1,
     '/data/training-sets/600519.SH_1762099200.zip', '32892a5f'),
    ('000001.SZ', '000001.SZ', 1762099200, 1782835199, 1,
     '/data/training-sets/000001.SZ_1762099200.zip', '150d8d6c');

CREATE TEMP TABLE p11b_new_expected (
    stock_code     varchar(10),
    stock_name     varchar(50),
    start_datetime bigint,
    end_datetime   bigint,
    schema_version integer,
    file_path      text,
    content_hash   char(8)
) ON COMMIT DROP;

INSERT INTO p11b_new_expected VALUES
    ('000001.SZ', '000001.SZ', 1756656000, 1777996799, 2,
     '/data/training-sets/000001.SZ_1756656000.zip', 'd05c7a27'),
    ('600519.SH', '600519.SH', 1762099200, 1782835199, 2,
     '/data/training-sets/600519.SH_1762099200.zip', '3ed63584'),
    ('000001.SZ', '000001.SZ', 1762099200, 1782835199, 2,
     '/data/training-sets/000001.SZ_1762099200.zip', '3b487658');

CREATE TEMP TABLE p11b_targets (
    id                    integer,
    new_schema_version    integer,
    new_content_hash      char(8),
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
    SELECT count(*) INTO n_old FROM p11b_old_expected;
    SELECT count(*) INTO n_new FROM p11b_new_expected;
    IF n_old <> 3 OR n_new <> 3 THEN
        RAISE EXCEPTION 'P11B GATE FAIL: 期望表行数被改坏（old=%, new=%，应各为 3 行）',
            n_old, n_new;
    END IF;

    SELECT count(*) INTO n_paired
      FROM p11b_old_expected o
      JOIN p11b_new_expected n
        ON  o.stock_code     = n.stock_code
        AND o.stock_name     = n.stock_name
        AND o.start_datetime = n.start_datetime
        AND o.end_datetime   = n.end_datetime
        AND o.file_path      = n.file_path
     WHERE o.schema_version < n.schema_version
       AND o.content_hash <> n.content_hash;
    IF n_paired <> 3 THEN
        RAISE EXCEPTION 'P11B GATE FAIL: 新旧期望表五元组配对不完整或指纹/代数未升级（仅 % 对）',
            n_paired;
    END IF;

    SELECT count(*) INTO n_total FROM training_sets;

    SELECT count(*) INTO n_extra FROM (
        SELECT stock_code, stock_name, start_datetime, end_datetime,
               schema_version, file_path, content_hash FROM training_sets
        EXCEPT ALL
        SELECT stock_code, stock_name, start_datetime, end_datetime,
               schema_version, file_path, content_hash FROM p11b_old_expected
    ) AS x;

    SELECT count(*) INTO n_missing FROM (
        SELECT stock_code, stock_name, start_datetime, end_datetime,
               schema_version, file_path, content_hash FROM p11b_old_expected
        EXCEPT ALL
        SELECT stock_code, stock_name, start_datetime, end_datetime,
               schema_version, file_path, content_hash FROM training_sets
    ) AS x;

    IF n_total <> 3 OR n_extra <> 0 OR n_missing <> 0 THEN
        RAISE EXCEPTION
            'P11B GATE FAIL: 表内容不是「恰好待迁移的旧 3 行」，拒绝更新，一行都没动。'
            ' 表内共 % 行；表里多出 % 行不在旧期望中；旧期望里有 % 行表里没有。',
            n_total, n_extra, n_missing;
    END IF;
END $$;

INSERT INTO p11b_targets
    (id, new_schema_version, new_content_hash,
     prev_status, prev_lease_id, prev_lease_expires_at, prev_reserved_at)
SELECT t.id,
       n.schema_version,
       n.content_hash,
       t.status,
       t.lease_id,
       t.lease_expires_at,
       t.reserved_at
  FROM training_sets t
  JOIN p11b_old_expected o
    ON  o.stock_code     = t.stock_code
    AND o.stock_name     = t.stock_name
    AND o.start_datetime = t.start_datetime
    AND o.end_datetime   = t.end_datetime
    AND o.schema_version = t.schema_version
    AND o.file_path      = t.file_path
    AND o.content_hash   = t.content_hash
  JOIN p11b_new_expected n
    ON  n.stock_code     = o.stock_code
    AND n.stock_name     = o.stock_name
    AND n.start_datetime = o.start_datetime
    AND n.end_datetime   = o.end_datetime
    AND n.file_path      = o.file_path;

DO $$
DECLARE n int; n_distinct int;
BEGIN
    SELECT count(*), count(DISTINCT id) INTO n, n_distinct FROM p11b_targets;
    IF n <> 3 OR n_distinct <> 3 THEN
        RAISE EXCEPTION 'P11B GATE FAIL: 精确匹配到 % 行 / % 个互异主键，期望 3 个',
            n, n_distinct;
    END IF;
END $$;

UPDATE training_sets t
   SET schema_version = x.new_schema_version,
       content_hash   = x.new_content_hash
  FROM p11b_targets x
 WHERE t.id = x.id;

DO $$
DECLARE
    n_total int;
    n_extra int;
    n_missing int;
    n_lifecycle_changed int;
BEGIN
    SELECT count(*) INTO n_total FROM training_sets;

    SELECT count(*) INTO n_extra FROM (
        SELECT stock_code, stock_name, start_datetime, end_datetime,
               schema_version, file_path, content_hash FROM training_sets
        EXCEPT ALL
        SELECT stock_code, stock_name, start_datetime, end_datetime,
               schema_version, file_path, content_hash FROM p11b_new_expected
    ) AS x;

    SELECT count(*) INTO n_missing FROM (
        SELECT stock_code, stock_name, start_datetime, end_datetime,
               schema_version, file_path, content_hash FROM p11b_new_expected
        EXCEPT ALL
        SELECT stock_code, stock_name, start_datetime, end_datetime,
               schema_version, file_path, content_hash FROM training_sets
    ) AS x;

    SELECT count(*) INTO n_lifecycle_changed
      FROM p11b_targets x
      LEFT JOIN training_sets t ON t.id = x.id
     WHERE t.id IS NULL
        OR t.status           IS DISTINCT FROM x.prev_status
        OR t.lease_id         IS DISTINCT FROM x.prev_lease_id
        OR t.lease_expires_at IS DISTINCT FROM x.prev_lease_expires_at
        OR t.reserved_at      IS DISTINCT FROM x.prev_reserved_at;

    IF n_total <> 3 OR n_extra <> 0 OR n_missing <> 0 THEN
        RAISE EXCEPTION
            'P11B GATE FAIL: 更新后表内容与新期望不符（共 % 行；多 % 行；缺 % 行）',
            n_total, n_extra, n_missing;
    END IF;
    IF n_lifecycle_changed <> 0 THEN
        RAISE EXCEPTION
            'P11B GATE FAIL: % 行的生命周期列（status / lease_*）在更新中意外发生变化',
            n_lifecycle_changed;
    END IF;
    RAISE NOTICE 'P11B GATE PASS: 恰好 3 行已按主键更新为第 2 代且生命周期列完好';
END $$;

COMMIT;