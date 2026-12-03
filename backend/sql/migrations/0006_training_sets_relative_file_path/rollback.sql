-- Rollback for 0006_training_sets_relative_file_path
--
-- ✅ 无数据损失：本文件仅删除约束与列注释，不改列类型、不截断或删除任何行数据，
--    故同 0005 刻意不设 kline.rollback_confirm 破坏性确认守卫。
--
-- ⚠️ 若需连带回退到旧版 API 镜像（期望容器绝对路径），必须严格按顺序执行：
--      1. 本文件 rollback.sql（移除 ck_training_sets_file_path_relative）
--      2. docs/runbooks/2026-12-02-qmt-nas-p11c-rollback-file-path.sql
--      3. 用历史 b9ceb359 的 62 项 P6b 校验后再启回旧版镜像

BEGIN;

ALTER TABLE public.training_sets
  DROP CONSTRAINT IF EXISTS ck_training_sets_file_path_relative;

COMMENT ON COLUMN public.training_sets.file_path IS NULL;

COMMIT;
