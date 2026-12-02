# 训练组 ↔ App 契约对齐（App 侧，切片二）

> 日期：2026-12-02 · 分支 `feat/trainingset-slice2-app-contract` · base `origin/main@4750fdca`
> 承接切片一：`docs/superpowers/specs/2026-09-01-trainingset-timestamp-semantics-design.md`（§8 交接）
> 历史调查素材：`docs/superpowers/specs/2026-08-30-trainingset-app-contract-design.md`（§3–§5 实测事实及 §11 历史 29 条 finding 教训；该旧文档不直接实施，本文件是切片二的唯一权威设计文档）

---

## 1. 背景、目标与强约束

### 1.1 问题与交付目标

切片一已完成**后端生成器与训练组契约**的语义订正（`PRAGMA user_version = 2`、`end_global_index` 按周期标注语义精确反算、`tests/contract-fixtures/training-set/999002.SZ_1774972800.zip` 跨端 fixture 落仓）。当前 App 侧仍停留在过渡态第 1 代：
- `DefaultZipExtractor` 只接受 `.sqlite`，会直接拒掉真实训练组内的 `.db`（`.unzipFailed`）；
- `TRAINING_SET_SCHEMA_VERSION = 1` 且 `TrainingSessionCoordinator.swift:1364` 硬编码 `expectedSchemaVersion: 1`，会拒收第 2 代产物（`.versionMismatch`）；
- 生产与预览两个读取器仍要求全周期 `end_global_index` 严格递增，且缺少非 `.m3` 逐根精确反算、自然周期去重、全周期 `datetime` 严格递增、`global_index` 为 `NULL` 校验与 SQL 次序键；
- `TrainingSessionCoordinator` 仅在 `openReader` 层回收损坏训练组，5 处 `loadAllCandles()` 抛出 `.dbCorrupted` 时不会淘汰旧公式缓存；
- 消费方（`PartialAggregateCandle`、`RenderStateBuilder`、`MarkersLayout`、`KLineRenderState`/`KLineView+Markers`、`PanLinkage`、`DebugFixtureData`）未对齐新语义（`15m`/`60m` 收盘标注、`end_global_index == 0` 轴前并列、跨界周洞、日历 `period_end`）。

**切片二目标**：一次性完成 App 读取边界、缓存回收、渲染/合成/标记/联动消费方、跨端共用 fixture 端到端闭环、顶层 `CONTRACT_VERSION` 收敛及跨语言守卫升级，使 App 能正确消费切片一产出的第 2 代真实训练组。

### 1.2 交付形态与三道独立门禁

- **单分支 / 单 PR 完整交付**（已拍板）：本 Spec 与分支 `feat/trainingset-slice2-app-contract` 一次性交付切片二全部改动，不拆为两个半成品 PR（避免读取端升 v2 但进行中合成与轴前联动仍错，也避免多消耗一次 `CONTRACT_VERSION` bump）。
- **⛔ 三道独立次序门禁（承接切片一 §§3.4、7 #8、8 #5）**：
  1. **合入 `main` 门禁**：本分支的 Spec、Plan 与编码可与轨道 A/B/C 并行推进；但在 **轨道 B 的切片一 P4-3 正式合入 `main` 且已确认 NAS 库存切换至 v2 的实证证据之前，本分支不得合入 `main`**。
  2. **启回 `api` / 对外入口门禁**：在**切片二合入、兼容 v2 的 App 已部署到设备、跨端共用 fixture 端到端链路通过且获用户明确确认之前，不得启回飞牛 NAS `api` 或打开对外入口**（防止未升级客户端预占 v2 库存并在确认前失败）。
  3. **启回 `scheduler` / 生成器 CLI 门禁**：**`scheduler` 与生成器 CLI 必须保持停止，直至同时满足两项条件：① 切片二兼容 v2 的 App 已部署完成（独立于 `api`/对外入口放行与否）；② 独立的宿主/容器 `file_path` 语义未统一残留（切片一 §§3.4、7 #8）已另行解决**（缺一则自动补货仍会生产不兼容行或下载必 404 的记录）。

### 1.3 并行隔离禁区（严禁触碰）

| 轨道 | 严禁修改的文件 / 路径 | 本切片边界说明 |
|---|---|---|
| 轨道 A（iOS 画线 P1c-6） | `ios/**/Drawing/*`、`ios/**/UI/Drawing*`、`**/DrawingTypeOverlay.swift` | 放宽 `RenderStateBuilder.swift` 仅限于 K 线周洞/轴前首根覆盖/进行中合成/交易标记解析（`make`、`makeViewport`、`visibleCandleRange`、`offsetBounds(engine:...)`、`currentCandleIndex` / `effectiveCurrentCandleIndex`），**绝不触碰任何画线可见性、节点拖拽、`belongsToPanel` 或 `RenderStateBuilder.swift:80-163` 画线逻辑**；`TrainingEngine.swift:1110`（`armPanelForDrawing`）仅允许向 `RenderStateBuilder.visibleCandleRange` 补充传入 `m3: allCandles[.m3]`，不改动任何画线状态机或快照逻辑；`KLineRenderState.swift`、`KLineView+Markers.swift` 与 `KLineView.swift:143-144` 仅承载并向 `drawMarkers` 透传已解析的 `resolvedMarkers` 交易标记（`KLineView.swift` 绝不改动 `:138-142`、`:149-159` 等任何画线/节点/待定线渲染行）；`TrainingEngineDrawingSessionTests.swift` 仅允许同步 `:611-618`、`:639-646` 两处 `PanLinkage` 调用，**不改动或削弱任何断言** |
| 轨道 B（切片一 P4-3） | `docs/runbooks/**`、`backend/rebuild_training_sets.py`、`backend/generate_rebuild_sql.py` | 绝不触碰 |
| 轨道 C（QMT 4b-S5） | `backend/qmt_fetch*.py`、`backend/qmt_manifest.py`、`backend/qmt_pool.py`、`backend/qmt_fsroot.py` | 绝不触碰 |
| 真实 NAS / 运维 | 任何 NAS 主机命令、启回 `api` / `scheduler` | 严禁触碰 |

---

## 2. 继承的权威契约（切片一 §2、§3.1 与 R03）

App 侧直接承接以下已冻结语义，不再重演：

1. **每周期 `klines.datetime` 语义**：
   - **收盘标注（`3m` / `15m` / `60m`）**：该 K 线的收盘时刻，覆盖区间为 `(上一根 datetime, 本根 datetime]`（首根无前驱时左端视作 `-∞`）；
   - **开盘侧标注（`daily` / `weekly` / `monthly`）**：该 K 线所属周期的开始侧标识，覆盖区间为**该日历周期本身**（`Asia/Shanghai`）。
2. **`end_global_index` 与 `global_index` 定义**：
   - **`.m3`（全局 tick 轴）**：`global_index == end_global_index == 数组下标`，从 `0` 起严格递增无缺口、非 `NULL`、`datetime` 严格递增（一条不放宽）；
   - **其它周期（`15m` / `60m` / `daily` / `weekly` / `monthly`）**：`global_index` 恒 `NULL`（R03）；`end_global_index` 逐根精确等于：
     ```text
     收盘标注（15m / 60m）：              upper = 本根 datetime
     开盘侧标注（daily / weekly / monthly）：upper = period_end(本根 datetime, 周期)
         daily   → 该交易日 23:59:59
         weekly  → 该周周日 23:59:59（6 - weekday() 算法）
         monthly → 该自然月最后一日 23:59:59
         （一律使用 Asia/Shanghai tz 数据库，绝不用固定 +08:00 或 isocalendar()）

     derived = clamp(bisect_right(m3_datetimes, upper) - 1, 0, n3 - 1)
     要求 end_global_index == derived
     ```
     ⛔ 开盘侧**绝不用「下一根 - 1」**（`select_period_window` 会删除跨训练起点/`after_end` 的周线，序列允许有洞）。
3. **产物代际标识**：`PRAGMA user_version = 2`（`TRAINING_SET_SCHEMA_VERSION = 2`）。

---

## 3. 共享纯函数：`TrainingSetPeriodSemantics`

为杜绝“生成器 / 生产读取器 / 预览读取器 / 合成 / 渲染 / 标记 / 联动 / DebugFixture”多份公式漂移（历史缺陷 B 的根本原因），在 `KlineTrainerContracts` 模块新增平台无关纯函数命名空间 `TrainingSetPeriodSemantics`（如 `ios/Contracts/Sources/KlineTrainerContracts/Models/TrainingSetPeriodSemantics.swift`），供 `KlineTrainerContracts` 与 `KlineTrainerPersistence` 共用：

1. **显式常量表（⛔ 禁止字符串把戏）**：
   ```swift
   public static let closeLabelledPeriods: Set<Period> = [.m3, .m15, .m60]
   public static func isCloseLabelled(_ period: Period) -> Bool {
       closeLabelledPeriods.contains(period)
   }
   ```
2. **时区与日历（⛔ 必须 tz 数据库 `Asia/Shanghai`，禁止固定 `+08:00` 与 `yearForWeekOfYear`）**：
   - `shanghaiTimeZone = TimeZone(identifier: "Asia/Shanghai")!`
   - `shanghaiCalendar`：公历 `Calendar(identifier: .gregorian)`，设 `timeZone = shanghaiTimeZone`。
   - 同时提供 `public static func startYearMonth(from startDatetime: Int64) -> (year: Int, month: Int)` 供 `TrainingSessionCoordinator` 与 `DebugFixtureData` 共用。
3. **`periodEnd(datetime: Int64, period: Period) -> Int64`**：
   - 若 `isCloseLabelled(period)`：直接返回 `datetime`。
   - 否则在 `shanghaiCalendar` 下取 `datetime` 的日历日期（`Calendar.component(.weekday)` 为 `1 = 周日, 2 = 周一, ..., 7 = 周六`）：
     - `.daily`：`lastDate = 当日`；
     - `.weekly`：等价 Python `6 - d.weekday()`（其中周一 = 0 … 周日 = 6）：
       `let pyWeekday = (weekday + 5) % 7`（周一→0 … 周日→6），`daysToSunday = 6 - pyWeekday`，`lastDate = shanghaiCalendar.date(byAdding: .day, value: daysToSunday, to: dayStart)!`；
     - `.monthly`：`dayCount = shanghaiCalendar.range(of: .day, in: .month, for: dayStart)!.count`，取该月第 `dayCount` 天。
   - 返回 `lastDate` 的 `23:59:59`（Asia/Shanghai）对应的 `Int64` Unix 秒。
   - ⛔ 与 Python `backend/generate_training_sets.py` 的 `period_end` 与 `_week_end_date` 逐日历日等价。
4. **`derivedEndGlobalIndex(datetime: Int64, period: Period, m3Datetimes: [Int64]) -> Int`**：
   - 前置：`!m3Datetimes.isEmpty` 且 `m3Datetimes` 严格递增；
   - `let upper = periodEnd(datetime: datetime, period: period)`
   - `let bisectRight = m3Datetimes.partitioningIndex { $0 > upper }`
   - `return min(max(bisectRight - 1, 0), m3Datetimes.count - 1)`
5. **`coverageEnd(candle: KLineCandle, m3: [KLineCandle]) -> Int64`**：
   - `let pe = periodEnd(datetime: candle.datetime, period: candle.period)`
   - 若 `m3.indices.contains(candle.endGlobalIndex)`：返回 `min(m3[candle.endGlobalIndex].datetime, pe)`；否则回退 `pe`。
   - **严格递增与唯一性证明**（结合 §4.3「非 `.m3` 周期 `periodEnd` 严格递增」）：
     - 因双读取器校验每个非 `.m3` 周期满足 `periodEnd` 严格递增（每日/每周/每月至多 1 根，同日历桶不会出现两根），且满足下界 `s <= endGlobalIndex` 与上界 `endGlobalIndex == derived`：
     - **轴前被 clamp 到 `0` 的 K 线**（`pe < m3[0].datetime`）：`coverageEnd == min(m3[0].datetime, pe) == pe`，因 `pe` 严格递增，**`coverageEnd` 在 `0` 桶上也严格递增、绝无并列塌缩**；
     - **轴上 K 线**（`pe >= m3[0].datetime`，`derived = k`）：由 `bisect_right(m3, pe) - 1 == k` 得 `m3[k].datetime <= pe`，故 `coverageEnd == m3[k].datetime`（与 `endGlobalIndex` 严格同序；且正索引并列时同由单桶约束排除——两个相邻日/周/月若落入轴内必覆盖不同 `m3` 交易时段，仅当中间存在跨整周期 `m3` 缺口时后续空桶会先被下界 `s <= endGlobalIndex` 拒绝）。
6. **候选取址与区间覆盖判据（`resolveCandidateAndCoverage`）**：
   - 用于消除两类已实证 bug：① `tick == 0` 时 `endGlobalIndex >= 0` 在 `monthly [0, 0, 17, 23]` 上错选已结束的轴前 `0` 桶（如 `2026-01`）而非真正覆盖 `m3[0]` 的 `2026-03`；② 跨界周洞（`weekly` gap）下正 `tick` 错选洞后尚未开始的未来周线 `w1`；
   - **候选查找起点（当 `m3` 可用且 `m3.indices.contains(tick)`）**：记 `tickTime = m3[tick].datetime`，**在 `candles` 中以 `partitioningIndex { coverageEnd(candle: $0, m3: m3) >= tickTime }` 取首个覆盖结束时刻不早于 `tickTime` 的候选 `candidateIdx`**（不以 `endGlobalIndex >= tick` 为起点！）。
     - 检验 `999002.SZ` `tick == 0`（`m3[0] = 2026-03-27 09:33`）：`monthly[0]`（`01-31 23:59:59`）与 `monthly[1]`（`02-28 23:59:59`）的 `coverageEnd < tickTime` 均被跳过，精确命中 `monthly[2]`（`2026-03-01`, `coverageEnd = m3[17]`）；
     - 检验轴上普通 `tick > 0`：因对轴上 K 线 `coverageEnd == m3[endGlobalIndex].datetime`，`coverageEnd >= m3[tick].datetime` 与 `endGlobalIndex >= tick` 逐点等价。
   - **区间起点归属校验（`candleHasStarted`）**：对 `candidateIdx < candles.endIndex`，检查 `tickTime` 是否落入 `candles[candidateIdx]` 的真实起始侧：
     - **开盘侧标注（`daily` / `weekly` / `monthly`）**：`candles[candidateIdx].datetime <= tickTime`；
     - **收盘标注（`3m` / `15m` / `60m`）**：`candidateIdx == candles.startIndex || tickTime > candles[candidateIdx - 1].datetime`。
   - 仅当 `candidateIdx < candles.endIndex && candleHasStarted(...)` 成立时，`candles[candidateIdx]` 才**真正覆盖 `tick`**；若不成立，说明 `tick` 落在开盘前或被删周洞中。

---

## 4. 组件设计（逐项承接 §8 8 条硬性交接）

### 4.1 Zip 解压形态放宽（`DefaultZipExtractor.swift` & `ZipExtracting.swift`）

- **改动点**：
  - `ios/Contracts/Sources/KlineTrainerPersistence/DefaultZipExtractor.swift:26`：将 `.sqlite` 判断改为接受后缀（`entry.path.lowercased()`）为 `.sqlite` **或** `.db`；
  - 其余形态约束**一条不变**：必须恰好 `1` 个 `entry.type == .file` 命中上述后缀，不允许任何其它 regular file（含 `.sqlite` + `.db` 并存、0 个、≥2 个、sidecar 文件），目录与符号链接仍忽略，仍必须在解压前完成 Archive 形态校验，违规统一抛 `AppError.trainingSet(.unzipFailed)`；子目录路径仍平展取 `lastPathComponent`；
  - 同步更新 `ZipExtracting.swift` 与 `DefaultZipExtractor.swift` 契约注释。
- **刻意不动**：`DefaultFileSystemCacheManager.swift:151,165` 与 `InMemoryFakes.swift:722` 对 REST `meta.filename`（`.zip` → `.sqlite`）的本地缓存命名规范化与压缩包内部成员名无关，保持不变。

### 4.2 两代版本升级（`TRAINING_SET_SCHEMA_VERSION = 2`）

- **改动点**：
  1. `ios/Contracts/Sources/KlineTrainerContracts/DownloadAcceptance/DownloadAcceptanceRunner.swift:14`：`public let TRAINING_SET_SCHEMA_VERSION = 2`；
  2. `ios/Contracts/Sources/KlineTrainerContracts/TrainingEngine/TrainingSessionCoordinator.swift:1364`：将硬编码字面量 `expectedSchemaVersion: 1` 改为 `expectedSchemaVersion: TRAINING_SET_SCHEMA_VERSION`，并移除已过期的并行冲突注释（原 residual E6a-R1）；
  3. `ios/Contracts/Sources/KlineTrainerPersistence/DebugFixtures/DebugTrainingSetWriter.swift` 已消费 `TRAINING_SET_SCHEMA_VERSION`，同步更新其 `:4` 文件头注释（不再写死 `user_version=1`）。
- **两类拒绝验证契约（R13-F2）**：
  - **拒绝档 A（真实 v1 包）**：`PRAGMA user_version = 1` 的未迁移包在 `DefaultTrainingSetDBFactory.openAndVerify` 的 Phase 1 版本闸即被拒为 `AppError.trainingSet(.versionMismatch(expected: 2, got: 1))`（走不到 `loadAllCandles`）；
  - **拒绝档 B（合成 v2 + 旧公式包）**：`PRAGMA user_version = 2` 但索引仍用旧公式（如 `15m`/`60m` 晚一周期或旧 weekly 越界）的合成包，通过 `openAndVerify` 后在 `loadAllCandles()` 被精确反算拦截为 `AppError.persistence(.dbCorrupted)`。
- **端到端验证（R13-F1）**：在 `DownloadAcceptanceRunnerIntegrationTests` 新增「`DownloadAcceptanceRunner.run`（真 `DefaultZipExtractor` + `DefaultTrainingSetDBFactory` + `DefaultTrainingSetDataVerifier` + `DefaultFileSystemCacheManager`，喂入满足 `before >= 30 / monthly after >= 8` 的独立 v2 日历合成 zip）→ `TrainingSessionCoordinator.startNewNormalSession`」集成测试，证明下载验收与开局读取两处对 `TRAINING_SET_SCHEMA_VERSION == 2` 链路贯通。

### 4.3 双读取器校验升级（`DefaultTrainingSetReader.swift` & `PreviewTrainingSetReader.swift`）

生产读取器（`DefaultTrainingSetReader.swift`）与预览/测试镜像读取器（`PreviewTrainingSetReader.swift`）同步执行完全一致的 6 条边界校验，任一违反均抛 `AppError.persistence(.dbCorrupted)`：

1. **SQL 并列次序键（仅 `DefaultTrainingSetReader.swift:67`）**：
   `ORDER BY period, end_global_index, datetime`
   消除 `end_global_index == 0` 大量并列时 SQL 返回顺序无定义的风险。
2. **`.m3` 全局 tick 轴不变量（一条不放宽）**：
   - `globalIndex != nil && globalIndex == endGlobalIndex && endGlobalIndex == i`（0 起严格递增连续）；
   - `.m3` 内 `datetime` 严格递增；
   - `.m3` 缺失但 `result` 非空 → 拒；`result` 全空仍允许返回 `[:]`。
3. **非 `.m3` 的 `globalIndex` 必须为 `nil`（R03 不变量）**：
   `kline_trainer_modules_v1.4.md:2302` 规定「其它周期 `global_index` 恒 `NULL`」，双读取器必须校验 `period == .m3` 以外的每根 K 线 `c.globalIndex == nil`，非 `nil` 则拒为 `.dbCorrupted`。
4. **全周期 `datetime` 严格递增 + 非 `.m3` 单自然周期去重（`periodEnd` 严格递增）**：
   - 将原先只作用于 `.m3` 的 `datetime` 严格递增校验推广到**全部周期**；
   - 对所有非 `.m3` 周期，同时校验 `TrainingSetPeriodSemantics.periodEnd(datetime: c.datetime, period: period)` **严格递增**（确保 `daily` / `weekly` / `monthly` 每个自然日/周/月至多 1 根 K 线，杜绝如 `01-01` 与 `01-02` 同月双行在 `coverageEnd` 上塌缩）。
5. **分周期 `endGlobalIndex` 校验（上界精确反算 + 语义化下界保留）**：
   - 取消此前循环中对非 `.m3` 周期的 `endGlobalIndex <= prev` 严格递增拒绝（仅保留 `.m3` 的严格递增与连续性校验）；
   - 保留非 `.m3` 范围校验 `0 <= c.endGlobalIndex <= m3Max`；
   - **新增上界精确反算**：对每根非 `.m3` K 线，校验 `c.endGlobalIndex == TrainingSetPeriodSemantics.derivedEndGlobalIndex(datetime: c.datetime, period: period, m3Datetimes: m3Dts)`（拦截 `15m`/`60m` 晚标、`weekly` 落洞、非零取值改小造成的未来数据泄露等一切上界错位）；
   - **保留并按语义分流既有下界校验（codex R5-F1 + 收盘标注修正）**：
     - **开盘侧标注（`daily` / `weekly` / `monthly`）**：`let s = m3Candles.partitioningIndex { $0.datetime >= c.datetime }`，校验 `s <= c.endGlobalIndex`（拦截整根开盘晚于 `.m3` 末根或整根落入 `.m3` 时间缺口内的空周期）；
     - **收盘标注（`15m` / `60m`）**：
       - 若 `i == 0`（文件内首根保留行、无前驱）：覆盖区间视作 `(-∞, c.datetime]`，下界 `s = 0`（由 `0 <= c.endGlobalIndex` 保证）；
       - 若 `i > 0`（存在前驱 `prev = candles[i - 1]`）：覆盖区间为 `(prev.datetime, c.datetime]`，下界 `let s = m3Candles.partitioningIndex { $0.datetime > prev.datetime }`，校验 `s <= c.endGlobalIndex`。注：若整段 `(prev.datetime, c.datetime]` 全部早于 `m3[0].datetime`（纯轴前老历史），自然有 `0` 根 `.m3` 成分且 `s == 0 <= endGlobalIndex == 0`，**按设计放行**；仅当 `c.datetime >= m3[0].datetime` 且落入时间缺口或晚于 `m3.last` 致区间无 `.m3` 成分时，`s > endGlobalIndex` 拦截。
6. **非对称性与注释清理**：
   - **预览读取器非对称性（codex R2-F1）**：`DefaultTrainingSetReader` 依赖 SQL `ORDER BY` 保证输入按 `(end_global_index, datetime)` 排序（行为测试须构造插入乱序库验证 SQL 次序键确实生效）；而 `PreviewTrainingSetReader` 接收内存字典 `[Period: [KLineCandle]]` 且无 SQL 排序，非 `.m3` 周期 `datetime` 乱序/重复、重复日历桶、`endGlobalIndex` 篡改及非 `nil` `globalIndex` 均直接可达，必须配齐对应行为测试；
   - 清理两文件内所有过时的中文/英文「全周期严格递增」旧表述（`DefaultTrainingSetReader.swift:80, 146` 与 `PreviewTrainingSetReader.swift:59` `per-period strictly increasing endGlobalIndex`），写明允许非 `.m3` 在 `0` 上并列及精确反算依据。

### 4.4 `loadAllCandles()` 损坏缓存回收（`TrainingSessionCoordinator.swift` 全部 5 处）

`openReader` 层只在打开时捕获 `user_version` 与 `meta` 错误（拒绝档 A），而新索引校验在 `reader.loadAllCandles()` 内抛出（拒绝档 B 及残留在用户设备上的旧缓存）。5 处装载点必须全部按以下窄作用域模式处理 `isCorruptTrainingSet(error)`，**严禁将 catch 扩宽至 `app.sqlite` 数据解码**（`decodePosition` / `normalizedUniqueIds` / `ReviewLedger.state` / `loadRecordBundle` / `loadPending` / `loadReplay`，守住 §4.7f 红线）：

| # | 位置 | 流程 | 窄范围作用域与处置行为 |
|---|---|---|---|
| 1 | `startNewNormalSession`（`:270`） | 开新局 | 将 `loadAllCandles()` / `loadMeta()` / `maxTick(from:)` 并入候选循环的 `do/catch where isCorruptTrainingSet(error)`：先 `reader.close()`，再通过 `evictCorruptFileClearingMatchingSlots(file)` 调用 `clearMatchingSlots(forFilename:)` 原子清掉指向同文件名的 `pending_training` / `pending_replay` 槽（生产 `DefaultAppDB` 走单事务 `PendingSlotAtomicEvicting`；分离非事务仓储若双槽同时命中则在清空任一槽前 fail-closed 抛错以保零半态；遇到瞬态 DB 错误则跳过删文件以保可重试）后 `try? cache.delete(file)` 并重试下一候选；耗尽抛 `AppError.trainingSet(.fileNotFound)` |
| 2 | `resumePending`（`:310`） | 续训 | 在 `decodePosition` / `normalizedUniqueIds` **之前**单独包裹 `loadAllCandles()` + `maxTick(from:)`（已缺失文件仍保留入口 `.fileNotFound`）；若 `openReader` 或 `loadAllCandles()` 命中 `isCorruptTrainingSet`：先 `reader.close()`（若已开）、**先原子清除同文件名槽 `try clearMatchingSlots(forFilename: file.filename)`**（覆盖双槽同指一坏文件）、再 `try? cache.delete(file)`、返回 `nil`；`AppRouter.continueTraining()` 在 `nil` 出口调用 `loadHome()` 刷新首页 |
| 3 | `buildReviewEngine`（`:497`） | 复盘 / 续复盘 | 在 `clearWorking` / `TrainingEngine.make` / `ReviewLedger.state` **之前**单独包裹 `loadAllCandles()` + `loadMeta()`；若命中 `isCorruptTrainingSet`：先 `reader.close()`（若已开），再 `evictCorruptFileClearingMatchingSlots(file)`（原子清双槽后再删文件，瞬态 DB 错则保留不删），抛出 `AppError.persistence(.dbCorrupted)`（`app.sqlite` 中的 `record` 保留不删）；`AppRouter.review(id:)` 捕获错误时先通过 `refreshHomePreservingSnapshotOnError()` 刷新首页（若刷新失败保留上一合法快照，不覆盖路由错误）再 `setError(error)` |
| 4 | `replay`（`:575`） | 重演 | 同复盘：单独包裹 `loadAllCandles()` + `loadMeta()` + `maxTick(from:)`；若命中 `isCorruptTrainingSet`：先 `reader.close()`（若已开），再 `evictCorruptFileClearingMatchingSlots(file)`，抛出 `AppError.persistence(.dbCorrupted)`（`record` 不删）；`AppRouter.replay(id:)` 捕获错误时先通过 `refreshHomePreservingSnapshotOnError()` 刷新首页再 `setError(error)` |
| 5 | `resumePendingReplay`（`:901`） | 续重演 | 该处已单独用 `do` 包裹 `openReader` 与 `loadAllCandles()` + `maxTick(from:)`（位于 `normalizedUniqueIds` 之前）：若命中 `isCorruptTrainingSet(error)` → 先 `reader.close()`（若已开）、**先原子清除同文件名槽 `try clearMatchingSlots(forFilename: file.filename)`**（覆盖双槽同指一坏文件）、再 `try? cache.delete(file)`、返回 `nil`；其它非训练组损坏仍走原关闭并上抛分支 |

- **必配测试**：
  - `startNewNormalSession` 须分别测两条：**① 确定性先挑坏文件（拒绝档 B）→ 自动删坏缓存并切到健康第二个候选开局成功**；**② 仅有坏文件时删光后耗尽抛 `.trainingSet(.fileNotFound)`**；
  - `resumePending`、`buildReviewEngine`、`replay`、`resumePendingReplay` 各喂拒绝档 B 验证各自清理/上抛行为；
  - 2 条安全红线测试：① `loadAllCandles()` 成功后 `app.sqlite` 解码损坏（如 `positionData` 损坏 / `ReviewLedger.state` 不符）不得删除完好的训练组缓存；② `app.sqlite` 永不自动删除。

### 4.5 消费方全量核查与适配

对全仓所有消费 `endGlobalIndex` 与 `datetime` 的路径核查如下：

#### 4.5.1 `PartialAggregateCandle.swift`、`RenderStateBuilder.swift` 与 `TrainingEngine.armPanelForDrawing`
- **`PartialAggregateCandle.synthesize(original:previousCandle:m3:tick:)`**（`previousCandle: KLineCandle? = nil`）：
  - **收盘标注（`15m` / `60m`）**：
    - `let rawStart = previousCandle.map { prev in m3.partitioningIndex { $0.datetime > prev.datetime } } ?? 0`（精确对应 `(prev.datetime, original.datetime]`：轴上等价 `prev.endGlobalIndex + 1`；若 `prev` 在轴前被 clamp 为 `0` 且 `prev.datetime < m3[0].datetime`，得 `0` 不丢 `m3[0]`，保留 R1-H1 免疫性）；
    - **直调一致性校验（防止绕过读取器的损坏收盘标签透传进 HUD）**：
      ```swift
      let isConsistentCloseLabel = rawStart <= tick
          && m3.indices.contains(original.endGlobalIndex)
          && original.datetime >= m3[original.endGlobalIndex].datetime
          && (original.endGlobalIndex + 1 == m3.count
              || original.datetime < m3[original.endGlobalIndex + 1].datetime)
      ```
      该式对一切合法进行中收盘 K 线（`endGlobalIndex > tick`，含落在 `m3.count - 1` 的末日收盘缺失情形）恒为 `true`，故 `start = rawStart`、输出 `datetime = original.datetime`（消除进行中 → 完成的时间戳跳变）；而对与声明 `endGlobalIndex` 矛盾的损坏直调（如 `PartialAggregateCandleTests.swift:92` 传入 `datetime = 999_999, endGlobalIndex = 7, tick = 5`），`isConsistentCloseLabel == false` → fail-closed 退回 `start = tick`、`constituents = m3[tick...tick]`、`datetime = constituents.first!.datetime`（即 `m3[tick].datetime`），完整保留该既有安全单测；
  - **开盘侧标注（`daily` / `weekly` / `monthly`）**：
    - `let rawStart = m3.partitioningIndex { $0.datetime >= original.datetime }`（天然免疫 `select_period_window` 删除跨界周）；
    - 若 `rawStart <= tick`：`start = rawStart`、输出 `datetime = original.datetime`；若 `rawStart > tick`（未开始或越界坏数据直调）：fail-closed 退回 `start = tick`、`datetime = constituents.first!.datetime`（`m3[tick].datetime`）；
  - **共通字段**：保留溢出安全 `volume` 累加、指标与 `amount` 为 `nil`、`globalIndex: nil`、`endGlobalIndex: tick`。
- **跨界周洞（`weekly` gap）与 `tick == 0` 轴前 `0` 并列渲染保护（`RenderStateBuilder.swift` + `TrainingEngine.armPanelForDrawing`，仅改 K 线/视口/标记逻辑，零触碰画线段）**：
  - 在 `RenderStateBuilder` 新增 `effectiveCurrentCandleIndex(candles:tick:m3:) -> Int?`（并让 `currentCandleIndex(candles:tick:m3:)`、`makeViewport`、`visibleCandleRange`、`offsetBounds(engine:...)`、`PanLinkage`、`TrainingEngine.applyPinch`、`TrainingEngine.armPanelForDrawing` 接受或传入 `m3: [KLineCandle]? = nil`，生产路径统一传入 `allCandles[.m3]`）：
    1. 当传入有效 `m3`（`m3.indices.contains(tick)`）时：按 §3 #6 先用 `coverageEnd >= m3[tick].datetime` 找到候选 `candidateIdx`；若 `candidateIdx < candles.count` 且 `candleHasStarted(at: candidateIdx, in: candles, m3: m3, tick: tick)` 为真，返回 `candidateIdx`；若为假（跨界周洞或开盘前），`candidateIdx > 0` 返回 `candidateIdx - 1`（停在洞前最后一根已完成周线 `w0`，因 `w0.endGlobalIndex < tick`，`make()` 绝不合成未来 `w1`），`candidateIdx == 0` 返回 `nil`；若 `candidateIdx == candles.count`，返回 `candles.count - 1`；
    2. 当 `m3 == nil`（无 `.m3` 参数的传统单测）：保留 `min(candles.partitioningIndex { $0.endGlobalIndex >= tick }, candles.count - 1)`；
  - 若 `effectiveCurrentCandleIndex` 返回 `nil`：
    - `RenderStateBuilder.make` 直接返回 `.empty`；
    - `RenderStateBuilder.visibleCandleRange` 返回 `0..<0`；
    - `RenderStateBuilder.makeViewport` / `offsetBounds` 返回零几何安全退化态（不越界）；
  - 在 `RenderStateBuilder.make` 的 `:41` 传入 `previousCandle: currentIdx > 0 ? candles[currentIdx - 1] : nil`；
  - **`TrainingEngine.armPanelForDrawing`（`TrainingEngine.swift:1110`）**：调用 `RenderStateBuilder.visibleCandleRange(..., m3: allCandles[.m3])` 时补充传入 `m3`，确保锁定的画线可视范围快照与 `RenderStateBuilder.make` 渲染一致（如 `monthly` 在 `tick == 0` 时同为 `0..<3` 而非错退 `0..<1`），不修改任何画线逻辑；
  - **Pinch 安全守卫（`TrainingEngine.swift:1016-1025`）**：在 `applyPinch` 的 `.freeScrolling`/`.drawing` 分支中，先校验 `guard let cIdx = RenderStateBuilder.effectiveCurrentCandleIndex(candles: candles, tick: tick.globalTickIndex, m3: allCandles[.m3]) else { return }` 且 `guard vp.geometry.candleStep.isFinite, vp.geometry.candleStep > 0 else { return }`，再调用 `PinchZoomModel.rezoomOffset`，避免空当前 K 线或 `.empty` 视口除以零。

#### 4.5.2 `PanLinkage.swift` 与 `TrainingEngine.swift:802-814`
- **改按 `TrainingSetPeriodSemantics.coverageEnd(candle:m3:)` 对齐**（保持下界查找方向 `>=` —— codex R7-F2）：
  - `PanLinkage.rightEdgeCoverageEnd(offset:candles:m3:rawVisible:bounds:tick:) -> Int64?`：经 `effectiveCurrentCandleIndex(candles:tick:m3:)` 与现有 `geometryCore` 计算右缘可见候选 `idx`，返回 `TrainingSetPeriodSemantics.coverageEnd(candle: candles[idx], m3: m3)`；**当 `candles` 为空或 `effectiveCurrentCandleIndex` 为 `nil`（leader 尚无任何已开始 K 线）时返回 `nil`（⛔ 绝不返回 epoch `0`）**；
  - `PanLinkage.followerOffset(targetCoverageEnd:candles:m3:rawVisible:bounds:tick:) -> CGFloat`：
    1. 取 `guard let currentIdx = RenderStateBuilder.effectiveCurrentCandleIndex(candles: candles, tick: tick, m3: m3)`（无则返回 `0`）；
    2. 在 `candles` 中以 `partitioningIndex { TrainingSetPeriodSemantics.coverageEnd(candle: $0, m3: m3) >= targetCoverageEnd }` 做下界查找并越界钳制 `targetIdx = min(rawTargetIdx, candles.count - 1)`；
    3. 按 `wholeShift = currentIdx - targetIdx` 算 `raw = CGFloat(wholeShift) * ob.candleStep`，经 `[ob.minOffset, ob.maxOffset]` 钳制（M1 安全网）。
  - `TrainingEngine.propagateLinkage(fromLeader:)`（`:802-814`）：`guard let targetCoverageEnd = PanLinkage.rightEdgeCoverageEnd(...) else { return }`，当 leader 尚无已开始 K 线时完全 no-op，绝不把 follower 拖回最老历史；
  - 同步更新 `PanLinkageTests.swift`、`TrainingEnginePanLinkageTests.swift` 及 `TrainingEngineDrawingSessionTests.swift`（仅修改 `:611-618` 与 `:639-646` 两处 `PanLinkage` 调用，**不修改或削弱原有对齐断言**）：其中 `TrainingEnginePanLinkageTests.swift:104-135`（`makeCrossEngine` + `crossPeriodEngineAligns`）须将 `.m15` 夹具的 `datetime` 改为 `all[.m3]![end].datetime` 并置 `globalIndex = nil`，保留 `#expect(e.lowerPanel.offset > 0)`、`#expect(e.lowerPanel.offset < e.upperPanel.offset)` 及基于 `coverageEnd` 单位的 5 根对齐容差断言（`loCov >= upCov && loCov - upCov <= 5 * 180`）。

#### 4.5.3 `MarkersLayout.swift`、`KLineRenderState.swift`、`KLineView.swift`、`KLineView+Markers.swift` & `TrainingEngine`
- **消除双重查找（`KLineView+Markers.swift:19`）与跨界周洞/`tick == 0` 误挂**：
  - `MarkersLayout.findCandleIndex(for:in:m3:)` 与 `markerPlacements(mapper:markers:candles:m3:)` 增加可选参数 `m3: [KLineCandle]? = nil`（默认 `nil` 兼容现有纯切片单测）；
  - 当 `m3` 非空且 `m3.indices.contains(marker.globalTick)` 时，按 §3 #6 用 `coverageEnd >= m3[marker.globalTick].datetime` 查找候选 `idx`，并校验 `candleHasStarted(at: idx, in: candles, m3: m3, tick: marker.globalTick)`：若不覆盖（如交易发生在被删周洞内，或 `tick == 0` 时跳过了已结束的 `0` 桶轴前历史并精确命中覆盖 `m3[0]` 的月份），分别返回 `nil` 或正确索引 `idx`；
  - **透传已解析下标至 `KLineView` / `KLineView+Markers`**：
    - 在 `KLineRenderState.swift` 新增 `public struct ResolvedMarker: Equatable, Sendable { public let candleIndex: Int; public let direction: TradeDirection }`（其中 `candleIndex` 为 `candles` / `visibleCandles` 的 base-indexed 下标），声明属性 **`public let resolvedMarkers: [ResolvedMarker]?`**（⛔ 不写属性行内 `= nil` 初值），并在 `KLineRenderState.init(...)` 末尾增加带默认值的参数 **`resolvedMarkers: [ResolvedMarker]? = nil`** 赋值 `self.resolvedMarkers = resolvedMarkers`（保持 `KLineRenderState.empty` 及既有构造调用源码兼容）；
    - `RenderStateBuilder.make` 在构造 `KLineRenderState` 时用完整 `candles` 与 `m3` 解析 `engine.markers`：必须先校验 `marker.globalTick <= tick`（防止 Review 模式下预加载的未来成交标注落到当前可见的进行中聚合 K 线上导致提前泄露），再仅保留 `findCandleIndex(for: marker, in: candles[...], m3: m3)` 命中且落入 `slice.indices` 内的标记为 `resolvedMarkers`（同时 `markers` 字段原样透传）；
    - 在 `MarkersLayout` 提供共用的坐标投影 helper（如 `resolvedPlacements(mapper:resolvedMarkers:candles:)`）；`KLineView+Markers.swift:13-22` 为 `drawMarkers(ctx:viewport:mapper:markers:resolvedMarkers:candles:)` 增加带默认值参数 `resolvedMarkers: [ResolvedMarker]? = nil`（保持 `NodeDragPixelEvidenceTests.swift:173-185` 等既有直调源码兼容，不修改该测试）：先校验 `!candles.isEmpty`，当 `let resolved = resolvedMarkers` 时直接用 `MarkersLayout.resolvedPlacements(mapper: resolvedMarkers: resolved, candles: candles)` 计算点位（若 `resolved.isEmpty` 则直接返回，**绝不回退** `MarkersLayout.markerPlacements`，也不在无 `m3` 条件下重跑 `endGlobalIndex >= tick` 查找）；仅当 `resolvedMarkers == nil` 时才在 `!markers.isEmpty` 条件下回退 `MarkersLayout.markerPlacements(...)`；
    - `KLineView.swift:143-144`（生产绘制派发点）向 `drawMarkers` 补充传入 `resolvedMarkers: renderState.resolvedMarkers`（仅修改该 2 行调用，绝不触碰任何画线/节点行）。
- **`TrainingEngine`**：
  - `.m3` 轴检查（`:159`, `:278`, `:738-756`）不受非 `.m3` 放宽影响；
  - `stepsForPeriod`（`:545-551`）使用严格 `> current`，在 `0` 桶并列下天然跳过全部 `<= current` 根；
  - `candleDatetime(atTick:)` / `price(in:atTick:)` 仅查 `.m3`，不受影响。

#### 4.5.4 `DebugFixtureData.swift` 与全量既有测试夹具/调用方迁移清单
- **`DebugFixtureData.make(m3Count:beforeM3Count:)`**：
  1. `m3` 序列按**真实 A 股交易日历（Asia/Shanghai，跳过周六周日）**生成：每交易日 80 根 `3m`（`09:33..11:30` 40 根 + `13:03..15:00` 40 根）；
  2. `m15`（每 5 根 `m3`）、`m60`（每 20 根 `m3`）按**收盘标注**取每组末根 `m3.datetime` 与末根下标；
  3. `daily`、`weekly`、`monthly` 按**真实日历周期（Asia/Shanghai）**切组并取交易日 `00:00` 为 `datetime`，用 `TrainingSetPeriodSemantics.derivedEndGlobalIndex(...)` 对齐 `endGlobalIndex`；
  4. 为继续满足 `AppContainerDebugSeedTests` 的满载渲染前提（全 6 周期 `>= defaultVisibleCount(80)` 且 `.m60`/`.daily >= maxVisibleCount(240)`，同时 `fullLoadM3Count = 19,200` 保持不变），为 `weekly` 与 `monthly` 补足**轴前历史**（`end_global_index == 0`，各自按真实日历回溯至 `>= 80` 根），使 debug seed 与真实 v2 QMT 产物形态（大量轴前 `0` 桶 + 真实日历）完全同构；
  5. **派生 `records` 年月**：`TrainingRecord` 的 `startYear` / `startMonth` 改为调用 `TrainingSetPeriodSemantics.startYearMonth(from: meta.startDatetime)` 派生，移除硬编码的 `2023` / `11`；
  6. `DebugFixtureDataTests.swift` 更新针对旧伪 span 模型的断言，并新增**满载写入 → 读取 → 开局烟测**（`DebugTrainingSetWriter.write` → `DefaultTrainingSetDBFactory.openAndVerify(expectedSchemaVersion: TRAINING_SET_SCHEMA_VERSION)` → `DefaultTrainingSetReader.loadAllCandles()` → `TrainingSessionCoordinator.startNewNormalSession`）。
- **其余全量测试夹具与调用方迁移（保持所有既有行为断言不削弱）**：
  - `TrainingSetSQLiteFixture.swift`（默认 `userVersion = 2`、默认合法 v2 日历蜡烛）与 `TrainingSetSQLiteFixtureTests.swift:23`（默认版本号断言改 `2`）；
  - `DefaultTrainingSetDBFactoryTests.swift`（`:67-71` 及所有非 `.versionMismatch` 用例改为 `TRAINING_SET_SCHEMA_VERSION` / `2`；仅 `.versionMismatch` 测试保留显式 `userVersion = 1` 对 `expectedSchemaVersion: 2`）；
  - `TrainingSessionPersistenceTests.swift:11-25`（`validCandles` 改为非 `.m3` 的 `globalIndex = nil`、`.m60` 收盘标注、合法 v2 日历时间戳，及 `cachedFile` `schemaVersion = TRAINING_SET_SCHEMA_VERSION`）及其全部下游引用测试（`PersistenceIntegrationFixtures.swift`、`AppRouterTests.swift`、`CoordinatorReplayPersistenceTests.swift`、`ReviewPersistenceTests.swift`、`TrainingSessionCoordinatorConstructionTests.swift`、`TrainingSessionCoordinatorTests.swift`、`TrainingSessionStartTickIntegrationTests.swift`、`CoordinatorCapitalIntegrationTests.swift`、`CoordinatorDefaultStylePersistTests.swift`、`CoordinatorLossyPreserveTests.swift`）；
  - `DefaultTrainingSetReaderTests.swift`、`PreviewTrainingSetReaderTests.swift`（含 `:234` 注释同步改为仅限 `.m3`）、`HappyPathIntegrationTests.swift`、`DownloadAcceptanceRunnerIntegrationTests.swift`（`verifierValidCandles` 与测试 `meta.schemaVersion`）、`AppContainerDebugSeedTests.swift`；
  - **直接绕过读取器的引擎/预览/合成测试夹具**：
    - `TrainingEngine.swift:1731-1745`（`previewCandles()`：`.m60` 改为收盘时刻 `end` 且非 `.m3` 的 `globalIndex = nil`）；
    - `RenderStateBuilderTests.swift`（`:837-870` `aggregateEngine`、`:933` 非零基 `.m60` 夹具、`:966` `.m15` 夹具、`:1295-1312` `makeAggregateDivergenceEngine`：日内聚合时间戳改用收盘标注、`globalIndex = nil`，保留全部 OHLC / 不泄漏未来 / `priceRange` / base 索引断言）；
    - `PartialAggregateCandleTests.swift`（`multiM3`、`singleM3`、`datetimeStartImmuneToClampedPredecessor`、`startWithinTick`、`volumeOverflowSaturates` 改为符合收盘标注与 `previousCandle` 语义；`malformedAggregateDatetimeClampsNoTrap` 原样保留断言 `s.datetime == 5 * 180`）；
    - `TrainingEngineCoreTests.swift:182`（`.m60` 夹具）、`TrainingEngineInteractionTests.swift:198-199`（`.m15`/`.m60` 夹具）、`PanLinkageTests.swift` 及 `TrainingEnginePanLinkageTests.swift:104-135`（`.m15` `datetime = all[.m3]![end].datetime` 与 `globalIndex = nil`）。

---

## 5. 跨端共用 Fixture 闭环与顶层版本收敛

### 5.1 接入切片一跨端共用 fixture（禁止另造）

在 `KlineTrainerPersistenceTests` 新增跨端接缝测试（如 `CrossEndContractFixtureIntegrationTests.swift`），直接读取仓库已提交的 `tests/contract-fixtures/training-set/999002.SZ_1774972800.zip`（**原封不动保留该 47 行压缩包**，经 `#filePath` 定位仓库根目录）：

1. **禁止写死 `content_hash`**：现场读取 zip 字节计算 IEEE CRC32（匹配 `tests/contract-fixtures/training-set/README.md` 约束）；
2. **完整生产读取链路**：
   `DefaultZipIntegrityVerifier.verify` → `DefaultZipExtractor.extract`（验证解出 `999002.SZ_1774972800.db`）→ `DefaultTrainingSetDBFactory.openAndVerify(expectedSchemaVersion: TRAINING_SET_SCHEMA_VERSION)` → `DefaultTrainingSetReader.loadMeta()` & `loadAllCandles()` → `DefaultFileSystemCacheManager.store` → `TrainingSessionCoordinator.startNewNormalSession` 开局成功（注：47 行压缩样本刻意低于 `DefaultTrainingSetDataVerifier.verifyNonEmpty` 的 `before >= 30` 门槛；完整 6 关含真 `verifyNonEmpty` 的下载验收 → 开局测试由 §4.2 的独立 v2 合成 zip 覆盖）；
3. **防空转 + 手写期望断言**：
   - 断言 `monthly` 中 `endGlobalIndex == 0` 行数 `>= 2`（防样本退化）；
   - 逐周期手写断言 `endGlobalIndex` 向量与 `README.md` 一致：`3m [0...23]`、`15m [3,5,9,11,15,17,21,23]`、`60m [5,11,17,23]`、`daily [0,5,11,17,23]`、`weekly [0,5]`、`monthly [0,0,17,23]`，且 `meta` 匹配 `("999002.SZ", "跨端契约样例", 1774972800, 1775059199)`；
   - 同步在 `PreviewTrainingSetReader` 跑同一组加载自该 fixture 的蜡烛并断言放行。

### 5.2 顶层 `CONTRACT_VERSION` 收敛 bump 与守卫升级

- **目标版本号策略**：在合入时按 `main` 当前顶层号 `+1`（当前 `origin/main` 为 `"1.15"`，故本分支同步至 `"1.16"`；若合入前有其它 PR 先占用 `"1.16"`，则同步顺延至下一顺位号）。

| # | 文件位置 | 改动内容 |
|---|---|---|
| 1 | `ios/Contracts/Sources/KlineTrainerContracts/Models/Models.swift:7` | `public let CONTRACT_VERSION = "1.16"` |
| 2 | `backend/qmt_pilot_db.py:827` | `CONTRACT_VERSION = "1.16"`（连带后果：带旧版本号的既有 pilot 库将被闸 1 拒，需 `--reset` 重建） |
| 3 | `ios/Contracts/Tests/KlineTrainerContractsTests/ModelsTests.swift:7-8`、`RenderStateBuilderTests.swift:1238, 1260` | 期望值与测试描述同步至 `"1.16"` |
| 4 | `ios/Contracts/Tests/KlineTrainerPersistenceTests/M01MatrixSyncGuardTests.swift:52, 64-82` | `:52` 断言改 `"1.16"`；`:64-82` 解析器自检样本刷新为 `"1.15"` → `"1.16"` |
| 5 | `docs/governance/m01-schema-versioning-contract.md` | `:29` 矩阵顶层 cell 改 `"1.16"`；`:31` 撤除训练组行末尾过渡态标注；追加 `"1.15"` → `"1.16"` bump 记录（A 类：读取端语义对齐与跨端 `.db`/v2 支持收敛，三套存储 sub-version 与 Swift 模型版本均不再新增 bump） |
| 6 | `kline_trainer_modules_v1.4.md` | 撤除 `:146`、`:1882`、`:2239` 三处过渡态标注，保留值 `2` 与 `:2302` R03 新表述 |
| 7 | `backend/tests/test_frozen_contract_texts.py` | 升级为**三方收敛守卫** + **全 `ios/` 中英双语旧表述禁令**（见下） |

**各守卫真实担保面说明**：
- `backend/tests/test_qmt_pilot_db.py:830-835`：担保 Python `CONTRACT_VERSION` 与 Swift `Models.swift` 字面值**跨语言相等**（不钉死绝对号 `"1.16"`）；
- `M01MatrixSyncGuardTests.swift`：担保 `m01` 矩阵表格标定行真的等于目标版本（且对 bump 记录引用块免疫）；
- `ModelsTests.swift` / `RenderStateBuilderTests.swift`：把 Swift `CONTRACT_VERSION` 常量钉死在目标字面值；
- **`backend/tests/test_frozen_contract_texts.py` 升级细则**：
  1. **守卫①作用域扩到整个 `ios/`（含 `Tests/`）且中英双语全扫**：将 `REPO_ROOT / "ios"`（扫描全部 `.swift` 文件，跳过 `.build/` 目录）纳入 `_SCOPE_DIRS`。匹配规则同时覆盖中文 `严格递增` 与英文 `strictly increasing`（大小写不敏感），并覆盖全部 4 种字段拼写（`global_index`、`end_global_index`、`globalIndex`、`endGlobalIndex`）——凡同行（或相邻连续注释行组）同时出现严格递增字样与上述任一索引字段名，且非「改写后的全契约新表述（同时点名 `其它周期` 与 `允许重复`）」且非「明确限定仅作用于 `.m3` 轴的合法校验」，一律判红（显式抓出 `PreviewTrainingSetReader.swift:59`、`DefaultTrainingSetReader.swift:80, 146` 与 `PreviewTrainingSetReaderTests.swift:234`）。守卫自测须分别验证：中文旧表述、`per-period strictly increasing endGlobalIndex` 英文旧表述、`globalIndex must be strictly increasing` Swift 拼写旧表述均变红，且 `.m3` / `datetime` / `ticket_index` / 线宽合法表述均放行；
  2. **守卫②升级为三方收敛守卫**：
     - 断言 `kline_trainer_modules_v1.4.md` 三处（`:146`, `:1882`, `:2239`）与 `m01-schema-versioning-contract.md`（`:31`）值均等于从后端 DDL 解析出的 `2`，且**全部 4 处均不再包含旧过渡态标注字样**（`_TRANSITION_NOTE` 命中数为 `0`）；
     - 断言后端 `training_set_schema_v1.sql` 为 `PRAGMA user_version = 2;`、`generate_training_sets.py` 具有 `^SCHEMA_VERSION = 2\b` **且** `_TRAINING_SET_DDL` 内可执行 SQL 行 `^PRAGMA user_version = 2;`（用行首正则 `re.M` 锚定可执行 DDL 语句 `:370`，不再用裸子串避免命中 `:365` 注释造成假绿）；
     - 断言 App 侧 `DownloadAcceptanceRunner.swift` 为 `public let TRAINING_SET_SCHEMA_VERSION = 2\b`，且 `TrainingSessionCoordinator.swift` 调用 `expectedSchemaVersion: TRAINING_SET_SCHEMA_VERSION`（不存在 `expectedSchemaVersion: 1`）。

---

## 6. 判别力要求与验证门禁

### 6.1 核心判据与防假绿测试覆盖清单

| 编号 | 校验目标 / 场景 | 必须覆盖的正/负向测试点 |
|---|---|---|
| V1 | `.m3` 严格性 & 非 `.m3` `globalIndex == nil` | `.m3` `endGlobalIndex` 重复、`globalIndex != endGlobalIndex`、缺口或 `datetime` 非严格递增 → `.dbCorrupted`；非 `.m3` 的 `globalIndex != nil`（其余字段合法）在双读取器均判 `.dbCorrupted` |
| V2 | 非 `.m3` 上界精确反算 & 单日历桶 | 拒绝档 B（`user_version = 2` + `15m`/`60m` 旧公式、`endGlobalIndex` 改小致未来泄露、跨界 K 线误标 `0`、洞前周线错落洞内）在双读取器均判 `.dbCorrupted`；手写 `15m`/`60m` 期望测试证明不与生成器共享错公式；同日历桶双行（如 `monthly` 同月两日 `01-01`/`01-02` 在正索引 `1` 并列）在双读取器均判 `.dbCorrupted` |
| V3 | 周期语义化下界保留 | **正向**：① 合法非对齐网格收盘标注 K 线（`m3=[10:24, 10:27, 10:33]`、`prev=10:15`、`c=10:30`、`egi=1`）放行；② 纯轴前收盘标注（`i > 0`、`c.datetime < m3[0].datetime`、`endGlobalIndex == 0`）按设计放行；**负向**：开盘侧整根晚于 `m3.last` 或落入 `m3` 时间缺口内、以及收盘标注 `i > 0` 且 `c.datetime >= m3[0].datetime` 但 `(prev.datetime, c.datetime]` 内无任何 `m3` 成分 → 双读取器均判 `.dbCorrupted` |
| V4 | 全周期 `datetime` 严格递增 & SQL 次序键 | 非 `.m3` 周期 `datetime` 乱序/重复 → `PreviewTrainingSetReader` 判 `.dbCorrupted`；SQLite 插入顺序与 `datetime` 升序相反且 `end_global_index` 同为 `0` → `DefaultTrainingSetReader` 因 `ORDER BY period, end_global_index, datetime` 仍按正确时间序读出 |
| V5 | Zip 扩展名契约 | 单个 `.db` 与单个 `.sqlite`（含大写 `.DB`/`.SQLITE`）放行；`.txt`、`.db` + `.sqlite` 双文件、`.db` + sidecar → `.unzipFailed` |
| V6 | 版本闸 vs 内容校验分层 | 拒绝档 A（v1 包）→ `.trainingSet(.versionMismatch(expected: 2, got: 1))`；拒绝档 B（v2 + 旧公式）→ `.persistence(.dbCorrupted)`；独立 v2 日历合成 zip 跑通 6 关真管道 `DownloadAcceptanceRunner.run` → `TrainingSessionCoordinator.startNewNormalSession` |
| V7 | 5 处 `loadAllCandles()` 损坏缓存回收 & 安全红线 | `startNewNormalSession` 分两条测（**确定性先坏后好切到第二候选开局** + **全坏删光耗尽抛 `.fileNotFound`**）；`resumePending`、`buildReviewEngine`、`replay`、`resumePendingReplay` 各喂拒绝档 B 均删除坏缓存并走对各自恢复出口；`loadAllCandles()` 成功后 `app.sqlite` 解码损坏 → 训练组缓存不被删、`app.sqlite` 不被删 |
| V8 | `PartialAggregateCandle`、跨界周洞/`tick == 0` 渲染、绘制标记与空面板保护 | `15m`/`60m` 跨午休/跨日成分正确、前驱被 clamp 到 `0` 不丢 `m3[0]`、进行中 → 完成 `datetime` 不跳（违反 `isConsistentCloseLabel` 或 `rawStart > tick` 的损坏直调仍 fail-closed 返回 `m3[tick].datetime`）；以下三条 UIKit 真绘制回归测试（`#if canImport(UIKit)`）**均放入 `KlineTrainerContractsTests`** 并按 §6.2 #2 同步 Catalyst 基线，且**全部由 `RenderStateBuilder.make` 生成状态经生产入口 `KLineView.draw(_:)` 驱动**（覆盖 `KLineView.swift:143-144` 派发，同时保持 `NodeDragPixelEvidenceTests.swift:173-185` 原样不动）：① **`tick == 0` 回归**：`999002.SZ` `monthly [0, 0, 17, 23]` 形态下，渲染可见最新根为 `2026-03`（下标 `2`），`armPanelForDrawing` 锁定可视范围为 `0..<3`（与渲染一致），经 `KLineView.draw(_:)` 验证 `globalTick == 0` 标记圆点落锚在 `2026-03` 而非 `2026-01`；② **Review 模式提前泄露回归**：以 Review 模式预加载包含 `globalTick == 5` 成交标记的会话，推进至 `tick == 3`（进行中聚合根完整 `endGlobalIndex == 7`）时经 `KLineView.draw(_:)` 采样锚点像素确认 `globalTick == 5` 标记不可见，推进至 `tick == 5` 后正确显示；③ **周洞回归**：洞前 `w0` 与洞后 `w1` 并存且 `tick` 落在被删周内 → `RenderStateBuilder.make` 停留 `w0`、不合成未来 `w1`；另设独立可见 `w1` 绘制回归，推进 `tick` 使 `w0` 与 `w1` 同时落入可视 `slice`，`engine.markers` 按序放入**先合法 `w1` `.buy`（红点）+ 最后洞内 `.sell`（绿点）异向标记**，经 `KLineView.draw(_:)` 采样 `w1` 收盘锚点仍为 `.buy` 红点（防 `KLineView+Markers.swift:33-48` 同锚覆盖假绿），并附反向对照（如沿 `resolvedMarkers == nil` 回退路径传同组标记镜像 `NodeDragPixelEvidenceTests.swift:173-185` 对照模式，在 TDD 阶段实证去掉周洞归属检查时最后 `.sell` 绿点确会覆盖 `w1` 锚点变绿从而使主测试变红）；**无已开始 K 线空面板回归**：拖/捏合无已开始 K 线面板时，各面板 `offset` 不变且有限（无 NaN/Inf/跳回最老历史） |
| V9 | `PanLinkage` 覆盖结束对齐 | 非并列跨周期与原 tick 规则逐点一致；大量 `endGlobalIndex == 0` 并列同周期往返不塌缩；跨周期老历史联动落到时间对齐 K 线；边界不对齐（15m → 60m）按 `>=` 选中包含该时刻的粗 K 线；越界钳制首/末根；**合法轴前 `0` 并列**与**洞前 `w0` 对齐**；leader 无已开始 K 线时 `rightEdgeCoverageEnd == nil` 且 `propagateLinkage` 不移动 follower |
| V10 | 跨端共用 fixture、`DebugFixtureData` 烟测与收敛守卫 | 直接加载 `tests/contract-fixtures/training-set/999002.SZ_1774972800.zip`（禁止另造）过解压/打开/读取/入库/开局；`DebugFixtureData` 满载写库 → `openAndVerify(v2)` → `loadAllCandles()` → 开局烟测且 `records` 年月与 `meta.startDatetime` 一致；`test_frozen_contract_texts.py` 对全 `ios/`（含 `Tests/`）中英旧表述与 `globalIndex`/`endGlobalIndex` 四拼写违规、任一方版本退回 `1`（含仅回滚可执行 `PRAGMA`）或残留过渡态标注均变红 |

### 6.2 必过构建与测试门禁

1. Host Swift 测试：`swift test --package-path ios/Contracts`（含全量迁移后 `DefaultTrainingSetDBFactoryTests`、`TrainingSetSQLiteFixtureTests`、`TrainingSessionPersistenceTests`、`RenderStateBuilderTests`、`PartialAggregateCandleTests`、`PanLinkageTests`、`TrainingEnginePanLinkageTests`、`TrainingEngineCoreTests`、`TrainingEngineInteractionTests` 等全部已有测试断言绿）；
2. Mac Catalyst 测试构建与基线同步门禁（对齐 `.github/workflows/catalyst-build.yml:50-82` 与 `.github/scripts/catalyst-gate.test.sh:65-79,620-628`）：
   - 将 V8 `#if canImport(UIKit)` 绘制回归测试放入 `KlineTrainerContractsTests`；
   - 通过 `python3 .github/scripts/uikit-expected-tests.py > .github/scripts/catalyst-uikit-baseline.txt` 同步 UIKit 测试清单基线；
   - 在 `ios/Contracts` 执行真实 Catalyst 测试构建：`xcodebuild test -scheme KlineTrainerContracts-Package -destination 'platform=macOS,variant=Mac Catalyst' -only-testing:KlineTrainerContractsTests -derivedDataPath /tmp/derived -resultBundlePath /tmp/catalyst.xcresult 2>&1 | tee /tmp/catalyst-build.log`；
   - 用该次真实 Catalyst 输出同步签入仓库的活基线 fixture：`.github/scripts/fixtures/pass-main-current.log`（从真实日志逐行重裁，禁手打伪造行）、`.github/scripts/fixtures/all-passed.tests.json`（由真实 `.xcresult` 导出）、若总用例数越出 G7 ±30 容差则同步 `.github/scripts/catalyst-total-baseline.txt`，并同步 `.github/scripts/catalyst-gate.test.sh:620-628` 的活基线回显总数断言；
   - 验证 `bash .github/scripts/catalyst-gate.test.sh` 与 `bash .github/scripts/catalyst-gate.sh /tmp/catalyst-build.log` 全部通过（exit 0）；
3. iOS App 构建校验（对齐 `.github/workflows/app-build.yml:41-52`，job 显示名为 `iOS app build-for-running on macos-15`、实际执行 `xcodebuild build`）：
   - 执行 `xcodebuild build -project ios/KlineTrainer/KlineTrainer.xcodeproj -scheme KlineTrainer -destination 'generic/platform=iOS Simulator' -derivedDataPath /tmp/app-derived CODE_SIGNING_ALLOWED=NO 2>&1 | tee /tmp/app-build.log`，校验输出包含 `** BUILD SUCCEEDED **`、无 `** BUILD FAILED **` 且无 `(^|[[:space:]])error:`；
4. 后端受影响 pytest：`pytest` 覆盖 `test_frozen_contract_texts.py`、`test_trainingset_contract_fixture.py`、`test_qmt_pilot_db.py`、`test_training_set_ddl_no_drift.py`、`test_insert_schema_version_guard.py` 等。

---

## 7. 明确不做（YAGNI / 范围外）

1. 不修改 `DefaultFileSystemCacheManager` 对 `.zip` → `.sqlite` 的本地缓存命名规范化（与 zip 内部成员后缀无关）；
2. 不实现运行期能力协商或双格式过渡版 App（当前未上架、单用户单机，次序受 §1.2 强门禁控制；若日后公开上架须重新评估）；
3. 不放宽 `DefaultTrainingSetDataVerifier.verifyNonEmpty` 对全周期 `before >= 30` 的要求（承接 TS-R4）；
4. 不触碰轨道 A/B/C 隔离禁区文件（含 `RenderStateBuilder.swift` 画线渲染段），不操作真实 NAS 或启回 `api` / `scheduler`。

---

## 8. 独立评审记录（Review Routing）

```text
Review: Spec Review · docs/superpowers/specs/2026-12-02-trainingset-slice2-app-contract-design.md (bf73b8d6)
Tier: L3
Reviewer requested: omp / openai-codex / gpt-6.2-sol / high (codex_sol_high, read-only read,grep,glob)
Runtime observed: provider=openai-codex, model=gpt-6.2-sol, exit=0, stderr=0 bytes, stopReason=stop, agent_end across Rounds 1-6 (effort not independently emitted in JSONL)
Reason: Cross-boundary App reader validation, v1->v2 schema gate cutover, render/synthesis/marker/linkage consumer alignment, top-level CONTRACT_VERSION bump, and tri-party guard convergence
Outcome: 0 Blocker / 0 Critical / 0 Major; 2 non-blocking Minors recorded (R6 literal verdict CHANGES_REQUIRED per zero-Minor prompt); User approved Option 1 on 2026-12-02 to proceed to writing-plans and absorb both Minors in Plan & TDD
Rounds: 6 / 6 / 6 (R1 91396fb9: 5M+2m -> R2 39214da3: 3M+3m -> R3 188bd2ab: 3M+1m -> R4 8623d86d: 2M+1m -> R5 356e6ef4: 1M+2m -> R6 bf73b8d6: 0M+2m)
Failed invocations: 0
Fallback / escalation: none (retained codex_sol_high; monotonic convergence across all rounds with zero stagnation or unresolved material disputes)
Budget extensions: Rounds 4, 5, and 6 authorized one-by-one for evidenced Major findings with concrete Spec revisions
Unresolved blockers: none
```

**纳入 Plan & TDD 的 2 项非阻断 Minor**：
1. **`V8` `resolvedMarkers == []` 不可回退子档**：在 `w1` 可见下额外构造仅含洞内 `.sell` 标记的用例，验证 `RenderStateBuilder.make` → `KLineView.draw(_:)` 不绘制洞内绿点，而同一切片把 `resolvedMarkers` 设为 `nil` 时绘出 `.sell` 绿点；
2. **§6.2 #2/#3 `set -o pipefail`**：两条 `xcodebuild ... | tee ...` 门禁命令在同一 shell 内显式启用 `set -o pipefail` 并要求管道退出码为 `0` 后再验日志或同步 Catalyst 基线。
