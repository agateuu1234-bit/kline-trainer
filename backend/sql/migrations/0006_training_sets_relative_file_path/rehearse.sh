#!/usr/bin/env bash
# rehearse.sh —— migration 0006_training_sets_relative_file_path 真库演练与快照工具
#
# 用法：
#   ./rehearse.sh --stage1             Stage 1 演练（schema.sql / p6b 尚在 0005 基线阶段）
#   ./rehearse.sh                      Stage 2 全量演练（含新版 schema.sql / p6b / p11 / 三方指纹）
#   ./rehearse.sh --generate-snapshot  Stage 2 辅助：从当前 schema.sql 建库导出活目录指纹与 P6b 定义

set -euo pipefail

# ---------- 参数解析 ----------

MODE="full"
if [ "$#" -gt 1 ]; then
  echo "[FAIL] 参数过多：仅支持无参、--stage1 或 --generate-snapshot" >&2
  exit 1
elif [ "$#" -eq 1 ]; then
  case "${1}" in
    --stage1)
      MODE="stage1"
      ;;
    --generate-snapshot)
      MODE="generate_snapshot"
      ;;
    *)
      echo "[FAIL] 未知参数：${1}（仅支持无参、--stage1 或 --generate-snapshot）" >&2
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
  echo "本脚本需要 Docker 来起一次性 PostgreSQL 容器演练迁移，请先安装 Docker Desktop（或等效工具）再重跑。"
  exit 1
fi

if docker info >/dev/null 2>&1; then
  :
else
  echo "[FAIL] 检测到 docker 命令，但 Docker daemon 未运行或不可访问。"
  echo "请先启动 Docker Desktop（或对应服务），再重跑本脚本。"
  exit 1
fi

echo "[PASS] Docker 可用（模式：${MODE}）"

# ---------- 路径 / 常量 ----------

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(git -C "${SCRIPT_DIR}" rev-parse --show-toplevel)"

FORWARD_0005_SQL="${REPO_ROOT}/backend/sql/migrations/0005_schema_version_fail_closed/forward.sql"
FORWARD_SQL="${SCRIPT_DIR}/forward.sql"
ROLLBACK_SQL="${SCRIPT_DIR}/rollback.sql"
TRIAGE_SQL="${SCRIPT_DIR}/triage.sql"
P11C_SQL="${REPO_ROOT}/docs/runbooks/2026-12-02-qmt-nas-p11c-relativize-file-path.sql"
P11C_ROLLBACK_SQL="${REPO_ROOT}/docs/runbooks/2026-12-02-qmt-nas-p11c-rollback-file-path.sql"
P11_SQL="${REPO_ROOT}/docs/runbooks/2026-08-24-qmt-nas-p11-insert-training-sets.sql"
P15_SQL="${REPO_ROOT}/docs/runbooks/2026-08-24-qmt-nas-p15-reset-training-sets.sql"
P6B_SQL="${REPO_ROOT}/docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql"
SCHEMA_SQL="${REPO_ROOT}/backend/sql/schema.sql"
CATALOG_FIXTURE="${REPO_ROOT}/backend/tests/fixtures/business_catalog_fingerprint.txt"

# 固定历史提交基线（绝不动态算 merge-base）：
# - POST_0006_SHA：0006 完成态基线（origin/main@506f9c80，4 表 / 63 项 P6b）
# - PRE_MIGRATION_SHA：0005 之后的基线（无 DEFAULT 1、无 ck_training_sets_file_path_relative、62 项 P6b）
# - PRE_0005_SHA：0004 之后、0005 之前的基线（带 DEFAULT 1）
POST_0006_SHA="506f9c80"
PRE_MIGRATION_SHA="b9ceb359"
PRE_0005_SHA="6760955"

PG_IMAGE="postgres:15.12"
CONTAINER_NAME="kline-rehearse-0006-${$}-$(date +%s)"
PG_PASSWORD="rehearse_throwaway_${$}"

for f in \
  "${FORWARD_0005_SQL}" \
  "${FORWARD_SQL}" \
  "${ROLLBACK_SQL}" \
  "${TRIAGE_SQL}" \
  "${P11C_SQL}" \
  "${P11C_ROLLBACK_SQL}" \
  "${P11_SQL}" \
  "${P15_SQL}" \
  "${P6B_SQL}" \
  "${SCHEMA_SQL}" \
  "${CATALOG_FIXTURE}"
do
  if [ -f "${f}" ]; then
    :
  else
    echo "[FAIL] 找不到文件：${f}"
    exit 1
  fi
done

for sha in "${POST_0006_SHA}" "${PRE_MIGRATION_SHA}" "${PRE_0005_SHA}"; do
  if git -C "${REPO_ROOT}" cat-file -e "${sha}^{commit}" 2>/dev/null; then
    :
  else
    echo "[FAIL] 仓库中找不到历史基线提交 ${sha}（请确认完整历史已拉取，勿用浅克隆）"
    exit 1
  fi
done

POST_0006_SCHEMA_TEXT="$(git -C "${REPO_ROOT}" show "${POST_0006_SHA}:backend/sql/schema.sql")"
if printf '%s' "${POST_0006_SCHEMA_TEXT}" | grep -q "ck_training_sets_file_path_relative" \
   && ! printf '%s' "${POST_0006_SCHEMA_TEXT}" | grep -q "user_training_sets"; then
  :
else
  echo "[FAIL] 提交 ${POST_0006_SHA} 的 schema.sql 不符合 0006 完成态 4 表预期形状"
  exit 1
fi

# 形状防呆：确保两个历史基线提交真的处于期望形态（防自证空转）
if git -C "${REPO_ROOT}" show "${PRE_0005_SHA}:backend/sql/schema.sql" \
     | grep -q "schema_version INTEGER NOT NULL DEFAULT 1"; then
  :
else
  echo "[FAIL] 提交 ${PRE_0005_SHA} 的 schema.sql 缺少 schema_version INTEGER NOT NULL DEFAULT 1"
  exit 1
fi

PRE_MIG_SCHEMA_TEXT="$(git -C "${REPO_ROOT}" show "${PRE_MIGRATION_SHA}:backend/sql/schema.sql")"
if printf '%s' "${PRE_MIG_SCHEMA_TEXT}" | grep -q "schema_version INTEGER NOT NULL," \
   && ! printf '%s' "${PRE_MIG_SCHEMA_TEXT}" | grep -q "DEFAULT 1" \
   && ! printf '%s' "${PRE_MIG_SCHEMA_TEXT}" | grep -q "ck_training_sets_file_path_relative"; then
  :
else
  echo "[FAIL] 提交 ${PRE_MIGRATION_SHA} 的 schema.sql 不符合 0005 基线预期形状"
  exit 1
fi

if git -C "${REPO_ROOT}" cat-file -e "${PRE_MIGRATION_SHA}:docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql" 2>/dev/null; then
  :
else
  echo "[FAIL] 提交 ${PRE_MIGRATION_SHA} 缺少 0005 版 P6b 闸门脚本"
  exit 1
fi

echo "[PASS] 依赖文件与历史基线提交（${PRE_0005_SHA} / ${PRE_MIGRATION_SHA} / ${POST_0006_SHA}）形状校验通过"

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
  local db="${1}" file_path="${2}"
  docker exec -i -e PGPASSWORD="${PG_PASSWORD}" "${CONTAINER_NAME}" \
    psql -U postgres -h 127.0.0.1 -d "${db}" -v ON_ERROR_STOP=1 -f - < "${file_path}"
}

pg_run_file_capture() {
  local db="${1}" file_path="${2}"
  docker exec -i -e PGPASSWORD="${PG_PASSWORD}" "${CONTAINER_NAME}" \
    psql -U postgres -h 127.0.0.1 -d "${db}" -v ON_ERROR_STOP=1 -f - < "${file_path}" 2>&1
}

assert_file_rejects() {
  local desc="${1}" db="${2}" file_path="${3}" expect1="${4}" expect2="${5:-}"
  local out rc
  out=$(docker exec -i -e PGPASSWORD="${PG_PASSWORD}" "${CONTAINER_NAME}" \
          psql -U postgres -h 127.0.0.1 -d "${db}" -v ON_ERROR_STOP=1 -v VERBOSITY=verbose -f - < "${file_path}" 2>&1) && rc=0 || rc="${?}"
  if [ "${rc:-0}" -eq 0 ]; then
    fail_msg "${desc} —— 脚本本应拒绝执行，却成功返回 0"
    exit 1
  fi
  if ! printf '%s' "${out}" | grep -q "${expect1}"; then
    fail_msg "${desc} —— 失败但未包含期望片段 [${expect1}]，实际输出：${out}"
    exit 1
  fi
  if [ -n "${expect2}" ] && ! printf '%s' "${out}" | grep -q "${expect2}"; then
    fail_msg "${desc} —— 失败但未包含期望片段 [${expect2}]，实际输出：${out}"
    exit 1
  fi
  pass_msg "${desc}（确被 [${expect1}${expect2:+ + ${expect2}}] 拒绝）"
}

run_triage() {
  local db="${1}"
  local out line_count
  out="$(docker exec -i -e PGPASSWORD="${PG_PASSWORD}" "${CONTAINER_NAME}" \
    psql -U postgres -h 127.0.0.1 -d "${db}" -v ON_ERROR_STOP=1 -q -tA -F '|' -f - < "${TRIAGE_SQL}")"
  line_count="$(printf '%s\n' "${out}" | grep -c . || true)"
  if [ "${line_count}" -ne 1 ]; then
    fail_msg "triage.sql 在 ${db} 上应精确输出 1 行，实际 ${line_count} 行：${out}"
    exit 1
  fi
  printf '%s' "${out}"
}

assert_triage_state() {
  local desc="${1}" db="${2}" want_state="${3}"
  local want_total="${4:-}" want_new_extra="${5:-}" want_new_missing="${6:-}" want_con_any="${7:-}" want_con_valid="${8:-}"
  local line n_total new_extra new_missing con_any con_valid state
  line="$(run_triage "${db}")"
  IFS='|' read -r n_total _ _ new_extra new_missing con_any con_valid _ state <<<"${line}"
  if [ "${state}" != "${want_state}" ]; then
    fail_msg "${desc} —— 分诊 state 期望 [${want_state}]，实际 [${state}]（完整行：${line}）"
    exit 1
  fi
  if [ -n "${want_total}" ] && [ "${n_total}" != "${want_total}" ]; then
    fail_msg "${desc} —— n_total 期望 [${want_total}]，实际 [${n_total}]（完整行：${line}）"
    exit 1
  fi
  if [ -n "${want_new_extra}" ] && [ "${new_extra}" != "${want_new_extra}" ]; then
    fail_msg "${desc} —— new_extra 期望 [${want_new_extra}]，实际 [${new_extra}]（完整行：${line}）"
    exit 1
  fi
  if [ -n "${want_new_missing}" ] && [ "${new_missing}" != "${want_new_missing}" ]; then
    fail_msg "${desc} —— new_missing 期望 [${want_new_missing}]，实际 [${new_missing}]（完整行：${line}）"
    exit 1
  fi
  if [ -n "${want_con_any}" ] && [ "${con_any}" != "${want_con_any}" ]; then
    fail_msg "${desc} —— con_any 期望 [${want_con_any}]，实际 [${con_any}]（完整行：${line}）"
    exit 1
  fi
  if [ -n "${want_con_valid}" ] && [ "${con_valid}" != "${want_con_valid}" ]; then
    fail_msg "${desc} —— con_valid 期望 [${want_con_valid}]，实际 [${con_valid}]（完整行：${line}）"
    exit 1
  fi
  pass_msg "${desc}（triage.sql => ${line}）"
}

seed_v2_container_unsent_rows() {
  local db="${1}"
  pg_exec "${db}" >/dev/null <<'SQL'
INSERT INTO stocks (code, name)
VALUES ('000001.SZ', '000001.SZ'),
       ('600519.SH', '600519.SH')
ON CONFLICT (code) DO NOTHING;

INSERT INTO training_sets
    (stock_code, stock_name, start_datetime, end_datetime, schema_version, file_path, content_hash,
     status, lease_id, lease_expires_at, reserved_at)
VALUES
    ('000001.SZ', '000001.SZ', 1756656000, 1777996799, 2,
     '/data/training-sets/000001.SZ_1756656000.zip', 'd05c7a27',
     'unsent', NULL, NULL, NULL),
    ('600519.SH', '600519.SH', 1762099200, 1782835199, 2,
     '/data/training-sets/600519.SH_1762099200.zip', '3ed63584',
     'unsent', NULL, NULL, NULL),
    ('000001.SZ', '000001.SZ', 1762099200, 1782835199, 2,
     '/data/training-sets/000001.SZ_1762099200.zip', '3b487658',
     'unsent', NULL, NULL, NULL);
SQL
}

seed_v2_relative_unsent_rows() {
  local db="${1}"
  pg_exec "${db}" >/dev/null <<'SQL'
INSERT INTO stocks (code, name)
VALUES ('000001.SZ', '000001.SZ'),
       ('600519.SH', '600519.SH')
ON CONFLICT (code) DO NOTHING;

INSERT INTO training_sets
    (stock_code, stock_name, start_datetime, end_datetime, schema_version, file_path, content_hash,
     status, lease_id, lease_expires_at, reserved_at)
VALUES
    ('000001.SZ', '000001.SZ', 1756656000, 1777996799, 2,
     '000001.SZ_1756656000.zip', 'd05c7a27',
     'unsent', NULL, NULL, NULL),
    ('600519.SH', '600519.SH', 1762099200, 1782835199, 2,
     '600519.SH_1762099200.zip', '3ed63584',
     'unsent', NULL, NULL, NULL),
    ('000001.SZ', '000001.SZ', 1762099200, 1782835199, 2,
     '000001.SZ_1762099200.zip', '3b487658',
     'unsent', NULL, NULL, NULL);
SQL
}

load_post0006_catalog_fp_sql() {
  python3 - "${POST_0006_PILOT_DB}" <<'PYEOF'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("qmt_pilot_db_0006", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
sys.stdout.write(mod._BUSINESS_CATALOG_FINGERPRINT_SQL)
PYEOF
}

load_post0006_canonical_catalog_sha() {
  python3 - "${POST_0006_PILOT_DB}" <<'PYEOF'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("qmt_pilot_db_0006", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)
print(mod.CANONICAL_BUSINESS_CATALOG_SHA256)
PYEOF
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

# ---------- 快照生成模式（--generate-snapshot） ----------

if [ "${MODE}" = "generate_snapshot" ]; then
  echo ""
  echo "===== 生成 Stage 2 活目录指纹与完整 P6b 快照定义 ====="

  DB_SNAP="rehearse_0006_snapshot"
  pg_query postgres "CREATE DATABASE ${DB_SNAP} TEMPLATE template0;" >/dev/null
  pg_run_file "${DB_SNAP}" "${SCHEMA_SQL}" >/dev/null

  FP_SQL="$(python3 - "${REPO_ROOT}" <<'PYEOF'
import sys, pathlib
sys.path.insert(0, str(pathlib.Path(sys.argv[1]) / "backend"))
from qmt_pilot_db import _BUSINESS_CATALOG_FINGERPRINT_SQL
sys.stdout.write(_BUSINESS_CATALOG_FINGERPRINT_SQL)
PYEOF
)"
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

# ---------- 准备历史提交文件 ----------

PRE_0005_SCHEMA="${TMP_DIR}/schema_pre_0005.sql"
PRE_MIG_SCHEMA="${TMP_DIR}/schema_0005.sql"
PRE_MIG_P6B="${TMP_DIR}/p6b_0005.sql"
POST_0006_SCHEMA="${TMP_DIR}/schema_0006.sql"
POST_0006_P6B="${TMP_DIR}/p6b_0006.sql"
POST_0006_FIXTURE="${TMP_DIR}/business_catalog_fingerprint_0006.txt"
POST_0006_PILOT_DB="${TMP_DIR}/qmt_pilot_db_0006.py"
git -C "${REPO_ROOT}" show "${PRE_0005_SHA}:backend/sql/schema.sql" > "${PRE_0005_SCHEMA}"
git -C "${REPO_ROOT}" show "${PRE_MIGRATION_SHA}:backend/sql/schema.sql" > "${PRE_MIG_SCHEMA}"
git -C "${REPO_ROOT}" show "${PRE_MIGRATION_SHA}:docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql" > "${PRE_MIG_P6B}"
git -C "${REPO_ROOT}" show "${POST_0006_SHA}:backend/sql/schema.sql" > "${POST_0006_SCHEMA}"
git -C "${REPO_ROOT}" show "${POST_0006_SHA}:docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql" > "${POST_0006_P6B}"
git -C "${REPO_ROOT}" show "${POST_0006_SHA}:backend/tests/fixtures/business_catalog_fingerprint.txt" > "${POST_0006_FIXTURE}"
git -C "${REPO_ROOT}" show "${POST_0006_SHA}:backend/qmt_pilot_db.py" > "${POST_0006_PILOT_DB}"

# ---------- 场景 1：db_pre0005（S-PRE0005 -> S0 -> S1 -> S2） ----------

echo ""
echo "===== 场景 1 · db_pre0005（S-PRE0005 → S0 → S1 → S2 正向升级）====="

DB_PRE0005="rehearse_0006_pre0005"
pg_query postgres "CREATE DATABASE ${DB_PRE0005} TEMPLATE template0;" >/dev/null
pg_run_file "${DB_PRE0005}" "${PRE_0005_SCHEMA}" >/dev/null
seed_v2_container_unsent_rows "${DB_PRE0005}"

assert_triage_state "db_pre0005 初始态准确判为 S-PRE0005" "${DB_PRE0005}" "S-PRE0005" "3" "3" "3" "0" "0"

pg_run_file "${DB_PRE0005}" "${FORWARD_0005_SQL}" >/dev/null
pass_msg "db_pre0005 执行 0005/forward.sql 成功"
assert_triage_state "0005 后推进为 S0" "${DB_PRE0005}" "S0" "3" "3" "3" "0" "0"

P11C_PRE_OUT="$(pg_run_file_capture "${DB_PRE0005}" "${P11C_SQL}")"
printf '%s\n' "${P11C_PRE_OUT}" | grep -q "P11C GATE PASS" || { fail_msg "db_pre0005 p11c 未打印 PASS：${P11C_PRE_OUT}"; exit 1; }
pass_msg "db_pre0005 执行 p11c 成功"
assert_triage_state "p11c 后推进为 S1" "${DB_PRE0005}" "S1" "3" "0" "0" "0" "0"

pg_run_file "${DB_PRE0005}" "${FORWARD_SQL}" >/dev/null
pass_msg "db_pre0005 执行 0006/forward.sql 成功"
assert_triage_state "0006 后推进为 S2" "${DB_PRE0005}" "S2" "3" "0" "0" "1" "1"

# ---------- 场景 2：db_migrated（0005 基线 + 混合生命周期 + S1 断点恢复 + 早于 p15 回滚 + 重前向 + 真实 p15） ----------

echo ""
echo "===== 场景 2 · db_migrated（S0 → fail-closed → p11c → S1 断点 → S2 → 回滚 → 重前向 → p15）====="

DB_MIG="rehearse_0006_migrated"
pg_query postgres "CREATE DATABASE ${DB_MIG} TEMPLATE template0;" >/dev/null
pg_run_file "${DB_MIG}" "${PRE_MIG_SCHEMA}" >/dev/null

pg_exec "${DB_MIG}" >/dev/null <<'SQL'
INSERT INTO stocks (code, name)
VALUES ('000001.SZ', '000001.SZ'),
       ('600519.SH', '600519.SH')
ON CONFLICT (code) DO NOTHING;

INSERT INTO training_sets
    (stock_code, stock_name, start_datetime, end_datetime, schema_version, file_path, content_hash,
     status, lease_id, lease_expires_at, reserved_at)
VALUES
    ('000001.SZ', '000001.SZ', 1756656000, 1777996799, 2,
     '/data/training-sets/000001.SZ_1756656000.zip', 'd05c7a27',
     'unsent', NULL, NULL, NULL),
    ('600519.SH', '600519.SH', 1762099200, 1782835199, 2,
     '/data/training-sets/600519.SH_1762099200.zip', '3ed63584',
     'reserved', '11111111-1111-4111-8111-111111111111'::uuid,
     TIMESTAMPTZ '2026-12-03 10:00:00+00', TIMESTAMPTZ '2026-12-03 09:50:00+00'),
    ('000001.SZ', '000001.SZ', 1762099200, 1782835199, 2,
     '/data/training-sets/000001.SZ_1762099200.zip', '3b487658',
     'sent', '22222222-2222-4222-8222-222222222222'::uuid,
     TIMESTAMPTZ '2026-12-03 11:00:00+00', TIMESTAMPTZ '2026-12-03 10:50:00+00');
SQL

assert_eq "db_migrated 覆盖全部三种生命周期态（unsent / reserved / sent）" \
  "$(pg_query "${DB_MIG}" "SELECT string_agg(DISTINCT status, ',' ORDER BY status) FROM public.training_sets;")" \
  "reserved,sent,unsent"

SNAP_LIFECYCLE="$(pg_query "${DB_MIG}" "SELECT string_agg(id || '|' || status || '|' || COALESCE(lease_id::text,'<NULL>') || '|' || COALESCE(to_char(lease_expires_at AT TIME ZONE 'UTC','YYYY-MM-DD HH24:MI:SS'),'<NULL>') || '|' || COALESCE(to_char(reserved_at AT TIME ZONE 'UTC','YYYY-MM-DD HH24:MI:SS'),'<NULL>'), E'\n' ORDER BY id) FROM public.training_sets;")"

assert_triage_state "db_migrated 迁移前准确判为 S0" "${DB_MIG}" "S0" "3" "3" "3" "0" "0"

# 未跑 p11c 直跑 0006/forward.sql 必报 23514 + ck_training_sets_file_path_relative
assert_file_rejects "未跑 p11c 直跑 0006/forward.sql fail-closed 拒绝" \
  "${DB_MIG}" "${FORWARD_SQL}" "23514" "ck_training_sets_file_path_relative"

# 执行 p11c
P11C_OUT="$(pg_run_file_capture "${DB_MIG}" "${P11C_SQL}")"
printf '%s\n' "${P11C_OUT}" | grep -q "P11C GATE PASS" || { fail_msg "p11c 未打印 P11C GATE PASS：${P11C_OUT}"; exit 1; }
pass_msg "p11c 执行成功"

assert_eq "p11c 后混合生命周期 4 列逐字节不变" \
  "$(pg_query "${DB_MIG}" "SELECT string_agg(id || '|' || status || '|' || COALESCE(lease_id::text,'<NULL>') || '|' || COALESCE(to_char(lease_expires_at AT TIME ZONE 'UTC','YYYY-MM-DD HH24:MI:SS'),'<NULL>') || '|' || COALESCE(to_char(reserved_at AT TIME ZONE 'UTC','YYYY-MM-DD HH24:MI:SS'),'<NULL>'), E'\n' ORDER BY id) FROM public.training_sets;")" \
  "${SNAP_LIFECYCLE}"
assert_triage_state "p11c 后推进为 S1" "${DB_MIG}" "S1" "3" "0" "0" "0" "0"

# 模拟 S1 断点恢复：重跑 p11c 必被 P11C GATE FAIL 拒绝且 0 行变动
SNAP_S1_FULL="$(pg_query "${DB_MIG}" "SELECT md5(string_agg(t::text, E'\n' ORDER BY t.id)) FROM public.training_sets t;")"
assert_file_rejects "S1 态重跑 p11c 被 P11C GATE FAIL 幂等拦截" \
  "${DB_MIG}" "${P11C_SQL}" "P11C GATE FAIL"
assert_eq "S1 态重跑 p11c 被拒后 0 行变动" \
  "$(pg_query "${DB_MIG}" "SELECT md5(string_agg(t::text, E'\n' ORDER BY t.id)) FROM public.training_sets t;")" \
  "${SNAP_S1_FULL}"

# 从 S1 续跑 0006/forward.sql
pg_run_file "${DB_MIG}" "${FORWARD_SQL}" >/dev/null
pass_msg "从 S1 续跑 0006/forward.sql 成功"
assert_triage_state "0006/forward.sql 后推进为 S2" "${DB_MIG}" "S2" "3" "0" "0" "1" "1"
assert_eq "S2 态混合生命周期 4 列依然逐字节不变" \
  "$(pg_query "${DB_MIG}" "SELECT string_agg(id || '|' || status || '|' || COALESCE(lease_id::text,'<NULL>') || '|' || COALESCE(to_char(lease_expires_at AT TIME ZONE 'UTC','YYYY-MM-DD HH24:MI:SS'),'<NULL>') || '|' || COALESCE(to_char(reserved_at AT TIME ZONE 'UTC','YYYY-MM-DD HH24:MI:SS'),'<NULL>'), E'\n' ORDER BY id) FROM public.training_sets;")" \
  "${SNAP_LIFECYCLE}"

if [ "${MODE}" = "full" ]; then
  P6B_S2_OUT="$(pg_run_file_capture "${DB_MIG}" "${POST_0006_P6B}")"
  printf '%s\n' "${P6B_S2_OUT}" | grep -q "P6b GATE PASS: 38 列 + 16 约束" || { fail_msg "S2 态 506f9c80 基线 P6b 未通过：${P6B_S2_OUT}"; exit 1; }
  pass_msg "S2 态 ${POST_0006_SHA} 基线 P6b（63 项）PASS"
fi

# 早于 p15 的回滚往返验证
assert_file_rejects "未删约束直接跑 p11c-rollback 必被拒绝" \
  "${DB_MIG}" "${P11C_ROLLBACK_SQL}" "P11C ROLLBACK GATE FAIL"

pg_run_file "${DB_MIG}" "${ROLLBACK_SQL}" >/dev/null
pass_msg "0006/rollback.sql 执行成功"

P11C_RB_OUT="$(pg_run_file_capture "${DB_MIG}" "${P11C_ROLLBACK_SQL}")"
printf '%s\n' "${P11C_RB_OUT}" | grep -q "P11C ROLLBACK GATE PASS" || { fail_msg "p11c-rollback 未打印 PASS：${P11C_RB_OUT}"; exit 1; }
pass_msg "p11c-rollback 执行成功"

assert_triage_state "回滚往返后精准回到 S0" "${DB_MIG}" "S0" "3" "3" "3" "0" "0"
assert_eq "回滚往返后 3 行 file_path 回到容器路径" \
  "$(pg_query "${DB_MIG}" "SELECT string_agg(file_path, ',' ORDER BY stock_code, start_datetime) FROM public.training_sets;")" \
  "/data/training-sets/000001.SZ_1756656000.zip,/data/training-sets/000001.SZ_1762099200.zip,/data/training-sets/600519.SH_1762099200.zip"
assert_eq "回滚往返后混合生命周期 4 列（unsent/reserved/sent）逐字节完好" \
  "$(pg_query "${DB_MIG}" "SELECT string_agg(id || '|' || status || '|' || COALESCE(lease_id::text,'<NULL>') || '|' || COALESCE(to_char(lease_expires_at AT TIME ZONE 'UTC','YYYY-MM-DD HH24:MI:SS'),'<NULL>') || '|' || COALESCE(to_char(reserved_at AT TIME ZONE 'UTC','YYYY-MM-DD HH24:MI:SS'),'<NULL>'), E'\n' ORDER BY id) FROM public.training_sets;")" \
  "${SNAP_LIFECYCLE}"

P6B_OLD_OUT="$(pg_run_file_capture "${DB_MIG}" "${PRE_MIG_P6B}")"
printf '%s\n' "${P6B_OLD_OUT}" | grep -q "P6b GATE PASS" || { fail_msg "回滚至 S0 后 0005 版 P6b 62/62 未通过：${P6B_OLD_OUT}"; exit 1; }
pass_msg "回滚至 S0 后 0005 版 P6b（62/62）PASS"

# 重前向迁移并运行仓内真实 p15 复位
P11C_RE_OUT="$(pg_run_file_capture "${DB_MIG}" "${P11C_SQL}")"
printf '%s\n' "${P11C_RE_OUT}" | grep -q "P11C GATE PASS" || { fail_msg "重前向 p11c 失败：${P11C_RE_OUT}"; exit 1; }
pg_run_file "${DB_MIG}" "${FORWARD_SQL}" >/dev/null
assert_triage_state "重前向后回到 S2" "${DB_MIG}" "S2" "3" "0" "0" "1" "1"

if [ "${MODE}" = "full" ]; then
  P6B_RE_OUT="$(pg_run_file_capture "${DB_MIG}" "${POST_0006_P6B}")"
  printf '%s\n' "${P6B_RE_OUT}" | grep -q "P6b GATE PASS: 38 列 + 16 约束" || { fail_msg "重前向后 506f9c80 基线 P6b 未通过：${P6B_RE_OUT}"; exit 1; }
  pass_msg "重前向后 ${POST_0006_SHA} 基线 P6b（63/63）PASS"
fi

P15_OUT="$(pg_run_file_capture "${DB_MIG}" "${P15_SQL}")"
printf '%s\n' "${P15_OUT}" | grep -q "P15 GATE PASS" || { fail_msg "仓内真实 p15 执行未通过：${P15_OUT}"; exit 1; }
pass_msg "重前向后执行仓内真实 p15 复位 PASS"
assert_eq "p15 后 3 行全部回到 unsent 且 lease 三列全 NULL" \
  "$(pg_query "${DB_MIG}" "SELECT count(*) FROM public.training_sets WHERE status = 'unsent' AND lease_id IS NULL AND lease_expires_at IS NULL AND reserved_at IS NULL;")" \
  "3"

# search_path 劫持探针：0006 库下 shadow_p15.training_sets 存在同名同七元组 reserved 行且 search_path=shadow_p15,public 时，
# HEAD P15 必须只复位 public.training_sets，shadow_p15.training_sets 逐字节保持不变
DB_P15_SHADOW="rehearse_0006_p15_shadow"
pg_query postgres "CREATE DATABASE ${DB_P15_SHADOW} TEMPLATE template0;" >/dev/null
pg_run_file "${DB_P15_SHADOW}" "${PRE_MIG_SCHEMA}" >/dev/null
pg_run_file "${DB_P15_SHADOW}" "${FORWARD_SQL}" >/dev/null
pg_exec "${DB_P15_SHADOW}" >/dev/null <<'SQL'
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

SNAP_SHADOW_0006_BEFORE="$(pg_query "${DB_P15_SHADOW}" "SELECT md5(string_agg(s::text, E'\n' ORDER BY s.id)) FROM shadow_p15.training_sets s;")"
P15_SHADOW_0006_OUT="$(docker exec -i -e PGPASSWORD="${PG_PASSWORD}" -e PGOPTIONS="-c search_path=shadow_p15,public" "${CONTAINER_NAME}" psql -U postgres -h 127.0.0.1 -d "${DB_P15_SHADOW}" -v ON_ERROR_STOP=1 -f - < "${P15_SQL}" 2>&1)"
printf '%s\n' "${P15_SHADOW_0006_OUT}" | grep -q "P15 GATE PASS" || { fail_msg "0006 shadow_p15 search_path 探针 P15 未通过：${P15_SHADOW_0006_OUT}"; exit 1; }
assert_eq "0006 shadow_p15 search_path=shadow_p15,public 探针后 shadow_p15.training_sets 逐字节未受影响" \
  "$(pg_query "${DB_P15_SHADOW}" "SELECT md5(string_agg(s::text, E'\n' ORDER BY s.id)) FROM shadow_p15.training_sets s;")" \
  "${SNAP_SHADOW_0006_BEFORE}"
assert_eq "0006 shadow_p15 探针中 public.training_sets 全部回到 unsent 且 lease 三列全 NULL" \
  "$(pg_query "${DB_P15_SHADOW}" "SELECT count(*) FROM public.training_sets WHERE status = 'unsent' AND lease_id IS NULL AND lease_expires_at IS NULL AND reserved_at IS NULL;")" \
  "3"

# ---------- 场景 3：db_probes（独立干净库测约束正/反边界探针） ----------

echo ""
echo "===== 场景 3 · db_probes（255/256 字符、大小写及 12 类反例精确 23514 + 约束名）====="

DB_PROBES="rehearse_0006_probes"
pg_query postgres "CREATE DATABASE ${DB_PROBES} TEMPLATE template0;" >/dev/null
pg_run_file "${DB_PROBES}" "${PRE_MIG_SCHEMA}" >/dev/null
pg_run_file "${DB_PROBES}" "${FORWARD_SQL}" >/dev/null

# 正向探针（全部显式含 schema_version）
LEN_255_NAME="$(python3 -c 'print("a" * 251 + ".zip")')"
assert_eq "正向 255 字符探针文件名长度为 255" "${#LEN_255_NAME}" "255"

pg_exec "${DB_PROBES}" >/dev/null <<SQL
INSERT INTO public.training_sets
    (stock_code, stock_name, start_datetime, end_datetime, schema_version, file_path, content_hash)
VALUES
    ('000001.SZ', '000001.SZ', 1001, 2001, 2, '000001.SZ_1756656000.zip', 'aaaaaaaa'),
    ('000001.SZ', '000001.SZ', 1002, 2002, 2, 'A.zip', 'bbbbbbbb'),
    ('000001.SZ', '000001.SZ', 1003, 2003, 2, '1.zip', 'cccccccc'),
    ('000001.SZ', '000001.SZ', 1004, 2004, 2, '${LEN_255_NAME}', 'dddddddd');
SQL
assert_eq "4 条合法相对文件名（含大小写与恰好 255 字符）INSERT 成功" \
  "$(pg_query "${DB_PROBES}" "SELECT count(*) FROM public.training_sets;")" \
  "4"

probe_reject_23514() {
  local label="${1}" fp_sql_expr="${2}"
  local sql_payload
  sql_payload=$(cat <<'SQL'
DO $$
DECLARE
    v_state text;
    v_con   text;
BEGIN
    INSERT INTO public.training_sets
        (stock_code, stock_name, start_datetime, end_datetime, schema_version, file_path, content_hash)
    VALUES
        ('999999.SZ', 'probe', 9001, 9002, 2, __FP_EXPR__, 'eeeeeeee');
    RAISE EXCEPTION 'UNEXPECTED_PASS: 非法路径 __LABEL__ 未被约束拦截';
EXCEPTION
    WHEN check_violation THEN
        GET STACKED DIAGNOSTICS
            v_state = RETURNED_SQLSTATE,
            v_con   = CONSTRAINT_NAME;
        IF v_state <> '23514' OR v_con <> 'ck_training_sets_file_path_relative' THEN
            RAISE EXCEPTION 'MISMATCH_VIOLATION: state=% constraint=% (expect 23514 / ck_training_sets_file_path_relative)',
                v_state, v_con;
        END IF;
END $$;
SQL
)
  sql_payload="${sql_payload//__FP_EXPR__/${fp_sql_expr}}"
  sql_payload="${sql_payload//__LABEL__/${label}}"
  printf '%s\n' "${sql_payload}" | pg_exec "${DB_PROBES}" >/dev/null
  pass_msg "反例 [${label}] 精确触发 SQLSTATE=23514 & CONSTRAINT_NAME=ck_training_sets_file_path_relative"
}

probe_reject_23514 "256_chars" "repeat('a', 252) || '.zip'"
probe_reject_23514 "uppercase_ZIP" "'000001.SZ_1756656000.ZIP'"
probe_reject_23514 "non_ascii" "'测试.zip'"
probe_reject_23514 "absolute_path" "'/data/training-sets/000001.SZ_1756656000.zip'"
probe_reject_23514 "subdirectory" "'sub/000001.SZ_1756656000.zip'"
probe_reject_23514 "double_dot_inside" "'a..b.zip'"
probe_reject_23514 "backslash" "'a' || chr(92) || 'b.zip'"
probe_reject_23514 "leading_dot_hidden" "'.hidden.zip'"
probe_reject_23514 "trailing_newline" "'a.zip' || chr(10)"
probe_reject_23514 "no_suffix" "'f'"
probe_reject_23514 "wrong_suffix" "'a.db'"
probe_reject_23514 "empty_string" "''"

# 探针库（含 4 条非预期探针行，con_any=1, con_valid=1）经同一只读分诊 SQL 必返 S-UNKNOWN
assert_triage_state "db_probes（4 条探针行，new_extra=4, new_missing=3, con_valid=1）经 triage.sql 精准返回 S-UNKNOWN" \
  "${DB_PROBES}" "S-UNKNOWN" "4" "4" "3" "1" "1"

# ---------- 场景 4：四组独立干净 3 行 S-UNKNOWN 对照库 ----------

echo ""
echo "===== 场景 4 · 四组独立干净 3 行 S-UNKNOWN 对照库 ====="

# (a) NOT VALID 约束对照组
DB_UNK_A="rehearse_0006_unk_a"
pg_query postgres "CREATE DATABASE ${DB_UNK_A} TEMPLATE template0;" >/dev/null
pg_run_file "${DB_UNK_A}" "${PRE_MIG_SCHEMA}" >/dev/null
seed_v2_relative_unsent_rows "${DB_UNK_A}"
assert_triage_state "(a) 对照库注约束前为 S1" "${DB_UNK_A}" "S1" "3" "0" "0" "0" "0"
pg_exec "${DB_UNK_A}" >/dev/null <<'SQL'
ALTER TABLE public.training_sets
  ADD CONSTRAINT ck_training_sets_file_path_relative CHECK (
      file_path ~ '^[A-Za-z0-9][A-Za-z0-9._-]*\.zip$'
      AND position('..' in file_path) = 0
      AND char_length(file_path) <= 255
  ) NOT VALID;
SQL
assert_triage_state "(a) NOT VALID 约束（con_any=1, con_valid=0）精准返回 S-UNKNOWN" \
  "${DB_UNK_A}" "S-UNKNOWN" "3" "0" "0" "1" "0"

# (b) 同名非 CHECK 约束（UNIQUE）对照组
DB_UNK_B="rehearse_0006_unk_b"
pg_query postgres "CREATE DATABASE ${DB_UNK_B} TEMPLATE template0;" >/dev/null
pg_run_file "${DB_UNK_B}" "${PRE_MIG_SCHEMA}" >/dev/null
seed_v2_relative_unsent_rows "${DB_UNK_B}"
assert_triage_state "(b) 对照库注约束前为 S1" "${DB_UNK_B}" "S1" "3" "0" "0" "0" "0"
pg_exec "${DB_UNK_B}" >/dev/null <<'SQL'
ALTER TABLE public.training_sets
  ADD CONSTRAINT ck_training_sets_file_path_relative UNIQUE (file_path);
SQL
assert_triage_state "(b) 同名 UNIQUE 约束（con_any=1, con_valid=0）精准返回 S-UNKNOWN" \
  "${DB_UNK_B}" "S-UNKNOWN" "3" "0" "0" "1" "0"

# (c) 干净 S2 3 行中 1 行 7 元组漂移对照组
DB_UNK_C="rehearse_0006_unk_c"
pg_query postgres "CREATE DATABASE ${DB_UNK_C} TEMPLATE template0;" >/dev/null
pg_run_file "${DB_UNK_C}" "${PRE_MIG_SCHEMA}" >/dev/null
seed_v2_relative_unsent_rows "${DB_UNK_C}"
pg_run_file "${DB_UNK_C}" "${FORWARD_SQL}" >/dev/null
assert_triage_state "(c) 篡改前处于干净 S2" "${DB_UNK_C}" "S2" "3" "0" "0" "1" "1"
pg_exec "${DB_UNK_C}" >/dev/null <<'SQL'
UPDATE public.training_sets
   SET stock_name = 'DRIFTED'
 WHERE stock_code = '600519.SH'
   AND start_datetime = 1762099200;
SQL
assert_triage_state "(c) 3 行中 1 行 stock_name 漂移（new_extra=1, new_missing=1）精准返回 S-UNKNOWN" \
  "${DB_UNK_C}" "S-UNKNOWN" "3" "1" "1" "1" "1"

# (d) DEFAULT 1 混合异常对照组（存在 DEFAULT 1 但行已是相对路径 / 容器路径行漂移，均绝不能误判为 S-PRE0005）
DB_UNK_D="rehearse_0006_unk_d"
pg_query postgres "CREATE DATABASE ${DB_UNK_D} TEMPLATE template0;" >/dev/null
pg_run_file "${DB_UNK_D}" "${PRE_0005_SCHEMA}" >/dev/null
seed_v2_relative_unsent_rows "${DB_UNK_D}"
assert_triage_state "(d1) 含 DEFAULT 1 但行已是相对路径精准返回 S-UNKNOWN（绝非 S-PRE0005）" \
  "${DB_UNK_D}" "S-UNKNOWN" "3" "0" "0" "0" "0"

DB_UNK_D2="rehearse_0006_unk_d2"
pg_query postgres "CREATE DATABASE ${DB_UNK_D2} TEMPLATE template0;" >/dev/null
pg_run_file "${DB_UNK_D2}" "${PRE_0005_SCHEMA}" >/dev/null
seed_v2_container_unsent_rows "${DB_UNK_D2}"
pg_exec "${DB_UNK_D2}" >/dev/null <<'SQL'
UPDATE public.training_sets
   SET stock_name = 'DRIFTED'
 WHERE stock_code = '600519.SH'
   AND start_datetime = 1762099200;
SQL
assert_triage_state "(d2) 含 DEFAULT 1 且容器路径行漂移精准返回 S-UNKNOWN（绝非 S-PRE0005）" \
  "${DB_UNK_D2}" "S-UNKNOWN" "3" "3" "3" "0" "0"

# (e) UNLOGGED 持久性漂移对照组（即使 3 行/约束/列定义齐全，UNLOGGED 表绝不能判 S2 或过 P6b）
DB_UNK_UNLOGGED="rehearse_0006_unk_unlogged"
pg_query postgres "CREATE DATABASE ${DB_UNK_UNLOGGED} TEMPLATE template0;" >/dev/null
pg_run_file "${DB_UNK_UNLOGGED}" "${PRE_MIG_SCHEMA}" >/dev/null
seed_v2_relative_unsent_rows "${DB_UNK_UNLOGGED}"
pg_run_file "${DB_UNK_UNLOGGED}" "${FORWARD_SQL}" >/dev/null
assert_triage_state "(e) 转为 UNLOGGED 前处于干净 S2" "${DB_UNK_UNLOGGED}" "S2" "3" "0" "0" "1" "1"
pg_exec "${DB_UNK_UNLOGGED}" >/dev/null <<'SQL'
ALTER TABLE public.training_sets SET UNLOGGED;
SQL
assert_triage_state "(e) UNLOGGED training_sets 经 triage.sql 精准返回 S-UNKNOWN（绝非 S2）" \
  "${DB_UNK_UNLOGGED}" "S-UNKNOWN" "3" "0" "0" "1" "1"
if [ "${MODE}" = "full" ]; then
  assert_file_rejects "(e) UNLOGGED training_sets 被 506f9c80 基线 P6b 拒绝" \
    "${DB_UNK_UNLOGGED}" "${POST_0006_P6B}" "P6b GATE FAIL" "relpersistence <> p"
fi

# ---------- 场景 5：db_fresh（锚定 506f9c80 post-0006 4 表基线） ----------

if [ "${MODE}" = "full" ]; then
  echo ""
  echo "===== 场景 5 · db_fresh（锚定 ${POST_0006_SHA} 0006 schema.sql + P6b 63 项 + P11 + P15 + 4 表活目录指纹）====="

  DB_FRESH="rehearse_0006_fresh"
  pg_query postgres "CREATE DATABASE ${DB_FRESH} TEMPLATE template0;" >/dev/null
  pg_run_file "${DB_FRESH}" "${POST_0006_SCHEMA}" >/dev/null
  pass_msg "用 ${POST_0006_SHA} schema.sql 建库 ${DB_FRESH} 完成"

  P6B_FRESH_OUT="$(pg_run_file_capture "${DB_FRESH}" "${POST_0006_P6B}")"
  printf '%s\n' "${P6B_FRESH_OUT}" | grep -q "P6b GATE PASS: 38 列 + 16 约束" || { fail_msg "db_fresh 506f9c80 P6b 未通过：${P6B_FRESH_OUT}"; exit 1; }
  pass_msg "db_fresh ${POST_0006_SHA} P6b（63/63）PASS"

  P11_FRESH_OUT="$(pg_run_file_capture "${DB_FRESH}" "${P11_SQL}")"
  printf '%s\n' "${P11_FRESH_OUT}" | grep -q "P11 GATE PASS" || { fail_msg "db_fresh 新版 P11 未通过：${P11_FRESH_OUT}"; exit 1; }
  pass_msg "db_fresh 新版 P11 PASS"

  P15_FRESH_OUT="$(pg_run_file_capture "${DB_FRESH}" "${P15_SQL}")"
  printf '%s\n' "${P15_FRESH_OUT}" | grep -q "P15 GATE PASS" || { fail_msg "db_fresh 新版 P15 未通过：${P15_FRESH_OUT}"; exit 1; }
  pass_msg "db_fresh 新版 P15 PASS"

  FP_SQL="$(load_post0006_catalog_fp_sql)"
  FRESH_FP="$(pg_query "${DB_FRESH}" "${FP_SQL}")"
  MIG_FP="$(pg_query "${DB_MIG}" "${FP_SQL}")"

  assert_eq "db_fresh（506f9c80）与 db_migrated（重前向后）4 表活目录指纹逐字节一致" "${FRESH_FP}" "${MIG_FP}"

  if printf '%s' "${FRESH_FP}" | grep -q "ck_training_sets_file_path_relative"; then
    pass_msg "活目录指纹已包含 ck_training_sets_file_path_relative"
  else
    fail_msg "活目录指纹缺少 ck_training_sets_file_path_relative"
    exit 1
  fi

  FRESH_SHA="$(printf '%s' "${FRESH_FP}" | shasum -a 256 | cut -d' ' -f1)"
  FIXTURE_SHA="$(shasum -a 256 "${POST_0006_FIXTURE}" | cut -d' ' -f1)"
  CONST_SHA="$(load_post0006_canonical_catalog_sha)"

  if printf '%s' "${FRESH_FP}" | diff -u "${POST_0006_FIXTURE}" - > "${TMP_DIR}/fp.diff" 2>&1; then
    pass_msg "活库 4 表指纹 ↔ ${POST_0006_SHA} business_catalog_fingerprint.txt 逐字节相等"
  else
    fail_msg "活库 4 表指纹与 ${POST_0006_SHA} business_catalog_fingerprint.txt 不一致："
    cat "${TMP_DIR}/fp.diff"
    exit 1
  fi

  assert_eq "506f9c80 CANONICAL_BUSINESS_CATALOG_SHA256 ↔ 活库 4 表指纹 sha256 相等" "${CONST_SHA}" "${FRESH_SHA}"
  assert_eq "506f9c80 固件 sha256 ↔ 常量相等" "${FIXTURE_SHA}" "${CONST_SHA}"
else
  echo ""
  echo "[INFO] --stage1 模式跳过 db_fresh（HEAD schema.sql / 新版 P6b 63 项 / 三方指纹在 Stage 2 Task 8 启用）。"
fi

echo ""
echo "===== 结果 ====="
echo "[PASS] 全部断言通过（模式：${MODE}），共 ${PASS_COUNT} 条。"
