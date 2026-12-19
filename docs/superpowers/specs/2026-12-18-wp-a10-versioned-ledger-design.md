# WP-A10-VersionedLedger 设计规格 (Route II / W3 L3)

- **状态**: Draft for Independent L3 Spec Review (Rev 6 — R3 Corrective)
- **工作流级别**: W3（`workflow-routing`）
- **基线提交**: `origin/main` `9c49be08c2ef0b5750ba2c2a9cb79f15588d98e1`（已合入 `#303` `WP-A10-ImmutableCache`，本地 `app.sqlite user_version = 11`，`CONTRACT_VERSION = "1.25"`）
- **交付位置与串行顺序**: `#303 WP-A10-ImmutableCache（已合入） -> WP-A10-VersionedLedger（本包） -> WP-A10 条件单 -> WP-A11 竞价 -> WP-A12 -> WP-A13`
- **关联封存文档（只读证据，不重启不修改）**: `e6a0d1fc`（旧 monolithic WP-A10）与 `ddfc342f`（旧 no-DDL v3 ledger 规格）；两个旧规格各自 `8/8` 真实阻断**已封存且阻断不通过**，仅作证据对照，不予重启或改名逃避审查。

---

## 1. 范围、非目标与已验证根因

### 1.1 目标
在保留 `#303` 不可变缓存（`cache_objects`、`cache_bindings`、`download_acceptance_journal`、`CacheManifestDAO`、`CacheLeaseProviding`、`CachePendingSlotOwnerVerifying`、`PendingSlotAtomicEvicting`）与后台容量收敛机制的前提下，交付独立版本化真实结算账本：
1. 新 `.m1`（`trainingSetSchemaVersion == 3`）结算明确持久化有限非负精确 `closingCash` 与 `writerVersion`，终结以 `totalCapital + profit` 重建现金造成的 IEEE-754 大数消去与尾数漂移；
2. 抽取单一共享纯值账本内核（`KlineTrainerContracts`），统一 live 交易、pending 恢复、Replay、Review、最终结算校验与 UI/统计读取语义，同时完整无损保留全部 v2 `.m3`（`trainingSetSchemaVersion == 2`）与迁移前存量 v3 `.m1`（`writerVersion == nil`）记录行为；
3. 在单次 `app.sqlite` 事务内原子写入记录、操作、画线、`settings.total_capital` 精确账户余额与条件化清槽；以全列原始值摘要（Raw CAS）绑定多列 pending 表与 sidecar，严格区分“槽存在 / 可验证可恢复 / 不可恢复损坏或手续费不足无法强平”；
4. 保持后端 B3 已结算同步与 B4 待定态同步的向后兼容扩展（选择性省略旧行 `None` 新字段、HTTP 出站与摘要零漂移、严格配对与重放核验、无 PG DDL 变更）。

### 1.2 非目标（严格边界）
- 不实现任何条件单（止盈止损、限价/触发单、条件触发逻辑留待后续 `WP-A10 条件单`）、不实现竞价（`WP-A11`）；
- 不修改或重做 `#303` 不可变缓存结构、lease 协议、DB 锁边界及后台收敛策略；
- 不新增 PostgreSQL DDL 迁移（`0011_sync_state_stream` 保持不变），不在本包实现跨端同步执行引擎（`WP-A13` 负责）；
- 不引入新第三方依赖、不做历史记录 `closing_cash` 回填猜算、不添加人工资金上限（Money cap）或乘性缩放容差（scale tolerance）。

### 1.3 基线源码已验证根因与反例清单

| # | 反例 / 边界条件 | `origin/main` 现有源码缺陷位置与行为 | 本规格要求结果 |
|---|---|---|---|
| C1 | `opening = 1e20`，真实成交路径结算 `closingCash = 99.95` 或 `19990.0`（含同周期前置遗留行收于 `1e20` 后新局转接；例：`feeSnapshot(0, false)`，买 `1_000_000 @ 1e14` 耗尽 `1e20` 余 `0.0`，再 `1_000_000 @ 0.0001` 卖清扣印花税 `0.05` 得 `99.95`，或 `@ 0.02` 扣 `10.0` 得 `19990.0`） | `EpochRepositoryImpl.finalizeSession` L249 (`max(0, canonicalOpening + record.profit)`)、`TrainingSessionCoordinator+Review.makeAndVerifyReviewEngine` L416 & L451、`EpochRepositoryImpl.statistics`、`RecordRepositoryImpl.statistics`、`SettlementContent`、`EpochArchiveContent`、`HomeContent` 均以 `totalCapital + profit` 重建现金；`99.95 - 1e20 = -1e20`，重建 `1e20 + (-1e20) = 0.0`，真实余额丢失 | 新 `.m1` writer 持久化 `closingCash = 99.95`（`writerVersion = 1`），`profit = -1e20`，下一局期初、Review、归档、Epoch 链混合传递与 B3 折算均直接读取精确 `99.95` |
| C2 | 低面值卖清：`100 @ 0.01`，`TradeCalculator` 常量 `minCommissionAmount = 5.0`、`stampDutyRate = 0.0005`（`minCommissionEnabled = true`，`proceeds = (1.0 - 5.0) - 0.0005 = -4.0005`） | `TradeCalculator.forceCloseOnEnd` 与 `TrainingEngine.performForceClose` 允许 `newCash < 0`；余 `2` 得 `newCash = -2.0005`，`TrainingSessionCoordinator.saveProgress` 将其 clamp 为 `max(0, cashBalance) = 0`，破坏 `ReviewLedger` 一致性 | v3 新 `.m1` writer 禁止负现金清仓与负现金 clamp：余 `2` 在卖出/强平前原子拒绝，保持 `cash = 2.0, shares = 100` 可恢复检查点并提示无法强平结算；余 `10` 合法强平精确得 `closingCash = 5.9995` |
| C3 | `(100000.0).nextDown` 或 `5e-7` 期初漂移 | `TrainingEpoch.LedgerNumericBounds.openingCapitalTolerance = 1e-6` 允许非零浮点漂移通过 `finalizeSession` 与 `validatePendingForResume` | 新 `writerVersion == 1` 期初与 `canonicalOpening` 实行严格精确相等（`normalizedZero(a) == normalizedZero(b)`），拒绝任何 ULP 漂移 |
| C4 | `opening = 2^40` 与二进制精确残额 `closingCash = 7 * 2^35 + 2^-14`（及 `¥64` 小额真实交易）；于算术/单测中以独立合法全操作边界（`TradeCalculator` 正向净额构造真实可重放序列，不混入 E2E 固定历史K线与伪造终值）验证 | `opening + profit` 往返在特定指数差下发生尾数截断，人工门槛也会误伤低面值合法局 | 无资金上下限（仅校验 `opening > 0 && isFinite`、`closingCash >= 0 && isFinite`）；直接持久化并校对全操作序列与 `closingCash`，保留完整 53-bit IEEE-754 尾数 |
| C5 | 倒数第二根清仓后进入尾柱 `1e305 / 1e306`、平仓后终局空仓，或 `0` 笔交易直接到终局结算 | `TrainingEngine.sell` 先修改 `cashBalance` 与 `position` 再调 `advanceAndAccount` 易留半残状态；`PositionManager.buy` 写入前未检查 `(newAverage * Double(combinedShares)).isFinite` | 全步采用先求值验证、后提交状态；倒数第二根卖空至 `shares == 0` 在终局 bar 无需强平且 `0 * price` 恒为 `0.0`；`0` 笔交易（`ops == []`、`shares == 0`、`closingCash == opening`）确认为合法有效结算 |
| C6 | 中途极值：`1500 @ Double.greatestFiniteMagnitude`，中途持仓 K 线 `1e308` 市值溢出，`tierForFraction(Double.greatestFiniteMagnitude)`，坏账 `peakCapital = 0.5, maxDrawdown = 1e308` | `TradeCalculator.tierForFraction` 对非有限/超大值强转 `Int(...)` 触发 trap；`ReviewLedger.state` 要求每步 `total.isFinite` 误报 `.dbCorrupted`；`DrawdownAccumulator` 产生 `+inf` 回撤比；`SettlementContent`/`EpochArchiveContent` 对 `abs(rate)*100` 溢出输出 `"inf%"` 或伪 `0.00%` | `tierForFraction` 与 `PositionManager.buy` 拦截溢出不 trap；中途市值溢出显式为 `.unavailable`（展示 `"—"`），`DrawdownAccumulator` 确定性跳过非有限 MTM 估值使终态平仓仍有效可结；坏账越界 `maxDrawdownRatio` fail-closed 拒绝，界面溢出百分比展示 `"—"` |
| C7 | Review 过滤未来操作 / 越界预起点操作 / 未校验 `FeeSnapshot` 与 `TradeCalculator` 费率常量 | `ReviewLedger.state` 预先 `operations.filter { $0.globalTick <= t }` 放过越界操作，且未对照冻结 `FeeSnapshot` 与 `TradeCalculator` 常量校验；`RecordRepositoryImpl`/`Pending*RepositoryImpl` 解码调 `sanitizedForLegacyCorruption()` | `.v3Versioned` 端上以实际 `startTick = TrainingEngine.startTick(forStartDatetime:meta.startDatetime,...)` 校验 `0 <= startTick <= cutoffTick <= maxTick`（含零交易检查点），在任意步检验前先校验全序列 `startTick <= op.globalTick <= cutoffTick`（禁止预过滤）、按 `(globalTick, arrayIndex)` 稳定排序、禁用 `sanitizedForLegacyCorruption()` 并逐笔严格核验手续费与印花税 |
| C8 | Replay 源费率缺失 / 同秒同记录串槽 / 损坏误清双槽 / 非条件清槽 / 虚假保存提示 / 自动保存自等待 | `TrainingSessionCoordinator+Replay` 续局误用 `pending.feeSnapshot`；`HomeView`/`HistoryActionSheet` 未验证可恢复性；`discardSession` 无条件 `clearPending()`；`pending_replay` 缺少实例级 `replaySessionKey`；`CacheManifestDAOImpl+Lifecycle.evictCorruptBoundSlot` 损坏即删双槽与 sidecar；`autosaveTask` 锁边界若误入 `saveProgress` 会自等待死锁 | Replay 开局与续局强绑源 `TrainingRecord` 的 `feeSnapshot` 与 `totalCapital`；`replaySessionKey` 贯穿 lease 校验、sidecar 封套与条件清槽；v3 `.m1` 缓存缺失/损坏不删 `pending_*` 槽与 sidecar 而保留并允许同 SHA 合法重下修复；`fenceAndDrainAutosaves()` 仅在外部生命周期边界执行，退出前须经纯值预检 + 持久化回读核验后方可报告“已保存” |

---

## 2. 版本化 Writer、权威 `closingCash` 与增量迁移（`0014`）

### 2.1 数据模型与版本契约

在 `KlineTrainerContracts` 中定义账本写入器版本常量，严格区分训练组容器格式（`trainingSetSchemaVersion`：`2` = legacy `.m3`，`3` = atomic `.m1`）与账本写入器版本（`writerVersion`）：

```swift
public enum LedgerWriterVersion {
    /// WP-A10-VersionedLedger 精确版本化账本写入器（仅用于 schemaVersion == 3 .m1）
    public static let v1ExactCash: Int = 1
}
```

1. **`TrainingRecord`**（[AppState.swift](../../../ios/Contracts/Sources/KlineTrainerContracts/AppState.swift)，实际字段含 `createdAt`、`finalTick`、`epochId`、`epochRevision` 等，无 `endedAt`）：
   - 追加两个可选 `Codable` 属性（默认 `nil`，`CodingKeys` 末尾兼容老快照解码）：
     - `public var closingCash: Double? = nil`
     - `public var writerVersion: Int? = nil`
   - `epochRevision` 在 `writerVersion == 1` 时由 `app.sqlite` 真实持久化并回读（现行 `RecordRepositoryImpl.recordFromRow` 硬编码 `revision: nil`，使 B3 与延迟重试无法核验期次修订）；迁移前/legacy 记录保持 `epochRevision == nil`。
2. **`PendingTraining` 与 `PendingReplay`**（`AppState.swift`，实际字段含 `globalTickIndex`、`accumulatedCapital`、`cashBalance`、`startedAt` 等）：
   - 两者新增 `public var writerVersion: Int? = nil`；
   - `PendingReplay` 新增 `public var replaySessionKey: String? = nil`；
   - 同步更新 `ReplaySlotInfo`（[PendingReplayRepository.swift](../../../ios/Contracts/Sources/KlineTrainerContracts/Persistence/PendingReplayRepository.swift)），增加 `writerVersion: Int? = nil`、`startedAt: Int64` 与 `replaySessionKey: String? = nil`，使轻量归属诊断无需强解 payload。
3. **`FeeSnapshot` 边界澄清**（[Models.swift](../../../ios/Contracts/Sources/KlineTrainerContracts/Models/Models.swift)）：
   - `FeeSnapshot` **仅有** `commissionRate: Double` 与 `minCommissionEnabled: Bool` 两字段；最低佣金 `5.0`（`minCommissionAmount`）与印花税率 `0.0005`（`stampDutyRate`）均来自 `TradeCalculator` 固定常量，本规格不新增可配置费率字段。

### 2.2 成对不变量（Fail-Closed）

任意 `TrainingRecord` 必须严格落入以下二选一有效态：
- **Legacy 态**: `writerVersion == nil && closingCash == nil`（允许 `trainingSetSchemaVersion == 2` 或迁移前存量 `3`；存量行 `epochRevision` 与持久化请求摘要保持 `nil`）。
- **Versioned v1 态**: `writerVersion == 1 && closingCash != nil`，且满足：
  - `trainingSetSchemaVersion == 3`（`.m1` 专用，严禁 `.m3` 使用）；
  - `epochRevision != nil && epochRevision! >= 1`（持久化层非空，供 B3 与延迟幂等核验）；
  - `closingCash.isFinite && closingCash >= 0.0`（`-0.0` 规范化为 `+0.0`）；
  - `totalCapital.isFinite && totalCapital > 0.0`；
  - `profit.isFinite && profit == LedgerNumericBounds.normalizedZero(closingCash! - totalCapital)`；
  - `returnRate.isFinite && returnRate == LedgerNumericBounds.normalizedZero(profit / totalCapital)`；
  - `maxDrawdown.isFinite && -1.0 <= maxDrawdown && maxDrawdown <= 0.0`（按实际存储口径：非正比率 `[-1.0, 0.0]`）。
- **Pending v1 身份要求**:
  - `PendingTraining` 当 `writerVersion == 1` 时：`trainingSetSchemaVersion == 3`、`sessionKey` 非空且去除空白后非空、`epochId != nil && epochRevision != nil`（若处于活跃周期绑定）；
  - `PendingReplay` 当 `writerVersion == 1` 时：`trainingSetSchemaVersion == 3`、`replaySessionKey` 必须**非 nil 且去除空白后非空**（实例级唯一键）。
- **一切半残/越界/未知态**（如只存在 `closingCash` 或只存在 `writerVersion`、未知 `writerVersion != 1`、`writerVersion == 1` 且 `schemaVersion != 3`、布尔类型误传、负数/非有限值）立即 fail-closed 抛 `.dbCorrupted` 或 `422` 校验错，严禁回填或降级成 `nil`。

### 2.3 `app.sqlite` 实际多列结构与增量迁移 `0014_v1.26_versioned_ledger`（`user_version = 12`）

**实际库表事实核对**（`AppDBMigrations.swift` L57 & L203、`AppDBMigrations+0012.swift`、[PendingTrainingRepositoryImpl.swift](../../../ios/Contracts/Sources/KlineTrainerPersistence/Internal/PendingTrainingRepositoryImpl.swift)、[PendingReplayRepositoryImpl.swift](../../../ios/Contracts/Sources/KlineTrainerPersistence/Internal/PendingReplayRepositoryImpl.swift)）：
`pending_training` 与 `pending_replay` **不存在 `payload_json` 单列**，而是由类型化多列构成：
- `pending_training`: `(id, training_set_filename, training_set_schema_version, global_tick_index, upper_period, lower_period, position_data, fee_snapshot, trade_operations, drawings, started_at, accumulated_capital, cash_balance, drawdown, session_key, drawing_default_style, epoch_id, epoch_revision)` + `settings['pending_training_period_state']`（`PendingPeriodStateSidecar`）；
- `pending_replay`: `(id, record_id, training_set_filename, training_set_schema_version, global_tick_index, upper_period, lower_period, position_data, fee_snapshot, trade_operations, drawings, started_at, accumulated_capital, cash_balance, drawdown, drawing_default_style)` + `settings['pending_replay_period_state']`（键控 `recordId`、`startedAt` 与 `state`）。

`ios/sql/app_schema_v1.sql` 与 `v1_4_baselineDDL` 保持冻结；新增 `AppDBMigrations+0014.swift`（末端 `PRAGMA user_version = 12`）执行可加性 DDL（不改存量行、不重建表、不动外键与 `#303` 缓存表）：
1. **`training_records`**:
   - `ALTER TABLE training_records ADD COLUMN closing_cash REAL CHECK (closing_cash IS NULL OR (typeof(closing_cash) IN ('real', 'integer') AND closing_cash >= 0.0 AND closing_cash <= 1.7976931348623157e+308));`
   - `ALTER TABLE training_records ADD COLUMN writer_version INTEGER CHECK (writer_version IS NULL OR (typeof(writer_version) = 'integer' AND writer_version = 1));`
   - `ALTER TABLE training_records ADD COLUMN epoch_revision INTEGER CHECK (epoch_revision IS NULL OR (typeof(epoch_revision) = 'integer' AND epoch_revision >= 1));`
   - `ALTER TABLE training_records ADD COLUMN settlement_request_digest TEXT CHECK (settlement_request_digest IS NULL OR (typeof(settlement_request_digest) = 'text' AND length(settlement_request_digest) = 64 AND settlement_request_digest NOT GLOB '*[^0-9a-f]*'));`
   - `BEFORE INSERT` & `BEFORE UPDATE` 触发器（覆盖全量写入与更新）：
     - 若 `(NEW.closing_cash IS NULL) != (NEW.writer_version IS NULL)`，直接 `RAISE(ABORT, 'invalid_versioned_ledger_record')`；
     - 若 `NEW.writer_version = 1 AND (NEW.training_set_schema_version != 3 OR NEW.epoch_revision IS NULL OR NEW.epoch_revision < 1 OR NEW.settlement_request_digest IS NULL)`（覆盖所有 `!= 3` 及缺失权威版本证据），直接 `RAISE(ABORT, 'invalid_versioned_ledger_record')`；
     - 迁移前存量 `training_records` 与新/旧 `.m3 (schemaVersion = 2)` 行天然保持上述 4 个可加列均为 `NULL`，零回填、零破坏。
2. **`pending_training`**:
   - `ALTER TABLE pending_training ADD COLUMN writer_version INTEGER CHECK (writer_version IS NULL OR (typeof(writer_version) = 'integer' AND writer_version = 1));`
   - `BEFORE INSERT` & `BEFORE UPDATE` 触发器：若 `NEW.writer_version = 1 AND (NEW.training_set_schema_version != 3 OR NEW.session_key IS NULL OR length(trim(NEW.session_key)) = 0)` 则 `RAISE(ABORT, 'invalid_versioned_pending_training')`。
3. **`pending_replay`**:
   - `ALTER TABLE pending_replay ADD COLUMN writer_version INTEGER CHECK (writer_version IS NULL OR (typeof(writer_version) = 'integer' AND writer_version = 1));`
   - `ALTER TABLE pending_replay ADD COLUMN replay_session_key TEXT CHECK (replay_session_key IS NULL OR length(trim(replay_session_key)) > 0);`
   - `BEFORE INSERT` & `BEFORE UPDATE` 触发器：若 `NEW.writer_version = 1 AND (NEW.training_set_schema_version != 3 OR NEW.replay_session_key IS NULL OR length(trim(NEW.replay_session_key)) = 0)` 则 `RAISE(ABORT, 'invalid_versioned_pending_replay')`。
   - 迁移前存量 `pending_replay` 行天然保持 `writer_version = NULL, replay_session_key = NULL` 向后兼容。

### 2.4 结余读取、Epoch 链混合与全读写边界

1. **`TrainingRecord.resolvedClosingCash() throws -> Double`**：
   - `writerVersion == 1`: 校验配对与非负有限不变量后直接返回 `closingCash!`；
   - `writerVersion == nil`: 校验 `closingCash == nil`，计算 `let legacy = LedgerNumericBounds.normalizedZero(totalCapital + profit)`，非有限则抛 `.dbCorrupted`，返回 `max(0.0, legacy)`；
   - **禁止根据数值是否符合严格口径反向猜测 `writerVersion`**。
2. **Epoch 链因果折叠与 UI 时间展示顺序严格分离**：
   - **因果账本折叠与归档结余（按真实提交序 `id ASC/DESC`，禁止按 `created_at` 排序）**：
     - 归档 Epoch 统计（`EpochRepositoryImpl.statistics(epochId:)`）保持现行 `ORDER BY id DESC LIMIT 1`（按提交序取末条记录，不因系统时钟回调而取错早期记录），并直接读取 `resolvedClosingCash()`；
     - `RecordRepositoryImpl.statistics()` 的 `currentCapital` 改按 `ORDER BY id DESC LIMIT 1` 取末条已提交记录并读取 `resolvedClosingCash()`（替代原 `ORDER BY created_at DESC, id DESC` 与 `total_capital + profit`）；
     - `HomeSparkline.build` 改按因果提交序 **`id ASC`** 排列并逐条读取 `resolvedClosingCash()`（不因时钟倒拨打乱资产走势或用 `totalCapital + profit` 消去 `99.95`）；
     - `AnalyticsCareerEngine`（已按 `id ASC` 排序）将 `validCapitalRecords`、`computeDiscontinuitySequences`、`buildCapitalCurve` 改为统一通过 `resolvedClosingCash()` 传递/展示单局期末资金（避免 `1e20 -> 99.95` 被 `canonical + profit = 0.0 != 99.95` 误判为重置断层）；`resolveCapitalTotals`（`range == .all` 且无断层且包含 `writerVersion == 1` 连续链时）与 `EpochArchiveContent.computeEpochMetrics`（归档周期按 `id ASC` 折叠且无断层且含 `writerVersion == 1` 时）以末条记录 `resolvedClosingCash() - epochInitialCapital` 计算净盈亏，防止如 `100 -> 1e20 -> 99.95` 区间因累加 `profit` 抵消丢数；存在历史断层的旧周期保留分段累加语义；
     - 后端 B3 继续沿用 `sync_seq ASC` 与 `epoch_revision` 因果顺序调用 `verify_record_and_fold` 传递 `next_capital`（`writerVersion == 1` 为 `record.closingCash`），绝不依赖客户端时钟。
   - **UI 历史列表时间展示序（只读展示，保留既有时间戳序）**：
     - `RecordRepositoryImpl.listRecords`、`EpochRepositoryImpl.listRecords`、`HomeContent.buildSortedRows` 与 `EpochArchiveContent.buildSessions` 维持既有 `ORDER BY created_at DESC, id DESC` 历史展示顺序；
     - 上述列表行及 `SettlementContent.resolvedCapitalValue`（Normal 模式）展示单局期末资金时统一读取 `record.resolvedClosingCash()`（Replay 模式保持展示起始 `record.totalCapital`），不重新计算 `totalCapital + profit`。
   - 活跃 Epoch 权威余额唯一来自 `settings.total_capital`（`EpochRepositoryImpl.activeBalance()`），绝不从 SwiftUI 缓存或展示态反推；
   - 新局结算后 `settings.total_capital` 直接写入精确 `closingCash`（若为 `0.0` 则如实写 `0.0`，下一局开局因 `<= 0` 按既有“资金不足 / 需重置或开新周期”提示，不伪造正余额）。
3. **M0.1 / M0.3 矩阵变更与全写入入口**：
   - `CONTRACT_VERSION`: `"1.25"` -> `"1.26"`（[Models.swift](../../../ios/Contracts/Sources/KlineTrainerContracts/Models/Models.swift)、[qmt_pilot_db.py](../../../backend/qmt_pilot_db.py)、[m01-schema-versioning-contract.md](../../../docs/governance/m01-schema-versioning-contract.md)、`kline_trainer_modules_v1.4.md`）；
   - `app.sqlite`: `0013` (`user_version = 11`) -> `0014_v1.26_versioned_ledger` (`user_version = 12`)；
   - Swift models (`M0.3`): `1.6` -> `1.7`；`OpenAPI / FastAPI`: `"1.9"` -> `"1.10"`；
   - `PostgreSQL`: 维持 `0011_sync_state_stream`；`训练组 SQLite`: 维持 `3`；`P2 journal`: 维持 `v2`；
   - 全公开写入与测试替身收敛：`EpochRepositoryImpl`（含 `+Repair.swift`）、`RecordRepositoryImpl`、`PendingTrainingRepositoryImpl`、`PendingReplayRepositoryImpl`、`AppContainer+DebugSeed.swift`、`InMemoryAppLedger`、`InMemoryPendingTrainingRepository`、`InMemoryPendingReplayRepository` 同步对齐，严禁在导入/调试/重置路径写入虚假版本号。

---

## 3. 单一共享 Ledger Kernel 与确定性算术规则

### 3.1 内核职责与严格模式隔离

在 `KlineTrainerContracts` 中定义单一无 I/O 纯值内核 `LedgerKernel`（替代分散在 `TrainingEngine`、`ReviewLedger`、`SessionFinalizationPort` 与 `TrainingSessionCoordinator` 中的重复校验逻辑），通过参数化语义模式在同一实现内显式隔离历史行为与版本化规则：
- `.v2Legacy`: 仅用于 `trainingSetSchemaVersion == 2`（`.m3`）所有历史与新建兼容局（写入口允许 `writerVersion == nil`），100% 保留原有 `sanitizedForLegacyCorruption()`、`ReviewLedger` `-1e-6` 容差、负强平与灾备夹断语义；
- `.m1HistoricalRead`: 专用于迁移前 `.m1` 存量记录（`trainingSetSchemaVersion == 3 && writerVersion == nil`）的只读/Review/归档与受控历史延续校验（**禁止根据数字恰好吻合就反推或伪标为 `writerVersion = 1`**）；任何新开 `.m1` 会话绝不允许写为 `writerVersion == nil`；
- `.v3Versioned`: 专用于 `writerVersion == 1`（全部新开 `.m1` 会话、新建严格 Replay、以及满足 §4.2(2A) 严格升级条件的迁移前 pending 恢复）。

关于 **基于存量记录启动 Replay**：
- Replay 本身不入账 `training_records` 也不改动 `epochs`。若源记录为 `.m1 (schemaVersion == 3)` 且源 `record.totalCapital`（有限 `> 0`）、源 `record.feeSnapshot`（未清洗原始值合法非负有限）与 `record.finalTick` 均有效，则新开的 Replay 会话可使用 `.v3Versioned` 模式（附新生成唯一 `replaySessionKey` 与 `writerVersion = 1`），同时源记录仍保持其原始 `writerVersion`（`nil` 或 `1`）不动；若源记录属于 `.m3 (schemaVersion == 2)` 或携带需清洗的历史负/畸形费率，则 Replay 沿用对应 `.v2Legacy` / `.m1HistoricalRead` 语义且不标 `writerVersion = 1`。

### 3.2 `.v3Versioned` 精确计算、分组与边界不变量

1. **操作合法性与冻结费率校验（含负值 `totalCost` 的卖出净额与端上可玩下界）**：
   - **端上可玩下界（Playable Lower Bound）**：端上所有 `.v3Versioned` 校验路径（Live、Pending 恢复、Replay、Review、`finalize` 与 `pendingCheckpointStatus`）均通过本地 `#303` 不可变 reader 实际读取 `meta` 与 `allCandles`，计算 `startTick = TrainingEngine.startTick(forStartDatetime: meta.startDatetime, in: allCandles)` 与 `maxTick`；**无论 `ops` 是否为空**，强制要求 `0 <= startTick <= cutoffTick <= maxTick`（Review 时 `cutoffTick == record.finalTick`；Pending 恢复/检查点校验时 `cutoffTick == pending.globalTickIndex`；终局时 `cutoffTick == terminalTick`）；
   - 每笔 `TradeOperation` 必须先独立校验：
     - **`startTick <= op.globalTick <= cutoffTick`**（禁止对含预热柱的包接受 `op.globalTick < startTick`；**Review 步进查任意中间时刻 `t` 前，必须先校验全部操作，严禁 `operations.filter { $0.globalTick <= t }` 隐藏未来越界或预起点损坏操作**）；
     - 按 `(op.globalTick, arrayIndex)` 稳定排序（不使用 `createdAt`）；
     - `op.price.isFinite && op.price > 0.0`，`op.shares >= 1`（`Int`，不超过 `Int32.max` / 持仓累加防 `Int.max` 溢出），`op.commission.isFinite && op.commission >= 0.0`，`op.stampDuty.isFinite && op.stampDuty >= 0.0`，`op.totalCost.isFinite`；
     - `TradeCalculator` 等价报价公式与精确运算分组（Swift 与 Python 逐字一致，v3 不使用容差近似或 scale tolerance）：
       - `notional = op.price * Double(op.shares)`（要求 `notional.isFinite && notional > 0.0`）
       - `expectedCommission = feeSnapshot.minCommissionEnabled ? max(5.0, notional * feeSnapshot.commissionRate) : notional * feeSnapshot.commissionRate`
       - 若 `op.direction == .buy`：`op.shares % 100 == 0`、`op.stampDuty == 0.0`、`expectedTotal = notional + expectedCommission`（`> 0 && isFinite`）、`op.totalCost == expectedTotal`、`op.commission == expectedCommission`、`newCash = cash - expectedTotal` 必须 `isFinite && >= 0.0`；
       - 若 `op.direction == .sell`：`(op.shares == heldShares || op.shares % 100 == 0)`（全平允许零股，部分减仓须 `100` 整数倍）、`expectedStamp = notional * 0.0005`、`expectedProceeds = (notional - expectedCommission) - expectedStamp`（**左结合加括号！卖出净收入 `expectedProceeds` 允许为负**，如 C2 中 `(1.0 - 5.0) - 0.0005 = -4.0005`）、`op.commission == expectedCommission`、`op.stampDuty == expectedStamp`、`op.totalCost == expectedProceeds`；而后计算 `newCash = cash + expectedProceeds`，要求 `newCash.isFinite && newCash >= 0.0`（如余 `10 + (-4.0005) = 5.9995` 合法；余 `2 + (-4.0005) = -2.0005 < 0` 拒绝！）。
     - 仓位档位映射与 `buyCount`/`sellCount` 一致：`TradeCalculator.tierForFraction` 先拦截非有限数并夹紧 `[0, 1]` 再转 `Int`，绝不对 `Double.greatestFiniteMagnitude` 触发整数转换 trap；`PositionManager` 提交 `buy`/`sell` 前验证 `(newAverage * Double(combinedShares)).isFinite` 与 `PositionManager.invariantsHold`。
2. **Pre-Mutation 提交与终局空仓规则（反例 C5）**：
   - `TrainingEngine.buy / sell / forceCloseIfEnded / forceCloseManually` 在 `.v3Versioned` 下必须用 `LedgerKernel` 预先算清并校验次态（包含现金、仓位与 `advanceAndAccount` 前条件），任何失败原子回滚、不改动内存态与检查点；
   - `ops == []`（零交易）在终局空仓（`shares == 0`）下合法通过，得 `closingCash == openingCapital`、`profit = 0.0`、`returnRate = 0.0`、`maxDrawdown = 0.0`；
   - 倒数第二根全平（`shares == 0`）推进到终局 bar 时不再触发强平，哪怕终局 K 线存在极高价格 `1e306`，`0 * price` 恒为 `0.0`，直接以精确 `cashBalance` 结算；
   - 若终局仍有持仓且强平导致 `newCash < 0`（反例 C2 余 `2`），不产生负现金操作、不将负现金 clamp 为 `0`，返回 `.negativeCashOnForceClose` 维持原持仓检查点。
3. **端上确定性原子步进估值日程、回撤域与 B3 校验边界（反例 C6）**：
   - **回撤累加器合法域**：`DrawdownAccumulator` 在 `.v3Versioned` 初始化、恢复与重放中始终要求 `peakCapital.isFinite && peakCapital >= openingCapital > 0`（单调不降），`maxDrawdown.isFinite && 0.0 <= maxDrawdown && maxDrawdown <= peakCapital`；终局空仓必有 `peakCapital >= max(openingCapital, closingCash)`；序列化出的 `TrainingRecord.maxDrawdown`（比率）必须有限且满足 `-1.0 <= maxDrawdown <= 0.0`（`-0.0` 归一为 `0.0`）。传入如 `peakCapital = 0.5, maxDrawdown = 1e308` 直接报 `.dbCorrupted` / 校验失败，无人工资金上限。
   - **端上（Live / Pending 恢复 / Replay / Review）统一“经过原子 tick”日程（零额外 sidecar）**：
     - 鉴于现有 `TrainingEngine.advanceAndAccount` 在大周期步进时会直接跨过中间原子 tick，`.v3Versioned` 将 live 步进与回放日程统一为同一确定性循环（不需要在 DB 增加整串步进历史 sidecar），并以通过不可变 reader 算得的 `startTick = TrainingEngine.startTick(forStartDatetime: meta.startDatetime, in: allCandles)` 为唯一可玩起点（预热柱 `0..<startTick` 不产生交易也不纳入可玩估值起点）：
       1. 在起局 `startTick`（前置已验证 `startTick <= cutoffTick <= maxTick`）：以 `openingCapital` 置初始 `DrawdownAccumulator`；若有在 `startTick` 发生的交易 op，按 `(globalTick, arrayIndex)` 逐笔执行并于每笔成交后以 `close(startTick)` 更新一次 MTM 净值；
       2. 每当周期从 `prevTick` 推进到 `newTick`（`startTick <= prevTick < newTick <= cutoffTick`，不论单步或大周期多步跨越）时，按序遍历每一个经过的原子 tick `tau`（`(prevTick + 1)...newTick`）：先在 `tau` 执行一次抵达 K 线收盘价 `close(tau)` 的持仓 MTM 净值观测（`DrawdownAccumulator.update`），再按 `(globalTick, arrayIndex)` 顺序执行所有落在该 `tau` 上的交易操作（含同 tick 多笔或终局强平），并于每笔操作后以 `close(tau)` 更新一次 Post-op MTM 净值。
     - **语义收益与无隐藏 flag**：
       - 大周期单次跳转 `startTick -> startTick + 4` 与 4 次单步会产生**逐 bit 完全一致**的 `peakCapital` 与 `maxDrawdown`；同 tick 多笔操作顺序确定；
       - 任何持仓 tick `tau`（`shares > 0`）若 `!(Double(shares) * close(tau)).isFinite || !(cash + holdingValue).isFinite`，`EquityValuation` 返回 `.unavailable`（HUD 与 Review 展示 `"—"`），且 `DrawdownAccumulator.update` 确定性跳过本次观测（不写入 `+inf` 或伪 `0`），**不依赖任何未持久化隐藏标志位**，同时因 `t = startTick` 与平仓终局 `shares == 0` 必为有限数，终局 `peakCapital >= max(openingCapital, closingCash)` 始终成立且可正常结算；
       - 对 `.v3Versioned` 的 `PendingTraining` / `PendingReplay` 恢复校验：根据持久化 `(openingCapital, feeSnapshot, ops, globalTickIndex)` 与本地不可变 reader 的 `meta` + 完整原子 K 线校验 `startTick <= globalTickIndex <= maxTick`（含 `ops == []` 检查点），并按上述完全相同日程重演，逐项校对 `cashBalance`、`positionData` 与恢复出的 `drawdown`（`peakCapital` 与 `maxDrawdown` 必须精确一致），并保留 `.v2Legacy` / 历史记录既有 stored ratio 读取语义（不因历史缺失步进轨迹而重算旧记录回撤）。
   - **B3 服务端回撤校验域（离线无 K 线）**：因 B3 后端无本地原子 K 线数据与外部行情依赖，B3 **不重演历史盘中 K 线 MTM 回撤**，仅保持已文档化的无 K 线边界 `0 <= op.globalTick <= record.finalTick` 与 `0 <= record.finalTick`（不能也无需验证 `meta.startDatetime`），验证有序成交现金账本、精确 `closingCash`/`profit`/`returnRate` 以及终局存储 `record.maxDrawdown` 合法域（`-1.0 <= maxDrawdown <= 0.0` 且有限，且 `0` 笔交易时 `maxDrawdown == 0.0`）。
   - **精确 `returnRate` 有限性校验**：
     - 结算端按 `profit = normalizeZero(closingCash - openingCapital)`、`returnRate = normalizeZero(profit / openingCapital)` 重算并要求二者均 `.isFinite`（避免极小期初被巨大盈利除出 `+inf` 后污染记录）；若非有限则拒绝结算，已入库异常历史行在 UI 展示格式化中遇到非有限或 `(abs(rate) * 100.0).isFinite == false` 时显示 `"—"`，不显示 `"inf%"` 也不伪报 `"0.00%"`。

---

## 4. 原子持久化、槽位恢复、CAS 清理与生命周期

### 4.1 `SessionFinalizationPort` 唯一单事务、冻结请求身份与幂等账户隔离

1. **进程内逻辑请求冻结（`TrainingSessionCoordinator`）**：
   - 现行 `buildSettlementRecord` 每次被调用都以 `now()` 重新生成 `createdAt`，导致未提交前重试也会变化；但若在失败/取消返回活局后无条件复用旧快照，又会在用户修改画线或继续非终局空仓局后误提交过期终态；
   - **绑定到逻辑终态快照的冻结与显式结果区分（零额外耐久 sidecar）**：
     - 在 `TrainingSessionCoordinator` 仅在内存中持有当前冻结终局请求（`frozenSettlementRequest`），其绑定对象为**完整规范不可变候选终态快照（排除自动生成的 `createdAt`：即 `sessionKey`、`epochId`、`epochRevision`、`trainingSetFilename`、`trainingSetSchemaVersion`、`stockCode`、`stockName`、`startYear`、`startMonth`、`totalCapital`、`profit`、`returnRate`、`maxDrawdown`、`closingCash`、`writerVersion`、`buyCount`、`sellCount`、`finalTick`、`feeSnapshot`、有序 `ops` 与有序重铸前 `drawings`，等价于覆盖全部引擎/会话相关变更修订）**，并在开局/续局/`endSession()` 时清零；
     - **首次或未变更重试**：在外部生命周期边界完成 `fenceAndDrainAutosaves()`、校验 `validateFinalizeDrawingsLossy` 后构造当前规范候选终态；当且仅当已有 `frozenSettlementRequest` 的逻辑终态（不含 `createdAt`）与当前活状态**逐项严格一致**时，才复用冻结的 `createdAt` 与相同 `SettlementRequestFingerprint`；
     - **未提交失败/取消后的变更失效**：若经权威 `sessionKey` 收据确认**确未提交**，恢复用户编辑/推进权（不强制丢弃 `pending_training`）；此后一旦发生任何画线、持仓、操作、tick、价格、费率或请求字段变更（或继续手动提前结束的非终局空仓局），立即使旧 `frozenSettlementRequest` 失效；再次执行 `finalize` 时重新捕获实际新终态、生成新 `createdAt = now()` 与新请求摘要；
     - **结果未知 / 提交后收据优先核验（与 §4.1(3) 共用单一完整幂等身份裁决）**：当 `finalize` 发生错误/超时/取消导致事务结果未知时，恢复可编辑状态或重新提交前必须**先按 `sessionKey` 查询持久化 `training_records` 权威收据，并强制执行与 §4.1(3) 完全同一套完整幂等身份核验**（对比当前冻结原请求或待核验原请求 `(candidateRecord, ops, originalDrawings, sessionKey)`：必须严格通过 `writerVersion` 一致、`v1` 重算 `SettlementRequestFingerprint` 及全持久化不可变列匹配，或适用 legacy 同 key 规则），仅产出以下四类显式结局：
       1. **已提交且身份匹配（`existing != nil` 且通过全量幂等核验）**：绝不重开交易/画线/autosave，绝不作废或重新提交变更请求，按 §4.1(3) 同一幂等分支直接收口（返回 `existing.id` 与独立读取的当前 `authoritativeActiveCapital`，并在结算展示保持该记录自身 `resolvedClosingCash()`，即使期间已发生后续结算、周期切换或余额变化亦同）；
       2. **同 key 身份失配（`existing != nil` 但任一 `writerVersion`、`SettlementRequestFingerprint`、持久化不可变列或 legacy 身份不匹配）**：**必须维持拒绝**（真失败透传至 UI `finalizeFailed` 路径，**严禁**按收据收敛为成功或触发 `handleSessionEnded`），**严禁**重开交易/画线/编辑/autosave（保持 `terminating = true`），保留原冻结候选请求 `frozenSettlementRequest` 且**严禁**自动重提，仅保留真实报错与显式放弃出口；
       3. **确未提交（`existing == nil` 已证实）**：按 §4.3(4) 允许恢复 `terminating = false`（受当前 `autosaveGeneration` 保护）以继续画线/交易/非终局空仓推进/autosave，并在任何相关变更时失效旧 `frozenSettlementRequest`；
       4. **数据库查询失败 / 结果仍未知**：保留 `frozenSettlementRequest` 且保持阻塞进一步变更、编辑与自动保存（不报虚假成功、不重开 autosave），呈递真实失败与可重新核验提示直至安全对账落入结局 1–3。
     - 进程崩溃场景：若事务未提交，原检查点保持可恢复并可重新生成首次结算请求；若已提交，原槽已在同事务清理，按 `sessionKey` 查询已结算收据，仅外部确有原冻结请求且通过全量 §4.1(3) 身份核验时方可按幂等匹配收口。
2. **最小耐久规范请求指纹（`SettlementRequestFingerprint`）与 `epochRevision` 持久化**：
   - 针对 `RecordRepositoryImpl.insertRecord` 在插表碰撞时重铸 `draw_uuid`、以及现行 `recordFromRow` 将 `epochRevision` 丢弃为 `nil` 导致提交后重试误拒的问题，对 `writerVersion == 1` 记录在**重铸 `draw_uuid` 之前**，依据原始入参计算版本化 SHA-256 规范请求摘要 `settlement_request_digest`，并与 `epoch_revision` 一同写入 `training_records`（`InMemoryAppLedger` 对等实现）：
   - **规范帧格式（确定性类型标记 + 长度前缀 + IEEE-754 位模式，`normalizedZero` 归一）**：
     - 协议标签 `"v1"`；所有 `String` 为 `UInt32 LE byteCount + UTF-8`；所有整型为固定宽度 LE；所有 `Double` 经 `LedgerNumericBounds.normalizedZero(x).bitPattern` 编码为 `UInt64 LE`（保证 `-0.0 == +0.0` 且 1-ULP 差异即失配）；`Optional` 显式写入存在位 `0x00`/`0x01`；每个数组（含操作、画线及锚点）先编码元素总数再顺序编码各项，保证空数组与相邻数组边界唯一；严禁使用依赖字典键序的非确定性通用序列化；
     - 载荷顺序：(a) `sessionKey: String?`、`epochId: Int64?`、`epochRevision: Int64?`；(b) `TrainingRecord` 不可变标量字段（`trainingSetFilename`、`trainingSetSchemaVersion`、`createdAt`、`stockCode`、`stockName`、`startYear`、`startMonth`、`totalCapital`、`profit`、`returnRate`、`maxDrawdown`、`closingCash`、`writerVersion`、`buyCount`、`sellCount`、`finalTick`、`feeSnapshot.commissionRate`、`feeSnapshot.minCommissionEnabled`）；(c) 严格按输入数组顺序遍历 `ops`（`globalTick`、`period.rawValue`、`direction.rawValue`、`price`、`shares`、`positionTier.rawValue`、`commission`、`stampDuty`、`totalCost`、`createdAt`）；(d) 严格按输入数组顺序遍历重铸前原始 `drawings`：编码原始 `dr.id` 与规范图形材料（`toolType.rawValue`、`panelPosition`、`isExtended`、有序 `anchors` `(globalTick, price)`、`revealTick`、规范化 `DrawingStyle(from: dr)` 全属性）。
   - `RecordRepositoryImpl.recordFromRow` 真实回读 `epoch_revision`、`closing_cash`、`writer_version`（存量/legacy 行保持 `nil`）；不在公开 `TrainingRecord` 或 B3 线协议新增冗余摘要字段。
3. **单一 `dbQueue.write` 事务幂等核验与账户隔离**：
   `EpochRepositoryImpl.finalizeSession(record:ops:drawings:sessionKey:)` 在单一 `dbQueue.write` 事务内原子执行（事务锁内绝不访问外部缓存文件）：
   - **幂等分支优先（在校验当前活跃 Epoch 之前查询 `training_records WHERE session_key = ?`，并与 §4.1(1)/§4.3(4) 共用单一完整幂等身份裁决）**：
     - 若存在 `existing`：
       - 首先校验 `existing.writerVersion == record.writerVersion`（严禁 `nil` 与 `1` 混用）；
       - 若 `record.writerVersion == 1`：必须存在非空 `existing.settlementRequestDigest`，重新计算重铸前原始入参的 `SettlementRequestFingerprint(record, ops, drawings, sessionKey)` 严格相等，**同时**核对 `existing` 持久化列（含 `epochId`、`epochRevision`、`createdAt`、`closingCash`、`writerVersion`、`finalTick`、`feeSnapshot` 等）与 `record` 全等——由此：即使已发生后续多局结算、画线在落库时触发过 `draw_uuid` 碰撞重铸、或当前活跃周期已切换/归档/重置，合法的延迟提交后重试或收据恢复仍可通过；而任何账本金额、`writerVersion`、`finalTick`、源信息、费率、有序 `ops`、图形材料/原 `id` 或 `epochRevision` 被篡改的同 key 请求一律拒绝（并禁止收据路径绕过）；
       - 若 `record.writerVersion == nil`：要求 `existing.writerVersion == nil && existing.settlementRequestDigest == nil`，完整保留既有 v2 同 key 幂等行为与 legacy 身份规则；
       - 核验通过后**绝不回写或回滚 `settings.total_capital`**；仅当 `pending_training` 存在且 `session_key == sessionKey` 时条件清除（含 sidecar）；调用 `authoritativeActiveCapital(db, activeEpoch: activeEpoch(db))` 返回 `(id: existingId, totalCapital: currentActiveBalance)`（支持 `0.0` 及全新库 `allows_missing_total_capital == 1` 场景，严格区分端口返回的“当前活跃周期总余额”与结算面板展示的本局 `record.resolvedClosingCash()`）。
   - **Epoch 锁与端口全量不变量核验（新插入路径）**：
     - 允许零交易（`ops == []`）且**不要求事先存在任何 `pending_training` 检查点**（全新会话直结）；
     - 校验活跃 Epoch 与 `epoch_revision` 匹配，`canonicalOpening = authoritativeActiveCapital(db, activeEpoch: activeEpoch) > 0 && isFinite`；
     - 若 `record.writerVersion == 1`：核验 `record.trainingSetSchemaVersion == 3`、`record.epochRevision == activeEpoch.revision`、`closingCash >= 0 && isFinite`、`normalizedZero(record.totalCapital) == normalizedZero(canonicalOpening)`、`profit == normalizedZero(closingCash! - canonicalOpening)`、`returnRate` 有限且相等、`maxDrawdown in [-1.0, 0.0]`；执行 `LedgerKernel` 终局校验（含 `shares == 0` 与精确复算现金等于 `closingCash!`），设定 `nextBalance = closingCash!`；
     - 若 `record.writerVersion == nil`：新建 `.m1 (schemaVersion == 3)` 会话**严禁**以 `writerVersion == nil` 写入；仅允许 (i) `.m3 (schemaVersion == 2)` 原逻辑与 (ii) 满足 §4.2(2B) 门控的迁移前 `.m1` 既有 pending 延续。
   - **原子落库与条件清槽**：
     - 写入 `training_records`（`writerVersion == 1` 写入 `closing_cash`、`writer_version`、`epoch_revision`、`settlement_request_digest`）、`trade_operations`、`drawings`（保留既有碰撞重铸逻辑），更新 `settings.total_capital = nextBalance`（及 `allows_missing_total_capital = 0`）；
     - 仅当 `pending_training` 行存在且 `session_key == sessionKey` 时在同一事务内删槽与清除 `settings['pending_training_period_state']`（无检查点时为干净 no-op）；
     - 事务提交退出 DB 锁后，按 `#303` 原有机制触发可选容量收敛（无 DB 锁倒置）。

### 4.2 迁移前存量 v3 Pending / Records 显式收敛边界

1. **存量已结算 `training_records`（`schemaVersion = 3, writerVersion = nil, closingCash = NULL`）**:
   - 永久保持 `writer_version = NULL`、`closing_cash = NULL`、`epoch_revision = NULL`、`settlement_request_digest = NULL` 与 `.m1HistoricalRead` 历史语义，不篡改、不回填。
2. **迁移前待定槽 `pending_training`（`schemaVersion = 3, writerVersion = nil`）**:
   - 升级后绝不因 `writerVersion == nil` 静默删槽或伪造新局，也不在线请求后端。
   - **前置原始完整性校验（按旧日程语义独立校验回撤合法域，不要求旧回撤等于新原子步进回撤）**：
     - 禁用 `sanitizedForLegacyCorruption()` 读取原始 `feeSnapshot`、`tradeOperations`、`positionData`、`drawdown`、`sessionKey`、`epochId`/`epochRevision`；
     - 通过本地 `#303` 不可变 reader 获取实际 `meta`、`allCandles`、`startTick` 与 `maxTick`；校验 `startTick <= pending.globalTickIndex <= maxTick`、全序 `ops` 满足 `startTick <= op.globalTick <= pending.globalTickIndex`、精确 `cashBalance` 与 `positionData` 与从 `accumulatedCapital` 按 `.v3Versioned` 成交账本重放完全一致；
     - 对旧 `pending.drawdown` 仅校对**旧日程语义下的回撤域完整性**：`peakCapital.isFinite && peakCapital >= pending.accumulatedCapital > 0` 且 `maxDrawdown.isFinite && 0.0 <= maxDrawdown && maxDrawdown <= peakCapital`（**不因旧大周期跨步跳过中间极值如 `2e20` 导致 `pending.drawdown` 与新原子步进回撤不同而搁浅健康旧档**）；
   - 通过上述原始完整性校验后，按本地纯确定性检验分三路收敛：
     - **A. 可严格证明的显式升级 -> `writerVersion = 1`（原子持久化升级）**: 当且仅当 `normalizedZero(pending.accumulatedCapital) == normalizedZero(canonicalOpening)`（精确相等）且上述全部原始现金/仓位/费率/有序操作/边界/身份与旧回撤合法域校验通过时：
       1. 利用本地 `#303` 不可变 reader 的真实 `allCandles` 与 `(pending.accumulatedCapital, pending.tradeOperations)`，按 §3.2(3) 确定性 v1 原子 tick 日程（`startTick...pending.globalTickIndex`）**显式重算** v1 `DrawdownAccumulator`（不编造历史或来源）；
       2. 在 `dbQueue.write` 事务内（校验原槽位 `sessionKey` / `startedAt` / 原始行未漂移）原子升级写回 `pending_training`（`writerVersion = 1`、`drawdown = recomputedV1Drawdown`，完整保留原 `sessionKey`、`startedAt`、`epochId`、`epochRevision`、`periodPaneState` sidecar 等），然后再启动 `.v3Versioned` 恢复；续玩与终局均按精确 `writerVersion = 1, closingCash = exact` 结算（例如 `1e20` 买清跳过 `2e20` mark 的旧 `.m1` 档可无损升级并精确结算 `99.95`）。
     - **B. 受限证明的历史延续 -> `writerVersion == nil`（离线本地 B3-mirror + 零消去门控）**: 若仅因期初存在迁移前 `<= 1e-6` 容差链漂移等原因无法满足 (A) 的精确相等（且原始状态本身合法），**严禁伪标 `writerVersion = 1`**；仅当同时满足两项本地离线证明才允许按 `writerVersion == nil` 延续并入账：(1) 通过按 `sync_settled_models.py` legacy 分支规则构建的**本地确定性校验镜像**；(2) **终局零现金丢失门控**——`normalizedZero(canonicalOpening + record.profit) == normalizedZero(actualFinalLiveCash)`（若发生大数消去丢现金则立即阻断入账）。
     - **C. 保守 `unresumable` / 无法安全结算**: 若任意原始字段/JSON 损坏、负/非有限费率、负强平夹断、现金/仓位/操作不符、旧 `drawdown` 越界（如 `peakCapital < accumulatedCapital` 或 `maxDrawdown > peakCapital` 或 `< 0`）、预起点越界或 Path B 大数消去丢现金，绝不静默丢弃或开新局，完整保留原始槽位并进入 `unresumable` / `cannotSettle` 提示（供查看或通过 `Raw CAS` 显式清理）。**严禁仅凭数字吻合反向猜测 `writerVersion`**。
3. **迁移前待定 `pending_replay`（`schemaVersion = 3, writerVersion = nil`）**:
   - 同样按源 `TrainingRecord` 与原始字段校验（合法且源记录有效时可按相同显式升级逻辑重算原子回撤并在新 `replaySessionKey` 下续玩/重开）；若以严格模式开启全新 Replay，生成新 `replaySessionKey` 并写入 `writerVersion = 1`，不伪造旧槽版本。

### 4.3 Raw CAS 全列绑定、`#303` 损坏保留与修复、Replay 实例鉴权与 Autosave 生命周期

1. **多列全保真 Raw CAS 令牌（`PendingSlotCASToken`）**：
   - 针对 `pending_training`（及 `pending_replay`）实现独立只读原像采集器（不调用 `JSONDecoder`、`Data(base64Encoded:)` 解码失败容忍或 `sanitizedForLegacyCorruption()`）：
     - 从 SQLite Row 依次按列取出全部列值，显式编码 **SQLite 全部 5 种存储类别**（`NULL` / `INTEGER` 64-bit LE / `REAL` IEEE-754 位模式 LE / `TEXT` 原始 UTF-8 字节 / `BLOB` 原始二进制字节——确保即便异常将 `BLOB` 写入 `TEXT` 列也能无崩溃区分具体类型并绑定进 CAS 供安全清理），覆盖全部身份字段（Normal：`session_key`、`epoch_id`、`epoch_revision`；Replay：`record_id`、`started_at`、`replay_session_key`）与全部数据列（`training_set_filename`、`training_set_schema_version`、`writer_version`、`global_tick_index`、`upper_period`、`lower_period`、`position_data`、`fee_snapshot`、`trade_operations`、`drawings`、`started_at`、`accumulated_capital`、`cash_balance`、`drawdown`、`drawing_default_style`）；
     - 同时拼入精确 sidecar 键名及 `settings` 表原始 `value` 文本（区分 `NULL` 与存在文本）；
     - 以长度前缀抗碰撞编码做 SHA-256 生成 `casToken`；
   - `clearPending(ifCASToken:)` / `clearReplay(ifCASToken:)` 在 `dbQueue.write` 事务内重新计算当前数据库行 + sidecar 原像的 SHA-256，严格一致方执行该单一目标槽及对应 sidecar 的删除，**绝不影响另一槽位**。
2. **`#303` 损坏保留、可恢复修复适配与显式 CAS 清理（不重写 `#303` 架构）**：
   - **分离“数据拥有槽（`pending_training`/`pending_replay` + sidecar）”与“物理缓存安装资格（`is_installed`）”**：
     - 对 **`schemaVersion == 3`（`.m1`，含迁移前 `writerVersion == nil` 与 `writerVersion == 1`）**：
       - `PendingSlotCleaner`（`loadTrainingSetForResume`、`openAndReadForRecord`）、`DefaultFileSystemCacheManager+Lease` 与 `CacheManifestDAOImpl+Lifecycle.evictCorruptBoundSlot` **严禁**在缓存文件缺失、零字节或物理损坏时静默删除 `pending_training`、`pending_replay` 或其 `settings` sidecar，**也严禁**静默回退到开新局（尤其当双槽引用同一逻辑 `.m1` 文件时，恢复其一失败绝不可连带抹除另一槽与 sidecar）；
       - 仅当 `activeReaderCounts[boundSha] == 0` 且实盘确认物理文件缺失/零字节/损坏时，在严格锁序 `cacheQueue -> dbQueue` 内只退役物理安装资格（将 `cache_bindings` 置为 `is_installed = 0, has_local_owner = 0`，**保留 `binding_state = 'bound'`、固定 `bound_sha256` 与 `training_set_id`**）：从而 `listFreshEligibleBindings()` 自动跳过该缺失/坏档不作为新局候选，而双槽及 sidecar 完整可诊断保留；
       - 若实盘为**健康但摘要不匹配文件**（`.healthyWrongDigest`）或无已知固定摘要（`legacy_unbound`）：**严禁重绑定到错误摘要、严禁不安全覆盖本地路径**，保留未解决槽位并呈递明确用户指引（重下原包或通过 `Raw CAS` 显式单槽丢弃）；
       - 若 `activeReaderCounts[boundSha] > 0`：严禁实时覆写或摘除，返回可重试活跃读租约错误。
     - **受保护槽上的同 SHA 合法重下修复适配**：
       - 现有 `CacheManifestDAOImpl+Lifecycle.retireCorruptOrMissingObject` 对受 `pendingTargets` 保护的对象返回 `false`，导致保护槽留存期间重下同 SHA 包被永久卡死。为此保持 `retireCorruptOrMissingObject` 对破坏性删除的保护不变，同时在 `DefaultFileSystemCacheManager+Publish.publishCore` 与 `CacheManifestDAO` 增加窄修复路径（`repairCorruptOrMissingBoundObject` / `commitPublication` 同 SHA 修复分支）：
         - 仅当满足全部条件时允许修复：(i) 队列外已将新下载/本地导入文件暂存至 `.staging-<uuid>.sqlite`、经 `dbFactory.openAndVerify(expectedSchemaVersion: 3)` 验证结构完整、且计算得真实 `prepared.sha256` 与 `existingBinding.boundSha256`（及 `existingObj.contentSha256`）**逐字节严格相等**；(ii) 在 `cacheQueue` 内确认 `activeReaderCounts[prepared.sha256, default: 0] == 0`（无活跃 reader）；(iii) 在队列内重验盘上现存目标文件确实缺失或经真实流式 hash、打开及内容检验确证损坏（零字节流式读证据同样属于确证损坏）；**仅摘要不同且文件仍健康的字节不得摘除或覆盖，未知 I/O/活跃租约也必须 fail-closed**；随后按现有不可变发布与孤儿文件规则原子移动已验证 `.staging` 文件至安全 `objects/<sha256>.sqlite`（已有健康同 SHA 目标直接复用，不重写、不产生双副本）；(iv) 在单次 `dbQueue.write` 事务内更新该同 SHA 的 `cache_objects`（`storage_rel_path`、`byte_size`、`last_accessed_at_ns`），并依照 `#303` 原有来源归属、journal 原子发布、容量和最终引用图规则恢复 `cache_bindings.is_installed`，不得伪造 local owner 或确认态（全程不触碰 `pending_training`、`pending_replay` 与 sidecar）；崩溃或事务失败时依据现有 manifest/孤儿恢复规则保持槽位、固定 SHA 及合法重试，禁止 stale unlink；
       - 修复完成后，原有保留槽可立即无缝恢复；若用户选择放弃而非重下，必须通过 `clearPending(ifCASToken:)` / `clearReplay(ifCASToken:)` 精确清除指定槽位与 sidecar，另一槽完好无损。
     - 对 **`schemaVersion == 2`（`.m3`）**：完整保留 `#303` 原有真损坏自动清理与 `evictCorruptBoundSlot` 行为不变。
3. **Replay 同记录/同秒实例隔离（`replaySessionKey` 全链路贯通）**：
   - `TrainingSessionCoordinator.now` 精度为 1 秒；同秒内对同一 `recordId` 重开新 Replay 会产生相同 `(recordId, startedAt)`。为此将实例级 `replaySessionKey: String?` 贯通全部 Replay 所有权与读取路径：
     - `CachePendingSlotOwner`: 扩展为 `.replay(recordId: Int64, startedAt: Int64, replaySessionKey: String? = nil)`；
     - `CachePendingSlotOwnerVerifying`、`CacheManifestDAOImpl.verifyPendingSlotOwner` 与 `RepositoryBackedPendingSlotVerifier`：在 `dbQueue` 内（绝不 DB 回调 Cache；外层保留 `cacheQueue -> dbQueue`）核验 `pending_replay` 的 `(record_id, started_at, training_set_filename, training_set_schema_version, replay_session_key)`：
       - 若 `owner.replaySessionKey != nil`（且去除空白后非空），行内 `replay_session_key` 必须非空且**严格相等**（`nil`-only 旧路径绝不可匹配带 key 槽位）；
       - 若 `owner.replaySessionKey == nil`（仅用于迁移前 legacy/v2 无 key 槽），行内 `replay_session_key` 必须为 `NULL`（绝不可匹配带 key 新槽）；
     - `PendingPeriodStateSidecar.ReplayEnvelope`：新增 `replaySessionKey: String?` 字段；`saveReplayState(_:recordId:startedAt:replaySessionKey:state:)` 与 `loadReplayState(_:recordId:startedAt:replaySessionKey:)` 按完全相同的 `(recordId, startedAt, replaySessionKey)` 与 `nil`/非空隔离规则存取，杜绝同秒旧 sidecar 串附到新 Replay 实例；
     - `PendingReplayRepository`：新增 `clearReplay(ifReplaySessionKey:)` 与 `clearReplay(ifCASToken:)`，保留 `clearReplay(ifRecordId:)` 仅用于 `activeReplaySessionKey == nil` 的 legacy 兼容；`ReplaySlotInfo` 携带 `writerVersion`、`startedAt` 与 `replaySessionKey`；
     - `TrainingSessionCoordinator+Replay`：维护 `activeReplaySessionKey: String?`（`endSession()` 清零）；`.m1`（及新增键控）fresh Replay 生成唯一 `makeSessionKey()`，resume 恢复 `pending.replaySessionKey`；`replaySettlementPayload` 与 `discardSession` 在 `activeReplaySessionKey != nil` 时强制走 `clearReplay(ifReplaySessionKey:)`（禁止仅凭 `ifRecordId` 误清同秒替换后的新实例）；`pendingCheckpointStatus` 与 Replay 恢复/诊断全路径统一校验 `replaySessionKey`。
4. **Autosave 生命周期边界、防自等待、代际守卫与零交易直结**：
   - **禁止内部自等待与误置 `terminating`**：
     - `TrainingSessionCoordinator.saveProgress(engine:)`、`saveReplayProgress(engine:)`、`performAutosaveIteration(engine:)` 与后台 `flushAutosave(engine:)` **严禁**调用 `fenceAndDrainAutosaves()`、**严禁**在 `autosaveTask` 内部 `await autosaveTask?.value`、且**严禁**设置 `terminating = true`；
   - **外部生命周期显式 `fenceAndDrainAutosaves()` + 终局快照捕获 + 代际守卫**：
     - 仅在真正退出/结算/弃局/替换清理等**外部生命周期边界**（`finalize`、`replaySettlementPayload`、`discardSession`、`back()`、`exitPreservingProgress()`、`endSession()`）先显式调用 `fenceAndDrainAutosaves()` 停止新调度并等待在途 `autosaveTask` 完成，随后再基于当前权威引擎状态捕获终局快照或执行条件写入/清理；
     - 引入单调递增会话代际计数 `autosaveGeneration: UInt64`（于每次开局/续局/`endSession()` 递增）：`autosaveTask` 在循环入口与每次迭代前校验 `(autosaveGeneration, activeEngine, activeSessionKey/activeReplaySessionKey)` 一致性，仅在匹配且为当前任务时清理 `autosaveTask = nil`，杜绝跨会话延迟写污染；
   - **失败/取消后可恢复（与 §4.1(1) 冻结请求严格协同）**：
     - 对 `replaySettlementPayload`（不入账 `training_records`）、`back()`、`exitPreservingProgress()` 或 `discardSession()`：若在 `fenceAndDrainAutosaves()` 后失败或被取消且会话未调用 `endSession()` 销毁（`autosaveGeneration` 未变），立即将 `terminating` 恢复为 `false`，确保后续交易、画线与 `flushAutosave` 正常恢复；
     - 对写库型 `finalize`：在 `fenceAndDrainAutosaves()` 后若发生失败或取消且 `endSession()` 未执行，必须先按 `sessionKey` 查询 `training_records` 收据并执行与 §4.1(3) 完全相同的单一完整幂等身份裁决（§4.1(1) 四态）：
       1. **已提交且身份匹配**（`writerVersion`、`v1` `SettlementRequestFingerprint` 与全持久化列或 legacy 规则全部通过）：直接按已提交收据与当前活跃余额完成结算（`handleSessionEnded` 语义），绝不重开编辑或双结；
       2. **同 key 身份失配**（`existing != nil` 但指纹/字段/`writerVersion` 不符）：保持拒绝并停留在 `finalizeFailed` 路径（绝不走 `handleSessionEnded`），维持 `terminating = true`、保留 `frozenSettlementRequest`、禁止重开编辑/autosave 或自动重提；
       3. **确未提交**（`existing == nil`）：恢复 `terminating = false`（受 `autosaveGeneration` 保护）以允许代际受控 autosave、画线/持仓编辑或继续非终局空仓局，并在任何相关变更时失效旧 `frozenSettlementRequest`；
       4. **库查询失败 / 结果未知**：保留 `frozenSettlementRequest` 并保持 `terminating = true` 阻塞新变更直至重新核验落入上述 1–3 之一。
   - **真实可恢复性三段式验证（纯值预检 -> 落盘 -> 回读核验）**：
     - `saveProgress` / `saveReplayProgress` 在写库前先在纯值层完成候选快照预检（`encodePosition`、`LossyDrawingArray.reconciled`、`.v3Versioned`/模式不变量），失败不污染已有检查点；
     - 写入 pending 与 sidecar 后，在 `exitPreservingProgress()` / `back()` / `pendingCheckpointStatus(for:)` 报告“进度已保存”或 `.usable` 之前，必须真实回读数据库已提交的权威检查点，校验当前会话令牌（`sessionKey` 或 `replaySessionKey` + `startedAt`）、`#303` 缓存可读性与 owner 匹配、以及 `startTick <= globalTickIndex <= maxTick` + `LedgerKernel` 确定性可重放性；任一不通过则**绝不提示“已保存”**，如实返回 `.cannotPreserve(reason:)` 或失败提示；
   - **零历史检查点合法终局（Zero-op / No-prior-checkpoint Finalize）**：
     - 新开会话或零交易（`ops == []`）会话即便从未触发过任何 `pending_training` 写入（`pending_training` 表无行或 `autosaveTickInterval > 1`），`finalize(engine:)` 在 `fenceAndDrainAutosaves()` 后仍须直接通过 `startTick <= terminalTick <= maxTick` 与 `LedgerKernel` 终局校验，并在 `SessionFinalizationPort` 单事务内完成 `training_records` 写入与 `settings.total_capital` 原子更新（`pendingKey == sessionKey` 清槽自然为 no-op）。

### 4.4 UI 真实性与盲测兼容

- `HomeView` / `HomeContent` / `HistoryActionSheet`：按可恢复诊断区分“可继续恢复（沿用 `anonymousResumeSubtitle` 与 `DisplayTextSanitizer` 盲测脱敏）”与“已发现损坏/不可恢复旧槽（展示原因与带 `Raw CAS` 的显式放弃按钮，严禁静默新开局）”；Replay 区分“恢复已有 Replay 槽”与“基于源记录干净重开”；
- 无法强平结算（如 `100 @ 0.01` 余 `2`）：展示“无法完成强平结算（卖出费用超过当前可用资金）”提示卡片，保留真实持仓与可用现金现场，允许“打开复盘查看”或“显式放弃本局（不动用周期余额）”。

---

## 5. 后端 B3/B4 同步兼容性与 Wire 契约

PG `0011_sync_state_stream` 表结构零变更，不改任何安全与权限配置。

### 5.1 B3 已结算同步模型与端到端校验（[sync_settled_models.py](../../../backend/app/sync_settled_models.py)、`sync_settled_repo.py`、[sync_settled_routes.py](../../../backend/app/sync_settled_routes.py)）

1. **`RecordPayload`（`extra="forbid"`）扩展与严格配对约束**：
   - 新增 `closingCash: FiniteFloat | None = Field(default=None, ge=0.0)` 与 **`writerVersion: StrictInt | None = Field(default=None)`**（直接复用 `sync_settled_models.py` 已有 `StrictInt` `BeforeValidator(_validate_strict_int)`，在类型转换**前**即拦截 `bool`、`str` 与 `float`/`1.0`，避免 `after`-validator 被 Pydantic 隐式强制转换绕过）；`FeeSnapshotPayload` 保持仅有 `commissionRate` 与 `minCommissionEnabled`，`5.0` 与 `0.0005` 仍取 `sync_settled_models.py` 内置常量，不发明额外费用字段；
   - `model_validator(mode="after")` 校对：`writerVersion in (None, 1)`、成对全空/全非空 `(closingCash is None) == (writerVersion is None)`，以及 `writerVersion == 1` 强制 `trainingSetSchemaVersion == 3`。
2. **老行零哈希漂移与 HTTP 出站选择性序列化**：
   - 注意到 `sync_settled_routes.py` 使用 `res.model_dump()`、`sync_state_routes.py` 使用 `res.model_dump(mode="json")`，而既有模型本身包含合法显式可空字段（如 `endedAt: null`、`epochClientId: null`、`drawingDefaultStyle: null` 等，受 `test_openapi.py` 约束），**严禁采用全局 `exclude_none=True`** 破坏已有 `null` 键合约；
   - 改为**新字段选择性省略**（同时作用于规范摘要函数 `record_payload_to_canonical_dict`、`retype_record_payload_from_jsonb`，以及 `RecordPayload` HTTP 出站序列化路径）：当且仅当 `writerVersion is not None` 时输出/保留 `"closingCash"` 与 `"writerVersion"`；当二者为 `None`（老行或客户端省略/`null` 等价传入）时仅省略这两个新键，确保存量 JSONB、`sync_settled_v1.json` 响应体与 `_digest_record_create_inputs` SHA-256 摘要逐字节不变；若同一 `session_key` 重试被篡改版本字段，摘要失配直接触发冲突拒绝。
3. **`verify_record_and_fold` 与 `_verify_swift_review_endpoint`（均位于 `sync_settled_models.py`）精确对齐**：
   - `writerVersion == 1` 分支（无人工上限、无缩放容差）：
     - 期初精确匹配：`normalize_signed_zero(record.totalCapital) == normalize_signed_zero(canonical_opening)`（`0.0 < totalCapital` 有限）；
     - 完整有序操作重放：按 `(globalTick, op_index)` 排序（`op_index` 连续 `0..N-1`，`op_id` 不重复，支持 `0` 笔 `ops`，每笔 `globalTick <= record.finalTick`），严格采用与 Swift 相同的左结合算术 `(notional - expected_commission) - expected_stamp` 与 `cash + expected_proceeds >= 0.0`（买整百手 `stampDuty == 0`，卖全平允许零股否则整百手且允许负净收入只要 `new_cash >= 0`，完整检查 `_check_position_invariants` 与 `buyCount`/`sellCount`），最终 `shares == 0`；
     - 终点与双口径校验：**同时**要求 `replayed_cash == record.closingCash`（与 Swift 重放现金 `swift_cash == record.closingCash`）、`record.profit == normalize_signed_zero(record.closingCash - record.totalCapital)`、`record.returnRate == normalize_signed_zero(record.profit / record.totalCapital)`（二者皆有限），且 `_verify_swift_review_endpoint` 直接以 `record.closingCash` 为真实终值校验，不再以 `swift_initial + record.profit` 反推；
     - `verify_record_and_fold` 返还 `next_capital = record.closingCash`（如 `1e20 -> 99.95` 无损流向 `WP-A13`）。
   - `writerVersion is None` 分支：保留完整原有 legacy 校验、容差与 `max(0.0, opening + profit)` 折算。

### 5.2 B4 待定态同步模型（[sync_state_models.py](../../../backend/app/sync_state_models.py)、[sync_state_retypers.py](../../../backend/app/sync_state_retypers.py)、`sync_state_routes.py`）

- 待定态处于盘中阶段，持有的现金与持仓未形成最终结算态，故不添加 `closingCash`；为使 `WP-A13` 跨端恢复能区分写入器身份与 Replay 实例归属，在 `_PendingBasePayload` 添加 **`writerVersion: StrictInt | None = Field(default=None)`**，在 `PendingReplayPayload` 添加 **`replaySessionKey: StrictStr | None = Field(default=None)`**（`pydantic.StrictStr` + `check_clean_string`）：
  - 校验：`StrictInt` 在转型前拒绝 `bool`/`str`/`float`，`writerVersion in (None, 1)`，`writerVersion == 1` 强制 `trainingSetSchemaVersion == 3`（`.m1`）；`StrictStr` 拒绝非字符串，`PendingReplayPayload` 在 `writerVersion == 1` 时强制 `replaySessionKey` 非 `None` 且剔除空白后非空（`writerVersion is None` 允许 `replaySessionKey is None`，若非空亦需通过 `check_clean_string`）。
  - 序列化：规范字典（`canonical_pending_payload_to_dict`、`retype_pending_payload_from_jsonb`）与 HTTP 出站仅在 `non-None` 时输出 `writerVersion` / `replaySessionKey`，值为 `None` 时仅省略该新增可选键（保留原有 `drawingDefaultStyle: null` 等已有可空键语义），维持 `sync_state_v1.json` 夹具及老行 SHA-256 零变动。

### 5.3 OpenAPI 同步与版本号

- `backend/openapi.yaml` 与 `backend/app/main.py` 版本从 `"1.9"` 升至 `"1.10"`；`DefaultAPIClient` 保持不增设冗余 HTTP 协议头，依赖现有严格 JSON 模型与 `writerVersion` 成对校验守卫边界。

---

## 6. 最小充分验收测试矩阵与主要风险

### 6.1 TDD 与最小验收测试矩阵（实现阶段零跳过全通过）

| 覆盖维度 | 真实环境 / 目标 | 必测用例与反例断言（无 Skip / 无放宽断言） |
|---|---|---|
| **账本内核与反例** | `KlineTrainerContractsTests` (Swift Host) | C1 可实现全序列（`1e20` 买清 -> `99.95 / 19990` 精确传递）与**遗留到新版本转移测试**（前置 legacy `1e20` 局 -> 新 `writerVersion = 1` 局 `99.95` -> 混合归档折叠与 B3 顺序通过）；C2 (`100 @ 0.01` 余 `2` 禁止负强平/clamp，余 `10` 得 `5.9995`)；C3 (`100000.nextDown` / `5e-7` 精确拦截)；C4 (独立算术边界 `2^40 -> 7*2^35+2^-14`、`¥64`)；C5 (倒数第二根全平 + 尾柱 `1e306`、预校验防半残、`0` 笔 `ops` 合法结算)；C6 (**大周期多步跳转 vs 单步逐步回撤完全等价**、**同 tick 多操作序回撤**、**中途 `.unavailable` 恢复与终局可结**、`tierForFraction(greatestFiniteMagnitude)` 无 trap、`1500 @ greatestFiniteMagnitude` 拒买、越界 `peak=0.5/maxDrawdown=1e308` 拒、非有限 `returnRate` 与 UI `"—"`)；C7 (Review 全序列禁预过滤、冻结 `FeeSnapshot` 与 `TradeCalculator` 常量精确比对)；**端上可玩下界 `startTick`**：含预热柱包（`startTick > 0`）拒绝预起点检查点（含 `ops == []`）与预起点 `op.globalTick < startTick`，精确边界 `startTick`/`maxTick` 与跨步调度一致 |
| **GRDB 迁移与持久化** | `KlineTrainerPersistenceTests`（真实 GRDB + `UserVersionAssertionGuardTests` + `M01MatrixSyncGuardTests` + `#303` Cache 集成测试） | `0013 -> 0014` 无损迁移（存量 v2 `.m3` 与存量 v3 `.m1` 零回填、`epoch_revision`/`settlement_request_digest` 保持 `NULL`）；`PRAGMA user_version == 12`；三表触发器拦截半残配对、`schema != 3` 打 `v1`、`v1` 缺 `epoch_revision`/`settlement_request_digest`/`session_key`/`replay_session_key`；**延迟提交后幂等重试**：碰撞重铸 `draw_uuid` 后经后续结算/Epoch 切换/重置及零待定场景原请求重试精确通过且不回滚 `total_capital`（端口返回当前余额独立于记录 `closingCash`），同 key 篡改 op/record/drawing/writer/finalTick/fee 拒绝，保留现有 v2 匹配行为；**时钟倒拨混合记录测试**（`id=1 createdAt=2000`, `id=2 createdAt=1000`）：`activeBalance`、`EpochRepositoryImpl.statistics`、`RecordRepositoryImpl.statistics`、`EpochArchiveContent`、`HomeSparkline`、`AnalyticsCareerEngine` 按提交序 `id` 精确折叠 `closingCash`，UI 列表维持 `(createdAt DESC, id DESC)`；**`#303` 损坏保留与修复**：双槽（`pending_training`+`pending_replay`+sidecar）同引损坏/0字节/缺失 `schema3` 文件时恢复其一保留双槽与 sidecar 并降级选包资格、健康错摘要不重绑、目标 `Raw CAS` 单槽清理保留另一槽、无活跃 reader 时合法同 SHA 重下修复恢复、`v2` `.m3` 真坏保持原清理；**Replay 同记录同秒替换**：新 `replaySessionKey` 下旧 owner token/旧 sidecar/`nil` legacy 均不能匹配新槽，条件清槽保新槽；**全列 5 存储类型（含 `TEXT` 列注入 `BLOB`）+ sidecar `Raw CAS`**；`InMemoryAppLedger` 同构与 `AppContainer+DebugSeed` |
| **Coordinator / Replay / UI** | Catalyst（守卫或按需更新 `3158` / `292` 基线）+ iOS Generic App Build | **Autosave 与生命周期**：`requestAutosave -> performAutosaveIteration -> saveProgress` 不自等待、后台 `flushAutosave` 不置 `terminating`、`back`/`exitPreservingProgress` 预检+写后回读核验、全新/零交易无历史检查点合法直结、`finalize`/退出失败或取消重试正确恢复 autosave 能力；**冻结请求失效与 Coordinator + 真实端口四态收据核验**：(1) 真实结算失败且确证未提交（`existing == nil`）-> 修改画线与/或继续手动提前结束的非终局空仓局推进 tick/新交易 -> 重试精确落库最新终态（全新 `createdAt` 与新 `settlement_request_digest`，不丢失 `pending_training`），未变更重试保持同一 `createdAt`/摘要；(2) 结果未知/提交后经真实端口匹配核验（含后续结算、周期切换或资金变更后）按 `sessionKey` 完整指纹+持久化列+`writerVersion` 校验通过并直返当前活跃余额（独立于记录 `closingCash`），不重开变更或双次入账；(3) **失败 `finalize` 遇同 key 失配收据**（错误 `writerVersion`、篡改 `SettlementRequestFingerprint` 或变更请求/op/画线/`finalTick`/费率）在 Coordinator 与真实 `SessionFinalizationPort` 上均保持拒绝（保留 `finalizeFailed` 失败态、保留冻结请求、禁重开编辑/autosave/重提，绝不伪收敛为 `handleSessionEnded` 成功）；(4) 收据读库错误保持冻结请求与阻塞新变更直至安全对账；Replay 续局强制源 `record.feeSnapshot` 与 `record.totalCapital`、`replaySessionKey` 同秒隔离；**迁移前 `writerVersion == nil` `.m1` 健康粗步检查点升级**（真实跳过 `2e20` mark、`maxDrawdown == 0.0` 在旧域合法 -> 显式原子升级 `writerVersion = 1` 并重算 v1 回撤 -> 续玩精确结算 `99.95`，无现金丢失；真正坏账仍 fail-closed 不丢槽；`1e20` Path B 消去阻断）；`Home`/`Back`/`Pop`/`Teardown` 预检禁假“已保存”；`HomeContent` 盲测脱敏；无法强平提示卡；**若涉实质 UI 变更则补充独立 Visual Reviewer** |
| **后端 B3/B4 与冻结契约** | Ubuntu Strict CI (`pytest` `1571+`) + `scripts/check_app_schema_drift.sh` | B3 省略/`null` 与 `sync_settled_v1.json` 及老 JSONB 摘要零变化；B3 HTTP 出站保留既有可空字段且新行完整输出 `closingCash`/`writerVersion`；B3 **`StrictInt`/`StrictStr` 拒绝 `True`/`"1"`/`1.0`/畸形空白字符串**、半残/`v2+v1`/偏差 `422`；`verify_record_and_fold`（**保持无 K 线 `0 <= op.globalTick <= record.finalTick` 边界与终局回撤域校验，不引入外部行情依赖** + `_verify_swift_review_endpoint`）对 `1e20 -> 99.95`、`0` 笔 `ops` 与负净收入合法卖出双端一致；B4 `writerVersion`/`replaySessionKey` 校验与 `sync_state_v1.json` 零变化；`test_openapi.py` & `test_frozen_contract_texts.py` 通过；源码 `0 warnings` |

> 本地执行约束：若默认 SwiftPM 沙盒存在 nested 测试约束，遵循既有 XcodeHost（pinned packages）方式运行双目标测试并保证源码 `0 warnings`。

### 6.2 主要技术风险与门控顺序

1. **迁移前存量 v3 pending 与历史测试数据契约区分**：实施时必须区分模拟“存量 `writerVersion == nil` 历史行”与“新 `writerVersion == 1` `.m1` 链路”的夹具，严禁混合或通过数值推断改变其身份。
2. **B3/B4 摘要及 HTTP 序列化敏感性**：必须在单元测试中同时锁定 `canonical_dict`、PG JSONB 回读与 FastAPI `JSONResponse` 出站输出，防止全局 `exclude_none=True` 误删既有显式 `null` 键或漏删 `None` 新增键。
3. **合规门控顺序**: 本规格通过**独立 L3 Spec Review PASS** 后即可进入 `Plan -> Implementation -> Verification` 阶段；合入主干 PR 前按 [CODEOWNERS](../../../.github/CODEOWNERS) 取得 `@agateuu1234-bit` 对 `docs/superpowers/specs/**`、`docs/governance/**` 与 `/kline_trainer_modules*.md` 的审批及 CI 全绿（不阻塞 Spec PASS 后的 Plan 启动）。
