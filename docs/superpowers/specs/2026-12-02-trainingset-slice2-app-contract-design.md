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
- 生产与预览两个读取器仍要求全周期 `end_global_index` 严格递增，且缺少非 `.m3` 逐根精确反算、全周期 `datetime` 严格递增与 SQL 次序键；
- `TrainingSessionCoordinator` 仅在 `openReader` 层回收损坏训练组，5 处 `loadAllCandles()` 抛出 `.dbCorrupted` 时不会淘汰旧公式缓存；
- 消费方（`PartialAggregateCandle`、`PanLinkage`、`DebugFixtureData`）未对齐新语义（`15m`/`60m` 收盘标注、`end_global_index == 0` 轴前并列、日历 `period_end`）。

**切片二目标**：一次性完成 App 读取边界、缓存回收、渲染/合成/联动消费方、跨端共用 fixture 端到端闭环、顶层 `CONTRACT_VERSION` 收敛及跨语言守卫升级，使 App 能正确消费切片一产出的第 2 代真实训练组。

### 1.2 交付形态与次序门禁

- **单分支 / 单 PR 完整交付**（已拍板）：本 Spec 与分支 `feat/trainingset-slice2-app-contract` 一次性交付切片二全部改动，不拆为两个半成品 PR（避免读取端升 v2 但进行中合成与轴前联动仍错，也避免多消耗一次 `CONTRACT_VERSION` bump）。
- **⛔ 强次序门禁（承接切片一 §8 #5）**：本分支的 Spec、Plan 与编码可与轨道 A/B/C 并行推进；但在 **轨道 B 的切片一 P4-3 真实重建正式合入 `main` 且 NAS 库存已确认切换至 v2 之前，本分支不得合入 `main`，也不得启回飞牛 NAS `api`、`scheduler` 或打开对外入口**。

### 1.3 并行隔离禁区（严禁触碰）

| 轨道 | 严禁修改的文件 / 路径 | 本切片边界说明 |
|---|---|---|
| 轨道 A（iOS 画线 P1c-6） | `ios/**/Drawing/*`、`ios/**/UI/Drawing*`、`**/DrawingTypeOverlay.swift` | 若改 `RenderStateBuilder.swift`，仅允许在 `:41` `PartialAggregateCandle.synthesize(...)` 调用点做 1 行 `previousCandle` 最小手术，**绝不触碰画线渲染与命中段** |
| 轨道 B（切片一 P4-3） | `docs/runbooks/**`、`backend/rebuild_training_sets.py`、`backend/generate_rebuild_sql.py` | 绝不触碰 |
| 轨道 C（QMT 4b-S5） | `backend/qmt_fetch*.py`、`backend/qmt_manifest.py`、`backend/qmt_pool.py`、`backend/qmt_fsroot.py` | 绝不触碰 |
| 真实 NAS / 运维 | 任何 NAS 主机命令、启回 `api` / `scheduler` | PR 合并且用户明确确认前禁止 |

---

## 2. 继承的权威契约（切片一 §2、§3.1）

App 侧直接承接以下已冻结语义，不再重演：

1. **每周期 `klines.datetime` 语义**：
   - **收盘标注（`3m` / `15m` / `60m`）**：该 K 线的收盘时刻，覆盖区间 `(上一根 datetime, 本根 datetime]`；
   - **开盘侧标注（`daily` / `weekly` / `monthly`）**：该 K 线所属周期的开始侧标识，覆盖区间为**该日历周期本身**（`Asia/Shanghai`）。
2. **`end_global_index` 定义**：
   - **`.m3`（全局 tick 轴）**：`global_index == end_global_index == 数组下标`，从 `0` 起严格递增无缺口、非 `NULL`、`datetime` 严格递增（一条不放宽）；
   - **其它周期（`15m` / `60m` / `daily` / `weekly` / `monthly`）**：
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

为杜绝“生成器 / 生产读取器 / 预览读取器 / 合成 / 联动 / DebugFixture”多份公式漂移（历史缺陷 B 的根本原因），在 `KlineTrainerContracts` 模块新增平台无关纯函数命名空间 `TrainingSetPeriodSemantics`（如 `ios/Contracts/Sources/KlineTrainerContracts/Models/TrainingSetPeriodSemantics.swift`），供 `KlineTrainerContracts` 与 `KlineTrainerPersistence` 共用：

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
3. **`periodEnd(datetime: Int64, period: Period) -> Int64`**：
   - 若 `isCloseLabelled(period)`：直接返回 `datetime`。
   - 否则在 `shanghaiCalendar` 下取 `datetime` 的 `(year, month, day, weekday)`（`Calendar.component(.weekday)` 为 `1 = 周日, 2 = 周一, ..., 7 = 周六`）：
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
   - **单调性与无并列等价性证明**：
     - 对轴前被 clamp 到 `0` 且整根早于 `m3[0]` 的 K 线，`pe < m3[0].datetime`，故 `min(m3[0].datetime, pe) == pe`（按真实周期结束时刻区分前后顺序）；
     - 对轴上任意 K 线（`derived = k`），由 `bisect_right(m3, pe) - 1 == k` 得 `m3[k].datetime <= pe`，故 `min(m3[k].datetime, pe) == m3[k].datetime`（与 `endGlobalIndex` 严格同序且一一对应）；
     - 若某 K 线跨过 `m3[0]` 落入轴内（`derived == 0` 且 `pe >= m3[0].datetime`），得 `m3[0].datetime > 所有纯轴前 pe`。因此 `coverageEnd` 在「轴前 + 轴上」全序列上保持单调非递减且正确衔接。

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
- **端到端验证（R13-F1）**：新增「`DownloadAcceptanceRunner.run`（真 `DefaultZipExtractor` + `DefaultTrainingSetDBFactory` + `DefaultTrainingSetDataVerifier` + `DefaultFileSystemCacheManager`）→ `TrainingSessionCoordinator.startNewNormalSession`」集成测试，证明下载验收与开局读取两处对 `TRAINING_SET_SCHEMA_VERSION == 2` 链路贯通。

### 4.3 双读取器校验升级（`DefaultTrainingSetReader.swift` & `PreviewTrainingSetReader.swift`）

生产读取器（`DefaultTrainingSetReader.swift`）与预览/测试镜像读取器（`PreviewTrainingSetReader.swift`）同步执行完全一致的 5 条边界校验，任一违反均抛 `AppError.persistence(.dbCorrupted)`：

1. **SQL 并列次序键（仅 `DefaultTrainingSetReader.swift:67`）**：
   `ORDER BY period, end_global_index, datetime`
   消除 `end_global_index == 0` 大量并列时 SQL 返回顺序无定义的风险。
2. **`.m3` 全局 tick 轴不变量（一条不放宽）**：
   - `globalIndex != nil && globalIndex == endGlobalIndex && endGlobalIndex == i`（0 起严格递增连续）；
   - `.m3` 内 `datetime` 严格递增；
   - `.m3` 缺失但 `result` 非空 → 拒；`result` 全空仍允许返回 `[:]`。
3. **全周期 `datetime` 严格递增**：
   将原先只作用于 `.m3` 的 `datetime` 严格递增校验推广到**全部周期**（`for (_, candles) in result`）。
4. **分周期 `endGlobalIndex` 校验（上界精确反算 + 下界保留）**：
   - 取消此前循环中对非 `.m3` 周期的 `endGlobalIndex <= prev` 严格递增拒绝（仅保留 `.m3` 的严格递增与连续性校验）；
   - 保留非 `.m3` 范围校验 `0 <= c.endGlobalIndex <= m3Max`；
   - **保留既有下界校验（codex R5-F1）**：对每根非 `.m3` K 线，计算 `let s = m3Candles.partitioningIndex { $0.datetime >= c.datetime }`，校验 `s <= c.endGlobalIndex`（拦截整根开盘晚于 `.m3` 末根或整根落入 `.m3` 时间缺口内的坏数据）；
   - **新增上界精确反算**：对每根非 `.m3` K 线，校验 `c.endGlobalIndex == TrainingSetPeriodSemantics.derivedEndGlobalIndex(datetime: c.datetime, period: period, m3Datetimes: m3Dts)`（拦截 `15m`/`60m` 晚标、`weekly` 落洞、非零取值改小造成的未来数据泄露等一切上界错位）。
5. **非对称性与注释清理**：
   - **预览读取器非对称性（codex R2-F1）**：`DefaultTrainingSetReader` 依赖 SQL `ORDER BY` 保证输入按 `(end_global_index, datetime)` 排序（行为测试须构造插入乱序库验证 SQL 次序键确实生效）；而 `PreviewTrainingSetReader` 接收内存字典 `[Period: [KLineCandle]]` 且无 SQL 排序，非 `.m3` 周期 `datetime` 乱序/重复及 `endGlobalIndex` 篡改均直接可达，必须配齐对应行为测试；
   - 清理两文件内过时的「per-period / all-period `endGlobalIndex` 严格递增」与 R03 旧表述（`DefaultTrainingSetReader.swift:80, 146`、`PreviewTrainingSetReader.swift:59`），写明允许非 `.m3` 在 `0` 上并列及精确反算依据。

### 4.4 `loadAllCandles()` 损坏缓存回收（`TrainingSessionCoordinator.swift` 全部 5 处）

`openReader` 层只在打开时捕获 `user_version` 与 `meta` 错误（拒绝档 A），而新索引校验在 `reader.loadAllCandles()` 内抛出（拒绝档 B 及残留在用户设备上的旧缓存）。5 处装载点必须全部按以下窄作用域模式处理 `isCorruptTrainingSet(error)`，**严禁将 catch 扩宽至 `app.sqlite` 数据解码**（`decodePosition` / `normalizedUniqueIds` / `ReviewLedger.state` / `loadRecordBundle` / `loadPending` / `loadReplay`，守住 §4.7f 红线）：

| # | 位置 | 流程 | 窄范围作用域与处置行为 |
|---|---|---|---|
| 1 | `startNewNormalSession`（`:270`） | 开新局 | 将 `loadAllCandles()` / `loadMeta()` / `maxTick(from:)` 并入候选循环的 `do/catch where isCorruptTrainingSet(error)`：先 `reader.close()`，再 `try? cache.delete(file)` 并重试下一候选；耗尽抛 `AppError.trainingSet(.fileNotFound)` |
| 2 | `resumePending`（`:310`） | 续训 | 在 `decodePosition` / `normalizedUniqueIds` **之前**单独包裹 `loadAllCandles()` + `maxTick(from:)`；若命中 `isCorruptTrainingSet`：`reader.close()`、`try? cache.delete(file)`、`try pendingRepo.clearPending()`、返回 `nil` |
| 3 | `buildReviewEngine`（`:497`） | 复盘 / 续复盘 | 在 `clearWorking` / `TrainingEngine.make` / `ReviewLedger.state` **之前**单独包裹 `loadAllCandles()` + `loadMeta()`；若命中 `isCorruptTrainingSet`：`reader.close()`、`try? cache.delete(file)`、抛出 `AppError.persistence(.dbCorrupted)`（`app.sqlite` 中的 `record` 保留不删） |
| 4 | `replay`（`:575`） | 重演 | 同复盘：单独包裹 `loadAllCandles()` + `loadMeta()` + `maxTick(from:)`；若命中 `isCorruptTrainingSet`：`reader.close()`、`try? cache.delete(file)`、抛出 `AppError.persistence(.dbCorrupted)`（`record` 不删） |
| 5 | `resumePendingReplay`（`:901`） | 续重演 | 该处已单独用 `do` 包裹 `loadAllCandles()` + `maxTick(from:)`（`:900-906`，位于 `normalizedUniqueIds` 之前）：补上 `catch where isCorruptTrainingSet(error)` → `reader.close()`、`try? cache.delete(file)`、`try pendingReplayRepo.clearReplay()`、返回 `nil`；其它非训练组损坏仍走原关闭并上抛分支 |

- **必配测试**：5 条路径各喂一个「拒绝档 B（`user_version = 2` + 旧公式索引）」验证处置与缓存删除；另配 2 条红线测试：① `loadAllCandles()` 成功后 `app.sqlite` 解码损坏（如 `positionData` 损坏 / `ReviewLedger.state` 不符）不得删除完好的训练组缓存；② `app.sqlite` 永不自动删除。

### 4.5 消费方全量核查与适配

对全仓所有消费 `endGlobalIndex` 与 `datetime` 的路径核查如下：

#### 4.5.1 `PartialAggregateCandle.swift` 与 `RenderStateBuilder.swift:41`
- **签名扩展**：`PartialAggregateCandle.synthesize(original:previousCandle:m3:tick:)`（`previousCandle: KLineCandle? = nil` 设默认值以兼容现有无前驱调用或单根测试，内部逻辑区分如下）：
  - **收盘标注（`15m` / `60m`）**：
    `let rawStart = previousCandle.map { prev in m3.partitioningIndex { $0.datetime > prev.datetime } } ?? 0`
    - **为什么不用 `prev.endGlobalIndex + 1`**：当 `m3` 窗口从日内截断且前一根聚合 K 线落于轴前被 clamp 为 `endGlobalIndex == 0`（其 `prev.datetime < m3[0].datetime`）时，`0 + 1 = 1` 会误丢 `m3[0]`。改用 `m3.partitioningIndex { $0.datetime > prev.datetime }` 精确对应覆盖区间 `(prev.datetime, original.datetime]`：若 `prev` 在轴上，`m3[prev.endGlobalIndex].datetime == prev.datetime`，结果恒等于 `prev.endGlobalIndex + 1`；若 `prev` 在轴前（`prev.datetime < m3[0].datetime`），结果恒为 `0`，完整保留 R1-H1 免疫性。
  - **开盘侧标注（`daily` / `weekly` / `monthly`）**：
    保持 `let rawStart = m3.partitioningIndex { $0.datetime >= original.datetime }`。开盘侧标签即周期开始时刻，天然免疫 `select_period_window` 删除跨界周造成的洞（若改用前一根会错误吞入被删周的数据）。
- **容损 clamp**：保留 `let start = min(rawStart, tick)` 与溢出安全 `volume` 累加。
- **合成时间戳**：输出 `KLineCandle` 的 `datetime` 统一改为 **`original.datetime`**（不再取 `constituents.first!.datetime`）。在收盘标注下，这消除了进行中 K 线先显示首根 3m 时刻、完成瞬间跳回收盘时刻的十字光标/坐标轴跳变；开盘侧标注下 `constituents.first!.datetime` 与 `original.datetime` 本就同属该周期，行为不变。注释须写明：原 `constituents.first!.datetime` 的防未来时间戳顾虑已由读取器边界的逐根精确反算承接。
- **`RenderStateBuilder.swift:41` 最小手术**：仅在 `:41` 调用处传入 `previousCandle: currentIdx > 0 ? candles[currentIdx - 1] : nil`（不改动 `RenderStateBuilder.swift` 其余任何行，零触碰画线逻辑）。

#### 4.5.2 `PanLinkage.swift` 与 `TrainingEngine.swift:802-814`
- **问题**：`end_global_index == 0` 并列导致轴前历史在 `rightEdgeTick` / `followerOffset` 中全部塌缩为 `0`，拖入老历史时联动面板直接跳回序列最老一根。
- **方案**：改按 `TrainingSetPeriodSemantics.coverageEnd(candle:m3:)` 对齐（保留下界查找方向 `>=` —— codex R7-F2）：
  - `PanLinkage.rightEdgeCoverageEnd(offset:candles:m3:rawVisible:bounds:tick:) -> Int64`：沿用现有 `geometryCore` 计算右缘可见候选 `idx`，返回 `TrainingSetPeriodSemantics.coverageEnd(candle: candles[idx], m3: m3)`（空 `candles` 返回 `0`）。
  - `PanLinkage.followerOffset(targetCoverageEnd:candles:m3:rawVisible:bounds:tick:) -> CGFloat`：
    1. `let currentIdx = RenderStateBuilder.currentCandleIndex(candles: candles, tick: tick)`；
    2. 在 `candles` 中以 **`partitioningIndex { TrainingSetPeriodSemantics.coverageEnd(candle: $0, m3: m3) >= targetCoverageEnd }`** 做下界查找得 `rawTargetIdx`；
    3. 越界钳制：`let targetIdx = min(rawTargetIdx, candles.count - 1)`（早于首根 `rawTargetIdx == 0` 得首根；晚于末根 `rawTargetIdx == candles.count` 钳至末根）；
    4. 按 `wholeShift = currentIdx - targetIdx` 算 `raw = CGFloat(wholeShift) * ob.candleStep`，经 `[ob.minOffset, ob.maxOffset]` 钳制（M1 安全网）。
  - `TrainingEngine.propagateLinkage(fromLeader:)`（`:802-814`）传入 `m3: allCandles[.m3] ?? []`。
  - 同步更新 `PanLinkageTests.swift`、`TrainingEnginePanLinkageTests.swift` 及 `TrainingEngineDrawingSessionTests.swift` 中两处（`:611-618`, `:639-646`）直接调用 `PanLinkage` 的断言。

#### 4.5.3 `RenderStateBuilder.currentCandleIndex` / `MarkersLayout` / `TrainingEngine` 其它路径
- **`RenderStateBuilder.currentCandleIndex`（`:322-325`）与 `MarkersLayout.findCandleIndex`（`:23-27`）**：
  均使用 `candles.partitioningIndex { $0.endGlobalIndex >= tick }`（或 `marker.globalTick`）。由于 `end_global_index` 非递减，对一切 `tick > 0`（含真实训练组强制 `before >= 30 ⇒ startTick >= 30`、全盘可交易 tick 均 `>= 30 > 0`）均会越过全部 `0` 桶正确命中首个 `>= tick` 的 K 线；且因不涉及跨周并列，保持现有签名不引入 `m3` 参数。在注释中显式记录「正常训练 `startTick >= 30 > 0`，`tick == 0` 退化态下 `>= 0` 会落在首个 `0` 桶」前置条件，并在测试中补充大量 `0` 桶并列 + `tick > 0` 的边界测试。
- **`TrainingEngine`**：
  - `.m3` 轴检查（`:159`, `:278`, `:738-756`）不受非 `.m3` 放宽影响；
  - `stepsForPeriod`（`:545-551`）使用严格 `> current`，在 `0` 桶并列与 `tick == 0` 下天然跳过全部 `<= current` 根，无需修改；
  - `candleDatetime(atTick:)` / `price(in:atTick:)` 仅查 `.m3`，不受影响。

#### 4.5.4 `DebugFixtureData.swift` 与既有测试构造器日历语义化
- **`DebugFixtureData.make(m3Count:beforeM3Count:)`**：
  现用固定 `180s` 步长配伪 `span = 80/160/240`，满载 `19,200` 根 3m 仅跨 40 天却造出 240 根日线 / 80 根月线，必然被新读取器的日历 `period_end` 反算拒绝。改造方案：
  1. `m3` 序列改为**按真实 A 股交易日历（Asia/Shanghai，跳过周六周日）生成**：每个交易日 80 根 `3m`（上午 `09:33..11:30` 40 根 + 下午 `13:03..15:00` 40 根）；
  2. `m15`（每 5 根 `m3`）、`m60`（每 20 根 `m3`）按**收盘标注**取每组末根 `m3.datetime` 与末根下标 `endGlobalIndex`；
  3. `daily`、`weekly`、`monthly` 按**真实日历周期（Asia/Shanghai）**切组并取交易日 `00:00` 为 `datetime`，用 `TrainingSetPeriodSemantics.derivedEndGlobalIndex(...)` 对齐 `endGlobalIndex`；
  4. 为继续满足 `AppContainerDebugSeedTests` 的满载渲染前提（全 6 周期 `>= defaultVisibleCount(80)` 且 `.m60`/`.daily >= maxVisibleCount(240)`，同时 `fullLoadM3Count = 19,200` 保持不变），为 `weekly` 与 `monthly` 补足**轴前历史**（`end_global_index == 0`，如 `weekly` 补齐至 `>= 80` 根、`monthly` 补齐至 `>= 80` 根），使 debug seed 与真实 QMT 产物形态（大量轴前历史 `0` 桶 + 真实日历）完全同构；
  5. `DebugFixtureDataTests.swift` 中针对旧伪 span 模型的断言（`weekly`/`monthly` 全序列严格递增、`weekly == 120` / `monthly == 80` 等）同步升级为校验「日历语义 + `derivedEndGlobalIndex` + 满载渲染根数 + 轴前 `0` 桶存在性」。
- **其余测试构造器对齐**：
  - `DownloadAcceptanceRunnerIntegrationTests.swift` 的 `verifierValidCandles`（现用 `startDT - 30 + e` 1 秒间距）；
  - `DefaultTrainingSetReaderTests.swift`、`PreviewTrainingSetReaderTests.swift`、`HappyPathIntegrationTests.swift`、`TrainingSetSQLiteFixture.swift`（默认 `userVersion` 升至 `2`，测试夹具按真实或对齐后的日历时间戳满足 v2 不变量）。

---

## 5. 跨端共用 Fixture 闭环与顶层版本收敛

### 5.1 接入切片一跨端共用 fixture（禁止另造）

在 `KlineTrainerPersistenceTests` 新增跨端接缝测试（如 `CrossEndContractFixtureIntegrationTests.swift`），直接读取仓库已提交的 `tests/contract-fixtures/training-set/999002.SZ_1774972800.zip`（经 `#filePath` 定位仓库根目录，与 `M01MatrixSyncGuardTests.swift` 一致）：

1. **禁止写死 `content_hash`**：现场读取 zip 字节计算 IEEE CRC32（匹配 `tests/contract-fixtures/training-set/README.md` 约束）；
2. **完整生产读取链路**：
   `DefaultZipIntegrityVerifier.verify` → `DefaultZipExtractor.extract`（验证能解出 `999002.SZ_1774972800.db`）→ `DefaultTrainingSetDBFactory.openAndVerify(expectedSchemaVersion: TRAINING_SET_SCHEMA_VERSION)` → `DefaultTrainingSetReader.loadMeta()` & `loadAllCandles()` → `DefaultFileSystemCacheManager.store` → `TrainingSessionCoordinator.startNewNormalSession` 开局成功（注：此 47 行压缩样本刻意低于 `DefaultTrainingSetDataVerifier.verifyNonEmpty` 的 `before >= 30` 门槛，故该缝隙测试直连 `openAndVerify -> loadAllCandles -> cache.store -> coordinator`；完整 6 关含真 `verifyNonEmpty` 另在 `DownloadAcceptanceRunnerIntegrationTests` 用满足 `before >= 30 / monthly after >= 8` 的 v2 合成 zip 覆盖）；
3. **防空转 + 手写期望断言**：
   - 断言 `monthly` 中 `endGlobalIndex == 0` 行数 `>= 2`（防样本被静默替换成无老历史版本）；
   - 逐周期手写断言 `endGlobalIndex` 向量与 `README.md` 完全一致：`3m [0...23]`、`15m [3,5,9,11,15,17,21,23]`、`60m [5,11,17,23]`、`daily [0,5,11,17,23]`、`weekly [0,5]`、`monthly [0,0,17,23]`，且 `meta` 匹配 `("999002.SZ", "跨端契约样例", 1774972800, 1775059199)`；
   - 同步在 `PreviewTrainingSetReader` 跑同一组加载自该 fixture 的蜡烛，确认预览读取器同样放行。

### 5.2 顶层 `CONTRACT_VERSION` 收敛 bump（`"1.15"` → `"1.16"`）与守卫升级

| # | 文件位置 | 改动内容 |
|---|---|---|
| 1 | `ios/Contracts/Sources/KlineTrainerContracts/Models/Models.swift:7` | `public let CONTRACT_VERSION = "1.16"` |
| 2 | `backend/qmt_pilot_db.py:827` | `CONTRACT_VERSION = "1.16"`（连带后果：带 `"1.15"` 的既有 pilot 库将被闸 1 拒，需 `--reset` 重建） |
| 3 | `ios/Contracts/Tests/KlineTrainerContractsTests/ModelsTests.swift:7-8`、`RenderStateBuilderTests.swift:1238, 1260` | 期望值与测试描述同步更新至 `"1.16"` |
| 4 | `ios/Contracts/Tests/KlineTrainerPersistenceTests/M01MatrixSyncGuardTests.swift:52, 64-82` | `:52` 断言改 `"1.16"`；`:64-82` 解析器自检样本刷新为 `"1.15"` → `"1.16"` |
| 5 | `docs/governance/m01-schema-versioning-contract.md` | `:29` 矩阵顶层 cell 改 `"1.16"`；`:31` 撤除训练组行末尾过渡态标注；追加 `"1.15"` → `"1.16"` bump 记录（A 类：读取端语义对齐与跨端 `.db`/v2 支持收敛，三套存储 sub-version 与 Swift 模型版本均不再新增 bump） |
| 6 | `kline_trainer_modules_v1.4.md` | 撤除 `:146`、`:1882`、`:2239` 三处过渡态标注，保留值 `2` 与 `:2302` R03 新表述 |
| 7 | `backend/tests/test_frozen_contract_texts.py` | 升级为**三方收敛守卫** + **`ios/` 旧表述禁令**（见下） |

**`backend/tests/test_frozen_contract_texts.py` 升级细则**：
1. **守卫①作用域扩到 `ios/`**：将 `REPO_ROOT / "ios" / "Contracts" / "Sources"`（以及 `ios/KlineTrainer`，扫描 `.swift`）纳入 `_SCOPE_DIRS`；继续精准过滤「同行含 `严格递增` 且含 `global_index` / `endGlobalIndex`（或 `end_global_index`）且非新表述（不含 `其它周期`/`非 m3` 与 `允许重复`）」的违例（保留对 `.m3` 自身严格递增及无关 `ticket_index`/线宽/`datetime` 严格递增的豁免）；
2. **守卫②升级为三方收敛守卫**：
   - 断言 `kline_trainer_modules_v1.4.md` 三处（`:146`, `:1882`, `:2239`）与 `m01-schema-versioning-contract.md`（`:31`）值均等于后端 DDL 解析出的 `2`，且**全部 4 处均不再包含旧过渡态标注字样**（`_TRANSITION_NOTE` 命中数为 0）；
   - 断言 App 侧 `DownloadAcceptanceRunner.swift` 为 `public let TRAINING_SET_SCHEMA_VERSION = 2\b`，且 `TrainingSessionCoordinator.swift` 调用 `expectedSchemaVersion: TRAINING_SET_SCHEMA_VERSION`（不再存在写死字面量 `expectedSchemaVersion: 1`）；
   - 后端侧 `training_set_schema_v1.sql` 与 `generate_training_sets.py` 保持为 `2`。
3. 既有 `backend/tests/test_qmt_pilot_db.py:835` 跨语言 `CONTRACT_VERSION` 一致性守卫自动保持对 `"1.16"` 双向钉死。

---

## 6. 判别力要求与验证门禁

### 6.1 核心判据与防假绿测试覆盖清单

每条新增或修改的契约判据必须配对直接可观测的负向/边界测试，覆盖以下失效形态（确保不是全放行或只测拒绝档 A 的空转套件）：

| 编号 | 校验目标 / 场景 | 必须覆盖的正/负向测试点 |
|---|---|---|
| V1 | `.m3` 严格性不退化 | `.m3` `endGlobalIndex` 重复、`globalIndex != endGlobalIndex`、缺口或 `datetime` 非严格递增 → `.dbCorrupted` |
| V2 | 非 `.m3` 上界精确反算 | 拒绝档 B（`user_version = 2` + `15m`/`60m` 旧公式、`endGlobalIndex` 改小致未来泄露、跨界 K 线误标 `0`、洞前周线错落洞内）在双读取器均判 `.dbCorrupted`；手写 `15m`/`60m` 期望测试证明不与生成器共享错公式 |
| V3 | 既有下界 `s <= endGlobalIndex` 保留 | 非 `.m3` 整根开盘晚于 `.m3` 末根、整根落入 `.m3` 时间缺口内 → 在双读取器均判 `.dbCorrupted` |
| V4 | 全周期 `datetime` 严格递增 & SQL 次序键 | 非 `.m3` 周期 `datetime` 乱序/重复 → `PreviewTrainingSetReader` 判 `.dbCorrupted`；SQLite 插入顺序与 `datetime` 升序相反且 `end_global_index` 同为 `0` → `DefaultTrainingSetReader` 因 `ORDER BY period, end_global_index, datetime` 仍按正确时间序读出 |
| V5 | Zip 扩展名契约 | 单个 `.db` 与单个 `.sqlite`（含大写 `.DB`/`.SQLITE`）放行；`.txt`、`.db` + `.sqlite` 双文件、`.db` + sidecar → `.unzipFailed` |
| V6 | 版本闸 vs 内容校验分层 | 拒绝档 A（v1 包）→ `.trainingSet(.versionMismatch(expected: 2, got: 1))`；拒绝档 B（v2 + 旧公式）→ `.persistence(.dbCorrupted)`；真管道下载 + `TrainingSessionCoordinator.startNewNormalSession` 开局全链路通过 |
| V7 | 5 处 `loadAllCandles()` 损坏缓存回收 & 安全红线 | `startNewNormalSession`、`resumePending`、`buildReviewEngine`、`replay`、`resumePendingReplay` 各喂拒绝档 B 均删除坏缓存并走对各自恢复出口；`loadAllCandles()` 成功后 `app.sqlite` 解码损坏 → 训练组缓存不被删、`app.sqlite` 不被删 |
| V8 | `PartialAggregateCandle` 合成 | `15m`/`60m` 跨午休、跨日边界成分正确；前一根 `60m` 被 clamp 到 `endGlobalIndex == 0` 且 `datetime < m3[0].datetime` 时不丢失 `m3[0]`；进行中 → 完成过渡全程 `datetime == original.datetime` 无跳变；`daily`/`weekly`/`monthly` 跨周洞时行为不变 |
| V9 | `PanLinkage` 覆盖结束对齐 | 非并列跨周期与原 tick 规则逐点一致；大量 `endGlobalIndex == 0` 并列同周期往返不塌缩；跨周期老历史联动落到时间对齐 K 线；边界不对齐（15m → 60m）按 `>=` 选中包含该时刻的粗 K 线；越界钳制首/末根 |
| V10 | 跨端共用 fixture & 收敛守卫 | 直接加载 `tests/contract-fixtures/training-set/999002.SZ_1774972800.zip` 过解压/打开/读取/入库/开局；`test_frozen_contract_texts.py` 对 `ios/` 旧表述违规、任一方版本退回 `1` 或残留过渡态标注均变红 |

### 6.2 必过构建与测试门禁

1. Host Swift 测试：`swift test --package-path ios/Contracts`；
2. Mac Catalyst 测试构建与门禁：`.github/scripts/catalyst-gate.sh` 与 `.github/scripts/catalyst-gate.test.sh`；
3. iOS App 构建校验：`xcodebuild build-for-testing` / `build-for-running`（对齐仓内 CI 配方）；
4. 后端受影响 pytest：`pytest` 覆盖 `test_frozen_contract_texts.py`、`test_trainingset_contract_fixture.py`、`test_qmt_pilot_db.py`、`test_training_set_ddl_no_drift.py`、`test_insert_schema_version_guard.py` 等。

---

## 7. 明确不做（YAGNI / 范围外）

1. 不修改 `DefaultFileSystemCacheManager` 对 `.zip` → `.sqlite` 的本地缓存命名规范化（与 zip 内部成员后缀无关）；
2. 不实现运行期能力协商或双格式过渡版 App（当前未上架、单用户单机，次序受 §1.2 强门禁控制；若日后公开上架须重新评估）；
3. 不放宽 `DefaultTrainingSetDataVerifier.verifyNonEmpty` 对全周期 `before >= 30` 的要求（承接 TS-R4）；
4. 不为退化态 `tick == 0` 修改 `RenderStateBuilder.currentCandleIndex` 或 `MarkersLayout.findCandleIndex` 签名引入 `.m3` 依赖；
5. 不触碰轨道 A/B/C 隔离禁区文件，不操作真实 NAS 或启回 `api` / `scheduler`。
