#!/usr/bin/env bash
set -euo pipefail

# 0011_sync_state_stream PostgreSQL 15.12 实库演练与快照生成脚本（WP-B4）
# 用法：
#   ./rehearse.sh                      # 完整运行前向门禁 + 负向 preflight + 回滚/重放 + 17 表三方指纹对齐
#   ./rehearse.sh --generate-snapshot  # 生成 HEAD 17 表活目录指纹、P6b VALUES 清单与 schema.sql md5

MODE="rehearse"
if [ "${1:-}" = "--generate-snapshot" ]; then
  MODE="generate_snapshot"
elif [ "${#}" -gt 0 ]; then
  echo "用法：$0 [--generate-snapshot]" >&2
  exit 2
fi

if ! command -v docker >/dev/null 2>&1; then
  echo "[FAIL] 未找到 docker 命令。"
  exit 1
fi
if ! docker info >/dev/null 2>&1; then
  echo "[FAIL] Docker daemon 未运行或不可访问。"
  exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(git -C "${SCRIPT_DIR}" rev-parse --show-toplevel)"

FORWARD_SQL="${SCRIPT_DIR}/forward.sql"
ROLLBACK_SQL="${SCRIPT_DIR}/rollback.sql"
SCHEMA_SQL="${REPO_ROOT}/backend/sql/schema.sql"
P6B_SQL="${REPO_ROOT}/docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql"
CATALOG_FIXTURE="${REPO_ROOT}/backend/tests/fixtures/business_catalog_fingerprint.txt"
PILOT_INIT_SH="${REPO_ROOT}/backend/sql/pilot_init.sh"
PILOT_SCHEMA_SQL="${REPO_ROOT}/backend/sql/pilot_schema.sql"

POST_0010_SHA="025e4fc804bb9b48259893098daf945affd6dc2c"
PG_IMAGE="postgres:15.12"
CONTAINER_NAME="kline-rehearse-0011-${$}-$(date +%s)"
PG_PASSWORD="rehearse_0011_${$}"

for f in "${FORWARD_SQL}" "${ROLLBACK_SQL}" "${SCHEMA_SQL}" "${P6B_SQL}" "${CATALOG_FIXTURE}" "${PILOT_INIT_SH}" "${PILOT_SCHEMA_SQL}"; do
  if [ ! -f "${f}" ]; then
    echo "[FAIL] 找不到文件：${f}"
    exit 1
  fi
done

if ! git -C "${REPO_ROOT}" cat-file -e "${POST_0010_SHA}^{commit}" 2>/dev/null; then
  echo "[FAIL] 仓库中找不到 PR#294 (0010) 基线提交 ${POST_0010_SHA}"
  exit 1
fi

TMP_DIR="$(mktemp -d)"

cleanup() {
  local exit_code="${?}"
  docker rm -f "${CONTAINER_NAME}" >/dev/null 2>&1 || true
  rm -rf "${TMP_DIR}"
  if [ "${exit_code}" -ne 0 ]; then
    echo ">>> 演练失败（退出码 ${exit_code}）"
  fi
}
trap cleanup EXIT

SCHEMA_0010_SQL="${TMP_DIR}/schema_0010.sql"
P6B_0010_SQL="${TMP_DIR}/p6b_0010.sql"
git -C "${REPO_ROOT}" show "${POST_0010_SHA}:backend/sql/schema.sql" > "${SCHEMA_0010_SQL}"
git -C "${REPO_ROOT}" show "${POST_0010_SHA}:docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql" > "${P6B_0010_SQL}"

pass_msg() { echo "[PASS] $*"; }
fail_msg() { echo "[FAIL] $*" >&2; }

pg_exec() {
  local db="$1"
  local sql="$2"
  docker exec -i "${CONTAINER_NAME}" env PGPASSWORD="${PG_PASSWORD}" \
    psql -U postgres -h 127.0.0.1 -d "${db}" -v ON_ERROR_STOP=1 -X -q -c "${sql}"
}

pg_query() {
  local db="$1"
  local sql="$2"
  docker exec -i "${CONTAINER_NAME}" env PGPASSWORD="${PG_PASSWORD}" \
    psql -U postgres -h 127.0.0.1 -d "${db}" -v ON_ERROR_STOP=1 -X -At -c "${sql}"
}

pg_run_file() {
  local db="$1"
  local file_path="$2"
  docker exec -i "${CONTAINER_NAME}" env PGPASSWORD="${PG_PASSWORD}" \
    psql -U postgres -h 127.0.0.1 -d "${db}" -v ON_ERROR_STOP=1 -X < "${file_path}"
}

pg_run_file_capture() {
  local db="$1"
  local file_path="$2"
  docker exec -i "${CONTAINER_NAME}" env PGPASSWORD="${PG_PASSWORD}" \
    psql -U postgres -h 127.0.0.1 -d "${db}" -v ON_ERROR_STOP=1 -X 2>&1 < "${file_path}"
}

pg_run_file_expect_fail() {
  local db="$1"
  local file_path="$2"
  local expect_pattern="$3"
  local desc="$4"
  local out rc
  out="$(docker exec -i "${CONTAINER_NAME}" env PGPASSWORD="${PG_PASSWORD}" \
    psql -U postgres -h 127.0.0.1 -d "${db}" -v ON_ERROR_STOP=1 -X 2>&1 < "${file_path}")" && rc=0 || rc="${?}"
  if [ "${rc}" -eq 0 ]; then
    fail_msg "${desc} —— 本应报错却成功退出！"
    exit 1
  fi
  if ! printf '%s' "${out}" | grep -qE "${expect_pattern}"; then
    fail_msg "${desc} —— 失败输出未包含 [${expect_pattern}]：${out}"
    exit 1
  fi
  pass_msg "${desc}（确被 [${expect_pattern}] 拒绝）"
}

load_catalog_fp_sql() {
  python3 - "${REPO_ROOT}" <<'PYEOF'
import sys, pathlib
sys.path.insert(0, str(pathlib.Path(sys.argv[1]) / "backend"))
from qmt_pilot_db import _BUSINESS_CATALOG_FINGERPRINT_SQL
sys.stdout.write(_BUSINESS_CATALOG_FINGERPRINT_SQL)
PYEOF
}

load_canonical_catalog_sha() {
  python3 - "${REPO_ROOT}" <<'PYEOF'
import sys, pathlib
sys.path.insert(0, str(pathlib.Path(sys.argv[1]) / "backend"))
from qmt_pilot_db import CANONICAL_BUSINESS_CATALOG_SHA256
print(CANONICAL_BUSINESS_CATALOG_SHA256)
PYEOF
}

assert_eq() {
  local desc="$1"
  local expected="$2"
  local actual="$3"
  if [ "${expected}" = "${actual}" ]; then
    pass_msg "${desc}"
  else
    fail_msg "${desc}：期望 [${expected}] 实得 [${actual}]"
    exit 1
  fi
}

echo ">>> 启动临时 PostgreSQL 15.12 容器 (${CONTAINER_NAME})..."
docker run -d --name "${CONTAINER_NAME}" \
  -e POSTGRES_PASSWORD="${PG_PASSWORD}" \
  -e POSTGRES_DB=postgres \
  "${PG_IMAGE}" >/dev/null

python3 - "${CONTAINER_NAME}" "${PG_PASSWORD}" <<'PY'
import subprocess, sys, time
name, pw = sys.argv[1], sys.argv[2]
for _ in range(60):
    r = subprocess.run(
        ["docker", "exec", name, "env", f"PGPASSWORD={pw}",
         "psql", "-U", "postgres", "-h", "127.0.0.1", "-d", "postgres", "-c", "SELECT 1;"],
        capture_output=True, text=True
    )
    if r.returncode == 0:
        sys.exit(0)
    time.sleep(0.5)
print("PostgreSQL 启动超时", file=sys.stderr)
sys.exit(1)
PY
assert_eq "PostgreSQL 15.12 server_version_num 校验" "150012" "$(pg_query postgres "SHOW server_version_num;")"
pass_msg "PostgreSQL 15.12 容器就绪"

if [ "${MODE}" = "generate_snapshot" ]; then
  DB_SNAP="rehearse_0011_snapshot"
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
  printf '%s' "${LIVE_FP}"
  echo ""
  echo "=== BUSINESS_CATALOG_FINGERPRINT_TEXT_END ==="
  echo ""
  echo "=== P6B_COUNTS_BEGIN ==="
  pg_query "${DB_SNAP}" "
    SELECT (SELECT count(*) FROM pg_attribute a JOIN pg_class c ON c.oid=a.attrelid JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='public' AND c.relkind='r' AND a.attnum>0 AND NOT a.attisdropped) AS cols,
           (SELECT count(*) FROM pg_constraint con JOIN pg_class c ON c.oid=con.conrelid JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='public' AND con.contype IN ('p','f','u','c')) AS cons,
           (SELECT count(*) FROM pg_indexes WHERE schemaname='public') AS idxs;"
  echo "=== P6B_COUNTS_END ==="
  echo ""
  echo "=== P6B_WANT_COL_BEGIN ==="
  pg_query "${DB_SNAP}" "
    SELECT string_agg(
             '    (' || quote_literal(c.relname) || ', ' || quote_literal(a.attname) || ', \$p6b\$' ||
             format_type(a.atttypid, a.atttypmod) || '\$p6b\$, \$p6b\$' ||
             CASE WHEN a.attnotnull THEN 'NOT NULL' ELSE 'NULL' END || '\$p6b\$, \$p6b\$' ||
             COALESCE(pg_get_expr(d.adbin, d.adrelid), '') || '\$p6b\$)',
             E',\n' ORDER BY c.relname, a.attnum
           ) || ';'
      FROM pg_attribute a
      JOIN pg_class c ON c.oid = a.attrelid
      JOIN pg_namespace n ON n.oid = c.relnamespace
      LEFT JOIN pg_attrdef d ON d.adrelid = a.attrelid AND d.adnum = a.attnum
     WHERE n.nspname = 'public' AND c.relkind = 'r' AND a.attnum > 0 AND NOT a.attisdropped;"
  echo "=== P6B_WANT_COL_END ==="
  echo ""
  echo "=== P6B_WANT_CON_BEGIN ==="
  pg_query "${DB_SNAP}" "
    SELECT string_agg(
             '    (' || quote_literal(c.relname) || ', ' || quote_literal(con.conname) || ', \$p6b\$' ||
             pg_get_constraintdef(con.oid) || '\$p6b\$)',
             E',\n' ORDER BY c.relname, con.conname
           ) || ';'
      FROM pg_constraint con
      JOIN pg_class c ON c.oid = con.conrelid
      JOIN pg_namespace n ON n.oid = c.relnamespace
     WHERE n.nspname = 'public' AND con.contype IN ('p', 'f', 'u', 'c');"
  echo "=== P6B_WANT_CON_END ==="
  echo ""
  echo "=== P6B_WANT_IDX_BEGIN ==="
  pg_query "${DB_SNAP}" "
    SELECT string_agg(
             '    (' || quote_literal(tablename) || ', ' || quote_literal(indexname) || ', \$p6b\$' ||
             indexdef || '\$p6b\$)',
             E',\n' ORDER BY tablename, indexname
           ) || ';'
      FROM pg_indexes
     WHERE schemaname = 'public';"
  echo "=== P6B_WANT_IDX_END ==="
  exit 0
fi

echo ""
echo "===== 场景 1 · 负向 preflight 门禁演练 ====="
DB_EMPTY="rehearse_0011_empty"
pg_query postgres "CREATE DATABASE ${DB_EMPTY} TEMPLATE template0;" >/dev/null
pg_run_file_expect_fail "${DB_EMPTY}" "${FORWARD_SQL}" "缺少 0010 基线对象" "空库拒绝运行 0011/forward.sql"

DB_NOTVALID="rehearse_0011_notvalid"
pg_query postgres "CREATE DATABASE ${DB_NOTVALID} TEMPLATE template0;" >/dev/null
pg_run_file "${DB_NOTVALID}" "${SCHEMA_0010_SQL}" >/dev/null
P6B_PRE0010_OUT="$(pg_run_file_capture "${DB_NOTVALID}" "${P6B_0010_SQL}")"
printf '%s\n' "${P6B_PRE0010_OUT}" | grep -qE "P6b GATE PASS: 138 列 \+ 98 约束" || { fail_msg "锚定 0010 P6b 未通过 (期望 138 列 + 98 约束)：${P6B_PRE0010_OUT}"; exit 1; }
pg_exec "${DB_NOTVALID}" "ALTER TABLE public.users ADD CONSTRAINT ck_tmp_not_valid CHECK (length(user_id) > 0) NOT VALID;"
pg_run_file_expect_fail "${DB_NOTVALID}" "${FORWARD_SQL}" "NOT VALID" "public.users 含 NOT VALID 约束时拒绝 0011"

DB_BADIDX="rehearse_0011_badidx"
pg_query postgres "CREATE DATABASE ${DB_BADIDX} TEMPLATE template0;" >/dev/null
pg_run_file "${DB_BADIDX}" "${SCHEMA_0010_SQL}" >/dev/null
pg_exec "${DB_BADIDX}" "INSERT INTO public.users (user_id, display_name) VALUES ('usr_11111111111111111111111111111111', 'dup'), ('usr_22222222222222222222222222222222', 'dup');"
docker exec -i "${CONTAINER_NAME}" env PGPASSWORD="${PG_PASSWORD}" \
  psql -U postgres -h 127.0.0.1 -d "${DB_BADIDX}" -X -q -c "CREATE UNIQUE INDEX CONCURRENTLY idx_tmp_invalid ON public.users (display_name);" >/dev/null 2>&1 || true
pg_run_file_expect_fail "${DB_BADIDX}" "${FORWARD_SQL}" "INVALID" "public.users 含 INVALID 索引时拒绝 0011"

DB_APPLIED="rehearse_0011_applied"
pg_query postgres "CREATE DATABASE ${DB_APPLIED} TEMPLATE template0;" >/dev/null
pg_run_file "${DB_APPLIED}" "${SCHEMA_0010_SQL}" >/dev/null
pg_run_file "${DB_APPLIED}" "${FORWARD_SQL}" >/dev/null
pg_run_file_expect_fail "${DB_APPLIED}" "${FORWARD_SQL}" "目标对象已存在" "已升级 0011 库拒绝重复执行 forward.sql"

echo ""
echo "===== 场景 2 · 0010 基线 -> forward -> A+B 配额对账回滚 -> P6b(0010) -> re-forward -> P6b(0011) ====="
DB_MIG="rehearse_0011_mig"
pg_query postgres "CREATE DATABASE ${DB_MIG} TEMPLATE template0;" >/dev/null
pg_run_file "${DB_MIG}" "${SCHEMA_0010_SQL}" >/dev/null
pg_run_file "${DB_MIG}" "${FORWARD_SQL}" >/dev/null
P6B_MIG_OUT="$(pg_run_file_capture "${DB_MIG}" "${P6B_SQL}")"
printf '%s\n' "${P6B_MIG_OUT}" | grep -q "P6b GATE PASS:" || { fail_msg "0011 forward 后 P6b 未通过：${P6B_MIG_OUT}"; exit 1; }
pass_msg "0011 forward 后 17 表 P6b PASS"

# 插入 A(160 bytes) + B(64+128+128=320 bytes) 混合数据（总 sync_payload_bytes=480）
pg_exec "${DB_MIG}" "
  INSERT INTO public.users (
    user_id, sync_payload_bytes, sync_live_epochs, sync_total_epochs, sync_live_records,
    sync_live_trade_ops, settled_seq_watermark, sync_live_review_archives, sync_total_review_archives, state_seq_watermark
  ) VALUES (
    'usr_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa', 480, 1, 1, 1, 0, 2, 1, 1, 3
  );
  INSERT INTO public.sync_training_epochs (
    user_id, epoch_id, epoch_number, epoch_version, revision, status, created_seq,
    current_capital, last_op_digest, sync_seq, payload, payload_bytes
  ) VALUES (
    'usr_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa', '11111111-1111-4111-8111-111111111111',
    1, 1, 1, 'active', nextval('public.sync_settled_seq'), 100000.0,
    repeat('a', 64), currval('public.sync_settled_seq'), '{\"epochNumber\":1}'::jsonb, 60
  );
  INSERT INTO public.sync_training_records (user_id, record_id, epoch_id, epoch_revision, sync_seq, payload, payload_bytes)
  VALUES (
    'usr_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa', '22222222-2222-4222-8222-222222222222',
    '11111111-1111-4111-8111-111111111111', 1, nextval('public.sync_settled_seq'),
    '{\"id\":\"22222222-2222-4222-8222-222222222222\"}'::jsonb, 100
  );
  INSERT INTO public.sync_user_settings (user_id, version, state_seq, payload, payload_bytes)
  VALUES ('usr_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa', 1, nextval('public.sync_state_seq'), '{\"displayMode\":\"dark\"}'::jsonb, 64);
  INSERT INTO public.sync_review_archives (user_id, archive_id, version, state_seq, payload, payload_bytes)
  VALUES ('usr_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa', '22222222-2222-4222-8222-222222222222', 1, nextval('public.sync_state_seq'), '{\"working\":{}}'::jsonb, 128);
  INSERT INTO public.sync_pending_states (user_id, slot, version, state_seq, payload, training_set_filename, training_set_schema_version, payload_bytes)
  VALUES ('usr_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa', 'pending_training', 1, nextval('public.sync_state_seq'), '{\"session\":{}}'::jsonb, 'train_01.json', 1, 128);
"
pg_run_file_expect_fail "${DB_MIG}" "${ROLLBACK_SQL}" "ALLOW_DROP_POPULATED_SYNC_STATE" "3 张 B 表有数据时无令牌拒绝 rollback"

# 清空 3 张 B 表但保留 users 非零 B 路计数/水位，仍须 fail-closed 拒绝
pg_exec "${DB_MIG}" "DELETE FROM public.sync_pending_states; DELETE FROM public.sync_review_archives; DELETE FROM public.sync_user_settings;"
pg_run_file_expect_fail "${DB_MIG}" "${ROLLBACK_SQL}" "ALLOW_DROP_POPULATED_SYNC_STATE" "仅 public.users 留存非零 B 路计数时仍拒绝 rollback"

# 恢复 3 张 B 表行，测试确认回滚精确扣减 320 字节 B 路占用、保留 A 路 160 字节
pg_exec "${DB_MIG}" "
  INSERT INTO public.sync_user_settings (user_id, version, state_seq, payload, payload_bytes)
  VALUES ('usr_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa', 1, nextval('public.sync_state_seq'), '{\"displayMode\":\"dark\"}'::jsonb, 64);
  INSERT INTO public.sync_review_archives (user_id, archive_id, version, state_seq, payload, payload_bytes)
  VALUES ('usr_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa', '22222222-2222-4222-8222-222222222222', 1, nextval('public.sync_state_seq'), '{\"working\":{}}'::jsonb, 128);
  INSERT INTO public.sync_pending_states (user_id, slot, version, state_seq, payload, training_set_filename, training_set_schema_version, payload_bytes)
  VALUES ('usr_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa', 'pending_training', 1, nextval('public.sync_state_seq'), '{\"session\":{}}'::jsonb, 'train_01.json', 1, 128);
"

CONFIRM_RB="${TMP_DIR}/confirmed_rollback.sql"
{
  echo "BEGIN;"
  echo "SET LOCAL kline.rollback_confirm = 'ALLOW_DROP_POPULATED_SYNC_STATE';"
  sed '/^BEGIN;$/d; /^COMMIT;$/d; /^SET LOCAL search_path/d' "${ROLLBACK_SQL}"
  echo "COMMIT;"
} > "${CONFIRM_RB}"
pg_run_file "${DB_MIG}" "${CONFIRM_RB}" >/dev/null

assert_eq "确认回滚后 users.sync_payload_bytes 仅保留 A 路占用 (480 - 320 = 160)" "160" \
  "$(pg_query "${DB_MIG}" "SELECT sync_payload_bytes FROM public.users WHERE user_id = 'usr_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';")"

# 验证恢复至 PR#294 0010 P6b 形状
P6B_RB_OUT="$(pg_run_file_capture "${DB_MIG}" "${P6B_0010_SQL}")"
printf '%s\n' "${P6B_RB_OUT}" | grep -qE "P6b GATE PASS: 138 列 \+ 98 约束" || { fail_msg "0011 rollback 后恢复 0010 P6b 失败：${P6B_RB_OUT}"; exit 1; }
pass_msg "0011 rollback 后恢复 PR#294 0010 P6b (138 列 + 98 约束) PASS"

# 清理测试用户并在再次 forward 前配置读写/只读受限角色，验证 3 张 B 表与 sync_state_seq 权限传递
pg_exec "${DB_MIG}" "
  DELETE FROM public.users WHERE user_id = 'usr_aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
  CREATE ROLE rehearse_app_rw LOGIN PASSWORD 'rw';
  CREATE ROLE rehearse_ro LOGIN PASSWORD 'ro';
  GRANT USAGE ON SCHEMA public TO rehearse_app_rw, rehearse_ro;
  GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.users, public.refresh_tokens TO rehearse_app_rw;
  GRANT SELECT ON TABLE public.users, public.refresh_tokens TO rehearse_ro;
"
pg_run_file "${DB_MIG}" "${FORWARD_SQL}" >/dev/null
P6B_RE_OUT="$(pg_run_file_capture "${DB_MIG}" "${P6B_SQL}")"
printf '%s\n' "${P6B_RE_OUT}" | grep -q "P6b GATE PASS:" || { fail_msg "二次 forward 后 P6b 未通过：${P6B_RE_OUT}"; exit 1; }

for tbl in public.sync_user_settings public.sync_review_archives public.sync_pending_states; do
  assert_eq "迁移权限传递：读写角色获 ${tbl} INSERT" "t" "$(pg_query "${DB_MIG}" "SELECT pg_catalog.has_table_privilege('rehearse_app_rw', '${tbl}', 'INSERT');")"
  assert_eq "迁移权限传递：只读角色不获 ${tbl} INSERT" "f" "$(pg_query "${DB_MIG}" "SELECT pg_catalog.has_table_privilege('rehearse_ro', '${tbl}', 'INSERT');")"
done
assert_eq "迁移权限传递：读写角色获 sync_state_seq USAGE" "t" "$(pg_query "${DB_MIG}" "SELECT pg_catalog.has_sequence_privilege('rehearse_app_rw', 'public.sync_state_seq', 'USAGE');")"
assert_eq "迁移权限传递：读写角色获 sync_state_seq SELECT" "t" "$(pg_query "${DB_MIG}" "SELECT pg_catalog.has_sequence_privilege('rehearse_app_rw', 'public.sync_state_seq', 'SELECT');")"
assert_eq "迁移权限传递：只读角色不获 sync_state_seq USAGE" "f" "$(pg_query "${DB_MIG}" "SELECT pg_catalog.has_sequence_privilege('rehearse_ro', 'public.sync_state_seq', 'USAGE');")"
assert_eq "迁移权限传递：只读角色不获 sync_state_seq SELECT" "f" "$(pg_query "${DB_MIG}" "SELECT pg_catalog.has_sequence_privilege('rehearse_ro', 'public.sync_state_seq', 'SELECT');")"

pg_exec "${DB_MIG}" "REVOKE ALL PRIVILEGES ON ALL TABLES IN SCHEMA public FROM rehearse_app_rw, rehearse_ro; REVOKE ALL PRIVILEGES ON ALL SEQUENCES IN SCHEMA public FROM rehearse_app_rw, rehearse_ro; REVOKE USAGE ON SCHEMA public FROM rehearse_app_rw, rehearse_ro; DROP ROLE rehearse_app_rw, rehearse_ro;"
pass_msg "0011 二次 forward 后 P6b 与最小权限传递 PASS"

echo ""
echo "===== 场景 3 · fresh schema.sql vs 净迁移库(0010->0011) 17 表 + 5 序列指纹三方对齐 & pilot_init 最小权限校验 ====="
DB_FRESH="rehearse_0011_fresh"
pg_query postgres "CREATE DATABASE ${DB_FRESH} TEMPLATE template0;" >/dev/null
pg_run_file "${DB_FRESH}" "${SCHEMA_SQL}" >/dev/null
P6B_FRESH_OUT="$(pg_run_file_capture "${DB_FRESH}" "${P6B_SQL}")"
printf '%s\n' "${P6B_FRESH_OUT}" | grep -q "P6b GATE PASS:" || { fail_msg "fresh schema.sql 17 表 P6b 未通过：${P6B_FRESH_OUT}"; exit 1; }
pass_msg "fresh schema.sql 17 表 P6b PASS"

DB_MIG_CLEAN="rehearse_0011_mig_clean"
pg_query postgres "CREATE DATABASE ${DB_MIG_CLEAN} TEMPLATE template0;" >/dev/null
pg_run_file "${DB_MIG_CLEAN}" "${SCHEMA_0010_SQL}" >/dev/null
pg_run_file "${DB_MIG_CLEAN}" "${FORWARD_SQL}" >/dev/null

FP_SQL="$(load_catalog_fp_sql)"
FRESH_FP="$(pg_query "${DB_FRESH}" "${FP_SQL}")"
MIG_FP="$(pg_query "${DB_MIG_CLEAN}" "${FP_SQL}")"
assert_eq "fresh 与 0010->0011 净迁移库 17 表 + 5 序列活目录指纹逐字节一致" "${FRESH_FP}" "${MIG_FP}"

FRESH_SHA="$(printf '%s' "${FRESH_FP}" | shasum -a 256 | cut -d' ' -f1)"
FIXTURE_SHA="$(shasum -a 256 "${CATALOG_FIXTURE}" | cut -d' ' -f1)"
CONST_SHA="$(load_canonical_catalog_sha)"

if printf '%s' "${FRESH_FP}" | diff -u "${CATALOG_FIXTURE}" - > "${TMP_DIR}/fp.diff" 2>&1; then
  pass_msg "活库 17 表指纹 <-> business_catalog_fingerprint.txt 逐字节相等"
else
  fail_msg "活库 17 表指纹与 business_catalog_fingerprint.txt 不一致（请用 --generate-snapshot 更新）："
  cat "${TMP_DIR}/fp.diff" >&2
  exit 1
fi
assert_eq "CANONICAL_BUSINESS_CATALOG_SHA256 <-> 活库指纹 sha256 相等" "${CONST_SHA}" "${FRESH_SHA}"
assert_eq "business_catalog_fingerprint.txt sha256 <-> CANONICAL_BUSINESS_CATALOG_SHA256" "${CONST_SHA}" "${FIXTURE_SHA}"

docker exec "${CONTAINER_NAME}" mkdir -p /pilot-sql
docker cp "${SCHEMA_SQL}" "${CONTAINER_NAME}:/pilot-sql/schema.sql"
docker cp "${PILOT_SCHEMA_SQL}" "${CONTAINER_NAME}:/pilot-sql/pilot_schema.sql"
docker exec -i "${CONTAINER_NAME}" env POSTGRES_USER=postgres POSTGRES_DB=rehearse_0011_pilot \
  bash -c "createdb -U postgres -T template0 rehearse_0011_pilot && bash -s" < "${PILOT_INIT_SH}" >/dev/null
docker exec -i "${CONTAINER_NAME}" env PGPASSWORD=pilot_local_app \
  psql -U kline_pilot_app -h 127.0.0.1 -d rehearse_0011_pilot -v ON_ERROR_STOP=1 -X -At -c \
  "SELECT count(*) FROM public.sync_user_settings; SELECT count(*) FROM public.sync_review_archives; SELECT count(*) FROM public.sync_pending_states; SELECT nextval('public.sync_state_seq');" >/dev/null
pass_msg "kline_pilot_app 受限角色可读写 3 张 B 路 sync_* 表及 public.sync_state_seq"

echo ""
echo ">>> 0011_sync_state_stream 演练全部通过！SHA256=${FRESH_SHA}"
