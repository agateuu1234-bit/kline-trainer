#!/usr/bin/env bash
# rehearse.sh —— migration 0009_apple_auth_and_outbox 真库演练与 10 表快照工具
#
# 用法：
#   ./rehearse.sh                      全量真库演练（pre-0009 a145a51e -> forward -> 约束/加密核验 -> 两级回滚守卫 -> 保留邮箱用户的确认回滚 -> a145a51e P6b -> re-forward -> HEAD P6b + 10 表指纹三方对齐）
#   ./rehearse.sh --generate-snapshot  辅助：从 HEAD schema.sql 建库导出 10 表指纹与 P6b 定义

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

PRE_0009_SHA="a145a51e"
POST_0009_SHA="649d7efc89defc43f0b10eea3e38976e5955e3d7"
PG_IMAGE="postgres:15.12"
CONTAINER_NAME="kline-rehearse-0009-${$}-$(date +%s)"
PG_PASSWORD="rehearse_0009_${$}"

for f in "${FORWARD_SQL}" "${ROLLBACK_SQL}"; do
  if [ ! -f "${f}" ]; then
    echo "[FAIL] 找不到文件：${f}"
    exit 1
  fi
done

if ! git -C "${REPO_ROOT}" cat-file -e "${PRE_0009_SHA}^{commit}" 2>/dev/null; then
  echo "[FAIL] 仓库中找不到 pre-0009 提交 ${PRE_0009_SHA}"
  exit 1
fi
if ! git -C "${REPO_ROOT}" cat-file -e "${POST_0009_SHA}^{commit}" 2>/dev/null; then
  echo "[FAIL] 仓库中找不到 post-0009 提交 ${POST_0009_SHA}"
  exit 1
fi

TMP_DIR="$(mktemp -d)"

P6B_SQL="${TMP_DIR}/p6b_0009.sql"
SCHEMA_SQL="${TMP_DIR}/schema_0009.sql"
CATALOG_FIXTURE="${TMP_DIR}/catalog_0009.txt"
QMT_PILOT_DB_0009_PY="${TMP_DIR}/qmt_pilot_db_0009.py"

git -C "${REPO_ROOT}" show "${POST_0009_SHA}:docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql" > "${P6B_SQL}"
git -C "${REPO_ROOT}" show "${POST_0009_SHA}:backend/sql/schema.sql" > "${SCHEMA_SQL}"
git -C "${REPO_ROOT}" show "${POST_0009_SHA}:backend/tests/fixtures/business_catalog_fingerprint.txt" > "${CATALOG_FIXTURE}"
git -C "${REPO_ROOT}" show "${POST_0009_SHA}:backend/qmt_pilot_db.py" > "${QMT_PILOT_DB_0009_PY}"

for f in "${P6B_SQL}" "${SCHEMA_SQL}" "${CATALOG_FIXTURE}" "${QMT_PILOT_DB_0009_PY}"; do
  if [ ! -s "${f}" ]; then
    echo "[FAIL] 无法从 ${POST_0009_SHA} 提取基线文件：${f}"
    exit 1
  fi
done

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
  local db="${1}" file_path="${2}" pgopts="${3:-}"
  if [ -n "${pgopts}" ]; then
    docker exec -i -e PGPASSWORD="${PG_PASSWORD}" -e PGOPTIONS="${pgopts}" "${CONTAINER_NAME}" \
      psql -U postgres -h 127.0.0.1 -d "${db}" -v ON_ERROR_STOP=1 -f - < "${file_path}"
  else
    docker exec -i -e PGPASSWORD="${PG_PASSWORD}" "${CONTAINER_NAME}" \
      psql -U postgres -h 127.0.0.1 -d "${db}" -v ON_ERROR_STOP=1 -f - < "${file_path}"
  fi
}

pg_run_file_capture() {
  local db="${1}" file_path="${2}" pgopts="${3:-}"
  if [ -n "${pgopts}" ]; then
    docker exec -i -e PGPASSWORD="${PG_PASSWORD}" -e PGOPTIONS="${pgopts}" "${CONTAINER_NAME}" \
      psql -U postgres -h 127.0.0.1 -d "${db}" -v ON_ERROR_STOP=1 -f - < "${file_path}" 2>&1
  else
    docker exec -i -e PGPASSWORD="${PG_PASSWORD}" "${CONTAINER_NAME}" \
      psql -U postgres -h 127.0.0.1 -d "${db}" -v ON_ERROR_STOP=1 -f - < "${file_path}" 2>&1
  fi
}

assert_file_rejects() {
  local desc="${1}" db="${2}" file_path="${3}" expect1="${4}" pgopts="${5:-}"
  local out rc
  if [ -n "${pgopts}" ]; then
    out=$(docker exec -i -e PGPASSWORD="${PG_PASSWORD}" -e PGOPTIONS="${pgopts}" "${CONTAINER_NAME}" \
            psql -U postgres -h 127.0.0.1 -d "${db}" -v ON_ERROR_STOP=1 -v VERBOSITY=verbose -f - < "${file_path}" 2>&1) && rc=0 || rc="${?}"
  else
    out=$(docker exec -i -e PGPASSWORD="${PG_PASSWORD}" "${CONTAINER_NAME}" \
            psql -U postgres -h 127.0.0.1 -d "${db}" -v ON_ERROR_STOP=1 -v VERBOSITY=verbose -f - < "${file_path}" 2>&1) && rc=0 || rc="${?}"
  fi
  if [ "${rc}" -eq 0 ]; then
    fail_msg "${desc} —— 本应报错却成功退出！"
    exit 1
  fi
  if ! printf '%s' "${out}" | grep -qE "${expect1}"; then
    fail_msg "${desc} —— 失败输出未包含 [${expect1}]：${out}"
    exit 1
  fi
  pass_msg "${desc}（确被 [${expect1}] 拒绝）"
}

assert_sql_rejects() {
  local desc="${1}" db="${2}" sql="${3}" expect1="${4}"
  local out rc
  out=$(printf '%s\n' "${sql}" | docker exec -i -e PGPASSWORD="${PG_PASSWORD}" "${CONTAINER_NAME}" \
          psql -U postgres -h 127.0.0.1 -d "${db}" -v ON_ERROR_STOP=1 -v VERBOSITY=verbose 2>&1) && rc=0 || rc="${?}"
  if [ "${rc}" -eq 0 ]; then
    fail_msg "${desc} —— 本应报错却成功退出！"
    exit 1
  fi
  if ! printf '%s' "${out}" | grep -qE "${expect1}"; then
    fail_msg "${desc} —— 失败输出未包含 [${expect1}]：${out}"
    exit 1
  fi
  pass_msg "${desc}（确被 [${expect1}] 拒绝）"
}

load_catalog_fp_sql() {
  python3 - "${QMT_PILOT_DB_0009_PY}" <<'PYEOF'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("qmt_pilot_db_0009", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
assert spec.loader is not None
spec.loader.exec_module(mod)
sys.stdout.write(mod._BUSINESS_CATALOG_FINGERPRINT_SQL)
PYEOF
}

load_canonical_catalog_sha() {
  python3 - "${QMT_PILOT_DB_0009_PY}" <<'PYEOF'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("qmt_pilot_db_0009", sys.argv[1])
mod = importlib.util.module_from_spec(spec)
assert spec.loader is not None
spec.loader.exec_module(mod)
print(mod.CANONICAL_BUSINESS_CATALOG_SHA256)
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
  echo "===== 生成 HEAD 10 表活目录指纹与完整 P6b 快照定义 ====="

  DB_SNAP="rehearse_0009_snapshot"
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
    FROM pg_indexes
    WHERE schemaname = 'public'
    ORDER BY tablename, indexname;
  "
  exit 0
fi

PRE_0009_SCHEMA="${TMP_DIR}/pre_0009_schema.sql"
PRE_0009_P6B="${TMP_DIR}/pre_0009_p6b.sql"
git -C "${REPO_ROOT}" show "${PRE_0009_SHA}:backend/sql/schema.sql" > "${PRE_0009_SCHEMA}"
git -C "${REPO_ROOT}" show "${PRE_0009_SHA}:docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql" > "${PRE_0009_P6B}"

echo ""
echo "===== 场景 1 · fail-closed 前置守卫 ====="
DB_DRIFT="rehearse_0009_drift"
pg_query postgres "CREATE DATABASE ${DB_DRIFT} TEMPLATE template0;" >/dev/null
pg_run_file "${DB_DRIFT}" "${PRE_0009_SCHEMA}" >/dev/null
pg_exec "${DB_DRIFT}" >/dev/null <<'SQL'
CREATE TABLE public.user_identities (id int);
SQL
assert_file_rejects "目标表 user_identities 已存在时 forward.sql fail-closed 阻断" \
  "${DB_DRIFT}" "${FORWARD_SQL}" "already exist"

DB_DRIFT_CON="rehearse_0009_drift_con"
pg_query postgres "CREATE DATABASE ${DB_DRIFT_CON} TEMPLATE template0;" >/dev/null
pg_run_file "${DB_DRIFT_CON}" "${PRE_0009_SCHEMA}" >/dev/null
pg_exec "${DB_DRIFT_CON}" >/dev/null <<'SQL'
ALTER TABLE public.users ADD CONSTRAINT ck_users_drift CHECK (length(user_id) > 0);
SQL
assert_file_rejects "public.users 约束漂移时 forward.sql fail-closed 阻断" \
  "${DB_DRIFT_CON}" "${FORWARD_SQL}" "0009 preflight failed: drifted public.users constraints"

DB_DRIFT_NOT_VALID="rehearse_0009_drift_not_valid"
pg_query postgres "CREATE DATABASE ${DB_DRIFT_NOT_VALID} TEMPLATE template0;" >/dev/null
pg_run_file "${DB_DRIFT_NOT_VALID}" "${PRE_0009_SCHEMA}" >/dev/null
pg_exec "${DB_DRIFT_NOT_VALID}" >/dev/null <<'SQL'
ALTER TABLE public.users ADD CONSTRAINT ck_users_not_valid_email CHECK (email IS NOT NULL) NOT VALID;
SQL
assert_file_rejects "public.users 存在额外 NOT VALID 约束时 forward.sql fail-closed 阻断" \
  "${DB_DRIFT_NOT_VALID}" "${FORWARD_SQL}" "0009 preflight failed: drifted public.users constraints"

DB_DRIFT_IDX="rehearse_0009_drift_idx"
pg_query postgres "CREATE DATABASE ${DB_DRIFT_IDX} TEMPLATE template0;" >/dev/null
pg_run_file "${DB_DRIFT_IDX}" "${PRE_0009_SCHEMA}" >/dev/null
pg_exec "${DB_DRIFT_IDX}" >/dev/null <<'SQL'
DROP INDEX public.uq_users_email_lower;
CREATE INDEX uq_users_email_lower ON public.users (lower(email));
SQL
assert_file_rejects "uq_users_email_lower 索引漂移时 forward.sql fail-closed 阻断" \
  "${DB_DRIFT_IDX}" "${FORWARD_SQL}" "0009 preflight failed: drifted public.users indexes"

DB_DRIFT_RT_FK="rehearse_0009_drift_rt_fk"
pg_query postgres "CREATE DATABASE ${DB_DRIFT_RT_FK} TEMPLATE template0;" >/dev/null
pg_run_file "${DB_DRIFT_RT_FK}" "${PRE_0009_SCHEMA}" >/dev/null
pg_exec "${DB_DRIFT_RT_FK}" >/dev/null <<'SQL'
ALTER TABLE public.refresh_tokens DROP CONSTRAINT refresh_tokens_user_id_fkey;
ALTER TABLE public.refresh_tokens
    ADD CONSTRAINT refresh_tokens_user_id_fkey
    FOREIGN KEY (user_id) REFERENCES public.users(user_id) ON DELETE RESTRICT;
SQL
assert_file_rejects "refresh_tokens FK 丢失 ON DELETE CASCADE 时 forward.sql fail-closed 阻断" \
  "${DB_DRIFT_RT_FK}" "${FORWARD_SQL}" "0009 preflight failed: missing or drifted public.refresh_tokens ON DELETE CASCADE FK"

DB_DRIFT_IDX_INVALID="rehearse_0009_drift_idx_invalid"
pg_query postgres "CREATE DATABASE ${DB_DRIFT_IDX_INVALID} TEMPLATE template0;" >/dev/null
pg_run_file "${DB_DRIFT_IDX_INVALID}" "${PRE_0009_SCHEMA}" >/dev/null
pg_exec "${DB_DRIFT_IDX_INVALID}" >/dev/null <<'SQL'
UPDATE pg_index
   SET indisvalid = false
 WHERE indexrelid = 'public.uq_users_email_lower'::regclass;
SQL
assert_file_rejects "uq_users_email_lower 处于 INVALID 时 forward.sql fail-closed 阻断" \
  "${DB_DRIFT_IDX_INVALID}" "${FORWARD_SQL}" "0009 preflight failed: drifted public.users indexes"

echo ""
echo "===== 场景 2 · pre-0009 (${PRE_0009_SHA}) -> forward -> 约束核验 -> 两级回滚守卫 -> 确认回滚 -> re-forward ====="
DB_MIG="rehearse_0009_mig"
pg_query postgres "CREATE DATABASE ${DB_MIG} TEMPLATE template0;" >/dev/null
pg_run_file "${DB_MIG}" "${PRE_0009_SCHEMA}" >/dev/null
pg_exec "${DB_MIG}" >/dev/null <<'SQL'
INSERT INTO public.training_sets (stock_code, stock_name, start_datetime, end_datetime, schema_version, file_path, content_hash)
VALUES ('000001.SZ', '000001.SZ', 1756656000, 1777996799, 3, '000001.SZ_1756656000.zip', 'd05c7a27'),
       ('600519.SH', '600519.SH', 1762099200, 1782835199, 3, '600519.SH_1762099200.zip', '3ed63584');

INSERT INTO public.users (user_id, email, password_hash, display_name)
VALUES ('usr_11111111111111111111111111111111', 'keep@example.com', 'scrypt$n=16384$r=8$p=1$abcd$efgh', 'Keeper');

INSERT INTO public.refresh_tokens (token_hash, user_id, family_id, expires_at)
VALUES ('1111111111111111111111111111111111111111111111111111111111111111',
        'usr_11111111111111111111111111111111',
        'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'::uuid,
        NOW() + interval '7 days');

INSERT INTO public.user_training_sets (user_id, training_set_id, status, lease_id, leased_at, lease_expires_at)
SELECT 'usr_11111111111111111111111111111111', id, 'reserved', 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'::uuid, NOW(), NOW() + interval '10 minutes'
FROM public.training_sets WHERE stock_code = '000001.SZ';

CREATE ROLE rehearse_app_role LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT NOREPLICATION PASSWORD 'rehearse_app_pw';
CREATE ROLE rehearse_ro_role  LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT NOREPLICATION PASSWORD 'rehearse_ro_pw';
GRANT CONNECT ON DATABASE rehearse_0009_mig TO rehearse_app_role, rehearse_ro_role;
GRANT USAGE ON SCHEMA public TO rehearse_app_role, rehearse_ro_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE
    public.stocks, public.klines, public.stock_coverage,
    public.training_sets, public.user_training_sets,
    public.users, public.refresh_tokens
    TO rehearse_app_role;
GRANT USAGE, SELECT ON SEQUENCE public.klines_id_seq, public.training_sets_id_seq TO rehearse_app_role;
GRANT SELECT ON TABLE public.users, public.refresh_tokens TO rehearse_ro_role;
SQL

pg_run_file "${DB_MIG}" "${FORWARD_SQL}" >/dev/null
pass_msg "0009/forward.sql 前向迁移成功"

# 必须用受限非属主 runtime role 验证 staged grant 自动传播（邮箱登录读 user_identities + challenge 清理 + 只读角色未越权）
APP_ROLE_OUT="$(docker exec -i -e PGPASSWORD=rehearse_app_pw "${CONTAINER_NAME}" \
  psql -U rehearse_app_role -h 127.0.0.1 -d "${DB_MIG}" -v ON_ERROR_STOP=1 -q -tA <<SQL
SELECT count(*) FROM public.user_identities;
INSERT INTO public.apple_auth_challenges (nonce_hash, purpose, user_id, expires_at)
VALUES ('eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee', 'login', NULL, NOW() + interval '5 minutes');
DELETE FROM public.apple_auth_challenges
 WHERE nonce_hash = 'eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee';
INSERT INTO public.user_identities (user_id, provider, provider_subject, revocation_credentials)
VALUES ('usr_11111111111111111111111111111111', 'apple', 'sub_role_check', '{"com.kline.app":"v1:k2026:AAAAAAAAAAAAAAAA:BBBBBBBBBBBBBBBBBBBBBBBB"}'::jsonb);
DELETE FROM public.user_identities WHERE user_id = 'usr_11111111111111111111111111111111';
INSERT INTO public.apple_revocation_outbox (id, user_id, apple_client_id, token_ciphertext, status, next_retry_at)
VALUES ('12121212-1212-4121-8121-121212121212'::uuid, 'usr_11111111111111111111111111111111', 'com.kline.app', 'v1:k2026:AAAAAAAAAAAAAAAA:BBBBBBBBBBBBBBBBBBBBBBBB', 'pending_retry', NOW());
DELETE FROM public.apple_revocation_outbox WHERE id = '12121212-1212-4121-8121-121212121212'::uuid;
SQL
)"
assert_eq "受限 runtime role (rehearse_app_role) 具备 0009 新表/序列最小读写权限" "${APP_ROLE_OUT}" "0"

assert_eq "只读角色 (rehearse_ro_role) 未被越权授予 0009 新表或序列权限" \
  "$(pg_query "${DB_MIG}" "SELECT has_table_privilege('rehearse_ro_role', 'public.user_identities', 'SELECT') || '|' || has_table_privilege('rehearse_ro_role', 'public.user_identities', 'INSERT') || '|' || has_table_privilege('rehearse_ro_role', 'public.apple_auth_challenges', 'SELECT') || '|' || has_table_privilege('rehearse_ro_role', 'public.apple_revocation_outbox', 'INSERT') || '|' || has_sequence_privilege('rehearse_ro_role', 'public.user_identities_id_seq', 'USAGE');")" \
  "false|false|false|false|false"

assert_file_rejects "重复执行 0009/forward.sql 被 fail-closed 拒绝（无 IF NOT EXISTS）" \
  "${DB_MIG}" "${FORWARD_SQL}" "already exist"

P6B_OUT="$(pg_run_file_capture "${DB_MIG}" "${P6B_SQL}")"
printf '%s\n' "${P6B_OUT}" | grep -q "P6b GATE PASS:" || { fail_msg "0009 forward 后 HEAD P6b 未通过：${P6B_OUT}"; exit 1; }
pass_msg "0009 forward 后 HEAD P6b PASS"

# 测试 JSONB 密文与 Outbox 约束 + 无密码用户
VALID_CT="v1:k2026:AAAAAAAAAAAAAAAA:BBBBBBBBBBBBBBBBBBBBBBBB"
pg_exec "${DB_MIG}" >/dev/null <<SQL
INSERT INTO public.users (user_id, email, password_hash, display_name)
VALUES ('usr_22222222222222222222222222222222', NULL, NULL, 'AppleUser');

INSERT INTO public.refresh_tokens (token_hash, user_id, family_id, expires_at)
VALUES ('2222222222222222222222222222222222222222222222222222222222222222',
        'usr_22222222222222222222222222222222',
        'cccccccc-cccc-4ccc-8ccc-cccccccccccc'::uuid,
        NOW() + interval '7 days');

INSERT INTO public.user_training_sets (user_id, training_set_id, status, lease_id, leased_at, lease_expires_at)
SELECT 'usr_22222222222222222222222222222222', id, 'reserved', 'dddddddd-dddd-4ddd-8ddd-dddddddddddd'::uuid, NOW(), NOW() + interval '10 minutes'
FROM public.training_sets WHERE stock_code = '600519.SH';

INSERT INTO public.user_identities (user_id, provider, provider_subject, email, revocation_credentials)
VALUES ('usr_22222222222222222222222222222222', 'apple', 'sub_apple_001', NULL,
        jsonb_build_object('com.kline.ios', '${VALID_CT}'));

INSERT INTO public.apple_revocation_outbox (id, user_id, apple_client_id, token_ciphertext, status, next_retry_at)
VALUES ('eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee'::uuid, 'usr_33333333333333333333333333333333',
        'com.kline.ios', '${VALID_CT}', 'pending_retry', NOW());
SQL
pass_msg "合法无密码用户、JSONB 凭证密文与 pending_retry outbox 写入通过"

assert_sql_rejects "user_identities 写入明文伪造凭证被 ck_user_identities_revocation_credentials 拒绝" "${DB_MIG}" \
  "INSERT INTO public.user_identities (user_id, provider, provider_subject, revocation_credentials) VALUES ('usr_11111111111111111111111111111111', 'apple', 'sub_bad', '{\"app\":\"plain_token\"}'::jsonb);" \
  "ck_user_identities_revocation_credentials"

assert_sql_rejects "user_identities 写入空 {} 凭证被 ck_user_identities_revocation_credentials 拒绝" "${DB_MIG}" \
  "INSERT INTO public.user_identities (user_id, provider, provider_subject, revocation_credentials) VALUES ('usr_11111111111111111111111111111111', 'apple', 'sub_empty_json', '{}'::jsonb);" \
  "ck_user_identities_revocation_credentials"

assert_sql_rejects "user_identities 省略 revocation_credentials 被 NOT NULL 约束拒绝" "${DB_MIG}" \
  "INSERT INTO public.user_identities (user_id, provider, provider_subject) VALUES ('usr_11111111111111111111111111111111', 'apple', 'sub_omitted_creds');" \
  "null value in column \"revocation_credentials\""

assert_sql_rejects "apple_revocation_outbox 写入明文 token_ciphertext 被 ck_apple_outbox_ciphertext_state 拒绝" "${DB_MIG}" \
  "INSERT INTO public.apple_revocation_outbox (id, user_id, apple_client_id, token_ciphertext, status, next_retry_at) VALUES ('ffffffff-ffff-4fff-8fff-ffffffffffff'::uuid, 'usr_33333333333333333333333333333333', 'com.kline.ios', 'plain_token_should_fail', 'pending_retry', NOW());" \
  "ck_apple_outbox_ciphertext_state"

assert_file_rejects "未传任何确认时 0009/rollback.sql 拒绝回滚" \
  "${DB_MIG}" "${ROLLBACK_SQL}" "unresolved apple revocation outbox obligations"

assert_file_rejects "仅传 ALLOW_DROP_POPULATED_APPLE_AUTH 但未传 CONFIRM_DISCARD_UNRESOLVED_APPLE_REVOCATIONS 时拒绝丢弃 pending_retry" \
  "${DB_MIG}" "${ROLLBACK_SQL}" "unresolved apple revocation outbox obligations" \
  "-c search_path=public -c kline.rollback_confirm=ALLOW_DROP_POPULATED_APPLE_AUTH"

# 测试 dead_letter 同样受到双确认保护
pg_exec "${DB_MIG}" >/dev/null <<'SQL'
UPDATE public.apple_revocation_outbox
   SET status = 'dead_letter', attempt_count = 8, lease_token = NULL, lease_expires_at = NULL, next_retry_at = NULL
 WHERE id = 'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee'::uuid;
SQL

assert_file_rejects "dead_letter outbox 记录在未双确认时同样被拒绝丢弃" \
  "${DB_MIG}" "${ROLLBACK_SQL}" "unresolved apple revocation outbox obligations" \
  "-c search_path=public -c kline.rollback_confirm=ALLOW_DROP_POPULATED_APPLE_AUTH"

pg_run_file "${DB_MIG}" "${ROLLBACK_SQL}" \
  "-c search_path=public -c kline.rollback_confirm=ALLOW_DROP_POPULATED_APPLE_AUTH -c kline.rollback_discard_unresolved_revocations=CONFIRM_DISCARD_UNRESOLVED_APPLE_REVOCATIONS" >/dev/null
pass_msg "双确认后 0009/rollback.sql 成功"

assert_eq "确认回滚后 3 新表已 DROP，且邮箱+密码用户与其 refresh_tokens/租约完整保留，无密码用户租约已清" \
  "$(pg_query "${DB_MIG}" "SELECT COALESCE(to_regclass('public.user_identities')::text, '<NULL>') || '|' || COALESCE(to_regclass('public.apple_auth_challenges')::text, '<NULL>') || '|' || COALESCE(to_regclass('public.apple_revocation_outbox')::text, '<NULL>') || '|' || COALESCE(to_regprocedure('public.is_valid_apple_revocation_credentials(jsonb)')::text, '<NULL>') || '|' || (SELECT count(*) FROM public.users WHERE email='keep@example.com') || '|' || (SELECT count(*) FROM public.refresh_tokens WHERE user_id='usr_11111111111111111111111111111111') || '|' || (SELECT count(*) FROM public.user_training_sets WHERE user_id='usr_11111111111111111111111111111111') || '|' || (SELECT count(*) FROM public.user_training_sets WHERE user_id='usr_22222222222222222222222222222222');")" \
  "<NULL>|<NULL>|<NULL>|<NULL>|1|1|1|0"

P6B_OLD_OUT="$(pg_run_file_capture "${DB_MIG}" "${PRE_0009_P6B}")"
printf '%s\n' "${P6B_OLD_OUT}" | grep -q "P6b GATE PASS: 62 列 + 35 约束" || { fail_msg "0009 rollback 后 a145a51e P6b 未通过：${P6B_OLD_OUT}"; exit 1; }
pass_msg "0009 rollback 后 pre-0009 (${PRE_0009_SHA}) P6b（116 项）PASS"

pg_run_file "${DB_MIG}" "${FORWARD_SQL}" >/dev/null
pass_msg "回滚清理后二次 0009/forward.sql 成功"

# 空新表状态下无需 CONFIRM_DISCARD（存在邮箱用户时也无需确认）
pg_run_file "${DB_MIG}" "${ROLLBACK_SQL}" >/dev/null
pg_run_file "${DB_MIG}" "${FORWARD_SQL}" >/dev/null
pass_msg "无 Apple 存量数据时无参 0009/rollback.sql -> 0009/forward.sql 幂等收口成功"

P6B_RE_OUT="$(pg_run_file_capture "${DB_MIG}" "${P6B_SQL}")"
printf '%s\n' "${P6B_RE_OUT}" | grep -q "P6b GATE PASS:" || { fail_msg "二次 forward 后 HEAD P6b 未通过：${P6B_RE_OUT}"; exit 1; }
pass_msg "二次 forward 后 HEAD P6b PASS"

echo ""
echo "===== 场景 3 · HEAD fresh schema.sql vs 迁移收敛库 10 表活目录指纹三方对齐 ====="
DB_FRESH="rehearse_0009_fresh"
pg_query postgres "CREATE DATABASE ${DB_FRESH} TEMPLATE template0;" >/dev/null
pg_run_file "${DB_FRESH}" "${SCHEMA_SQL}" >/dev/null
P6B_FRESH_OUT="$(pg_run_file_capture "${DB_FRESH}" "${P6B_SQL}")"
printf '%s\n' "${P6B_FRESH_OUT}" | grep -q "P6b GATE PASS:" || { fail_msg "fresh 库 HEAD P6b 未通过：${P6B_FRESH_OUT}"; exit 1; }
pass_msg "fresh schema.sql HEAD P6b PASS"

FP_SQL="$(load_catalog_fp_sql)"
FRESH_FP="$(pg_query "${DB_FRESH}" "${FP_SQL}")"
MIG_FP="$(pg_query "${DB_MIG}" "${FP_SQL}")"
assert_eq "fresh 与 migrated 10 表活目录指纹逐字节一致" "${FRESH_FP}" "${MIG_FP}"

FRESH_SHA="$(printf '%s' "${FRESH_FP}" | shasum -a 256 | cut -d' ' -f1)"
FIXTURE_SHA="$(shasum -a 256 "${CATALOG_FIXTURE}" | cut -d' ' -f1)"
CONST_SHA="$(load_canonical_catalog_sha)"

if printf '%s' "${FRESH_FP}" | diff -u "${CATALOG_FIXTURE}" - > "${TMP_DIR}/fp.diff" 2>&1; then
  pass_msg "活库 10 表指纹 <-> business_catalog_fingerprint.txt 逐字节相等"
else
  fail_msg "活库 10 表指纹与 business_catalog_fingerprint.txt 不一致（请用 --generate-snapshot 更新）："
  cat "${TMP_DIR}/fp.diff"
  exit 1
fi

assert_eq "CANONICAL_BUSINESS_CATALOG_SHA256 <-> 活库指纹 sha256 相等" "${CONST_SHA}" "${FRESH_SHA}"
assert_eq "fixture sha256 <-> 常量相等" "${FIXTURE_SHA}" "${CONST_SHA}"

echo ""
echo "===== 结果 ====="
echo "[PASS] 全部断言通过，共 ${PASS_COUNT} 条。"
