# 轨道 C · C1：训练包 v3（`1m` 原子底座 + 9 周期 + `PRAGMA user_version = 3`）设计规范

> 日期：2026-12-05 · 分支：`feat/trainingset-v3-1m-9periods` · 基准：`origin/main@94bcc643`
> 工作流层级：**W3**（`Workflow Routing V1.0.0`：契约对齐 → 规范评审 → 计划评审 → TDD 实施 → 全量/真实 Pilot 验证 → Pre-PR 评审）
> 交付对象：本仓后端（C1 实施）+ **下游轨道 A `A3（v3-iOS）` 跨端数据契约权威输入**

---

## 1. 背景、目标与并行隔离边界

### 1.1 背景与现状

QMT 数据采集与 Pilot 出货链路（P1–P3，PR #255 / #257）已在 SQLite Staging 中真实采集并封装 A 股前复权 `1m`（日均 241 根原始 bar）与 `daily` 日 K 线原始 CSV。然而下游训练包生成层（[`backend/generate_training_sets.py`](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/轨道C/backend/generate_training_sets.py) / [`backend/qmt_ingest.py`](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/轨道C/backend/qmt_ingest.py) / [`backend/qmt_resample.py`](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/轨道C/backend/qmt_resample.py)）当前将最小周期锁死在 `MIN_PERIOD = "3m"`、产出 `SCHEMA_VERSION = 2`，仅包含 6 个周期（`monthly / weekly / daily / 60m / 15m / 3m`），导致：

1. 无法支撑训练视图上的 `1m` 与 `5m`、`30m` 切换与精确盘中对齐；
2. `end_global_index` 建于 `3m` 轴上，无法兼容不能被 `3` 整除的 `5m` 收盘时间戳对齐（例如 `09:35`、`14:55`）。

### 1.2 核心目标（C1 交付物）

1. **9 周期训练包 + `1m` 原子轴**：扩展输出周期至 `monthly / weekly / daily / 60m / 30m / 15m / 5m / 3m / 1m`，以 `MIN_PERIOD = "1m"`（240 根/日）作为唯一分配 `global_index` 的原子时间轴，全部 9 周期按 `Asia/Shanghai` 周期结束时刻对齐 `1m` 轴的 `end_global_index`。
2. **严格 fail-closed 升级至 `schema_version = 3`（`PRAGMA user_version = 3`）**：升级生成器、离线/在线校验器（`training_set_validate.py`）及 Publish Bundle 链路（`publish_manifest.py` / `publish_export.py` / `publish_import.py` / `publish_import_stage.py` / `publish_reconcile.py` / `qmt_pilot_audit.py`），严格拒绝 `user_version != 3`（含历史 v1/v2 包）及周期/索引语义违规产物。
3. **跨端契约交付物**：交付本规范 §2 作为轨道 A `A3（v3-iOS）` 的无歧义数据源规范，并新增 v3 跨端静态契约 fixture `999003.SZ_1774972800.zip`（同时完整保留既有 v2 fixture `999002.SZ_1774972800.zip` 以确保 iOS CI 在 `A3` 落地前持续全绿）。
4. **隔离 Pilot 100 股实测**：复用 `/Users/maziming/qmt_pilot_real_20261205/staging` 真实 `1m` 原料，在隔离本地 Pilot PostgreSQL 与本地输出目录重跑 **100 股 v3 试点**与 `publish_export` 打包，实测并报告单包 `.db`/`.zip` 体积均值/最大值（核验默认 `64 MiB` 上限）、bundle 总体积（对比 `2 GiB` 上限）及导出耗时。

### 1.3 并行隔离禁区与显式非目标（Non-Goals）

| 禁区 / 边界 | 硬性约束 |
|---|---|
| `ios/**` | **零修改**（轨道 A `A1` 与轨道 B `B1` 正在并行推进纯 iOS 任务）。 |
| `CONTRACT_VERSION` | **保持 `"1.18"` 不变**（[`backend/qmt_pilot_db.py`](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/轨道C/backend/qmt_pilot_db.py)、`ios/.../Models.swift`、`m01` 三方同步守卫维持 `"1.18"`）。待本 PR 合并后由轨道 A `A3（v3-iOS）` 同步升级 Swift reader 并将双端 `CONTRACT_VERSION` 统一切至 `"1.19"`。 |
| 旧跨端 fixture | **保持 [`tests/contract-fixtures/training-set/999002.SZ_1774972800.zip`](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/轨道C/tests/contract-fixtures/training-set/999002.SZ_1774972800.zip) 逐字节不动**（当前由 `ios/.../CrossEndContractFixtureIntegrationTests.swift` 直接消费）。 |
| 生产 NAS | **零写入**，严禁往飞牛 NAS 生产 PostgreSQL 或生产训练组目录灌入或覆盖数据；100 股 v3 试点仅落盘至隔离本地目录与本地 Pilot PG。 |
| 在线后端 / PG DDL | **零修改 [`backend/app/*.py`](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/轨道C/backend/app/routes.py) 与 [`backend/sql/schema.sql`](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/轨道C/backend/sql/schema.sql)**。`public.klines.period` 为无 enum CHECK 约束的 `VARCHAR(10) NOT NULL`，`public.training_sets.schema_version` 为无默认值的 `INTEGER NOT NULL`，`CANONICAL_BUSINESS_CATALOG_SHA256` 保持不变。 |

---

## 2. 训练包 v3 `.sqlite` 数据契约（`A3 (v3-iOS)` 规范性接口）

本节定义训练包 `.zip` 及其内置 `.db` SQLite 文件的全部结构、字段、时间戳、重采样与索引语义，作为下游 `A3（v3-iOS）` 升级 Swift `Period`、`TrainingSetPeriodSemantics`、`DownloadAcceptanceRunner` 与 `TrainingSessionCoordinator` 的唯一权威规范。

### 2.1 文件封装、DDL 与版本头

1. **外层 ZIP 封装**：
   - 规范相对文件名：`<stock_code>_<start_datetime>.zip`（ASCII 安全字符，单层文件名，经 `validate_relative_file_path` 校验）。
   - 压缩成员：**恰好 1 个**普通文件成员 `<stock_code>_<start_datetime>.db`（禁止 sidecar、禁止目录前缀、禁止符号链接、禁止 NUL/非 UTF-8 文件名、禁止本地文件头与中央目录头不一致）。
   - 压缩方法：生成器写入 `ZIP_DEFLATED`（method = 8）；校验器接受 `ZIP_STORED`（method = 0）与 `ZIP_DEFLATED`（method = 8）（与 [`backend/training_set_zip.py`](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/轨道C/backend/training_set_zip.py) `_ALLOWED_ZIP_COMPRESS_TYPES` 一致，匹配 iOS 端 `ZIPFoundation` `0.9.0..<1.0.0` 能力；BZIP2 / LZMA 一律拒收）。
   - 单文件体积上限：`MAX_ZIP_BYTES = 64 MiB`（`67,108,864` bytes），`MAX_DB_UNCOMPRESSED_BYTES = 64 MiB`（含防 deflate bomb 实际解压流上限校验）。
2. **版本头（`PRAGMA user_version`）**：
   - `PRAGMA user_version = 3;`（fail-closed：v3 校验器及 v3 App reader 对任何 `user_version != 3`，包含 v1/v2，一律拒收）。
3. **SQLite Schema DDL**（与 [`backend/sql/training_set_schema_v1.sql`](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/轨道C/backend/sql/training_set_schema_v1.sql) 完全同构，仅 `PRAGMA user_version` 升为 `3`）：

```sql
PRAGMA user_version = 3;
CREATE TABLE meta (
    stock_code TEXT NOT NULL, stock_name TEXT NOT NULL,
    start_datetime INTEGER NOT NULL, end_datetime INTEGER NOT NULL
);
CREATE TABLE klines (
    id INTEGER PRIMARY KEY AUTOINCREMENT, period TEXT NOT NULL,
    datetime INTEGER NOT NULL, open REAL NOT NULL, high REAL NOT NULL,
    low REAL NOT NULL, close REAL NOT NULL, volume INTEGER NOT NULL, amount REAL,
    ma66 REAL, boll_upper REAL, boll_mid REAL, boll_lower REAL,
    macd_diff REAL, macd_dea REAL, macd_bar REAL,
    global_index INTEGER, end_global_index INTEGER NOT NULL
);
CREATE INDEX idx_period_endidx ON klines(period, end_global_index);
CREATE INDEX idx_period_datetime ON klines(period, datetime);
```

4. **表行与存储类型不变量**：
   - `meta` 表**恰好 1 行**，`stock_code / stock_name` 为非空 `TEXT`（`meta.stock_code` 与文件名一致），`start_datetime / end_datetime` 为 `INTEGER` 且 `1 <= start_datetime <= end_datetime`（与 `training_set_validate.py` 及 `training_set_zip.parse_zip_filename` 严格一致，`start_datetime <= 0` 拒收）。
   - `klines` 每行存储类必须严格符合：
     - `period`: `text` ∈ 9 周期集合；
     - `datetime`, `volume`, `end_global_index`: `integer`，且 `volume >= 0`、`end_global_index >= 0`；
     - `open`, `high`, `low`, `close`: `real` 或 `integer`，有限正数（`> 0` 且 `math.isfinite`），满足 `high >= max(open, close, low)` 且 `low <= min(open, close, high)`；
     - `amount`: `null` 或非负有限 `real`/`integer`；
     - 指标列 `ma66`, `boll_upper`, `boll_mid`, `boll_lower`, `macd_diff`, `macd_dea`, `macd_bar`: `null` 或有限 `real`/`integer`；
     - `global_index`: 当且仅当 `period == "1m"` 时为 `integer`（且 `0 <= global_index == end_global_index == 行内序号`），其余 8 个周期恒为 `null`（SQLite `typeof(global_index) == 'null'`）。

### 2.2 精确 9 周期集合与契约矩阵

权威周期元组（按从长到短排列）：

```python
PERIODS = ("monthly", "weekly", "daily", "60m", "30m", "15m", "5m", "3m", "1m")
MIN_PERIOD = "1m"
CLOSE_LABELLED_PERIODS = frozenset({"1m", "3m", "5m", "15m", "30m", "60m"})
```

| `klines.period` 字面量 | Swift `Period` 建议枚举 | `datetime` 标注语义 | 完整交易日根数 | `global_index` | `PERIOD_BEFORE_CAP` | `period_end(datetime, period)`（`Asia/Shanghai`） |
|---|---|---|---|---|---|---|
| `"monthly"` | `.monthly` | 开盘侧（源日线该月首个有记录交易日 `00:00:00`） | — | `NULL` | `None`（全取） | 该日历月最后一天 `23:59:59` |
| `"weekly"` | `.weekly` | 开盘侧（源日线该周首个有记录交易日 `00:00:00`） | — | `NULL` | `120` | 该周周日 `23:59:59`（`6 - weekday()`） |
| `"daily"` | `.daily` | 开盘侧（该交易日 `00:00:00`） | `1` | `NULL` | `150` | 当日 `23:59:59` |
| `"60m"` | `.m60` | 收盘时刻（`10:30, 11:30, 14:00, 15:00`） | `4` | `NULL` | `150` | `datetime` 本身 |
| `"30m"` | `.m30` | 收盘时刻（`10:00, 10:30, ..., 15:00`） | `8` | `NULL` | `150` | `datetime` 本身 |
| `"15m"` | `.m15` | 收盘时刻（`09:45, 10:00, ..., 15:00`） | `16` | `NULL` | `150` | `datetime` 本身 |
| `"5m"` | `.m5` | 收盘时刻（`09:35, 09:40, ..., 15:00`） | `48` | `NULL` | `150` | `datetime` 本身 |
| `"3m"` | `.m3` | 收盘时刻（`09:33, 09:36, ..., 15:00`） | `80` | `NULL` | `150` | `datetime` 本身 |
| **`"1m"`** | **`.m1`** | 收盘时刻（`09:31..11:30`, `13:01..15:00`） | **`240`** | **`0..N1-1`** | `150` | `datetime` 本身 |

### 2.3 日内重采样规则与 `1m` = 240 根/日契约（已定决策 1A）

1. **上游原料与对账边界不变**：
   - QMT 原始 `1m` CSV 在完整交易日含 **241** 个规范 epoch（`Asia/Shanghai`，秒为 `00`）：上午 `09:30..11:30`（121 根，含 `09:30` 开盘集合竞价/平填基准点）+ 下午 `13:01..15:00`（120 根）。
   - `compute_dense_coverage(df_1m)`（241 个精确 epoch 检查）与 `reconcile_sources(cln_1m, cln_daily)`（含 PR #255 Option A + A2 首分钟平填切片及量额容差校准）**继续直接运行在 241 根/日的清洗后 `1m` 上**，语义保持 100% 不变。
2. **全部 6 个日内周期统一通过 `resample_intraday(df_1m, minutes)` 产出**：
   - `build_intraday(df_1m)` 对 `(("1m", 1), ("3m", 3), ("5m", 5), ("15m", 15), ("30m", 30), ("60m", 60))` 调用 `resample_intraday`，并按 `DenseCoverage.complete_dates` 过滤，非 dense 日整日丢弃。
   - `_bucket_label_minute(close_min, minutes)` 规则（对 `minutes = 1` 与 `3/5/15/30/60` 完全统一）：
     - 上午段 `[09:30, 11:30]`（`570..690` 分钟）：`close_min == 570`（`09:30`）归入首桶 `k = 1` → 标签 `09:30 + minutes`；其余 `close_min` 按 `k = ceil((close_min - 570) / minutes)` 归入 `09:30 + k * minutes`。对 **`1m`（`minutes = 1`）**：
       - 原始 `{09:30, 09:31}` 折叠为首根 `1m`（标签 `09:31`）：`open = open(09:30)`，`close = close(09:31)`，`high = max(high_0930, high_0931)`，`low = min(low_0930, low_0931)`，`volume = sum(vol)`，`amount = sum(amt)`；
       - 随后 `09:32..11:30` 逐分钟一对一（共 `1 + 119 = 120` 根）。
     - 午休隔离：跨午休时刻（`11:31..12:59`）与盘外时刻返回 `None` 被过滤；不跨 `11:30–13:00` 合并。
     - 下午段 `[13:00, 15:00]`（`780..900` 分钟）：由于规范日内无 `13:00` 根，输入为 `13:01..15:00`，按 `k = ceil((close_min - 780) / minutes)` 归入 `13:00 + k * minutes`（对 `1m` 为 `13:01..15:00` 共 `120` 根）。
   - **每日精确根数**：完整交易日上 `1m=240`、`3m=80`、`5m=48`、`15m=16`、`30m=8`、`60m=4`。
   - **高周期 OHLCV / `PartialAggregate` 自洽不变量**：因 `09:30` 已被折叠进 `1m` 的 `09:31` 桶，任一高周期桶 `B`（如 `3m 09:33`、`5m 09:35`、`15m 09:45`、`30m 10:00`、`60m 10:30`、`daily` 当日）在 `1m` 序列中的成员根集合精确聚合所得的 OHLCV，与独立重采样得到的该高周期 bar 完全一致（iOS `PartialAggregate` 与局部合成无首分钟 `09:30` 缺失偏差）。

### 2.4 时间戳约定、`period_end` 与 `global_index` / `end_global_index` 对齐公式

1. **时区唯一真相**：所有日历转换强制使用 IANA tzdb `ZoneInfo("Asia/Shanghai")`（Swift 侧对应 `TimeZone(identifier: "Asia/Shanghai")!` + Gregorian `Calendar`），禁止写死 `+08:00` 固定偏移。
2. **两类 `datetime` 语义**：
   - **收盘标注（6 个日内周期）**：`CLOSE_LABELLED_PERIODS = {"1m", "3m", "5m", "15m", "30m", "60m"}`。`datetime` 为该根 K 线收盘时刻的 Unix 秒；`period_end(dt, p) = dt`。其覆盖区间为 `(上一根 datetime, 本根 datetime]`（首根下界取 `0`）。
   - **开盘侧标注（3 个日历周期）**：`{"daily", "weekly", "monthly"}`。`datetime` 为该日/周/月**首个交易日** `00:00:00`（`Asia/Shanghai`）；`period_end(dt, p)` 为所属完整日历周期结束时刻 `23:59:59`（`Asia/Shanghai`）：
     - `daily`：当日 `23:59:59`；
     - `weekly`：`_week_end_date(dt) = d + timedelta(days=6 - d.weekday())` 对应周日 `23:59:59`（禁止用 `isocalendar()` 反推，跨年周会漂移）；
     - `monthly`：当月最后一日 `23:59:59`。
     - ⛔ 禁止退化为「下一根 open − 1」：`select_period_window` 会刻意删去跨训练起点与跨 `after_end` 的周线（允许周线序列有洞），退化公式会把洞前周线的 `end_global_index` 错误推进到洞中。
3. **`1m` 原子轴与 `global_index` / `end_global_index`**：
   - 设训练包中按 `datetime` 严格升序排列的 `"1m"` K 线时间戳序列为 `m1_dts = [t_0, t_1, ..., t_{N1-1}]`（要求 `N1 >= 1`）。
   - **`global_index`**：仅当 `period == "1m"` 时赋连续整数 `0, 1, ..., N1 - 1`；其它 8 个周期（含 `"3m"`）恒为 `NULL`。
   - **`end_global_index`（所有 9 周期统一公式）**：
     ```
     upper = period_end(datetime, period)
     end_global_index = min(max(bisect_right(m1_dts, upper) - 1, 0), N1 - 1)
     ```
     其中 `bisect_right(m1_dts, upper)` 返回第一个严格大于 `upper` 的 `m1_dts` 下标（Swift 对应 `m1Datetimes.partitioningIndex { $0 > upper }`）。
   - 对 `"1m"` 自身：`end_global_index == global_index == row_idx`（严格递增）。
   - 对其它 8 个周期：每周期内部要求 `datetime` 严格递增且 `period_end` 严格递增；`end_global_index` 单调非减并**允许重复**（轴首 `t_0` 之前完成的 K 线 clamp 到 `0`，轴尾 `t_{N1-1}` 之后完成的 K 线 clamp 到 `N1 - 1`）。
4. **`coverage_lower_bound` 覆盖一致性不变量**（v3 校验器 & iOS `resolveCandidate` 共用）：
   - 对非 `"1m"` 周期第 `i` 根（`0 <= i < len(rows)`）：
     - 若 `period in CLOSE_LABELLED_PERIODS`：`lower = 0`（当 `i == 0`）否则 `bisect_right(m1_dts, rows[i - 1].datetime)`；
     - 若为开盘侧周期（`daily / weekly / monthly`）：`lower = bisect_left(m1_dts, rows[i].datetime)`。
   - **必守不变量**：`0 <= lower <= end_global_index <= N1 - 1`。
     - *边界数学核验*：在 `PERIOD_BEFORE_CAP["1m"] = 150` 时，240 根完整日内切取最后 150 根，故 `1m` 轴首根 `t_0` 落在起点前一交易日 `d_{-1}` 盘中 **`11:01`（第 91 根，下标 `90`）**，而 `60m/30m/15m/5m/3m/daily/weekly/monthly` 的前向窗口包含更早历史 K 线：
       - 若历史收盘标注 K 线 `i` 完成于 `t_0` 之前（`dt_{i-1} < dt_i < t_0`），则 `lower = 0` 且 `end_global_index = clamp(-1, 0, N1-1) = 0`，满足 `0 <= 0`；
       - 若历史收盘标注 K 线 `i` 跨越 `t_0`（`dt_{i-1} < t_0 <= dt_i`），则 `lower = 0 <= end_global_index`；
       - 对落于 `[t_0, t_{N1-1}]` 内的任意周期 K 线，因其覆盖区间包含至少 1 根 `1m`，故 `lower <= end_global_index` 恒成立；若某收盘标注 K 线（或开盘侧日线以上 K 线）所属区间内整段缺失 `1m` 轴中段数据，则会触发 `lower = end_global_index + 1` —— 在生产流水线中该情形由 D9 `dropped` 门与 `dense` 候选门联合彻底排除，同时校验器对任何违例包均会 fail-closed 拒收。

### 2.5 窗口切分、D6/D9 门禁与体积预算（已定决策 2A）

1. **窗口参数**：
   - 前向窗口跨度：`months = 8`（月线选起点后的 8 根月 K 跨度，约 160–170 交易日）；
   - `before_min = 30`（D6：每个周期窗口内 `datetime < start` 不少于 30 根，且 `datetime >= start` 不少于 1 根）；
   - `PERIOD_BEFORE_CAP`：
     ```python
     PERIOD_BEFORE_CAP = {
         "monthly": None,
         "weekly": 120,
         "daily": 150,
         "60m": 150,
         "30m": 150,
         "15m": 150,
         "5m": 150,
         "3m": 150,
         "1m": 150,
     }
     ```
2. **D9 逐日盘中完整性门禁（`per_day_intraday_complete`）**：
   - 覆盖全部 6 个日内周期：`INTRADAY_EXPECTED = {"1m": 240, "3m": 80, "5m": 48, "15m": 16, "30m": 8, "60m": 4}`。
   - **首边界日 `d0` 对照 `full_bars`**：由于 `PERIOD_BEFORE_CAP["1m"] = 150 < 240`，`1m` 窗口在起点前一交易日 `d0` 上仅被切入最后 `150` 根（`5m` / `30m` 在各自 `d0` 也非整日倍数，如 `150 % 48 = 6`、`150 % 8 = 6`）。`per_day_intraday_complete` 通过 `full_bars` 验证每个周期的首边界日 `d0` 在源库中具备完整 `need` 根（`d0_full == need`），且 `[d0+1, after_end]` 内每个交易日在窗口中精确等于 `need` 根，同时叠加 `dropped_1m_dates` 在 `[d0, after_end]` 独立零侵入拦截。
3. **指标计算**：MA66 / BOLL(20, 2) / MACD(12, 26, 9) 在全量清洗重采样序列上独立逐周期计算后再切窗。
4. **单包体积预估与上限核验**：
   - 在约 165 个交易日（8 个月前向 + `before_cap`）窗口下，单包行数为：
     `1m ≈ 165×240 + 150 ≈ 39,750`、`3m ≈ 13,350`、`5m ≈ 8,070`、`15m ≈ 2,790`、`30m ≈ 1,470`、`60m ≈ 810`、`daily ≈ 315`、`weekly ≈ 155`、`monthly ≈ 40–400`，合计 **~67,000 行/包**（约为 v2 16,800 行的 ~4×）。
   - 预估单包未压缩 `.db` ~10–14 MiB、deflate `.zip` ~3.5–5.5 MiB（远低于默认 `MAX_ZIP_BYTES = 64 MiB` 与 `MAX_DB_UNCOMPRESSED_BYTES = 64 MiB`），100 股 bundle ~350–550 MiB（低于 `MAX_BUNDLE_TOTAL_BYTES = 2 GiB`）。Phase 2 将通过 100 股真实 staging 重跑实测精确 min/mean/p95/max。

---

## 3. 后端流水线、校验器与发布链路改造设计（已定决策 3A）

### 3.1 涉及文件清单与模块分层

改造严格限制在 `backend/**`、`tests/contract-fixtures/**` 与治理/验收文档内，保持 [`backend/tests/test_training_set_validate.py`](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/轨道C/backend/tests/test_training_set_validate.py) 守卫的 **6 层 P3 DAG 与零跨模块私有导入**：

1. **核心生成与合成层**：
   - [`backend/qmt_resample.py`](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/轨道C/backend/qmt_resample.py)：
     - `build_intraday(df_1m)` 扩展至 6 周期 `(("1m", 1), ("3m", 3), ("5m", 5), ("15m", 15), ("30m", 30), ("60m", 60))`；
     - `resample_intraday(df_1m, minutes)` 向量化（按 `datetime` 单次稳定排序后 `groupby(["_date", "_label_min"], sort=True).agg(...)` 再按 `datetime` 排序），避免每股新增 1m/5m/30m ~300 周期桶×数万分组的 Python `iterrows`/`apply` 开销，同时保持空输入返回空 `_OHLCV_COLS` DataFrame 及 OHLCV 结果与原实现逐值一致。
   - [`backend/generate_training_sets.py`](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/轨道C/backend/generate_training_sets.py)：
     - `SCHEMA_VERSION = 3`，`MIN_PERIOD = "1m"`；
     - `PERIODS = ("monthly", "weekly", "daily", "60m", "30m", "15m", "5m", "3m", "1m")`；
     - `PERIOD_BEFORE_CAP` 扩展包含 `"30m": 150, "5m": 150, "1m": 150`；
     - **公开常量导出**：`CLOSE_LABELLED_PERIODS = frozenset({"1m", "3m", "5m", "15m", "30m", "60m"})`（同时保留 `_CLOSE_LABELLED = CLOSE_LABELLED_PERIODS` 兼容旧内部引用）与 `INTRADAY_EXPECTED = {"1m": 240, "3m": 80, "5m": 48, "15m": 16, "30m": 8, "60m": 4}`（保留 `_INTRADAY_EXPECTED = INTRADAY_EXPECTED`），使 `training_set_validate.py` 与 `qmt_ingest.py` 单一真相引用，不触发 P3 私有导入禁用；
     - `build_training_windows` 中 `intraday` 提取遍历 `CLOSE_LABELLED_PERIODS`；
     - `assign_global_indices` 改为按 `MIN_PERIOD`（`"1m"`）构建 `m1_dts`、`n1`，仅 `"1m"` 写入 `global_index`；
     - `_TRAINING_SET_DDL` 首行更新为字面量 `PRAGMA user_version = 3;`。
   - [`backend/sql/training_set_schema_v1.sql`](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/轨道C/backend/sql/training_set_schema_v1.sql)、[`backend/sql/tests/test_training_set_schema.sh`](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/轨道C/backend/sql/tests/test_training_set_schema.sh) 与 [`scripts/acceptance/plan_b2_generate_training_sets.sh`](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/轨道C/scripts/acceptance/plan_b2_generate_training_sets.sh)：
     - 同步更新 `PRAGMA user_version = 3;`，确保 `test_training_set_ddl_no_drift.py` 与 `.github/workflows/schema-smoke.yml` 全绿；
     - `scripts/acceptance/plan_b2_generate_training_sets.sh` 为历史 Plan B2（v2）验收脚本，因本次 C1 同步修改 `training_set_schema_v1.sql`（G8 `backend/sql/` 检查）并将轴变量由 `three_dts` 改为 `m1_dts`（G4 `bisect_right` 锚），统一升级其 G4/G6/G8 锚点：`MIN_PERIOD = "1m"`、`bisect_right(m1_dts, upper) - 1`、`PRAGMA user_version = 3`，并将 G8 仅收窄至禁用修改 PG 线上 DDL（`backend/sql/schema.sql` 与 `backend/sql/migrations/`）而放行 `backend/sql/training_set_schema_v1.sql`（加 C1 升级日期注），保证可回放执行全绿。
   - **共享离线测试夹具基础设施**（[`backend/tests/p3_test_helpers.py`](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/轨道C/backend/tests/p3_test_helpers.py) 与 [`backend/tests/_qmt_fixtures.py`](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/轨道C/backend/tests/_qmt_fixtures.py)）：
     - `p3_test_helpers.py` 中的 `_populate_valid_kline_rows` / `build_valid_training_set_zip` 升级为完整 v3 基准：精确包含 9 周期、以 `"1m"` 为唯一 `global_index` 原子轴（`0..N1-1`）、其余 8 周期 `global_index = NULL`、且每个收盘标注非 `1m` K 线的 `(prev_dt, dt]` 区间内至少落入 1 根 `1m` 以满足 `coverage_lower_bound <= end_global_index`；
     - `_qmt_fixtures.py` 的 `gen_valid_sources`（已按每日 241 根规范 1m 与日聚合构造）验证在 6 周期 D9 门禁（`1m=240, 3m=80, 5m=48, 15m=16, 30m=8, 60m=4`）下可正常驱动 E2E 与 Pilot 测试。
   - [`backend/qmt_ingest.py`](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/轨道C/backend/qmt_ingest.py)：
     - 装配 9 周期 `period_dfs`，`empty` 检查区分 `CLOSE_LABELLED_PERIODS`（报 `"no_intraday_after_dense_filter"`）与日历周期（报 `"empty_period"`）。
   - [`backend/import_csv.py`](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/轨道C/backend/import_csv.py)：
     - `_QMT_PERIODS` 与 `KNOWN_PERIODS` 统一升级至 9 周期（补齐 `"5m"`、`"30m"`）。

2. **严格 v3 Fail-Closed 校验与发布流水线（决策 3A）**：
   - [`backend/training_set_validate.py`](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/轨道C/backend/training_set_validate.py)：
     - 从 `generate_training_sets` 导入公开符号 `CLOSE_LABELLED_PERIODS, MIN_PERIOD, PERIODS, SCHEMA_VERSION, crc32_hex, period_end`；
     - 删除本地重复硬编码的 `_CLOSE_LABELLED_PERIODS`；
     - `_validate_row_storage_and_values` 判定 `expected_gi_type = "integer" if period == MIN_PERIOD else "null"`；
     - `_validate_m1_series`（替代 `_validate_m3_series`）校验 `1m` `datetime` 严格递增且 `global_index == end_global_index == idx`；
     - `_validate_non_m1_series`（替代 `_validate_m3`）校验其余 8 个周期 `end_global_index` 与 `coverage_lower_bound <= end_global_index`；
     - `_validate_period_semantics` 严格要求 SQLite `klines` 中出现精确 9 个周期集合，缺任一周期或出现未知周期即抛 `TrainingSetValidationError`；
     - `PRAGMA user_version != SCHEMA_VERSION`（`3`）直接拒收，含旧 v1/v2 包。
   - [`backend/publish_manifest.py`](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/轨道C/backend/publish_manifest.py)：
     - 已单一真相引用 `SCHEMA_VERSION`（`3`）与 `CONTRACT_VERSION`（保持 `"1.18"`）；
     - `parse_manifest_dict` 严格拒绝顶层或任何 `items[idx]` 中 `schema_version != 3`（含 `schema_version = 2`）；
     - 在模块文档字符串与 `build_manifest` 注释中明确记录「C1 过渡期：`schema_version=3` 暂配 `contract_version="1.18"`，待 `A3（v3-iOS）` 同步切至 `"1.19"`」的过渡说明，不改变任何公共 API 签名或 manifest JSON 字段结构。
   - [`backend/publish_export.py`](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/轨道C/backend/publish_export.py)、[`backend/publish_import.py`](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/轨道C/backend/publish_import.py)、[`backend/publish_import_stage.py`](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/轨道C/backend/publish_import_stage.py)、[`backend/publish_reconcile.py`](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/轨道C/backend/publish_reconcile.py)、[`backend/qmt_pilot_audit.py`](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/轨道C/backend/qmt_pilot_audit.py)：
     - 自动通过 `SCHEMA_VERSION = 3` 与 `validate_training_set_zip/bytes` 实施全链路 v3 fail-closed（包括导出前 Pilot 库 `training_sets.schema_version == 3` 核验、导出后 ZIP 语义全检、导入前 staging 解包全检与 PG `schema_version == 3` 入库/对账）。

3. **历史 P4-3 / P11c 审计闭包兼容性**：
   - [`backend/generate_rebuild_sql.py`](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/轨道C/backend/generate_rebuild_sql.py) 新增模块常量 `HISTORICAL_V2_SCHEMA_VERSION = 2`。
   - `verify_generated_sql` 增加可选参数 `expect_new_schema_version: int = SCHEMA_VERSION`（默认 `3`）；`verify_p11c_sql` 与 `verify_p11c_rollback_sql` 增加可选参数 `expect_schema_version: int = HISTORICAL_V2_SCHEMA_VERSION`。
   - 作用：现行实时重建流水线（`rebuild_training_sets.py` + `generate_rebuild_sql.py` 默认路径）随 `SCHEMA_VERSION` 升至 `3`；同时 [`backend/tests/test_rebuild_closure_guards.py`](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/轨道C/backend/tests/test_rebuild_closure_guards.py) 与 [`backend/tests/test_generate_rebuild_sql.py`](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/轨道C/backend/tests/test_generate_rebuild_sql.py) 对历史已归档 `p11b` / `p11c` SQL 与 `p4_3_v2_manifest_tuples.json` 传 `HISTORICAL_V2_SCHEMA_VERSION`，无需篡改历史运维脚本即可完整通过校验。

---

## 4. 跨端契约 Fixture 策略与版本过渡治理

### 4.1 双 Fixture 迁移与并存策略（不破坏 iOS CI，同时钉住 v3 契约）

1. **既有 v2 Fixture（只读保留、冻结为历史资产守卫）**：
   - 保留 [`tests/contract-fixtures/training-set/999002.SZ_1774972800.zip`](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/轨道C/tests/contract-fixtures/training-set/999002.SZ_1774972800.zip) 逐字节不动，使 `ios/Contracts/Tests/.../CrossEndContractFixtureIntegrationTests.swift` 在本 PR 到 `A3` 落地之间的全部 CI 运行保持绿色。
   - **迁移方式（明确收敛，消除 `fresh` 路径断链）**：因生产代码已切至 `PERIODS`（9 周期）与 `SCHEMA_VERSION = 3`，原「`999002.SZ` 现场重生成 + 漂移比对」不再适用，故将三方钉住/重生成脚手架（`backend/tests/_trainingset_contract_fixture.py`、`backend/tests/test_trainingset_contract_fixture.py`、`backend/scripts/regen_trainingset_contract_fixture.py`）**整体迁移至 v3 跨端契约 fixture `999003.SZ_1774972800.zip`**；对 `999002.SZ_1774972800.zip` 则保留为**已提交产物只读守卫用例**：
     - 确认 `999002.SZ_1774972800.zip` 文件存在且 `PRAGMA user_version == 2`（防止误删或误覆盖）；
     - 确认 v3 `validate_training_set_zip` fail-closed 拒绝该 v2 文件。
2. **新增 v3 Cross-End Fixture（`999003.SZ_1774972800.zip`）**：
   - 身份常量：`STOCK_CODE = "999003.SZ"`、`STOCK_NAME = "跨端契约样例v3"`、`START_DATETIME = 1774972800`（`2026-04-01 00:00:00 Asia/Shanghai`，周三且为月初）、`END_DATETIME = 1775059199`（`2026-04-01 23:59:59 Asia/Shanghai`）。
   - 压缩日内格子（4 个交易日 `2026-03-27, 03-30, 03-31, 04-01` × 每日 8 个时刻）：
     - `1m`: `((9, 31), (9, 33), (9, 35), (11, 27), (11, 30), (14, 55), (14, 57), (15, 0))` → 共 **32 根**（每日 `o=d*8`，覆盖首分钟 `09:31`、`3m/5m` 交错时刻 `09:33` vs `09:35` 及 `14:55` vs `14:57`、跨午休 `11:30→14:55` 与跨日 `15:00→09:31`）；
     - `3m`: `((9, 33), (11, 27), (11, 30), (14, 57), (15, 0))` → **20 根**；
     - `5m`: `((9, 35), (11, 30), (14, 55), (15, 0))` → **16 根**；
     - `15m`: `((11, 30), (15, 0))` → **8 根**；
     - `30m`: `((11, 30), (15, 0))` → **8 根**；
     - `60m`: `((15, 0),)` → **4 根**；
     - `daily`: `[03-26, 03-27, 03-30, 03-31, 04-01]` → **5 根**；
     - `weekly`: 原始 `[03-16, 03-23, 03-30]` 经生产 `select_period_window` 删掉跨起点 `03-30` → **2 根**（跨界洞特征③）；
     - `monthly`: `[01-01, 02-01, 03-01, 04-01]` → **4 根**（前 2 根月末早于 `t_0` 均 clamp 到 `0`，特征①）。
   - 合计 `klines` **99 行**；独立手工推算的 `EXPECTED_END_GLOBAL_INDEX` 字面量：
     - `"1m"`: `[0..31]`
     - `"3m"`: `[1, 3, 4, 6, 7, 9, 11, 12, 14, 15, 17, 19, 20, 22, 23, 25, 27, 28, 30, 31]`
     - `"5m"`: `[2, 4, 5, 7, 10, 12, 13, 15, 18, 20, 21, 23, 26, 28, 29, 31]`
     - `"15m"`: `[4, 7, 12, 15, 20, 23, 28, 31]`
     - `"30m"`: `[4, 7, 12, 15, 20, 23, 28, 31]`
     - `"60m"`: `[7, 15, 23, 31]`
     - `"daily"`: `[0, 7, 15, 23, 31]`
     - `"weekly"`: `[0, 7]`
     - `"monthly"`: `[0, 0, 23, 31]`
   - **重要验收闭环**：`999003.SZ_1774972800.zip`（`fresh` 与 `committed` 两路）必须同时通过手写向量断言、漂移闸自检（`test_drift_gate_compares_row_content_not_just_the_member_list` 的 `klines` 行数断言同步从 `47` 升至 `99`）、以及 `validate_training_set_zip` v3 完整校验（证明 `lower <= end_global_index` 与 9 周期全规则自洽）。同步更新 [`tests/contract-fixtures/training-set/README.md`](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/轨道C/tests/contract-fixtures/training-set/README.md) 与 [`backend/scripts/regen_trainingset_contract_fixture.py`](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/轨道C/backend/scripts/regen_trainingset_contract_fixture.py)。

### 4.2 C1 过渡态治理（沿用切片一先例，保证双端守卫全绿）

参考 [`docs/governance/m01-schema-versioning-contract.md`](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/轨道C/docs/governance/m01-schema-versioning-contract.md) 中 2026-09 切片一先例：

1. **`docs/governance/m01-schema-versioning-contract.md`**：
   - 严禁增删顶级 `## ` 章节（`plan_1f_m0_1_schema_versioning.sh` 机械断言 `^## ` 数量精确为 **7**）；
   - 将表内 ``训练组 SQLite `PRAGMA user_version` `` 行的版本格从 `` `2` `` 改为 `` `3` ``，在说明栏与文档历史记录中明确标注这是**受治理的 C1 并行隔离过渡态**：`` ⚠️ 2026-12 轨道 C C1 起：产物已第 3 代（1m 原子轴 / 9 周期），按并行隔离协议暂不触发矩阵中「联动顶层 CONTRACT_VERSION」规则 —— App 侧仍为 2 且 CONTRACT_VERSION 保持 "1.18"，直到 A3（v3-iOS）落地后统一收敛为 3 与 "1.19" ``；
   - **保持以下三行完全不动**：`` `CONTRACT_VERSION`（顶层标识） ``（`"1.18"`）、`app.sqlite GRDB migration`（`0011_v1.18_training_epochs`）、`Swift 模型版本`（`1.5`）——iOS `M01MatrixSyncGuardTests.swift` 仅解析此 3 行，保持 100% 绿灯。
2. **`kline_trainer_modules_v1.4.md` & `kline_trainer_plan_v1.5.md`**：
   - 更新 `PRAGMA user_version` 表行至 `3` + C1 过渡注；
   - 保留 `TRAINING_SET_SCHEMA_VERSION = 2` 两处引用并加 C1 过渡说明（未改 Swift 代码前仍为 `2`）；
   - 将 R03 / Index 预计算条文（`modules` 与 `plan_v1.5` 各唯一 1 行，保留 `global_index` / `其它周期` / `允许重复` 关键字以满足 `test_rewritten_clauses_are_present_in_both_root_authorities`）升级为 `1m`（后端 v3；App 侧于 A3 跟进）表述，并将 `kline_trainer_modules_v1.4.md` B1/B2 周期说明更新至 9 周期（同时不违背全仓旧表述扫描守卫）。
3. **`backend/tests/test_frozen_contract_texts.py`**：
   - 守卫①：`_M3_SCOPE_RE` 扩展为允许 `1m|m1`（v3 原子轴）与尚未迁移的 `ios/` `3m|m3`（过渡态，待 `A3` 收敛后收敛至 `1m|m1`），同时将 `5m|30m|m5|m30|5分钟|30分钟` 纳入既有正则 `_NON_M3_PERIOD_RE`（禁止误用「全周期/非原子周期严格递增」表述）；新增 `1m` 自检正反例；
   - 守卫②：改为验证精确的 **C1 过渡态三方契约**：后端（`training_set_schema_v1.sql` + `generate_training_sets.py`）`== 3` 且无旧 `user_version = 2;`、`m01` & `modules` 载明 `3` 与 C1 过渡注、App 侧（`DownloadAcceptanceRunner.swift` + `TrainingSessionCoordinator.swift`）保持 `== 2`；并更新自检测试覆盖 C1 过渡态变异拦截；
   - 守卫③：继续严格断言三方 `CONTRACT_VERSION == "1.18"`。

### 4.3 下游轨道 A `A3（v3-iOS）` 交接清单

本 PR 合入 `main` 后，轨道 A `A3` 仅需按以下清单同步 Swift 端与收官治理：
1. `Period` 枚举新增 `.m1 = "1m"`、`.m5 = "5m"`、`.m30 = "30m"`，排序与图表/指标支持 9 周期；
2. `TrainingSetPeriodSemantics`：`closeLabelledPeriods` 设为 `{.m1, .m3, .m5, .m15, .m30, .m60}`，原子轴从 `.m3` 切为 `.m1`（校验与 `PartialAggregate` 按 `m1Datetimes` 运算，`globalIndex` 仅 `.m1` 非空），`m3Datetimes` 参数/符号升级为 `m1Datetimes`；
3. `TRAINING_SET_SCHEMA_VERSION` 从 `2` 升为 `3`（fail-closed 拒收 v1/v2）；
4. `CrossEndContractFixtureIntegrationTests` 从 `999002.SZ_1774972800.zip` 切换为 `999003.SZ_1774972800.zip`（验证全 9 周期、99 行、`EXPECT_END_GLOBAL_INDEX`、1m 联动步进与画线锁定，随后评估清理 `999002.SZ`）；
5. 双端同步 bump `CONTRACT_VERSION` `"1.18"` → `"1.19"`（`Models.swift`、`qmt_pilot_db.py`、`m01` 矩阵 + bump 记录），并将 `modules` / `m01` / `test_frozen_contract_texts.py` 从 C1 过渡态收敛为三方一致的第 `3` 代。

---

## 5. 验证矩阵、100 股隔离 Pilot 验收与风险控制

### 5.1 单元测试与负向夹具补齐矩阵（TDD 先红后绿）

| 测试文件 | 必测正负向覆盖点 |
|---|---|
| `test_qmt_resample.py` | `1m` `resample_intraday(df, 1)` 输出 240 根、`09:30` 与 `09:31` 折叠规则验证（OHLCV 精确相等）、`5m=48` / `30m=8`、跨午休隔离、`build_intraday` 全 6 周期丢弃非 dense 损坏日、向量化与 OHLCV 对等性 |
| `test_generate_training_sets.py` | `SCHEMA_VERSION=3`、`MIN_PERIOD="1m"`、9 周期元组、`PERIOD_BEFORE_CAP`、`assign_global_indices` 仅 `1m` 赋值 `global_index`、`end_global_index` 跨 `1m` 轴边界及 `5m`/`30m` 错位校验、D9 6 周期门禁（含 `1m` 边界日 `150/240` 与边界日损坏必拒）、`PRAGMA user_version = 3` |
| `test_qmt_ingest.py` & `test_import_csv.py` | `build_stock_import` 返回 9 周期、`build_training_windows` 门5、`import_csv` 9 周期 `_QMT_PERIODS` 与 `KNOWN_PERIODS` 支持 `5m`/`30m` |
| `test_qmt_e2e_generation.py` | 真实 B1 9 周期 bundle → 真实 B2 `generate_batch` → 真实 v3 `.zip` + `validate_training_set_zip` 通过 |
| `p3_test_helpers.py` & `_qmt_fixtures.py` | `build_valid_training_set_zip` 构造 9 周期 + `1m` 原子轴 v3 包（每个收盘标注 K 线间隔覆盖 ≥1 根 `1m`）且通过 `validate_training_set_zip`；`gen_valid_sources` 241 根/日 raw 1m 通过 6 周期 D9 门禁并支撑 E2E/Pilot |
| `test_training_set_validate.py` | v3 正常包通过；负向夹具必拒：`user_version = 2`（拒绝 v2）、缺 `1m`、缺 `5m`/`30m`、未知 period `"2m"`、`3m.global_index` 非空、`1m.global_index` 空或跳号、`end_global_index` 失配、`coverage_lower_bound > end_global_index`；保留 6 层 P3 DAG、无私有耦合、facade parity |
| `test_publish_bundle.py` & `test_qmt_pilot.py` | v3 bundle 导出/导入往返全通；负向拒绝 manifest `schema_version = 2` 与内置 v2 ZIP 偷梁换柱；Pilot 产出 `schema_version = 3` 记录校验 |
| `test_trainingset_contract_fixture.py` | `999003.SZ` 身份常量、手写 9 周期期望（`fresh` & `committed`）、3 类特征验证、`validate_training_set_zip` 通过；回归守卫 `999002.SZ` 原文件存在（`user_version=2`）且被 v3 validator 拒绝 |
| `test_generate_rebuild_sql.py` / `test_rebuild_closure_guards.py` / `test_rebuild_training_sets.py` | 默认路径强制 v3；历史 P4-3 / P11c 闭包守卫通过 |
| `test_frozen_contract_texts.py` | C1 过渡态三方文本守卫 + 自检变异拦截 + `CONTRACT_VERSION == "1.18"` + 无未分流严格递增表述 |

### 5.2 全套系统级验证门禁

1. 离线后端单测全量通过：`pytest backend/tests -q -rs`（0 failed，0 unexpected skips；Docker 集成由下步显式实跑）。
2. SQLite schema 冒烟脚本：`./backend/sql/tests/test_training_set_schema.sh`（断言 `PRAGMA user_version == 3`）。
3. 真实 Docker Pilot + Compose E2E：启动 `backend/docker-compose.pilot.yml` 本地 Postgres 15.12（`127.0.0.1:5434`），跑通 [`backend/tests/pilot_pg_integration.py`](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/轨道C/backend/tests/pilot_pg_integration.py) 与 [`backend/tests/publish_compose_e2e.py`](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/轨道C/backend/tests/publish_compose_e2e.py)（含更新 Compose E2E 中的 `schema_version == 3` 断言）。
4. **100 股真实 Staging 隔离 Pilot v3 重跑与体积/耗时实测**：
   - 使用隔离本地库（重置 `127.0.0.1:5434/kline_pilot`，**不动 NAS**）与独立目录 `/Users/maziming/qmt_pilot_v3_20261205/pilot_out`，读取只读/已封存 staging `/Users/maziming/qmt_pilot_real_20261205/staging`；
   - 执行 `qmt_pilot.py --target 100 --floors SH:30,SZ:40,BJ:8 --seed pilot-v3-20261205 --run-id pilot-v3-20261205` 与 `publish_export.py`；
   - 核验 `100/100` 包通过 `validate_training_set_zip`、统计并记录单包 `.zip` / 未压缩 `.db` 体积（min / mean / p95 / max，对比默认 `64 MiB` 上限裕度）、bundle 总体积（对比 `2 GiB` 上限）、Pilot 生成耗时与 `publish_export` 耗时、以及三市场各 1 只代表股的 9 周期行数抽检，形成 [`docs/acceptance/2026-12-05-trainingset-v3-100-pilot-acceptance.md`](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/轨道C/docs/acceptance/2026-12-05-trainingset-v3-100-pilot-acceptance.md)。
5. 规范与代码质量门：
   - `python3 tools/check_spec_consistency.py` → exit 0；
   - `./scripts/quality-check.sh --python --shell` 与 `./scripts/quality-check.sh --python --shell --incremental --base 94bcc643` → blocking = 0。
6. **Pre-PR 独立 L2 评审**：`review-routing` V1.7.1 对完整分支 diff 与全部实测证据评审 PASS。

### 5.3 风险与回滚预案

| 风险项 | 缓解与回滚策略 |
|---|---|
| 单包体积或导出耗时超预期 | 已向量化 `resample_intraday`；实测若单包逼近 `64 MiB`（预期仅 ~4–6 MiB），再按实测数据评估压缩率或上限配置。 |
| 真实 QMT staging 在 `5m/30m` D9 校验出现未知边界 | 依托 PR #255 Option A+A2 与 `compute_dense_coverage`（241 精确分钟门控），只要当日是 dense 日，按 `resample_intraday` 确定性切分必然严格产出 `48/8` 根；100 股真实 staging 实跑将直接实证。 |
| 并行轨道 `A`/`B` CI 冲突 | 零修改 `ios/**`，保留 `999002.SZ_1774972800.zip` 与 `CONTRACT_VERSION="1.18"`，维护 `m01` 核心三行原样，保证并发期间 iOS Swift 测试全部独立绿灯。 |
| 本分支回滚 | 尚未推送 NAS，任意时刻 `git revert` 或丢弃分支即可 100% 无副作用回退至 `94bcc643`。 |

---

## 6. 独立评审记录（Review Record）

```text
Review: W3 Spec (docs/superpowers/specs/2026-12-05-trainingset-v3-1m-9periods-design.md)
Tier: L2
Reviewer requested: omp / opencode-go / glm-5.3 / high (read-only)
Runtime observed: provider=opencode-go, model=glm-5.3, stopReason=stop, errorMessage=None (server-side reasoning effort not independently exposed in JSONL)
Reason: W3 cross-end v3 contract, 1m atomic resampling math, 9-period end_global_index invariants, P3 fail-closed validation, and C1/A3 parallel isolation boundaries
Outcome: PASS
Rounds: 3 / 3 / 6
Failed invocations: 0 (initial sandboxed CLI invocation hit ~/.omp/natives sandbox mkdir error and ran via authorized BypassSandbox retry)
Fallback / escalation: none
Budget extensions: none
Unresolved blockers: none
```

- **Round 1 (`CHANGES_REQUIRED`)**：3 项 Major（§2.1.1 ZIP_STORED/DEFLATED 校验口径修正；§4.1 `999002.SZ` 只读降格与 `999003.SZ` 三方迁移闭环明确；§3.1/§5.1 补充 `p3_test_helpers.py` 与 `_qmt_fixtures.py` 测试基建范围）、5 项 Minor（`start_datetime >= 1`、`11:01` 边界时刻、`plan_b2_generate_training_sets.sh`、`_NON_M3_PERIOD_RE`、`lower = egi+1` 空洞说明）、2 项 Suggestion（`resample_calendar` 首个有记录交易日、m01 受治理例外说明）→ 全部已修订合入。
- **Round 2 (`CHANGES_REQUIRED`)**：1 项 Major（补充 `plan_b2_generate_training_sets.sh` G4 `m1_dts` 轴重命名锚与 G8 放行 `training_set_schema_v1.sql` 收窄规则）与 1 项 Suggestion（`test_drift_gate_compares_row_content_not_just_the_member_list` 47→99 行数显式点名）→ 已全部修订合入。
- **Round 3 (`PASS`)**：复核 Round 2 全部修改点并与实仓脚本及测试源码交叉比对，零阻塞项通过。

