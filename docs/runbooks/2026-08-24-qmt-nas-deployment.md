# QMT「A 方案 · NAS 版」部署 runbook（P1–P16）

> 日期：2026-08-24 · 对应 spec：`docs/superpowers/specs/2026-08-14-qmt-nas-deployment-design.md` §7
> 目标：把后端跑在飞牛 NAS 上连**真 PostgreSQL**，让 iPhone 经 Tailscale 拉下 3 个用真实 QMT 数据生成的训练片段。
> 前置：PR-1 与 PR-2 均已合并进 `main`（`/health` 的 `repository` 字段与 `api` 服务是本手册的判据基础）。

## 怎么读这份手册

- 「执行者」写 **你** 的步骤，请在自己的终端里跑；写 **Claude** 的步骤我可以代跑。
- **一行一条命令**。⚠️ 不要把多行整块粘贴 —— 一次一条，看完输出再下一条。
- 每个新开的终端窗口都要先跑一遍「准备」那两行（环境变量不会跨窗口保留）。
- 判绿一律**读输出内容**，不要凭「命令没报错」就算过。

## 全局约定

| 名字 | 值 |
|---|---|
| NAS 地址 | `192.168.5.229`（用户名 `agate1234`，已配免密登录） |
| NAS 部署目录 | `/vol1/1000/agate1234/kline-trainer` （**新目录**，刻意避开四月遗留的 `klinetrainer` / `Kline Trainer` / `kline_generator`） |
| compose 项目名 | `kline-trainer`（写死在编排文件里） |
| 容器名 | `kline-trainer-db-1` / `kline-trainer-api-1` |
| 数据卷名 | `kline-trainer_pgdata` |
| tailnet 地址 | `https://fnos.tail9dc815.ts.net` |

### ⛔ 三条硬禁止

1. **不得使用 `tailscale` 的 `funnel` 子命令**（spec §4-D1）。`serve` 只对你自己的 tailnet 内部暴露；`funnel` 会暴露到**公网**，而本 API **零认证** —— 任何人都能把训练组预占、下载并打成已发送。
2. **不得启动 NAS 上那个叫 `kline-postgres` 的旧容器**（2026-04 遗留，绑同一个宿主端口 5433，启动会和我们的数据库打架）。
3. **不得复用旧数据卷**。NAS 上存在四月留下的 `backend_pgdata`；建表脚本全是「表已存在就跳过」的写法，挂错卷会**什么都不改却报成功**，后面所有验收都跑在一个没人校验过的数据库上。

### 准备（每个新终端窗口跑一次）

```
NAS=agate1234@192.168.5.229
```

```
DIR=/vol1/1000/agate1234/kline-trainer
```

---

## P1 · 打开 Tailscale 的 HTTPS 证书开关

**执行者：你**（网页操作，我做不了）

⚠️ **是两个开关，不是一个**（2026-08-24 实测发现 —— 原来这里只写了证书那一个）：

**开关 A · HTTPS 证书**

1. 浏览器打开 <https://login.tailscale.com/admin/dns>
2. 找到 **HTTPS Certificates**，把开关打开（它会让你确认一次）

**开关 B · Serve 功能**

3. 浏览器打开 <https://login.tailscale.com/f/serve?node=nyF6Fsm4hi11CNTRL>（这个链接是 NAS 上的 tailscale 自己吐出来的，直接点开即可），按提示启用 **Serve**

**判据一（我来核，对应开关 A）**：

```
ssh $NAS 'env -i PATH="$PATH" DOCKER_HOST="unix:///var/run/docker.sock" docker exec tailscale tailscale status --json' | /usr/bin/python3 -c "import json,sys;print('CertDomains =', json.load(sys.stdin).get('CertDomains'))"
```

- ✅ 通过：打印出一个含 `fnos.tail9dc815.ts.net` 的列表
- ❌ 不通过：打印 `CertDomains = None` → 开关没生效，**整条链路不要往下走**

**判据二（我来核，对应开关 B）**：直接在 P12 那一步验 —— 若 Serve 没启用，`expose.sh open` 会明确打印 `SERVE_FAILED: tailnet 还没开启 **Serve 功能**` 并且**不会开出任何端点**。

（2026-08-24 实测：`CertDomains` 仍是 `None`；且真跑了一次 `tailscale serve` 得到 `Serve is not enabled on your tailnet` —— 两个开关**都**还没开。）

---

## P2 · 手机连上 Tailscale

**执行者：你**

1. iPhone 上打开 **Tailscale** App
2. 把开关打开，等它显示已连接

**判据（我来核）**：

```
ssh $NAS 'L=$(env -i PATH="$PATH" DOCKER_HOST="unix:///var/run/docker.sock" docker exec tailscale tailscale status | grep iphone); [ -n "$L" ] || { echo QUERY_FAILED; exit 1; }; echo "$L"; echo "$L" | grep -q offline && echo IPHONE_OFFLINE || echo IPHONE_ONLINE'
```

- ✅ 通过：最后一行是 `IPHONE_ONLINE`
- ❌ 不通过：最后一行是 `IPHONE_OFFLINE`（手机没连上）或 `QUERY_FAILED`（这条命令自己没跑成，别当成通过）

> ⚠️ 这里刻意让命令**必须**打印一个明确结论。写成 `... | grep iphone` 的话，命令跑失败时**什么都不打印**，而「没看到 offline」很容易被当成「通过」。

（2026-08-24 实测：离线，最后上线 17 天前。）

---

## P3 · 在 NAS 上建部署目录

**执行者：Claude**

```
ssh $NAS "mkdir -p $DIR/app $DIR/sql $DIR/training-sets && printf 'kline-trainer-deploy\n' > $DIR/.kline-trainer-deploy && ls -la $DIR"
```

- ✅ 通过：列出 `app` / `sql` / `training-sets` 三个子目录，以及一个 `.kline-trainer-deploy` 标记文件

> 这个标记文件不是装饰：后面每一步**动这个目录之前**都会先确认它在，防止 `$DIR` 打错时把命令作用到别的目录上（`rsync --delete` 和销毁卷都会因此变成破坏别人的东西）。

**判据 —— 后面每次动 `$DIR` 前先跑这一条**（下文称「目录身份门」）：

```
ssh $NAS "grep -qx kline-trainer-deploy $DIR/.kline-trainer-deploy && echo DIR_OK || echo DIR_WRONG"
```

- ✅ 通过：打印 `DIR_OK`。打印 `DIR_WRONG` 或报错 → **立刻停**，先查 `$DIR`。

---

## P4 · 把后端文件同步到 NAS

**执行者：Claude**（`WT` = 本机仓库**根目录**的绝对路径，例如 `WT="$(git rev-parse --show-toplevel)"`；⚠️ P4 **仅同步仓库 HEAD 文件，绝不创建或覆盖 `$DIR/.env`**）

⚠️ **先过一遍「目录身份门」**（见 P3）—— 下面第二条带 `--delete`，`$DIR` 打错会**删掉别的目录里的文件**。

```
ssh $NAS "grep -qx kline-trainer-deploy $DIR/.kline-trainer-deploy && echo DIR_OK || echo DIR_WRONG"
```

```
rsync -av "$WT/backend/Dockerfile" "$WT/backend/requirements-api.txt" "$WT/backend/docker-compose.yml" $NAS:$DIR/
```

```
rsync -av --delete --exclude '__pycache__' "$WT/backend/app/" $NAS:$DIR/app/
```

```
ssh $NAS "mkdir -p $DIR/sql/migrations/0005_schema_version_fail_closed $DIR/sql/migrations/0006_training_sets_relative_file_path $DIR/sql/migrations/0007_multi_tenant_user_training_sets $DIR/sql/migrations/0008_auth_core $DIR/sql/migrations/0009_apple_auth_and_outbox $DIR/sql/migrations/0010_sync_settled_stream $DIR/sql/migrations/0011_sync_state_stream" && rsync -av "$WT/backend/sql/schema.sql" $NAS:$DIR/sql/
```

```
rsync -av "$WT/backend/sql/migrations/0005_schema_version_fail_closed/forward.sql" "$WT/backend/sql/migrations/0005_schema_version_fail_closed/rollback.sql" $NAS:$DIR/sql/migrations/0005_schema_version_fail_closed/ && rsync -av "$WT/backend/sql/migrations/0006_training_sets_relative_file_path/forward.sql" "$WT/backend/sql/migrations/0006_training_sets_relative_file_path/rollback.sql" "$WT/backend/sql/migrations/0006_training_sets_relative_file_path/triage.sql" $NAS:$DIR/sql/migrations/0006_training_sets_relative_file_path/ && rsync -av "$WT/backend/sql/migrations/0007_multi_tenant_user_training_sets/forward.sql" "$WT/backend/sql/migrations/0007_multi_tenant_user_training_sets/rollback.sql" $NAS:$DIR/sql/migrations/0007_multi_tenant_user_training_sets/ && rsync -av "$WT/backend/sql/migrations/0008_auth_core/forward.sql" "$WT/backend/sql/migrations/0008_auth_core/rollback.sql" $NAS:$DIR/sql/migrations/0008_auth_core/ && rsync -av "$WT/backend/sql/migrations/0009_apple_auth_and_outbox/forward.sql" "$WT/backend/sql/migrations/0009_apple_auth_and_outbox/rollback.sql" $NAS:$DIR/sql/migrations/0009_apple_auth_and_outbox/ && rsync -av "$WT/backend/sql/migrations/0010_sync_settled_stream/forward.sql" "$WT/backend/sql/migrations/0010_sync_settled_stream/rollback.sql" $NAS:$DIR/sql/migrations/0010_sync_settled_stream/ && rsync -av "$WT/backend/sql/migrations/0011_sync_state_stream/forward.sql" "$WT/backend/sql/migrations/0011_sync_state_stream/rollback.sql" $NAS:$DIR/sql/migrations/0011_sync_state_stream/
```

```
rsync -av "$WT/docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql" "$WT/docs/runbooks/2026-08-24-qmt-nas-p11-insert-training-sets.sql" "$WT/docs/runbooks/2026-08-24-qmt-nas-p15-reset-training-sets.sql" "$WT/docs/runbooks/2026-08-24-qmt-nas-p11b-update-training-sets.sql" "$WT/docs/runbooks/2026-08-24-qmt-nas-p10-cleanup-smoke-rows.sql" "$WT/docs/runbooks/2026-12-02-qmt-nas-p11c-relativize-file-path.sql" "$WT/docs/runbooks/2026-12-02-qmt-nas-p11c-rollback-file-path.sql" $NAS:$DIR/sql/
```

**逐字节一致性核对**（⛔ 必须在执行任何迁移或 P6/P6b 之前通过；不得只看 rsync 输出文件名就放行；HEAD 基准：`schema.sql` md5 `cf73b3d7b73bb693eff7a17f6a96adc2`、`p6b` md5 `2f18793daf9c9573cb5e78541c5ad43c`、`CONTRACT_VERSION = "1.24"`）：

```
(
  set -o pipefail
  for pair in \
    "sql/schema.sql:backend/sql/schema.sql" \
    "sql/2026-08-24-qmt-nas-p6b-schema-shape-check.sql:docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql" \
    "sql/2026-08-24-qmt-nas-p11-insert-training-sets.sql:docs/runbooks/2026-08-24-qmt-nas-p11-insert-training-sets.sql" \
    "sql/2026-08-24-qmt-nas-p15-reset-training-sets.sql:docs/runbooks/2026-08-24-qmt-nas-p15-reset-training-sets.sql" \
    "sql/2026-12-02-qmt-nas-p11c-relativize-file-path.sql:docs/runbooks/2026-12-02-qmt-nas-p11c-relativize-file-path.sql" \
    "sql/2026-12-02-qmt-nas-p11c-rollback-file-path.sql:docs/runbooks/2026-12-02-qmt-nas-p11c-rollback-file-path.sql" \
    "sql/migrations/0005_schema_version_fail_closed/forward.sql:backend/sql/migrations/0005_schema_version_fail_closed/forward.sql" \
    "sql/migrations/0005_schema_version_fail_closed/rollback.sql:backend/sql/migrations/0005_schema_version_fail_closed/rollback.sql" \
    "sql/migrations/0006_training_sets_relative_file_path/forward.sql:backend/sql/migrations/0006_training_sets_relative_file_path/forward.sql" \
    "sql/migrations/0006_training_sets_relative_file_path/rollback.sql:backend/sql/migrations/0006_training_sets_relative_file_path/rollback.sql" \
    "sql/migrations/0006_training_sets_relative_file_path/triage.sql:backend/sql/migrations/0006_training_sets_relative_file_path/triage.sql" \
    "sql/migrations/0007_multi_tenant_user_training_sets/forward.sql:backend/sql/migrations/0007_multi_tenant_user_training_sets/forward.sql" \
    "sql/migrations/0007_multi_tenant_user_training_sets/rollback.sql:backend/sql/migrations/0007_multi_tenant_user_training_sets/rollback.sql" \
    "sql/migrations/0008_auth_core/forward.sql:backend/sql/migrations/0008_auth_core/forward.sql" \
    "sql/migrations/0008_auth_core/rollback.sql:backend/sql/migrations/0008_auth_core/rollback.sql" \
    "sql/migrations/0009_apple_auth_and_outbox/forward.sql:backend/sql/migrations/0009_apple_auth_and_outbox/forward.sql" \
    "sql/migrations/0009_apple_auth_and_outbox/rollback.sql:backend/sql/migrations/0009_apple_auth_and_outbox/rollback.sql" \
    "sql/migrations/0010_sync_settled_stream/forward.sql:backend/sql/migrations/0010_sync_settled_stream/forward.sql" \
    "sql/migrations/0010_sync_settled_stream/rollback.sql:backend/sql/migrations/0010_sync_settled_stream/rollback.sql" \
    "sql/migrations/0011_sync_state_stream/forward.sql:backend/sql/migrations/0011_sync_state_stream/forward.sql" \
    "sql/migrations/0011_sync_state_stream/rollback.sql:backend/sql/migrations/0011_sync_state_stream/rollback.sql"; do
    r="${pair%%:*}"; l="${pair##*:}"
    ssh -n $NAS "test -f \"$DIR/$r\" && cat \"$DIR/$r\"" | diff -q - "$WT/$l" || { echo "SYNC_DIFF_FAIL: $r"; exit 1; }
  done
  echo ALL_SQL_SYNCED
)
```

- ✅ 通过：最后打印 `ALL_SQL_SYNCED`（任一文件未同步或字节不符立即打印 `SYNC_DIFF_FAIL` 并停止）

> ⚠️ **同名区分**：这里的 `2026-08-24-qmt-nas-p11b-update-training-sets.sql` 是切片一 P4-2/P4-3 历史就地更新第 2 代元数据脚本；`2026-12-02-qmt-nas-p11c-*.sql` 是 `0006` 存量 3 行 `file_path` 相对化/对称回滚脚本；下方 `## P11b · 暴露之前，重新核一遍谁能连进这个 tailnet` 是 Tailscale 暴露前节点检查步骤，三者作用不同。

```
rsync -av "$WT/docs/runbooks/2026-08-24-qmt-nas-expose.sh" "$WT/docs/runbooks/2026-08-24-qmt-nas-verify-backup.sh" $NAS:$DIR/ && ssh $NAS "chmod +x $DIR/2026-08-24-qmt-nas-expose.sh $DIR/2026-08-24-qmt-nas-verify-backup.sh && echo CHMOD_OK"
```

**跑一次它自带的判据自检**（不碰任何真实端点）：

```
ssh $NAS "$DIR/2026-08-24-qmt-nas-expose.sh selftest"
```

- ✅ 通过：五条全 `pass`，最后一行 `SELFTEST_PASS`

**装开机守卫**（一次性；P12 会检查它在不在，不在就拒绝开端点）

⚠️ 这一步**要你自己跑**（守卫文件在 `/etc/cron.d/`，属于 root，需要输密码），和 P1 / P5 一样。

先让脚本把命令生成出来：

```
ssh $NAS "$DIR/2026-08-24-qmt-nas-expose.sh show-boot-guard-install"
```

它会打印**一整行** `ssh …` 命令。把那一行复制到**你自己的终端**里跑（把 `<NAS地址>` 换成 `192.168.5.229`），看到 `INSTALLED` 即可。

然后回来核验：

```
ssh $NAS "$DIR/2026-08-24-qmt-nas-expose.sh boot-guard-status"
```

- ✅ 通过：打印守卫文件内容，最后一行 `BOOT_GUARD_OK`
- ❌ 打印 `BOOT_GUARD_MISSING`：没装上，按它给的指引重来

> ⚠️ **守卫为什么用 `/etc/cron.d/` 下的独立文件，而不是改你的计划任务表**（codex 评审 R13/R14/R15 连提三轮）：
> 早先的写法是「把你的整张计划任务表读出来 → 加一行 → 整张写回去」。这有两个层次的问题 ——
> ① 读取那一步若偶发失败，**空输出会覆盖整张表**，把你其它的定时任务全删掉；
> ② 更根本的是**丢失更新关不掉**：脚本的锁只管得住它自己，别的管理员或自动化任务在「读」和「写」之间的改动会被整表替换抹掉，而且**「我覆盖了别人」这个方向脚本这一侧检测不到**（已实测确认）。我一度想用「操作时别同时改」这句话兜住 —— **那不算数**，口头约束挡不住自动化任务，而 NAS 上丢掉的很可能是备份任务。
>
> 现在改成往 `/etc/cron.d/` 放一个**独立文件**：创建和删除互不影响，不读也不改任何共享的东西，**那一整类问题根本不存在**（不是把窗口缩小，是消灭）。代价就是它需要 root，所以这一步由你来跑。
>
> **判别力已实测**：文件不存在 → 报缺失；文件在但内容不对 → 报缺失；内容正确 → 通过。三个方向都对。

---

## P4b · 构建前校验两个基础镜像的 digest 是「多架构」的

**执行者：Claude**（本机跑，需要网络 + Docker）

```
docker buildx imagetools inspect postgres:15.12
```

```
docker buildx imagetools inspect python:3.11.14-slim
```

**判据（两条都要过）**：

- 顶部 `MediaType` 是 `application/vnd.oci.image.index.v1+json`（**image index**，不是单个 manifest）
- `Platform` 列表里**同时**出现 `linux/amd64` 与 `linux/arm64/v8`
- 顶部 `Digest` 与仓库里写的那串**逐字相同**：
  - `postgres:15.12` → `sha256:8f6fbd24a12304d2adc332a2162ee9ff9d6044045a0b07f94d6e53e73125e11c`（compose 里）
  - `python:3.11.14-slim` → `sha256:c8271b1f627d0068857dce5b53e14a9558603b527e46f1f901722f935b786a39`（Dockerfile 里）

⚠️ 为什么必须查这个：结构检查只看得出「有没有 digest」，看不出它是不是单平台的。钉一个单平台 digest 会让镜像在另一种芯片上直接构建/拉取失败（你的 Mac 是 ARM，NAS 是 Intel）。

---

## P5-pre · 锁定目标与卷身份三路分流（P4 之后、写 `.env` 之前必做）

**执行者：Claude**

先经 `ssh $NAS` 通过 P3 目录身份门、以 `env -i PATH="$PATH" DOCKER_HOST="unix:///var/run/docker.sock"`（显式剥离 `HOME`、`DOCKER_CONTEXT` 与 `DOCKER_CONFIG`，避免 `~/.docker/config.json` active context 或外部环境变量将 `docker` 导偏）钉死 NAS 本机 `docker info` 与 **`grep -qx 'name: kline-trainer' "$DIR/docker-compose.yml"`**（不依赖 `.env`，避免在无 `.env` 新卷上跑 `docker compose config` 因必填 `:?` 失败，也禁止在未限定目标的本地或错误 Docker context 上判卷），再以**必须返回退出码 `0`** 的命令采集卷清单：

```
ssh $NAS "set -e; grep -qx kline-trainer-deploy \"$DIR/.kline-trainer-deploy\"; env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker info >/dev/null; grep -qx 'name: kline-trainer' \"$DIR/docker-compose.yml\"; VOL_LIST=\"\$(env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker volume ls --format '{{.Name}}')\"; printf '%s\n' \"\${VOL_LIST}\" | grep -qx 'kline-trainer_pgdata' && echo VOLUME_EXISTS || echo VOLUME_ABSENT; test -e \"$DIR/.env\" && echo ENV_EXISTS || echo ENV_ABSENT; echo QUERY_OK"
```

> ⛔ **严禁写成 `docker volume ls ... | grep -qx ... || echo VOLUME_ABSENT`**：那会在 `docker volume ls` 自身失败时把错误伪装成 `VOLUME_ABSENT`。必须先以 `VOL_LIST="$(env -i PATH="$PATH" DOCKER_HOST="unix:///var/run/docker.sock" docker volume ls --format '{{.Name}}')"` 捕获完整列表并校验退出码为 `0`，再对 `${VOL_LIST}` 做精确行匹配。

按上述输出严格走三路分流（缺 `QUERY_OK` 立即停机查 `ssh`/`docker`）：

1. **全新空卷（`VOLUME_ABSENT` 且 `ENV_ABSENT`）**：
   - 执行下方 **P5** 生成并写入 `$DIR/.env`（含 `test ! -e "$D/.env"` 与 `set -C` 防覆写，口令永不入屏幕或模型上下文）→ 执行 **P6** 加载 HEAD `schema.sql`（`0011`，17 张应用表 + 5 个序列〔含 `0009..0011` 新增 3 个序列〕）建库 → 直接执行新版 **P6b** 校验（165 列 + 119 约束（含主键/外键）+ 48 索引 = **332/332 PASS**，md5 `2f18793daf9c9573cb5e78541c5ad43c`；无存量 3 行，**不跑** `0006/triage.sql`）→ **P7** 复制并校验 3 个第 2 代 ZIP CRC32 → **P8**（仅测 `/health`）→ **P9 → P10 → P11 → P11 后 3 行只读下载烟测**。
2. **冲突现场（`VOLUME_ABSENT` 但 `ENV_EXISTS`）**：
   - ⛔ **立即停机！** 先只读排查是否连错 NAS / Docker context 或误判卷名（核查 `ssh $NAS "hostname; docker context ls; env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker volume ls --format '{{.Name}}'"`）；
   - **仅当确认绝对无历史数据卷且经人工显式确认后**，将旧 `.env` 归档移走（例如 `mv "$DIR/.env" "$DIR/.env.archived.$(date +%Y%m%d-%H%M%S)"`）再重跑 P5。
3. **已有卷分流（`VOLUME_EXISTS`）**：
   - ⛔ **严禁执行 P5 重新生成密码并覆写 `$DIR/.env`**（会致 PG 认证失败，使后续一切连接拒绝）。
   - 必须保留并脱敏核验既有 `$DIR/.env`（使用下方状态机脱敏命令，仅对合法顶层 `KEY=` 打印 `KEY=<hidden>`，跨行单/双引号及反斜杠续行内的任何内容一律输出 `<redacted-non-kv-line>`），确认 `db` 已启动后，在进入任一后续步骤前先执行下方 **零密码回显的正/反双向口令认证校验**（仅在整条 `pipefail` 管线退出码为 `0` 后才输出 `AUTH_POS_OK` / `AUTH_NEG_OK`）：

```
ssh $NAS "cd $DIR && env -i PATH=\"\$PATH\" env -u PYTHONOPTIMIZE python3 -c '
import re, sys
ALLOWED = {
    \"POSTGRES_USER\",
    \"POSTGRES_PASSWORD\",
    \"POSTGRES_DB\",
    \"DATABASE_URL\",
    \"TRAINING_SETS_HOST_DIR\",
    \"TRAINING_SETS_DIR\",
    \"API_BIND_HOST\",
    \"DB_BIND_HOST\",
}
def step(s, sq, dq):
    i, n, cont = 0, len(s), False
    while i < n:
        c = s[i]
        if sq:
            if c == chr(92):
                if i + 1 < n:
                    i += 2
                else:
                    cont = True
                    i += 1
            else:
                if c == chr(39):
                    sq = False
                i += 1
        elif dq:
            if c == chr(92):
                if i + 1 < n:
                    i += 2
                else:
                    cont = True
                    i += 1
            else:
                if c == chr(34):
                    dq = False
                i += 1
        else:
            if c == chr(92):
                if i + 1 < n:
                    i += 2
                else:
                    cont = True
                    i += 1
            elif c == chr(39):
                sq = True
                i += 1
            elif c == chr(34):
                dq = True
                i += 1
            elif c == chr(35) and (i == 0 or s[i - 1].isspace()):
                break
            else:
                i += 1
    return sq, dq, cont
try:
    in_sq = in_dq = in_cont = False
    with open(sys.argv[1], encoding=\"utf-8\", errors=\"replace\") as fh:
        for line in fh:
            raw = line.rstrip(chr(13) + chr(10))
            if in_sq or in_dq or in_cont:
                print(\"<redacted-non-kv-line>\")
                in_sq, in_dq, in_cont = step(raw, in_sq, in_dq)
                continue
            if not raw.strip() or raw.lstrip().startswith(chr(35)):
                continue
            m = re.match(r\"^([A-Za-z_][A-Za-z0-9_]*)=\", raw)
            if m:
                print(f\"{m.group(1)}=<hidden>\" if m.group(1) in ALLOWED else \"<redacted-unknown-key>\")
                in_sq, in_dq, in_cont = step(raw[m.end():], in_sq, in_dq)
            else:
                print(\"<redacted-non-kv-line>\")
                in_sq, in_dq, in_cont = step(raw, in_sq, in_dq)
except SystemExit:
    raise
except Exception:
    raise SystemExit(\"BAD_ENV_FILE\")
' .env"
```

```
ssh $NAS "cd $DIR && ( set -o pipefail; env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker compose --project-name kline-trainer --project-directory \"$DIR\" -f \"$DIR/docker-compose.yml\" --env-file \"$DIR/.env\" config --format json 2>/dev/null | env -u PYTHONOPTIMIZE python3 -c '
import json, os, re, subprocess, sys
from urllib.parse import unquote, urlsplit
try:
    d = sys.argv[1]
    cfg = json.load(sys.stdin)
    dsn = cfg[\"services\"][\"api\"][\"environment\"][\"DATABASE_URL\"]
    db_env = cfg[\"services\"][\"db\"][\"environment\"]
    expected_db = db_env[\"POSTGRES_DB\"]
    expected_user = db_env[\"POSTGRES_USER\"]
    if not isinstance(dsn, str) or not isinstance(expected_db, str) or not isinstance(expected_user, str):
        raise SystemExit(\"BAD_COMPOSE_OR_DSN\")
    u = urlsplit(dsn)
    user = unquote(u.username or \"\")
    pw = unquote(u.password or \"\")
    host = u.hostname or \"\"
    port = \"\" if u.port is None else str(u.port)
    db = (u.path or \"\").lstrip(\"/\")
    if u.scheme not in (\"postgresql\", \"postgres\") or u.query or u.fragment or host != \"db\" or port != \"5432\":
        raise SystemExit(\"BAD_DB_TARGET\")
    if not re.fullmatch(r\"[A-Za-z0-9_][A-Za-z0-9_-]*\", db) or db != expected_db:
        raise SystemExit(\"BAD_DB_TARGET\")
    if not re.fullmatch(r\"[A-Za-z0-9_][A-Za-z0-9_-]*\", user) or user != expected_user or not pw:
        raise SystemExit(\"BAD_DB_CRED_FIELDS\")
    clean_env = {\"PATH\": os.environ.get(\"PATH\", \"\"), \"DOCKER_HOST\": \"unix:///var/run/docker.sock\"}
    cids = subprocess.check_output(
        [\"docker\", \"compose\", \"--project-name\", \"kline-trainer\", \"--project-directory\", d,
         \"-f\", f\"{d}/docker-compose.yml\", \"--env-file\", f\"{d}/.env\", \"ps\", \"-q\", \"db\"],
        env=clean_env, stderr=subprocess.DEVNULL, text=True,
    ).splitlines()
    if len(cids) != 1 or not cids[0].strip():
        raise SystemExit(f\"BAD_DB_CID_COUNT={len(cids)}\")
    db_cid = cids[0].strip()
    nets_raw = subprocess.check_output(
        [\"docker\", \"inspect\", \"-f\", \"{{json .NetworkSettings.Networks}}\", db_cid],
        env=clean_env, stderr=subprocess.DEVNULL, text=True,
    )
    cand_nets = list((json.loads(nets_raw) or {}).keys())
    proj_nets = []
    for n in cand_nets:
        net_info = json.loads(subprocess.check_output(
            [\"docker\", \"network\", \"inspect\", \"-f\", \"{{json .}}\", n],
            env=clean_env, stderr=subprocess.DEVNULL, text=True,
        ))
        lbls = net_info.get(\"Labels\") or {}
        if lbls.get(\"com.docker.compose.project\") == \"kline-trainer\":
            proj_nets.append(n)
    if len(proj_nets) != 1 or proj_nets[0] != \"kline-trainer_default\":
        raise SystemExit(f\"BAD_DB_NETWORK={proj_nets}\")
    net = proj_nets[0]
    img = \"postgres:15.12@sha256:8f6fbd24a12304d2adc332a2162ee9ff9d6044045a0b07f94d6e53e73125e11c\"
    base = [\"docker\", \"run\", \"--rm\", \"-i\", \"--network\", net, \"-e\", \"PGPASSWORD\", img,
            \"psql\", \"-h\", \"db\", \"-p\", \"5432\", \"-U\", user, \"-d\", db, \"-tAc\", \"SELECT 1;\"]
    pos = subprocess.run(base, env={**clean_env, \"PGPASSWORD\": pw}, capture_output=True, text=True)
    if pos.returncode != 0 or pos.stdout.strip() != \"1\":
        raise SystemExit(\"AUTH_POS_FAIL\")
    neg = subprocess.run(base, env={**clean_env, \"PGPASSWORD\": \"__WRONG_PW_SENTINEL__\"}, capture_output=True, text=True)
    if neg.returncode == 0 or \"password authentication failed\" not in (neg.stderr or \"\"):
        raise SystemExit(\"AUTH_NEG_FAIL\")
except SystemExit:
    raise
except Exception:
    raise SystemExit(\"BAD_COMPOSE_OR_DSN\")
' \"$DIR\" ) && printf 'AUTH_POS_OK\nAUTH_NEG_OK\n'"
```

- ✅ 通过：输出**仅**包含 `AUTH_POS_OK` 与 `AUTH_NEG_OK`（Compose JSON、口令与 `DATABASE_URL` 全程留在 NAS 远端 `python3` 内存中，`psql` 命令行零口令参数、零 stdout/stderr 回显）
- ❌ 任一未通过：停止排查 `.env` 与 `db` 凭据

通过上述口令校验后，按卷来源严格走以下两条互斥路线：
- **路线 A · 已确认无生产数据的半成品新卷**（⛔ **仅当**此前全新建库在 P6 建卷后至 P11 插入真 3 行前中断，且操作者明确确认该卷无任何历史生产数据时方可进入；绝不削弱生产分诊）：只读核查库内状态与宿主机 `$DIR/training-sets/` 产物，仅限匹配以下三分支之一（**其余任意状态立即判为 `S-UNKNOWN` 停机**）：
  - **F1（空库未灌 schema 或 P6b 失败且 `training_sets` 不存在或 0 条业务行）**：加载 HEAD `schema.sql`（⚠️ `CREATE TABLE IF NOT EXISTS` **仅覆盖缺失表场景**；若已建表存在列/约束/索引形状不匹配，`IF NOT EXISTS` 不会修复错表，必须**立即停机等待显式独立授权的 `P6-RESET`**，绝不静默假设能修好）并校验新版 P6b PASS → 执行 **P7** 复制并核对 3 个第 2 代 ZIP CRC32 → 从 **P8** 续跑；
  - **F2（新版 P6b PASS 且 `training_sets` 精确 `0` 行）**：先核实 `$DIR/training-sets/` 已存在全部 3 个第 2 代 ZIP 且逐一通过 P7 CRC32 指纹校验（任一缺失或未过检须先补 **P7**）→ 从 **P8**（含启动前脱敏回环端口检查与 `/health`）→ **P9 → P10 → P11 → P11 后 3 行只读下载烟测**续跑；
  - **F3（新版 P6b PASS 且 `training_sets` 仅含 P9 烟测行 `'none-a.zip'`/`'none-b.zip'` 且 `0` 条真实业务行）**：先核实 P7 3 个第 2 代 ZIP 与 CRC32 完好，并**先完成 P8 脱敏回环端口检查与 `/health == {"status":"ok","repository":"asyncpg"}`** 确认 `api` 正常且仅绑回环；随后**仅当操作者持有此前已完整通过 P9 B.1–B.4（`:684-715`）的明确记录时**，才在 **P10** 清理归零后直接进 **P11 → P11 后 3 行只读下载烟测**；否则 **P10** 归零后必须重跑 **P9 → P10 → P11 → P11 后 3 行只读下载烟测**。
- **路线 B · 已有生产卷**：⛔ **严禁走 `P6-RESET` 或 P9–P11**，立即转入下方 **P6「已有生产卷唯一有序迁移规程」**（`live-3-row` 历史 3 样本基线先跑 `0006/triage.sql` 到达 `S2`，`non-3-row` 全市场 100/4,219+ 股现网生产卷先跑只读 Catalog 阶段探针；随后按序执行待补齐的 `0007 → 0008 → 0009 → 0010 → 0011` 迁移并过 HEAD `P6b` **`332/332 PASS`**，再按所属路径分别做 `live-3-row` 原地 3 行烟测或 `non-3-row` 全市场 `legacy_compat` 回环/开流验证）。

---

## P5 · 在 NAS 上写配置文件（含真密码，⛔ 仅限 `VOLUME_ABSENT` + `ENV_ABSENT`）

**执行者：你**（这一步含真实密码，按本仓的安全规则我不代写；密码由命令当场随机生成，不会出现在屏幕上，也不会进入我的上下文；⛔ **禁止在 `VOLUME_EXISTS` 或已存在 `$DIR/.env` 时运行**）

⚠️ 这是一条**很长但只有一行**的命令（内联 `test ! -e "$D/.env"` 与 `set -C` 防覆写锁），请整行复制粘贴：

```
ssh agate1234@192.168.5.229 'set -e; D=/vol1/1000/agate1234/kline-trainer; test ! -e "$D/.env"; PW=$(openssl rand -hex 16); (set -C; umask 077; printf "POSTGRES_USER=kline\nPOSTGRES_PASSWORD=%s\nPOSTGRES_DB=kline_trainer\nDATABASE_URL=postgresql://kline:%s@db:5432/kline_trainer\nTRAINING_SETS_HOST_DIR=%s/training-sets\n" "$PW" "$PW" "$D" > "$D/.env"); chmod 600 "$D/.env"; echo WROTE_OK'
```

- ✅ 通过：最后一行打印 `WROTE_OK`

**判据（我来核，只看变量名不看值）**：

```
ssh $NAS "cd $DIR && env -i PATH=\"\$PATH\" env -u PYTHONOPTIMIZE python3 -c '
import re, sys
ALLOWED = {
    \"POSTGRES_USER\",
    \"POSTGRES_PASSWORD\",
    \"POSTGRES_DB\",
    \"DATABASE_URL\",
    \"TRAINING_SETS_HOST_DIR\",
    \"TRAINING_SETS_DIR\",
    \"API_BIND_HOST\",
    \"DB_BIND_HOST\",
}
def step(s, sq, dq):
    i, n, cont = 0, len(s), False
    while i < n:
        c = s[i]
        if sq:
            if c == chr(92):
                if i + 1 < n:
                    i += 2
                else:
                    cont = True
                    i += 1
            else:
                if c == chr(39):
                    sq = False
                i += 1
        elif dq:
            if c == chr(92):
                if i + 1 < n:
                    i += 2
                else:
                    cont = True
                    i += 1
            else:
                if c == chr(34):
                    dq = False
                i += 1
        else:
            if c == chr(92):
                if i + 1 < n:
                    i += 2
                else:
                    cont = True
                    i += 1
            elif c == chr(39):
                sq = True
                i += 1
            elif c == chr(34):
                dq = True
                i += 1
            elif c == chr(35) and (i == 0 or s[i - 1].isspace()):
                break
            else:
                i += 1
    return sq, dq, cont
try:
    in_sq = in_dq = in_cont = False
    with open(sys.argv[1], encoding=\"utf-8\", errors=\"replace\") as fh:
        for line in fh:
            raw = line.rstrip(chr(13) + chr(10))
            if in_sq or in_dq or in_cont:
                print(\"<redacted-non-kv-line>\")
                in_sq, in_dq, in_cont = step(raw, in_sq, in_dq)
                continue
            if not raw.strip() or raw.lstrip().startswith(chr(35)):
                continue
            m = re.match(r\"^([A-Za-z_][A-Za-z0-9_]*)=\", raw)
            if m:
                print(f\"{m.group(1)}=<hidden>\" if m.group(1) in ALLOWED else \"<redacted-unknown-key>\")
                in_sq, in_dq, in_cont = step(raw[m.end():], in_sq, in_dq)
            else:
                print(\"<redacted-non-kv-line>\")
                in_sq, in_dq, in_cont = step(raw, in_sq, in_dq)
except SystemExit:
    raise
except Exception:
    raise SystemExit(\"BAD_ENV_FILE\")
' .env"
```

- ✅ 通过：**恰好**打印 5 行，变量名依次是 `POSTGRES_USER` / `POSTGRES_PASSWORD` / `POSTGRES_DB` / `DATABASE_URL` / `TRAINING_SETS_HOST_DIR`（任何单/双引号或反斜杠跨行续行及非 `KEY=VALUE` 杂行一律输出 `<redacted-non-kv-line>` 而不泄露键名或原文，见异常行立即停查 `.env`）

---

## P6 · 起数据库（全新空卷建库 vs 已有生产卷唯一有序迁移规程）

**执行者：Claude**

**第一步，再次确认卷状态**：

```
ssh $NAS 'set -e; VOL_LIST="$(env -i PATH="$PATH" DOCKER_HOST="unix:///var/run/docker.sock" docker volume ls --format "{{.Name}}")"; printf "%s\n" "${VOL_LIST}" | grep -qx kline-trainer_pgdata && echo VOLUME_EXISTS || echo VOLUME_ABSENT; echo QUERY_OK'
```

- ✅ **`VOLUME_ABSENT` 且紧接 `QUERY_OK`**（全新空卷）：直接进第二步（起库 → 灌 `sql/schema.sql` → P6b 硬门 → P7）
- 🔁 **`VOLUME_EXISTS` 且紧接 `QUERY_OK`**（已有卷）：
  - 若属 P5-pre 已确认无生产数据的半成品新卷，按 P5-pre **F1 / F2 / F3** 续跑；
  - 若属**已有生产卷**：⛔ **严禁默认跳 `P6-RESET` 销毁**（`P6-RESET` 仅限显式独立授权的销毁重建），立即执行下方 **「已有生产卷唯一有序迁移规程」**：
- ❌ 没看到 `QUERY_OK`：这条命令自己没跑成，**别当成「卷不存在」**，先查 `ssh` / `docker`

> ⚠️ **看到 `VOLUME_EXISTS` 时刻意不写 `docker compose down -v`**（codex 评审 R3 的 high finding）：卷存在不代表可以丢；`down -v` 作用于当前目录解析出的项目，出错不可逆。

### 已有生产卷唯一有序迁移规程（`live-3-row` `0006/triage.sql` 五态分诊 + `0008..0011` / `non-3-row` 分阶段恢复检查点）

> 📌 **双基线分流铁律（`live-3-row` vs `non-3-row`）**：
> - **`live-3-row` 历史演示卷（严格 3 行训练集且停在 `S-PRE0005`..`0007`）**：先用 `0006/triage.sql` 五态分诊推进至 `S2`，再跑 `0007`..`0011`，后续可按需使用 `P8` 3 行快照与 `P15` 租约复位 smoke；
> - **`non-3-row` 全市场生产卷与 `AT_0007..AT_0011` 在库升级/回滚**：**禁止**跑 `0006/triage.sql`（行数 ≠ 3 必报 `S-UNKNOWN`）与 `P15`（避免误伤生产租约/行情状态），必须先执行下方只读目录探针 + **`SD-R8-OPEN-Major-M1` 阶段判别树（`Pre-Check 0 -> RP-5 -> RP-1 -> RP-2 -> RP-4 -> RP-3`）**。
> - **NAS 拓扑差异**：仓库 `backend/docker-compose.yml` 仅定义 `db` 与 `api`，无 Compose `scheduler` 服务；停服阶段必须同时停止 Compose `api`、任何单独拉起的 NAS `scheduler` 容器 / 宿主机 `python -m app.scheduler_main` 进程及宿主机 B2 CLI 写者，并核查 PG `pg_locks` 咨询锁 `1110727917 == 0`。

1. **停全部写者并确认对外入口关闭**：停止 `api`、任何独立部署的 `scheduler` 容器或宿主机 `app.scheduler_main` 进程、宿主机 B2 生成器 CLI，确认 `tailscale serve status` 输出 `No serve config`；确保 P4 已同步并 `ALL_SQL_SYNCED` 逐字节核对全部迁移 SQL：

```
ssh $NAS "cd $DIR && env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker compose --project-name kline-trainer --project-directory \"$DIR\" -f \"$DIR/docker-compose.yml\" --env-file \"$DIR/.env\" stop api && env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker ps --format '{{.Names}}\t{{.Image}}\t{{.Status}}' && (pgrep -af 'app\.scheduler_main' || echo NO_HOST_SCHEDULER)"
```

2. **确保 `db` 运行（使用受控 Compose 调用）后，先运行只读目录探针判定精确库态；若为 `live-3-row` 且尚未完成 `0006`，再只读执行 `0006/triage.sql`**：

```
ssh $NAS "cd $DIR && env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker compose --project-name kline-trainer --project-directory \"$DIR\" -f \"$DIR/docker-compose.yml\" --env-file \"$DIR/.env\" up -d db"
```

只读目录探针 SQL（`BEGIN READ ONLY; ... ROLLBACK;`，基于 `pg_tables` / `pg_sequences` / `pg_proc` / `information_schema.columns` / `pg_constraint` / `pg_index` 客观区分 `PRE_0007` / `AT_0007` / `AT_0008` / `AT_0009` / `AT_0010` / `AT_0011` / `PARTIAL_OR_DRIFT`）：

```sql
BEGIN READ ONLY;
WITH flags AS (
    SELECT
        to_regclass('public.stocks') IS NOT NULL AS has_stocks,
        to_regclass('public.klines') IS NOT NULL AS has_klines,
        to_regclass('public.stock_coverage') IS NOT NULL AS has_sc,
        to_regclass('public.training_sets') IS NOT NULL AS has_ts,
        to_regclass('public.user_training_sets') IS NOT NULL AS has_uts,
        to_regclass('public.users') IS NOT NULL AS has_users,
        to_regclass('public.refresh_tokens') IS NOT NULL AS has_rt,
        to_regclass('public.user_identities') IS NOT NULL AS has_ui,
        to_regclass('public.apple_auth_challenges') IS NOT NULL AS has_aac,
        to_regclass('public.apple_revocation_outbox') IS NOT NULL AS has_aro,
        to_regclass('public.sync_training_epochs') IS NOT NULL AS has_ste,
        to_regclass('public.sync_training_records') IS NOT NULL AS has_str,
        to_regclass('public.sync_trade_operations') IS NOT NULL AS has_sto,
        to_regclass('public.sync_deleted_identities') IS NOT NULL AS has_sdi,
        to_regclass('public.sync_user_settings') IS NOT NULL AS has_sus,
        to_regclass('public.sync_review_archives') IS NOT NULL AS has_sra,
        to_regclass('public.sync_pending_states') IS NOT NULL AS has_sps,
        EXISTS (
            SELECT 1 FROM pg_sequences
             WHERE schemaname = 'public' AND sequencename = 'sync_settled_seq'
        ) AS has_settled_seq,
        EXISTS (
            SELECT 1 FROM pg_sequences
             WHERE schemaname = 'public' AND sequencename = 'sync_state_seq'
        ) AS has_state_seq,
        EXISTS (
            SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace
             WHERE n.nspname = 'public' AND p.proname = 'is_valid_apple_revocation_credentials'
        ) AS has_apple_fn,
        EXISTS (
            SELECT 1 FROM information_schema.columns
             WHERE table_schema = 'public' AND table_name = 'users' AND column_name = 'email' AND is_nullable = 'YES'
        ) AS users_email_nullable,
        EXISTS (
            SELECT 1 FROM information_schema.columns
             WHERE table_schema = 'public' AND table_name = 'users' AND column_name = 'settled_seq_watermark'
        ) AS has_u_settled_col,
        EXISTS (
            SELECT 1 FROM information_schema.columns
             WHERE table_schema = 'public' AND table_name = 'users' AND column_name = 'state_seq_watermark'
        ) AS has_u_state_col,
        (SELECT count(*) FROM pg_tables WHERE schemaname = 'public') AS pub_table_cnt,
        (SELECT count(*) FROM pg_sequences WHERE schemaname = 'public') AS pub_seq_cnt,
        (SELECT count(*) FROM pg_locks WHERE locktype = 'advisory' AND objsubid = 1 AND granted AND ((classid::bigint << 32) | (objid::bigint & 4294967295)) = 1110727917) AS sched_locks
)
SELECT
    CASE
        WHEN has_stocks AND has_klines AND has_sc AND has_ts
             AND NOT has_uts AND NOT has_users AND NOT has_ui
             AND NOT has_ste AND NOT has_sus AND NOT has_settled_seq AND NOT has_state_seq
             AND pub_table_cnt = 4 AND pub_seq_cnt = 2
            THEN 'PRE_0007'
        WHEN has_stocks AND has_klines AND has_sc AND has_ts AND has_uts
             AND NOT has_users AND NOT has_rt AND NOT has_ui
             AND NOT has_ste AND NOT has_sus AND pub_table_cnt = 5 AND pub_seq_cnt = 2
            THEN 'AT_0007'
        WHEN has_stocks AND has_klines AND has_sc AND has_ts AND has_uts AND has_users AND has_rt
             AND NOT has_ui AND NOT has_aac AND NOT has_aro AND NOT has_apple_fn AND NOT users_email_nullable
             AND NOT has_ste AND NOT has_sus AND pub_table_cnt = 7 AND pub_seq_cnt = 2
            THEN 'AT_0008'
        WHEN has_stocks AND has_klines AND has_sc AND has_ts AND has_uts AND has_users AND has_rt
             AND has_ui AND has_aac AND has_aro AND has_apple_fn AND users_email_nullable
             AND NOT has_ste AND NOT has_settled_seq AND NOT has_u_settled_col
             AND NOT has_sus AND NOT has_state_seq AND pub_table_cnt = 10 AND pub_seq_cnt = 3
            THEN 'AT_0009'
        WHEN has_stocks AND has_klines AND has_sc AND has_ts AND has_uts AND has_users AND has_rt
             AND has_ui AND has_aac AND has_aro AND has_apple_fn AND users_email_nullable
             AND has_ste AND has_str AND has_sto AND has_sdi AND has_settled_seq AND has_u_settled_col
             AND NOT has_sus AND NOT has_sra AND NOT has_sps AND NOT has_state_seq AND NOT has_u_state_col
             AND pub_table_cnt = 14 AND pub_seq_cnt = 4
            THEN 'AT_0010'
        WHEN has_stocks AND has_klines AND has_sc AND has_ts AND has_uts AND has_users AND has_rt
             AND has_ui AND has_aac AND has_aro AND has_apple_fn AND users_email_nullable
             AND has_ste AND has_str AND has_sto AND has_sdi AND has_settled_seq AND has_u_settled_col
             AND has_sus AND has_sra AND has_sps AND has_state_seq AND has_u_state_col
             AND pub_table_cnt = 17 AND pub_seq_cnt = 5
            THEN 'AT_0011'
        ELSE 'PARTIAL_OR_DRIFT'
    END AS schema_stage,
    pub_table_cnt,
    pub_seq_cnt,
    sched_locks
FROM flags;
ROLLBACK;
```

`live-3-row` `0006/triage.sql` 仅在库尚停在 `0006` 及之前且确认为 3 行样本卷时运行：

```
ssh $NAS "cd $DIR && env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker compose --project-name kline-trainer --project-directory \"$DIR\" -f \"$DIR/docker-compose.yml\" --env-file \"$DIR/.env\" exec -T -e PGOPTIONS=\"-c search_path=public\" db psql -U kline -d kline_trainer -v ON_ERROR_STOP=1 -f - < sql/migrations/0006_training_sets_relative_file_path/triage.sql"
```

> ⚠️ **必须固定 `PGOPTIONS="-c search_path=public"`**：`0005/forward.sql` 引用未限定的 `training_sets`，因此整个迁移与分诊序列统一固定 `search_path=public`，防止其他 schema 中可能存在的同名遮蔽表拦截迁移 DDL/DML（`0006/*`、`triage.sql` 与 `p11c*` 亦已显式限定 `public.training_sets`）。

3. **按返回的 `state` 严格分支执行（`live-3-row` `0006` 前序阶段；`S-UNKNOWN` 严厉兜底优先，每步提交后必须复跑 `triage.sql` 确认状态推进）**：
   - **`S-UNKNOWN`**（除下面四个确定态外的一切情况，含 `sv_default='1'` 却行漂移/已是相对路径/`con_any > 0`、`con_any=1 & con_valid=0`、行数 ≠ 3、7 元组任一列不符）：**立即无条件停机**，仅只读导出 `training_sets`、`pg_constraint` 与 `schema_version` 默认值供人工排查，**严禁任何写库或 `P6-RESET`**；
   - **`S-PRE0005`**（`n_total=3 AND old_extra=0 AND old_missing=0 AND con_any=0 AND sv_default='1'`）：
     仅执行 `sql/migrations/0005_schema_version_fail_closed/forward.sql`（⛔ **此时数据库处于 62 项中间态，严禁跑最终 HEAD 332 项 P6b**）→ 复跑 `triage.sql` 确认为 **`S0`**：

```
ssh $NAS "cd $DIR && env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker compose --project-name kline-trainer --project-directory \"$DIR\" -f \"$DIR/docker-compose.yml\" --env-file \"$DIR/.env\" exec -T -e PGOPTIONS=\"-c search_path=public\" db psql -U kline -d kline_trainer -v ON_ERROR_STOP=1 -f - < sql/migrations/0005_schema_version_fail_closed/forward.sql"
```

   - **`S0`**（`n_total=3 AND old_extra=0 AND old_missing=0 AND con_any=0 AND sv_default IS NULL`）：
     执行 `sql/2026-12-02-qmt-nas-p11c-relativize-file-path.sql` → 复跑 `triage.sql` 确认为 **`S1`** → 执行 `sql/migrations/0006_training_sets_relative_file_path/forward.sql` → 复跑 `triage.sql` 确认为 **`S2`**：

```
ssh $NAS "cd $DIR && env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker compose --project-name kline-trainer --project-directory \"$DIR\" -f \"$DIR/docker-compose.yml\" --env-file \"$DIR/.env\" exec -T -e PGOPTIONS=\"-c search_path=public\" db psql -U kline -d kline_trainer -v ON_ERROR_STOP=1 -f - < sql/2026-12-02-qmt-nas-p11c-relativize-file-path.sql"
```

```
ssh $NAS "cd $DIR && env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker compose --project-name kline-trainer --project-directory \"$DIR\" -f \"$DIR/docker-compose.yml\" --env-file \"$DIR/.env\" exec -T -e PGOPTIONS=\"-c search_path=public\" db psql -U kline -d kline_trainer -v ON_ERROR_STOP=1 -f - < sql/migrations/0006_training_sets_relative_file_path/forward.sql"
```

   - **`S1`**（`n_total=3 AND new_extra=0 AND new_missing=0 AND con_any=0 AND sv_default IS NULL`）：
     **跳过 `p11c`**（严禁重跑），直接续跑上方的 `sql/migrations/0006_training_sets_relative_file_path/forward.sql` → 复跑 `triage.sql` 确认为 **`S2`**；
   - **`S2`**（`n_total=3 AND new_extra=0 AND new_missing=0 AND con_any=1 AND con_valid=1 AND sv_default IS NULL`）：
     **跳过 `p11c` 与 `0006/forward.sql`**，直接进入第 4 步。

4. **按精确阶段顺序执行 `0007 → 0008 → 0009 → 0010 → 0011` 前向迁移并过 HEAD `P6b` 硬门（332/332 PASS）**：
   - ⛔ **执行任何迁移 DDL 前的强制备份校验前提**：必须已完成 `STARTING_STAGE` 对应的 `pg_dump` 与下方「统一 Stage-Aware 备份深度核验器」校验（`BACKUP_OK=true`）并核查 `RELEASE_PROVENANCE_OK`（`TARGET_IMAGE_ID` 存在且容器标签 `org.opencontainers.image.revision == <target_sha>`）。
   - ⚠️ **自定义 `DEFAULT_TENANT_ID` 一致性铁律**：仅当 `STARTING_STAGE` 为 `PRE_0007`（即 `S2`）时执行 `0007/forward.sql`，且 `kline.legacy_tenant` **必须**与现网 `DEFAULT_TENANT_ID` 完全一致（默认 `anonymous_default`）：

```
ssh $NAS "cd $DIR && env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker compose --project-name kline-trainer --project-directory \"$DIR\" -f \"$DIR/docker-compose.yml\" --env-file \"$DIR/.env\" exec -T -e PGOPTIONS=\"-c search_path=public -c kline.legacy_tenant=${DEFAULT_TENANT_ID:-anonymous_default}\" db psql -U kline -d kline_trainer -v ON_ERROR_STOP=1 -f - < sql/migrations/0007_multi_tenant_user_training_sets/forward.sql"
```

   - 从当前实际所在阶段起，严格按序逐个补齐 **`0008` → `0009` → `0010` → `0011`** 前向迁移（中间态如须核对形态，须从对应基线提交 `git show <sha>:docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql` 执行阶段匹配 P6b，严禁拿 HEAD 332 项脚本验证中间态）：

```
ssh $NAS "cd $DIR && env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker compose --project-name kline-trainer --project-directory \"$DIR\" -f \"$DIR/docker-compose.yml\" --env-file \"$DIR/.env\" exec -T -e PGOPTIONS=\"-c search_path=public\" db psql -U kline -d kline_trainer -v ON_ERROR_STOP=1 -f - < sql/migrations/0008_auth_core/forward.sql"
```

```
ssh $NAS "cd $DIR && env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker compose --project-name kline-trainer --project-directory \"$DIR\" -f \"$DIR/docker-compose.yml\" --env-file \"$DIR/.env\" exec -T -e PGOPTIONS=\"-c search_path=public\" db psql -U kline -d kline_trainer -v ON_ERROR_STOP=1 -f - < sql/migrations/0009_apple_auth_and_outbox/forward.sql"
```

```
ssh $NAS "cd $DIR && env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker compose --project-name kline-trainer --project-directory \"$DIR\" -f \"$DIR/docker-compose.yml\" --env-file \"$DIR/.env\" exec -T -e PGOPTIONS=\"-c search_path=public\" db psql -U kline -d kline_trainer -v ON_ERROR_STOP=1 -f - < sql/migrations/0010_sync_settled_stream/forward.sql"
```

```
ssh $NAS "cd $DIR && env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker compose --project-name kline-trainer --project-directory \"$DIR\" -f \"$DIR/docker-compose.yml\" --env-file \"$DIR/.env\" exec -T -e PGOPTIONS=\"-c search_path=public\" db psql -U kline -d kline_trainer -v ON_ERROR_STOP=1 -f - < sql/migrations/0011_sync_state_stream/forward.sql"
```

   - 执行独立会话 HEAD **P6b** 硬门校验（165 列 + 119 约束〔含主键/外键〕+ 48 索引 = **332/332 PASS**；17 张 `public` 应用表 + 5 个序列〔含 `0009..0011` 新增 3 个序列〕）；
   - **`non-3-row` 全市场开服 / 重开唯一步序（严禁对全市场卷执行 `P15`）**：
     1. 使用防漂移覆盖文件 `$DIR/rollback-pin.override.yml`（`services.api.build: !reset null`、`image: ${TARGET_IMAGE_ID}`、`pull_policy: never`）与 `--no-build` 启动 `api`，核对运行容器 `.Image == $TARGET_IMAGE_ID` 且镜像标签 `org.opencontainers.image.revision == <target_sha>`；
     2. 回环 `http://127.0.0.1:8010` 分阶段验证（均在入站关闭下完成）：`/health` 与 `/readyz` 返回 `200`；`AUTH_MODE=legacy_compat` 下零写库烟测仅发送不带 `count` 的 `POST /training-sets/meta` `{}`（返回 `422` 验证路由可达且绝不触发租约分配；**严禁在烟测中传 `count` 调用 `POST /training-sets/meta`**）并用已知目录 ID 调用匿名无租约 `GET /training-set/<known_id>/download`（在 `ALLOW_LEGACY_LEASELESS_DOWNLOAD=true` 下返回 `200`），随后复核 `public.training_sets` 与 `public.user_training_sets` 行状态 **100% 零突变**；`/auth/me` 在 `0008+` 返回 `401`（`0007` 返回 `404`）；`/sync/settled/pull` 在 `0010+` 返回 `401`（`0007..0009` 返回 `404`）；`GET /sync/state` 在 `0011` 返回 `401`（`0010` 及以下返回 `404`）；若目标为 `AT_0007`（`9c6069c9`），注：NAS `backend/docker-compose.yml` 默认钉死 `AUTH_MODE=legacy_compat`（无 `Authorization` 请求头会回落到 `DEFAULT_TENANT_ID`，但任何显式携带 `Authorization: Bearer <token>` 的请求仍由 `app/auth.py:resolve_tenant_identity` 按当前 `AUTH_JWT_SECRET` 严格验签），必须在开服前记录 **`AUTH_JWT_SECRET` 轮换证明（`sha256(new) != sha256(old)` 且长度 `>= 32`）** 并实测旧 key 签发的 `usr_<32hex>` JWT 访问 `POST /training-sets/meta`（不带 `count`）返回 `401 Unauthorized`（新 key JWT 返回 `422` 且不占用租约）；
     3. 运行 `docs/runbooks/2026-08-24-qmt-nas-expose.sh boot-guard-status` 确认输出 `BOOT_GUARD_OK`；
     4. 执行全新 `P11b GATE PASS` 预检，**先原子持久化 `CUTOVER_ATTEMPTED=1`** 至活动检查点，再运行 `docs/runbooks/2026-08-24-qmt-nas-expose.sh open <secs>`，核对 `EXPOSE_OK` 与 HTTPS 端到端对等通过后，写入 `CUTOVER_OPENED=1`（`live-3-row` 演练则按后文 P8 3 行快照与 P15 规程执行）。

5. **统一 Stage-Aware 备份深度核验器（适用 `PRE_0007..AT_0011`，`verify-backup.sh` 仅留作历史 `P6-RESET`）**：
   - 在全部写者与入口已停稳后，**先在 `umask 077` 下创建私有 `chmod 700` 备份目录**（如 `$OPS_DIR/backups`，严禁在默认 `022` 掩码下直接生成含账号哈希/凭据密文/同步载荷的裸转储文件），对 `kline_trainer` 取 **`pg_dump -Fc --no-owner --no-privileges`** 并强制 `chmod 600`（经权限校验通过后再记录文件与 `sha256` 至检查点）；说明：因 PG 15 `pg_dump` 会把 15 条 `IN (...)` / `BETWEEN` CHECK 约束反编译为 `ARRAY[('...'::character varying)::text, ...]` 与展平括号，导致 `restore_check` 上直接跑逐字 `P6b` 出现预期外文本漂移，`restore_check` 采用「源库先过 `P6b` + 经一轮 `pg_dump -Fc --schema-only` / `pg_restore` 的 `_schema_rt_ref` 往返参考库比对规范化 `pg_dump --schema-only --no-owner --no-privileges` 逐字节对等」建立传递性结构等价：
   - 在一次性临时库 `restore_check`（`TEMPLATE template0`）内事务性还原（`pg_restore --single-transaction --no-owner --no-privileges --exit-on-error -d restore_check backup.dump`），依次完成：(a) 源库先通过 `STARTING_STAGE` 匹配的 `P6b` 硬门，且与同经 `pg_dump -Fc --schema-only` 往返还原的 `_schema_rt_ref` 各自导出并去掉注释/会话设置行后的 **`pg_dump --schema-only --no-owner --no-privileges` 逐字节完全相等**；(b) 排序后 `pg_tables` 表清单一致且每张表**逐行有序全字段内容 `md5`** 完全吻合；(c) 排序后 `pg_sequences` 清单、完整定义（含 `cache_size` / `min_value` / `max_value` / `increment_by`）以及逐序列直接查询 `SELECT last_value, is_called FROM public.<seq>` 一致；(d) `pg_depend`（`deptype = 'a'`）序列 `OWNED BY` 归属关系与源库完全一致；验毕立即 `DROP DATABASE restore_check` 与 `DROP DATABASE _schema_rt_ref`；
   - **恢复至新库并保持规范 `P6b` 文本的唯一步骤**（`RP-3` / `RP-4` 中止还原时适用）：先由受控 Git 基线 SQL（`git show <starting_sha>:backend/sql/schema.sql`）初始化全新库并通过 `STARTING_STAGE` `P6b`，再以 **`pg_restore --data-only --single-transaction --disable-triggers --no-owner --no-privileges --exit-on-error`** 事务性灌入数据与序列 `setval` 状态，最后复核 `STARTING_STAGE` `P6b` 与表/序列深度对等校验。

6. **NAS S0 三步 `&&` 回滚预检与全栈受控应急回滚（`0011 → 0010 → 0009 → 0008 → 0007 → 0006 → p11c`）**：
   - **Pre-DDL Release Provenance 门禁**：任何回滚 SQL 执行前，必须从 `<target_sha>` 构建并验证带 `org.opencontainers.image.revision=<target_sha>` 标签的镜像、锁定不可变 `TARGET_IMAGE_ID` 并在 `$DIR/rollback-pin.override.yml` 中写死 `build: !reset null` / `image: $TARGET_IMAGE_ID` / `pull_policy: never`；若目标 `AT_0007`（`9c6069c9`），同时完成并核验新旧 `AUTH_JWT_SECRET` 轮换。
   - **S0 三步 `&&` 回滚预检（全部以 `&&` 串联，任一步非 0 立即中止）**：(1) 确认 `tailscale serve status` 输出 `No serve config` 且全部写者与 `api`/`scheduler` 已停，锁 `1110727917 == 0`；(2) 用独立 `psql` 会话跑通当前阶段匹配的 `P6b` 硬门；(3) 取当前库全量逻辑备份并跑通上方「统一 Stage-Aware 备份深度核验器」。
   - **跨 `0009 → 0008` 前的有界受控排空与双级处置（NAS 无 Compose `scheduler`，且 `app.scheduler_main` 不接受 `--once` 参数）**：
     1. 在 `umask 077` 私有 `chmod 700` 目录下生成 `chmod 600 "$DRAIN_ENV"`（仅含白名单变量：`DATABASE_URL` 指向 `db:5432`、`STORAGE_BACKEND=local`、`SCHEDULER_MODE=reclaim_only`、`APPLE_AUTH_ENABLED=true`、`APPLE_ALLOWED_AUDIENCES`、`APPLE_TEAM_ID`、`APPLE_KEY_ID`、`APPLE_PRIVATE_KEY_PEM`、`APPLE_TOKEN_ENCRYPTION_KEYS`、`APPLE_TOKEN_ENCRYPTION_ACTIVE_KEY_ID` 及可选 `APPLE_HTTP_*`/`APPLE_REVOCATION_*`），锁定当前 `>= 0009` 发行镜像 `$DRAIN_IMAGE` 后执行：`docker run -d --name nas-apple-drain --network kline-trainer_default --env-file "$DRAIN_ENV" "$DRAIN_IMAGE" python -m app.scheduler_main && rm -f "$DRAIN_ENV"`。
     2. **正证据强验（严禁把启动失败误判成排空完成）**：停容器前必须先验证 `docker inspect -f '{{.State.Running}}' nas-apple-drain` 为 `true`，且 `SELECT count(*) FROM pg_locks WHERE locktype='advisory' AND objsubid=1 AND granted AND objid=1110727917;` 等于 **`1`**（证明容器确已在 `kline-trainer_default` 上解析 `db:5432` 并持有调度锁；若为 `0` 或容器已退出，**立即中止并查日志排障**）；随后在 `timeout 300s` 有界窗口内轮询 `public.apple_revocation_outbox`，直到到期行（`status='pending_retry' AND next_retry_at <= NOW()`）归 `0` 或观测到明确 `attempt_count`/日志投递推进后再停机。
     3. **有界停机、锁归零与双级处置**：执行 `docker stop -t 10 nas-apple-drain && docker rm -f nas-apple-drain`，复核 `nas-apple-drain` 已清理且 `pg_locks`（`objsubid=1 AND granted AND objid=1110727917`）等于 `0`；随后在 `umask 077` `chmod 700` 离线目录生成 `chmod 600` 导出，保存残留 `pending_retry` + `dead_letter` 行与全部活跃 `user_identities.revocation_credentials <> '{}'::jsonb` 凭据，**对活跃凭据必须完成「逐条离线解密调用 `https://appleid.apple.com/auth/revoke` 验证已吊销」或「取得书面明确放弃授权」二者之一**，方可填写下方 `0009/rollback.sql` 的两枚 `PGOPTIONS` 确认令牌。
   - **严格逆序受控执行（禁止 `psql -v` 冒充 GUC；仅按当前库阶段到目标阶段之间逐个执行，含数据非空时才允许追加对应 `ALLOW_DROP_POPULATED_*` / `CONFIRM_DISCARD_UNRESOLVED_APPLE_REVOCATIONS`）**：

`0011 → 0010`（非空 B 路须附 `-c kline.rollback_confirm=ALLOW_DROP_POPULATED_SYNC_STATE`）：

```
ssh $NAS "cd $DIR && env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker compose --project-name kline-trainer --project-directory \"$DIR\" -f \"$DIR/docker-compose.yml\" --env-file \"$DIR/.env\" exec -T -e PGOPTIONS=\"-c search_path=public -c kline.rollback_confirm=ALLOW_DROP_POPULATED_SYNC_STATE\" db psql -U kline -d kline_trainer -v ON_ERROR_STOP=1 -f - < sql/migrations/0011_sync_state_stream/rollback.sql"
```

`0010 → 0009`（非空 A 路须附 `-c kline.rollback_confirm=ALLOW_DROP_POPULATED_SYNC_SETTLED`）：

```
ssh $NAS "cd $DIR && env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker compose --project-name kline-trainer --project-directory \"$DIR\" -f \"$DIR/docker-compose.yml\" --env-file \"$DIR/.env\" exec -T -e PGOPTIONS=\"-c search_path=public -c kline.rollback_confirm=ALLOW_DROP_POPULATED_SYNC_SETTLED\" db psql -U kline -d kline_trainer -v ON_ERROR_STOP=1 -f - < sql/migrations/0010_sync_settled_stream/rollback.sql"
```

`0009 → 0008`（若仍存在 `pending_retry`/`dead_letter` 且已离线导出处置，须**同时**携带两枚 GUC 令牌）：

```
ssh $NAS "cd $DIR && env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker compose --project-name kline-trainer --project-directory \"$DIR\" -f \"$DIR/docker-compose.yml\" --env-file \"$DIR/.env\" exec -T -e PGOPTIONS=\"-c search_path=public -c kline.rollback_confirm=ALLOW_DROP_POPULATED_APPLE_AUTH -c kline.rollback_discard_unresolved_revocations=CONFIRM_DISCARD_UNRESOLVED_APPLE_REVOCATIONS\" db psql -U kline -d kline_trainer -v ON_ERROR_STOP=1 -f - < sql/migrations/0009_apple_auth_and_outbox/rollback.sql"
```

`0008 → 0007`（非空 auth 态须附 `-c kline.rollback_confirm=ALLOW_DROP_POPULATED_AUTH_CORE`，并强制先行轮换 `AUTH_JWT_SECRET`）：

```
ssh $NAS "cd $DIR && env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker compose --project-name kline-trainer --project-directory \"$DIR\" -f \"$DIR/docker-compose.yml\" --env-file \"$DIR/.env\" exec -T -e PGOPTIONS=\"-c search_path=public -c kline.rollback_confirm=ALLOW_DROP_POPULATED_AUTH_CORE\" db psql -U kline -d kline_trainer -v ON_ERROR_STOP=1 -f - < sql/migrations/0008_auth_core/rollback.sql"
```

`0007 → S2 (0006)` → `S0`（若需退回 `0007` 之前，须与前向 `kline.legacy_tenant` 同值，若已写入非遗留租户行或 `completed` 行则 fail-closed 中止，复核 `506f9c80` 63 项 / `b9ceb359` 62 项 P6b）：

```
ssh $NAS "cd $DIR && env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker compose --project-name kline-trainer --project-directory \"$DIR\" -f \"$DIR/docker-compose.yml\" --env-file \"$DIR/.env\" exec -T -e PGOPTIONS=\"-c search_path=public -c kline.legacy_tenant=${DEFAULT_TENANT_ID:-anonymous_default}\" db psql -U kline -d kline_trainer -v ON_ERROR_STOP=1 -f - < sql/migrations/0007_multi_tenant_user_training_sets/rollback.sql"
```

```
ssh $NAS "cd $DIR && env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker compose --project-name kline-trainer --project-directory \"$DIR\" -f \"$DIR/docker-compose.yml\" --env-file \"$DIR/.env\" exec -T -e PGOPTIONS=\"-c search_path=public\" db psql -U kline -d kline_trainer -v ON_ERROR_STOP=1 -f - < sql/migrations/0006_training_sets_relative_file_path/rollback.sql"
```

```
ssh $NAS "cd $DIR && env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker compose --project-name kline-trainer --project-directory \"$DIR\" -f \"$DIR/docker-compose.yml\" --env-file \"$DIR/.env\" exec -T -e PGOPTIONS=\"-c search_path=public\" db psql -U kline -d kline_trainer -v ON_ERROR_STOP=1 -f - < sql/2026-12-02-qmt-nas-p11c-rollback-file-path.sql"
```

   - 重启已锁定的 `$TARGET_IMAGE_ID` 时使用 `--no-build` 并附带 `-f rollback-pin.override.yml`（置于 `--env-file "$DIR/.env"` 之后）：

```
ssh $NAS "cd $DIR && env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker compose --project-name kline-trainer --project-directory \"$DIR\" -f \"$DIR/docker-compose.yml\" --env-file \"$DIR/.env\" -f \"$DIR/rollback-pin.override.yml\" up -d --no-build api && env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker inspect -f '{{.Image}} {{index .Config.Labels \"org.opencontainers.image.revision\"}}' kline-trainer-api-1"
```

---

### `SD-R8-OPEN-Major-M1` 正式关闭：全流程断点与互斥五态恢复检查点（Phase-Split Recovery Checkpoints）

> 🛡️ **治理溯源与正式关闭声明**：`SD-R8-OPEN-Major-M1` 源自历史 NAS 运维规程缺少升级/回滚中途中断后的客观断点恢复与切流后防逆序覆盖判据。本节为全部 5 条恢复路径提供基于只读 SQL、进程/锁/入口检测与原子检查点指针的**数学互斥 + 全覆盖**判定规程；**本 PR 合入即正式声明：`SD-R8-OPEN-Major-M1: CLOSED`，签发「生产 NAS / Cloud 升级与切流许可」**。

#### 活动 `OP_ID` 选择与 `Pre-Check 0`（任何异常立即 `HARD STOP`）

- 每次升级或回滚开工前，仅允许在 `$OPS_DIR/checkpoints/` 下存在**唯一**一个未归档活动检查点，并由唯一指针 `$OPS_DIR/checkpoints/current.env` 指向 `$OPS_DIR/checkpoints/<OP_ID>.env`（字段：`OP_ID`、`OPERATION=upgrade|rollback`、`BASELINE_PROFILE=live-3-row|non-3-row`、`STARTING_STAGE`、`TARGET_STAGE`、`TARGET_SHA`、`TARGET_IMAGE_ID`、`BACKUP_FILE`、`BACKUP_SHA256`、`BACKUP_VERIFIED_STAGE`、`EVER_EXPOSED=0|1`、`POST_OPEN_BACKUP_FILE`、`POST_OPEN_BACKUP_SHA256`、`POST_OPEN_BACKUP_STAGE`、`CUTOVER_ATTEMPTED=0|1`、`CUTOVER_OPENED=0|1`、`JWT_ROTATED=0|1`）。
- **`EVER_EXPOSED=1` 单调暴露哨兵（不可逆直到完整收官）**：只要该次 `OP_ID` 曾写入 `CUTOVER_ATTEMPTED=1` / `CUTOVER_OPENED=1` 或观测过暴露窗口，进入 `RP-5` 时**立即先持久化 `EVER_EXPOSED=1`**；后续 `RP-5B-1` 续开期间**永远保留 `EVER_EXPOSED=1` 且绝不覆盖原始 `STARTING_STAGE` 的 `BACKUP_*` 字段**（新保全的 `TARGET_STAGE` 备份单独写入 `POST_OPEN_BACKUP_*`），确保即使在 `RP-5B-1` 重启、预检或 `CUTOVER_ATTEMPTED=1` 之前/之后任意时刻再次中断，仍 100% 确定性回到 **`RP-5`**，**绝不**退回允许覆盖恢复的 `RP-4` 或触发 `Pre-Check 0` 假阻断！
- 一次操作完全成功开服（`EXPOSE_OK` + HTTPS 对等 + `CUTOVER_OPENED=1`）或彻底中止归位后，方可将 `<OP_ID>.env` 移入 `$OPS_DIR/checkpoints/archived/` 并删除 `current.env`。
- **`Pre-Check 0` 强停检查（以下任一成立即 `HARD STOP` 人工核对，严禁自动猜测修复）**：
  1. 非归档检查点超过 1 个，或 `current.env` 缺失/指向不存在文件/`OP_ID` 不匹配；
  2. `STARTING_STAGE == TARGET_STAGE`，或阶段序与 `OPERATION` 矛盾（如 `upgrade` 却 `TARGET_STAGE < STARTING_STAGE`）；
  3. 状态矛盾：`CUTOVER_OPENED == 1 AND CUTOVER_ATTEMPTED == 0`；
  4. 尚未开服且未曾暴露却已偏离基线且起始备份无效：`schema_stage != STARTING_STAGE AND EVER_EXPOSED == 0 AND CUTOVER_ATTEMPTED == 0 AND CUTOVER_OPENED == 0 AND NOT BACKUP_OK`。

#### 实测布尔观测变量与唯一判定优先级（`Pre-Check 0 -> RP-5 -> RP-1 -> RP-2 -> RP-4 -> RP-3`）

- `API_RUNNING`：Compose `api` 容器处于 `running`；
- `EXTERNAL_WRITERS_ACTIVE`：独立 `scheduler` 容器 / 宿主机 `app.scheduler_main` / 宿主机 B2 CLI 任一存活，或 `sched_locks > 0`（咨询锁 `1110727917`）；`WRITERS_ACTIVE = API_RUNNING OR EXTERNAL_WRITERS_ACTIVE`；
- `INGRESS_ACTIVE`：`tailscale serve status` 不是明确 `No serve config`（命令失败/超时一律 fail-closed 视为 `true`）；
- `BACKUP_OK`：`BACKUP_VERIFIED_STAGE == STARTING_STAGE` 且 `BACKUP_FILE` 存在且 `sha256` 吻合；
- `STAGE_P6B_OK`：`schema_stage` 对应的该阶段 `P6b`（`PRE_0007`..`AT_0011`）通过；

> ✅ **互斥全覆盖证明**：若 `RP-5` 成立直接入 `RP-5`；否则 `NOT RP-5` 分成四枚互斥桶：`schema_stage == STARTING_STAGE AND STAGE_P6B_OK` 下按 `(INGRESS_ACTIVE OR WRITERS_ACTIVE OR NOT BACKUP_OK)`（`RP-1`）vs `NOT (INGRESS_ACTIVE OR WRITERS_ACTIVE) AND BACKUP_OK`（`RP-2`）；`schema_stage == TARGET_STAGE AND STAGE_P6B_OK AND NOT INGRESS_ACTIVE AND NOT EXTERNAL_WRITERS_ACTIVE AND BACKUP_OK`（`RP-4`，刻意允许 `API_RUNNING` 为 `true`/`false`，覆盖 `CUTOVER_ATTEMPTED=1` 前的 `api` 烟测窗口）；其余一切非 `RP-5` 状态（中间阶段、`PARTIAL_OR_DRIFT`、`STAGE_P6B_OK == false` 或 `TARGET_STAGE` 下仍有未停净外部写者 `EXTERNAL_WRITERS_ACTIVE`）全部由 `RP-3` 兜底接管。

| 恢复路径 | 客观 SQL / 命令前置判定（按优先序命中即止） | 允许的确定性操作（续跑 / 安全退回） |
|---|---|---|
| **`RP-5`（切流窗口期或已开服后异常恢复，高优先）** | `EVER_EXPOSED == 1 OR CUTOVER_OPENED == 1 OR CUTOVER_ATTEMPTED == 1 OR (INGRESS_ACTIVE == true AND schema_stage == TARGET_STAGE)` | **Step 5A（先置位单调哨兵并收口保全，严禁任何 DDL）**：立即**先原子写入 `EVER_EXPOSED=1`** → `expose.sh close` → 停全部 `api` 与 `EXTERNAL_WRITERS_ACTIVE` → 校验当前库确处于 `TARGET_STAGE` 且 `TARGET_STAGE`-matched `P6b` PASS → 在 `umask 077` `0700` 目录取并深度校验一份**当前阶段 `TARGET_STAGE` 新鲜备份**，单独写入 `POST_OPEN_BACKUP_FILE` / `POST_OPEN_BACKUP_SHA256` / `POST_OPEN_BACKUP_STAGE=TARGET_STAGE`（**保留原 `STARTING_STAGE` 备份记录不动**，同时完整保留切流开启后的真实用户写库）。<br>**Step 5B-1（写保护续开当前已达 `TARGET_STAGE` — 保持同一活动 `OP_ID` 与 `EVER_EXPOSED=1`）**：**保留当前 `$OPS_DIR/checkpoints/current.env` 指向的同一活动 `OP_ID` 且永远保持 `EVER_EXPOSED=1`**（不修改 `STARTING_STAGE != TARGET_STAGE`，不清除 `EVER_EXPOSED=1`，因此重防备前后任何再次中断都 100% 确定性重入 `RP-5`、永不退入允许覆盖还原的 `RP-4`），可安全清零本轮窗口临时标志 `CUTOVER_ATTEMPTED=0` / `CUTOVER_OPENED=0` 后复核 `$TARGET_IMAGE_ID` + OCI 标签 + 回环分阶段零写入烟测（若 `AT_0007` 同步核验新 `AUTH_JWT_SECRET` `POST /training-sets/meta` `401`）+ `expose.sh boot-guard-status`（`BOOT_GUARD_OK`）+ `P11b GATE PASS`，在同一活动 `OP_ID` 上原子写入 `CUTOVER_ATTEMPTED=1` → `expose.sh open` → 确认 `EXPOSE_OK` 与 HTTPS 端到端对等通过后写入 `CUTOVER_OPENED=1`，**仅在 `CUTOVER_OPENED=1` 落盘收官后方将 `<OP_ID>.env` 移入 `archived/` 并删除 `current.env`**。<br>⛔ **`live-3-row` `P15` 冲突禁令**：若在 `live-3-row` 上曾误触发或中断，**严禁**在写保护的 `RP-5B-1` 下自动运行破坏性 `P15`；Step 5A 保全备份后保持入口关闭，仅在操作者独立授权重测后才允许重入。<br>**Step 5B-2（新授权继续回滚至 `NEW_TARGET_STAGE < current_stage`）**：以 Step 5A 刚验证好的 `POST_OPEN_BACKUP_*`（当前阶段 `current_stage`）与当前阶段 `P6b` 为基线过 `S0` 三步 `&&` 预检（如跨 `0009` 则按有界 `nas-apple-drain` 停止与双级处置规程执行；补核 `NEW_TARGET_STAGE` 的 `TARGET_IMAGE_ID`），归档旧点后创建新 `OP_ID`（`OPERATION=rollback`, `STARTING_STAGE=<current_stage>`, `TARGET_STAGE=<NEW_TARGET_STAGE>`, `EVER_EXPOSED=0`, `CUTOVER_ATTEMPTED=0`, `CUTOVER_OPENED=0`, `BACKUP_FILE=$POST_OPEN_BACKUP_FILE`, `BACKUP_SHA256=$POST_OPEN_BACKUP_SHA256`, `BACKUP_VERIFIED_STAGE=<current_stage>`）并按逆序执行待跑 `rollback.sql`。 |
| **`RP-1`（停服 / 备份前或停服不净阶段）** | `NOT RP-5 AND schema_stage == STARTING_STAGE AND STAGE_P6B_OK AND (INGRESS_ACTIVE OR WRITERS_ACTIVE OR NOT BACKUP_OK)` | **零 DDL**：先 `expose.sh close` 并停全部 `api` 与外部写者至 `sched_locks == 0` → 执行 `STARTING_STAGE` 对应 `P6b` → 按「统一 Stage-Aware 备份深度核验器」产出并校验备份 → 持久化 `BACKUP_OK=true`，自然进入 `RP-2`（或按原释放直接启动 `STARTING_STAGE` 镜像）。 |
| **`RP-2`（已停稳已验备、尚未执行任何迁移 DDL）** | `NOT RP-5 AND schema_stage == STARTING_STAGE AND STAGE_P6B_OK AND NOT INGRESS_ACTIVE AND NOT WRITERS_ACTIVE AND BACKUP_OK` | **续跑**：按 `OPERATION` 从 `STARTING_STAGE` 起顺序执行待执行 `forward.sql`（若回滚跨 `0009` 先跑独立排空与双级处置后跑 `rollback.sql`）；<br>**中止**：零 DDL 清理临时文件，用 `STARTING_STAGE`-pinned 镜像重启并重开入口，归档检查点。 |
| **`RP-4`（迁移 DDL 已到 `TARGET_STAGE`、尚未开服或预写 `CUTOVER_ATTEMPTED`）** | `NOT RP-5 AND schema_stage == TARGET_STAGE AND STAGE_P6B_OK AND NOT INGRESS_ACTIVE AND NOT EXTERNAL_WRITERS_ACTIVE AND BACKUP_OK` | **续开服**：按 `non-3-row`（`TARGET_IMAGE_ID` + 回环分阶段烟测 + `boot-guard-status` + `P11b GATE PASS` → `CUTOVER_ATTEMPTED=1` → `expose.sh open` → `CUTOVER_OPENED=1`）或 `live-3-row`（`P8..P16`）完成开服；<br>**切流前中止**：先停 `api`，若 `OPERATION=rollback` 严禁重放前向 DDL，必须按「受控 Git 基线 SQL 建表 + `pg_restore --data-only --single-transaction --disable-triggers --no-owner --no-privileges --exit-on-error`」还原已验 `STARTING_STAGE` `-Fc` 备份（`upgrade` 可按需回滚或还原备份），再恢复原 `STARTING_STAGE` 服务。 |
| **`RP-3`（中间多步阶段、`PARTIAL_OR_DRIFT`、`P6b` 失配或 `TARGET_STAGE` 残留外部写者）** | `NOT RP-5 AND NOT (RP-1 OR RP-2 OR RP-4)` | 先强制关闭入口并停全部写者（含 `api` 与 `EXTERNAL_WRITERS_ACTIVE`），再按两子态分支：<br>**子态 3A（清晰中间态 `AT_0007..AT_0010` 且阶段对应 `P6b == PASS` 且 `BACKUP_OK`）**：`upgrade` 可继续顺序执行剩余 `forward.sql`（或有序回滚 / 还原备份）；`rollback` 可继续剩余 `rollback.sql`，但若须中止则**严禁重放任何 `forward.sql`**，**必须**按「受控 Git 基线 SQL 建表 + `pg_restore --data-only --single-transaction --disable-triggers`」整库还原 `STARTING_STAGE` 已验 `-Fc` 备份以防丢失非空用户或凭据数据。<br>**子态 3B（`PARTIAL_OR_DRIFT`、`STAGE_P6B_OK == false` 或意外外部写者活动）**：**立即 `HARD STOP`**，仅做只读诊断导出并强制按「受控 Git 基线 SQL 建表 + `pg_restore --data-only --single-transaction --disable-triggers`」从 `STARTING_STAGE` 已验 `-Fc` 备份事务性还原至临时/目标库并重过 `STARTING_STAGE` `P6b` 后再决策。 |

- **正式结论**：`SD-R8-OPEN-Major-M1: CLOSED`（以通过全部 ops 守卫门禁、行为实测与本 PR L3 独立评审并合入为准）— 签发 **「生产 NAS / Cloud 升级与切流许可」**。

**第二步，起数据库**：

```
ssh $NAS "cd $DIR && env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker compose --project-name kline-trainer --project-directory \"$DIR\" -f \"$DIR/docker-compose.yml\" --env-file \"$DIR/.env\" up -d db"
```

---

### P6-RESET · 销毁旧数据卷（**仅限显式独立授权的破坏性重建，⛔ 已有生产卷与半成品新卷禁止默认走此节**）

只有经操作者显式独立授权销毁重建时才走这一节（已有生产卷默认走 P6 唯一有序迁移规程，半成品新卷走 P5-pre `F1`/`F2`/`F3`）。

> ⚠️ **这一节的次序是判据的一部分**（codex 评审 R22）：备份**必须在你点头之后、且在写入已经停住之后**才做，做完立刻销毁，中间不留空档。
> 早先的排法是「先备份并校验 → 再等你点头 → 再销毁」—— 等待你点头的时间是**不确定**的，这期间任何提交的写入都**不在那份备份里，却会随卷一起被销毁**。而且 `docker compose up -d db` **并不证明没有写入方**（`api` 容器可能还跑着）。

**门 1 · 确认要动的确实是我们的项目**（防 `$DIR` 写错打到别的项目）

```
ssh $NAS "grep -qx kline-trainer-deploy $DIR/.kline-trainer-deploy && echo DIR_OK || echo DIR_WRONG"
```

- ✅ 通过：打印 `DIR_OK`

```
ssh $NAS "grep -qx 'name: kline-trainer' \"$DIR/docker-compose.yml\" && echo PROJECT_NAME_OK"
```

- ✅ 通过：输出**恰好**是 `PROJECT_NAME_OK`。不是的话**立刻停**，先查 `$DIR`（刻意直接校验编排文件首部 `name:`，绝不裸输出完整 `docker compose config` 以防泄漏 `.env` 口令）。

**门 2 · 建立写入屏障，然后才看这个卷里有什么**

> ⚠️ **这道屏障必须从这里一直保持到卷被删掉**（codex 评审 R23）。
> 上一版只做了两件不够的事：停掉后端、然后查一次 `pg_stat_activity`。可是那是**一次性快照，不是屏障** —— 查完之后任何人都还能连进来写，那笔写入既不在备份里、又会随卷一起消失；甚至可能在某张表的指纹算完之后才提交，于是校验还报「一致」。
> 现在的做法：**把整套服务停掉，改用一个无网络隔离（`--network none`）且禁 TCP 监听（`listen_addresses=''`，仅容器内 Unix socket 可达）的不发布端口临时容器挂那个卷**。既无容器网络接入、又无 TCP 监听与端口映射 = 网络与同宿其他容器根本连不进来，这是**能证明**的写入屏障，而不是一句约定。

**2a · 停掉整套服务**（连数据库一起停，才能把卷交给临时容器）

```
ssh $NAS "cd $DIR && env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker compose --project-name kline-trainer --project-directory \"$DIR\" -f \"$DIR/docker-compose.yml\" --env-file \"$DIR/.env\" down && env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker compose --project-name kline-trainer --project-directory \"$DIR\" -f \"$DIR/docker-compose.yml\" --env-file \"$DIR/.env\" ps --format '{{.Service}} {{.State}}'"
```

- ✅ 通过：`ps` 输出为空（没有任何服务在跑）

**2b · 用「无网络隔离（`--network none`）+ 禁 TCP（`listen_addresses=''`）」的临时容器挂上那个卷**

```
ssh $NAS "env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker run -d --network none --name kline-trainer-reset-db -v kline-trainer_pgdata:/var/lib/postgresql/data postgres:15.12@sha256:8f6fbd24a12304d2adc332a2162ee9ff9d6044045a0b07f94d6e53e73125e11c -c listen_addresses='' && echo STARTED"
```

```
ssh $NAS "for i in \$(seq 1 30); do env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker exec kline-trainer-reset-db pg_isready -U kline >/dev/null 2>&1 && break; sleep 1; done; env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker exec kline-trainer-reset-db pg_isready -U kline"
```

- ✅ 通过：打印 `accepting connections`

**2c · 证明写入屏障成立（网络 `none` + 零发布端口 + 仅 Unix socket + 零并发会话，缺一即停）**

```
ssh $NAS "set -e; NM=\$(env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker inspect -f '{{.HostConfig.NetworkMode}}' kline-trainer-reset-db); PT=\$(env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker port kline-trainer-reset-db); LA=\$(env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker exec kline-trainer-reset-db psql -v ON_ERROR_STOP=1 -tA -U kline -d kline_trainer -c \"SHOW listen_addresses;\"); CNT=\$(env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker exec kline-trainer-reset-db psql -v ON_ERROR_STOP=1 -tA -U kline -d kline_trainer -c \"SELECT count(*) FROM pg_stat_activity WHERE datname='kline_trainer' AND pid <> pg_backend_pid();\"); echo \"网络模式: \$NM\"; echo \"发布的端口: [\$PT]\"; echo \"listen_addresses: [\$LA]\"; echo \"并发会话数: \$CNT\"; [ \"\$NM\" = \"none\" ] && [ -z \"\$PT\" ] && [ -z \"\$LA\" ] && [ \"\$CNT\" = \"0\" ] && echo BARRIER_OK"
```

- ✅ 通过：四个探针命令均以 `0` 退出且末尾打印 **`BARRIER_OK`**（`网络模式: none`、端口列表 `[]`、`listen_addresses: []`、`并发会话数: 0`）
- ❌ 命令失败或未打印 `BARRIER_OK`：**立刻停**，屏障没建立起来

**2d · 看清楚里面有什么**（这些数字等下要给你看）

```
ssh $NAS "env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker exec kline-trainer-reset-db psql -tA -U kline -d kline_trainer -c \"SELECT tablename || ' = ' || (xpath('/row/c/text()', query_to_xml('SELECT count(*) c FROM ' || quote_ident(tablename), false, true, '')))[1]::text || ' 行' FROM pg_tables WHERE schemaname='public' ORDER BY tablename;\""
```

- ✅ 通过：打印 4 张表各自的行数

**门 3 · 报给你，等你明确点头**

我会把门 2d 看到的**每张表的行数**报给你。⛔ **在你明确回复「销毁」之前，下面的步骤一律不执行。**

⚠️ 等待期间**屏障一直保持着**（临时容器处于 `--network none` 且 `listen_addresses=''`，仅允许本机维护者显式 `docker exec` 经 Unix socket 执行只读检查/备份），所以这段等待**不再产生写入丢失窗口**。

**门 4 · 点头之后：备份 → 校验 → 立刻销毁**（屏障全程不撤）

**4a · 定备份文件名**（在你自己的终端里跑，只设一个变量）

```
BK=$DIR/backup-before-reset-$(date +%Y%m%d-%H%M%S).dump
```

**4b · 备份（无管道；失败就不改名）**

```
ssh $NAS "env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker exec kline-trainer-reset-db pg_dump -U kline -d kline_trainer -Fc > $BK.tmp && mv $BK.tmp $BK && echo DUMP_OK"
```

- ✅ 通过：打印 `DUMP_OK`
- ❌ 没打印 `DUMP_OK`：备份失败，**立刻停**

> ⚠️ **刻意不用 `pg_dump ... | gzip > 文件`**（codex 评审 R4，**已实测**）：那条管道没开 `pipefail`，`pg_dump` 失败时**整条管道的退出码仍然是 0**，`gzip` 会产出一个 **20 字节、`gzip -t` 能通过、内容 0 行**的空文件 —— 判据会打印「备份没问题」，紧接着卷就被销毁。

**4c · 结构校验：备份里必须含 4 张表的数据**

```
ssh $NAS "env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker exec -i kline-trainer-reset-db pg_restore --list < $BK" | grep -c 'TABLE DATA'
```

- ✅ 通过：打印 `4`（实测：空文件与截断文件在这一步都会被拒）

**4d · 语义校验：把备份真恢复到临时库，逐表比对**

```
ssh $NAS "env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker exec kline-trainer-reset-db psql -q -U kline -d postgres -c 'DROP DATABASE IF EXISTS restore_check;' -c 'CREATE DATABASE restore_check;'"
```

```
ssh $NAS "env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker exec -i kline-trainer-reset-db pg_restore -U kline -d restore_check --no-owner < $BK && echo RESTORE_OK"
```

```
ssh $NAS "env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" $DIR/2026-08-24-qmt-nas-verify-backup.sh kline-trainer-reset-db kline_trainer restore_check"
```

- ✅ 通过：上一条打印 `RESTORE_OK`；这一条最后一行是 `VERIFY_OK: 4 张表的行数与内容指纹逐表一致，备份可恢复`
- ❌ 打印 `VERIFY_FAILED`：**立刻停**，备份不可信，**绝不销毁卷**。它会把哪张表对不上直接列出来

> ⚠️ **为什么要逐表验，而不是只看 `training_sets`**（codex 评审 R21）：
> `pg_restore --list` 里出现 4 条 `TABLE DATA` **只能证明归档里有这四个条目**，证明不了另外三张表（`klines` / `stocks` / `stock_coverage`）的行有没有被完整带走。于是「备份里少了 6 万行 K 线」这种情况会一路通过 —— 然后卷就被销毁了，不可逆。
> 现在这个脚本逐表比对**行数 + 内容 md5 指纹**（按主键排序后整行拼接），并断言两边**恰好**都是那 4 张表。
> **判别力已实测**（四档）：完整备份 → `VERIFY_OK`；**恢复库少了一半 `klines` 行而 `training_sets` 正常** → 抓出并列出差异；**行数相同但内容被改** → 指纹抓出；**恢复库少一张表** → 表清单判据抓出。退出码直验：不一致 1、一致 0。

**4e · 拆掉临时容器并销毁卷**（⚠️ 不可逆；**显式指名那一个卷**）

先记下销毁前的卷总数（用来证明只删掉了一个）：

```
ssh $NAS 'env -i PATH="$PATH" DOCKER_HOST="unix:///var/run/docker.sock" docker volume ls --format "{{.Name}}" | grep -c . ; echo QUERY_OK'
```

```
ssh $NAS "env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker rm -f kline-trainer-reset-db && env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker volume rm kline-trainer_pgdata && echo REMOVED"
```

```
ssh $NAS 'env -i PATH="$PATH" DOCKER_HOST="unix:///var/run/docker.sock" docker volume ls --format "{{.Name}}" | grep -qx kline-trainer_pgdata && echo STILL_THERE || echo GONE; echo QUERY_OK'
```

- ✅ 通过：打印 `GONE` **且**紧接着打印 `QUERY_OK`

```
ssh $NAS 'env -i PATH="$PATH" DOCKER_HOST="unix:///var/run/docker.sock" docker volume ls --format "{{.Name}}" | grep -c . ; echo QUERY_OK'
```

- ✅ 通过：卷总数比刚才记下的**恰好少 1**，且打印 `QUERY_OK` —— 证明只删掉了那一个，没误伤别的项目

**⚠️ 中途放弃怎么办**：如果在门 3 或门 4 中途决定不销毁了，**必须把临时容器拆掉**，否则它会一直占着那个卷、compose 起不来：

```
ssh $NAS "env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker rm -f kline-trainer-reset-db && echo CLEANED"
```

销毁后回到 P6 第二步。

**第三步，等它健康**：

```
ssh $NAS "cd $DIR && env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker compose --project-name kline-trainer --project-directory \"$DIR\" -f \"$DIR/docker-compose.yml\" --env-file \"$DIR/.env\" ps --format '{{.Service}} {{.State}} {{.Status}}'"
```

- ✅ 通过：`db running Up ... (healthy)`

**第四步，确认挂的是新卷**：

```
ssh $NAS "env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker inspect kline-trainer-db-1 --format '{{range .Mounts}}{{.Name}} -> {{.Destination}}{{end}}'"
```

- ✅ 通过：输出是 `kline-trainer_pgdata -> /var/lib/postgresql/data`
- ❌ 若出现 `backend_pgdata`：**立刻停止**，编排文件的项目名没生效

**第五步，灌建表脚本**：

```
ssh $NAS "cd $DIR && env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker compose --project-name kline-trainer --project-directory \"$DIR\" -f \"$DIR/docker-compose.yml\" --env-file \"$DIR/.env\" exec -T -e PGOPTIONS=\"-c search_path=public\" db psql -v ON_ERROR_STOP=1 -U kline -d kline_trainer -f - < sql/schema.sql > /tmp/schema-load.log 2>&1 && echo SCHEMA_LOAD_OK || echo SCHEMA_LOAD_FAILED"
```

```
ssh $NAS "grep -c ERROR /tmp/schema-load.log; echo GREP_DONE"
```

- ✅ 通过：第一条打印 `SCHEMA_LOAD_OK`，第二条打印 `0` 且随后打印 `GREP_DONE`
- ❌ 任一条不符：**停止**

> ⚠️ 刻意不用 `| tail -5` 判断。日志前面出现的 `ERROR` 会被 `tail` 整个截掉 —— 那正是最需要看到的那一行。

⚠️ `\dt` 能列出 4 张表**不算通过** —— 建表脚本全是「已存在就跳过」，旧卷会让它什么都不改却报成功。真正的判据是下一步 P6b。

---

## P6b · 直接查数据库的**实际形状**（硬门）

**执行者：Claude**

```
ssh $NAS "cd $DIR && env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker compose --project-name kline-trainer --project-directory \"$DIR\" -f \"$DIR/docker-compose.yml\" --env-file \"$DIR/.env\" exec -T -e PGOPTIONS=\"-c search_path=public\" db psql -U kline -d kline_trainer -f - < sql/2026-08-24-qmt-nas-p6b-schema-shape-check.sql"
```

- ✅ 通过：命令**只打印不合格项**，所以健康库上表格是 `(0 rows)`，末尾出现 `NOTICE: P6b GATE PASS: 165 列 + 119 约束（含主键/外键）+ 48 索引，逐条吻合且无多余项`（共 `332/332 PASS`，对应 HEAD `0011` 17 张应用表 + 5 个序列〔含 `0009..0011` 新增 `3` 个序列〕、`schema.sql` md5 `cf73b3d7b73bb693eff7a17f6a96adc2`、HEAD `p6b` md5 `2f18793daf9c9573cb5e78541c5ad43c`）。
- 📌 **中间阶段校验规则**：升级或回滚停留于中间阶段时，必须使用对应提交的历史 `p6b`（`git show <sha>:docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql`），严禁拿 HEAD `332` 项脚本校验中间阶段：`0006` (`506f9c80`, `63/63`) / `0007` (`9c6069c9`, `81/81`) / `0008` (`a145a51e`, `116/116`) / `0009` (`649d7efc`, `179/179`) / `0010` (`025e4fc8`, `277/277`) / `0011` (`a8e5f119`, `332/332`)。
- ❌ 有任何一行被打出来：命令会以**非零码**退出并打印 `P6b GATE FAIL`。**严禁直接默认跳 `P6-RESET`**：
  - 若为**全新空卷**或已获独立销毁授权的重建：停下核查 `schema.sql` 与快照是否对齐或走授权 `P6-RESET`；
  - 若为**半成品新卷**：转回 P5-pre **F1** 核查（`CREATE TABLE IF NOT EXISTS` 仅覆盖缺失表；错表结构需停机授权 `P6-RESET`）；
  - 若为**已有生产卷**（⛔ **严禁走 `P6-RESET` 销毁**）：先比对 NAS 上 `sql/2026-08-24-qmt-nas-p6b-schema-shape-check.sql` 与仓库 HEAD 的 `diff -q` 排查快照过期，若快照最新再按失败标签参照 `0005/README.md`、`0006/README.md`、`0007..0011/README.md` 与 `P6` 只读目录探针 / `0006/triage.sql` 走非破坏性迁移恢复。
  **不得**在 P6b 红灯时继续往下插数据或启动 `api`。

**它查的是「完整形状契约」，三类各自双向比对**（缺、多、改都会红）：

| 类别 | 查什么 |
|---|---|
| 列（165 个） | 每张表每一列的**类型**（含长度精度）、**能不能为空**、**默认值** |
| 约束（119 条） | **主键 / 外键 / 唯一 / CHECK 全四类**，按「所属表 + 名字」匹配，比对**完整定义原文** |
| 索引（48 条） | 完整索引定义，**含部分索引的 `WHERE` 条件与列的顺序** |

六种失败标签各自的含义：

| 标签 | 意思 |
|---|---|
| `FAIL-missing` | 该列 / 约束 / 索引在这个库里**不存在** |
| `FAIL-type-mismatch` | 列存在但**类型不对** |
| `FAIL-nullability-drift` | 列的「能不能为空」被改过 |
| `FAIL-default-drift` | 列的**默认值**被改过 |
| `FAIL-definition-drift` | 约束/索引名字还在、但**定义被改过**（最阴险的一种：名字看着没变） |
| `FAIL-unexpected` | 库里有**预期之外**的列 / 约束 / 索引（多半是上一版 schema 留下的） |

⚠️ **如果是在一个全新空卷上本门也红**：那说明 `backend/sql/schema.sql` 改过了，而这份闸门文件是它的形状快照（文件头记着 schema.sql 的 md5）。这时要**重新生成闸门文件**，不是怀疑部署。

⚠️ **说明**：若从旧库按受控迁移序列（`0005/forward.sql` → `p11c` → `0006/forward.sql` → `0007..0011/forward.sql`）完成升级，新约束、表、序列、函数与列元数据与 HEAD `schema.sql` 完全一致，应直接通过 HEAD `332/332` 项 P6b 硬门。仅当曾出现未迁移的旧 `ALTER COLUMN ... TYPE` 重渲染或未受控形状漂移时才会报 `FAIL-definition-drift`——此时**已有生产卷仍严禁擅自 `P6-RESET`**，须先停机做只读目录探针（或 `live-3-row` `0006/triage.sql`）排查并由人明确裁决；只有确认全新空卷意外旧形状或独立授权重建时才走 `P6-RESET`。

**判别力已逐档实测**（2026-08-24，本机真 PostgreSQL 15.12。⚠️ **每一档都在一个全新建的库上跑**，不用「就地复原」—— 因为 `ALTER COLUMN TYPE` 会顺带改写约束文字，就地复原会把后面几档的结果污染成假的）：

| 破坏 | 结果 |
|---|---|
| 删掉一条 CHECK | `FAIL-missing` |
| **同名 CHECK 定义被改宽** | `FAIL-definition-drift` |
| **同名 CHECK 挪到别的表** | `FAIL-missing` + `FAIL-unexpected` |
| 多出一条约束 | `FAIL-unexpected` |
| 改列类型（`file_path`） | `FAIL-type-mismatch` |
| **删掉 `klines`→`stocks` 外键** | `FAIL-missing` |
| **删掉 `training_sets` 主键** | `FAIL-missing` |
| **删掉 lease 部分索引** | `FAIL-missing` |
| **部分索引丢掉 `WHERE` 条件（名字不变）** | `FAIL-definition-drift` |
| **lease 列类型 `timestamptz`→`timestamp`** | `FAIL-definition-drift` + `FAIL-type-mismatch` |
| **默认值被改（`schema_version`）** | `FAIL-default-drift` |
| **可空性被改（`file_path`）** | `FAIL-nullability-drift` |
| 多出一列 / 删掉一列 | `FAIL-unexpected` / `FAIL-missing` |
| **唯一约束的列集合被改** | `FAIL-definition-drift` |

健康库退出码 0，上述 15 档全部退出码 3。

> ⚠️ **本门前两版都被 codex 评审打回过，两条都实测坐实**：
> **R1** 只比对约束**名字**，不看所属表也不看定义 → 「同名改定义」与「同名换表」两档实测**放行**；后者会让 `klines` 的价格排序约束整个消失，`high < low` 的脏数据可以直接进库。
> **R2** 只查 6 个选定列、只看 CHECK/UNIQUE 两类 → **主键、外键、索引、可空性、默认值、其余列类型全部不查**；少了那个外键会产生孤儿行，少了两条 lease 部分索引会让预占查询退化，而闸门照样说「健康」。

---

## P7 · 把 3 个训练组压缩包放到 NAS，并**重算指纹**

**执行者：Claude**

⚠️ 先过一遍「目录身份门」（见 P3）：

```
ssh $NAS "grep -qx kline-trainer-deploy $DIR/.kline-trainer-deploy && echo DIR_OK || echo DIR_WRONG"
```

NAS 上 `handoff` 目录存放的是由切片一 P4-3 R4 同步更新的第 2 代现行产物（旧第 1 代已改名归档到 `training-sets.v1-archive-*`）。

**复制前预检（必须先确认已完成 R4 且 active v2 handoff 匹配 §2.5-e 与 `user_version=2`，方可从 `handoff` 复制）**：

```
ssh $NAS "python3 - <<'PY'
import io, sqlite3, tempfile, zipfile, zlib
from pathlib import Path

handoff = Path('/vol1/1000/agate1234/kline-trainer-handoff-20260814/training-sets')
want = {
    '000001.SZ_1756656000.zip': ('000001.SZ_1756656000.db', 'd05c7a27'),
    '600519.SH_1762099200.zip': ('600519.SH_1762099200.db', '3ed63584'),
    '000001.SZ_1762099200.zip': ('000001.SZ_1762099200.db', '3b487658'),
}
got = sorted(p.name for p in handoff.glob('*.zip'))
if got != sorted(want):
    raise SystemExit(f'P7 HANDOFF PREFLIGHT FAIL: 集合不符 {got} != {sorted(want)}')
for fname, (want_db, want_crc) in want.items():
    raw = (handoff / fname).read_bytes()
    crc = f'{zlib.crc32(raw) & 0xffffffff:08x}'
    if crc != want_crc:
        raise SystemExit(f'P7 HANDOFF PREFLIGHT FAIL: {fname} crc={crc} != {want_crc}')
    with zipfile.ZipFile(io.BytesIO(raw)) as zf:
        if zf.namelist() != [want_db]:
            raise SystemExit(f'P7 HANDOFF PREFLIGHT FAIL: {fname} members={zf.namelist()} != {[want_db]}')
        with tempfile.NamedTemporaryFile(suffix='.db') as tmp:
            tmp.write(zf.read(want_db))
            tmp.flush()
            conn = sqlite3.connect(tmp.name)
            try:
                ver = conn.execute('PRAGMA user_version').fetchone()[0]
            finally:
                conn.close()
            if ver != 2:
                raise SystemExit(f'P7 HANDOFF PREFLIGHT FAIL: {fname} user_version={ver} != 2')
print('P7 HANDOFF PREFLIGHT PASS:', sorted((k, v[1]) for k, v in want.items()))
PY"
```

预检通过后，禁止从 Mac `~/qmt_trial_out/` 或任何 `v1-archive-*` 拷贝，仅从已过检的现行 `handoff` 目录复制：

```
ssh $NAS "cp /vol1/1000/agate1234/kline-trainer-handoff-20260814/training-sets/*.zip $DIR/training-sets/ && ls -la $DIR/training-sets/"
```

**判据（必做，不许跳）**：

```
ssh $NAS "cd $DIR/training-sets && for f in *.zip; do printf '%s  %s\n' \"\$(python3 -c \"import zlib,sys;print('%08x'%(zlib.crc32(open(sys.argv[1],'rb').read())&0xffffffff))\" \"\$f\")\" \"\$f\"; done"
```

- ✅ 通过：三行**逐字**等于（第 2 代权威指纹）

```
d05c7a27  000001.SZ_1756656000.zip
3b487658  000001.SZ_1762099200.zip
3ed63584  600519.SH_1762099200.zip
```

⚠️ 传坏了的话，失败点会落在手机端的完整性校验上，症状非常难认 —— 所以在这里先拦一道。

---

## P8 · 起后端服务（⚠️ 切片一 P4-3 交付期间保持停止，待切片二解锁后启用）

**执行者：Claude**

```
ssh $NAS "cd $DIR && env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker compose --project-name kline-trainer --project-directory \"$DIR\" -f \"$DIR/docker-compose.yml\" --env-file \"$DIR/.env\" build > /tmp/build.log 2>&1 && echo BUILD_OK || echo BUILD_FAILED"
```

```
ssh $NAS "grep -c 'failed to solve' /tmp/build.log; echo GREP_DONE"
```

- ✅ 通过：第一条打印 `BUILD_OK`，第二条打印 `0` 且随后打印 `GREP_DONE`
- ❌ 任一条不符：**停止**

> ⚠️ 同样刻意不用 `| tail -5`：`failed to solve` 往往出现在很长的构建日志中间，会被 `tail` 截掉。

**如果这一步失败（spec §11-R4 的退路）**：NAS 上构建需要它能连到 PyPI 和 Docker Hub（2026-08-14 实测都通，但网络会变）。若构建卡在下载上，改成**在 Mac 上构建好再送过去**：

```
docker build --platform linux/amd64 -t kline-trainer-api:latest "$WT/backend"
```

```
docker save kline-trainer-api:latest | ssh $NAS 'env -i PATH="$PATH" DOCKER_HOST="unix:///var/run/docker.sock" docker load'
```

⚠️ `--platform linux/amd64` 不能省 —— 你的 Mac 是 ARM 芯片，NAS 是 Intel，不指定会造出一个 NAS 跑不了的镜像。
送过去之后，编排里的 `api` 服务要临时改成用 `image: kline-trainer-api:latest` 代替 `build:`（⚠️ 那个 `image:` **不得**带 `@sha256:` digest，否则 compose 会直接报错）。这条退路属于应急，走了要在 PR 里记一笔。

**启动前强制脱敏渲染配置与入口硬门控（⛔ 必须在执行下方 `docker compose up -d api` 之前全部通过）**：

1. 确认 **「轨道 D 切片二已部署」且「共用 fixture 端到端测试已通过」** 两者同时满足（否则即使数据库已完成 `S2`，也必须继续保持 `api` 停止）；
2. 确认 `tailscale serve status` 输出 `No serve config`、`TRAINING_SETS_HOST_DIR` 目录真实存在且权限受控（与宿主机 B2 CLI / B4 `scheduler` 一致）、已有卷已完成 `S2 + 0007` 与 P6b PASS（或新卷已完成 F1 / P6b PASS）；
3. **使用与后续 `up` 完全一致的 Compose 调用方式与受控环境**（显式指定 `--project-name kline-trainer --project-directory "$DIR" -f "$DIR/docker-compose.yml" --env-file "$DIR/.env"` 且用 `env -i PATH="$PATH" DOCKER_HOST="unix:///var/run/docker.sock"` 钉死 NAS 本机 Docker daemon），在 NAS 远端通过 `( set -o pipefail; ... config --format json 2>/dev/null | env -u PYTHONOPTIMIZE python3 -c ... ) && echo PORTS_OK` 于内存中校验渲染出的 `services.api.ports` **有且仅有一项绑定**且精确等于 `127.0.0.1:8010->8000`（**严禁打印完整 JSON、口令或 `DATABASE_URL`**，异常兜底仅打印固定非敏感诊断 `BAD_COMPOSE_PORTS`，且仅当整条 `pipefail` 管线退出码为 `0` 后才输出 `PORTS_OK`）：

```
ssh $NAS "cd $DIR && ( set -o pipefail; env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker compose --project-name kline-trainer --project-directory \"$DIR\" -f \"$DIR/docker-compose.yml\" --env-file \"$DIR/.env\" config --format json 2>/dev/null | env -u PYTHONOPTIMIZE python3 -c '
import json, sys
try:
    cfg = json.load(sys.stdin)
    ports = cfg[\"services\"][\"api\"][\"ports\"]
    if not isinstance(ports, list) or len(ports) != 1:
        raise SystemExit(f\"BAD_PORTS_LEN={len(ports) if isinstance(ports, list) else type(ports).__name__}\")
    p = ports[0]
    if not isinstance(p, dict) or p.get(\"host_ip\") != \"127.0.0.1\" or str(p.get(\"published\")) != \"8010\" or isinstance(p.get(\"target\"), bool) or int(p.get(\"target\")) != 8000:
        raise SystemExit(\"BAD_API_PORT_BIND\")
except SystemExit:
    raise
except Exception:
    raise SystemExit(\"BAD_COMPOSE_PORTS\")
' ) && echo PORTS_OK"
```

- ✅ 通过：输出**恰好**是 `PORTS_OK`（否则当场中止，绝不在启动后再发现暴露到 LAN）

用上述同一 Compose 调用与受控环境启动 `api`（⚠️ **宿主目录重建纪律**：若更换或重建宿主机 `TRAINING_SETS_HOST_DIR` 目录本身，运行中的容器 bind mount 会继续锚定旧宿主 inode，必须先停全部写者、执行 `docker compose ... up -d --force-recreate api` 重建绑定并复跑 `/health` 与下载烟测）：

```
ssh $NAS "cd $DIR && env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker compose --project-name kline-trainer --project-directory \"$DIR\" -f \"$DIR/docker-compose.yml\" --env-file \"$DIR/.env\" up -d api"
```

```
ssh $NAS "cd $DIR && env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker compose --project-name kline-trainer --project-directory \"$DIR\" -f \"$DIR/docker-compose.yml\" --env-file \"$DIR/.env\" ps --format '{{.Service}} {{.State}} {{.Status}} {{.Ports}}'"
```

- ✅ 通过：`api running Up ... 127.0.0.1:8010->8000/tcp` 且 `db ... (healthy)`（作纵深复核）

**关键判据 —— 后端到底连的是真库还是假库**：

```
ssh $NAS "curl -s --max-time 10 http://127.0.0.1:8010/health"
```

- ✅ 通过：输出**恰好**是 `{"status":"ok","repository":"asyncpg"}`
- ❌ 若 `"repository":"inmemory"`：数据库地址没生效，后端在用内存假库。**停止排查**，不要往下走

**顺带确认只读挂载真的生效**：

```
ssh $NAS "env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker exec kline-trainer-api-1 sh -c 'ls /data/training-sets && (touch /data/training-sets/x 2>&1 || true)'"
```

- ✅ 通过：能列出 3 个 zip，且 `touch` 报 `Read-only file system`

**P8 后路径分流（⛔ 禁止全新空表零下载空过）**：

- **已有生产卷（`training_sets` 内已有 3 行）**：在 **P8 原地**立刻执行下方 **三行回环只读下载烟测**，通过后 **跳过 P9 / P10 / P11**（P9 写烟测会消耗库存，P11 仅限空表），直接进 **P11b**；
- **全新空卷 / 半成品新卷 F2（此刻表内 0 行）**：P8 只测 `/health`（严禁空表 0 下载放行！）→ 按序执行 **P9 → P10 → P11（`P11 GATE PASS`）→ 紧接在 P11 之后强制执行下方同一套三行回环只读下载烟测** → 进 **P11b**；
- **半成品新卷 F3**：在 P8 完成脱敏端口校验与 `/health` 后，按 P5-pre F3 规程从 **P10**（或 **P9 → P10**）接续至 **P11 → P11 后 3 行只读下载烟测 → P11b**。

**三行回环只读下载烟测（仅在真实 3 行均存在于 `training_sets` 时执行，且不修改租约状态）**：

```
ssh $NAS "cd $DIR && env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker compose --project-name kline-trainer --project-directory \"$DIR\" -f \"$DIR/docker-compose.yml\" --env-file \"$DIR/.env\" exec -T -e PGOPTIONS=\"-c search_path=public\" db psql -U kline -d kline_trainer -v ON_ERROR_STOP=1 -AtF '|' -c 'SELECT id, stock_code, file_path, content_hash, status, lease_id, lease_expires_at, reserved_at FROM public.training_sets ORDER BY id;'" > /tmp/smoke_before.txt && [ "$(wc -l < /tmp/smoke_before.txt)" -eq 3 ] && echo SMOKE_BEFORE_3_OK && \
ssh $NAS "cd $DIR && env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker compose --project-name kline-trainer --project-directory \"$DIR\" -f \"$DIR/docker-compose.yml\" --env-file \"$DIR/.env\" exec -T -e PGOPTIONS=\"-c search_path=public\" db psql -U kline -d kline_trainer -v ON_ERROR_STOP=1 -AtF '|' -c 'SELECT user_id, training_set_id, status, lease_id, leased_at, lease_expires_at, completed_at FROM public.user_training_sets ORDER BY user_id, training_set_id;'" > /tmp/smoke_uts_before.txt && echo SMOKE_UTS_BEFORE_OK
```

对 `/tmp/smoke_before.txt` 中的**全部 3 个 `id`** 在 NAS 回环逐一调用 `GET http://127.0.0.1:8010/training-set/{id}/download`，校验 HTTP `200`、`Content-Type: application/zip`、`Content-MD5` 与下载字节 CRC32 均与库内 `content_hash` 完全一致：

```
ssh $NAS "env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" env -u PYTHONOPTIMIZE python3 - <<'PY'
import base64, hashlib, os, subprocess, urllib.request, zlib
clean_env = {\"PATH\": os.environ.get(\"PATH\", \"\"), \"DOCKER_HOST\": \"unix:///var/run/docker.sock\"}
rows = subprocess.check_output(
    [\"docker\", \"exec\", \"kline-trainer-db-1\", \"psql\", \"-U\", \"kline\", \"-d\", \"kline_trainer\",
     \"-v\", \"ON_ERROR_STOP=1\", \"-AtF\", \"|\", \"-c\",
     \"SELECT id, content_hash FROM public.training_sets ORDER BY id;\"],
    env=clean_env, text=True,
).splitlines()
if len(rows) != 3:
    raise SystemExit(f\"BAD_ROW_COUNT={len(rows)}\")
for line in rows:
    tid, want_crc = line.split(\"|\")
    with urllib.request.urlopen(f\"http://127.0.0.1:8010/training-set/{tid}/download\", timeout=15) as resp:
        if resp.status != 200:
            raise SystemExit(f\"BAD_STATUS id={tid} status={resp.status}\")
        ctype = resp.headers.get(\"Content-Type\", \"\")
        if not ctype.startswith(\"application/zip\"):
            raise SystemExit(f\"BAD_CTYPE id={tid} ctype={ctype}\")
        data = resp.read()
        got_crc = f\"{zlib.crc32(data) & 0xffffffff:08x}\"
        if got_crc != want_crc:
            raise SystemExit(f\"CRC_MISMATCH id={tid} got={got_crc} want={want_crc}\")
        want_md5 = base64.b64encode(hashlib.md5(data).digest()).decode(\"ascii\")
        if resp.headers.get(\"Content-MD5\") != want_md5:
            raise SystemExit(f\"MD5_MISMATCH id={tid}\")
print(\"LOOPBACK_3ROW_DOWNLOAD_OK\")
PY"
```

烟测后再次只读导出同一 `public.training_sets` 8 列快照与 `public.user_training_sets` 权威租约快照并逐字节比对（必须两表前后逐行逐字段全等，任一差异即中止；双哨兵 `SMOKE_8COL_INVARIANT_OK` 与 `SMOKE_UTS_INVARIANT_OK` 均通过后再清理 4 个 `/tmp/smoke_*.txt` 临时文件）：

```
ssh $NAS "cd $DIR && env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker compose --project-name kline-trainer --project-directory \"$DIR\" -f \"$DIR/docker-compose.yml\" --env-file \"$DIR/.env\" exec -T -e PGOPTIONS=\"-c search_path=public\" db psql -U kline -d kline_trainer -v ON_ERROR_STOP=1 -AtF '|' -c 'SELECT id, stock_code, file_path, content_hash, status, lease_id, lease_expires_at, reserved_at FROM public.training_sets ORDER BY id;'" > /tmp/smoke_after.txt && diff -u /tmp/smoke_before.txt /tmp/smoke_after.txt && echo SMOKE_8COL_INVARIANT_OK && \
ssh $NAS "cd $DIR && env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker compose --project-name kline-trainer --project-directory \"$DIR\" -f \"$DIR/docker-compose.yml\" --env-file \"$DIR/.env\" exec -T -e PGOPTIONS=\"-c search_path=public\" db psql -U kline -d kline_trainer -v ON_ERROR_STOP=1 -AtF '|' -c 'SELECT user_id, training_set_id, status, lease_id, leased_at, lease_expires_at, completed_at FROM public.user_training_sets ORDER BY user_id, training_set_id;'" > /tmp/smoke_uts_after.txt && diff -u /tmp/smoke_uts_before.txt /tmp/smoke_uts_after.txt && echo SMOKE_UTS_INVARIANT_OK && \
rm -f /tmp/smoke_before.txt /tmp/smoke_after.txt /tmp/smoke_uts_before.txt /tmp/smoke_uts_after.txt
```

---

## P9 · 8 条真 PostgreSQL 烟测（⛔ 仅全新空卷 / F2 / F3 执行；已有生产卷跳过 P9–P11）

**执行者：Claude** · **⚠️ 必须在插入 3 行真数据（P11）之前跑完；已有生产卷已在 P8 原地完成只读 3 行烟测，严禁运行 P9**

原因（spec §9.2）：预占接口的 SQL 是「按创建时间排序取最早的 N 行」，**没有任何参数能指定预占哪一行**。如果表里已经有真数据，烟测就会抢走真数据行并把它打成「已发送」—— 手机还没开始下载，库存就被烧掉了。唯一可靠的隔离是**时间隔离**：此刻表里除了烟测自己插的行，什么都没有。

**NAS-A.1** 插入一条临时行：

```
ssh $NAS "env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker exec kline-trainer-db-1 psql -U kline -d kline_trainer -c \"INSERT INTO public.training_sets(stock_code,stock_name,start_datetime,end_datetime,schema_version,file_path,content_hash) VALUES('SMOKE-A','SMOKE-A',0,0,1,'none-a.zip','deadbeef') RETURNING id;\""
```

- ✅ 记下返回的 `id`（下面叫 `A_ID`）

**NAS-A.2** 预占一条：

```
ssh $NAS "curl -s --max-time 10 'http://127.0.0.1:8010/training-sets/meta?count=1'"
```

- ✅ 通过：返回 JSON 里 `sets` 恰好 1 条且其 `id` == `A_ID`；`expires_at` 以 `Z` 结尾

**NAS-A.3** **不要** confirm，等 **10 分 1 秒**（租约有效期是 10 分钟）：

```
sleep 601 && echo "等待完成"
```

⚠️ 这一条耗时长但**必须真等**，不得靠推演判过。

**NAS-A.4** 再预占一次：

```
ssh $NAS "curl -s --max-time 10 'http://127.0.0.1:8010/training-sets/meta?count=1'"
```

- ✅ 通过：`sets[0].id` 仍然是 `A_ID`（过期的预占可以被重新选中）

**NAS-B.1** 再插一条临时行：

```
ssh $NAS "env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker exec kline-trainer-db-1 psql -U kline -d kline_trainer -c \"INSERT INTO public.training_sets(stock_code,stock_name,start_datetime,end_datetime,schema_version,file_path,content_hash) VALUES('SMOKE-B','SMOKE-B',0,0,1,'none-b.zip','deadbeef') RETURNING id;\""
```

- ✅ 记下 `B_ID`

**NAS-B.2** 预占：

```
ssh $NAS "curl -s --max-time 10 'http://127.0.0.1:8010/training-sets/meta?count=1'"
```

- ✅ 通过：`sets[0].id` == `B_ID`（A 行刚在 A.4 拿到新租约，还没过期，所以选不到它）
- ✅ 记下返回的 `lease_id`

**NAS-B.3** 确认收货（把上一步的 `lease_id` 填进去）：

```
ssh $NAS "curl -s --max-time 10 -X POST 'http://127.0.0.1:8010/training-set/<B_ID>/confirm?lease_id=<LEASE_ID>'"
```

- ✅ 通过：输出**恰好**是 `{"ok":true}`

**NAS-B.4** 再预占：

```
ssh $NAS "curl -s --max-time 10 'http://127.0.0.1:8010/training-sets/meta?count=1'"
```

- ✅ 通过：`sets` 是 `[]`（已发送的行不会被再次选中）

---

## P10 · 删光烟测临时行（这是 P11 的前置硬门）

**执行者：Claude**

```
ssh $NAS "cd $DIR && env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker compose --project-name kline-trainer --project-directory \"$DIR\" -f \"$DIR/docker-compose.yml\" --env-file \"$DIR/.env\" exec -T -e PGOPTIONS=\"-c search_path=public\" db psql -v ON_ERROR_STOP=1 -U kline -d kline_trainer -f - < sql/2026-08-24-qmt-nas-p10-cleanup-smoke-rows.sql"
```

- ✅ 通过：打印 `P10 GATE PASS: 表已清空，可以执行 P11`（表本来就空时打印 `P10 GATE PASS（幂等）`）
- ❌ 非零退出：**停止**，不得往下插真数据

> ⚠️ **这一步刻意不做无条件全表删除**（codex 评审 R3 的 high finding）。原来写的是 `DELETE FROM training_sets;` —— 安全性**完全**靠操作者按 P9→P10→P11 的次序执行。实测过后果：如果 P10 在 P11 之后被重跑一次，**3 行真数据被删光、退出码 0、闸门打印 `P10 GATE PASS`**。一边毁数据一边报成功，是最难发现的一种错。
>
> 现在的脚本：整段在**一个事务**里；先断言表里**没有任何非烟测行**（有就拒绝、一行都不动）；只删带 `SMOKE-A` / `SMOKE-B` 标记的行；删完再断言表为空；表本来就空时幂等通过。
>
> **判别力已实测**（2026-08-24，本机真 PostgreSQL）：只有烟测行 → 删净通过；空表 → 幂等通过；**只有 3 行真数据 → 拒绝，3 行一行不少**；**烟测行与真数据混合 → 拒绝，4 行一行不少**（事务回滚）。

---

## P11 · 写入 3 行真数据（⛔ 仅全新空表在 P10 清零后执行；已有生产卷跳过）

**执行者：Claude**

```
ssh $NAS "cd $DIR && env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker compose --project-name kline-trainer --project-directory \"$DIR\" -f \"$DIR/docker-compose.yml\" --env-file \"$DIR/.env\" exec -T -e PGOPTIONS=\"-c search_path=public\" db psql -v ON_ERROR_STOP=1 -U kline -d kline_trainer -f - < sql/2026-08-24-qmt-nas-p11-insert-training-sets.sql"
```

- ✅ 通过：打印 `P11 GATE PASS: 恰好 3 行、逐字段与期望吻合、全部 unsent`，随后列出 3 行，`content_hash` 依次是 `d05c7a27` / `3ed63584` / `3b487658`（注：仅全新空表建库在 P10 清理后运行 P11；已有生产卷按 P6 `0006/triage.sql → 0005 → p11c → 0006 → 0007` 迁移并于 P8 完成 3 行只读下载烟测，跳过 P9–P11 直接进 P11b）
- ❌ 非零退出：**停止**（表非空时它会拒绝插入，不会往已有内容上叠加）

⛔ **全新空卷 / F2 / F3 必做后置门**：`P11 GATE PASS` 之后、进入 `P11b` / `P12` 之前，**必须立即执行 P8 节定义的那套「三行回环只读下载烟测」**（`LOOPBACK_3ROW_DOWNLOAD_OK` + `SMOKE_8COL_INVARIANT_OK` + `SMOKE_UTS_INVARIANT_OK`），严禁空表跳测后直接开对外端点！

> ⚠️ 判据是**完整七元组双向比对**（股票代码 / 名称 / 起止时间 / schema 版本 / 文件路径 / 指纹），不是「3 行 + 路径前缀对」。理由见 P15 那一节 —— 指纹只有 8 位且表上没有唯一约束，单靠它认不出身份。
>
> **判别力已实测**（2026-08-24，本机真 PostgreSQL）：空表上跑 → 3 行写入且逐字段吻合；**重跑一次 → 拒绝，行数不变**；**表里已有别的行 → 拒绝，不叠加**；P11 的产物直接喂给 P15 → 通过（这一步同时证明两份 SQL 里的期望副本逐字一致）。

---

## P11b · 暴露之前，重新核一遍谁能连进这个 tailnet

**执行者：Claude**

```
ssh $NAS 'env -i PATH="$PATH" DOCKER_HOST="unix:///var/run/docker.sock" docker exec tailscale tailscale status --json' | /usr/bin/python3 -c "
import json,sys
d=json.load(sys.stdin); peers=d.get('Peer') or {}; users=d.get('User') or {}
me=d.get('Self',{}).get('UserID')
bad=[]
for p in peers.values():
    if p.get('UserID')!=me or p.get('ShareeNode'): bad.append((p.get('HostName'),p.get('UserID'),p.get('ShareeNode')))
print('节点数（含自己） =', len(peers)+1)
print('归属者 =', sorted({users[str(u)]['LoginName'] for u in [me]+[p.get('UserID') for p in peers.values()] if str(u) in users}))
print('异常节点 =', bad if bad else '无')
print('GATE', 'PASS' if not bad else 'FAIL')
"
```

- ✅ 通过：最后一行是 `GATE PASS`，归属者只有 `agateuu1234@gmail.com` 一个
- ❌ 出现别的归属者或共享节点：**停止，不得执行 P12**，须先回 spec §11-R8 重新评估「不加认证」这个决定还成不成立

（2026-08-24 实测：7 个节点、归属者全是同一个、无共享节点。）

---

## P12 · 打开对外端点（⛔ 切片一 P4-3 交付保持关闭 `No serve config`，仅切片二验收期间按需使用 serve，不许用 funnel）

**执行者：Claude**

⛔ **每次打开或重新打开 `P12` 之前，必须逐项满足以下全部硬前置门控（缺一严禁执行 `open`）**：

1. **切片二与 E2E 就绪**：轨道 D 切片二已部署 **且** 共用 fixture 端到端测试已通过；
2. **回环 3 行只读下载烟测已通过**：`/health == {"status":"ok","repository":"asyncpg"}`、`LOOPBACK_3ROW_DOWNLOAD_OK`（3 个 `id` 均返回 `200`/`application/zip`/`Content-MD5`/CRC32 吻合）、`SMOKE_8COL_INVARIANT_OK`（`public.training_sets` 烟测前后 `id` 集合与 8 列全等）与 `SMOKE_UTS_INVARIANT_OK`（`public.user_training_sets` 权威租约快照烟测前后全等）全部已验；
3. **当场重跑 `P11b`**：每次打开或重新打开 `P12` 前，**必须当场重新执行 `## P11b`（`tailscale status --json` peer 检查）并取得当前 `GATE PASS`**（不可沿用历史结果）；
4. **库存精确 3 行且全部可租约门控**：每次打开或重新打开 `P12` 前，查实总行数与当前可租约行数**同时精确等于 `3`**（若 `.env` 自定义了非默认 `DEFAULT_TENANT_ID`，执行前请在本机导出同值 `DEFAULT_TENANT_ID`）：

```
ssh $NAS "cd $DIR && env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker compose --project-name kline-trainer --project-directory \"$DIR\" -f \"$DIR/docker-compose.yml\" --env-file \"$DIR/.env\" exec -T -e PGOPTIONS=\"-c search_path=public -c kline.legacy_tenant=${DEFAULT_TENANT_ID:-anonymous_default}\" db psql -U kline -d kline_trainer -v ON_ERROR_STOP=1 -c \"SELECT count(*) AS total_rows, count(*) FILTER (WHERE u.training_set_id IS NULL OR (u.status = 'reserved' AND u.lease_expires_at <= NOW())) AS reservable_rows FROM public.training_sets t LEFT JOIN public.user_training_sets u ON u.training_set_id = t.id AND u.user_id = COALESCE(NULLIF(current_setting('kline.legacy_tenant', true), ''), 'anonymous_default');\""
```

   - 若 `total_rows <> 3`（即使多出的第 4 行已为 `'sent'`）：**立即停机排查**（否则 P14 G3 与严格 3 行 P15 均会失败）；
   - 若 `total_rows = 3` 且 `reservable_rows < 3`（旧验收遗留 `'sent'` 或未过期 `'reserved'` 行）：必须保持对外入口关闭停下，完成经授权的 **`P15` 复位 + 手机删 App 重装**后再复核 `total_rows = 3 AND reservable_rows = 3`；
5. **写入者静默直到收官**：在任何 exact-3-row `P14` / `P15` 真机验收窗口完全收官并执行 `P16 close` 之前，**严禁解封或启动 B2 生成器 CLI 与 B4 `scheduler`**（防止提前产出第 4+ 行破坏 P14 G3 与 strict-3-row P15 契约）。
6. **`live-3-row` vs `non-3-row` 开服分流与检查点纪律**：上述 `#2`/`#4`（`total_rows = 3`）及后文 `P15` **仅适用于 `live-3-row` 历史 3 样本演练**；若为 `non-3-row` 全市场生产卷，**严禁调用 `P15`**，必须严格按 `## P6`「`non-3-row` 全市场开服 / 重开唯一步序」完成开服与重开。无论哪条基线，调用 `expose.sh open` 前均须核实不可变 `TARGET_IMAGE_ID` + `boot-guard-status`（`BOOT_GUARD_OK`）+ `P11b GATE PASS` 并原子持久化 `CUTOVER_ATTEMPTED=1`，`EXPOSE_OK` 且 HTTPS 探测通过后再写入 `CUTOVER_OPENED=1`（若开服/切流期间中断，立即依 `RP-5` 收口保全）。

确认上述全部门禁全绿并写入 `CUTOVER_ATTEMPTED=1` 后执行：

```
ssh $NAS "$DIR/2026-08-24-qmt-nas-expose.sh open 7200"
```

- ✅ 通过：先打印 `WATCHDOG_ARMED 到期时刻=…`，然后打印 serve 配置，最后一行是 `EXPOSE_OK`
- ❌ 打印 `REFUSING_TO_OPEN`：**没有开出任何端点** —— 要么开机守卫没装（回 P4 装），要么看门狗没装上
- ❌ 打印 `SERVE_FAILED`：**没有开出任何端点**，按提示回去补 P1 的两个开关
- ❌ 打印 `STATUS_UNVERIFIABLE` 或任何 `SERVE_*` / `FUNNEL_DETECTED`：脚本已**自动关闭并撤销**，按提示排查

> ⚠️ **端点形态是解析 `serve status --json` 逐项比对的**（codex 评审 R20）：不得有 funnel、TCP 监听有且仅有 443 且为 HTTPS、Web 只有一个主机名、其下路由**有且仅有** `/` 且反代目标恰为 `http://127.0.0.1:8010`、不得有多余顶层键。旧判据是「文本里不含 funnel 且含 8010」—— `18010` 能过、「改了端点但另有一条到 8010 的无关路由」也能过。
>
> ⚠️ **第一次真跑 P12 时如果报 `SERVE_*`**：有可能是这台机器上 tailscale 的 JSON 字段名与我预期的不同（这套判据是照 tailscale 的配置结构写的，但**没有在真开过的端点上验证过** —— 本次全程没有开过端点）。这时把它打印出来的那段 JSON 原文发我，我按实际字段调整。**它宁可错拒也不错放**，方向是安全的。

> ⚠️ **为什么不直接敲 `tailscale serve`**（codex 评审 R6 的 high finding）：`serve --bg` 是**持久**配置，跟开它的那个终端无关。而这个 API **零认证** —— spec 里「本次不加认证」这个决定的四个前提，第四条就是「暴露窗口只限验收期间、用完即关」。把关闭交给一条人工嘱咐，等于断线/临时有事/某步失败就一直开着。
>
> `expose.sh open` 做了手动敲做不到的四件事：
> ① **两道关闭保证都装好才肯开端点** —— 超时看门狗（进程级）+ 开机守卫（重启级），少一道就拒绝；
> ② 到点后**关到确认为止** —— 带超时地重试、退避，**只有读到 `No serve config` 才算数**，确认前保持 armed，绝不谎报成功；
> ③ 开完**分开取输出与退出码**再判断：读不到状态、出现 funnel、反代目标不是预期端口 —— 三种情况都**自动关闭并撤销**，不会走到 `EXPOSE_OK`；
> ④ `7200` = 2 小时窗口，到点自动关。
>
> **判别力已在 NAS 真机逐档实测**（2026-08-24）：不撤销 → 到点真的执行关闭并记日志；撤销后 → 到点不触发（记 `WATCHDOG_DISARMED`）；**关不掉时 → 连续重试、退避、状态文件保持在、从不打印 `WATCHDOG_FIRED`**；没装开机守卫 → `REFUSING_TO_OPEN`；前置开关没开 → 精确诊断 + 撤销 + 未开出任何端点。配置判据另有 `selftest` 五档合成用例（正常 / 有 funnel / 空输出 / 端口不对 / 尚未开启），两个方向都有判别力。

**验收时间不够怎么办**（别让它在你正用着的时候关掉）：

```
ssh $NAS "$DIR/2026-08-24-qmt-nas-expose.sh status"
```

```
ssh $NAS "$DIR/2026-08-24-qmt-nas-expose.sh renew 7200"
```

- `status` 会打印剩余秒数与 `WATCHDOG_OWNS_STATE`；剩得不多就 `renew` 续 2 小时
- ⚠️ `renew` 在延期**之前会重新核实端点本身**（codex 评审 R19）：端点配置**不归这个脚本管**，`open` 之后如果有人改了反代目标、或开了 funnel（那会暴露到**公网**），只看「看门狗还在」就续期，等于把一个不安全的暴露再延长两小时。所以读不到状态、或形态不是我们开的那个 → 一律 `RENEW_REFUSED` 并**当场关闭**，不延期
- ⚠️ 窗口**最短 300 秒**，小于这个数（含 `0`）会被拒绝 —— 太短的话看门狗会在端点真正开出来**之前**就到期、误判成「已经关好了」并退出，端点随后开出来却没人看着（codex 评审 R9）
- ⚠️ 若 `status` 报 `WATCHDOG_OWNERSHIP_LOST`，或 `renew` 报 `RENEW_FAILED` —— 说明端点可能开着却没有看门狗，脚本会**当场同步关闭**；⛔ **严禁直接重跑 `open`**，必须严格串联执行 **`P16 close` → `P15` 库侧复位 + 手机删 App 重装（缺一作废 G2/G4）→ 复查 `total_rows = 3 AND reservable_rows = 3` → 当场重跑 `P11b` peer 检查 → 回到 `P12 open`**
- ⚠️ 看门狗的状态文件放在 `<部署目录>/.expose-state/`（权限 700），**不放 `/tmp`**。原因（codex 评审 R17）：旧设计把「状态文件不在了」当成「你主动撤销了」—— 可是「主动撤销」和「被 `/tmp` 清理掉 / 被误删」**长得一模一样**，后者发生时看门狗会安静退出而端点还开着。现在**状态没了 = 情况不明**：它会先去读端点的真实状态，**只有确认关着才允许退出**，否则强制关闭。
  **实测**：删掉状态文件且端点确实关着 → 记 `WATCHDOG_EXIT_VERIFIED_CLOSED` 后才退出；删掉状态文件且读不到端点状态 → 记 `WATCHDOG_STATE_LOST_BUT_SERVE_OPEN` 并进入关闭重试。
- ⚠️ 若任何一条命令打印 `LOCK_TIMEOUT` —— 说明**另有一个 open / close / 开机守卫正在跑**，本次**什么都没做**（不是失败，也不是成功）。对于非 `open` 命令（如 `status`/`close`），可等其跑完后再重试；⛔ **但若 `LOCK_TIMEOUT` 发生在 `P12 open` 上，严禁直接重跑 `open`**：必须先查 `status` / 执行 `P16 close`，并在任何重新开放前完整走完串联重开流程（**`P16 close` → `P15` 库侧复位 + 手机删 App 重装 → 复查 `total_rows = 3 AND reservable_rows = 3` → 当场重跑 `P11b` peer 检查 → 回到 `P12 open`**）。这把互斥锁是为了防止「一边在关、一边在开」互相拆台（codex 评审 R11）
- ⚠️ 若 `LOCK_TIMEOUT` **反复出现**：多半是有一个「关不掉的关闭」在后台一直重试（它会一直占着锁 —— 这是有意的失败关闭行为）。查 `<部署目录>/.expose-state/` 旁边的日志，看有没有成串的 `CLOSE_RETRY`；那说明 docker 或 tailscale 容器出了问题，先把它修好

⚠️ **NAS 如果重启过**：看门狗进程会被杀掉，而 tailscale 的 serve 配置是持久的 —— 端点会自己回来却没人看着。`status` 会把这种情况明确报成 `WATCHDOG_PROCESS_MISSING`。看到它就立刻跑 `close`。

**判据二 —— 从你的 Mac 经 tailnet 真的连得上，且证书可验**：

```
curl -s --max-time 15 https://fnos.tail9dc815.ts.net/health
```

- ✅ 通过：输出**恰好**是 `{"status":"ok","repository":"asyncpg"}`（`curl` 不加 `-k` 也不报证书错，就说明证书是可信的）

⚠️ 从这一刻起，端点对你 tailnet 里的**全部设备**开着，且**零认证**。P16 之前不要走开太久。

---

## P12b · 紧挨着真机验收前，再核一次暴露面

**执行者：Claude** · 判据与 P11b **完全相同**（重跑那条命令）

原因：P11b 到 P13 之间隔着装机和签名，可能是几十分钟到几天。

- ❌ 不通过 → **不许开始 P13**

---

## P13 · 把 Debug 版 App 装到手机并带上后端地址启动

**执行者：你**（需要开发者签名，必须在你自己的终端里跑）

1. 用 Xcode 把 Debug 版装到 iPhone（Product → Run，或 Xcode 的 Devices 窗口安装）
2. ⚠️ **如果这是重跑**（之前已经装过并下载过训练组），必须先在手机上**长按图标 → 删除 App**，再重新安装。仅仅覆盖安装**不会**清掉本地数据 —— 上一轮下载的 3 个训练组还在，你会在**旧东西**上看到「成功」，而这一轮其实一个字节都没下载。
3. 用下面这条命令启动（它会把后端地址传给这次启动的进程）：

```
xcrun devicectl device process launch --device <你的设备ID> --environment-variables '{"KLINE_BACKEND_BASE_URL":"https://fnos.tail9dc815.ts.net"}' <你的 App Bundle ID>
```

（设备 ID 用 `xcrun devicectl list devices` 查。）

- ✅ 通过：App 正常启动，没有报错弹窗

⚠️ 这个环境变量**只在这一次启动的进程里有效**。之后从桌面图标点开 App 不会带它，后端地址会回落到占位值。这**不影响**验收 —— 训练组下载完就存在手机本地了，离线也能看能练。

---

## P14 · 真机验收（四条缺一不算成）

**执行者：你**（目视）

| 编号 | 动作 | 预期 | 通过条件 |
|---|---|---|---|
| G1 | （我来跑）`curl -s https://fnos.tail9dc815.ts.net/health` | 打印一行 | 内容恰好是 `{"status":"ok","repository":"asyncpg"}` |
| G2 | App 里进「设置 → 离线缓存下载」，数量填 **3**，点下载 | 状态行逐条变化 | 状态行显示 **3 个成功**；本地训练组列表出现 **3 条** |
| G3 | （我来跑）查数据库那 3 行 | 打印 3 行 | `status` 全部是 `sent` |
| G4 | 训练组列表里**任选一条**点进去 | 图表区出现蜡烛图 | 真的画出了 K 线（不是空白、不是报错） |

G3 的命令（我跑；若 `.env` 自定义了非默认 `DEFAULT_TENANT_ID`，执行前请在本机导出同值 `DEFAULT_TENANT_ID`）：

```
ssh $NAS "cd $DIR && env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker compose --project-name kline-trainer --project-directory \"$DIR\" -f \"$DIR/docker-compose.yml\" --env-file \"$DIR/.env\" exec -T -e PGOPTIONS=\"-c search_path=public -c kline.legacy_tenant=${DEFAULT_TENANT_ID:-anonymous_default}\" db psql -U kline -d kline_trainer -v ON_ERROR_STOP=1 -c \"SELECT t.id, t.stock_code, COALESCE(u.status, 'unsent') AS status FROM public.training_sets t LEFT JOIN public.user_training_sets u ON u.training_set_id = t.id AND u.user_id = COALESCE(NULLIF(current_setting('kline.legacy_tenant', true), ''), 'anonymous_default') ORDER BY t.id;\""
```

### 验收时会看到、但**不是** bug 的两件事

1. **训练组显示的名字是股票代码（`000001.SZ` / `600519.SH`），不是中文名**（spec §11-R5）。真实 QMT 导出的数据本身就没带中文名，不是程序错。本次不修。
2. **列表里有两条都是 `000001.SZ`**，只是时间区间不同（一条 2025-09-01 → 2026-05-05，一条 2025-11-03 → 2026-06-30；均为北京时间，由库里的时间戳换算，2026-08-24 实算）。这是对的 —— 3 个片段本来就是 2 只股票、3 个区间（另一条是 `600519.SH`，区间同后者）。

⚠️ **G1 只是快速前置检查，不是决定性证据**。决定性的是 **G3**：内存假库里一行都没有，如果真走了假库，预占会返回空列表、手机一个压缩包都拉不到、库里三行也不会变 `sent`。G2 + G3 同时成立就排除了假库那条路。

⚠️ **如果这是重跑**：没有同时做「库侧复位（P15）+ 手机上删掉 App 重装」的话，G2 / G4 的观察结果**一律作废**，不得记为通过。

---

## P15 · （仅在 `live-3-row` 失败重跑且入口已由 `RP-5A` 隔离并获授权时）复位

> ⛔ **全市场卷与 `RP-5B-1` 禁令**：`P15` 仅用于历史 `live-3-row` 3 样本演练的显式授权重测；**严禁**对 `non-3-row` 全市场生产卷运行 `P15`，且**严禁**在写保护 `RP-5B-1` 恢复流程中自动运行 `P15`。

**执行者：库侧 Claude / 设备侧 你**

**库侧**（若 `.env` 自定义了非默认 `DEFAULT_TENANT_ID`，执行前请在本机导出同值 `DEFAULT_TENANT_ID`）：

```
ssh $NAS "cd $DIR && env -i PATH=\"\$PATH\" DOCKER_HOST=\"unix:///var/run/docker.sock\" docker compose --project-name kline-trainer --project-directory \"$DIR\" -f \"$DIR/docker-compose.yml\" --env-file \"$DIR/.env\" exec -T -e PGOPTIONS=\"-c search_path=public -c kline.legacy_tenant=${DEFAULT_TENANT_ID:-anonymous_default}\" db psql -v ON_ERROR_STOP=1 -U kline -d kline_trainer -f - < sql/2026-08-24-qmt-nas-p15-reset-training-sets.sql"
```

- ✅ 通过：打印 `P15 GATE PASS: 3 行全部 unsent 且 lease 三列全 NULL`
- ❌ 非零退出：**停止**，一行都没被动过；先查清楚库里到底是什么

> ⚠️ P10 / P11 / P15 三个脚本都会**先把 `training_sets` 整表锁住**再校验（codex 评审 R13）。原因：它们都是「先校验、后写」，而数据库默认的隔离级别下，**校验之后、写之前**提交的一次预占会被悄悄覆盖 —— 客户端手里还攥着它以为有效的租约，同一批数据却又变成可下载了。关掉对外端点**挡不住**「已经被接受的请求」，也挡不住 NAS 本机直连后端的流量。
> **实测**：另一个事务持锁时，P15 会一直等到对方提交才执行。

> ⚠️ **这一步被打回过两次，现在是第三版**。
> **R1 版**：无条件全表 `UPDATE` + 事后数行数 —— 与 codex 打回 P10 的是同一类缺陷。
> **R2 版**：改成「按指纹（`content_hash`）认身份」—— **仍然不够**（codex 评审 R5）。指纹只有 8 位 CRC32，表上**没有唯一约束**；判据只证明了「这 3 行的指纹都属于期望集合」，没证明每个指纹**各出现一次**，也没检查股票代码 / 时间区间 / 文件路径。
> **实测坐实**：三行股票代码全错、文件路径指向 `/tmp/WRONG-*.zip`、三行共用同一个期望指纹 —— **R2 版通过了，把这三行全部复位成「可下载」，还打印 PASS**。后果是让不该发的数据变成可下载。
>
> **现在（R3 版）**：期望写成**完整七元组**，与表内容做**双向 `EXCEPT ALL`**（保留重数）—— 多一行、少一行、重复一行、任一字段不符都会红；`UPDATE` **按主键**进行，主键从精确匹配中取，不再拿指纹当身份。
>
> **判别力已实测**（2026-08-24，本机真 PostgreSQL，六档）：正常 → 复位成功；再跑一次 → 幂等通过；**上面那个「三行全错共用一个指纹」的场景 → 拒绝，0 行被复位**；**指纹对但文件路径被换掉一个 → 拒绝**；**指纹对但时间区间被改 → 拒绝**；**重数不对（一行重复、另一行缺失）→ 拒绝**。另已验「只改状态不清租约列」会被数据库完整性约束拒绝。

**设备侧**：手机上**长按图标 → 删除 App**，然后回到 P13 重装。

⚠️ **重开串联铁律（与 `:821` / P16 统一）**：任何重试重开必须严格按序执行 **`P16 close` → 本节 `P15` 库侧复位 + 手机删 App 重装（缺一作废 G2/G4，不可省略）→ 复查 `total_rows = 3 AND reservable_rows = 3` → 当场重跑 `P11b` peer 检查 → 回到 `P12 open`**。复位期间端点必须保持**关闭**，绝不允许跳过 `P15`/手机重装或 `P11b` 直接重开 `open`（复位把 3 行退回「未发送」，此时任何 tailnet 设备或手机残留进程都能预占库存并毁掉下一次验收）。

---

## P16 · 关闭对外端点（**每一条路径都必须做，不只是成功路径**）

**执行者：Claude**

```
ssh $NAS "$DIR/2026-08-24-qmt-nas-expose.sh close"
```

- ✅ 通过：最后一行是 `CLOSE_OK`（它内部会反复重试并**读状态确认**，只有读到 `No serve config` 才算数）
- ❌ 打印 `CLOSE_FAILED`：**不要当成已关**。此时看门狗**仍然 armed 并在后台继续重试**（这是有意的），查 `/tmp/kline-trainer-expose.log` 看重试记录，处理好依赖后再跑一次 `close`

（`close` 是幂等的：本来就没开也会直接 `CLOSE_OK`。它同时撤掉看门狗，避免陈旧看门狗在下一个窗口里乱关。若读不到 serve 状态，它会报 `CLOSE_FAILED` 而**不是**当成已关。）

**整件事彻底收尾后**（不打算再验收了），把开机守卫也卸掉：

```
ssh $NAS "$DIR/2026-08-24-qmt-nas-expose.sh show-boot-guard-remove"
```

它会打印一行 `ssh … sudo rm -f …` 命令，**复制到你自己的终端**里跑（要密码），看到 `REMOVED` 即可。

核验：

```
ssh $NAS "$DIR/2026-08-24-qmt-nas-expose.sh boot-guard-status"
```

- ✅ 已卸掉：打印 `BOOT_GUARD_MISSING`

**什么时候必须执行**：

| 路径 | 是否必须关 |
|---|---|
| P14 四条全过 | **是** |
| P13 / P14 失败 | **是**，而且必须在 P15 复位**之前**关 |
| 中途暂停 / 人为中止 / 换机 / 下班 | **是** |
| 复位后准备再来一轮 | 必须严格串联 **`P16 close` → `P15` 复位 + 手机删 App 重装 → 复查 `total_rows = 3 AND reservable_rows = 3` → 当场重跑 `P11b` → `P12 open`**（复位期间保持关闭，不可跳步） |

**正式解封 B2 生成器 CLI 与 B4 `scheduler` 的唯一条件**：
仅当 ① 上述迁移 / P6b / 3 行回环只读下载烟测全过、② `P14` 真机验收四项全过、③ 已执行 `P16 close` 确认 `No serve config` 且确认不再执行 exact-3-row `P15` 复位后，方可按同一 `TRAINING_SETS_HOST_DIR` 解封运行 B2 生成器 CLI 与 B4 `scheduler`。

⚠️ `tailscale serve --bg` 是**持久**配置，不会自己消失。这是「本次不加认证」这个决定能成立的第四个前提（前三个是：单用户 tailnet、无外部共享节点、不用 funnel）。

---

## 失败时怎么认症状

| 现象 | 多半是哪一步的问题 | 怎么确认 |
|---|---|---|
| 手机「下载成功」但一个训练组都没有 | 后端连的是内存假库 | P8 的 `/health` 是不是 `"repository":"inmemory"` |
| 下载一律 404 | 数据库里的相对 `file_path` 与宿主机 `TRAINING_SETS_HOST_DIR`（挂载至容器 `/data/training-sets`）实际文件不一致，或宿主目录重建后容器 bind mount 仍锚定旧 inode | `docker exec kline-trainer-api-1 ls /data/training-sets` 与库里 `file_path` 对照；若重建过宿主 `TRAINING_SETS_HOST_DIR`，停写者后 `docker compose ... up -d --force-recreate api` |
| 手机端报完整性校验失败 | 压缩包传坏了 | 回 P7 重算指纹 |
| App 报网络错误 | 手机的 Tailscale 没开 | P2 |
| `tailscale serve` 报错或证书不可验 | HTTPS 证书开关没开 | P1 |
| confirm 返回 409 | 租约过期了（10 分钟） | 库里查 `status` 与 `lease_expires_at` |
| NAS 断电重启后 api 没起来 | 数据库比 api 慢 | `docker compose ps` 看 api 是不是 running；编排里已配健康检查 + 依赖条件 + 自动重启三件套 |

---

## 本次交付**不**代表的事与当前阶段状态（措辞纪律，spec §1 + §13.0 + 切片一 P4-3）

- **WP-B5 生产隔离与 `0011` / `1.24` 运维基线更新（`SD-R8-OPEN-Major-M1: CLOSED`）**：`backend/docker-compose.prod.yml` 与运维手册已全部对齐 `0011`（17 张应用表 + 5 个序列〔含 `0009..0011` 新增 `3` 个序列〕、`CONTRACT_VERSION = "1.24"`、OpenAPI `1.9`、HEAD P6b `332/332 PASS`），完成 `non-3-row` / `live-3-row` 双基线隔离、统一 stage-aware 备份核验与五态互斥断点恢复（`Pre-Check 0 -> RP-5 -> RP-1 -> RP-2 -> RP-4 -> RP-3`），**正式关闭 `SD-R8-OPEN-Major-M1` 并签发「生产 NAS / Cloud 升级与切流许可」**；本包严格遵守零花费原则，真实云部署留待 `WP-L1`。
- **当前切片一 P4-3 历史记录说明**：下文历史基线曾记录第 2 代 3 样本迁移节点；现已由下方 `2026-12-05` 100 股实源验收与本次 `WP-B5` `0011` 运维门禁接续覆盖，真机或全市场升级前一切以 `P6` 只读探针与 `RP-1..RP-5` 实测为准。
- **不得**说「pilot 已完成」「100 股已出货」「真实数据接入完成」「手机已经能用了」—— P4-3 仅收官第 2 代产物与时间戳语义重建。
- **不得**说「PR11-R1 已关闭」「生产后端地址已接通」「backendBaseURL 已可配置」（不带限定）—— Release 构建**仍然**是硬编码占位地址，上架阻塞依然存在；历史 v1 验收所用通道亦仅限 debug-only（且目前未对第 2 代开放）。
- 这 3 组数据是在**本地副本上做了临时转换**后生成的、**不是**走生产流水线产出的（历史 3 样本阶段，当时残留 `W1-R2` 只能标「部分满足」）。
- **2026-12-05 更新（`W1-R2` 正式关闭）**：NAS 已导入 100 股实源生产路径 Bundle（`bundle-pilot-real-20261205`）并完成 `0006` 后 iPhone 真机端到端验收（`20 sent / 80 unsent`，见 `docs/acceptance/2026-12-05-nas-100-bundle-import-and-device-acceptance.md`），**`W1-R2` 已正式关闭（`CLOSED 2026-12-05`）**；本手册中 `total_rows = 3` 的 `P12 #4` / `P15` 严格 3 行契约仅适用于历史 3 样本阶段。**`PR11-R1` 仍保持 `OPEN`**。
- ⚠️ 顺带更正一句常被引用的旧说法：生产路径上那两个缺陷（导出日志里周期列写 `1d` 而代码只认 `daily`，日线被静默跳过；一只股的坏行让整份日志读不了）**已经在 2026-08-24 由 PR #173 修掉了**。但这不改变上一条 —— 这 3 组数据**没有**在修复后的生产路径上重跑过，「生产流水线现在能跑通」仍需另行验证。
- **WP-A10 兼容性注记（`CONTRACT_VERSION = "1.25"`）**：WP-A10 仅在 iOS 本地 `app.sqlite` 新增 additive GRDB migration `0013_v1.25_immutable_cache_manifest`（`PRAGMA user_version = 11`），并将顶层 `CONTRACT_VERSION` 同步至 `"1.25"`；NAS 后端 PostgreSQL schema（`0011_sync_state_stream`）、OpenAPI（`1.9`）与 `P6b`（`332/332 PASS`）均保持不变。
- **WP-A10-VersionedLedger 兼容性注记（`CONTRACT_VERSION = "1.26"`）**：WP-A10-VersionedLedger 在 iOS 本地 `app.sqlite` 新增 additive GRDB migration `0014_v1.26_versioned_ledger`（`PRAGMA user_version = 12`）、将 Swift `M0.3` 同步至 `1.7`、并将后端 REST/OpenAPI 演进至 `1.10`（B3 `RecordPayload` 新增可选可空 `closingCash`/`writerVersion` 与精确 `v1` 折叠校验，B4 `PendingTraining`/`PendingReplay` 新增可选可空 `writerVersion` 与 `replaySessionKey`，并维持旧行 `None` 新字段选择性省略）；顶层 `CONTRACT_VERSION` 同步至 `"1.26"`，NAS 后端 PostgreSQL schema（`0011_sync_state_stream`）、`schema.sql` MD5、`P6b`（`332`）与既有运维步骤均保持不变。
