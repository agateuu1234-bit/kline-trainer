-- Migration 0007: 多租户稀疏租约表 public.user_training_sets 与历史进度无损回填
-- Spec: docs/superpowers/specs/2026-12-12-p0-2-backend-cloud-ready-infra-design.md §5.1, §5.4
-- 触发：M0.1 Bump 策略 A（「影响 DDL」+「改 OpenAPI」）→ 顶层 CONTRACT_VERSION 1.19 → 1.20
--
-- ⚠️ 部署切换约束（非双写受控切换）：
--    1. 停旧版 api 与旧版 b4-scheduler → 备份 PostgreSQL；
--    2. 若现网自定义了非默认 DEFAULT_TENANT_ID，必须通过同一会话参数传入：
--       PGOPTIONS="-c kline.legacy_tenant=<tenant_id>" psql ... -v ON_ERROR_STOP=1 -f forward.sql
--    3. 严禁使用 IF NOT EXISTS；建表与回填在单事务内原子提交。
--    4. public.training_sets 历史租约列（status/lease_id/lease_expires_at/reserved_at）按 M0.1 保留不动，
--       自本迁移提交起，public.user_training_sets 为唯一权威租约状态真源。

BEGIN;

LOCK TABLE public.training_sets IN ACCESS EXCLUSIVE MODE;

DO $$
DECLARE
    v_legacy_tenant text := COALESCE(NULLIF(current_setting('kline.legacy_tenant', true), ''), 'anonymous_default');
BEGIN
    IF v_legacy_tenant !~ '^[A-Za-z0-9._:@-]{1,128}$' THEN
        RAISE EXCEPTION
            '0007 forward aborted: invalid kline.legacy_tenant=% (must match ^[A-Za-z0-9._:@-]{1,128}$)',
            v_legacy_tenant;
    END IF;
END $$;

CREATE TABLE public.user_training_sets (
    user_id          TEXT NOT NULL,
    training_set_id  INTEGER NOT NULL REFERENCES public.training_sets(id) ON DELETE RESTRICT,
    status           VARCHAR(16) NOT NULL,
    lease_id         UUID NOT NULL,
    leased_at        TIMESTAMPTZ NOT NULL,
    lease_expires_at TIMESTAMPTZ NOT NULL,
    completed_at     TIMESTAMPTZ NULL,
    updated_at       TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    PRIMARY KEY (user_id, training_set_id),
    CONSTRAINT ck_user_training_sets_user_id CHECK (user_id ~ '^[A-Za-z0-9._:@-]{1,128}$'),
    CONSTRAINT ck_user_training_sets_status CHECK (status IN ('reserved', 'sent', 'completed')),
    CONSTRAINT ck_user_training_sets_time_order CHECK (lease_expires_at >= leased_at),
    CONSTRAINT ck_user_training_sets_state_invariant CHECK (
        (status IN ('reserved', 'sent') AND completed_at IS NULL)
        OR
        (status = 'completed' AND completed_at IS NOT NULL)
    )
);

CREATE INDEX idx_user_training_sets_lease_expire
  ON public.user_training_sets(lease_expires_at) WHERE status = 'reserved';

CREATE INDEX idx_user_training_sets_user_status
  ON public.user_training_sets(user_id, status, lease_expires_at);

CREATE INDEX idx_user_training_sets_training_set_id
  ON public.user_training_sets(training_set_id);

COMMENT ON COLUMN public.user_training_sets.user_id
  IS '租户标识（JWT sub 或兼容默认租户），须匹配 ^[A-Za-z0-9._:@-]{1,128}$。';
COMMENT ON COLUMN public.user_training_sets.status
  IS '租户级训练组状态：reserved / sent / completed（未出现行即未抽取）。';
COMMENT ON COLUMN public.user_training_sets.leased_at
  IS '租约创建时间（对应原 public.training_sets.reserved_at）。';
COMMENT ON COLUMN public.user_training_sets.lease_expires_at
  IS '租约过期时间戳（必须 >= leased_at）。';
COMMENT ON COLUMN public.user_training_sets.completed_at
  IS '训练完成时间戳：仅 status = completed 时非空。';
COMMENT ON COLUMN public.user_training_sets.updated_at
  IS '最近一次状态更新时间戳。';

INSERT INTO public.user_training_sets (
    user_id,
    training_set_id,
    status,
    lease_id,
    leased_at,
    lease_expires_at,
    completed_at,
    updated_at
)
SELECT
    COALESCE(NULLIF(current_setting('kline.legacy_tenant', true), ''), 'anonymous_default'),
    id,
    status,
    lease_id,
    COALESCE(reserved_at, NOW()),
    lease_expires_at,
    NULL,
    COALESCE(reserved_at, NOW())
FROM public.training_sets
WHERE status IN ('reserved', 'sent');

COMMIT;
