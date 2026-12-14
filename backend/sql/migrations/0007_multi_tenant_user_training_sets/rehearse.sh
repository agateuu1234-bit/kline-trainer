#!/usr/bin/env bash
# rehearse.sh —— migration 0007_multi_tenant_user_training_sets 真库演练与快照工具
#
# 用法：
#   ./rehearse.sh                      5 场景全量真库演练 + HEAD P6b + 5 表活目录指纹三方对齐
#   ./rehearse.sh --generate-snapshot  辅助：从 HEAD schema.sql 建库导出 5 表指纹与 P6b 定义

set -euo pipefail

# ---------- 参数解析 ----------

MODE="full"
if [ "$#" -gt 1 ]; then
  echo "[FAIL] 参数过多：仅支持无参或 --generate-snapshot" >&2
  exit 1
elif [ "$#" -eq 1 ]; then
  case "${1}" in
    --generate-snapshot)
      MODE="generate_snapshot"
      ;;
    *)
      echo "[FAIL] 未知参数：${1}（仅支持无参或 --generate-snapshot）" >&2
      exit 1
      ;;
  esac
fi

# ---------- 环境检查 ----------

if command -v docker >/dev/null 2>&1; then
  HAVE_DOCKER=1
else
  HAVE_DOCKER=0
fi

if [ "${HAVE_DOCKER}" -eq 0 ]; then
  echo "[FAIL] 未检测到 docker 命令。"
  exit 1
fi

if docker info >/dev/null 2>&1; then
  :
else
  echo "[FAIL] Docker daemon 未运行或不可访问。"
  exit 1
fi

echo "[PASS] Docker 可用（模式：${MODE}）"

# ---------- 路径 / 常量 ----------

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(git -C "${SCRIPT_DIR}" rev-parse --show-toplevel)"

FORWARD_SQL="${SCRIPT_DIR}/forward.sql"
ROLLBACK_SQL="${SCRIPT_DIR}/rollback.sql"
P10_SQL="${REPO_ROOT}/docs/runbooks/2026-08-24-qmt-nas-p10-cleanup-smoke-rows.sql"
P15_SQL="${REPO_ROOT}/docs/runbooks/2026-08-24-qmt-nas-p15-reset-training-sets.sql"

# 固定历史提交基线（0006 完成态 506f9c80 -> 0007 完成态 9c6069c9，同源锁定 post-0007 全部 5 项对比输入）
PRE_0007_SHA="506f9c80"
POST_0007_SHA="9c6069c9"

PG_IMAGE="postgres:15.12"
CONTAINER_NAME="kline-rehearse-0007-${$}-$(date +%s)"
PG_PASSWORD="rehearse_throwaway_${$}"

for f in "${FORWARD_SQL}" "${ROLLBACK_SQL}" "${P10_SQL}" "${P15_SQL}"; do
  if [ ! -f "${f}" ]; then
    echo "[FAIL] 找不到文件：${f}"
    exit 1
  fi
done

for sha in "${PRE_0007_SHA}" "${POST_0007_SHA}"; do
  if ! git -C "${REPO_ROOT}" cat-file -e "${sha}^{commit}" 2>/dev/null; then
    echo "[FAIL] 仓库中找不到历史基线提交 ${sha}"
    exit 1
  fi
done

PRE_0007_SCHEMA_TEXT="$(git -C "${REPO_ROOT}" show "${PRE_0007_SHA}:backend/sql/schema.sql")"
if printf '%s' "${PRE_0007_SCHEMA_TEXT}" | grep -q "ck_training_sets_file_path_relative" \
   && ! printf '%s' "${PRE_0007_SCHEMA_TEXT}" | grep -q "user_training_sets"; then
  :
else
  echo "[FAIL] 提交 ${PRE_0007_SHA} 的 schema.sql 不符合 0006 基线预期形状"
  exit 1
fi

echo "[PASS] 依赖文件与 0006 基线提交（${PRE_0007_SHA}）校验通过"

TMP_DIR="$(mktemp -d)"

cleanup() {
  local exit_code="${?}"
  echo ""
  echo "===== 清理 ====="
  docker rm -f "${CONTAINER_NAME}" >/dev/null 2>&1 || true
  rm -rf "${TMP_DIR}" 2>/dev/null || true
  if [ "${exit_code}" -eq 0 ]; then
    echo "容器 ${CONTAINER_NAME} 已清理，演练脚本正常结束。"
  else
    echo "容器 ${CONTAINER_NAME} 已清理（脚本以失败退出，exit=${exit_code}）。"
  fi
  exit "${exit_code}"
}
trap cleanup EXIT

# ---------- 辅助函数 ----------

PASS_COUNT=0

pass_msg() {
  PASS_COUNT=$((PASS_COUNT + 1))
  echo "  [PASS] ${1}"
}

fail_msg() {
  echo "  [FAIL] ${1}"
}

assert_eq() {
  local desc="${1}" actual="${2}" expected="${3}"
  if [ "${actual}" != "${expected}" ]; then
    fail_msg "${desc} —— 期望 [${expected}]，实际 [${actual}]"
    exit 1
  fi
  pass_msg "${desc}"
}

pg_query() {
  local db="${1}" sql="${2}"
  docker exec -e PGPASSWORD="${PG_PASSWORD}" "${CONTAINER_NAME}" \
    psql -U postgres -h 127.0.0.1 -d "${db}" -q -tA -c "${sql}"
}

pg_exec() {
  local db="${1}"
  docker exec -i -e PGPASSWORD="${PG_PASSWORD}" "${CONTAINER_NAME}" \
    psql -U postgres -h 127.0.0.1 -d "${db}" -v ON_ERROR_STOP=1
}

pg_run_file() {
  local db="${1}" file_path="${2}" tenant="${3:-}"
  if [ -n "${tenant}" ]; then
    docker exec -i -e PGPASSWORD="${PG_PASSWORD}" -e PGOPTIONS="-c kline.legacy_tenant=${tenant}" "${CONTAINER_NAME}" \
      psql -U postgres -h 127.0.0.1 -d "${db}" -v ON_ERROR_STOP=1 -f - < "${file_path}"
  else
    docker exec -i -e PGPASSWORD="${PG_PASSWORD}" "${CONTAINER_NAME}" \
      psql -U postgres -h 127.0.0.1 -d "${db}" -v ON_ERROR_STOP=1 -f - < "${file_path}"
  fi
}

pg_run_file_capture() {
  local db="${1}" file_path="${2}" tenant="${3:-}"
  if [ -n "${tenant}" ]; then
    docker exec -i -e PGPASSWORD="${PG_PASSWORD}" -e PGOPTIONS="-c kline.legacy_tenant=${tenant}" "${CONTAINER_NAME}" \
      psql -U postgres -h 127.0.0.1 -d "${db}" -v ON_ERROR_STOP=1 -f - < "${file_path}" 2>&1
  else
    docker exec -i -e PGPASSWORD="${PG_PASSWORD}" "${CONTAINER_NAME}" \
      psql -U postgres -h 127.0.0.1 -d "${db}" -v ON_ERROR_STOP=1 -f - < "${file_path}" 2>&1
  fi
}

assert_file_rejects() {
  local desc="${1}" db="${2}" file_path="${3}" expect1="${4}" tenant="${5:-}"
  local out rc
  if [ -n "${tenant}" ]; then
    out=$(docker exec -i -e PGPASSWORD="${PG_PASSWORD}" -e PGOPTIONS="-c kline.legacy_tenant=${tenant}" "${CONTAINER_NAME}" \
            psql -U postgres -h 127.0.0.1 -d "${db}" -v ON_ERROR_STOP=1 -v VERBOSITY=verbose -f - < "${file_path}" 2>&1) && rc=0 || rc="${?}"
  else
    out=$(docker exec -i -e PGPASSWORD="${PG_PASSWORD}" "${CONTAINER_NAME}" \
            psql -U postgres -h 127.0.0.1 -d "${db}" -v ON_ERROR_STOP=1 -v VERBOSITY=verbose -f - < "${file_path}" 2>&1) && rc=0 || rc="${?}"
  fi
  if [ "${rc:-0}" -eq 0 ]; then
    fail_msg "${desc} —— 脚本本应拒绝执行，却成功返回 0"
    exit 1
  fi
  if ! printf '%s' "${out}" | grep -q "${expect1}"; then
    fail_msg "${desc} —— 失败但未包含期望片段 [${expect1}]，实际输出：${out}"
    exit 1
  fi
  pass_msg "${desc}（确被 [${expect1}] 拒绝）"
}

seed_0006_mixed_rows() {
  local db="${1}"
  pg_exec "${db}" >/dev/null <<'SQL'
INSERT INTO public.stocks (code, name)
VALUES ('000001.SZ', '000001.SZ'),
       ('600519.SH', '600519.SH')
ON CONFLICT (code) DO NOTHING;

INSERT INTO public.training_sets
    (stock_code, stock_name, start_datetime, end_datetime, schema_version, file_path, content_hash,
     status, lease_id, lease_expires_at, reserved_at)
VALUES
    ('000001.SZ', '000001.SZ', 1756656000, 1777996799, 2,
     '000001.SZ_1756656000.zip', 'd05c7a27',
     'unsent', NULL, NULL, NULL),
    ('600519.SH', '600519.SH', 1762099200, 1782835199, 2,
     '600519.SH_1762099200.zip', '3ed63584',
     'reserved', '11111111-1111-4111-8111-111111111111'::uuid,
     TIMESTAMPTZ '2026-12-03 10:00:00+00', TIMESTAMPTZ '2026-12-03 09:50:00+00'),
    ('000001.SZ', '000001.SZ', 1762099200, 1782835199, 2,
     '000001.SZ_1762099200.zip', '3b487658',
     'sent', '22222222-2222-4222-8222-222222222222'::uuid,
     TIMESTAMPTZ '2026-12-03 11:00:00+00', TIMESTAMPTZ '2026-12-03 10:50:00+00');
SQL
}

load_catalog_fp_sql() {
  git -C "${REPO_ROOT}" show "${POST_0007_SHA}:backend/qmt_pilot_db.py" | python3 -c '
import ast, sys
src = sys.stdin.read()
tree = ast.parse(src)
for node in tree.body:
    if isinstance(node, ast.Assign):
        for target in node.targets:
            if isinstance(target, ast.Name) and target.id == "_BUSINESS_CATALOG_FINGERPRINT_SQL":
                sys.stdout.write(ast.literal_eval(node.value))
                sys.exit(0)
sys.exit("missing _BUSINESS_CATALOG_FINGERPRINT_SQL")
'
}

load_canonical_catalog_sha() {
  git -C "${REPO_ROOT}" show "${POST_0007_SHA}:backend/qmt_pilot_db.py" | python3 -c '
import ast, sys
src = sys.stdin.read()
tree = ast.parse(src)
for node in tree.body:
    if isinstance(node, ast.Assign):
        for target in node.targets:
            if isinstance(target, ast.Name) and target.id == "CANONICAL_BUSINESS_CATALOG_SHA256":
                print(ast.literal_eval(node.value))
                sys.exit(0)
sys.exit("missing CANONICAL_BUSINESS_CATALOG_SHA256")
'
}

# ---------- 起一次性容器 ----------

echo ""
echo "===== 起一次性 PostgreSQL 容器（${PG_IMAGE}）====="

docker run -d --name "${CONTAINER_NAME}" \
  -e POSTGRES_PASSWORD="${PG_PASSWORD}" \
  "${PG_IMAGE}" >/dev/null

printf "等待数据库就绪"
READY=0
for _ in $(seq 1 60); do
  if docker exec "${CONTAINER_NAME}" pg_isready -U postgres -h 127.0.0.1 >/dev/null 2>&1; then
    READY=1
    break
  fi
  printf "."
  sleep 1
done
echo ""

if [ "${READY}" -eq 0 ]; then
  echo "[FAIL] 容器起来了但 60 秒内数据库没就绪"
  docker logs "${CONTAINER_NAME}" 2>&1 | tail -30
  exit 1
fi

pass_msg "PostgreSQL 容器就绪：$(pg_query postgres 'SHOW server_version;')"

# ---------- 准备 0006 & 0007 历史基线文件 ----------

PRE_0007_SCHEMA="${TMP_DIR}/schema_0006.sql"
PRE_0007_P6B="${TMP_DIR}/p6b_0006.sql"
SCHEMA_SQL="${TMP_DIR}/schema_0007.sql"
P6B_SQL="${TMP_DIR}/p6b_0007.sql"
CATALOG_FIXTURE="${TMP_DIR}/business_catalog_fingerprint_0007.txt"
git -C "${REPO_ROOT}" show "${PRE_0007_SHA}:backend/sql/schema.sql" > "${PRE_0007_SCHEMA}"
git -C "${REPO_ROOT}" show "${PRE_0007_SHA}:docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql" > "${PRE_0007_P6B}"
git -C "${REPO_ROOT}" show "${POST_0007_SHA}:backend/sql/schema.sql" > "${SCHEMA_SQL}"
git -C "${REPO_ROOT}" show "${POST_0007_SHA}:docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql" > "${P6B_SQL}"
git -C "${REPO_ROOT}" show "${POST_0007_SHA}:backend/tests/fixtures/business_catalog_fingerprint.txt" > "${CATALOG_FIXTURE}"

# ---------- 快照生成模式（--generate-snapshot） ----------

if [ "${MODE}" = "generate_snapshot" ]; then
  echo ""
  echo "===== 生成 ${POST_0007_SHA} (5 表) 活目录指纹与完整 P6b 快照定义 ====="

  DB_SNAP="rehearse_0007_snapshot"
  pg_query postgres "CREATE DATABASE ${DB_SNAP} TEMPLATE template0;" >/dev/null
  pg_run_file "${DB_SNAP}" "${SCHEMA_SQL}" >/dev/null

  FP_SQL="$(load_catalog_fp_sql)"
  LIVE_FP="$(pg_query "${DB_SNAP}" "${FP_SQL}")"
  LIVE_SHA="$(printf '%s' "${LIVE_FP}" | shasum -a 256 | cut -d' ' -f1)"
  SCHEMA_MD5="$(md5 -q "${SCHEMA_SQL}" 2>/dev/null || md5sum "${SCHEMA_SQL}" | cut -d' ' -f1)"

  echo ""
  echo "=== SCHEMA_SQL_MD5 ==="
  echo "${SCHEMA_MD5}"
  echo ""
  echo "=== CANONICAL_BUSINESS_CATALOG_SHA256 ==="
  echo "${LIVE_SHA}"
  echo ""
  echo "=== BUSINESS_CATALOG_FINGERPRINT_TEXT_BEGIN ==="
  printf '%s\n' "${LIVE_FP}"
  echo "=== BUSINESS_CATALOG_FINGERPRINT_TEXT_END ==="
  echo ""
  echo "=== P6B_COUNTS ==="
  pg_query "${DB_SNAP}" "
    SELECT 'cols=' || count(*) FROM pg_attribute a
    JOIN pg_class c ON c.oid = a.attrelid
    JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public' AND c.relkind = 'r' AND a.attnum > 0 AND NOT a.attisdropped;
    SELECT 'cons=' || count(*) FROM pg_constraint con
    JOIN pg_class c ON c.oid = con.conrelid
    JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public' AND con.contype IN ('p','f','u','c');
    SELECT 'idxs=' || count(*) FROM pg_indexes WHERE schemaname = 'public';
  "
  echo ""
  echo "=== P6B_WANT_COL ==="
  pg_query "${DB_SNAP}" "
    SELECT format('    (%L, %L, \$p6b\$%s\$p6b\$, \$p6b\$%s\$p6b\$, \$p6b\$%s\$p6b\$),',
                  c.relname, a.attname, format_type(a.atttypid, a.atttypmod),
                  CASE WHEN a.attnotnull THEN 'NOT NULL' ELSE 'NULL' END,
                  COALESCE(pg_get_expr(d.adbin, d.adrelid), ''))
    FROM pg_attribute a
    JOIN pg_class c ON c.oid = a.attrelid
    JOIN pg_namespace n ON n.oid = c.relnamespace
    LEFT JOIN pg_attrdef d ON d.adrelid = a.attrelid AND d.adnum = a.attnum
    WHERE n.nspname = 'public' AND c.relkind = 'r' AND a.attnum > 0 AND NOT a.attisdropped
    ORDER BY c.relname, a.attnum;
  "
  echo ""
  echo "=== P6B_WANT_CON ==="
  pg_query "${DB_SNAP}" "
    SELECT format('    (%L, %L, \$p6b\$%s\$p6b\$),',
                  c.relname, con.conname, pg_get_constraintdef(con.oid))
    FROM pg_constraint con
    JOIN pg_class c ON c.oid = con.conrelid
    JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public' AND con.contype IN ('p','f','u','c')
    ORDER BY c.relname, con.conname;
  "
  echo ""
  echo "=== P6B_WANT_IDX ==="
  pg_query "${DB_SNAP}" "
    SELECT format('    (%L, %L, \$p6b\$%s\$p6b\$),',
                  tablename, indexname, indexdef)
    FROM pg_indexes WHERE schemaname = 'public'
    ORDER BY tablename, indexname;
  "
  exit 0
fi

# ---------- 场景 1：默认 'anonymous_default' 混合状态无损前向迁移 + P6b + 隔离与约束探测 ----------

echo ""
echo "===== 场景 1 · 默认 anonymous_default（0006 混合态 -> 0007/forward.sql -> HEAD P6b -> 隔离与约束探针）====="

DB_S1="rehearse_0007_default"
pg_query postgres "CREATE DATABASE ${DB_S1} TEMPLATE template0;" >/dev/null
pg_run_file "${DB_S1}" "${PRE_0007_SCHEMA}" >/dev/null
seed_0006_mixed_rows "${DB_S1}"

# 非法 kline.legacy_tenant 必须被 fail-closed 拒绝且不建表
assert_file_rejects "非法 kline.legacy_tenant（含非法字符）在 forward.sql 被阻断" \
  "${DB_S1}" "${FORWARD_SQL}" "invalid kline.legacy_tenant" "bad!tenant"
assert_eq "被拒后 public.user_training_sets 尚未创建" \
  "$(pg_query "${DB_S1}" "SELECT COALESCE(to_regclass('public.user_training_sets')::text, '<NULL>');")" \
  "<NULL>"

pg_run_file "${DB_S1}" "${FORWARD_SQL}" >/dev/null
pass_msg "默认 anonymous_default 执行 0007/forward.sql 成功"

# 不带 IF NOT EXISTS：重复跑 forward.sql 必须 fail-closed 报错
assert_file_rejects "重复执行 0007/forward.sql 被 fail-closed 拒绝（无 IF NOT EXISTS）" \
  "${DB_S1}" "${FORWARD_SQL}" "already exists"

P6B_S1_OUT="$(pg_run_file_capture "${DB_S1}" "${P6B_SQL}")"
printf '%s\n' "${P6B_S1_OUT}" | grep -q "P6b GATE PASS: 46 列 + 22 约束" || { fail_msg "场景 1 HEAD P6b 未通过：${P6B_S1_OUT}"; exit 1; }
pass_msg "场景 1 HEAD P6b（81 项）PASS"

assert_eq "0007 稀疏回填仅写入 2 行（reserved/sent，unsent 不落表）" \
  "$(pg_query "${DB_S1}" "SELECT count(*) FROM public.user_training_sets;")" \
  "2"

assert_eq "回填 user_id、status、lease_id 与 leased_at=reserved_at 逐字段精确匹配" \
  "$(pg_query "${DB_S1}" "SELECT string_agg(uts.user_id || '|' || ts.stock_code || '|' || uts.status || '|' || uts.lease_id::text || '|' || (uts.leased_at = ts.reserved_at)::text || '|' || (uts.completed_at IS NULL)::text, ',' ORDER BY uts.training_set_id) FROM public.user_training_sets uts JOIN public.training_sets ts ON ts.id = uts.training_set_id;")" \
  "anonymous_default|600519.SH|reserved|11111111-1111-4111-8111-111111111111|true|true,anonymous_default|000001.SZ|sent|22222222-2222-4222-8222-222222222222|true|true"

# 事务内验证多租户隔离、ON DELETE RESTRICT 与 4 条 CHECK 约束（完成后 ROLLBACK 保持 DB_S1 干净状态）
pg_exec "${DB_S1}" >/dev/null <<'SQL'
BEGIN;

-- user_b 可独立抽取同一 training_set_id（与 anonymous_default 隔离）
INSERT INTO public.user_training_sets
    (user_id, training_set_id, status, lease_id, leased_at, lease_expires_at)
SELECT 'user_b@example.com', id, 'reserved', '33333333-3333-4333-8333-333333333333'::uuid,
       NOW(), NOW() + interval '10 minutes'
  FROM public.training_sets
 WHERE stock_code = '600519.SH' AND start_datetime = 1762099200;

-- 同租户重复抽取同一题被 PK 阻断
DO $$
DECLARE v_state text;
BEGIN
    BEGIN
        INSERT INTO public.user_training_sets
            (user_id, training_set_id, status, lease_id, leased_at, lease_expires_at)
        SELECT 'user_b@example.com', id, 'reserved', gen_random_uuid(), NOW(), NOW() + interval '10 minutes'
          FROM public.training_sets
         WHERE stock_code = '600519.SH' AND start_datetime = 1762099200;
        RAISE EXCEPTION 'UNEXPECTED_PASS_PK';
    EXCEPTION WHEN unique_violation THEN
        GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE;
        IF v_state <> '23505' THEN RAISE EXCEPTION 'BAD_PK_STATE=%', v_state; END IF;
    END;
END $$;

-- ON DELETE RESTRICT 阻断删除已引用公共题库行
DO $$
DECLARE v_state text;
BEGIN
    BEGIN
        DELETE FROM public.training_sets WHERE stock_code = '600519.SH';
        RAISE EXCEPTION 'UNEXPECTED_PASS_FK';
    EXCEPTION WHEN foreign_key_violation THEN
        GET STACKED DIAGNOSTICS v_state = RETURNED_SQLSTATE;
        IF v_state <> '23503' THEN RAISE EXCEPTION 'BAD_FK_STATE=%', v_state; END IF;
    END;
END $$;

-- 4 条 CHECK 约束逐条反例验证
DO $$
DECLARE
    v_ts_id int;
    v_con text;
BEGIN
    SELECT id INTO v_ts_id FROM public.training_sets WHERE status = 'unsent' LIMIT 1;

    BEGIN
        INSERT INTO public.user_training_sets (user_id, training_set_id, status, lease_id, leased_at, lease_expires_at)
        VALUES ('bad user!', v_ts_id, 'reserved', gen_random_uuid(), NOW(), NOW() + interval '10 minutes');
        RAISE EXCEPTION 'UNEXPECTED_PASS_UID';
    EXCEPTION WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_con = CONSTRAINT_NAME;
        IF v_con <> 'ck_user_training_sets_user_id' THEN RAISE EXCEPTION 'BAD_CON=%', v_con; END IF;
    END;

    BEGIN
        INSERT INTO public.user_training_sets (user_id, training_set_id, status, lease_id, leased_at, lease_expires_at)
        VALUES ('user_c', v_ts_id, 'reserved', gen_random_uuid(), NOW(), NOW() - interval '1 minute');
        RAISE EXCEPTION 'UNEXPECTED_PASS_TIME';
    EXCEPTION WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_con = CONSTRAINT_NAME;
        IF v_con <> 'ck_user_training_sets_time_order' THEN RAISE EXCEPTION 'BAD_CON=%', v_con; END IF;
    END;

    BEGIN
        INSERT INTO public.user_training_sets (user_id, training_set_id, status, lease_id, leased_at, lease_expires_at, completed_at)
        VALUES ('user_c', v_ts_id, 'completed', gen_random_uuid(), NOW(), NOW() + interval '10 minutes', NULL);
        RAISE EXCEPTION 'UNEXPECTED_PASS_STATE';
    EXCEPTION WHEN check_violation THEN
        GET STACKED DIAGNOSTICS v_con = CONSTRAINT_NAME;
        IF v_con <> 'ck_user_training_sets_state_invariant' THEN RAISE EXCEPTION 'BAD_CON=%', v_con; END IF;
    END;
END $$;

-- 隔离验证 ck_user_training_sets_status（因字母序 state_invariant 先触发，需同 schema-smoke 剥离 state_invariant 单独测 status）
CREATE TEMP TABLE uts_status_probe (LIKE public.user_training_sets INCLUDING CONSTRAINTS INCLUDING DEFAULTS);
ALTER TABLE uts_status_probe DROP CONSTRAINT ck_user_training_sets_state_invariant;
DO $$
DECLARE v_con text;
BEGIN
    INSERT INTO uts_status_probe (user_id, training_set_id, status, lease_id, leased_at, lease_expires_at)
    VALUES ('user_c', 1, 'unsent', gen_random_uuid(), NOW(), NOW() + interval '10 minutes');
    RAISE EXCEPTION 'UNEXPECTED_PASS_STATUS';
EXCEPTION WHEN check_violation THEN
    GET STACKED DIAGNOSTICS v_con = CONSTRAINT_NAME;
    IF v_con <> 'ck_user_training_sets_status' THEN RAISE EXCEPTION 'BAD_CON_ISOLATED=%', v_con; END IF;
END $$;

ROLLBACK;
SQL
pass_msg "场景 1 多租户隔离查询、PK、FK ON DELETE RESTRICT 与 4 条 CHECK 约束全部实测命中"

# ---------- 场景 2：定制 kline.legacy_tenant='nas_legacy_01' 前向与配对无损回滚 ----------

echo ""
echo "===== 场景 2 · 定制 kline.legacy_tenant='nas_legacy_01'（forward + 错租户拦截 + 配对无损 rollback）====="

DB_S2="rehearse_0007_custom"
pg_query postgres "CREATE DATABASE ${DB_S2} TEMPLATE template0;" >/dev/null
pg_run_file "${DB_S2}" "${PRE_0007_SCHEMA}" >/dev/null
seed_0006_mixed_rows "${DB_S2}"

SNAP_BEFORE_0007="$(pg_query "${DB_S2}" "SELECT string_agg(id || '|' || status || '|' || COALESCE(lease_id::text,'<NULL>') || '|' || COALESCE(to_char(lease_expires_at AT TIME ZONE 'UTC','YYYY-MM-DD HH24:MI:SS'),'<NULL>') || '|' || COALESCE(to_char(reserved_at AT TIME ZONE 'UTC','YYYY-MM-DD HH24:MI:SS'),'<NULL>'), E'\n' ORDER BY id) FROM public.training_sets;")"

pg_run_file "${DB_S2}" "${FORWARD_SQL}" "nas_legacy_01" >/dev/null
pass_msg "定制 kline.legacy_tenant='nas_legacy_01' 执行 0007/forward.sql 成功"

assert_eq "定制租户行 user_id 全为 nas_legacy_01" \
  "$(pg_query "${DB_S2}" "SELECT string_agg(DISTINCT user_id, ',') FROM public.user_training_sets;")" \
  "nas_legacy_01"

# 用默认 anonymous_default 回滚必须 fail-closed 拦截
assert_file_rejects "用错 kline.legacy_tenant（默认 anonymous_default）执行 rollback.sql 被阻断" \
  "${DB_S2}" "${ROLLBACK_SQL}" "user_id <> anonymous_default"

assert_eq "回滚被拒后 user_training_sets 表仍在且 2 行完好" \
  "$(pg_query "${DB_S2}" "SELECT count(*) FROM public.user_training_sets;")" \
  "2"

# 用配对的 nas_legacy_01 回滚并验证 0006 P6b PASS
pg_run_file "${DB_S2}" "${ROLLBACK_SQL}" "nas_legacy_01" >/dev/null
pass_msg "配对 kline.legacy_tenant='nas_legacy_01' 执行 0007/rollback.sql 成功"

assert_eq "rollback 后 public.user_training_sets 已删除" \
  "$(pg_query "${DB_S2}" "SELECT COALESCE(to_regclass('public.user_training_sets')::text, '<NULL>');")" \
  "<NULL>"

SNAP_AFTER_RB_S2="$(pg_query "${DB_S2}" "SELECT string_agg(id || '|' || status || '|' || COALESCE(lease_id::text,'<NULL>') || '|' || COALESCE(to_char(lease_expires_at AT TIME ZONE 'UTC','YYYY-MM-DD HH24:MI:SS'),'<NULL>') || '|' || COALESCE(to_char(reserved_at AT TIME ZONE 'UTC','YYYY-MM-DD HH24:MI:SS'),'<NULL>'), E'\n' ORDER BY id) FROM public.training_sets;")"
assert_eq "配对回滚后 public.training_sets 生命周期 4 列与迁移前逐字节一致" "${SNAP_AFTER_RB_S2}" "${SNAP_BEFORE_0007}"

P6B_S2_OLD_OUT="$(pg_run_file_capture "${DB_S2}" "${PRE_0007_P6B}")"
printf '%s\n' "${P6B_S2_OLD_OUT}" | grep -q "P6b GATE PASS: 38 列 + 16 约束" || { fail_msg "场景 2 回滚后 506f9c80 P6b 未通过：${P6B_S2_OLD_OUT}"; exit 1; }
pass_msg "场景 2 配对回滚后 0006 基线 P6b（63 项）PASS"

# ---------- 场景 3 / 4 / 5：非遗留租户阻断 + completed 阻断 + 清理后安全回滚与二次前向 ----------

echo ""
echo "===== 场景 3 · 非遗留租户行阻断 rollback.sql（破坏前 fail-closed）====="

DB_S345="rehearse_0007_guards"
pg_query postgres "CREATE DATABASE ${DB_S345} TEMPLATE template0;" >/dev/null
pg_run_file "${DB_S345}" "${PRE_0007_SCHEMA}" >/dev/null
seed_0006_mixed_rows "${DB_S345}"
pg_run_file "${DB_S345}" "${FORWARD_SQL}" >/dev/null

# 注入一条非遗留租户行（并在 public.training_sets 里故意模拟 0007 期间可能产生的新租约差异：
# 即在 rollback 前若阻断生效，training_sets 与 user_training_sets 均不得被改动）
pg_exec "${DB_S345}" >/dev/null <<'SQL'
INSERT INTO public.user_training_sets
    (user_id, training_set_id, status, lease_id, leased_at, lease_expires_at)
SELECT 'user_other', id, 'reserved', '44444444-4444-4444-8444-444444444444'::uuid,
       NOW(), NOW() + interval '10 minutes'
  FROM public.training_sets
 WHERE status = 'unsent'
 LIMIT 1;
SQL

SNAP_UTS_S3="$(pg_query "${DB_S345}" "SELECT md5(string_agg(u::text, E'\n' ORDER BY u.user_id, u.training_set_id)) FROM public.user_training_sets u;")"
SNAP_TS_S3="$(pg_query "${DB_S345}" "SELECT md5(string_agg(t::text, E'\n' ORDER BY t.id)) FROM public.training_sets t;")"

assert_file_rejects "存在 user_other 行时 rollback.sql 明确 RAISE EXCEPTION 阻断" \
  "${DB_S345}" "${ROLLBACK_SQL}" "user_id <> anonymous_default"

assert_eq "阻断后 user_training_sets 未被 DROP 且逐字节不变" \
  "$(pg_query "${DB_S345}" "SELECT md5(string_agg(u::text, E'\n' ORDER BY u.user_id, u.training_set_id)) FROM public.user_training_sets u;")" \
  "${SNAP_UTS_S3}"
assert_eq "阻断后 training_sets 未被回写且逐字节不变" \
  "$(pg_query "${DB_S345}" "SELECT md5(string_agg(t::text, E'\n' ORDER BY t.id)) FROM public.training_sets t;")" \
  "${SNAP_TS_S3}"

echo ""
echo "===== 场景 4 · 仅遗留租户下存在 status='completed' 行阻断 rollback.sql ====="

# 清理掉非遗留租户行，再把一条遗留租户行推至 completed
pg_exec "${DB_S345}" >/dev/null <<'SQL'
DELETE FROM public.user_training_sets WHERE user_id = 'user_other';
UPDATE public.user_training_sets
   SET status = 'completed',
       completed_at = TIMESTAMPTZ '2026-12-04 00:00:00+00'
 WHERE user_id = 'anonymous_default'
   AND status = 'reserved';
SQL

SNAP_UTS_S4="$(pg_query "${DB_S345}" "SELECT md5(string_agg(u::text, E'\n' ORDER BY u.user_id, u.training_set_id)) FROM public.user_training_sets u;")"
SNAP_TS_S4="$(pg_query "${DB_S345}" "SELECT md5(string_agg(t::text, E'\n' ORDER BY t.id)) FROM public.training_sets t;")"

assert_file_rejects "仅遗留租户含 status='completed' 行时 rollback.sql 明确 RAISE EXCEPTION 阻断" \
  "${DB_S345}" "${ROLLBACK_SQL}" "status = completed"

assert_eq "completed 阻断后 user_training_sets 未被 DROP 且逐字节不变" \
  "$(pg_query "${DB_S345}" "SELECT md5(string_agg(u::text, E'\n' ORDER BY u.user_id, u.training_set_id)) FROM public.user_training_sets u;")" \
  "${SNAP_UTS_S4}"
assert_eq "completed 阻断后 training_sets 未被回写且逐字节不变" \
  "$(pg_query "${DB_S345}" "SELECT md5(string_agg(t::text, E'\n' ORDER BY t.id)) FROM public.training_sets t;")" \
  "${SNAP_TS_S4}"

echo ""
echo "===== 场景 5 · 清理阻断条件后安全 rollback 回写对齐 + 二次 forward 幂等收口 + 5 表指纹三方对齐 ====="

# 模拟：删除 completed 记录（等同于该过期/已清除租约不在 user_training_sets），保留另一条 sent 记录；
# 同时为原 unsent 行新增一条 reserved 记录，验证 rollback 会把前者同步清回 unsent、把后者写回 training_sets。
pg_exec "${DB_S345}" >/dev/null <<'SQL'
DELETE FROM public.user_training_sets
 WHERE user_id = 'anonymous_default' AND status = 'completed';

INSERT INTO public.user_training_sets
    (user_id, training_set_id, status, lease_id, leased_at, lease_expires_at)
SELECT 'anonymous_default', id, 'reserved', '55555555-5555-4555-8555-555555555555'::uuid,
       TIMESTAMPTZ '2026-12-04 01:00:00+00', TIMESTAMPTZ '2026-12-04 01:10:00+00'
  FROM public.training_sets
 WHERE stock_code = '000001.SZ' AND start_datetime = 1756656000;
SQL

pg_run_file "${DB_S345}" "${ROLLBACK_SQL}" >/dev/null
pass_msg "清理阻断条件后执行 0007/rollback.sql 成功"

assert_eq "rollback 回写将 600519.SH 复位为 unsent、将 1756656000 写回 reserved、保留 1762099200 sent" \
  "$(pg_query "${DB_S345}" "SELECT string_agg(stock_code || ':' || start_datetime || ':' || status || ':' || COALESCE(lease_id::text,'<NULL>'), ',' ORDER BY id) FROM public.training_sets;")" \
  "000001.SZ:1756656000:reserved:55555555-5555-4555-8555-555555555555,600519.SH:1762099200:unsent:<NULL>,000001.SZ:1762099200:sent:22222222-2222-4222-8222-222222222222"

P6B_S5_OLD_OUT="$(pg_run_file_capture "${DB_S345}" "${PRE_0007_P6B}")"
printf '%s\n' "${P6B_S5_OLD_OUT}" | grep -q "P6b GATE PASS: 38 列 + 16 约束" || { fail_msg "场景 5 回滚后 506f9c80 P6b 未通过：${P6B_S5_OLD_OUT}"; exit 1; }
pass_msg "场景 5 回滚后 0006 基线 P6b（63 项）PASS"

# 二次前向迁移收口
pg_run_file "${DB_S345}" "${FORWARD_SQL}" >/dev/null
pass_msg "回滚后二次执行 0007/forward.sql 收口成功"

P6B_S5_NEW_OUT="$(pg_run_file_capture "${DB_S345}" "${P6B_SQL}")"
printf '%s\n' "${P6B_S5_NEW_OUT}" | grep -q "P6b GATE PASS: 46 列 + 22 约束" || { fail_msg "场景 5 二次前向 HEAD P6b 未通过：${P6B_S5_NEW_OUT}"; exit 1; }
pass_msg "场景 5 二次前向 HEAD P6b（81 项）PASS"

assert_eq "二次前向后 user_training_sets 与 training_sets 租约状态精确对齐" \
  "$(pg_query "${DB_S345}" "SELECT string_agg(ts.stock_code || ':' || uts.status || ':' || uts.lease_id::text, ',' ORDER BY ts.id) FROM public.user_training_sets uts JOIN public.training_sets ts ON ts.id = uts.training_set_id;")" \
  "000001.SZ:reserved:55555555-5555-4555-8555-555555555555,000001.SZ:sent:22222222-2222-4222-8222-222222222222"

# ---------- HEAD fresh schema + 5 表活目录指纹三方对齐 ----------

echo ""
echo "===== HEAD fresh schema.sql + HEAD P6b + 5 表活目录指纹三方对齐 ====="

DB_FRESH="rehearse_0007_fresh"
pg_query postgres "CREATE DATABASE ${DB_FRESH} TEMPLATE template0;" >/dev/null
pg_run_file "${DB_FRESH}" "${SCHEMA_SQL}" >/dev/null
pass_msg "用 HEAD schema.sql 建库 ${DB_FRESH} 完成"

P6B_FRESH_OUT="$(pg_run_file_capture "${DB_FRESH}" "${P6B_SQL}")"
printf '%s\n' "${P6B_FRESH_OUT}" | grep -q "P6b GATE PASS: 46 列 + 22 约束" || { fail_msg "db_fresh HEAD P6b 未通过：${P6B_FRESH_OUT}"; exit 1; }
pass_msg "db_fresh HEAD P6b（81 项）PASS"

# 在 fresh 库实测 P15 空库/3行复位与多租户/completed 阻断（复用脚本行为校验）
P15_FRESH_SEED_OK="rehearse_0007_p15_smoke"
pg_query postgres "CREATE DATABASE ${P15_FRESH_SEED_OK} TEMPLATE template0;" >/dev/null
pg_run_file "${P15_FRESH_SEED_OK}" "${SCHEMA_SQL}" >/dev/null
pg_exec "${P15_FRESH_SEED_OK}" >/dev/null <<'SQL'
INSERT INTO public.stocks (code, name)
VALUES ('000001.SZ', '000001.SZ'),
       ('600519.SH', '600519.SH')
ON CONFLICT (code) DO NOTHING;

INSERT INTO public.training_sets
    (stock_code, stock_name, start_datetime, end_datetime, schema_version, file_path, content_hash,
     status, lease_id, lease_expires_at, reserved_at)
VALUES
    ('000001.SZ', '000001.SZ', 1756656000, 1777996799, 2,
     '000001.SZ_1756656000.zip', 'd05c7a27',
     'reserved', '11111111-1111-4111-8111-111111111111'::uuid,
     TIMESTAMPTZ '2026-12-03 10:00:00+00', TIMESTAMPTZ '2026-12-03 09:50:00+00'),
    ('600519.SH', '600519.SH', 1762099200, 1782835199, 2,
     '600519.SH_1762099200.zip', '3ed63584',
     'unsent', NULL, NULL, NULL),
    ('000001.SZ', '000001.SZ', 1762099200, 1782835199, 2,
     '000001.SZ_1762099200.zip', '3b487658',
     'unsent', NULL, NULL, NULL);

INSERT INTO public.user_training_sets
    (user_id, training_set_id, status, lease_id, leased_at, lease_expires_at)
SELECT 'anonymous_default', id, 'reserved', '11111111-1111-4111-8111-111111111111'::uuid,
       NOW(), NOW() + interval '10 minutes'
  FROM public.training_sets
 WHERE stock_code = '000001.SZ' AND start_datetime = 1756656000;
SQL

P15_OK_OUT="$(pg_run_file_capture "${P15_FRESH_SEED_OK}" "${P15_SQL}")"
printf '%s\n' "${P15_OK_OUT}" | grep -q "P15 GATE PASS" || { fail_msg "HEAD P15 烟测未通过：${P15_OK_OUT}"; exit 1; }
assert_eq "HEAD P15 执行后 user_training_sets 清空且 training_sets 全归 unsent" \
  "$(pg_query "${P15_FRESH_SEED_OK}" "SELECT (SELECT count(*) FROM public.user_training_sets) || ':' || (SELECT count(*) FROM public.training_sets WHERE status = 'unsent' AND lease_id IS NULL);")" \
  "0:3"

# search_path 劫持探针：shadow_p15.training_sets 存在同名同七元组行且 search_path=shadow_p15,public 时，
# HEAD P15 必须只复位 public.training_sets / public.user_training_sets，shadow_p15.training_sets 逐字节保持不变
P15_SHADOW_DB="rehearse_0007_p15_shadow"
pg_query postgres "CREATE DATABASE ${P15_SHADOW_DB} TEMPLATE template0;" >/dev/null
pg_run_file "${P15_SHADOW_DB}" "${SCHEMA_SQL}" >/dev/null
pg_exec "${P15_SHADOW_DB}" >/dev/null <<'SQL'
INSERT INTO public.stocks (code, name)
VALUES ('000001.SZ', '000001.SZ'),
       ('600519.SH', '600519.SH')
ON CONFLICT (code) DO NOTHING;

INSERT INTO public.training_sets
    (stock_code, stock_name, start_datetime, end_datetime, schema_version, file_path, content_hash,
     status, lease_id, lease_expires_at, reserved_at)
VALUES
    ('000001.SZ', '000001.SZ', 1756656000, 1777996799, 2,
     '000001.SZ_1756656000.zip', 'd05c7a27',
     'reserved', '11111111-1111-4111-8111-111111111111'::uuid,
     TIMESTAMPTZ '2026-12-03 10:00:00+00', TIMESTAMPTZ '2026-12-03 09:50:00+00'),
    ('600519.SH', '600519.SH', 1762099200, 1782835199, 2,
     '600519.SH_1762099200.zip', '3ed63584',
     'sent', '22222222-2222-4222-8222-222222222222'::uuid,
     TIMESTAMPTZ '2026-12-03 11:00:00+00', TIMESTAMPTZ '2026-12-03 10:50:00+00'),
    ('000001.SZ', '000001.SZ', 1762099200, 1782835199, 2,
     '000001.SZ_1762099200.zip', '3b487658',
     'unsent', NULL, NULL, NULL);

INSERT INTO public.user_training_sets
    (user_id, training_set_id, status, lease_id, leased_at, lease_expires_at)
SELECT 'anonymous_default', id, status, lease_id, reserved_at, lease_expires_at
  FROM public.training_sets
 WHERE status IN ('reserved', 'sent');

CREATE SCHEMA shadow_p15;
CREATE TABLE shadow_p15.training_sets (LIKE public.training_sets INCLUDING CONSTRAINTS);
INSERT INTO shadow_p15.training_sets
    (id, stock_code, stock_name, start_datetime, end_datetime, schema_version, file_path, content_hash,
     status, lease_id, lease_expires_at, reserved_at)
VALUES
    (901, '000001.SZ', '000001.SZ', 1756656000, 1777996799, 2,
     '000001.SZ_1756656000.zip', 'd05c7a27',
     'reserved', '99999999-9999-4999-8999-999999999999'::uuid,
     TIMESTAMPTZ '2026-12-03 10:00:00+00', TIMESTAMPTZ '2026-12-03 09:50:00+00'),
    (902, '600519.SH', '600519.SH', 1762099200, 1782835199, 2,
     '600519.SH_1762099200.zip', '3ed63584',
     'reserved', 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'::uuid,
     TIMESTAMPTZ '2026-12-03 10:00:00+00', TIMESTAMPTZ '2026-12-03 09:50:00+00'),
    (903, '000001.SZ', '000001.SZ', 1762099200, 1782835199, 2,
     '000001.SZ_1762099200.zip', '3b487658',
     'reserved', 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'::uuid,
     TIMESTAMPTZ '2026-12-03 10:00:00+00', TIMESTAMPTZ '2026-12-03 09:50:00+00');
SQL

SNAP_SHADOW_0007_BEFORE="$(pg_query "${P15_SHADOW_DB}" "SELECT md5(string_agg(s::text, E'\n' ORDER BY s.id)) FROM shadow_p15.training_sets s;")"
P15_SHADOW_0007_OUT="$(docker exec -i -e PGPASSWORD="${PG_PASSWORD}" -e PGOPTIONS="-c search_path=shadow_p15,public" "${CONTAINER_NAME}" psql -U postgres -h 127.0.0.1 -d "${P15_SHADOW_DB}" -v ON_ERROR_STOP=1 -f - < "${P15_SQL}" 2>&1)"
printf '%s\n' "${P15_SHADOW_0007_OUT}" | grep -q "P15 GATE PASS" || { fail_msg "0007 shadow_p15 search_path 探针 P15 未通过：${P15_SHADOW_0007_OUT}"; exit 1; }
assert_eq "0007 shadow_p15 search_path=shadow_p15,public 探针后 shadow_p15.training_sets 逐字节未受影响" \
  "$(pg_query "${P15_SHADOW_DB}" "SELECT md5(string_agg(s::text, E'\n' ORDER BY s.id)) FROM shadow_p15.training_sets s;")" \
  "${SNAP_SHADOW_0007_BEFORE}"
assert_eq "0007 shadow_p15 探针中 public.user_training_sets 已清空且 public.training_sets 全部归 unsent" \
  "$(pg_query "${P15_SHADOW_DB}" "SELECT (SELECT count(*) FROM public.user_training_sets) || ':' || (SELECT count(*) FROM public.training_sets WHERE status = 'unsent' AND lease_id IS NULL AND lease_expires_at IS NULL AND reserved_at IS NULL);")" \
  "0:3"

# ---------- P10 烟测清理与 fail-closed 子表保护（fresh 0007 库） ----------

echo ""
echo "===== P10 · 烟测清理（含 user_training_sets reserved/sent 子表行）、幂等重跑与混合非烟测行阻断 ====="

P10_DB="rehearse_0007_p10_smoke"
pg_query postgres "CREATE DATABASE ${P10_DB} TEMPLATE template0;" >/dev/null
pg_run_file "${P10_DB}" "${SCHEMA_SQL}" >/dev/null
pg_exec "${P10_DB}" >/dev/null <<'SQL'
INSERT INTO public.training_sets
    (stock_code, stock_name, start_datetime, end_datetime, schema_version, file_path, content_hash)
VALUES
    ('SMOKE-A', 'SMOKE-A', 0, 0, 1, 'none-a.zip', 'deadbeef'),
    ('SMOKE-B', 'SMOKE-B', 0, 0, 1, 'none-b.zip', 'deadbeef');

INSERT INTO public.user_training_sets
    (user_id, training_set_id, status, lease_id, leased_at, lease_expires_at)
SELECT 'anonymous_default', id,
       CASE WHEN stock_code = 'SMOKE-A' THEN 'reserved' ELSE 'sent' END,
       gen_random_uuid(), NOW(), NOW() + interval '10 minutes'
  FROM public.training_sets
 WHERE stock_code IN ('SMOKE-A', 'SMOKE-B');
SQL

P10_OK_OUT="$(pg_run_file_capture "${P10_DB}" "${P10_SQL}")"
printf '%s\n' "${P10_OK_OUT}" | grep -q "P10 GATE PASS" || { fail_msg "fresh 0007 P10 烟测清理未通过：${P10_OK_OUT}"; exit 1; }
assert_eq "fresh 0007 P10 清理后 public.training_sets 与 public.user_training_sets 均已清空" \
  "$(pg_query "${P10_DB}" "SELECT (SELECT count(*) FROM public.training_sets) || ':' || (SELECT count(*) FROM public.user_training_sets);")" \
  "0:0"

P10_IDEMP_OUT="$(pg_run_file_capture "${P10_DB}" "${P10_SQL}")"
printf '%s\n' "${P10_IDEMP_OUT}" | grep -q "P10 GATE PASS（幂等）" || { fail_msg "fresh 0007 P10 幂等重跑未通过：${P10_IDEMP_OUT}"; exit 1; }
assert_eq "P10 幂等重跑后两表仍为 0:0" \
  "$(pg_query "${P10_DB}" "SELECT (SELECT count(*) FROM public.training_sets) || ':' || (SELECT count(*) FROM public.user_training_sets);")" \
  "0:0"

pg_exec "${P10_DB}" >/dev/null <<'SQL'
INSERT INTO public.training_sets
    (stock_code, stock_name, start_datetime, end_datetime, schema_version, file_path, content_hash)
VALUES
    ('SMOKE-A', 'SMOKE-A', 0, 0, 1, 'none-a.zip', 'deadbeef'),
    ('000001.SZ', '000001.SZ', 1756656000, 1777996799, 2, '000001.SZ_1756656000.zip', 'd05c7a27');

INSERT INTO public.user_training_sets
    (user_id, training_set_id, status, lease_id, leased_at, lease_expires_at)
SELECT 'anonymous_default', id, 'reserved', gen_random_uuid(), NOW(), NOW() + interval '10 minutes'
  FROM public.training_sets;
SQL

SNAP_P10_TS_BEFORE="$(pg_query "${P10_DB}" "SELECT md5(string_agg(t::text, E'\n' ORDER BY t.id)) FROM public.training_sets t;")"
SNAP_P10_UTS_BEFORE="$(pg_query "${P10_DB}" "SELECT md5(string_agg(u::text, E'\n' ORDER BY u.user_id, u.training_set_id)) FROM public.user_training_sets u;")"

assert_file_rejects "混入非烟测行与子表行时 P10 fail-closed 阻断" \
  "${P10_DB}" "${P10_SQL}" "P10 GATE FAIL"

assert_eq "P10 阻断后 public.training_sets 逐字节未动" \
  "$(pg_query "${P10_DB}" "SELECT md5(string_agg(t::text, E'\n' ORDER BY t.id)) FROM public.training_sets t;")" \
  "${SNAP_P10_TS_BEFORE}"
assert_eq "P10 阻断后 public.user_training_sets 逐字节未动" \
  "$(pg_query "${P10_DB}" "SELECT md5(string_agg(u::text, E'\n' ORDER BY u.user_id, u.training_set_id)) FROM public.user_training_sets u;")" \
  "${SNAP_P10_UTS_BEFORE}"

FP_SQL="$(load_catalog_fp_sql)"
FRESH_FP="$(pg_query "${DB_FRESH}" "${FP_SQL}")"
MIG_FP="$(pg_query "${DB_S345}" "${FP_SQL}")"

assert_eq "db_fresh 与 db_migrated（回滚再前向后）5 表活目录指纹逐字节一致" "${FRESH_FP}" "${MIG_FP}"

if printf '%s' "${FRESH_FP}" | grep -q "user_training_sets@" && printf '%s' "${FRESH_FP}" | grep -q "ck_user_training_sets_state_invariant"; then
  pass_msg "5 表活目录指纹已覆盖 user_training_sets 表及其约束/索引"
else
  fail_msg "活目录指纹缺少 user_training_sets 相关记录"
  exit 1
fi

FRESH_SHA="$(printf '%s' "${FRESH_FP}" | shasum -a 256 | cut -d' ' -f1)"
FIXTURE_SHA="$(shasum -a 256 "${CATALOG_FIXTURE}" | cut -d' ' -f1)"
CONST_SHA="$(load_canonical_catalog_sha)"

if printf '%s' "${FRESH_FP}" | diff -u "${CATALOG_FIXTURE}" - > "${TMP_DIR}/fp.diff" 2>&1; then
  pass_msg "活库 5 表指纹 ↔ business_catalog_fingerprint.txt 逐字节相等"
else
  fail_msg "活库 5 表指纹与 business_catalog_fingerprint.txt 不一致（请用 --generate-snapshot 更新）："
  cat "${TMP_DIR}/fp.diff"
  exit 1
fi

assert_eq "CANONICAL_BUSINESS_CATALOG_SHA256 ↔ 活库指纹 sha256 相等" "${CONST_SHA}" "${FRESH_SHA}"
assert_eq "固件 sha256 ↔ 常量相等" "${FIXTURE_SHA}" "${CONST_SHA}"

echo ""
echo "===== 结果 ====="
echo "[PASS] 全部断言通过（模式：${MODE}），共 ${PASS_COUNT} 条。"
