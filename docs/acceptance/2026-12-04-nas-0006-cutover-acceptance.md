# 飞牛 NAS 生产库 0006 相对路径切换与新版 api 回环验收报告

> **验收日期**：2026-12-04（UTC+8）
> **所属轨道**：轨道 B 收官（严格隔离，未修改任何 `backend/**`、`ios/**`、`tools/**` 与 `docs/runbooks/**` 文件）
> **代码基线**：`origin/main @ 97b6f7fc`（含 PR `#230`、`#236`、`#237`）
> **判据基准**：[`docs/runbooks/2026-08-24-qmt-nas-deployment.md`](../runbooks/2026-08-24-qmt-nas-deployment.md)（路线 B · 已有生产卷唯一有序迁移规程、P4 逐字节同步核对、P6b 63 项硬门、P8 脱敏端口校验与原地 3 行回环只读下载烟测）、[`backend/sql/migrations/0006_training_sets_relative_file_path/README.md`](../../backend/sql/migrations/0006_training_sets_relative_file_path/README.md)、[`triage.sql`](../../backend/sql/migrations/0006_training_sets_relative_file_path/triage.sql)、[`2026-12-02-qmt-nas-p11c-relativize-file-path.sql`](../runbooks/2026-12-02-qmt-nas-p11c-relativize-file-path.sql)、[`2026-12-02-qmt-nas-p11c-rollback-file-path.sql`](../runbooks/2026-12-02-qmt-nas-p11c-rollback-file-path.sql) 与 [`docs/superpowers/specs/2026-08-14-qmt-nas-deployment-design.md`](../superpowers/specs/2026-08-14-qmt-nas-deployment-design.md) §1

---

## 一、总体结论与口径边界（诚实表述）

### 1.1 可宣称结论

- **已有生产卷 `0006` 有序迁移完成**：飞牛 NAS 已有生产卷 `kline-trainer_pgdata` 严格按路线 B 经 `0006/triage.sql` 五态分诊驱动，依次完成 **`S0` → `p11c` → `S1` → `0006/forward.sql` → `S2`** 迁移（全程未执行 `P6-RESET` 销毁重建或 `P9–P11`），3 行存量 `training_sets.file_path` 已切换为规范单层相对 `.zip` 文件名且生命周期 4 列原样保留。
- **P6b 63 项形状硬门 PASS**：到达 `S2` 后运行新版 P6b 校验输出 `(0 rows)`，末尾精确打印 `NOTICE: P6b GATE PASS: 38 列 + 16 约束（含主键/外键）+ 9 索引，逐条吻合且无多余项`。
- **新版 `api` 构建上线与只读挂载核验通过**：基于 `97b6f7fc` 在 NAS 重建并启动新版 `api`（仅 `db` + `api`，未启动 `scheduler`），`http://127.0.0.1:8010/health` 精确返回 `{"status":"ok","repository":"asyncpg"}`，`TRAINING_SETS_DIR=/data/training-sets` 且 `:ro` 只读挂载生效（`Read-only file system`）。
- **P8 原地 3 行回环只读下载烟测通过**：全部 3 行 `GET http://127.0.0.1:8010/training-set/{id}/download` 均返回 HTTP `200`、`Content-Type: application/zip`、字节长度与宿主机文件及 `Content-Length` 一致、CRC32 与库内 `content_hash` 一致、`Content-MD5` 校验通过（`LOOPBACK_3ROW_DOWNLOAD_OK`），且烟测前后 8 列快照 `diff -u` 零变化（`SMOKE_8COL_INVARIANT_OK`）。
- **安全与隔离纪律全绿**：全程保持 Tailscale Serve 关闭（`No serve config`）、零 `.env` 口令泄露或覆写，仅在 NAS 本机回环完成迁移与烟测。

### 1.2 明确不宣称范围（非本轮结论）

- ❌ 本次未开启 Tailscale Serve 对外端点，未执行新一轮 iPhone 真机 `P12–P14` 下载验收（目前库内 3 行为既有 `sent` 状态；若后续需重跑真机验收，开 `P12` 前须按手册执行 `P15` 复位 + 手机删 App 重装）；
- ❌ 未解封启动 `scheduler` 与 B2 生成器 CLI；
- ❌ 延续部署设计文档 §1 口径，不宣称「100 股已出货」「pilot 已完成」「真实数据接入完成」「生产 Release 地址已配置」「PR11-R1 已关闭」或无 `debug-only` 限定的「`backendBaseURL` 已可配置」。

---

## 二、环境与代码基线

| 维度 | 实测值 |
|---|---|
| **NAS 主机与目录** | `agate1234@192.168.5.229`，部署目录 `/vol1/1000/agate1234/kline-trainer`（`DIR_OK`、`PROJECT_NAME_OK`、`VOLUME_EXISTS`、`ENV_EXISTS`、`QUERY_OK`） |
| **数据库卷与容器** | `kline-trainer_pgdata -> /var/lib/postgresql/data`（`kline-trainer-db-1` `postgres:15.12` `healthy`，`127.0.0.1:5433->5432/tcp`）；历史遗留 `kline-postgres` 保持 `Exited (255) 7 months ago` 未动 |
| **`.env` 与认证校验** | `$DIR/.env` 原样保留（`Aug 30 16:21`，256B），状态机脱敏仅见 5 个合法键（`POSTGRES_USER`、`POSTGRES_PASSWORD`、`POSTGRES_DB`、`DATABASE_URL`、`TRAINING_SETS_HOST_DIR`，均为 `<hidden>`）；P5-pre 零口令回显正/反双向认证输出 `AUTH_POS_OK` 与 `AUTH_NEG_OK` |
| **宿主机 v2 ZIP 指纹** | `$DIR/training-sets/`：`000001.SZ_1756656000.zip`（`1355727` bytes，`crc32=d05c7a27`）、`600519.SH_1762099200.zip`（`1701923` bytes，`crc32=3ed63584`）、`000001.SZ_1762099200.zip`（`1357072` bytes，`crc32=3b487658`） |

---

## 三、阶段 1–4 实测证据

### 3.1 阶段 1 · 只读摸底、文件同步与逐字节核对

1. **摸底差异与安全检查**：
   - `tailscale serve status` 为 `No serve config`；`expose.sh boot-guard-status` 返回 `BOOT_GUARD_OK`（`/etc/cron.d/kline-trainer-boot-guard` 在位）；
   - `backend/app/` 与 NAS 差异为新增 `training_set_paths.py`、内容变更 `lease_repo.py`/`main.py`/`routes.py`/`scheduler_main.py`、时间戳变更 4 个文件；
   - 单文件 `DIFFERS`：`docker-compose.yml`、`sql/schema.sql`、`p6b`、`p11`、`p15`；`MISSING`：`sql/migrations/0005/*`、`sql/migrations/0006/*`、`p11c`、`p11c-rollback`。
2. **同步与逐字节一致性核对**：
   - 按手册 P4 同步上述后端代码、编排、SQL 与脚本（不触碰 `$DIR/.env`），`chmod +x` 返回 `CHMOD_OK`；
   - 手册 11 份核心 SQL 逐字节 `diff -q` 全部通过：**`ALL_SQL_SYNCED`**；
   - 其余 7 份同步文件（`Dockerfile`、`requirements-api.txt`、`docker-compose.yml`、`p11b`、`p10`、`expose.sh`、`verify-backup.sh`）逐字节 `diff -q` 全部通过：**`ALL_EXTRA_FILES_SYNCED`**；
   - `backend/app/` `rsync -avnc --delete --exclude '__pycache__'` 复验零待传输/删除差异；
   - `expose.sh selftest` 全部通过：**`SELFTEST_PASS`**；
   - `$DIR/.env` 元数据未变更（仍为 `Aug 30 16:21`，256B）。

### 3.2 阶段 2 · 停写静默与 `0006/triage.sql` 五态分诊驱动迁移

1. **停写静默**：执行 `docker compose ... stop api` 后确认 `api exited Exited (0)`、`db running Up 2 days (healthy)`、`NO_WRITER_PROCS`、`No serve config`，并完成 P5-pre `AUTH_POS_OK` / `AUTH_NEG_OK`。
2. **五态分诊推进记录**（全程固定 `PGOPTIONS="-c search_path=public"`）：

| 步序 | 执行动作 | `triage.sql` 观测输出 / 关键回执 | 状态结论 |
|---|---|---|---|
| 1 | 初始只读分诊 `0006/triage.sql` | `n_total=3, old_extra=0, old_missing=0, new_extra=3, new_missing=3, con_any=0, con_valid=0, sv_default=NULL` | **`S0`** |
| 2 | 执行 `p11c`（`2026-12-02-qmt-nas-p11c-relativize-file-path.sql`） | `UPDATE 3`；`NOTICE: P11C GATE PASS: 恰好 3 行已按主键迁移为规范相对文件名且生命周期列完好`；`COMMIT` | 提交成功 |
| 3 | 复诊 `0006/triage.sql` | `n_total=3, old_extra=3, old_missing=3, new_extra=0, new_missing=0, con_any=0, con_valid=0, sv_default=NULL` | **`S1`** |
| 4 | 执行 `0006/forward.sql` | `BEGIN` → `ALTER TABLE` → `COMMENT` → `COMMIT` | 提交成功 |
| 5 | 复诊 `0006/triage.sql` | `n_total=3, old_extra=3, old_missing=3, new_extra=0, new_missing=0, con_any=1, con_valid=1, sv_default=NULL` | **`S2`** |

### 3.3 阶段 3 · P6b 63 项硬门、新版 `api` 构建上线与 P8 回环只读下载烟测

1. **P6b 63 项形状硬门**（进入 `S2` 后执行）：
   - 返回 `(0 rows)`，末尾输出 **`NOTICE: P6b GATE PASS: 38 列 + 16 约束（含主键/外键）+ 9 索引，逐条吻合且无多余项`**。
2. **启动前脱敏端口核验与镜像构建**：
   - `docker compose ... config --format json` 远端内存校验 `services.api.ports` 仅绑 `127.0.0.1:8010->8000`：**`PORTS_OK`**；
   - `docker compose ... build` 返回 **`BUILD_OK`**，`grep -c 'failed to solve' /tmp/build.log` 返回 **`0`** + **`GREP_DONE`**。
3. **启动新版 `api`、`/health` 与只读挂载校验**：
   - 仅启动 `api`（依赖健康的 `db`，未启动 `scheduler`），`curl -s --max-time 10 http://127.0.0.1:8010/health` 返回 **`{"status":"ok","repository":"asyncpg"}`**；
   - 容器内 `TRAINING_SETS_DIR=/data/training-sets`，列出 3 个 `.zip` 文件，且 `touch /data/training-sets/x` 报 **`Read-only file system`**。
4. **P8 原地 3 行回环只读下载烟测**（烟测前导出 8 列快照 **`SMOKE_BEFORE_3_OK`**）：

| `id` | `file_path` | HTTP 状态与类型 | 实测字节数 | CRC32（与库内 `content_hash` 比对） | `Content-MD5` 校验 |
|---|---|---|---|---|---|
| `3` | `000001.SZ_1756656000.zip` | `200` / `application/zip` | `1355727` | `d05c7a27`（吻合） | `rcldjtOD/KdnevMOMRv/aw==`（吻合） |
| `4` | `600519.SH_1762099200.zip` | `200` / `application/zip` | `1701923` | `3ed63584`（吻合） | `WDOVipEqJKsb84ZUDHS0ww==`（吻合） |
| `5` | `000001.SZ_1762099200.zip` | `200` / `application/zip` | `1357072` | `3b487658`（吻合） | `1cFfpNoJ1Lk/ZBvAv0UnJQ==`（吻合） |

- 汇总：**`LOOPBACK_3ROW_DOWNLOAD_OK`**；烟测后复导出 8 列快照 `diff -u` 一致：**`SMOKE_8COL_INVARIANT_OK`**。

### 3.4 阶段 4 · 最终状态核验

- **`docker compose ps -a`**：仅 `api`（`running`，`127.0.0.1:8010->8000/tcp`）与 `db`（`running`，`Up 2 days (healthy)`，`127.0.0.1:5433->5432/tcp`），无 `scheduler`；
- **`tailscale serve status`**：**`No serve config`**；
- **`public.training_sets` 终态 3 行**：

| `id` | `stock_code` | `file_path` | `content_hash` | `schema_version` | `status` | `lease_id` | `lease_expires_at` | `reserved_at` |
|---|---|---|---|---|---|---|---|---|
| `3` | `000001.SZ` | `000001.SZ_1756656000.zip` | `d05c7a27` | `2` | `sent` | `fff3ef2e-24c3-4317-b2d4-ddb26e148736` | `2026-12-03 08:31:39.925362+00` | `2026-12-03 08:21:39.925362+00` |
| `4` | `600519.SH` | `600519.SH_1762099200.zip` | `3ed63584` | `2` | `sent` | `fff3ef2e-24c3-4317-b2d4-ddb26e148736` | `2026-12-03 08:31:39.925362+00` | `2026-12-03 08:21:39.925362+00` |
| `5` | `000001.SZ` | `000001.SZ_1762099200.zip` | `3b487658` | `2` | `sent` | `fff3ef2e-24c3-4317-b2d4-ddb26e148736` | `2026-12-03 08:31:39.925362+00` | `2026-12-03 08:21:39.925362+00` |
