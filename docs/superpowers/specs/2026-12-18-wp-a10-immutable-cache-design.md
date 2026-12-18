# WP-A10-ImmutableCache：不可变训练组缓存与持久发布清单设计规格

- **基准**：`main` `7e097f1e`（`feat/wp-a10-immutable-cache`）；**目标**：真实 SQLite 内容 SHA-256 身份 + `app.sqlite` 持久发布清单。保持零现金、iOS 17.6/Catalyst、0 警告、20 组容量、v2/v3 共存与盲测防剧透。不改训练组 SQLite schema、REST/OpenAPI 或 PG DDL；不提前拉入版本化账本重构、条件单或云同步。保留 `.github/CODEOWNERS`（`@agateuu1234-bit`）与 M0.1 门禁。

## 1. 现网根因（`7e097f1e` 已核实）

1. **可变路径覆盖（`DefaultFileSystemCacheManager.swift`）**：`store` 按 `<id>__<filename>` / `generations/v<N>/<id>__v<N>__<filename>` 覆盖同路径 bytes；`listAvailable`/`pickRandom` 靠目录扫描推断身份，无法隔离未发布文件。
2. **落盘与记账割裂（`DownloadAcceptanceRunner.swift`）**：`storeAndRecordStored` 用内存 `cacheOwnershipLock` 串行 `cache.store` 与 `journal.upsert(.stored)`，崩溃或 `.stored` 失败会留盘可被选孤儿；`deleteCachedFileIfUnowned` 按 `(trainingSetId, sqliteLocalPath)` 删档存在路径别名风险。
3. **选读分离（`TrainingSessionCoordinator.swift` / `+Replay` / `+Review` / `+Epochs`）**：各入口先选路径再调 `openReader` -> `DefaultTrainingSetDBFactory.openAndVerify`，选择与打开间无原子重验与 reader 保护。
4. **可变路径清槽（`PendingSlotCleaner.swift`）**：按 `(filename, schemaVersion)` 清槽后按可变路径 `cache.delete(file)`，未绑定诊断时内容摘要。
5. **旁路直存（`AppContainer+DebugSeed.swift` 等）**：直接调 `cache.store`，绕过 `AcceptanceJournalDAO`。

## 2. 核心架构：物理对象、逻辑绑定与单一串行边界

### 2.1 三张关系模型（`app.sqlite` Migration `0013_v1.25_immutable_cache_manifest`）
保持 `v1_4_baselineDDL` 与 `ios/sql/app_schema_v1.sql` 冻结基线不变，新增 additive migration `0013`（`PRAGMA user_version = 11`）：

1. **`cache_objects`（物理内容对象，不存归属来源）**
   - `content_sha256 TEXT PRIMARY KEY CHECK(length(content_sha256) = 64)`（对**已校验 SQLite 字节**流式计算 `CryptoKit.SHA256`；不用 `.zip` CRC32 替代）
   - `storage_rel_path TEXT NOT NULL UNIQUE`（新写 `objects/<sha256>.sqlite`；原地收编旧档保留原相对路径）
   - `schema_version INTEGER NOT NULL CHECK(schema_version >= 2)`、`byte_size INTEGER NOT NULL CHECK(byte_size > 0)`
   - `stock_code TEXT NOT NULL`、`stock_name TEXT NOT NULL`、`start_datetime INTEGER NOT NULL`、`end_datetime INTEGER NOT NULL`
   - `last_accessed_at_ns INTEGER NOT NULL`、`created_at INTEGER NOT NULL`（沿用既有纳秒时间精度 + `content_sha256` 作确定性 LRU tie-break；不用多余序号机制）

2. **`cache_bindings`（逻辑身份绑定、记忆与本地独立归属）**
   - `PRIMARY KEY (logical_filename, schema_version)`（`.sqlite` 规范名，v2/v3 严格分离）
   - `bound_sha256 TEXT`（仅观测到真实可读 bytes 时写入；未知历史或冲突时为 `NULL`）、`training_set_id INTEGER`
   - `binding_state TEXT NOT NULL CHECK(binding_state IN ('bound', 'legacy_unbound', 'conflicted'))`
   - `has_local_owner INTEGER NOT NULL DEFAULT 0 CHECK(has_local_owner IN (0, 1))`（1=独立 `direct`/`legacy_adopted` 本地持有；后续 `download` 发布**不覆盖**该列）
   - **去硬上限**：无 `512` 行上限；保留所有被 `cache_objects`、`training_records`、`pending_training`、`pending_replay` 或存活 journal 引用的绑定（LRU 淘汰后仍可重下校对）；仅 GC/reset 时清理无引用的孤立记忆行。

3. **`download_acceptance_journal`（增列，P2 状态机与扫描集不变）**
   - `ALTER TABLE` 追加 `content_sha256 TEXT`、`logical_filename TEXT`、`schema_version INTEGER`。
   - 保持 `P2JournalState`（`v2`）8 态、`retryPendingConfirmations` 扫描集（`.stored` + `.confirmPending`）及 8-hex CRC32 `content_hash` 既有不变量。

> 同 `content_sha256` 可被多个合法 `(logical_filename, schema_version)` 别名及多份 download lease 共享；磁盘仅存 1 份 `objects/<sha256>.sqlite`，逻辑归属与租约独立记账。

### 2.2 单一局部缓存串行边界（替换双层叶锁）
以现有 `DefaultFileSystemCacheManager.queue`（串行 `DispatchQueue`）为**唯一** app 内缓存协调边界（`InMemoryCacheManager` 用 `NSLock` 镜像等价语义）：
- **严格锁序**：仅允许 `cacheQueue -> DefaultAppDB.dbQueue`；绝不从 DB 回调 cache、绝不重入 `cacheQueue`、绝不持锁跨 `await`/网络。
- **锁外准备**：下载、zip 校验/解压、临时库 `openAndVerify`/`verifyNonEmpty`、拷入 `.staging-<uuid>.sqlite` 并流式算 `contentSha256` 均在 `cacheQueue` 外；`api.confirmTrainingSet` 在 `cacheQueue` 外。
- **队列内原子操作**（全在 `cacheQueue.sync` 内，单次 DB 事务不分裂）：
  1. **发布（`store` / `publishDownload`）**：若 `objects/<sha>.sqlite` 已存在，**实际校验文件字节大小与 SHA-256**（防外部篡改/损坏）后再复用；否则原子 `rename` 落位。单写事务内完成冲突校验、20 组容量/保护判定、更新 `cache_objects`/`cache_bindings`/（下载态）`journal(.stored)` 及删除未受保护 LRU 淘汰行；事务外、`cacheQueue` 内对 `activeReaderCounts[sha] == 0` 的已淘汰文件 `unlink`。
  2. **选读一体获取（`acquirePublishedReader`）**：查询合法已发布条目 -> 实际验证文件存在、`openAndVerify` 通过且字节 SHA-256 一致 -> `activeReaderCounts[sha] += 1` 并更新 `last_accessed_at_ns` -> 返回 `LeasedTrainingSetReader`。选、验、开、租在同一串行边界内，无需叶锁 + DB double-check。
  3. **释放与延迟清理**：`LeasedTrainingSetReader.close()` 关库后入 `cacheQueue` 减计数（`deinit` 兜底 `queue.async` 防死锁）；归 0 且已不在 `cache_objects` 时即刻 `unlink`。
  4. **拒收撤回、坏档清理与孤儿 GC**：均在 `cacheQueue.sync` 内先完成单次 DB 事务再操作磁盘；禁止从 `cache_objects` 以外裸目录选档。

### 2.3 Fresh Eligibility vs Retained Protected Bytes
- **Fresh 可选资格**（Normal `pickRandom` 与 History fresh `replay` 共用）：绑定 `B = (logical_filename, schema_version, bound_sha256 = S)` 仅当 `S` 在 `cache_objects` **且**（`B.has_local_owner == 1` **或** 存在绑定 `B` 与 `S` 且状态为 `.stored`/`.confirmPending`/`.confirmed` 的 `journal` 行）时方可选中。
- **拒收撤回（409/404 -> `.rejected`）**：单写事务将当前 lease 置 `.rejected`。若 `S` 仍有其它 fresh 归属者则保持可读可选；若为 **rejected-only**：被合法 `pending_*` 或活跃 reader 保护时保留 `cache_objects(S)` 供现有 `resume`/活跃局读完（**fresh 立即禁选**），退护后按 LRU/GC 清理；无保护则同事务删 `cache_objects(S)` 并即时/重启 `unlink`。

## 3. 旧档收编、缺失重下与 20 组容量收敛

1. **旧档收编与 `legacy_unbound`**：`0013` 先将 `training_records`/`pending_*` 既有 `(filename, schemaVersion)` 记入 `cache_bindings`（`'legacy_unbound'`, `bound_sha256=NULL`）。`AppContainer` 构造 `DefaultFileSystemCacheManager` 时（早于 `seedDebugFixtures`）在 `cacheQueue` 内幂等扫描旧路径（`<id>__<filename>` 与 `generations/v<N>/<id>__v<N>__<filename>`），按真实可读字节（`openAndVerify` + 流式 SHA-256，**不将旧 `journal.content_hash` CRC32 或 `sqlite_local_path` 直接作 SHA**）与 `download_acceptance_journal` 原记录精确（规范 `sqlite_local_path`、`training_set_id`、`schema_version`）对账分流：
   - **已存在 live 下载租约**（`.stored`/`.confirmPending`/`.confirmed`）：原地登记 `cache_objects(S)` 与 `cache_bindings('bound', S, has_local_owner=0)`，并在可证明匹配的 journal 行补齐 `content_sha256`/`logical_filename`/`schema_version`（保留原租约归属）。
   - **已知仅 `.rejected` 旧下载路径**：在 `.rejected` 行补齐 `content_sha256`，**严禁**置 `has_local_owner=1` 且**无 fresh 资格**；仅在被匹配 `pending_*`/活跃 reader 保护时保留 `cache_objects(S)` 与 `'bound'` 供续局（`has_local_owner=0`），退护后清理；未发布孤儿（如仅 pre-`.stored` 状态）同样绝不升级为 local owner，安全回收。
   - **确认无下载归属（真 `direct`/`debug`/合法无 journal 历史缓存）**：且同 `(filename, schemaVersion)` 唯一可读时，原地登记 `cache_objects(S)` 并置 `has_local_owner=1`、`binding_state='bound'`；同 bytes 多旧路径 alias 各自保留独立绑定与归属、共享同一 `cache_objects(S)`。
   - **未知/模糊归属与冲突**：fail-safe 不虚构有效 lease 或 `has_local_owner=1`，保留原数据与可恢复旧档；同 `(filename, schemaVersion)` 多不同 bytes/ID 旧档置 `'conflicted'` 并保留全源文件；损坏旧档保留原盘不入 `cache_objects`。重启后对账幂等。
2. **Legacy 缺失合法重下恢复**：对 `'legacy_unbound'` 历史或待续档，保持按 `(filename, schemaVersion)` 重下能力；校验 SQLite 合法且与现有 `training_records`（如 `stock_code`）/`pending_*`（如 `global_tick_index <= maxTick`）一致后，接受该次重下并将 `cache_bindings` 晋升为不可变 `'bound'`。若已 `'bound'` 但出现不同 SHA-256，或 `'conflicted'`，fail-closed 拒收并保留旧档/槽位，且**不命中 `PendingSlotCleaner.isCorruptTrainingSet`**。
3. **20 组上限与收敛**：`maxCachedSets = 20` 按 `cache_objects` 计数；新发布超限仅驱逐未受保护（非 `pending_*`、非 `.stored`/`.confirmPending`、非 `activeReaderCounts > 0`）最旧条目，全受保护时拒绝超容发布。升级现盘已超 20 组旧档不静默丢弃，待退护后由 LRU 自然收敛至 `<= 20`；归档记录不永久 pin 文件。

## 4. 入口统一、坏档清理与 M0.1 同步

- **全入口统一**：Normal fresh、`replay`、`review`、`resumePending`、`pendingCheckpointStatus` 与 `CacheSetMetadataReader` 均走 `acquirePublishedReader`；保持 `HomeContent.anonymousResumeSubtitle` 与 `DisplayTextSanitizer` 防盲测泄露。
- **坏档清理守卫（`PendingSlotCleaner`）**：`openAndReadForRecord`/`loadTrainingSetForResume`/`tryLoadNormalTrainingSet` 仅在 `isCorruptTrainingSet` 或字节 SHA-256 失配时携带 `expectedSha256` 进入 `cacheQueue.sync`；队列内不仅重验 `cache_bindings`/槽位仍匹配 `expectedSha256`，还**必须重新实际 `openAndVerify` + 流式 hash 当前磁盘文件**确认该份仍真损坏后才清槽、删 `cache_objects` 并延迟 `unlink`；若重验发现原诊断已失效/健康或已更新为其他 identity，保持旧槽并返回可恢复或可重试错误，绝不自动回退走 fresh path。
- **协议与 M0.1（保留 `@agateuu1234-bit` CODEOWNERS，不改规则）**：
  - `TrainingSetFile` 兼容追加 `contentSha256: String? = nil`；`AcceptanceJournalRow` 兼容追加 `contentSha256`/`logicalFilename`/`schemaVersion`（均非 Codable）；新增 `CacheManifestDAO` / `CachePublicationPort`（`KlineTrainerContracts` 定义，`DefaultAppDB` 单队列实现）。保留 `DownloadAcceptanceRunner.openAndVerifyForLease` 与 `SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS` 引用以满足 `backend/tests/test_frozen_contract_texts.py` 守卫。
  - **M0.1 A 类 bump**：`CONTRACT_VERSION` `"1.24"` -> `"1.25"`（`Models.swift`、`backend/qmt_pilot_db.py`、`m01-schema-versioning-contract.md`、`kline_trainer_modules_v1.4.md`）；`app.sqlite GRDB migration` -> `0013_v1.25_immutable_cache_manifest`（`PRAGMA user_version = 11`）；PG（`0011_sync_state_stream`）、训练组 SQLite（`3`）、`M0.3`（`1.6`）、`P2 journal states`（`v2`）不变；同步 `M01MatrixSyncGuardTests.swift`、`GoldenWavePersistenceRoundtripTests.swift`、`PolylinePersistenceRoundtripTests.swift`、`ModelsTests.swift`、`RenderStateBuilderTests.swift`、`CycleFibTimeRulerIntegrationTests.swift` 与 `test_frozen_contract_texts.py`（及引用 `"1.24"` 的后端契约断言）。

## 5. 可验证短矩阵

| 维度 | 核心场景与客观判据 |
|---|---|
| 正统入口 | Normal/Replay/Review/Resume 与设置检视均走 `acquirePublishedReader`；盲测零泄露；未入 `cache_objects` 裸盘文件永不被选 |
| 启动 adoption 与 legacy 重下 | v2/v3 旧档按 journal 对账分流（旧已 `.rejected` 留盘、正常 `.confirmed`、真无 journal `direct/legacy`、同 bytes 多旧路径 alias）原地幂等收编且选档/恢复/GC 归属准确；超 20/冲突/未知归属不丢失；无缓存 `legacy_unbound` v2/v3 合法重下后锁定 digest，后续不同 bytes 拒收 |
| 坏档重验与边界 | `cacheQueue` 内对 `expectedSha256` 实盘重开重 hash 真坏才清；若已健康或换绑则保旧槽、不自动走 fresh path |
| 未发布与崩溃恢复 | `rename` 前/后未提交、`.stored` 失败、confirm 前重启：未提交文件不可选且孤儿 GC 安全回收，旧档无损；`.rejected` 后未 unlink 重启同样不可 fresh 选 |
| rejected-only 与保护 | 同内容双 lease 拒收不删共享文件；rejected-only 被 `pending_*`/reader 保护可读不可 fresh，退护后由 LRU/GC 清；20 组全受保护拒绝超容发布 |
| 高碰触并发竞态 | 并发 `select->new bytes/open`、`acquire->evict`、`release->republish`、`same digest GC race` 均不断读、TSan 无竞态；`swift test` + `pytest` 守卫全绿 0 警告 |
