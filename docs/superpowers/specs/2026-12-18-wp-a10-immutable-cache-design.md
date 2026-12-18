# WP-A10-ImmutableCache：不可变训练组缓存与持久发布清单设计规格

- **基准**：`main` `7e097f1e`（`feat/wp-a10-immutable-cache`）；**目标**：真实 SQLite 内容 SHA-256 身份 + `app.sqlite` 持久发布清单。保持零现金、iOS 17.6/Catalyst、0 警告、20 组容量、v2/v3 共存与盲测防剧透。不改训练组 SQLite schema、REST/OpenAPI 或 PG DDL；不拉入账本重构、条件单或云同步。保留 `.github/CODEOWNERS`（`@agateuu1234-bit`）与 M0.1 门禁。

## 1. 现网根因（`7e097f1e` 已核实）

1. **可变路径覆盖（`DefaultFileSystemCacheManager.swift`）**：`store` 按 `<id>__<filename>` / `generations/v<N>/<id>__v<N>__<filename>` 原地覆盖 bytes；`listAvailable`/`pickRandom` 靠目录扫描推断身份，无法隔离未发布文件。
2. **落盘与记账割裂（`DownloadAcceptanceRunner.swift`）**：`storeAndRecordStored` 用内存 `cacheOwnershipLock` 串行 `cache.store` 与 `journal.upsert(.stored)`，崩溃或 `.stored` 失败留盘孤儿；`deleteCachedFileIfUnowned` 按 `(trainingSetId, sqliteLocalPath)` 删档存在路径别名风险。
3. **选读分离（`TrainingSessionCoordinator.swift` / `+Replay` / `+Review` / `+Epochs`）**：各入口先选路径再 `openReader` -> `DefaultTrainingSetDBFactory.openAndVerify`，选择与打开间无原子重验与 reader 保护。
4. **可变路径清槽（`PendingSlotCleaner.swift`）**：按 `(filename, schemaVersion)` 清槽后按可变路径 `cache.delete(file)`，未绑定诊断时内容摘要。
5. **旁路直存与预检脱节（`AppContainer+DebugSeed.swift`、`AppRouter.swift:356,437`）**：`seedDebugFixtures` 绕过 journal；`AppRouter` 单删/全清在锁外预检保护状态后再调 `cache.delete(file)`。

## 2. 核心架构：物理对象、逻辑绑定与单一串行边界

### 2.1 三张关系模型（`app.sqlite` Migration `0013_v1.25_immutable_cache_manifest`）
保持 `v1_4_baselineDDL` 与 `ios/sql/app_schema_v1.sql` 冻结基线不变，新增 additive migration `0013`（`PRAGMA user_version = 11`）：

1. **`cache_objects`（物理内容对象，不存归属来源）**
   - `content_sha256 TEXT PRIMARY KEY CHECK(length(content_sha256) = 64)`（**已校验 SQLite 字节**流式 `CryptoKit.SHA256`；不用 `.zip` CRC32）
   - `storage_rel_path TEXT NOT NULL UNIQUE`（新写 `objects/<sha256>.sqlite`；原地收编旧档保留原相对路径）
   - `schema_version INTEGER NOT NULL CHECK(schema_version >= 2)`、`byte_size INTEGER NOT NULL CHECK(byte_size > 0)`
   - `stock_code TEXT NOT NULL`、`stock_name TEXT NOT NULL`、`start_datetime INTEGER NOT NULL`、`end_datetime INTEGER NOT NULL`
   - `last_accessed_at_ns INTEGER NOT NULL`、`created_at INTEGER NOT NULL`（纳秒时间精度 + `content_sha256` 作确定性 LRU tie-break；不用多余序号）

2. **`cache_bindings`（逻辑绑定、可用状态与持久记忆）**
   - `PRIMARY KEY (logical_filename, schema_version)`（`.sqlite` 规范名，v2/v3 分离）
   - `bound_sha256 TEXT`（仅观测并验证通过的真实可读 bytes 写入；未知历史或冲突时为 `NULL`）、`training_set_id INTEGER`
   - `binding_state TEXT NOT NULL CHECK(binding_state IN ('bound', 'legacy_unbound', 'conflicted'))`
   - `is_installed INTEGER NOT NULL DEFAULT 0 CHECK(is_installed IN (0, 1))`（当前是否已安装参与可用列表/LRU/fresh 候选；用户单删/全清/LRU 淘汰置 `0` 但保留 `bound_sha256` 作历史重下校对，仅再次合法发布才重设为 `1`）
   - `has_local_owner INTEGER NOT NULL DEFAULT 0 CHECK(has_local_owner IN (0, 1))`（1=独立 `direct`/已证实无 journal 的 `legacy` 本地持有；后续 `download` 发布不覆盖）
   - **去硬上限**：无 `512` 行上限；保留所有被 `cache_objects`、`training_records`、`pending_training`、`pending_replay` 或存活 journal 引用的绑定，仅 GC/reset 清理无引用孤立行。

3. **`download_acceptance_journal`（增列，P2 状态机与扫描集不变）**
   - `ALTER TABLE` 追加 `content_sha256 TEXT`、`logical_filename TEXT`、`schema_version INTEGER`。
   - 保持 `P2JournalState`（`v2`）8 态、`retryPendingConfirmations` 扫描集（`.stored` + `.confirmPending`）及 8-hex CRC32 `content_hash` 不变量。

> 同 `content_sha256` 可被多个 `(logical_filename, schema_version)` 别名及多份 lease 共享；磁盘仅存 1 份物理文件，可用性与归属按逻辑绑定独立记账。

### 2.2 单一局部缓存串行边界（`DefaultFileSystemCacheManager.queue`）
以 `DefaultFileSystemCacheManager.queue` 为**唯一** app 内缓存协调边界（`InMemoryCacheManager` 用 `NSLock` 镜像）：
- **严格锁序**：仅 `cacheQueue -> DefaultAppDB.dbQueue`；绝不 DB 回调 cache、绝不重入、绝不持锁跨 `await`/网络。
- **锁外准备**：下载、zip 校验/解压、临时库 `openAndVerify`/`verifyNonEmpty`、拷入 `.staging-<uuid>.sqlite` 并算 `contentSha256` 均在锁外；`api.confirmTrainingSet` 在锁外。
- **队列内原子操作**（全在 `cacheQueue.sync` 内，单次 DB 事务不分裂）：
  1. **发布（`store` / `publishDownload`，真实 `storage_rel_path` 优先）**：先按 `content_sha256` 查 `cache_objects`：
     - **已有 object 行（含原地旧路径）**：实盘核验 `existingRelPath` 存在、通过 `openAndVerify` 且 bytes SHA-256 一致后**直接复用原 `storage_rel_path`**，绝不建第二份副本或覆写原路径；若原路径外部缺失/损坏且 `activeReaderCounts[sha] > 0`，defer/fail-closed（不覆盖、不误删新内容）；若无保护与活跃 reader，可安全 retire 缺失/损坏 `cache_objects(sha)` 后再按 canonical `objects/<sha>.sqlite` 发布新验证内容。
     - **无 object 行**：若 `objects/<sha>.sqlite` 孤儿已存在，同队列验证 `openAndVerify` + SHA-256 一致后直接采用并事务发布（不符则仅在无归属时安全回收并换用 staging 原子 `rename`）；不存在则直接 `rename` 落位。
     - 随后的单写事务内完成冲突与 20 组容量判定、置目标 `cache_bindings`（`is_installed=1`、按来源设 `has_local_owner` 或 `.stored` journal），并计算可淘汰绑定；事务外、`cacheQueue` 内仅对最后一个归属已解除且 `activeReaderCounts[sha] == 0` 的物理文件 `unlink`。
  2. **选读一体获取（`acquirePublishedReader`）**：查询满足资格的已发布绑定 -> 实盘验证文件存在、`openAndVerify` 通过且字节 SHA-256 一致 -> `activeReaderCounts[sha] += 1` 与更新 `last_accessed_at_ns` -> 返回 `LeasedTrainingSetReader`。禁止从 `cache_objects` 以外裸目录选档。
  3. **释放与延迟清理**：`LeasedTrainingSetReader.close()` 关库后入 `cacheQueue` 减计数（`deinit` 用 `queue.async` 兜底防死锁）；归 0 且无 `cache_objects` 时立即 `unlink`（不删已重发布的新路径）。
  4. **用户删除/全清/LRU 与共享别名**：`AppRouter.deleteCachedSet` / `clearDeletableCachedSets` 均呼叫同一 `cacheQueue` 串行删除原语（keyed by `(logicalFilename, schemaVersion, expectedSha256)`，外层 snapshot 绝非授权）：
     - 队列内单写事务重核 `is_installed == 1`、`expectedSha256`、`pending_*`、`.stored`/`.confirmPending` 租约与 `activeReaderCounts > 0`，受保护返回 `.blockedByPending` 等结果且不删/不误标；
     - 允许删除时置目标绑定 `is_installed = 0, has_local_owner = 0`（保留 `bound_sha256`；旧 `.confirmed` journal 留史但不使已删别名凭他别名 object 自动重现）；
     - 仅当再无其它 `is_installed = 1` 绑定、无 `pending_*`/在途租约/活跃 reader 时才删 `cache_objects(S)` 并按 `exact path` `unlink`（失败留不可选物理 orphan 由启动 GC 回收）。`CacheDeleteOutcome`/`CacheClearOutcome` 删除计数按逻辑组，`freedBytes` 仅在实际 `unlink` 物理文件时计入（共享未释放计 `0`，不预估不双计）；全清逐项在队列内实核并汇报 blocked/errors，保持现有受保护提示。

### 2.3 Fresh Eligibility vs Retained Protected Bytes
- **Fresh 可选**：`B = (logical_filename, schema_version, bound_sha256 = S)` 须同时满足 `B.is_installed == 1`、`S` 在 `cache_objects`、且（`B.has_local_owner == 1` 或 存在绑定 `B` 与 `S` 且状态为 `.stored`/`.confirmPending`/`.confirmed` 的 `journal` 行）。
- **拒收撤回（409/404 -> `.rejected`）**：单写事务置该租约 `.rejected`。若 `S` 仍有其它 fresh 归属者则保持可用；若为 **rejected-only**：受 `pending_*`/活跃 reader 保护时保留 `cache_objects(S)` 供现有续局/活跃局读完（立即禁 fresh），退护后清；无保护则同事务移除归属与 `cache_objects(S)` 并 `unlink`。

## 3. 旧档收编、兼容性校验与 20 组收敛

1. **按 journal 溯源幂等收编**：`0013` 先将 `training_records`/`pending_*` 既有 `(filename, schemaVersion)` 记为 `'legacy_unbound'`（`bound_sha256=NULL`）。`AppContainer` 构造 `DefaultFileSystemCacheManager` 时（早于 `seedDebugFixtures`）在 `cacheQueue` 内扫描旧路径（`<id>__<filename>` 与 `generations/v<N>/<id>__v<N>__<filename>`），按真实可读字节（`openAndVerify` + 流式 SHA-256，不把 `journal.content_hash` CRC32 或路径当 SHA）与 `download_acceptance_journal` 精确（规范 `sqlite_local_path`、`training_set_id`、`schema_version`）对账分流：
   - **匹配 live 下载租约**（`.stored`/`.confirmPending`/`.confirmed`）：通过第 2 项兼容性校验后登记 `cache_objects(S)` 与 `'bound'`（`is_installed=1, has_local_owner=0`），并补齐匹配 journal 行的 `content_sha256`/`logical_filename`/`schema_version`。
   - **已知仅 `.rejected` 旧路径**：补齐 `.rejected` 行 `content_sha256`，**严禁**置 `has_local_owner=1` 且禁 fresh；仅被匹配 `pending_*`/活跃 reader 保护时留 `cache_objects(S)` 供续局，退护即清；pre-`.stored` 未发布孤儿不升级为 local owner，安全回收。
   - **确认无下载归属（真 `direct`/`debug`/合法无 journal 旧缓存）**：通过第 2 项兼容性校验后登记 `cache_objects(S)` 与 `'bound'`（`is_installed=1, has_local_owner=1`）；同 bytes 多旧路径 alias 各自保留独立绑定、共享同一 `cache_objects(S)`。
   - **未知/模糊归属与冲突**：fail-safe 不虚构 lease 或 `has_local_owner=1`，保留原数据与可恢复旧档；同逻辑键多不同 bytes/ID 旧档置 `'conflicted'` 并留盘；损坏旧档留盘不入 `cache_objects`。重启幂等。
2. **统一全引用兼容性守卫（Adoption 与 `legacy_unbound` 重下共用）**：任何 `'legacy_unbound'` 绑定晋升为 `'bound'` 前，须用同一可读文件（`loadMeta()` + `loadAllCandles()` -> `maxTick`）校验**全部**指向该 `(filename, schemaVersion)` 的既有记录与待续槽：
   - **匹配 `TrainingRecord`**：校验真实存在字段 `meta.stockCode == stockCode`、`meta.stockName == stockName`、`startYearMonth(meta.startDatetime) == (startYear, startMonth)`、`0 <= finalTick <= maxTick`（不强加无依据字段或误套盲测 UI 规则）。
   - **匹配 `PendingTraining`/`PendingReplay`**：
     - 基础约束：校验 `0 <= globalTickIndex <= maxTick`、`tradeOperations` ticks 落于 `0...maxTick`、`positionData` 可解码，且 `PendingReplay` 的 `upperPeriod`/`lowerPeriod` 非空。
     - **无 `TrainingRecord` 兜底的 `PendingTraining`-only 独立身份源**：严禁从候选 SQLite 自述 `meta` 或 `journal.training_set_id` 倒推期望。仅对满足后端真实生成契约（`backend/generate_training_sets.py:560-562` `fname = "{stock_code}_{start_datetime}"` + `.zip`/`.sqlite`，即去规范扩展名后按最右 `_` 拆出非空 `stockCode` 前缀含 `.SZ`/`.SH` 等与合法完整 Unix epoch 秒 `startDatetime`，拒绝 `YYYYMM` 等猜测）的规范旧名，提取独立期望并逐值校验 `meta.stockCode` 与 `meta.startDatetime`（不冒称历史 SHA，通过后锁定本次真实 digest）。不满足该生成契约的旧名（含历史 DEBUG 非规范命名）在无独立 record/catalog 证据时，adoption 必须保持 `'legacy_unbound'`、保留原槽与文件不清档，不凭候选自述认证续局。
     - **合法重下恢复与新局保护**：上述 `'legacy_unbound'` 槽位（含缺失旧档与非规范旧名待续档）可通过**已授权下载流程提供的独立可信 `LeaseResponse`/`TrainingSetMetaItem`（`filename`、`schemaVersion`、`stockCode`）**结合现有 CRC32/`openAndVerify`/`verifyNonEmpty` 与全引用约束验证后合法恢复，并晋升锁定该次真实 digest（不声称证明旧原始 bytes）；已知 `'bound'` digest 永远禁止不匹配替换。新开 v2/v3 局从已发布 `'bound'` 内容经 `acquirePublishedReader` 取得真实 reader lease 时即已可信固定，持仓 pending 引用受缓存保护不被回收或改绑，无需新增账本字段。
   - **不兼容处置**：若错 `stockCode`、错 `startDatetime`、不够 `maxTick` 或历史引用彼此冲突，**保留旧数据、不 bind 为 `'bound'`、不清除槽位**，保持 `'legacy_unbound'` 或 `'conflicted'` 以达后续合法恢复（不因先误 bind 卡死正确文件），且**不命中 `PendingSlotCleaner.isCorruptTrainingSet`**。ref-less 旧缓存通过基础校验即可 bind。
3. **20 组容量与收敛**：`maxCachedSets = 20` 按用户可见 `is_installed == 1` 逻辑绑定计数（共享 bytes 去重使物理对象 `<= 20`）；超限仅驱逐未受保护最旧绑定，全受保护时拒绝超容发布。现盘超 20 组旧档收编时不静默丢失，随退护由 LRU 收敛至 `<= 20`；归档记录不永久 pin 文件。

## 4. 入口统一、坏档重验与 M0.1 同步

- **全入口统一**：Normal fresh、`replay`、`review`、`resumePending`、`pendingCheckpointStatus` 与 `CacheSetMetadataReader` 均走 `acquirePublishedReader`（仅 `'bound'` 条目可读；`'legacy_unbound'`/`'conflicted'` 保留槽位不删并返 `.trainingSet(.fileNotFound)` 走既有重下恢复）；保持 `HomeContent.anonymousResumeSubtitle` 与 `DisplayTextSanitizer` 防盲测泄露。
- **坏档清理守卫（`PendingSlotCleaner`）**：仅在 `isCorruptTrainingSet` 或字节 SHA 失配时带 `expectedSha256` 入 `cacheQueue.sync`；队列内不仅重验绑定与槽位匹配 `expectedSha256`，还**必须重新实际 `openAndVerify` + 流式 hash 当前磁盘文件**确认该份仍真坏后才清槽、退护并延迟 `unlink`；若重验发现已健康或换绑为其他 identity，保持旧槽并返回可恢复或可重试错误，**绝不自动回退走 fresh path**。
- **协议与 M0.1（保留 `@agateuu1234-bit` CODEOWNERS，不改规则）**：
  - `TrainingSetFile` 兼容追加 `contentSha256: String? = nil`；`AcceptanceJournalRow` 兼容追加 `contentSha256`/`logicalFilename`/`schemaVersion`（均非 Codable）；新增 `CacheManifestDAO`/`CachePublicationPort`（`KlineTrainerContracts` 定义，`DefaultAppDB` 单队列实现）。保留 `DownloadAcceptanceRunner.openAndVerifyForLease` 与 `SUPPORTED_TRAINING_SET_SCHEMA_VERSIONS` 引用以满足 `backend/tests/test_frozen_contract_texts.py` 守卫。
  - **M0.1 A 类 bump**：`CONTRACT_VERSION` `"1.24"` -> `"1.25"`（`Models.swift`、`backend/qmt_pilot_db.py`、`m01-schema-versioning-contract.md`、`kline_trainer_modules_v1.4.md`）；`app.sqlite GRDB migration` -> `0013_v1.25_immutable_cache_manifest`（`PRAGMA user_version = 11`）；PG（`0011_sync_state_stream`）、训练组 SQLite（`3`）、`M0.3`（`1.6`）、`P2 journal states`（`v2`）不变；同步 `M01MatrixSyncGuardTests.swift`、`GoldenWavePersistenceRoundtripTests.swift`、`PolylinePersistenceRoundtripTests.swift`、`ModelsTests.swift`、`RenderStateBuilderTests.swift`、`CycleFibTimeRulerIntegrationTests.swift` 与 `test_frozen_contract_texts.py`（及引用 `"1.24"` 的后端契约断言）。

## 5. 可验证短矩阵

| 维度 | 核心场景与客观判据 |
|---|---|
| 正统入口 | Normal/Replay/Review/Resume 与设置检视走 `acquirePublishedReader`；盲测零泄露；未发布裸盘文件永不被选 |
| SHA 复用与 orphan | 已收编 legacy 同 SHA 重发布复用原 `storage_rel_path`（单份物理文件）、`objects/<sha>.sqlite` 同路径孤儿安全采用/清理、重启幂等 |
| 用户清理与共享 alias | 真单删、全清、共享 digest（`freedBytes == 0` 且他别名仍可用、已删别名不凭 `.confirmed` 幽灵重现）、20 组全受保护拒超容、`active/pending` 竞态与 `unlink` 崩溃重启 GC 均准确 |
| Adoption 溯源与兼容 | 旧 `.rejected` 留盘/正常 `.confirmed`/真 `direct/legacy`/同 bytes 多旧路径 alias 归属准确；规范 `PendingTraining`-only（含 `.SZ` 等后缀，无 `TrainingRecord`）遇错 `stockCode` 或错 `startDatetime` 且 `maxTick` 充足时拒 bind 且不删槽、正确文件可合法收编/重下锁定 digest；非规范旧名 `PendingTraining`-only 不按候选 `meta` 认证、可经可信 lease `TrainingSetMetaItem` 重下恢复；错 `TrainingRecord` `stockCode`/不够 `maxTick` 不 bind/不清槽；已知 digest 不匹配永拒；ref-less 健康 v2/v3 正常收编 |
| 坏档重验与高碰触并发 | `cacheQueue` 内实盘重开重 hash 真坏才清，已健康或换绑保旧槽且不走 fresh path；并发 `select->new bytes/open`、`acquire->evict`、`release->republish`、`same digest GC race` 无 TSan 竞态；`swift test` + `pytest` 守卫全绿 0 警告 |
