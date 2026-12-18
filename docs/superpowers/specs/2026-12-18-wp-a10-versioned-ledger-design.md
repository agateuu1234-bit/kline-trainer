# WP-A10-VersionedLedger 设计规格 (Route II / W3 L3)

- **状态**: Draft for Independent L3 Spec Review (Rev 3)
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
| C7 | Review 过滤未来操作 / 未校验 `FeeSnapshot` 与 `TradeCalculator` 费率常量 | `ReviewLedger.state` 预先 `operations.filter { $0.globalTick <= t }` 放过越界操作，且未对照冻结 `FeeSnapshot` 与 `TradeCalculator` 常量校验；`RecordRepositoryImpl`/`Pending*RepositoryImpl` 解码调 `sanitizedForLegacyCorruption()` | `.v3Versioned` 在任意步检验前先校验全序列 `0 <= op.globalTick <= cutoffTick`（禁止预过滤）、按 `(globalTick, arrayIndex)` 稳定排序、禁用 `sanitizedForLegacyCorruption()` 并逐笔严格核验手续费与印花税 |
| C8 | Replay 源费率缺失 / 空槽与可恢复性混淆 / 非条件清槽 / 虚假保存提示 | `TrainingSessionCoordinator+Replay` 续局误用 `pending.feeSnapshot`；`HomeView`/`HistoryActionSheet` 未验证可恢复性；`discardSession` 无条件 `clearPending()`；`pending_replay` 缺少实例级 `replaySessionKey`；退出/返回时可能虚假提示已保存 | Replay 开局与续局强绑源 `TrainingRecord` 的 `feeSnapshot` 与 `totalCapital`；`pending_replay` 增加可控 `replay_session_key` 列；全库以多列原文 + sidecar 原文构建 Raw CAS，拒绝任何无凭证清槽或失效状态的“已保存”提示 |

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

1. **`TrainingRecord`**（[AppState.swift](../../../ios/Contracts/Sources/KlineTrainerContracts/AppState.swift)，实际字段含 `createdAt`、`finalTick` 等，无 `endedAt`）：
   - 追加两个可选 `Codable` 属性（默认 `nil`，`CodingKeys` 末尾兼容老快照解码）：
     - `public var closingCash: Double? = nil`
     - `public var writerVersion: Int? = nil`
2. **`PendingTraining` 与 `PendingReplay`**（`AppState.swift`，实际字段含 `globalTickIndex`、`accumulatedCapital`、`cashBalance`、`startedAt` 等）：
   - 两者新增 `public var writerVersion: Int? = nil`；
   - `PendingReplay` 新增 `public var replaySessionKey: String? = nil`；
   - 同步更新 `ReplaySlotInfo`（[PendingReplayRepository.swift](../../../ios/Contracts/Sources/KlineTrainerContracts/Persistence/PendingReplayRepository.swift)），增加 `writerVersion: Int? = nil`、`startedAt: Int64` 与 `replaySessionKey: String? = nil`，使轻量归属诊断无需强解 payload。
3. **`FeeSnapshot` 边界澄清**（[Models.swift](../../../ios/Contracts/Sources/KlineTrainerContracts/Models/Models.swift)）：
   - `FeeSnapshot` **仅有** `commissionRate: Double` 与 `minCommissionEnabled: Bool` 两字段；最低佣金 `5.0`（`minCommissionAmount`）与印花税率 `0.0005`（`stampDutyRate`）均来自 `TradeCalculator` 固定常量，本规格不新增可配置费率字段。

### 2.2 成对不变量（Fail-Closed）

任意 `TrainingRecord` 必须严格落入以下二选一有效态：
- **Legacy 态**: `writerVersion == nil && closingCash == nil`（允许 `trainingSetSchemaVersion == 2` 或迁移前存量 `3`）。
- **Versioned v1 态**: `writerVersion == 1 && closingCash != nil`，且满足：
  - `trainingSetSchemaVersion == 3`（`.m1` 专用，严禁 `.m3` 使用）；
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
   - `BEFORE INSERT` & `BEFORE UPDATE` 触发器（覆盖全量写入与更新）：若 `(NEW.closing_cash IS NULL) != (NEW.writer_version IS NULL)` 或 `(NEW.writer_version = 1 AND NEW.training_set_schema_version != 3)`（注意覆盖所有 `!= 3`，不只 `= 2`），直接 `RAISE(ABORT, 'invalid_versioned_ledger_record')`。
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
2. **Epoch 链读取与混合推进**：
   - 归档 Epoch 统计（`EpochRepositoryImpl.statistics(epochId:)`）与 `RecordRepositoryImpl.listRecords` / `statistics()` 按既有稳定排序 **`(created_at ASC, id ASC)`** 折叠历史记录，`writerVersion == 1` 记录直接取精确 `closingCash`，不走 `totalCapital + profit`；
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

1. **操作合法性与冻结费率校验（含负值 `totalCost` 的卖出净额）**：
   - 每笔 `TradeOperation` 必须先独立校验：
     - `0 <= op.globalTick <= cutoffTick`（Review 时 `cutoffTick == record.finalTick`；Pending 恢复时 `cutoffTick == pending.globalTickIndex`；终局时 `cutoffTick == terminalTick`）；**Review 步进查任意中间时刻 `t` 前，必须先校验全部操作，严禁 `operations.filter { $0.globalTick <= t }` 隐藏未来越界或损坏操作**；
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
     - 鉴于现有 `TrainingEngine.advanceAndAccount` 在大周期步进时会直接跨过中间原子 tick，`.v3Versioned` 将 live 步进与回放日程统一为同一确定性循环（不需要在 DB 增加整串步进历史 sidecar）：
       1. 在起局 `startTick`：以 `openingCapital` 置初始 `DrawdownAccumulator`；若有在 `startTick` 发生的交易 op，按 `(globalTick, arrayIndex)` 逐笔执行并于每笔成交后以 `close(startTick)` 更新一次 MTM 净值；
       2. 每当周期从 `prevTick` 推进到 `newTick`（`prevTick < newTick`，不论单步或大周期多步跨越）时，按序遍历每一个经过的原子 tick `tau`（`(prevTick + 1)...newTick`）：先在 `tau` 执行一次抵达 K 线收盘价 `close(tau)` 的持仓 MTM 净值观测（`DrawdownAccumulator.update`），再按 `(globalTick, arrayIndex)` 顺序执行所有落在该 `tau` 上的交易操作（含同 tick 多笔或终局强平），并于每笔操作后以 `close(tau)` 更新一次 Post-op MTM 净值。
     - **语义收益与无隐藏 flag**：
       - 大周期单次跳转 `0 -> 4` 与 4 次单步 `0 -> 1 -> 2 -> 3 -> 4` 产生**逐 bit 完全一致**的 `peakCapital` 与 `maxDrawdown`；同 tick 多笔操作顺序确定；
       - 任何持仓 tick `tau`（`shares > 0`）若 `!(Double(shares) * close(tau)).isFinite || !(cash + holdingValue).isFinite`，`EquityValuation` 返回 `.unavailable`（HUD 与 Review 展示 `"—"`），且 `DrawdownAccumulator.update` 确定性跳过本次观测（不写入 `+inf` 或伪 `0`），**不依赖任何未持久化隐藏标志位**，同时因 `t = startTick` 与平仓终局 `shares == 0` 必为有限数，终局 `peakCapital >= max(openingCapital, closingCash)` 始终成立且可正常结算；
       - 对 `.v3Versioned` 的 `PendingTraining` / `PendingReplay` 恢复校验：根据持久化 `(openingCapital, feeSnapshot, ops, globalTickIndex)` 与本地完整原子 K 线按上述完全相同日程重演，逐项校对 `cashBalance`、`positionData` 与恢复出的 `drawdown`（`peakCapital` 与 `maxDrawdown` 必须精确一致），并保留 `.v2Legacy` / 历史记录既有 stored ratio 读取语义（不因历史缺失步进轨迹而重算旧记录回撤）。
   - **B3 服务端回撤校验域（离线无 K 线）**：因 B3 后端无本地原子 K 线数据与外部行情依赖，B3 **不重演历史盘中 K 线 MTM 回撤**，仅验证有序成交现金账本、精确 `closingCash`/`profit`/`returnRate` 以及终局存储 `record.maxDrawdown` 合法域（`-1.0 <= maxDrawdown <= 0.0` 且有限，且 `0` 笔交易时 `maxDrawdown == 0.0`）。
   - **精确 `returnRate` 有限性校验**：
     - 结算端按 `profit = normalizeZero(closingCash - openingCapital)`、`returnRate = normalizeZero(profit / openingCapital)` 重算并要求二者均 `.isFinite`（避免极小期初被巨大盈利除出 `+inf` 后污染记录）；若非有限则拒绝结算，已入库异常历史行在 UI 展示格式化中遇到非有限或 `(abs(rate) * 100.0).isFinite == false` 时显示 `"—"`，不显示 `"inf%"` 也不伪报 `"0.00%"`。

---

## 4. 原子持久化、槽位恢复、CAS 清理与生命周期

### 4.1 `SessionFinalizationPort` 唯一单事务与幂等账户隔离

`EpochRepositoryImpl.finalizeSession(record:ops:drawings:sessionKey:)`（实现 `SessionFinalizationPort`）在**单一 `dbQueue.write` 事务**内原子执行（且不在事务锁内访问外部缓存文件）：
1. **幂等性核验优先（含完整操作序列与版本字段）**：
   - 若 `training_records WHERE session_key = ?` 已存在记录 `existing`：
     - 必须核验 `existing` 与入参 `TrainingRecord` **全部不可变存储字段**一致（`trainingSetFilename`、`trainingSetSchemaVersion`、`createdAt`、`stockCode`、`stockName`、`startYear`、`startMonth`、`totalCapital`、`profit`、`returnRate`、`maxDrawdown`、`buyCount`、`sellCount`、`feeSnapshot`、`finalTick`、`epochId`、`epochRevision`、`closingCash`、`writerVersion`）以及完整有序 `ops` 序列与有序 `drawings`（非仅计数）；任一不符立即报错拒绝；
     - 若一致，**绝不再次改写 `settings.total_capital`**，返回 `(id: existingId, totalCapital: currentActiveBalance)`——其中 `currentActiveBalance` 读取当前活跃 Epoch 的真实账户余额 `authoritativeActiveCapital(db, activeEpoch)`（若已有后续局次推进过余额，避免旧重试返回过期 `closingCash` 造成调用方/UI 账户余额回滚）；同时单次结算面板自身依据本局 `record.resolvedClosingCash()` 展示本局期末现金，严格分离“单局期末结余”与“当前活跃周期总资产”。
2. **Epoch 锁与端口全量不变量核验**：
   - 校验活跃 Epoch 与 `epoch_revision` 匹配，`canonicalOpening = authoritativeActiveCapital(db, activeEpoch) > 0 && isFinite`；
   - 若 `record.writerVersion == 1`：
     - 核验 `record.trainingSetSchemaVersion == 3`、`closingCash >= 0 && isFinite`、`normalizedZero(record.totalCapital) == normalizedZero(canonicalOpening)`（精确相等！）、`profit == normalizedZero(closingCash! - canonicalOpening)`、`returnRate` 有限且相等、`maxDrawdown in [-1.0, 0.0]`；
     - 对包含 `0` 笔或 `N` 笔 `ops` 执行内核终局校验（确认末仓 `shares == 0`、全序列操作合法且复算现金精确等于 `closingCash!`）；
     - 确定更新账户余额 `nextBalance = closingCash!`；
   - 若 `record.writerVersion == nil`：新建 `.m1 (schemaVersion == 3)` 会话**严禁**以 `writerVersion == nil` 写入；`finalizeSession` 仅允许以下两类受控入口写 `writerVersion == nil`：(i) `.m3 (schemaVersion == 2)` 完整保留既有 v2 逻辑；(ii) 符合 §4.2(2B) 全部本地零现金丢失验证门控的迁移前 `.m1` 既有 pending 延续（要求 `1e-6` 期初内合法 + 本地 B3-legacy 镜像重放校验通过 + `normalizedZero(canonicalOpening + record.profit) == normalizedZero(actualFinalLiveCash)` 证明无大数消去丢现金）。
3. **原子落库与条件清槽**：
   - 插入 `training_records`、`trade_operations`、`drawings`，更新 `settings.total_capital = nextBalance`；
   - 仅当当前 `pending_training` 行的 `session_key == sessionKey` 时，在同一事务内删除 `pending_training` 行并清除 `settings['pending_training_period_state']`（不跨越 `sessionKey` 误删他人槽位）；
   - 事务提交退出 DB 锁后，按 `#303` 原有机制触发缓存引用更新与可选容量收敛（无 DB 锁倒置）。

### 4.2 迁移前存量 v3 Pending / Records 显式收敛边界

1. **存量已结算 `training_records`（`schemaVersion = 3, writerVersion = nil, closingCash = NULL`）**:
   - 永久保持 `NULL` 写入器标识与既有 `.m1HistoricalRead` 历史语义，不篡改、不回填 `closing_cash`。
2. **迁移前待定槽 `pending_training`（`schemaVersion = 3, writerVersion = nil`）**:
   - 升级后绝不因 `writerVersion == nil` 静默删槽或伪造新局，也不在线请求后端。按本地纯确定性检验分三路收敛：
     - **A. 可严格证明的显式升级 -> `writerVersion = 1`**: 当且仅当 `normalizedZero(pending.accumulatedCapital) == normalizedZero(canonicalOpening)`（精确相等）、原始未经 `sanitizedForLegacyCorruption()` 清洗的 `feeSnapshot`、`tradeOperations`、`positionData`、`drawdown`（按 §3.2(3) 遍历 tick 日程精确核验）、`sessionKey` 与 `epochId`/`epochRevision` 全量通过 `.v3Versioned`，且续玩终局满足严格无负强平结算时，写为 `writerVersion = 1, closingCash = exact`（端云完全一致）。
     - **B. 受限证明的历史延续 -> `writerVersion == nil`（离线本地 B3-mirror + 零消去门控）**: 若未能满足 (A) 的严格相等（例如迁移前 `<= 1e-6` 期初链漂移或既有可兼容非畸形历史特征），**严禁伪标 `writerVersion = 1`**（否则将产生被 B3 拒绝的记录）；仅当同时满足两项本地离线证明才允许按 `writerVersion == nil` 延续并入账：(1) 全序操作、未伪造的原始 `feeSnapshot` 与终局状态通过按 `sync_settled_models.py` legacy 分支规则构建的**本地确定性校验镜像**；(2) **终局零现金丢失门控**——以重构余额公式算出的 `normalizedZero(canonicalOpening + record.profit)` **严格等于（`==`）** 实际终局活期现金 `normalizedZero(actualFinalLiveCash)`（例如若发生 `1e20 -> 99.95` 大数消去导致 `0.0 != 99.95`，则证明该延续会真实丢现金并立即阻断入账！）。
     - **C. 保守 `unresumable` / 无法安全结算**: 若上述 (A) 与 (B) 均无法满足（含非有限/负费率、负强平已夹断、大数消去丢现金或 JSON 损坏），绝不静默丢弃或开新局，完整保留原始槽位并进入 `unresumable` / `cannotSettle` 友好恢复提示（供用户查看或通过 `Raw CAS` 显式清理）。
3. **迁移前待定 `pending_replay`（`schemaVersion = 3, writerVersion = nil`）**:
   - 同样按源 `TrainingRecord` 与原始字段检验；若要重新以严格模式开启全新 Replay，生成新 `replaySessionKey` 并写入 `writerVersion = 1`，不伪造旧槽版本。

### 4.3 Raw CAS 全列绑定、`#303` 所有权验证与统一诊断

1. **多列全保真 Raw CAS 令牌（`PendingSlotCASToken`）**：
   - 针对 `pending_training`（及 `pending_replay`）实现独立只读原像采集器（不调用 `JSONDecoder`、`Data(base64Encoded:)` 解码失败容忍或 `sanitizedForLegacyCorruption()`）：
     - 从 SQLite Row 依次按列取出全部列值，显式编码 **SQLite 全部 5 种存储类别**（`NULL` / `INTEGER` 64-bit LE / `REAL` IEEE-754 位模式 LE / `TEXT` 原始 UTF-8 字节 / `BLOB` 原始二进制字节——确保即便异常将 `BLOB` 写入 `TEXT` 列也能无崩溃区分具体类型并绑定进 CAS 供安全清理），覆盖全部身份字段（Normal：`session_key`、`epoch_id`、`epoch_revision`；Replay：`record_id`、`started_at`、`replay_session_key`）与全部数据列（`training_set_filename`、`training_set_schema_version`、`writer_version`、`global_tick_index`、`upper_period`、`lower_period`、`position_data`、`fee_snapshot`、`trade_operations`、`drawings`、`started_at`、`accumulated_capital`、`cash_balance`、`drawdown`、`drawing_default_style`）；
     - 同时拼入精确 sidecar 键名及 `settings` 表原始 `value` 文本（区分 `NULL` 与存在文本）；
     - 以长度前缀抗碰撞编码做 SHA-256 生成 `casToken`；
   - `clearPending(ifCASToken:)` / `clearReplay(ifCASToken:)` 在 `dbQueue.write` 事务内重新计算当前数据库行 + sidecar 原像的 SHA-256，严格一致方执行删除及 sidecar 清除。
2. **条件清槽与 `#303` `CachePendingSlotOwnerVerifying` 协同**：
   - `PendingTrainingRepository` 新增 `clearPending(ifSessionKey:)` 与 `clearPending(ifCASToken:)`；`PendingReplayRepository` 保留 `clearReplay(ifRecordId:)` 兼容，并新增 `clearReplay(ifReplaySessionKey:)` 与 `clearReplay(ifCASToken:)`。
   - 保留 `#303` `CachePendingSlotOwner` 既有签名（`.normal(sessionKey:)`、`.replay(recordId:startedAt:)`）：当同 `recordId` 下出现已有 Replay 槽与新开干净 Replay 并存请求时，`startedAt` + 实例级 `replaySessionKey` 共同界定归属；新开 Replay 提交前必须显式替代或通过条件清槽/覆盖确认清除旧槽，DB 事务提交后再释放或交由 `#303` 既有 `PendingSlotAtomicEvicting` / 后台容量收敛流程处理缓存文件，保持无 DB 锁内文件删除。
3. **统一可恢复性诊断与全生命周期保护（Preflight / Back / Pop / Discard）**:
   - 扩展 `pendingCheckpointStatus` 为共享诊断入口，覆盖 Normal 与 Replay：统一核验“槽存在 -> `#303` 训练组可读与 owner/lease 一致 -> 源记录与费率匹配（Replay）-> `LedgerKernel` 确定性可重放”；
   - **退出/保存/返回生命周期预检**：`TrainingSessionCoordinator.saveProgress` / `saveReplayProgress` / `finalize` 先 `fenceAndDrainAutosaves()`，再校验当前盘面状态可由持久化检查点完整无损重构；在 `TrainingView` 返回按钮、外部导航 Pop、Replay 退出及 `TrainingView+Teardown` 时，若待定状态非法（如缓存失效或检查点校验不通过），**绝不提示“进度已保存”或“可恢复”**，而如实呈递可观测恢复/放弃提示；`discardSession` 与 Replay 退出必须走 `ifSessionKey` / `ifReplaySessionKey` / `ifCASToken` 条件清理。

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
| **账本内核与反例** | `KlineTrainerContractsTests` (Swift Host) | C1 可实现全序列（`1e20` 买清 -> `99.95 / 19990` 精确传递）与**遗留到新版本转移测试**（前置 legacy `1e20` 局 -> 新 `writerVersion = 1` 局 `99.95` -> 混合归档折叠与 B3 顺序通过）、C2 (`100 @ 0.01` 余 `2` 禁止负强平/clamp，余 `10` 得 `5.9995`)、C3 (`100000.nextDown` / `5e-7` 精确拦截)、C4 (独立算术边界 `2^40 -> 7*2^35+2^-14`、`¥64`)、C5 (倒数第二根全平 + 尾柱 `1e306`、预校验防半残、`0` 笔 `ops` 合法结算)、C6 (**大周期多步跳转 vs 单步逐步回撤完全等价**、**同 tick 多操作序回撤**、**中途 `.unavailable` 恢复与终局可结**、`tierForFraction(greatestFiniteMagnitude)` 无 trap、`1500 @ greatestFiniteMagnitude` 拒买、越界 `peak=0.5/maxDrawdown=1e308` 拒、非有限 `returnRate` 与 UI `"—"`)、C7 (Review 全序列禁预过滤、冻结 `FeeSnapshot` 与 `TradeCalculator` 常量精确比对) |
| **GRDB 迁移与持久化** | `KlineTrainerPersistenceTests`（真实 GRDB + `UserVersionAssertionGuardTests` + `M01MatrixSyncGuardTests`） | `0013 -> 0014` 无损迁移（存量 v2 `.m3` 与存量 v3 `.m1` 零回填）；`PRAGMA user_version == 12`；三表触发器拦截半残配对、`schema != 3` 打 `v1`、`v1` 缺 `session_key`/`replay_session_key`；`finalizeSession` 单事务幂等（校验 `TrainingRecord` 全部字段与全 `ops` 序列，重试不回滚后续 `settings.total_capital`）、条件清槽与 sidecar；新旧混合 Epoch 按 `(created_at, id)` 折叠；**全列 5 存储类型（含 `TEXT` 列注入 `BLOB` 异常）+ sidecar `Raw CAS`**；`InMemoryAppLedger` 同构与 `AppContainer+DebugSeed` |
| **Coordinator / Replay / UI** | Catalyst（守卫或按需更新 `3158` / `292` 基线）+ iOS Generic App Build | Replay 续局强制源 `record.feeSnapshot` 与 `record.totalCapital`、`replaySessionKey` 隔离；迁移前 `writerVersion == nil` `.m1` pending 三分流（严格升级 vs 离线 B3-mirror+零消去延续 vs `unresumable`——`1e20` 消去不通过延续且不丢弃槽）；`Home`/`Back`/`Pop`/`Teardown` 预检禁假“已保存”；`HomeContent` 盲测脱敏；无法强平提示卡；**若涉实质 UI 变更则补充独立 Visual Reviewer** |
| **后端 B3/B4 与冻结契约** | Ubuntu Strict CI (`pytest` `1571+`) + `scripts/check_app_schema_drift.sh` | B3 省略/`null` 与 `sync_settled_v1.json` 及老 JSONB 摘要零变化；B3 HTTP 出站保留既有可空字段且新行完整输出 `closingCash`/`writerVersion`；B3 **`StrictInt`/`StrictStr` 拒绝 `True`/`"1"`/`1.0`/畸形空白字符串**、半残/`v2+v1`/偏差 `422`；`verify_record_and_fold`（**仅验证终局回撤域不访问行情 K 线** + `_verify_swift_review_endpoint`）对 `1e20 -> 99.95`、`0` 笔 `ops` 与负净收入合法卖出双端一致；B4 `writerVersion`/`replaySessionKey` 校验与 `sync_state_v1.json` 零变化；`test_openapi.py` & `test_frozen_contract_texts.py` 通过；源码 `0 warnings` |

> 本地执行约束：若默认 SwiftPM 沙盒存在 nested 测试约束，遵循既有 XcodeHost（pinned packages）方式运行双目标测试并保证源码 `0 warnings`。

### 6.2 主要技术风险与门控顺序

1. **迁移前存量 v3 pending 与历史测试数据契约区分**：实施时必须区分模拟“存量 `writerVersion == nil` 历史行”与“新 `writerVersion == 1` `.m1` 链路”的夹具，严禁混合或通过数值推断改变其身份。
2. **B3/B4 摘要及 HTTP 序列化敏感性**：必须在单元测试中同时锁定 `canonical_dict`、PG JSONB 回读与 FastAPI `JSONResponse` 出站输出，防止全局 `exclude_none=True` 误删既有显式 `null` 键或漏删 `None` 新增键。
3. **合规门控顺序**: 本规格通过**独立 L3 Spec Review PASS** 后即可进入 `Plan -> Implementation -> Verification` 阶段；合入主干 PR 前按 [CODEOWNERS](../../../.github/CODEOWNERS) 取得 `@agateuu1234-bit` 对 `docs/superpowers/specs/**`、`docs/governance/**` 与 `/kline_trainer_modules*.md` 的审批及 CI 全绿（不阻塞 Spec PASS 后的 Plan 启动）。
