# 设计规格：统一 training_sets.file_path 宿主/容器路径语义（解封 B2 CLI 与 B4 Scheduler）

- **Workflow Level**：`W3（Full）`（`Workflow Routing V1.0.0`）
- **Review Tier**：`L3（Flagship）`（`Review Routing V1.7.1` —— 路径逃逸安全边界、存量数据迁移与 DDL/契约语义变更）
- **引用治理**：[`docs/governance/m01-schema-versioning-contract.md`](../../governance/m01-schema-versioning-contract.md) §Bump 策略 A 类（改既有语义 + 影响 DDL）与 §应用范围表（B2 写入字段语义变更）
- **基线提交**：`origin/main` = `b9ceb359`（含 4c-S1 `#222`）
- **开发分支**：`feat/trainingset-relative-file-path`
- **根因依据**：
  - [`backend/docker-compose.yml:93-104`](../../../backend/docker-compose.yml#L93-L104)（PR-2 遗留 high：宿主机运行的生成器将宿主绝对路径写入 `training_sets.file_path`，而容器内 `api` 仅只读挂载 `/data/training-sets:ro`，导致任何宿主机新生成的训练组在容器内下载全部 404）
  - [`docs/superpowers/specs/2026-09-01-trainingset-timestamp-semantics-design.md:431-438,595-596`](2026-09-01-trainingset-timestamp-semantics-design.md#L431-L438)（在该路径语义残留解决前，`scheduler` 与生成器 CLI 必须保持关闭）

---

## §1 问题根因、目标与非目标

### 1.1 问题根因

当前生产与部署链路中，`training_sets.file_path` 在生产者、消费者与运维脚本之间存在跨环境路径语义割裂：

1. **生产者写入宿主机绝对路径**：`backend/generate_training_sets.py`（`_register_training_set` `:664-677`）直接写入 `str(gts.path)`（宿主机绝对路径）；`scheduler_main.py`（`:64-66`）通过 `TRAINING_SETS_DIR` 传入绝对路径。此外 `qmt_normalize.is_valid_stock_code` 使用未带 `re.ASCII` 的 `^\d+\.(?:SH|SZ|BJ)$`，在理论坏输入下可能放行非 ASCII 数字并在 `_register_training_set` 前把产物落盘。
2. **容器化 API 仅挂载固定容器内目录且直接裸读 `file_path`**：`backend/docker-compose.yml` 使用短格式挂载 `${TRAINING_SETS_HOST_DIR}:/data/training-sets:ro`（宿主机目录缺失时 Docker 默认自动建空目录）；而 `backend/app/routes.py`（`download_training_set` `:78-84`）直接对数据库返回的 `file_path` 执行 `Path(file_path).exists()` 与 `read_bytes()`，既未以显式根目录拼接解析，也未防路径遍历、绝对路径覆盖或符号链接逃逸。
3. **运维与重建工具钉死容器内绝对前缀**：飞牛 NAS 生产库现存 3 行第 2 代训练组、`docs/runbooks/2026-08-24-qmt-nas-{p11,p15,deployment}` 与 `backend/rebuild_training_sets.py`（`CONTAINER_TRAINING_SETS_DIR = "/data/training-sets"`）均将 `file_path` 硬编码为 `/data/training-sets/<code>_<start>.zip`；且 `generate_rebuild_sql.py:1503-1541` 对 P11/P15/P11b 共用同一 `manifest.new_rows`。

结果是：**宿主机运行生成器 CLI 或调度器产出的任何新训练组，写入数据库的都是宿主机路径，容器内 `api` 一律 404**；因此 B2 CLI 与 B4 自动补货调度器在切片一收官后仍被强制封停。

### 1.2 设计目标

1. **统一 `training_sets.file_path` 跨环境规范语义**：`file_path` 改为仅存**相对训练组根目录的规范单层 `.zip` 文件名**（例如 `000001.SZ_1756656000.zip`），与宿主/容器绝对路径完全解耦。
2. **前置校验 + 共享无跟随安全读取**：新建纯标准库模块 `backend/app/training_set_paths.py`，统一提供规范文件名校验、根目录无跟随打开（`O_DIRECTORY | O_NOFOLLOW`）与叶子文件安全读取（`O_NOFOLLOW | O_NONBLOCK` + `fstat` `S_ISREG`）；生成侧在**任何写盘动作之前**完成最终文件名校验，杜绝孤儿 zip。
3. **显式根目录注入、长格式只读绑定与 Fail-Closed 启动**：`docker-compose.yml` 为 `api` 固定注入 `TRAINING_SETS_DIR: /data/training-sets` 并改用长格式 bind（`read_only: true` + `create_host_path: false`）；`app/main.py` 在配置了 `DATABASE_URL`（生产/容器模式）时于连接池初始化之前校验 `TRAINING_SETS_DIR` 存在且无符号链接逃逸，否则拒绝启动。
4. **DB 层纵深防御、存量 3 行迁移与确定性恢复**：新增 migration `0006_training_sets_relative_file_path` 添加 `ck_training_sets_file_path_relative` CHECK 约束，配套单事务七元组身份闸迁移脚本 `p11c` 与对称回滚脚本 `p11c-rollback`，定义 `S-PRE0005/S0/S1/S2/S-UNKNOWN` 五态断点恢复协议，并同步活 runbook（含已有数据卷的 P6b 非破坏性分支）与 P4 历史/现行双视图重建工具。
5. **显式退役过时 `backfill_content_hash` / `--backfill`**：消除无支持的 `content_hash IS NULL` 遗留裸读路径，改为 fail-closed 退役。
6. **对外 REST 契约零破坏**：保持 `backend/openapi.yaml` 三条接口路径、响应结构、`reserve_meta` 的 `filename` 字段与 `ErrorResponse` 枚举（`lease_expired` / `not_found`）100% 兼容不变，并严格区分业务 terminal `404` 与服务端运行期 I/O 故障（`500`）。
7. **严格遵守并行轨道隔离**：按两阶段落盘策略推进，在轨道 D 切片二合入 `main` 前不触碰任何并行禁区文件。

### 1.3 非目标与反目标（Anti-goals）

- ⛔ **本 PR 阶段严禁操作真实飞牛 NAS、严禁修改真实生产库、严禁重置 QMT pilot 库状态、严禁擅自启回 `api` / `scheduler` / 生成器 CLI**（所有数据库迁移仅在本地 Docker `postgres:15.12` 及 Stage 2 CI 上演练验证；真实 NAS 执行留待 PR 合入后由人工确认执行）。
- ⛔ **不在读侧兼容 `/data/training-sets/` 前缀**：不留历史绝对路径兼容分支或静默回退逻辑。
- ⛔ **不修改轨道 C 禁区**：严禁修改 `backend/qmt_fsroot.py`、`qmt_fetch.py`、`qmt_fetch_run.py`、`qmt_manifest.py`、`qmt_pool.py` 及对应测试。
- ⛔ **不修改轨道 A/D 禁区及历史审计文件**：在轨道 D 切片二合入 `main` 前，严禁修改 `ios/**` 及 `backend/qmt_pilot_db.py`、`docs/governance/m01-schema-versioning-contract.md`、`kline_trainer_modules_v1.4.md` 中的 `CONTRACT_VERSION`；严禁修改 `docs/runbooks/2026-08-24-qmt-nas-expose.sh`。
- ⛔ **不篡改历史切库记录**：`docs/runbooks/2026-08-24-qmt-nas-p11b-update-training-sets.sql` 与 `backend/tests/fixtures/p4_3_v2_manifest_tuples.json` 作为 P4-3 已执行的 v1→v2 切库历史留档保持不变。
- 不引入子目录层级分桶（如 `2026/000001.SZ_...zip`）、不改 `file_path` 列类型（保持 `TEXT NOT NULL`）、不改 `openapi.yaml` 或 `/health` 响应结构。

---

## §2 方案对比与已拍板架构决议（Approaches）

| 议题 | 备选方案与权衡 | 拍板决议 |
|---|---|---|
| **D1：相对路径格式** | **选项 A（采用）**：严格单层规范 `.zip` 文件名（`000001.SZ_1756656000.zip`），禁止 `/`、`\`、`.`、`..`、`\x00`、隐藏点开头与非 `.zip` 后缀。<br>**选项 B（否决）**：允许规范多级相对子路径。当前无子目录分组需求，开放多级目录只会扩大中间目录遍历与校验面。 | **选项 A**：与 `_validate_zip_target_name`、API `filename` 字段及存量 3 个产物 100% 一致，攻击面最小。 |
| **D2：DB 层约束与 Migration** | **选项 A（否决）**：不改 DDL，仅在应用层约束。绕过应用的裸 SQL `INSERT` 不会被 DB 拦截，与 `0004`/`0005` 的 DB 层纵深防御实践不一致。<br>**选项 B（采用）**：新增 migration `0006_training_sets_relative_file_path`，在 PostgreSQL 下沉 `ck_training_sets_file_path_relative` CHECK 约束与列注释。 | **选项 B**：将路径契约下沉到数据库（Stage 1 完成迁移包与演练；Stage 2 对齐 `schema.sql`/指纹/`CONTRACT_VERSION`）。 |
| **D3：存量 3 行过渡策略** | **选项 A（采用）**：严口径单格式 + 提供单事务七元组身份闸迁移 SQL（`p11c`）更新存量 3 行 + 对称回滚 SQL（`p11c-rollback`） + 同步活 runbook（`p11`/`p15`/部署手册）。<br>**选项 B（否决）**：读侧短暂兼容 `/data/training-sets/` 前缀。当前 NAS `api`/`scheduler`/CLI 均按切片一 R7 处于停机状态，无热切换需求，读侧留前缀分支只会引入多余分支与技术债。 | **选项 A**：无兼容债、读侧安全模型完全闭合。 |
| **D4：`CONTRACT_VERSION` Bump 判定** | 按 [`docs/governance/m01-schema-versioning-contract.md`](../../governance/m01-schema-versioning-contract.md) §Bump 策略 A 类（`:83`「改既有语义」+ `:85`「影响 DDL」）及 §应用范围表（`:125` 明确规定 B2 若改 `training_sets` 写入字段语义须引用本契约并触发 A 类 bump）。 | **必须 bump**：联动 bump 顶层 `CONTRACT_VERSION` 与 PostgreSQL sub-version（`0005_schema_version_fail_closed` → `0006_training_sets_relative_file_path`）。目标号遵循 `m01:50` 纪律不提前写死，待轨道 D 切片二合入 `main` 后在 Stage 2 顺延取下一号统一同步。 |

---

## §3 核心技术设计

### 3.1 规范路径契约与共享边界模块：`backend/app/training_set_paths.py`

#### 3.1.1 模块放置与不跨界复用原因
1. 实查 [`backend/Dockerfile:28`](../../../backend/Dockerfile#L28)，API 镜像只执行 `COPY app ./app`，**不拷贝** `backend/` 根目录的脚本（如 `qmt_fsroot.py`）。
2. `backend/qmt_fsroot.py` 属于轨道 C（4b-S5）并行隔离禁区，**严禁修改或强耦合**。
3. 因此在 `backend/app/training_set_paths.py` 建立**零第三方依赖（仅 Python stdlib）**的共享路径边界模块：容器内 FastAPI（`app/main.py`、`app/routes.py`）与宿主机工具（`generate_training_sets.py`、`rebuild_training_sets.py`）通过同一条 `from app.training_set_paths import ...` 路径复用，形成单一真相。

#### 3.1.2 规范单层文件名规则（Python 与 PostgreSQL 逐条等价）

`training_sets.file_path` 必须同时满足以下 3 条规则（Python 与 PostgreSQL CHECK 语义严格一致）：

1. **词法正则**：
   - Python：`re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]*\.zip", value)`（使用 `fullmatch` 而非 `$`，杜绝尾部 `\n` 绕过；字符集显式全 ASCII）
   - PostgreSQL：`file_path ~ '^[A-Za-z0-9][A-Za-z0-9._-]*\.zip$'`
2. **禁止连续双点**：`".." not in value` / PostgreSQL `position('..' in file_path) = 0`（阻止 `a..b.zip`、路径段混淆等边界输入）
3. **长度上限**：`1 <= len(value) <= 255`（上述字符集全为单字节 ASCII，故 `len(value) == char_length(file_path) == octet_length(file_path) <= 255`，对齐 POSIX `NAME_MAX`；数据库列类型保持 `TEXT NOT NULL` 不变）

- **合法样例**：`000001.SZ_1756656000.zip`、`600519.SH_1762099200.zip`、`none-a.zip`、`f.zip`、`1.zip`
- **拒绝样例**：`""`、`"."`、`".."`、`".zip"`、`".hidden.zip"`、`"/data/training-sets/000001.SZ_1756656000.zip"`、`"sub/a.zip"`、`"../a.zip"`、`"a\\b.zip"`、`"a..b.zip"`、`"a.zip\n"`、`"a.zip\x00"`、`"a.db"`、`"f"`、非 ASCII 数字文件名（如 `٠١٢٣٤٥.SZ_1.zip`）、256 字符文件名。

#### 3.1.3 信任假设、威胁模型边界与无跟随读取原语

##### 信任边界与明确不防护的攻击面（诚实声明）
- **部署前提（硬要求）**：宿主机 `TRAINING_SETS_HOST_DIR` 必须是**受信任、受权限管控的目录**（仅授权运维或 B2 CLI / B4 调度器进程可写；`api` 容器以只读 bind 挂载 `/data/training-sets:ro`）。
- **本模块防得住什么**：
  1. 数据库或调用方注入的路径穿越/畸形文件名（绝对路径、`/`、`\`、`..`、NUL/换行、非 `.zip`、超 255 字符）；
  2. 根目录路径分量或目标叶子被替换为符号链接（`open_training_sets_root` 从 `/` 逐段 `O_DIRECTORY | O_NOFOLLOW`，叶子 `O_NOFOLLOW`）；
  3. 命名管道（FIFO）永久阻塞 `api` 工作线程（`O_NONBLOCK` 打开后 `fstat` 拒非普通文件）；
  4. 目录、FIFO、Unix socket 等非普通文件伪装成 `.zip`（`S_ISREG` 校验）。
- **本模块明确不防什么（超出受信任目录假设）**：
  - 若同 UID 或 root 权限的恶意宿主写者直接向 `TRAINING_SETS_HOST_DIR` 内部写入：
    - **设备节点**会在 `fstat(2)` 检查之前被 `open(2)` 打开；
    - **指向目录外部普通文件的硬链接**拥有合法的 `S_ISREG` 属性与 `O_NOFOLLOW` 放行行为（`st_nlink > 1` 虽可拒绝多硬链接，但无法防同宿主特权写者直接替换普通文件内容，故安全性根本依赖宿主目录写权限隔离）。

##### 异常层级、FD 所有权与错误优先级
- **异常层级（严格分离「根目录运行期异常」与「叶子产物终态异常」）**：
  - `TrainingSetPathError(ValueError)`（所有路径规范/边界错误的公共基类）
    - **根目录级运行期异常 `TrainingSetRootError(TrainingSetPathError)`**（表明服务端配置或目录环境损坏，**不得**映射为 OpenAPI terminal `404`）：
      - `InvalidTrainingSetRootError`：`root_dir` 为空、非绝对路径、为裸 `"/"`、含 `\x00`、或含 `.` / `..` 分量
      - `TrainingSetRootAccessError`：`open_training_sets_root` 沿根目录任一分量打开失败（包括根目录缺失 `ENOENT`、分量被换成符号链接 `ELOOP`、非目录 `ENOTDIR` 或其他 `OSError`，均以 `raise TrainingSetRootAccessError(...) from exc` 包装，绝不透传裸 `FileNotFoundError`）
    - **叶子产物级异常 `TrainingSetLeafError(TrainingSetPathError)`**（表明目标训练组记录或磁盘叶子本身缺失/非法）：
      - `InvalidTrainingSetPathError`：`file_path` 不符合单层 `.zip` 规范
      - `TrainingSetPathEscapeError`：仅在 `root_fd` 下打开单分量叶子时命中 `ELOOP` / `ENOTDIR`
      - `NotRegularTrainingSetFileError`：叶子目标存在但非普通文件（目录、FIFO、Unix socket、设备节点等）
      - `TrainingSetLeafNotFoundError(TrainingSetLeafError, FileNotFoundError)`：**仅**在 `read_training_set_bytes` 打开 `root_fd` 下具体叶子文件缺失（`ENOENT`）时抛出，既保留 `FileNotFoundError` 语义供底层调用方使用，又将其严格限定为「叶子打开 `ENOENT`」的精确来源标记；任何打开后 `fstat`/`read`/`close` 或 `read_training_set_bytes_from_root` 收尾阶段意外抛出的裸 `FileNotFoundError` 均**不属于**此类，按运行期 `OSError` 处理（`500`）。
- **FD 关闭辅助 `_close_fd_or_note(fd: int, pending: Optional[BaseException]) -> None`**：
  - 若 `pending is None`：`os.close(fd)` 失败时原样上抛 `OSError`；
  - 若 `pending is not None`：仅通过 `pending.add_note(...)` 附加诊断，**绝不以收尾 `close()` 错误顶替在途异常**（对齐 `qmt_fsroot._close_or_note` 语义）。
- **核心函数**：
  1. `validate_relative_file_path(file_path: str) -> str`：类型检查（`isinstance(file_path, str)`）+ 3 条规范校验，合法原样返回，非法抛 `InvalidTrainingSetPathError`。
  2. `normalize_training_sets_root(root_dir: str) -> str`：纯字符串规范化（绝不调用 `realpath()` / `resolve()`），要求 `isinstance(root_dir, str)`、非空、以 `/` 开头、不含 `\x00`、折叠连续 `/` 与尾 `/` 后非 `"/"` 且不含 `.` / `..` 分量；否则抛 `InvalidTrainingSetRootError`。
  3. `open_training_sets_root(root_dir: str) -> int` 与 `stat_root_identity(root_fd: int) -> tuple[int, int]`：
     - `open_training_sets_root` 调用 `normalize_training_sets_root(root_dir)` 拆分分量；初始 `os.open("/", os.O_RDONLY | os.O_DIRECTORY)` 失败同样包装为 `TrainingSetRootAccessError from exc`；
     - 从 `"/"` 起逐分量 `os.open(comp, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=cur)`，推进成功后安全关闭上一级 fd（若关闭旧 fd 失败，必须立即一次性关掉刚取得的新 `next_fd` 再抛 `TrainingSetRootAccessError from close_exc`，杜绝句柄泄漏或重复关闭）；
     - 任一分量命中 `ELOOP` / `ENOTDIR` / `FileNotFoundError` / 其他 `OSError` 时，先通过 `_close_fd_or_note` 关掉当前持有的 fd（且不覆盖原异常），统一包装抛出 `TrainingSetRootAccessError(...) from exc`。
     - `stat_root_identity(root_fd: int) -> tuple[int, int]` 返回 `st = os.fstat(root_fd); return (st.st_dev, st.st_ino)`，供启动期锁定根目录身份。
     - `verify_training_sets_root(root_dir: str) -> tuple[str, tuple[int, int]]`：以异常安全方式封装「`open_training_sets_root(root_dir)` → `try: identity = stat_root_identity(fd)` → `except BaseException as exc: _close_fd_or_note(fd, exc); raise` → 正常路径 `_close_fd_or_note(fd, None)`」并在末尾返回 `(normalize_training_sets_root(root_dir), identity)`，杜绝 `fstat` 失败泄漏 `fd`。
  4. `read_training_set_bytes(root_fd: int, file_path: str) -> bytes`：
     - 借用调用方 `root_fd`（绝不关闭 `root_fd`）；首先调用 `validate_relative_file_path(file_path)` 钉死单分量；
     - 在 `root_fd` 下执行 `os.open(file_path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=root_fd)`：
       - `FileNotFoundError` → `raise TrainingSetLeafNotFoundError(...) from exc`（**唯一**终端缺失来源）；
       - `IsADirectoryError` → `NotRegularTrainingSetFileError`；
       - `OSError` 且 `errno in (ELOOP, ENOTDIR)` → `TrainingSetPathEscapeError`；
       - 其余 `OSError`（例如打开 Unix socket 报 `ENOTSUP` / `EOPNOTSUPP`）：以 `try: probed = os.stat(file_path, dir_fd=root_fd, follow_symlinks=False)` 探测：若 `stat` 成功且 `not stat.S_ISREG(probed.st_mode)`，抛 `NotRegularTrainingSetFileError from open_exc`；若 `stat` 本身失败，**忽略探测错误并原样上抛原始 `open_exc`**（保证错误优先级不被二次错误掩盖）；
     - **单一 FD 所有权与显式清理优先级（禁止 `os.fdopen` 所有权转移）**：
       - 原始 `fd` 自 `os.open` 返回起至函数结束，**始终且仅由外层 `try` 块唯一持有并关闭**；绝不使用 `os.fdopen(fd, ...)`（`BufferedReader` 构造在底层 `FileIO` 已包住并关闭 `fd` 之后仍可能失败，若兜底再 `os.close(fd)` 会造成 double-close 误伤并发重用的 fd）。
       - 流程如下：
         1. `pending: Optional[BaseException] = None`、`fh = None`；
         2. 校验 `st = os.fstat(fd)`（非 `S_ISREG` 抛 `NotRegularTrainingSetFileError`）并清除 `O_NONBLOCK`（`fcntl.fcntl(fd, fcntl.F_SETFL, cur & ~os.O_NONBLOCK)`）；
         3. 以 **`fh = open(fd, "rb", closefd=False)`** 构造读取流（`closefd=False` 保证构造成功或失败都不关闭原始 `fd`），随后读取 `data = fh.read()`；若任一步抛异常，记录 `pending = exc` 而不直接返回；
         4. 在清理阶段先收尾 Python 流：若 `fh is not None`，调用 `fh.close()`（因 `closefd=False` 只释放/冲刷包装流而不碰 `fd`）；若 `fh.close()` 抛错 `cexc`：当 `pending is not None` 时调 `pending.add_note(...)` 保留 `pending`，当 `pending is None` 时记 `pending = cexc`；
         5. 最后统一由 `_close_fd_or_note(fd, pending)` 关闭原始 `fd`：若 `pending is not None` 则附加 note 后原样 `raise pending`（精确保留最初读/构造异常）；若 `pending is None` 且 `os.close(fd)` 失败则上抛该 `OSError`；否则返回 `data`。
  5. `read_training_set_bytes_from_root(root_dir: str, file_path: str, *, expected_root_identity: Optional[tuple[int, int]] = None) -> bytes`：调用 `open_training_sets_root(root_dir)` 后**立即进入 `try ... except BaseException as exc: _close_fd_or_note(root_fd, exc); raise` 清理块**：在 `try` 块内部先校验（若传入 `expected_root_identity`）`stat_root_identity(root_fd) != expected_root_identity`（例如运行期挂载丢失暴露出底层空目录），不匹配或 `stat_root_identity` 自身失败时均经 `except` 块调用 `_close_fd_or_note(root_fd, exc)` 唯一关闭 `root_fd` 并保留原异常（不匹配显式抛 `TrainingSetRootAccessError`）；随后在同一个 `try` 块内调用 `read_training_set_bytes(root_fd, file_path)`，正常路径返回前显式 `_close_fd_or_note(root_fd, None)`。
- **macOS 测试路径提示**：macOS 下 `/var` 为指向 `/private/var` 的符号链接，测试传入 `tmp_path` 作为 `root_dir` 时应先 `.resolve()`（与 4c-S1 `83c52356` 一致）；Linux 容器挂载路径 `/data/training-sets` 无符号链接分量。

---

### 3.2 消费者设计：`app/main.py`、`app/routes.py`、`app/lease_repo.py`

#### 3.2.1 `backend/app/routes.py`
- 新增进程级默认根目录状态与依赖注入函数（严格镜像既有的 `_default_repo` / `set_default_repo` / `get_repository` 模式）：
  - `_default_training_sets_dir: Optional[str] = None` 与 `_default_training_sets_root_identity: Optional[tuple[int, int]] = None`
  - `set_default_training_sets_dir(path: Optional[str], *, root_identity: Optional[tuple[int, int]] = None) -> None`（当 `path is None` 或未传时重置 `_default_training_sets_root_identity = None`）
  - `get_training_sets_dir() -> Optional[str]`：直接返回 `_default_training_sets_dir`（允许测试通过 `app.dependency_overrides[get_training_sets_dir]` 注入临时目录；不在 `Depends` 内抛 `RuntimeError`，使未配置情形也能统一经过 `download_training_set` 的日志脱敏 `500` 处理）。
- 更新 `download_training_set(id: int, repo: LeaseRepository = Depends(get_repository), training_sets_dir: Optional[str] = Depends(get_training_sets_dir))`：
  1. `file_path = await repo.get_file_path(id)`；若 `file_path is None` → 返回 `404 {"error": "not_found"}`。
  2. 若 `training_sets_dir is None` → 记录服务端 `error` 日志（训练组根目录未配置），直接返回统一脱敏的 `JSONResponse(status_code=500, content={"error": "internal_error"})`。
  3. 计算 `expected_id = _default_training_sets_root_identity if training_sets_dir == _default_training_sets_dir else None`，调用 `read_training_set_bytes_from_root(training_sets_dir, file_path, expected_root_identity=expected_id)` 并严格区分 **OpenAPI 终态 404** 与 **服务端运行期故障 500**：
     - **Terminal `404 {"error": "not_found"}`**（仅限于目标训练组产物本身不可用/非法）：
       - `TrainingSetLeafError`（包括 `TrainingSetLeafNotFoundError` 叶子打开 `ENOENT`、以及 `InvalidTrainingSetPathError` / `TrainingSetPathEscapeError` / `NotRegularTrainingSetFileError` —— 对非法形状/越权/非普通文件记录服务端 `warning` 日志含 `id`、`file_path`、异常类名，对客户端返回 `404 {"error": "not_found"}` 且**绝不泄露服务端路径细节**）。
     - **Operational Failure（统一返回 `JSONResponse(status_code=500, content={"error": "internal_error"})`，严禁伪装成 OpenAPI terminal `404`）**：
       - `TrainingSetRootError`（含 `InvalidTrainingSetRootError` 与 `TrainingSetRootAccessError` —— 例如启动后根目录被删除/卸载/暴露出不同 `(st_dev, st_ino)` 底层目录、或根目录某段分量被替换成符号链接或普通文件），以及上述之外的普通文件系统 `OSError`（包括打开后/关闭阶段意外出现的非叶子打开 `FileNotFoundError`、`EIO`、`EACCES`、`EMFILE` 等）。
       - 全部在 `download_training_set` 内部捕获、记录服务端 `exception` 日志，并返回精确的 `JSONResponse(status_code=500, content={"error": "internal_error"})`（HTTP 响应体不泄露服务端绝对路径或异常栈）。
       - **原因（对齐 `openapi.yaml:83` 与 iOS 契约）**：`404` 在 OpenAPI 契约中明确标注为 **`terminal（客户端不应重试该 id）`**；若将未配置根目录、根目录消失/卸载/被掉包或磁盘瞬时 `EIO`/`EACCES` 吞成 `404`，客户端会把健康训练组永久标记为不可恢复缺失。
  4. 成功读取后按原契约计算 `Content-MD5`（base64 MD5）并返回 `Response(content=data, media_type="application/zip", headers={"Content-MD5": md5_b64})`。
- **契约保持**：`backend/openapi.yaml` 三条路径、状态码、Header、`ErrorResponse` 枚举（`lease_expired` / `not_found`）及 `/health` 响应体均保持不变。

#### 3.2.2 `backend/app/main.py`
- 在 `lifespan(app: FastAPI)` 中读取 `dsn = os.environ.get("DATABASE_URL")` 与 `ts_dir = os.environ.get("TRAINING_SETS_DIR")`：
  - **当 `dsn` 非空（生产/容器模式）**：
    - 在 `asyncpg.create_pool(dsn)` **之前**校验 `TRAINING_SETS_DIR` 必须非空；若为空则直接抛 `RuntimeError("TRAINING_SETS_DIR must be set when DATABASE_URL is configured")`（fail-closed，阻止容器带病启动）。
    - 调用 `normalized_root, root_identity = verify_training_sets_root(ts_dir)`（内部异常安全地完成打开、取 `(st_dev, st_ino)` 与关闭，任意步骤失败立即关闭 fd 并上抛，绝不启动 `create_pool`）；校验通过后再建 `pool`，并调用 `routes.set_default_training_sets_dir(normalized_root, root_identity=root_identity)` 与 `routes.set_default_repo(AsyncpgLeaseRepository(pool))`。
  - **当 `dsn` 为空（本地/CI InMemory 模式）**：
    - 若 `ts_dir` 未设或为空：保持 `routes.set_default_training_sets_dir(None)`（不破坏现有无 `DATABASE_URL` 的 `/health` 等测试；若直接请求 `/download` 而未 override `get_training_sets_dir`，则在 `download_training_set` 内记录服务端 error 日志并返回 `500 {"error": "internal_error"}`）。
    - 若显式设置了非空 `ts_dir`：同样调用 `verify_training_sets_root(ts_dir)` 验证并设置 `routes.set_default_training_sets_dir(normalized_root, root_identity=root_identity)`（若非法或 `fstat` 失败同样 fail-closed 且零 fd 泄漏）。
- **退出还原不变量**：在最内层 `finally` 中同步复位 `routes.set_default_repo(InMemoryLeaseRepository())` 与 `routes.set_default_training_sets_dir(None)`（连同 `_default_training_sets_root_identity` 一并归 `None`），保证异常退出或 `pool.close()` 抛错时也不残留脏全局状态。
- **既有测试同步**：[`backend/tests/test_scheduler.py:333-437`](../../../backend/tests/test_scheduler.py#L333-L437) 中 4 个设置了 `DATABASE_URL` 的 lifespan 测试需同步设置 `TRAINING_SETS_DIR` 为临时目录（`.resolve()`），[`backend/tests/test_routes.py`](../../../backend/tests/test_routes.py) 需同步为测试目录注入 `get_training_sets_dir` override，并新增覆盖「`DATABASE_URL` 设了但 `TRAINING_SETS_DIR` 缺失 / 相对 / 不存在 / 含符号链接 → startup fail-closed」、「lifespan 退出后 `_default_training_sets_dir` 归 `None`」、「启动后根目录被删除 / 换成符号链接 / 换成普通文件返回 `500` 而非 terminal `404`（与叶子缺失/叶子符号链接返回 `404` 独立分测）」、以及「`OSError(EIO)` 返回 `500`」的测试。

#### 3.2.3 `backend/app/lease_repo.py`
- `reserve_meta`（`:138-143`）：`"filename": r["file_path"].rsplit("/", 1)[-1]` 对规范单层文件名恒返回完整文件名（例如 `"000001.SZ_1756656000.zip"`），更新注释说明数据库内 `file_path` 已是相对根目录的规范文件名，保留 `.rsplit("/", 1)[-1]` 作防御性 basename 提取。
- `get_file_path`（`:159-162`）：SQL 查询与返回签名不变，更新 docstring 注明返回相对训练组根目录的规范文件名。

---

### 3.3 生产者设计：`generate_training_sets.py`、`scheduler.py`、`scheduler_main.py`

#### 3.3.1 `backend/generate_training_sets.py`
1. **写盘前全 ASCII 规范校验（杜绝 Unicode `\d` 绕过留下孤儿 zip）**：
   - `backend/qmt_normalize.py:21` 的 `_STOCK_CODE_RE = re.compile(r"^\d+\.(?:SH|SZ|BJ)$")` 未指定 `re.ASCII`，理论上可放行非 ASCII 数字（如 `٠١٢٣٤٥.SZ`），导致 `assemble_from_windows()` 先写出孤儿 zip 再在登记时因非 ASCII 失败且抛出的 `InvalidTrainingSetPathError` 不被 `generate_batch()` 的 `except GenerateSkipException` 捕获。
   - 因此设置**两道写前门 + 一道登记兜底**（全部在写任何文件之前转成 `GenerateSkipException`）：
     1. **`generate_one_training_set` 入口（`:765`，早于取锁和读 DB）**：校验 `is_valid_stock_code(stock_code) and stock_code.isascii()`，否则立即抛 `GenerateSkipException`。
     2. **`assemble_from_windows` → `_validate_zip_target_name(stock_code, final_name)`（`:467-489, 559`，早于 `open_root` 与任何磁盘写操作）**：除现有校验外，调用 `validate_relative_file_path(final_name)`，捕获 `InvalidTrainingSetPathError` 并转为 `GenerateSkipException`；这样即使直调 `assemble_from_windows` 也不会留下孤儿 zip 或穿出未捕获异常。
     3. **`_register_training_set(conn, gts)`（`:664-677`）**：调用 `gts.rel_file_path`（即 `validate_relative_file_path(gts.path.name)`）作最终兜底后写入 `training_sets.file_path`。
2. **`GeneratedTrainingSet`（`:127-135`）**：保持 `path: Path`（表示磁盘实际写出的 `.zip` 完整路径，供本地调用方、CLI 输出与校验文件内容），新增 `@property def rel_file_path(self) -> str:` 返回 `validate_relative_file_path(self.path.name)`。
3. **`output_dir` 绝对路径守卫保留**：`assemble_from_windows`（`:561-565`）、`generate_one_training_set`（`:768-772`）、CLI `_amain`（`:951-959`）中的 `output_dir` 绝对路径检查**全部保留**（`open_root` 无跟随打开与 CLI 落盘均必须基于明确绝对根目录，禁止依赖进程 `cwd`），同步修正报错提示文案与注释，去除“否则登记进 `training_sets.file_path` 按 web 进程 cwd 解析导致下载 404”的过时描述。
4. **显式退役过时的 `backfill_content_hash` / `--backfill`（Fail-Closed）**：
   - 核实：自 v1.4 基线及 `0005` / `schema.sql:77` 起，`training_sets.content_hash` 已为 `CHAR(8) NOT NULL` 且带 `ck_content_hash_crc32_lowercase` 约束，数据库结构上已**不存在任何 `content_hash IS NULL` 的合法在库行**，且 v1.3 迁移早已完成。
   - 若强行在 Spec 中保留 `backfill_content_hash` 并只靠伪造测试行覆盖，属于“无受支持的真实数据库状态、测不到真路径”；而直接删掉该函数名又会破坏 [`scripts/acceptance/plan_b2_generate_training_sets.sh:17`](../../../scripts/acceptance/plan_b2_generate_training_sets.sh#L17) 对符号存在的既有检查（同 Plan 1 退役 `assemble_training_set` 的先例）。
   - **决策**：正式退役 `--backfill` 模式并彻底移除 `Path(r["file_path"]).read_bytes()` 裸读路径：
     - 保留导出符号 `async def backfill_content_hash(conn, *args, **kwargs) -> int:`，函数体立即 fail-closed 抛出 `RuntimeError("backfill_content_hash 已退役：自 v1.4 基线起 training_sets.content_hash 为 NOT NULL，不再存在 v1.3 NULL 回填路径")`；
     - CLI `main(argv)` **在解析 `--backfill` 后、校验 `--output` / `--dsn` 等生成期必需参数之前**立即检测 `args.backfill`（即把 `--output` 改为按模式检查或先用预解析/非 required 校验）：只要传入 `--backfill`（哪怕裸调 `python generate_training_sets.py --backfill` 无其他参数），即向 stderr 打印明确退役诊断并返回退出码 `2`，不连接数据库也不碰触磁盘。

#### 3.3.2 `backend/app/scheduler.py` & `backend/app/scheduler_main.py`
- `scheduler_main.py`（`:63-66`）：保留 `TRAINING_SETS_DIR` 必须设置且为绝对路径的启动守卫（调度器需要知道本地写盘目录且满足 `open_root` 要求）；更新 `:63` 注释，说明数据库 `file_path` 登记的是相对文件名，web 与调度器各自通过本侧 `TRAINING_SETS_DIR` 定位同一目录。
- `scheduler.py:build_generate_batch`（`:140-169`）：无需修改逻辑，继续调用 `generate_batch(conn, n, out, rng)` 写盘至 `out` 并自动在数据库登记规范相对文件名。

---

### 3.4 容器与环境变量配置

1. **`backend/docker-compose.yml`（长格式只读 bind + `create_host_path: false` + 固定容器内 `TRAINING_SETS_DIR`）**：
   - 在 `services.api.environment` 显式添加固定容器内路径：
     ```yaml
     environment:
       DATABASE_URL: ${DATABASE_URL:?DATABASE_URL 未设或为空 —— 后端会静默回落 InMemory 假件，拒绝启动}
       TRAINING_SETS_DIR: /data/training-sets
     ```
     （刻意写死 `/data/training-sets` 而非 `${TRAINING_SETS_DIR}`，防止宿主 `.env` 误覆盖容器内路径。）
   - 将 `services.api.volumes` 从短格式改为长格式 bind，**显式禁用 `create_host_path`**（防止宿主机 `TRAINING_SETS_HOST_DIR` 拼错或不存在时 Docker 自动新建空目录、导致 `/data/training-sets` 打开成功且 `/health` 报 `asyncpg` 而下载全 404 的假绿）：
     ```yaml
     volumes:
       - type: bind
         source: ${TRAINING_SETS_HOST_DIR:?TRAINING_SETS_HOST_DIR 未设 —— 训练组 zip 宿主目录必须显式指定}
         target: /data/training-sets
         read_only: true
         bind:
           create_host_path: false
     ```
   - 更新 `:68-70` 与 `:90-104` 注释：移除过时的 PR-2 遗留警告，写明 `file_path` 已统一为相对文件名、宿主目录与容器目录通过各自配置解耦。
2. **`backend/.env.example`**：
   - 新增 `TRAINING_SETS_DIR=/data/training-sets` 与注释说明，清晰区分：
     - `TRAINING_SETS_HOST_DIR`：宿主机上的 zip 存储目录（`docker-compose.yml` 长格式 bind 挂载源；宿主机手工运行 B2 CLI `--output` 与宿主机运行 `app.scheduler_main` 必须指向此同一目录）；
     - `TRAINING_SETS_DIR`：运行进程视角的训练组根目录（`docker-compose.yml` 中 `api` 容器已固定注入 `/data/training-sets`；若在宿主机直接跑 `uvicorn` 或 `app.scheduler_main`，须显式设为宿主机目录）。
3. **`backend/tests/test_env_example_coverage.py`**：
   - 将 `"TRAINING_SETS_DIR"` 从 `OUT_OF_SCOPE_KEYS`（`:61`）迁入 `ENV_FILE_KEYS`（满足该测试原有的 TODO 注释要求）。
4. **`backend/tests/test_compose_deployment.py`**：
   - 更新 `test_training_sets_mount_is_readonly_at_fixed_container_path` 与 `test_training_sets_host_dir_uses_required_variable_syntax` 适配长格式 bind 字典结构，断言 `type == "bind"`、`target == TRAINING_SETS_CONTAINER_PATH`、`read_only is True`、`bind["create_host_path"] is False`、`source.startswith("${TRAINING_SETS_HOST_DIR:?")`；
   - 新增断言校验 `_services()["api"]["environment"]["TRAINING_SETS_DIR"] == TRAINING_SETS_CONTAINER_PATH`（`"/data/training-sets"`）。

---

### 3.5 数据库 Migration `0006`、存量 3 行迁移与回滚、断点恢复及重建工具同步

#### 3.5.1 存量 NAS 3 行迁移与对称回滚脚本
1. **前向数据迁移：`docs/runbooks/2026-12-02-qmt-nas-p11c-relativize-file-path.sql`**
   - 单事务、`\set ON_ERROR_STOP on`、`BEGIN;`、`LOCK TABLE training_sets IN ACCESS EXCLUSIVE MODE;`
   - 双期望临时表：`p11c_old_expected`（当前在库 3 行 v2 绝对路径七元组）与 `p11c_new_expected`（其余 6 列完全相同，仅 `file_path` 改为规范相对文件名）。
   - 前置身份闸：`n_old = 3`、`n_new = 3`、6 列逐一配对且 `o.file_path = '/data/training-sets/' || n.file_path`；`training_sets` 总行数 = 3 且与 `p11c_old_expected` 完整七元组双向 `EXCEPT ALL` 均为 0（否则 `RAISE EXCEPTION` 一行不动）。
   - 主键更新：通过 `p11c_targets` 快照主键与生命周期 4 列（`status` / `lease_id` / `lease_expires_at` / `reserved_at`），仅更新 `file_path`。
   - 后置门：与 `p11c_new_expected` 完整七元组双向 `EXCEPT ALL` 均为 0，且生命周期 4 列 `IS NOT DISTINCT FROM` 迁移前快照，打印 `P11C GATE PASS` 后 `COMMIT;`。
2. **对称数据回滚：`docs/runbooks/2026-12-02-qmt-nas-p11c-rollback-file-path.sql`**
   - 单事务、`\set ON_ERROR_STOP on`、`BEGIN;`、`LOCK TABLE training_sets IN ACCESS EXCLUSIVE MODE;`
   - 前置门：
     1. 显式查询 `pg_constraint` 验证 `ck_training_sets_file_path_relative` **已不存在**（确保必须先跑 `0006/rollback.sql`，否则给出明确错误顺序提示）；
     2. 验证 `training_sets` 当前恰好 3 行且与 `p11c_new_expected`（相对路径 7 元组）双向 `EXCEPT ALL` 为 0。
   - 主键恢复：通过 `p11c_targets` 快照主键与生命周期 4 列，将 `file_path` 按主键恢复为 `/data/training-sets/<code>_<start>.zip`。
   - 后置门：与 `p11c_old_expected`（绝对路径 7 元组）双向 `EXCEPT ALL` 为 0 且生命周期 4 列零变化，打印 `P11C ROLLBACK GATE PASS` 后 `COMMIT;`。

#### 3.5.2 Migration `0006_training_sets_relative_file_path/` 五件套与五态断点恢复协议
新建目录 `backend/sql/migrations/0006_training_sets_relative_file_path/`：

1. **`forward.sql`**（纯 DDL，`BEGIN; ... COMMIT;`）：
   ```sql
   ALTER TABLE training_sets
     ADD CONSTRAINT ck_training_sets_file_path_relative CHECK (
         file_path ~ '^[A-Za-z0-9][A-Za-z0-9._-]*\.zip$'
         AND position('..' in file_path) = 0
         AND char_length(file_path) <= 255
     );

   COMMENT ON COLUMN training_sets.file_path
     IS '相对训练组根目录的规范单层 .zip 文件名（如 000001.SZ_1756656000.zip）；禁止绝对路径、目录分隔符与 ..。';
   ```
   - 头注释写明：既有 NAS 库须按 `README.md` 先完成 `p11c` 再执行本 DDL（否则 `ADD CONSTRAINT` 全表扫描触发 SQLSTATE `23514` fail-closed）；并按 `0004` 约定注释写明未来大表在线 `NOT VALID` → 清洗 → `VALIDATE CONSTRAINT` 路径。
2. **`rollback.sql`**（纯 DDL，零数据损失，`BEGIN; ... COMMIT;`）：
   ```sql
   ALTER TABLE training_sets
     DROP CONSTRAINT IF EXISTS ck_training_sets_file_path_relative;

   COMMENT ON COLUMN training_sets.file_path IS NULL;
   ```
   - 仅删除约束与注释、不改列类型也不改行数据，无数据丢失风险，故同 `0005` 刻意不设 `kline.rollback_confirm` 破坏性确认守卫；`README.md` 写明若需连带回退到旧版 API 镜像，必须按序执行 **`0006/rollback.sql` → `p11c-rollback` → 旧版镜像**，并在部署旧版镜像前验证 P6b/数据形状。
3. **`triage.sql`（唯一权威只读五态分诊 SQL 产物，内嵌于 `README.md` 且由 `rehearse.sh` 与 NAS 部署手册直接执行）**：
   - 包在 `BEGIN READ ONLY; ... ROLLBACK;` 中，使用 typed `WITH p11c_old_expected(...) AS (VALUES ...), p11c_new_expected(...) AS (VALUES ...)` CTE（绝不使用 PG15 只读事务拒绝的 `CREATE TEMP TABLE`）：
     - 计算库中总行数 `n_total`、与 `p11c_old_expected` 的双向 `EXCEPT ALL`（`old_extra`, `old_missing`）、与 `p11c_new_expected` 的双向 `EXCEPT ALL`（`new_extra`, `new_missing`）；
     - 查询 `public.training_sets.schema_version` 的列默认值 `sv_default`（查 `pg_attrdef` + `pg_attribute`）；
     - 查询 `public.training_sets` 上约束 `ck_training_sets_file_path_relative` 的**存在数 `con_any` 与已验证 CHECK 数 `con_valid`**：
       ```sql
       SELECT count(*) AS con_any,
              count(*) FILTER (WHERE con.contype = 'c' AND con.convalidated = true) AS con_valid
         FROM pg_constraint con
         JOIN pg_class c     ON c.oid = con.conrelid
         JOIN pg_namespace n ON n.oid = c.relnamespace
        WHERE n.nspname = 'public'
          AND c.relname = 'training_sets'
          AND con.conname = 'ck_training_sets_file_path_relative';
       ```
4. **`README.md`（五态分诊恢复协议 + 唯一总控入口说明）**：
   - 因 `0005/forward.sql`（若未运行）、`p11c`（数据迁移）与 `0006/forward.sql`（DDL）分事务提交，若任一步之间断连或失败中断，重跑 `p11c` 会被幂等身份闸拒绝；且 `0005/README.md` 旧规程允许在 `0005` 后立刻运行 HEAD P6b（与 62→63 项不兼容）。为此：
     - 将 `0005/README.md` 的 NAS 迁移流程重定向至 [`docs/runbooks/2026-08-24-qmt-nas-deployment.md`](../../../docs/runbooks/2026-08-24-qmt-nas-deployment.md) 作为**唯一权威操作入口**；
     - 在 `README.md` 中完整展示并引用 `triage.sql` 的全部 SQL（由 `test_migrations.py` 校验 `README.md` 内联 SQL 块与 `triage.sql` 逐字节一致），与 `rehearse.sh` 和部署手册共同**直接消费同一 `triage.sql` 文件**（不再分别维护多份副本）；
     - **权威五态判定与恢复动作表（`S-UNKNOWN` 严厉兜底优先，只有全部条件正相匹配才准写入）**：
       | 状态 | 精确判定条件 | 允许执行动作 | 禁止动作 |
       |---|---|---|---|
       | **S-PRE0005（未脱 `DEFAULT 1`）** | `n_total=3` 且 `old_extra=0` 且 `old_missing=0` 且 `con_any=0` 且 `sv_default = '1'` | **仅执行** `0005/forward.sql`（去掉 `DEFAULT 1`）→ 复跑 `triage.sql` 确认进入 `S0` | ⛔ **严禁对中间 62 项库跑 HEAD 63 项 P6b**；禁止跳 `p11c` |
       | **S0（`0005` 基线，迁移前）** | `n_total=3` 且 `old_extra=0` 且 `old_missing=0` 且 `con_any=0` 且 `sv_default IS NULL` | 执行 `p11c` → 复跑 `triage.sql` 确认进入 `S1` → 执行 `0006/forward.sql` → 复跑 `triage.sql` 确认进入 `S2` → 同步并跑新版 `p6b`（63/63 PASS） | 跳过 `p11c` 直接跑 `0006` |
       | **S1（半迁移：`p11c` 已提交、DDL 未落地）** | `n_total=3` 且 `new_extra=0` 且 `new_missing=0` 且 `con_any=0` 且 `sv_default IS NULL` | **跳过 `p11c`**，直接续跑 `0006/forward.sql` → 复跑 `triage.sql` 确认进入 `S2` → 同步并跑新版 `p6b`（63/63 PASS）（若回退旧镜像，先执行 `p11c-rollback` 再核对 `b9ceb359` 62 项 P6b） | **严禁重跑 `p11c`** |
       | **S2（已完成）** | `n_total=3` 且 `new_extra=0` 且 `new_missing=0` 且 `con_any=1` 且 `con_valid=1` 且 `sv_default IS NULL` | **跳过 `p11c` 与 `0006/forward.sql`**，同步并直接执行新版 `p6b` 校验 `38 列 + 16 约束 + 9 索引 = 63 项` PASS | **严禁重跑 `p11c` 或盲目 `P6-RESET`** |
       | **S-UNKNOWN（异常现场）** | 除上述四个确定态外的任何状态（含 `DEFAULT 1` 却行漂移/已是相对路径/`con_any > 0`、`con_any > 0` 但 `con_valid = 0` 即 `NOT VALID` 或同名非 CHECK、`con_any > 1`、行数 ≠ 3、`stock_name`/`end_datetime`/`content_hash` 等任一列不符） | **立即停机**，只读导出当前表、`pg_constraint` 与列默认值现场供人工排查 | **严禁任何写库或销毁操作** |
   - 每一步提交后必须复跑 `triage.sql` 确认状态准确推进；完整 NAS `rsync` + `diff -q` + 凭据保留与字节核对统一由部署手册管理。
5. **`rehearse.sh`（独立基线提交 + 三库隔离 + 直接执行 `triage.sql` 与精确 SQLSTATE `23514` 断言）**：
   - 固定历史基线提交 `PRE_MIGRATION_SHA="b9ceb359"`（`0005` 状态）与 `PRE_0005_SHA="6760955"`（含 `DEFAULT 1` 的 `0004` 后状态），启动时校验两提交形状（防自证空转）。
   - 支持 `--stage1`（Stage 1 演练）与 `--generate-snapshot`（仅在 Stage 2 从最新 `schema.sql` 新建临时库生成 `business_catalog_fingerprint.txt` 与 P6b 定义快照）。
   - **隔离演练场景**：
     - **`db_pre0005`（正向 `S-PRE0005 → S0 → S1 → S2` 升级演练）**：加载 `PRE_0005_SHA:backend/sql/schema.sql`（含 `DEFAULT 1`）+ 灌入 3 行 v2 绝对路径数据 → 实证分诊返回 **`S-PRE0005`** → 跑 `0005/forward.sql` → 实证分诊返回 **`S0`** → 接跑 `p11c` → **`S1`** → `0006/forward.sql` → **`S2`**。
     - **`db_migrated`（`0005` 迁移 + S1 断点恢复 + 混合生命周期回滚往返 + `p15`）**：
       1. 加载 `PRE_MIGRATION_SHA:backend/sql/schema.sql` → 灌入 3 行 NAS v2 绝对路径数据（**刻意设为混合生命周期态：`unsent` / `reserved`（带 lease 三列） / `sent`（带 lease 三列）**）；
       2. 实证分诊为 **`S0`**；未跑 `p11c` 直接跑 `0006/forward.sql` 必报 SQLSTATE `23514` 与 `ck_training_sets_file_path_relative`；
       3. 跑 `p11c` 成功且混合生命周期 4 列逐字节不变、分诊为 **`S1`**；
       4. **模拟 S1 断点恢复**：重跑 `p11c` 必被 `P11C GATE FAIL` 拒绝且一行未动；从 S1 续跑 `0006/forward.sql` 成功、分诊为 **`S2`**；Stage 2 下验证新版 `p6b`（16 约束 / 63 项 PASS）且混合生命周期 4 列仍完好；
       5. **在运行 `p15` 之前执行完整回滚往返验证**：先验未删约束直接跑 `p11c-rollback` 必拒；按序执行 `0006/rollback.sql` → `p11c-rollback` → 验证分诊回到 **`S0`**、3 行绝对路径、**原有 `unsent`/`reserved`/`sent` 混合生命周期 4 列逐行完好**、且旧版 `0005` P6b（15 约束 / 62 项）PASS；
       6. **重新前向迁移并验证 `p15`**：再执行 `p11c` → `0006/forward.sql` → 验证进入 **`S2`** 与 Stage 2 下新版 `p6b` PASS → 最后运行仓库最新（相对路径版）`p15` 复位脚本，验证全部 3 行干净回到 `unsent` + 租约 3 列全 `NULL`。
     - **`db_probes`（专用于正/负向 `INSERT` 探针）**：独立迁移至 `0006` 终态，验证合法大小写与 **255 字节**相对名 `INSERT` 成功，并对 **12 类非法 `file_path`**（绝对路径、子目录、`..`、`.hidden.zip`、`a..b.zip`、`a\b.zip`、非 `.zip`、`.ZIP`、空串、**256 字符**、非 ASCII、尾部 `\n`）逐条通过单引号 heredoc `DO $$ ... EXCEPTION WHEN check_violation ... END $$;` 断言返回 **SQLSTATE `23514` 且报错含约束名 `ck_training_sets_file_path_relative`**。
     - **四组干净独立 `S-UNKNOWN` 对照库**（分别独立造库，绝不复用已加行/加约束的 `db_probes`）：(a) `NOT VALID` 约束；(b) 同名 `UNIQUE` 约束；(c) `S2` 3 行中 1 行 7 元组漂移；(d) `DEFAULT 1` 存在却行改为相对/漂移行 —— 均经同一 `BEGIN READ ONLY` 分诊查询实证返回 **`S-UNKNOWN`**。
     - **`db_fresh`（全新建库等价性对比）**：加载最新 `backend/sql/schema.sql` → Stage 2 下跑新版 `p6b`（16/63 PASS）、新版 `p11`、新版 `p15` → 验证 `db_fresh` 与 `db_migrated`（重新前向后）的活目录指纹逐字节相等，且与仓库 `business_catalog_fingerprint.txt` 及 `CANONICAL_BUSINESS_CATALOG_SHA256` 三方一致。

#### 3.5.3 P4 重建工具、历史/现行双视图与活 Runbook 同步

##### 显式双视图（历史视图 vs 现行视图，彻底解决 `generate_all_sql()` 冲突）
1. **历史 P4-3 视图（`file_path_mode="container"`）**：
   - `backend/tests/fixtures/p4_3_v2_manifest_tuples.json`（`old` = v1 `/data/training-sets/...`，`new` = v2 `/data/training-sets/...`）与 `docs/runbooks/2026-08-24-qmt-nas-p11b-update-training-sets.sql` 保持原样作为真实历史审计记录。
2. **现行重建视图（`file_path_mode="relative"`）**：
   - 从 P4-3 v2 元组确定性派生：其余 6 列逐字段相等，仅 `file_path` 取 `canonical_file_path(stock_code, start_datetime)`（例如 `000001.SZ_1756656000.zip`）。
3. **API、CLI 投影与校验逻辑同步**：
   - [`backend/rebuild_training_sets.py`](../../../backend/rebuild_training_sets.py)：
     - 新增 `canonical_file_path(stock_code: str, start_datetime: int) -> str` 返回 `validate_relative_file_path(f"{stock_code}_{int(start_datetime)}.zip")`；保留 `CONTAINER_TRAINING_SETS_DIR` / `container_file_path` 供历史夹具与 `p11c` 旧段显式使用；
     - `manifest_row(gts)` 输出 `canonical_file_path(...)`；
     - `assert_seven_tuple_shape(..., file_path_mode: Literal["relative", "container"] = "relative")` 按显式指定的模式校验 `file_path`；
     - 新增 `project_rows_to_relative(rows, *, source_mode: Literal["auto", "container", "relative"] = "auto") -> list[dict]`：先要求全部行均同属同一有效模式（禁止新旧混合），校验历史 `"container"` 行的 `file_path == container_file_path(...)` 后投影为 `canonical_file_path(...)`（其余 6 列逐字段保持不变）；
     - **CLI `main()` 入口处理**：`rebuild_training_sets.py:main()` 在通过 `read_legacy_rows`（历史 v1 P11）或 `read_old_snapshot`（历史 P4-3 `"container"` 或现行 `"relative"` 快照 JSON）读取并严格校验 `old_rows` 后，立即经 `project_rows_to_relative` 将 `old_rows` 投影为现行 `"relative"` 视图再传入 `rebuild_all()`，确保输出清单 JSON 的 `old` 与 `new` 均处于统一的 `"relative"` 口径。
   - [`backend/generate_rebuild_sql.py`](../../../backend/generate_rebuild_sql.py)：
     - `load_rebuild_manifest(..., file_path_mode="relative")`、`render_p11_sql`、`render_p15_sql`、`render_p11b_sql(..., file_path_mode="relative")` 与 `generate_all_sql()` 消费上述统一 `"relative"` 清单（此时 `old_rows` 与 `new_rows` 均为相对文件名，天然满足 P11b `o.file_path = n.file_path` 约束）；
     - `verify_generated_sql(..., file_path_mode="relative")` 支持显式传入 `file_path_mode="container"` 校验历史 `p11b`；
     - 新增 `verify_p11c_sql(sql_text, *, expected_old, expected_new)` 与 `verify_p11c_rollback_sql(sql_text, *, expected_old, expected_new)` AST 校验，分别以 `"container"` 与 `"relative"` 校验新旧两端、单事务 + `LOCK TABLE` + 双向 `EXCEPT ALL` + 生命周期 4 列不变。
   - [`backend/tests/test_rebuild_closure_guards.py`](../../../backend/tests/test_rebuild_closure_guards.py)：
     - `test_live_repo_closure_after_v2_cutover()` 保持 `p4_3_v2_manifest_tuples.json` 不动：用 `"container"` 视图校验历史 `p11b`；经 `project_rows_to_relative(fixture_data["new"])` 派生现行相对 `active_new_rows` 校验活 `p11` 与 `p15`；同时用两端视图校验 `p11c` 与 `p11c-rollback`。
     - 新增真实双 CLI 端到端测试：以**未改动的历史 `"container"` 口径快照**调用 `rebuild_training_sets.main([... --old-snapshot ...])` 产出清单，再喂给 `generate_rebuild_sql.main([... --manifest ...])` 生成并校验三份 SQL（不构造人工相对快照绕过投影步骤）。

##### 活 Runbook 同步（P6 已有卷分流 + P6b 非破坏性分支）
- [`docs/runbooks/2026-08-24-qmt-nas-p11-insert-training-sets.sql`](../../../docs/runbooks/2026-08-24-qmt-nas-p11-insert-training-sets.sql)：3 行 `file_path` 改为规范相对文件名，更新顶部注释说明。
- [`docs/runbooks/2026-08-24-qmt-nas-p15-reset-training-sets.sql`](../../../docs/runbooks/2026-08-24-qmt-nas-p15-reset-training-sets.sql)：3 行 `file_path` 同步改为规范相对文件名。
- [`docs/runbooks/2026-08-24-qmt-nas-deployment.md`](../../../docs/runbooks/2026-08-24-qmt-nas-deployment.md)：
  - **`:235-248` P6 第一步（关键安全修正）**：当检测打印 `VOLUME_EXISTS` 时，**禁止默认跳转破坏性 `P6-RESET`**，改为明确分流：**已有数据卷默认必须转入非破坏性迁移手册**（`0005/README.md` 与 `0006/README.md` 五态只读分诊 `triage.sql`），仅在「显式独立授权销毁重建」场景下才允许走 `P6-RESET`；
  - `:655`、`:687` 烟测 INSERT 的 `file_path` 改为 `'none-a.zip'` / `'none-b.zip'`，`:977` 排障表同步相对路径语义；
  - **`:452-468` P6b 失败分支**：明确区分「全新空卷首次建库（可走 `P6-RESET`）」与「已有数据卷（⛔ **严禁走 `P6-RESET` 销毁**）」——已有数据卷 P6b 失败时，先比对 NAS 上 P6b 快照与仓库副本（`diff -q`）排查快照过期，若快照最新再按失败标签参照 `0005/README.md` 与 `0006/README.md` 走非破坏性迁移恢复；
  - 更新手册中对 P11b 历史定位的说明，并在 Stage 2 将 P6b 预期计数更新为 `38 列 + 16 约束 + 9 索引 = 63 项`。

---

### 3.6 `CONTRACT_VERSION` Bump 影响面、QMT Pilot 影响与两阶段落地纪律

#### 并行隔离与两阶段边界

- **Stage 1（隔离分支立即实施）**：
  - 交付全部运行时代码（`training_set_paths.py`, `routes.py`, `main.py`, `lease_repo.py`, `scheduler_main.py`, `generate_training_sets.py`, `rebuild_training_sets.py`, `generate_rebuild_sql.py`）、Compose 与 `.env.example`、迁移包 `0006`、`p11c` / `p11c-rollback`、活 runbook（不含 `p6b`）、以及全部对应单测/闭合守卫测试。
  - ⛔ **Stage 1 严禁触碰**：`ios/**`、`backend/qmt_pilot_db.py`、`backend/sql/schema.sql`、`docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql`、`backend/tests/fixtures/business_catalog_fingerprint.txt`、`.github/workflows/schema-smoke.yml`、`docs/governance/m01-schema-versioning-contract.md`、`kline_trainer_modules_v1.4.md`、`backend/qmt_fsroot.py`、`docs/runbooks/2026-08-24-qmt-nas-expose.sh`。
  - **诚实声明**：Stage 1 的全绿测试只证明「应用层路径契约、生产者/消费者逻辑、Compose 配置、历史/现行 SQL 生成器及 Stage 1 迁移静态语法」正确；**Stage 1 尚未验证 `schema.sql` / P6b / 活目录指纹 / CI 迁移演练的端到端等价性**，该部分必须由 Stage 2 收口验证。

- **Stage 2（待轨道 D 切片二合入 `main` 后，rebase 最新 `origin/main`，在 Pre-PR Review 前原子收口）**：
  1. **更新 `backend/sql/schema.sql`**：在 `training_sets` 表定义中新增 `CONSTRAINT ck_training_sets_file_path_relative CHECK (...)` 与 `COMMENT ON COLUMN training_sets.file_path ...`（与 `0006/forward.sql` 逐字一致）。
  2. **按先定稿再生成次序更新三方快照与 P6b**：
     - 本地运行 `0006/rehearse.sh --generate-snapshot`（从定稿后的 `schema.sql` 在全新 `postgres:15.12` 中导出活目录指纹与 P6b 定义）；
     - 同步更新 `docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql`（38 列 + **16 约束** + 9 索引 = **63 项** + 新 `schema.sql md5`）、`docs/runbooks/2026-08-24-qmt-nas-deployment.md` P6b 计数说明、`backend/tests/fixtures/business_catalog_fingerprint.txt`、`backend/qmt_pilot_db.py` 的 `CANONICAL_SCHEMA_SHA256` 与 `CANONICAL_BUSINESS_CATALOG_SHA256`；
     - 在 `db_fresh` / `db_migrated` / `db_probes` 三库独立状态下跑通完整 `0006/rehearse.sh`。
  3. **强化 `.github/workflows/schema-smoke.yml` 为 Stage 2 CI 门（含触发路径补齐）**：
     - 在 `on.pull_request.paths` 补齐所有被 CI 门消费的 runbook SQL 路径：`docs/runbooks/2026-08-24-qmt-nas-p6b-schema-shape-check.sql`、`docs/runbooks/2026-12-02-qmt-nas-p11c-relativize-file-path.sql`、`docs/runbooks/2026-12-02-qmt-nas-p11c-rollback-file-path.sql`、`docs/runbooks/2026-08-24-qmt-nas-p11-insert-training-sets.sql`、`docs/runbooks/2026-08-24-qmt-nas-p15-reset-training-sets.sql`（连同已有 `backend/sql/**`），确保后续只改这些 SQL 的 PR 不会绕过 `schema-smoke`；
     - 将已有负向用例 `:73, :76, :79, :82` 中的 `'f'` 改为 `'f.zip'`（防止先撞 `file_path` CHECK 假绿），正向用例 `:85` 改为 `'f.zip'`；
     - **精确校验 SQLSTATE + 约束名（不再用粗糙 `! psql`）**：使用 `psql -v ON_ERROR_STOP=1` 执行 `DO $$ ... EXCEPTION WHEN check_violation THEN GET STACKED DIAGNOSTICS ... END $$;` 精确断言返回 SQLSTATE `23514` 且 `CONSTRAINT_NAME` 命中对应预期约束（覆盖 `ck_content_hash_crc32_lowercase`、`ck_lease_state_invariant`、`ck_training_sets_file_path_relative` 正/负多用例；并因 PostgreSQL 按约束名字母序先于 `ck_status_enum` 触发 `ck_lease_state_invariant`，在真表保留 `status='bogus'` 集成拒绝断言的同时，在回滚事务内的临时副本表 `CREATE TEMP TABLE ts_status_enum_probe (LIKE public.training_sets INCLUDING CONSTRAINTS INCLUDING DEFAULTS)` 删去 `ck_lease_state_invariant` 后单独隔离断言 `ck_status_enum`）；
     - 新增 **CI 迁移演练 job/step**（`actions/checkout` 带 `fetch-depth: 0`）：利用工作流既有的 `postgres:15` 服务容器，重放 `git show b9ceb359:backend/sql/schema.sql` → 灌入 3 行旧路径测试数据 → `p11c` → `0006/forward.sql` → `p6b` 等价校验 + `0006/rollback.sql` → `p11c-rollback`。
  4. **执行 A 类 `CONTRACT_VERSION` Bump（并记录 QMT Pilot 兼容性影响）**：
     - 取 `origin/main` 当前顶层版本顺延 +1（预期为 `"1.16"` → `"1.17"`，以 rebase 后实值为准）与 PG sub-version `0005_schema_version_fail_closed` → `0006_training_sets_relative_file_path`，同步 `qmt_pilot_db.py`、`m01`、及 Swift 侧（`Models.swift`、`ModelsTests.swift`、`RenderStateBuilderTests.swift`、`M01MatrixSyncGuardTests.swift`），并用 `git grep` 全仓扫描确认无遗漏；
     - **QMT Pilot 数据库兼容性影响记录**：按 `m01` 先例明确记录 —— 更新 `CANONICAL_SCHEMA_SHA256` 与 bump `CONTRACT_VERSION` 后，此前版本创建的既有 QMT pilot 数据库会在 [`backend/qmt_pilot_db.py:2271-2277`](../../../backend/qmt_pilot_db.py#L2271-L2277) 闸 1 因 schema SHA 与 `contract_version` 均不匹配而 fail-closed 拒绝复用（`schema_fingerprint_mismatch`）；恢复需另行经授权执行 `--reset` 重建，**本 PR 严禁擅自重置任何 pilot 库状态**。

---

## §4 风险、边界条件与故障模式

| 风险 / 故障模式 | 防护机制 |
|---|---|
| **非 ASCII 股票代码写盘后才失败（孤儿 zip）** | `generate_one_training_set` 入口 + `assemble_from_windows._validate_zip_target_name` 双重前置校验，均先于任何写盘把非法码转为 `GenerateSkipException`；`_register_training_set` 保留最终兜底。 |
| **宿主目录缺失导致 Compose 假绿** | 长格式只读 bind + `create_host_path: false` 让缺失的 `TRAINING_SETS_HOST_DIR` 直接阻止容器启动，绝不自动建空目录。 |
| **终端 `404` 与运行期故障混淆** | `InvalidTrainingSetPathError`/`TrainingSetPathEscapeError`/`NotRegularTrainingSetFileError`/叶子 `FileNotFoundError` 映射 `404 {"error":"not_found"}`；`TrainingSetRootError`（根目录缺失/被符号链接替换/非目录/非法路径/容器视角根目录 `(st_dev, st_ino)` 卸载或失配）、未配置根目录 `training_sets_dir is None` 或 `EIO`/`EACCES` 等运行期 `OSError` 统一在 `download_training_set` 内记录日志并返回脱敏 `500 {"error":"internal_error"}`，避免客户端将健康训练组永久标记为 terminal 缺失。 |
| **宿主机替换 `TRAINING_SETS_HOST_DIR` 目录本身** | Docker 目录 bind mount 会让运行中的容器继续锚定旧宿主 inode（容器视角 `(st_dev, st_ino)` 不变），而宿主机 B2 写入新目录时容器 API 看不到新文件并可能返 `404`；因此**严禁在不停写者、不重建容器的情况下直接替换宿主机绑定目录**，更换/重建宿主目录必须先停全部写者、执行 `docker compose up -d --force-recreate api` 重建绑定并复验 `/health` 与下载链路。 |
| **NAS 迁移两步之间中断（`p11c` 已提交但 `0006` 未跑）** | `0006/README.md` 与 `0006/triage.sql` 提供权威五态（`S-PRE0005`/`S0`/`S1`/`S2`/`S-UNKNOWN`）完整七元组 + `public.training_sets` 已验证约束分诊表与对称回滚 `p11c-rollback`，§5.2 严格按分诊表分流，严禁无条件重跑或 `P6-RESET`。 |
| **已有数据卷被 P6/P6b 误导走 `P6-RESET`** | 部署手册 P6（`:235-248`）在 `VOLUME_EXISTS` 处即路由至非破坏性迁移手册，P6b（`:452-468`）区分空卷与已有卷，把 `P6-RESET` 严格保留给独立授权的销毁重建。 |
| **CI 负向 CHECK 用例退化假绿** | `schema-smoke.yml` 与 `0006/rehearse.sh` 统一断言精确 `SQLSTATE = '23514'` 与 `CONSTRAINT_NAME`，并改用独立 `db_probes` 库避免污染 `p15` 3 行净库演练。 |
| **跨 lifespan 状态污染** | `app/main.py` 最内层 `finally` 同步复位 `_default_repo` 与 `_default_training_sets_dir`。 |

---

## §5 验收判据与测试矩阵

> **阶段边界说明（W3 Spec Review vs Implementation / Pre-PR）**：本章节定义的是实施与 Pre-PR 阶段必须交付的验证证据。其中 Stage 1 测试在 Stage 1 开发完成时运行验证；Stage 2 CI 与本地 Docker 演练日志在 Stage 2 rebase 收口后、提交 L3 Pre-PR Review 时一并交付。

### 5.1 自动化测试与本地端到端演练矩阵

1. **路径境界单测（`backend/tests/test_training_set_paths.py`）**：
   - 合法/非法 `file_path` 词法矩阵（含 `\n`、`\x00`、`..`、`.hidden.zip`、非 ASCII 数字、绝对路径、子目录、反斜杠、255 vs 256 字节）；
   - 根目录（抛出 `TrainingSetRootAccessError`）与叶子（抛出 `TrainingSetPathEscapeError`）的符号链接逃逸、`ENOTDIR`、FIFO 非阻塞拒绝、目录/socket 伪装文件；
   - `os.stat` 探针失败时保留原 `open_exc`、关闭失败通过 `add_note` 不顶替主异常；
   - 单一 FD 所有权清理优先级：`open(..., closefd=False)` 构造失败、读异常 + `fh.close()` 异常 + `os.close(fd)` 异常三重叠加下主异常不被顶替且绝无 double-close。
2. **API 路由与 Lifespan 测试（`backend/tests/test_routes.py`、`backend/tests/test_scheduler.py`）**：
   - 合法相对 `file_path` 下载返回 `200`、`application/zip` 与正确 `Content-MD5`；
   - 叶子缺失、`../`、绝对路径、叶子符号链接、叶子目录、叶子 FIFO 一律 fail-closed `404 {"error":"not_found"}` 且响应体不泄露服务端路径；
   - **根目录异常与叶子异常独立分测**：启动后容器视角可见的 `TRAINING_SETS_DIR` 被删除、某段分量被替换为符号链接、被替换为普通文件、或容器命名空间内根目录被 `rename` + 原地建空目录替代（模拟挂载点失效暴露底层空目录）→ 返回 `500` 且响应体精确等于 `{"error": "internal_error"}`（绝不返回 terminal `404`、绝不泄露服务端路径）；模拟运行期 `OSError(EIO)` 与未配置 `training_sets_dir is None` → 同样返回 `500` 且响应体精确等于 `{"error": "internal_error"}`（注：宿主机侧目录 bind source 重建由操作规程先停写者并 `--force-recreate api` 覆盖）；
   - `DATABASE_URL` 存在而 `TRAINING_SETS_DIR` 缺失、相对、不存在或含符号链接时 lifespan 启动失败；正常/异常退出均复位 `_default_training_sets_dir`。
3. **生产者与退役 Backfill 测试（`backend/tests/test_b2_reconnect_integration.py`、`backend/tests/test_generate_training_sets.py`）**：
   - 非 ASCII 股票代码在写盘前即被 `GenerateSkipException` 拒绝且不产生孤儿 zip；
   - `_register_training_set` 写入规范相对文件名，`gts.path` 落于 `output_dir / file_path` 且 CRC32 匹配；
   - `generate_batch(..., output_dir_fd=...)` 端到端 fd 透传与相对 `file_path` 登记不变；
   - 调用 `backfill_content_hash` 立即抛出退役 `RuntimeError`；裸调 `main(["--backfill"])`（不传 `--output`/`--dsn`）及带参数调用均返回退出码 `2` 并输出退役诊断且不碰 DB/磁盘。
4. **配置、Compose 本地生产者到容器端到端演练、契约与闭合守卫**：
   - `test_env_example_coverage.py`（`TRAINING_SETS_DIR` 归类 `ENV_FILE_KEYS`）、`test_compose_deployment.py`（长格式 bind + `create_host_path: false` + `TRAINING_SETS_DIR == /data/training-sets`）、`test_openapi.py`；
   - `test_generate_rebuild_sql.py`、`test_rebuild_training_sets.py`、`test_rebuild_closure_guards.py`（含历史/现行双视图、`p11c` 与 `p11c-rollback` AST 校验、以及**真实 `rebuild_training_sets.main([... --old-snapshot <未改动历史container快照> ...])` → `generate_rebuild_sql.main([... --manifest ...])` 双 CLI 端到端链路测试**）；
   - **本地 Docker Compose 生产者到容器 API 端到端演练**：
     1. 负向验证：将 `TRAINING_SETS_HOST_DIR` 指向不存在目录时，`docker compose up` 因 `create_host_path: false` 失败拒绝启动；
     2. 正向验证：用与 Compose `TRAINING_SETS_HOST_DIR` 相同的宿主目录作为 B2 `--output` 生成训练组并写入本地 PG 容器，起 Compose `api` 容器，确认 `/health` 报 `"asyncpg"`，对真实入库行调用 `/training-sets/meta` → `/training-set/{id}/download` → `/training-set/{id}/confirm` 全链路成功且下载字节 CRC32 与 `Content-MD5` 逐一匹配。
5. **Migration 与 Schema 验证（Stage 2 收口必交）**：
   - 本地 Docker `postgres:15.12` 实跑 `0006/rehearse.sh`（覆盖 `db_migrated` 含 S1 断点恢复、混合生命周期快照上回滚往返、重前向 + `p15`、`db_probes` 精确 `23514` + `ck_training_sets_file_path_relative`、`db_fresh` 三方指纹对齐）；
   - `.github/workflows/schema-smoke.yml`、`test_migrations.py`、`test_schema.py`、`test_qmt_pilot_db.py` 及 Swift `swift test` 全通过。

### 5.2 NAS 上线与解封条件（PR 合入且轨道 D 切片二落地后人工确认执行）

本 PR（Stage 1 + Stage 2）合入 `main`，且在满足以下全部前置门控与人工验收步骤后，方可正式解除「`scheduler` 与生成器 CLI 禁用」约束：

1. **停机静默、凭据零暴露与已有卷/全新卷/半成品新卷严格分流（严格遵循部署手册总控规程与 §3.5.2 权威表）**：
   - **先同步不碰 `.env` 的 P4 文件并钉死 NAS 目标，再严谨判定卷状态**：
     - 先完成 P4 同步 HEAD 文件（含 `docker-compose.yml`、`schema.sql`、新版 `p6b`、`p11`、`p15`、`0005`、`p11c`/`p11c-rollback`、`0006/{forward,rollback,triage}.sql`，P4 从不写入 `.env`）；
     - 再经 `ssh $NAS` 完成 P3 目录身份门（`grep -qx kline-trainer-deploy $DIR/.kline-trainer-deploy`）、NAS 本机 `docker info` 与 **`grep -qx 'name: kline-trainer' "$DIR/docker-compose.yml"`**（不依赖 `.env` 即钉死项目名与目标主机，避免在无 `.env` 新卷上调 `docker compose config` 因 `:?` 失败）；
     - 随后在 NAS 上运行 `docker volume ls --format '{{.Name}}'`（要求退出码为 `0` 才可分类）：
     - **全新空卷（`VOLUME_ABSENT`，且列出命令退出码为 `0`）**：在 P5 写 `$DIR/.env` 的单行命令内加入 **`set -C`（noclobber）与 `test ! -e "$DIR/.env"`** 双重锁死，且由操作者“你”执行（口令永不回显屏幕或进入模型上下文）。若发现 **`$DIR/.env` 已存在却判 `VOLUME_ABSENT`**，立即停机按只读排查流程核查是否连错 NAS/Docker context 或误检卷名；仅当确认属无历史数据的空环境且经人工显式确认后，方可将旧 `.env` 归档移走后再跑 P5 → 按 P6 加载 HEAD `schema.sql` 建库 → **直接执行新版 `p6b` 校验 `38 列 + 16 约束 + 9 索引 = 63 项` 全 PASS** → 按 **P7** 拷贝并校验 3 个 v2 ZIP CRC32（不经过 `0006/triage.sql` 五态分诊，留待 P11 插入后做 3 行下载烟测）；
     - **已确认无生产数据的半成品新卷（仅当此前全新建库在 P6 建卷之后、P11 插入真 3 行之前中断，且操作者明确确认该卷无任何历史生产数据时）**：
       1. 保留既有 `$DIR/.env`（⛔ **严禁重跑 P5 覆写密码**），起 `db` 后按下方与已有生产卷**同一套 `api` Compose 网络 `db:5432` + 零暴露正/反双向口令认证校验**证明口令有效（绝不削弱生产库 `0006/triage.sql` 的 `S-UNKNOWN` 兜底）；
       2. 只读核查库内状态与宿主机 ZIP 产物并精确分流，其余任何状态一律判为 **`S-UNKNOWN` 立即停机**：
          - **F1（空库未灌 schema 或 P6b 失败且 `training_sets` 不存在或 0 条业务行）**：加载 HEAD `schema.sql` 并校验新版 `p6b` 63/63 PASS → 执行 **P7** 复制并核对 3 个 v2 ZIP CRC32 → 从 P8 续跑；
          - **F2（新版 `p6b` 63/63 PASS 且 `training_sets` 精确 `0` 行）**：先核实 `$DIR/training-sets/` 已存在全部 3 个 v2 ZIP 且逐一通过 `deployment.md:572-581` CRC32 指纹校验（若任一缺失或未过检，须先完成 **P7**）→ 再从 P8（含启动前脱敏回环端口检查与 `/health`）→ P9 → P10 → P11 → P11 后 3 行下载烟测续跑；
          - **F3（新版 `p6b` 63/63 PASS 且 `training_sets` 仅含 P9 烟测行 `'none-a.zip'`/`'none-b.zip'` 且 `0` 条真实业务行）**：先核实 P7 3 个 v2 ZIP 与 CRC32 完好，并**先完成 P8 脱敏回环端口门控与 `/health == {"status":"ok","repository":"asyncpg"}`** 确认 `api` 正常且仅绑回环；随后仅当操作者持有此前已完整通过 **P9 B.1–B.4**（`deployment.md:684-715`）的明确记录时，才在 `P10` 清理归零后直接进 P11 → P11 后 3 行下载烟测；否则 `P10` 归零后必须重跑 **P9 → P10 → P11 → P11 后 3 行下载烟测**；
     - **已有生产卷（`VOLUME_EXISTS`）**：
       1. ⛔ **严禁执行 P5 生成新密码覆写 `.env`**（会致 PG 认证失败），必须保留并校验既有 `$DIR/.env`（`sed 's/=.*/=<hidden>/' .env`），随后执行**零密码回显的正/反双向口令认证校验**（对齐 `deployment.md:215` 安全规则：要么由“你”在 NAS 执行，要么通过单条 `ssh $NAS` 命令在 NAS 本机远端 `python3` 内存解析 `docker compose config --format json`，提取 `services.api.environment.DATABASE_URL` 拆出用户/库名/端口/`db:5432` 目标并在子进程 env 中仅以 **`PGPASSWORD`** 或临时 stdin/`PGPASSFILE` 传给同 Compose 网络一次性 `psql` 客户端——**严禁向 stdout/stderr 打印完整 Compose JSON、口令或 `DATABASE_URL`，严禁把口令或 DSN 放进命令行参数**；正例断言退出码 `0` 且输出 `1`，错口令反例断言报 PostgreSQL `password authentication failed` 后仅打印脱敏哨兵 **`AUTH_POS_OK` / `AUTH_NEG_OK`**）；
       2. 确保 P4 已将 `0005`、`p11c` / `p11c-rollback`、`0006/{forward,rollback,triage}.sql` 与更新后的 `p6b`/`p11`/`p15` `rsync` 并 `diff -q`/SHA-256 逐字节核对到 `$DIR/sql/`；
       3. 确认 `api`、`scheduler`、生成器 CLI 全部停止且 `tailscale serve status` 输出 `No serve config`；
       4. 直接执行唯一权威产物 [`0006/triage.sql`](../../../backend/sql/migrations/0006_training_sets_relative_file_path/triage.sql)（`BEGIN READ ONLY` `VALUES` CTE + 完整七元组双向 `EXCEPT ALL` + `sv_default` + `public.training_sets` `con_any`/`con_valid`，`S-UNKNOWN` 优先兜底）：
          - **`S-UNKNOWN`**：**立即停机**，禁止任何写库或销毁操作（优先于其他任何判定，含 `DEFAULT 1` 却行异常情形）；
          - **`S-PRE0005`**：仅执行 `0005/forward.sql`（⛔ 禁止对中间 62 项库跑新版 63 项 `p6b`）→ 复跑 `0006/triage.sql` 确认进入 `S0`；
          - **`S0`**：按 `0006/README.md` 执行 `p11c` → 复跑 `0006/triage.sql` 确认进入 `S1` → 执行 `0006/forward.sql` → 复跑 `0006/triage.sql` 确认进入 `S2`；
          - **`S1`**：**跳过 `p11c`**，直接续跑 `0006/forward.sql` → 复跑 `0006/triage.sql` 确认进入 `S2`；
          - **`S2`**：**跳过 `p11c` 与 `0006/forward.sql`**，直接进 P6b 复核；
       5. **已有卷仅在进入 `S2` 终态后**，核对新版 `p6b` 与 `schema.sql`，执行新版 `p6b` 硬门验证 `38 列 + 16 约束 + 9 索引 = 63 项` 全 PASS。
2. **重启 `api` 前的切片二前置门与入口隔离检查（对齐 `2026-09-01` spec `:427-429`）**：
   - ⛔ **仅当「轨道 D 切片二已部署」且「共用 fixture 端到端测试已通过」两者同时满足时，才允许启回 `api`**（只要切片二尚未部署**或**共用 fixture 端到端测试尚未通过，即使数据库已完成 `p11c` + `0006` 迁移，也必须继续保持 `api` 停止）；
   - 待上述两个条件同时满足、准备启动 `api` 前，必须逐项确认**对外入口完全关闭且渲染配置严格受限**：
     1. 检查 `tailscale serve status` 输出 **`No serve config`**；
     2. 在执行 `docker compose up -d api` **之前**，通过 NAS 本机单条受控命令管道执行（与 `up` 完全一致的 Compose 调用与受控环境，剥离外泄 `API_BIND_HOST`/`DB_BIND_HOST`/`DATABASE_URL`/`TRAINING_SETS_HOST_DIR`）`docker compose config --format json | python3 -c ...`：在远端内存中直接硬断言渲染结果中的 `services.api.ports` **有且仅有一条绑定**（`host_ip == "127.0.0.1"`、`published == "8010"`/`8010`、`target == 8000`），且**严禁打印完整 JSON、口令或 `DATABASE_URL`**，仅输出 **`PORTS_OK`**（或指派“你”本地核验），任一偏离立即拒绝执行 `up`；并在 `up` 之后保留 `docker compose ps` 检查作为纵深复核；
     3. 确认 `TRAINING_SETS_HOST_DIR`（及其渲染挂载源）指向真实已存在且权限受控的宿主目录（与宿主机 B2 CLI `--output` 及未来 `scheduler` `TRAINING_SETS_DIR` 严格同一路径）。
3. **回环只读 3 行产物烟测（严格按已有卷 vs 全新卷分流，禁止零下载空过）**：
   - 启动 `api` 后首先验证 `curl http://127.0.0.1:8010/health` 返回 `{"status": "ok", "repository": "asyncpg"}`；
   - **三行只读下载烟测定义（仅在真实 3 行均存在于 `training_sets` 时执行，且不修改租约状态）**：
     1. 烟测前只读快照全部 8 列：`SELECT id, stock_code, file_path, content_hash, status, lease_id, lease_expires_at, reserved_at FROM training_sets ORDER BY id;`（必须恰好返回 3 行）；
     2. 对每一行 `id` 调用只读 `GET http://127.0.0.1:8010/training-set/{id}/download`，校验 HTTP `200`、`Content-Type: application/zip`、`Content-MD5` 及下载字节 CRC32 与数据库 `content_hash` 完全一致；
     3. 烟测后再次执行同一条 8 列查询并与烟测前快照比对，要求前后 `id` 集合完全一致且全部 8 列逐字段相等，任一差异即中止；
   - **路径分流**：
     - **已有生产卷**：在 P8 原地执行上述三行只读下载烟测，然后**跳过 P9 / P10 / P11**（P9 写烟测会消耗真库存，P11 仅限空表）；
     - **全新空卷**：P8 此刻库内 0 行（仅测 `/health`）；按序完成 **P9（写烟测）→ P10（清烟测行）→ P11（插入 3 行真数据）** 后，**紧接在 P11 之后强制执行上述同一套三行只读下载烟测**。
4. **严格串联的 `P11b` / `P12` / `P14` / `P15` / `P16` 真机验收与最终解封**：
   - **每次打开或重新打开 `P12` 对外端点之前**：
     1. 必须**当场重新执行 `## P11b`（`tailscale status --json` peer 检查并确认 `GATE PASS`）**；
     2. 必须查实表中总行数与当前可租约行数**均精确等于 `3`**：
        ```sql
        SELECT count(*) AS total_rows,
               count(*) FILTER (
                 WHERE status = 'unsent'
                    OR (status = 'reserved' AND lease_expires_at <= NOW())
               ) AS reservable_rows
          FROM training_sets;
        ```
        要求 **`total_rows = 3 AND reservable_rows = 3`**：若 `total_rows <> 3`（例如多出第 4 行即使已为 `sent`，仍会破坏 P14 G3 与 P15 三行契约），必须**立即停机排查**；若 `total_rows = 3` 且 `reservable_rows < 3`（旧验收遗留 `sent` 或未过期 `reserved` 行），必须在对外入口关闭状态下停下，完成经授权的 **`P15` 复位 + 手机删 App 重装**后再复核 `total_rows = 3 AND reservable_rows = 3`；
     3. 任何重试重开（含 `P15`、`P16` 以及 `deployment.md:821` `WATCHDOG_OWNERSHIP_LOST`/`RENEW_FAILED` 同步关闭后的重新开放）均必须严格串联执行 **`P16 close` → `P15` 复位 + 手机删 App 重装（缺一作废 G2/G4）→ 复查 `total_rows = 3 AND reservable_rows = 3` → 当场重跑 `P11b` → `P12 open`**（不允许跳过 `P15`/手机重装或 `P11b` 直接重跑 `open`）；
   - ⛔ **在整个 exact-3-row `P14` / `P15` 真机验收窗口完全收官并执行 `P16 close` 之前，必须始终保持 B2 生成器 CLI 与 B4 `scheduler` 停止**（防止提前产出第 4+ 行导致 `P14 G3` 或 strict-3-row `P15` 失败）；
   - **仅当**：① 上述迁移/P6b/三行只读烟测全通过、② `P14` 真机验收已通过且 `P16 close` 已确认关闭（后续不再执行 exact-3-row `P15` 复位）后，方可使用同一 `TRAINING_SETS_HOST_DIR` 正式解封运行宿主机 `generate_training_sets.py` 或按需启动 `app.scheduler_main`。

---

## §6 独立评审记录

```text
Review: docs/superpowers/specs/2026-12-02-trainingset-relative-file-path-design.md (W3 Spec Review, working tree on feat/trainingset-relative-file-path off b9ceb359)
Tier: L3
Reviewer requested: omp / openai-codex / gpt-6.2-sol / high
Runtime observed: provider=openai-codex, model=gpt-6.2-sol, stopReason=stop, exit=0, read-only tools only (read/grep/glob); server-side effort metadata not independently observable
Reason: Path traversal/symlink security boundary, live NAS 3-row data migration (p11c/p11c-rollback), DDL migration 0006, and A-class CONTRACT_VERSION bump
Outcome: PASS
Rounds: 5 / 5 / 6
Failed invocations: 0
Fallback / escalation: none (no stagnation; penultimate-round escalation assessed and not justified for single localized wording fix)
Budget extensions: Round 4 authorized for 3 Round 3 blockers + 1 minor (reused codex_sol_high); Round 5 authorized for 1 remaining §5.2 8-column equality wording blocker (reused codex_sol_high)
Unresolved blockers: none
```

### 评审收敛摘要（R1 → R5）

- **Round 1（`CHANGES_REQUIRED`，8 Major + 1 Minor）**：补充 P4 历史/现行双视图与 `generate_all_sql()` 口径分离、NAS 迁移断点恢复与对称回滚 `p11c-rollback`、写盘前 ASCII 校验、Compose 长格式 `create_host_path: false`、诚实文件系统威胁模型与 `404`/`500` 错误边界、正式退役 `backfill_content_hash`/`--backfill`、独立 `PRE_MIGRATION_SHA` 三库演练与 CI `23514` 精确约束断言、只读 NAS 烟测及 QMT Pilot 兼容性影响说明。
- **Round 2（`CHANGES_REQUIRED`，7 Major + 2 Minor）**：新增 `project_rows_to_relative()` 与双 CLI 端到端投影流程、分离 `TrainingSetRootError` (`500`) 与 `TrainingSetLeafError`/叶子 `FileNotFoundError` (`404`)、改用 `open(..., closefd=False)` 单一 FD 所有权、统一完整七元组 + `public.training_sets` 已验证约束分诊表、修正部署手册 P6 `VOLUME_EXISTS` 分流、调整回滚演练先于 `p15`、明确切片二与入口关闭门控、前置裸 `--backfill` 拒绝及补齐 `schema-smoke.yml` `paths` 触发覆盖。
- **Round 3（`CHANGES_REQUIRED`，3 Major + 1 Minor）**：分诊查询拆出 `con_any` 与 `con_valid` 防 `NOT VALID` 误判、修正启回 `api` 双条件与门逻辑、烟测前后快照覆盖全部 8 列、将未配置 `training_sets_dir` 移入端点统一返回脱敏 `500 {"error": "internal_error"}`。
- **Round 4（`CHANGES_REQUIRED`，1 Major）**：补齐 §5.2 烟测后全部 8 列及 `id` 集合逐字段一致断言。
- **Round 5（`PASS`）**：确认 §5.2 已完整闭合，无未解决阻塞项。

### Plan Review 期间的 Spec 同步加固记录

- 在 W3 Plan Review（R1–R8，现行治理同步至 **Review Routing V1.8.1**）期间，针对实施与上线安全边界对本 Spec §3.1.3（`stat_root_identity` 纳入 `try` 清理块）、§3.5.2（`0006/triage.sql` 五件套唯一只读分诊产物）、§3.6（`ck_status_enum` `INCLUDING CONSTRAINTS INCLUDING DEFAULTS` 隔离探针）、§4 / §5.1.2（容器视角 `(st_dev, st_ino)` 卸载与宿主绑定目录重建分离）以及 §5.2（P4 先行、P5-pre 目录/项目/卷名锁死、`.env` `set -C` 防覆写、半成品新卷 `F1`/`F2`/`F3` + P7/P9/P8 门控、零口令/DSN/JSON 回显远端内存解析校验、P8 启动前脱敏回环绑定校验、以及 `P12`/看门狗重试 `total_rows = 3 AND reservable_rows = 3` 与强制 `P15` + 手机重装）所作的全部同步修订，已随 [实施计划](../plans/2026-12-02-trainingset-relative-file-path.md) 一并于 **Round 8** 经 `agy_opus_55_high`（`--agent ro-reviewer` / `claude-opus-5-5-high`）独立复核 **`PASS`**（参见该计划末尾完整第 8 轮评审记录与待实施期间顺手处理的非阻塞 Minor B 提示：`F1` 加载 `CREATE TABLE IF NOT EXISTS schema.sql` 仅覆盖缺失表场景，旧结构错表走授权 `P6-RESET`）。
