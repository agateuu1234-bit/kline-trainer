#!/usr/bin/env bash
# rehearse.sh —— migration 0008_auth_core 真库演练与 7 表快照工具
#
# 用法：
#   ./rehearse.sh                      全量真库演练（pre-0008 9c6069c9 -> forward -> 守卫 -> confirmed rollback -> 9c6069c9 P6b -> re-forward -> HEAD P6b + 7 表指纹三方对齐）
#   ./rehearse.sh --generate-snapshot  辅助：从 HEAD schema.sql 建库导出 7 表指纹与 P6b 定义

set -euo pipefail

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

if ! command -v docker >/dev/null 2>&1; then
  echo "[FAIL] 未检测到 docker 命令。"
  exit 1
fi

if ! docker info >/dev/null 2>&1; then
  echo "[FAIL] Docker daemon 未运行或不可访问。"
  exit 1
fi

echo "[PASS] Docker 可用（模式：${MODE}）"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(git -C "${SCRIPT_DIR}" rev-parse --show-toplevel)"

FORWARD_SQL="${SCRIPT_DIR}/forward.sql"
ROLLBACK_SQL="${SCRIPT_DIR}/rollback.sql"

PRE_0008_SHA="9c6069c9"
POST_0008_SHA="a145a51e"
PG_IMAGE="postgres:15.12"
CONTAINER_NAME="kline-rehearse-0008-${$}-$(date +%s)"
PG_PASSWORD="rehearse_0008_${$}"

for f in "${FORWARD_SQL}" "${ROLLBACK_SQL}"; do
  if [ ! -f "${f}" ]; then
    echo "[FAIL] 找不到文件：${f}"
    exit 1
  fi
done

for sha in "${PRE_0008_SHA}" "${POST_0008_SHA}"; do
  if ! git -C "${REPO_ROOT}" cat-file -e "${sha}^{commit}" 2>/dev/null; then
    echo "[FAIL] 仓库中找不到 0008 基线提交 ${sha}"
    exit 1
  fi
done

TMP_DIR="$(mktemp -d)"
P6B_SQL="${TMP_DIR}/post_0008_p6b.sql"
SCHEMA_SQL="${TMP_DIR}/post_0008_schema.sql"
CATALOG_FIXTURE="${TMP_DIR}/post_0008_catalog_fingerprint.txt"
POST_0008_QMT_PILOT_DB="${TMP_DIR}/qmt_pilot_db.py"
git -C "${REPO_ROOT}" show "${POST_0008_SHA}:docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql" > "${P6B_SQL}"
git -C "${REPO_ROOT}" show "${POST_0008_SHA}:backend/sql/schema.sql" > "${SCHEMA_SQL}"
git -C "${REPO_ROOT}" show "${POST_0008_SHA}:backend/tests/fixtures/business_catalog_fingerprint.txt" > "${CATALOG_FIXTURE}"
git -C "${REPO_ROOT}" show "${POST_0008_SHA}:backend/qmt_pilot_db.py" > "${POST_0008_QMT_PILOT_DB}"

cleanup() {
  local exit_code="${?}"
  echo ""
  echo "===== 清理 ====="
  python3 -c 'import subprocess, sys; subprocess.run(["docker", "rm", "-f", sys.argv[1]], timeout=15, check=False, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)' "${CONTAINER_NAME}" || true
  rm -rf "${TMP_DIR}" 2>/dev/null || true
  if [ "${exit_code}" -eq 0 ]; then
    echo "容器 ${CONTAINER_NAME} 已清理，演练脚本正常结束。"
  else
    echo "容器 ${CONTAINER_NAME} 已清理（脚本以失败退出，exit=${exit_code}）。"
  fi
  exit "${exit_code}"
}
trap cleanup EXIT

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
  local db="${1}" file_path="${2}" pg_opts="${3:-}"
  if [ -n "${pg_opts}" ]; then
    docker exec -i -e PGPASSWORD="${PG_PASSWORD}" -e PGOPTIONS="${pg_opts}" "${CONTAINER_NAME}" \
      psql -U postgres -h 127.0.0.1 -d "${db}" -v ON_ERROR_STOP=1 -f - < "${file_path}"
  else
    docker exec -i -e PGPASSWORD="${PG_PASSWORD}" "${CONTAINER_NAME}" \
      psql -U postgres -h 127.0.0.1 -d "${db}" -v ON_ERROR_STOP=1 -f - < "${file_path}"
  fi
}

pg_run_file_capture() {
  local db="${1}" file_path="${2}"
  docker exec -i -e PGPASSWORD="${PG_PASSWORD}" "${CONTAINER_NAME}" \
    psql -U postgres -h 127.0.0.1 -d "${db}" -v ON_ERROR_STOP=1 -f - < "${file_path}" 2>&1
}

assert_file_rejects() {
  local desc="${1}" db="${2}" file_path="${3}" expect1="${4}"
  local out rc
  out=$(docker exec -i -e PGPASSWORD="${PG_PASSWORD}" "${CONTAINER_NAME}" \
          psql -U postgres -h 127.0.0.1 -d "${db}" -v ON_ERROR_STOP=1 -v VERBOSITY=verbose -f - < "${file_path}" 2>&1) && rc=0 || rc="${?}"
  if [ "${rc:-0}" -eq 0 ]; then
    fail_msg "${desc} —— 本应拒绝执行，却返回 0"
    exit 1
  fi
  if ! printf '%s' "${out}" | grep -q "${expect1}"; then
    fail_msg "${desc} —— 失败输出未包含 [${expect1}]：${out}"
    exit 1
  fi
  pass_msg "${desc}（确被 [${expect1}] 拒绝）"
}

load_catalog_fp_sql() {
  python3 - "${TMP_DIR}" <<'PYEOF'
import sys
sys.path.insert(0, sys.argv[1])
from qmt_pilot_db import _BUSINESS_CATALOG_FINGERPRINT_SQL
sys.stdout.write(_BUSINESS_CATALOG_FINGERPRINT_SQL)
PYEOF
}

load_canonical_catalog_sha() {
  python3 - "${TMP_DIR}" <<'PYEOF'
import sys
sys.path.insert(0, sys.argv[1])
from qmt_pilot_db import CANONICAL_BUSINESS_CATALOG_SHA256
print(CANONICAL_BUSINESS_CATALOG_SHA256)
PYEOF
}

echo ""
echo "===== 起一次性 PostgreSQL 容器（${PG_IMAGE}）====="
docker run -d --name "${CONTAINER_NAME}" -e POSTGRES_PASSWORD="${PG_PASSWORD}" "${PG_IMAGE}" >/dev/null

python3 - "${CONTAINER_NAME}" "${PG_PASSWORD}" <<'PY'
import subprocess, sys, time
cid, pw = sys.argv[1], sys.argv[2]
deadline = time.monotonic() + 60.0
while True:
    rem = deadline - time.monotonic()
    if rem <= 0:
        print("FAIL: PostgreSQL readiness deadline exceeded", file=sys.stderr)
        sys.exit(1)
    cmd = [
        "docker", "exec", "-e", f"PGPASSWORD={pw}", cid,
        "psql", "-U", "postgres", "-h", "127.0.0.1", "-d", "postgres", "-tAc", "SELECT 1",
    ]
    try:
        p = subprocess.run(cmd, timeout=min(4.0, rem), stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        if p.returncode == 0:
            sys.exit(0)
    except subprocess.TimeoutExpired:
        pass
    rem_after = deadline - time.monotonic()
    if rem_after <= 0:
        sys.exit(1)
    time.sleep(min(1.0, rem_after))
PY

pass_msg "PostgreSQL 容器就绪：$(pg_query postgres 'SHOW server_version;')"

if [ "${MODE}" = "generate_snapshot" ]; then
  echo ""
  echo "===== 生成 HEAD 7 表活目录指纹与完整 P6b 快照定义 ====="

  DB_SNAP="rehearse_0008_snapshot"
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

PRE_0008_SCHEMA="${TMP_DIR}/schema_0007.sql"
PRE_0008_P6B="${TMP_DIR}/p6b_0007.sql"
git -C "${REPO_ROOT}" show "${PRE_0008_SHA}:backend/sql/schema.sql" > "${PRE_0008_SCHEMA}"
git -C "${REPO_ROOT}" show "${PRE_0008_SHA}:docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql" > "${PRE_0008_P6B}"

echo ""
echo "===== 场景 1 · fail-closed 前置校验（已有 ^usr_<32hex> 行 / 已有表）====="
DB_GUARD="rehearse_0008_guard"
pg_query postgres "CREATE DATABASE ${DB_GUARD} TEMPLATE template0;" >/dev/null
pg_run_file "${DB_GUARD}" "${PRE_0008_SCHEMA}" >/dev/null
pg_exec "${DB_GUARD}" >/dev/null <<'SQL'
INSERT INTO public.training_sets (stock_code, stock_name, start_datetime, end_datetime, schema_version, file_path, content_hash)
VALUES ('000001.SZ', '000001.SZ', 1756656000, 1777996799, 2, '000001.SZ_1756656000.zip', 'd05c7a27');
INSERT INTO public.user_training_sets (user_id, training_set_id, status, lease_id, leased_at, lease_expires_at)
SELECT 'usr_0123456789abcdef0123456789abcdef', id, 'reserved', gen_random_uuid(), NOW(), NOW() + interval '10 minutes'
FROM public.training_sets LIMIT 1;
SQL
assert_file_rejects "存在 ^usr_[0-9a-f]{32}$ 行时 forward.sql fail-closed 阻断" \
  "${DB_GUARD}" "${FORWARD_SQL}" "orphan/legacy rows"

pg_exec "${DB_GUARD}" >/dev/null <<'SQL'
DELETE FROM public.user_training_sets;
CREATE TABLE public.users (dummy int);
SQL
assert_file_rejects "已存在 public.users 时 forward.sql fail-closed 阻断" \
  "${DB_GUARD}" "${FORWARD_SQL}" "already exists"

DB_DRIFT="rehearse_0008_drift"
pg_query postgres "CREATE DATABASE ${DB_DRIFT} TEMPLATE template0;" >/dev/null
pg_run_file "${DB_DRIFT}" "${PRE_0008_SCHEMA}" >/dev/null
pg_exec "${DB_DRIFT}" >/dev/null <<'SQL'
ALTER TABLE public.user_training_sets DROP CONSTRAINT user_training_sets_pkey;
ALTER TABLE public.user_training_sets ADD CONSTRAINT user_training_sets_pkey PRIMARY KEY (training_set_id);
SQL
assert_file_rejects "同名 user_training_sets_pkey 定义漂移时 forward.sql fail-closed 阻断" \
  "${DB_DRIFT}" "${FORWARD_SQL}" "drifted"

echo ""
echo "===== 场景 2 · pre-0008 (${PRE_0008_SHA}) -> forward -> HEAD P6b -> 存量回滚阻断 -> 确认回滚 -> re-forward ====="
DB_MIG="rehearse_0008_mig"
pg_query postgres "CREATE DATABASE ${DB_MIG} TEMPLATE template0;" >/dev/null
pg_run_file "${DB_MIG}" "${PRE_0008_SCHEMA}" >/dev/null
pg_exec "${DB_MIG}" >/dev/null <<'SQL'
INSERT INTO public.training_sets (stock_code, stock_name, start_datetime, end_datetime, schema_version, file_path, content_hash)
VALUES ('000001.SZ', '000001.SZ', 1756656000, 1777996799, 2, '000001.SZ_1756656000.zip', 'd05c7a27'),
       ('600519.SH', '600519.SH', 1762099200, 1782835199, 2, '600519.SH_1762099200.zip', '3ed63584');
INSERT INTO public.user_training_sets (user_id, training_set_id, status, lease_id, leased_at, lease_expires_at)
SELECT 'anonymous_default', id, 'reserved', '11111111-1111-4111-8111-111111111111'::uuid, NOW(), NOW() + interval '10 minutes'
FROM public.training_sets WHERE stock_code = '600519.SH';
SQL

pg_run_file "${DB_MIG}" "${FORWARD_SQL}" >/dev/null
pass_msg "0008/forward.sql 前向迁移成功"

assert_file_rejects "重复执行 0008/forward.sql 被 fail-closed 拒绝（无 IF NOT EXISTS）" \
  "${DB_MIG}" "${FORWARD_SQL}" "already exists"

P6B_OUT="$(pg_run_file_capture "${DB_MIG}" "${P6B_SQL}")"
printf '%s\n' "${P6B_OUT}" | grep -q "P6b GATE PASS: 62 列 + 35 约束" || { fail_msg "0008 forward 后 HEAD P6b 未通过：${P6B_OUT}"; exit 1; }
pass_msg "0008 forward 后 HEAD P6b（116 项）PASS"

# 写入受管账号、refresh token 与受管租约
pg_exec "${DB_MIG}" >/dev/null <<'SQL'
INSERT INTO public.users (user_id, email, password_hash, display_name)
VALUES ('usr_0123456789abcdef0123456789abcdef', 'alice@example.com', 'scrypt$n=16384$r=8$p=1$abcd$efgh', 'Alice');

INSERT INTO public.refresh_tokens (token_hash, user_id, family_id, expires_at)
VALUES ('0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef',
        'usr_0123456789abcdef0123456789abcdef',
        '22222222-2222-4222-8222-222222222222'::uuid,
        NOW() + interval '7 days');

INSERT INTO public.user_training_sets (user_id, training_set_id, status, lease_id, leased_at, lease_expires_at)
SELECT 'usr_0123456789abcdef0123456789abcdef', id, 'reserved', '33333333-3333-4333-8333-333333333333'::uuid, NOW(), NOW() + interval '10 minutes'
FROM public.training_sets WHERE stock_code = '000001.SZ';
SQL

assert_file_rejects "存在受管账号与租约数据时未确认 rollback.sql 必须 fail-closed 中止" \
  "${DB_MIG}" "${ROLLBACK_SQL}" "populated auth state detected"

assert_eq "未确认回滚被拒后 users 与 refresh_tokens 表与数据完好" \
  "$(pg_query "${DB_MIG}" "SELECT (SELECT count(*) FROM public.users) || ':' || (SELECT count(*) FROM public.refresh_tokens) || ':' || (SELECT count(*) FROM public.user_training_sets);")" \
  "1:1:2"

pg_run_file "${DB_MIG}" "${ROLLBACK_SQL}" "-c search_path=public -c kline.rollback_confirm=ALLOW_DROP_POPULATED_AUTH_CORE" >/dev/null
pass_msg "显式确认 ALLOW_DROP_POPULATED_AUTH_CORE 后 0008/rollback.sql 成功"

assert_eq "确认回滚后两张新表已 DROP、托管租约已清理且 anonymous_default 遗留租约完整保留" \
  "$(pg_query "${DB_MIG}" "SELECT COALESCE(to_regclass('public.users')::text, '<NULL>') || '|' || COALESCE(to_regclass('public.refresh_tokens')::text, '<NULL>') || '|' || (SELECT count(*) FROM public.user_training_sets WHERE user_id='anonymous_default') || '|' || (SELECT count(*) FROM public.user_training_sets WHERE user_id ~ '^usr_[0-9a-f]{32}$');")" \
  "<NULL>|<NULL>|1|0"

P6B_OLD_OUT="$(pg_run_file_capture "${DB_MIG}" "${PRE_0008_P6B}")"
printf '%s\n' "${P6B_OLD_OUT}" | grep -q "P6b GATE PASS: 46 列 + 22 约束" || { fail_msg "0008 rollback 后 9c6069c9 P6b 未通过：${P6B_OLD_OUT}"; exit 1; }
pass_msg "0008 rollback 后 pre-0008 (${PRE_0008_SHA}) P6b（81 项）PASS"

pg_run_file "${DB_MIG}" "${FORWARD_SQL}" >/dev/null
pass_msg "回滚清理后二次 0008/forward.sql 成功（托管 orphan 行已清净）"

# 空库状态下无需确认亦可安全回滚再前向
pg_run_file "${DB_MIG}" "${ROLLBACK_SQL}" >/dev/null
pg_run_file "${DB_MIG}" "${FORWARD_SQL}" >/dev/null
pass_msg "空表状态无参 0008/rollback.sql -> 0008/forward.sql 幂等收口成功"

P6B_RE_OUT="$(pg_run_file_capture "${DB_MIG}" "${P6B_SQL}")"
printf '%s\n' "${P6B_RE_OUT}" | grep -q "P6b GATE PASS: 62 列 + 35 约束" || { fail_msg "二次 forward 后 HEAD P6b 未通过：${P6B_RE_OUT}"; exit 1; }
pass_msg "二次 forward 后 HEAD P6b（116 项）PASS"

echo ""
echo "===== 场景 3 · HEAD fresh schema.sql vs 迁移收敛库 7 表活目录指纹三方对齐 ====="
DB_FRESH="rehearse_0008_fresh"
pg_query postgres "CREATE DATABASE ${DB_FRESH} TEMPLATE template0;" >/dev/null
pg_run_file "${DB_FRESH}" "${SCHEMA_SQL}" >/dev/null
P6B_FRESH_OUT="$(pg_run_file_capture "${DB_FRESH}" "${P6B_SQL}")"
printf '%s\n' "${P6B_FRESH_OUT}" | grep -q "P6b GATE PASS: 62 列 + 35 约束" || { fail_msg "fresh 库 HEAD P6b 未通过：${P6B_FRESH_OUT}"; exit 1; }
pass_msg "fresh schema.sql HEAD P6b（116 项）PASS"

FP_SQL="$(load_catalog_fp_sql)"
FRESH_FP="$(pg_query "${DB_FRESH}" "${FP_SQL}")"
MIG_FP="$(pg_query "${DB_MIG}" "${FP_SQL}")"
assert_eq "fresh 与 migrated 7 表活目录指纹逐字节一致" "${FRESH_FP}" "${MIG_FP}"

FRESH_SHA="$(printf '%s' "${FRESH_FP}" | shasum -a 256 | cut -d' ' -f1)"
FIXTURE_SHA="$(shasum -a 256 "${CATALOG_FIXTURE}" | cut -d' ' -f1)"
CONST_SHA="$(load_canonical_catalog_sha)"

if printf '%s' "${FRESH_FP}" | diff -u "${CATALOG_FIXTURE}" - > "${TMP_DIR}/fp.diff" 2>&1; then
  pass_msg "活库 7 表指纹 <-> business_catalog_fingerprint.txt 逐字节相等"
else
  fail_msg "活库 7 表指纹与 business_catalog_fingerprint.txt 不一致（请用 --generate-snapshot 更新）："
  cat "${TMP_DIR}/fp.diff"
  exit 1
fi

assert_eq "CANONICAL_BUSINESS_CATALOG_SHA256 <-> 活库指纹 sha256 相等" "${CONST_SHA}" "${FRESH_SHA}"
assert_eq "fixture sha256 <-> 常量相等" "${FIXTURE_SHA}" "${CONST_SHA}"

echo ""
echo "===== 结果 ====="
echo "[PASS] 全部断言通过，共 ${PASS_COUNT} 条。"
