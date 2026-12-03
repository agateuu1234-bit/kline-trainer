-- Migration 0006: training_sets.file_path 统一为规范单层相对 .zip 文件名（fail-closed）
-- Spec: docs/superpowers/specs/2026-12-02-trainingset-relative-file-path-design.md §3.5.2
--
-- ⚠️ 既有 NAS 生产库前置要求：
--    必须先按同目录 README.md（与 docs/runbooks/2026-08-24-qmt-nas-deployment.md）
--    只读运行 0006/triage.sql 五态分诊后再依状态执行：
--      · S-PRE0005 → 先跑 0005/forward.sql → 复跑 triage.sql 进 S0
--      · S0        → 先跑 docs/runbooks/2026-12-02-qmt-nas-p11c-relativize-file-path.sql → S1
--      · S1        → 跳过 p11c，直接跑本文件 forward.sql → S2
--    若未完成 p11c 就对含绝对路径的存量表直接执行本 DDL，ADD CONSTRAINT 全表扫描会触发
--    SQLSTATE 23514（ck_training_sets_file_path_relative）并整体回滚（fail-closed）。
--
-- ⚠️ 未来大表在线迁移路径（按 0004 同约定保留说明）：
--    本表当前仅 3 行，可直接执行全表扫描式 ADD CONSTRAINT。
--    若未来存量扩展为大表，不得直接持 ACCESS EXCLUSIVE 锁全表扫描，应走在线路径：
--      1. ALTER TABLE public.training_sets ADD CONSTRAINT ck_training_sets_file_path_relative CHECK (...) NOT VALID;
--      2. 停写/清洗历史非法 file_path（注意：0006/triage.sql 会把 NOT VALID 态判为 S-UNKNOWN）；
--      3. ALTER TABLE public.training_sets VALIDATE CONSTRAINT ck_training_sets_file_path_relative;

BEGIN;

ALTER TABLE public.training_sets
  ADD CONSTRAINT ck_training_sets_file_path_relative CHECK (
      file_path ~ '^[A-Za-z0-9][A-Za-z0-9._-]*\.zip$'
      AND position('..' in file_path) = 0
      AND char_length(file_path) <= 255
  );

COMMENT ON COLUMN public.training_sets.file_path
  IS '相对训练组根目录的规范单层 .zip 文件名（如 000001.SZ_1756656000.zip）；禁止绝对路径、目录分隔符与 ..。';

COMMIT;
