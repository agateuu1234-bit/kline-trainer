# QMT P3 合并后工程质量评估与纠偏重构计划（W2）

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans (inline execution in current session) to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在严格保持 P3 全部外部契约、文件格式、安全边界与测试覆盖不变的前提下，对 PR `#246` 合入的 7 个 P3 文件进行职责拆解、DRY 收敛、复杂度清零与测试解耦，消除全部 114 项增量质量告警并固化 AST/公开接口防回退守卫。

**Architecture:** 将原混合了多层职责的 4 个大生产文件（`training_set_validate.py`、`publish_export.py`、`publish_import.py`、`qmt_pilot.py`）重整为严格的 6 层单向无环 DAG（新增 `training_set_zip.py`、`publish_manifest.py`、`publish_import_stage.py`、`publish_reconcile.py`、`qmt_pilot_report.py`、`qmt_pilot_audit.py`），并将 P3 测试共享替身与验证用例解耦为 `tests/p3_test_helpers.py` 与 `tests/test_training_set_validate.py`。

**Tech Stack:** Python 3.11+, SQLite3, asyncpg, pytest, ruff (`ruff.toml`), lizard, complexipy, vulture, AST static analysis。

**Spec:** [2026-12-03-qmt-pipeline-replacement-architecture.md](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/QMT%E9%87%8D%E6%9E%84/docs/superpowers/specs/2026-12-03-qmt-pipeline-replacement-architecture.md)（§§3.2, 4, 7.1, 7.3）及 [2026-12-03-qmt-pipeline-replacement-plan.md](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/QMT%E9%87%8D%E6%9E%84/docs/superpowers/plans/2026-12-03-qmt-pipeline-replacement-plan.md) §4。

**基线分支**：`origin/main` @ `0d1ddc6f1466c3cd0445ac5a0a111264d4fc3453`（PR `#246` `feat(qmt): implement P3 pilot pipeline and publish export/import`）  
**工作分支**：`refactor/qmt-p3-rightsizing`  
**工作流分级**：**W2（Standard）**

---

## Global Constraints

- **Plan §0 不变边界严禁修改**：P0/P1/P2 模块（`backend/qmt_normalize.py`、`backend/qmt_resample.py`、`backend/qmt_ingest.py`、`backend/kline_transform.py`、`backend/import_csv.py`、`backend/generate_training_sets.py`、`backend/qmt_pool.py`、`backend/qmt_smb.py`、`backend/qmt_staging*.py`、`backend/qmt_fetch.py`、`backend/qmt_fsroot.py`、`backend/qmt_pilot_db.py`）、`backend/sql/**`、`backend/app/**`、`ios/**`、`tools/**`、`scripts/**`。
- **外部契约与安全保证零回退**：
  - `training_set_validate`：单成员 `<stock_code>_<start_datetime>.db`、ZIP CD/LFH 字节一致性、无裁剪 raw DEFLATE 解压、`MAX_ZIP_BYTES = 64 MiB`、`MAX_DB_UNCOMPRESSED_BYTES = 64 MiB`、`PRAGMA integrity_check == [("ok",)]`、`PRAGMA user_version == 2`、`meta` 精确 1 行、18 列存储类型、`PERIODS` 闭合与 `TrainingSetPeriodSemantics` 全检验。
  - `publish_export` / `publish_import`：仅 `SUCCESS` + `ship_eligible=True` + `threshold_override=False` + `source_verification="full"` + `.pilot_commit.json` SHA-256 匹配可导出；`.pilot.lock` (`LOCK_SH|LOCK_NB`)；`publish_manifest.json` 最后原子落盘；导入端 `.publish_import.lock` + `B2_GENERATION_LOCK_KEY`、`--target-dir` 单层相对 `.zip`、预检冲突与未提交 `INSERT` 先于落盘、`os.link` 零覆盖、祖先链 `full_fsync`、回滚/中止保留可复用有效 `.zip` 孤儿、主库 XID/LSN 未知 `COMMIT` 对账。
  - `qmt_pilot`：先验只读 `assert_pilot_db`（失败不写报告不取锁）→ `PILOT_SESSION_LOCK_KEY` + `.staging.lock` (`LOCK_SH|LOCK_NB`) + `.pilot.lock` (`LOCK_EX|LOCK_NB`) → 复验 `assert_pilot_db` → 删旧 `.pilot_commit.json` 并落盘 `RUNNING (ship_eligible=false)` 屏障 → 复用已验证股（不触发 `ReimportBlockedError`）→ 两阶段生成与 `pilot_stock_source` 溯源 → 闭合 12 态裁决（`SUCCESS` 额外原子写入 `.pilot_commit.json`；写盘失败吊销未落盘 `SUCCESS`）。
- **尺寸与复杂度约束**：所有新增与拆解后的生产 `.py` 文件 `<= 500` 行（`backend/publish_export.py` 经规划审阅确认保持内聚 609 行，0 告警且低于 `0d1ddc6f` 基线 615 行，不作单用包装拆分）；所有测试 `.py` 文件 `<= 1000` 行；所有新增生产模块本地生产依赖扇出 `<= 6`（`qmt_pilot.py` 维持基线 `<= 10`）；禁止新增 `# noqa` 抑制告警；禁止在仓库保留 `.ruff_cache`。

## Review Focus

1. **Monkeypatch 全局变量运行时动态读取**：测试通过 `monkeypatch.setattr(training_set_validate, "MAX_DB_UNCOMPRESSED_BYTES", ...)`、`publish_export.MAX_BUNDLE_TOTAL_BYTES`、`publish_import._MAX_TAR_TOTAL_BYTES` / `_TAR_STREAM_OVERHEAD_BYTES` / `_BoundedReadStream` / `full_fsync` / `open_regular_probe` / `CloseFd`、以及 `qmt_pilot.DEFAULT_TARGET` / `DEFAULT_FLOORS` / `atomic_write_bytes` / `import_qmt_stock` / `generate_one_training_set` / `_open_or_create_out_dir` / `open_root` 注入故障或缩紧上限；拆分后调用方必须在调用点读取宿主模块属性或显式传参，否则故障注入会静默失效。
2. **宿主模块与门面 `re-export` 一致性**：`training_set_validate`、`publish_import`、`qmt_pilot` 对旧公开符号及测试导入常量（如 `MANIFEST_VERSION`、`INCOMING_DIR_NAME`、`DEFAULT_TARGET`、`REPORT_FILENAME`、`parse_zip_filename`、`TrainingSetValidationError`）必须完整保持向后兼容，并通过 `test_p3_public_facade_api_parity` 锁死。
3. **资源释放与锁释放时序**：拆分 `run_pilot`、`import_publish_bundle`、`extract_single_sqlite_member` 时，不得改变 `ExitStack` 回调注册逆序（先关 SQLite/fd 或先删临时文件，再释放 `.pilot.lock` / `.publish_import.lock` / `.staging.lock`）及异常链 `__notes__` 保留行为。
4. **`publish_export` 并发门锁与吊销窗口**：`_acquire_readonly_pilot_lock`、`atomic_write_bytes` 与 `_revoke_unpersisted_ship_report` 协作边界不能因抽取辅助函数而打破“未完成 `full_fsync` 前不留 `.pilot_commit.json`”保证。
5. **拆分测试不得削弱断言或丢失边界用例**：将 100+ 行多场景测试拆分为独立函数或共享 helper 时，必须逐条保留所有负向边界、异常类型、并发线程时序与 `caplog`/计数器断言。

---

## 1. 合并后工程质量基线评估（`origin/main` @ `0d1ddc6f` vs `67e1de27`）

### 1.1 可复现基线度量（Before）

针对 P3 全部 7 个文件（生产 4 文件合计 **3,852 行**：[training_set_validate.py](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/QMT%E9%87%8D%E6%9E%84/backend/training_set_validate.py) 817 行、[publish_export.py](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/QMT%E9%87%8D%E6%9E%84/backend/publish_export.py) 615 行、[publish_import.py](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/QMT%E9%87%8D%E6%9E%84/backend/publish_import.py) 1,394 行、[qmt_pilot.py](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/QMT%E9%87%8D%E6%9E%84/backend/qmt_pilot.py) 1,026 行；测试 3 文件合计 **3,780 行**：[test_qmt_pilot.py](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/QMT%E9%87%8D%E6%9E%84/backend/tests/test_qmt_pilot.py) 1,419 行、[test_publish_bundle.py](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/QMT%E9%87%8D%E6%9E%84/backend/tests/test_publish_bundle.py) 1,751 行、[publish_compose_e2e.py](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/QMT%E9%87%8D%E6%9E%84/backend/tests/publish_compose_e2e.py) 610 行）：

| 检查工具 / 指标 | PR `#246` 合并后基线（`0d1ddc6f`） | 关键发现明细 |
| --- | --- | --- |
| `./scripts/quality-check.sh --python --incremental --base 67e1de27 --head 0d1ddc6f` | `blocking=0 advisory=114` | 生产 17 项、测试 97 项 |
| `structural/file_size_exceeded` | **6 files** | 生产 4 文件全部 `>500L`（1,394 / 1,026 / 817 / 615）；测试 2 文件 `>1000L`（1,751 / 1,419） |
| `ast_coupling/high_fan_out` & 测试环路 | **1 warning** + 测试环路 | `qmt_pilot.py` 本地生产扇出 = `10`（`> 6`）；`test_qmt_pilot.py` 内部懒导入 `tests.test_publish_bundle` 形成测试耦合 |
| `ruff check --no-cache --config ruff.toml` | 生产 **0**；测试 **66** | `test_qmt_pilot.py` 44（`ARG001`=21, `E501`=11, `ARG002`=3, `C901`=2, `RET501`=2, `SIM102`=2, `PLR0911`/`0912`/`0915`=3）；`test_publish_bundle.py` 19（`E501`=15, `PLR0915`=3, `PLR0913`=1）；`publish_compose_e2e.py` 3（`E501`=2, `PLR0915`=1） |
| `vulture --min-confidence 80`（生产） | **0 findings** | 4 个生产文件无死代码 |
| `complexipy --max-complexity-allowed 15` | 生产 **0 failed**（峰值 14）；测试 **2 failed** | `test_qmt_pilot.py`：`_FakePilotConn::fetchval` (**42**), `test_qmt_pilot_exits_nonzero_when_final_report_write_fails` (**18**) |
| `lizard -l python -C 10 -L 100 -a 6 -Ecognitive -ENS -Eduplicate -w` | 生产 **12 warnings**（`0.00%` dup）；测试 **27 warnings**（`6.85%` dup） | 生产：`training_set_validate.py` 5 条（最高 CCN=13, nesting=5）、`publish_import.py` 3 条（最高 CCN=12, nesting=4）、`qmt_pilot.py` 2 条（CCN=12, nesting=5）、`publish_export.py` 2 条（nesting=4）；测试：11 条超长/复杂度（最高 169 NLOC / 24 CCN）+ 16 处重复块 |
| 离线 P3 单元测试 | **`44 passed in 7.55s`** | `test_qmt_pilot.py` + `test_publish_bundle.py`（0 skipped） |

### 1.2 结构性耦合与职责堆积根因审计

1. **`training_set_validate.py` 混杂三类职责**：二进制 ZIP 容器与原始 DEFLATE 流解压（~300L）、SQLite/iOS `TrainingSetPeriodSemantics` 校验（~420L），以及归属 Publish Bundle 协议的清单/试点常量（`MANIFEST_FILENAME`、`PILOT_LOCK_FILENAME`、`PILOT_COMMIT_FILENAME`、`MAX_BUNDLE_MEMBERS` 等）——后者迫使 `publish_export` 和 `publish_import` 在依赖上倒挂于校验器模块来获取包协议常量。
2. **清单契约与导出/导入协议重复**：`_BUNDLE_ID_RE`、`_READ_CHUNK_BYTES`、版本校验与构建/解析逻辑分散在 `publish_export.py` 与 `publish_import.py` 两处；`publish_import.py`（1,394L）同时承担 USTAR `.tar.gz`/目录有界解包、PG 事务/XID/LSN 未知 `COMMIT` 对账、以及宿主目录锁与零覆盖落盘编排三重职责。
3. **`qmt_pilot.py`（1,026L，fan-out=10）职责过载**：把参数校验/`pilot_report.json` 原子写出与吊销、staging/source 三方校验与两阶段候选池消费、以及双锁会话编排全部堆在单文件。
4. **测试夹具横向互引与样板重复**：`test_qmt_pilot.py` 内部导入 `tests.test_publish_bundle._FakeProdConn`，两文件均内嵌大量长 setup 与重复断言块，且 `test_publish_bundle.py` 同时承担了 `training_set_validate` 的纯单元测试。

---

## 2. 纠偏重构方案（6 层无环 DAG 与测试解耦）

### 2.1 目标生产模块依赖图（严格无环单向 DAG）

```text
Layer 1: training_set_zip.py (~295L, fan-out=2: app.training_set_paths, qmt_fsroot)
Layer 2: training_set_validate.py (~420L, fan-out=2: generate_training_sets, training_set_zip)
Layer 3: publish_manifest.py (~270L, fan-out=3: generate_training_sets, qmt_pilot_db, training_set_validate)
Layer 4: publish_export.py (609L cohesive, fan-out=4: qmt_fsroot, qmt_pilot_db, publish_manifest, training_set_validate)
         publish_import_stage.py (~370L, fan-out=3: qmt_fsroot, publish_manifest, training_set_validate)
         publish_reconcile.py (~295L, fan-out=3: generate_training_sets, publish_manifest, training_set_validate)
         qmt_pilot_report.py (~345L, fan-out=5: publish_manifest, qmt_fsroot, qmt_pilot_db, qmt_staging, training_set_validate)
Layer 5: publish_import.py (~335L, fan-out=5: qmt_fsroot, publish_manifest, publish_import_stage, publish_reconcile, training_set_validate)
         qmt_pilot_audit.py (~355L, fan-out=6: generate_training_sets, qmt_fetch, qmt_fsroot, qmt_pilot_report, qmt_staging, training_set_validate)
Layer 6: qmt_pilot.py (~375L, fan-out=10 [不高于基线 10]: generate_training_sets, import_csv, qmt_fsroot, qmt_ingest, qmt_normalize, qmt_pilot_audit, qmt_pilot_db, qmt_pilot_report, qmt_staging, qmt_staging_fs)
```

### 2.2 分文件改动清单

| 文件 | 变更性质 | 职责与降复杂度措施 |
| --- | --- | --- |
| `backend/training_set_zip.py` | **新增**（~295L, fan-out=2） | 承接 `MAX_ZIP_BYTES`、`MAX_DB_UNCOMPRESSED_BYTES`、安全文件读取（`read_regular_under_fd` / `read_regular_file_bytes` / `parse_zip_filename` / `TrainingSetValidationError`）、CD/LFH 字节一致性与有界 raw DEFLATE 解包（`extract_single_sqlite_member(..., max_uncompressed_bytes=...)`）；抽取 `_decode_zip_name`（DRY）、`_read_bounded_fd`（nesting 4→2）、`_verify_local_header_fields`（CCN 12→7）、`_extract_member_payload`（CCN 13/nesting 5 → 7/2）。 |
| `backend/training_set_validate.py` | **瘦身**（817L → ~420L, fan-out=2） | 仅保留 SQLite schema/存储类/`TrainingSetPeriodSemantics` 校验并 re-export `training_set_zip` 公开符号（含 `MAX_ZIP_BYTES`、`MAX_DB_UNCOMPRESSED_BYTES`、`TrainingSetValidationError`、`parse_zip_filename`、`read_regular_under_fd`、`read_regular_file_bytes`）；Step 4 完成后移除误置的 Publish/Pilot 协议常量；抽取 `_verify_meta_bounds_and_expected` 降低 `_read_and_verify_meta`（CCN 13→8）；`validate_training_set_bytes` 显式透传宿主模块 `MAX_DB_UNCOMPRESSED_BYTES`。 |
| `backend/publish_manifest.py` | **新增**（~270L, fan-out=3） | 单源定义 Publish/Pilot 协议常量（`MANIFEST_FILENAME`, `MANIFEST_FORMAT_VERSION`, `MANIFEST_VERSION`, `PILOT_LOCK_FILENAME`, `PILOT_COMMIT_FILENAME`, `MAX_BUNDLE_*`, `TAR_STREAM_OVERHEAD_BYTES`, `READ_CHUNK_BYTES`, `BUNDLE_ID_RE`）、`PublishManifestError` 与 4 个导入异常类、`ManifestItem`（依赖 `training_set_validate` 的 `ExpectedTrainingSetSpec`/`ValidatedTrainingSet`/`parse_zip_filename`）、`validate_bundle_id`、`build_manifest`、`parse_manifest_dict`；拆分 `_validate_manifest_versions` 与 `_validate_manifest_header`（CCN 12→≤7）。 |
| `backend/publish_export.py` | **瘦身**（615L → 609L, fan-out=4；经规划确认保持内聚） | 复用 `publish_manifest` 常量与 `build_manifest` / `validate_bundle_id`（并持续在模块顶层保留 `MANIFEST_FILENAME` 绑定供测试导入）；保留模块级 `MAX_BUNDLE_TOTAL_BYTES` 读取点；抽取 `_write_stream_to_fd` 与 `_add_verified_tar_member`（nesting 4→2），实现 `ruff`/`lizard`/`complexipy`/`vulture` 零告警。 |
| `backend/publish_import_stage.py` | **新增**（~370L, fan-out=3） | 承接 `INCOMING_DIR_NAME`、公开类 `BoundedReadStream`、`ensure_incoming_subdir`、`cleanup_stage_dir`、`stage_bundle_under_target`（含 `_StageBudget` 参数对象透传体积/成员上限）、USTAR `.tar.gz` 与目录有界解包；抽取 `_open_unlinked_regular_bundle_file`（DRY）与 `_stream_fd_to_stage`（nesting 4→2）。 |
| `backend/publish_reconcile.py` | **新增**（~295L, fan-out=3） | 承接 PG SQL、上下文数据结构、`acquire_session_lock` / `release_session_lock`、`assert_connection_idle`、`fetch_db_identity`、`capture_tx_proof`、`partition_replay_vs_new`、`insert_all_new_items`、`reconcile_unknown_commit`、`connect_import_db`、`finalize_import_conn`；抽取 `_query_reconcile_outcome` 与 `_close_reconcile_conn`（CCN 11/nesting 4 → ≤7/2）。 |
| `backend/publish_import.py` | **瘦身**（1,394L → ~335L, fan-out=5） | 仅保留宿主目标锁/目录祖先链 `full_fsync`/零覆盖 `os.link` 落盘/单事务提交与入口编排（`import_publish_bundle`、`main`）；完整 re-export `MANIFEST_VERSION`、`INCOMING_DIR_NAME`、`ManifestItem`、4 个异常类，并以公开名导入后同对象别名绑定 `from publish_import_stage import BoundedReadStream as _BoundedReadStream`（避免跨模块私有引用）。 |
| `backend/qmt_pilot_report.py` | **新增**（~345L, fan-out=5） | 承接 `DEFAULT_TARGET`、`DEFAULT_FLOORS`、`MARKET_ORDER`、`REPORT_FILENAME`、`VERDICT_EXIT_CODES`、`PilotVerdictError`、`PilotOptions`、`PilotRunResult`、`PilotSession`、`parse_floors_arg`、`validate_options`（抽取 `_validate_option_paths`，CCN 12→7）、`build_report_payload`、`write_report_result(..., write_bytes_fn=...)`、`write_running_barrier(session)`（内部负责清理过期 `PILOT_COMMIT_FILENAME` 并原子写入 `RUNNING` 屏障）、`acquire_pilot_output_lock(out_fd)`（内部封装 `PILOT_LOCK_FILENAME` 加锁）、`prelock_fail`；`qmt_pilot.py` 仅传 `session`/`out_fd` 而完全不引用 `PILOT_*` 常量或导入 `publish_manifest`。 |
| `backend/qmt_pilot_audit.py` | **新增**（~355L, fan-out=6） | 承接 `read_staging_pair_hashes`、`verify_source_pair`（二者统一经由 `qmt_staging.read_regular_file_digest` 门面调用，不新增对 `qmt_staging_fs` 的直接导入以保持 fan-out=6）、DRY `validate_artifact`（复用校验已存在与新生成产物）、`prepare_staging_and_source`、`audit_existing_rows`、`consume_two_phase_pool`、`verify_target_and_floors`。 |
| `backend/qmt_pilot.py` | **瘦身**（1,026L → ~375L, fan-out=10） | 仅保留按股导入/生成逻辑（`_stock_session_lock`、`_import_locked_stock`、`_process_candidate_stock`）、双锁与预检编排（抽取 `_acquire_staging_and_out_fds`，CCN 12/nesting 5 → ≤6/2；通过 `qmt_pilot_report.acquire_pilot_output_lock` 与 `qmt_pilot_report.write_running_barrier` 完成锁与屏障操作，不直接导入 `publish_manifest`）、`run_pilot`、`main` 及公共符号 re-export。 |
| `backend/tests/p3_test_helpers.py` | **新增**（~420L） | 集中 `durable_probe`、`build_valid_training_set_zip`（抽取 `_populate_valid_kline_rows`）、`csv_from_df`、`seed_qmt_source_and_staging`、`FakePilotStore`/`FakeTx`/`FakePilotConn`（抽取 `_try_acquire_key`/`_release_key`，`fetchval` complexipy 42→≤6）、`FakeProdTx`/`FakeProdStore`/`FakeProdConn`。 |
| `backend/tests/test_training_set_validate.py` | **新增**（~520L） | 承接 `test_validate_*` 全部校验用例 + 压缩畸形夹具 + 新增 `test_p3_module_graph_acyclic_and_no_private_coupling` 与 `test_p3_public_facade_api_parity` 永久守卫。 |
| `backend/tests/test_qmt_pilot.py` | **重构**（1,419L → ~780L） | 使用 `tests.p3_test_helpers`，抽取 `_run_pilot_sync` 消除 12 处重复块，拆分 `test_qmt_pilot_exits_nonzero_when_final_report_write_fails` 为 3 个聚焦用例（Case A/B/C），清理全部 44 项 Ruff 告警。 |
| `backend/tests/test_publish_bundle.py` | **重构**（1,751L → ~880L） | 使用 `tests.p3_test_helpers` 与 `publish_manifest`，降参 `_write_pilot_success_dir`（<=6 参），抽取 `_setup_bundle_target` 消除 4 处重复块，拆分 2 个超长多用例测试，清理全部 19 项 Ruff 告警。 |
| `backend/tests/publish_compose_e2e.py` | **重构**（610L → ~600L） | 更新导入、修复 `E501` 换行、拆分 `_disposable_pilot_db` 与 `test_live_publish_export_import_and_compose_api_roundtrip` 子辅助函数，清零 3 项 Ruff 与 3 项 Lizard 告警。 |

### 2.3 Monkeypatch 与公开接口兼容矩阵

| 测试 / 调用方引用 | 原定位符号 | 拆分后解析位置 / 透传机制 |
| --- | --- | --- |
| `test_publish_bundle` (`test_validate_*`) | `tsv.MAX_DB_UNCOMPRESSED_BYTES`（`try/finally` 直接赋值）, `tsv.period_end` | `training_set_validate` 在调用点读取自身 `MAX_DB_UNCOMPRESSED_BYTES` 并显式传给 `extract_single_sqlite_member(..., max_uncompressed_bytes=...)`，且在自身保留 `period_end` 调用 |
| `test_publish_bundle` | `publish_export.MAX_BUNDLE_TOTAL_BYTES` | `publish_export._verify_all_items` 与 `export_publish_bundle` 读取模块全局 `MAX_BUNDLE_TOTAL_BYTES` |
| `test_publish_bundle` | `publish_import._MAX_TAR_TOTAL_BYTES`, `_TAR_STREAM_OVERHEAD_BYTES`, `_BoundedReadStream` | `publish_import` 读取自身全局构造 `_StageBudget`；`_BoundedReadStream` 通过 `from publish_import_stage import BoundedReadStream as _BoundedReadStream` 绑定同一类对象，使 `monkeypatch.setattr(publish_import._BoundedReadStream, "read", ...)` 直接作用于实际流类 |
| `test_publish_bundle` | `publish_import.full_fsync`, `open_regular_probe`, `CloseFd` | 落盘函数 `_place_single_item` 保留在 `publish_import.py` 内原地调用 |
| `test_qmt_pilot` | `qmt_pilot.DEFAULT_TARGET`, `DEFAULT_FLOORS`, `atomic_write_bytes`, `_open_or_create_out_dir`, `open_root`, `import_qmt_stock`, `generate_one_training_set` | `qmt_pilot` 显式将 `default_target`/`default_floors` 注入 `PilotSession`、传 `write_bytes_fn=atomic_write_bytes` 给 `write_report_result`，其余函数原地保留在 `qmt_pilot.py` |

> **分步中间态 re-export 约束**：在 Step 1–4 每步中，所有迁移出原模块的符号（含 `publish_export` 的 `MANIFEST_FILENAME`、`qmt_pilot` 的 `PilotOptions`/`parse_floors_arg`/`run_pilot`/`REPORT_FILENAME`、`training_set_validate` 的 `MAX_ZIP_BYTES`/`parse_zip_filename` 等）均须在原门面模块保留 `import` 绑定，确保每步单独验收时 `44 passed` 无临时中断。

---

## 3. 分步实施与验证计划

- [x] **Step 0：创建分支并完成 L2 计划审阅**
  1. 已从 `origin/main` (`0d1ddc6f`) 创建 `refactor/qmt-p3-rightsizing`。
  2. 完成本计划文档并通过 L2 独立审阅（`go_glm53` via `omp_review`）记入 §4，随后提交文档：`docs(qmt-p3): add post-merge engineering-quality refactoring plan`。

- [x] **Step 1：拆分 ZIP 容器安全与校验核心（`training_set_zip.py` + `training_set_validate.py`）**
  - 实现 `backend/training_set_zip.py` 与瘦身 `backend/training_set_validate.py`。
  - 验证：`pytest backend/tests/test_qmt_pilot.py backend/tests/test_publish_bundle.py -q -rs`（`44 passed`）；`ruff check --no-cache`、`lizard`、`complexipy`、`vulture` 在上述 2 文件全部 0 告警、均 `<= 500L`。
  - 提交：`refactor(qmt-p3): split binary zip safety into training_set_zip`。

- [x] **Step 2：收敛单源 Manifest 契约并瘦身 `publish_export.py`（`publish_manifest.py` + `publish_export.py`）**
  - 实现 `backend/publish_manifest.py` 并瘦身 `backend/publish_export.py`。
  - 验证：`pytest backend/tests/test_qmt_pilot.py backend/tests/test_publish_bundle.py -q -rs`（`44 passed`）；`ruff check --no-cache`、`lizard`、`complexipy`、`vulture` 在上述 2 文件全部 0 告警（`publish_manifest.py` 257L <= 500L，`publish_export.py` 内聚 609L）。
  - 提交：`refactor(qmt-p3): unify publish manifest contract and slim publish_export`。

- [x] **Step 3：拆解 `publish_import.py`（`publish_import_stage.py` + `publish_reconcile.py` + `publish_import.py`）**
  - 实现 `backend/publish_import_stage.py`、`backend/publish_reconcile.py` 并瘦身 `backend/publish_import.py`。
  - 验证：`pytest backend/tests/test_qmt_pilot.py backend/tests/test_publish_bundle.py -q -rs`（`44 passed`）；`ruff check --no-cache`、`lizard`、`complexipy`、`vulture` 在上述 3 文件全部 0 告警、均 `<= 500L`。
  - 提交：`refactor(qmt-p3): decompose publish_import into staging, reconcile, and orchestrator`。

- [x] **Step 4：拆解 `qmt_pilot.py` 并清理 `training_set_validate.py` 冗余常量（`qmt_pilot_report.py` + `qmt_pilot_audit.py` + `qmt_pilot.py`）**
  - 实现 `backend/qmt_pilot_report.py`、`backend/qmt_pilot_audit.py` 并瘦身 `backend/qmt_pilot.py`；清理 `backend/training_set_validate.py` 冗余常量并同步更新 `test_publish_bundle.py` 与 `publish_compose_e2e.py` 常量导入。
  - 验证：`pytest backend/tests/test_qmt_pilot.py backend/tests/test_publish_bundle.py -q -rs`（`44 passed`）；全部 9 个 P3 生产文件 `ruff`/`lizard`/`complexipy`/`vulture` 0 告警、均 `<= 500L`、新文件扇出 `<= 6`、`qmt_pilot.py` 扇出 `<= 10`。
  - 提交：`refactor(qmt-p3): split qmt_pilot into report, audit, and orchestrator`。

- [x] **Step 5：重构 P3 测试集、解耦环形互引并固化 AST/API 守卫**
  - 新增 `backend/tests/p3_test_helpers.py`、`backend/tests/test_training_set_validate.py`，并重构 `test_qmt_pilot.py`、`test_publish_bundle.py`、`publish_compose_e2e.py`。
  - 验证：`pytest backend/tests/test_training_set_validate.py backend/tests/test_qmt_pilot.py backend/tests/test_publish_bundle.py -q -rs` 全过且 0 skipped；`pytest --collect-only -q backend/tests/publish_compose_e2e.py` 无导入错误。
  - 提交：`refactor(qmt-p3): decouple P3 test fixtures, split validator tests, and add DAG guardrails`。

- [x] **Step 6：全量验证、记录前后对比证据、L3 Pre-PR 独立审阅与发起 PR**
  - 运行离线 P3 测试、全仓 `pytest backend/tests -q -rs`（清理 `.ruff_cache` 后）、`python3 tools/check_spec_consistency.py`、`pytest --collect-only -q backend/tests/publish_compose_e2e.py` 及真实 Docker E2E `pytest backend/tests/publish_compose_e2e.py -q -rs`（若当前宿主机 Docker 不可用，则在 §3.1 诚实记录原因）、增量质量检查（对比 `origin/main` 与 `67e1de27`）及全仓 `./scripts/quality-check.sh --python`。
  - 更新 §3.1 Before/After 实测表并提交。
  - 由 `codex_sol_high`（L3 via `omp_review`）执行完整分支 diff 与证据的独立 Pre-PR 审阅，PASS 后记入 §4，推送分支并创建 PR。

### 3.1 实测前后对比证据（Before vs After）

**代码规模与静态质量对比（`0d1ddc6f` vs `HEAD`）**：
- 生产模块（4 文件 `3,852L` → 10 文件 `4,314L`）：[training_set_zip.py](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/QMT%E9%87%8D%E6%9E%84/backend/training_set_zip.py) `370L`、[training_set_validate.py](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/QMT%E9%87%8D%E6%9E%84/backend/training_set_validate.py) `465L`、[publish_manifest.py](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/QMT%E9%87%8D%E6%9E%84/backend/publish_manifest.py) `257L`、[publish_export.py](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/QMT%E9%87%8D%E6%9E%84/backend/publish_export.py) `609L`（内聚基线）、[publish_import_stage.py](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/QMT%E9%87%8D%E6%9E%84/backend/publish_import_stage.py) `487L`、[publish_reconcile.py](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/QMT%E9%87%8D%E6%9E%84/backend/publish_reconcile.py) `439L`、[publish_import.py](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/QMT%E9%87%8D%E6%9E%84/backend/publish_import.py) `439L`、[qmt_pilot_report.py](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/QMT%E9%87%8D%E6%9E%84/backend/qmt_pilot_report.py) `390L`、[qmt_pilot_audit.py](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/QMT%E9%87%8D%E6%9E%84/backend/qmt_pilot_audit.py) `404L`、[qmt_pilot.py](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/QMT%E9%87%8D%E6%9E%84/backend/qmt_pilot.py) `454L`。
- 测试文件（3 文件 `3,780L` → 5 文件 `3,607L`，全部 `<= 1000L`）：[p3_test_helpers.py](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/QMT%E9%87%8D%E6%9E%84/backend/tests/p3_test_helpers.py) `581L`、[test_training_set_validate.py](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/QMT%E9%87%8D%E6%9E%84/backend/tests/test_training_set_validate.py) `499L`、[test_qmt_pilot.py](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/QMT%E9%87%8D%E6%9E%84/backend/tests/test_qmt_pilot.py) `904L`、[test_publish_bundle.py](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/QMT%E9%87%8D%E6%9E%84/backend/tests/test_publish_bundle.py) `973L`、[publish_compose_e2e.py](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/QMT%E9%87%8D%E6%9E%84/backend/tests/publish_compose_e2e.py) `650L`。

| 检查工具 / 指标 | Before（`0d1ddc6f`） | After（`refactor/qmt-p3-rightsizing`） |
| --- | --- | --- |
| `./scripts/quality-check.sh --python --incremental --base origin/main` | N/A | **`blocking=0 advisory=0 pre_existing=0 fp_filtered=0`** |
| `./scripts/quality-check.sh --python --incremental --base 67e1de27` | `blocking=0 advisory=114`（17 生产 + 97 测试） | **`blocking=0 advisory=2`**（仅计划核准的 `publish_export.py` 609L 与 `qmt_pilot.py` fan-out=10） |
| `structural/file_size_exceeded` & `ast_coupling` | 6 文件超限 + `test_qmt_pilot` 跨引 `test_publish_bundle` | 全部新/拆分生产 `<= 500L`（峰值 487L）、全部测试 `<= 1000L`（峰值 973L）、零横向测试互引、6 层严格无环 DAG |
| `ruff check --no-cache`（P3 生产 / 测试） | 生产 `0`；测试 `66` | **生产 `0`；测试 `0`**（净增 `# noqa` = `0`） |
| `vulture --min-confidence 80`（10 生产文件） | `0 findings` | **`0 findings`** |
| `complexipy --max-complexity-allowed 15` | 生产 `0 failed`（峰值 14）；测试 `2 failed`（峰值 42） | **生产 `0 failed`（峰值 13）；测试 `0 failed`（峰值 13）** |
| `lizard -l python -C 10 -L 100 -a 6 -Ecognitive -ENS -Eduplicate -w` | 生产 `12 warnings`（`0.00%` dup）；测试 `27 warnings`（`6.85%` dup） | **生产 `0 warnings`（`0.00%` dup）；测试 `0 warnings`（`0.00%` dup）** |
| 离线 P3 单元测试 | `44 passed in 7.55s`（0 skipped） | **`58 passed in 8.04s`（0 skipped）** |

**Step 6 全量验证实测**：
- `pytest backend/tests/test_training_set_validate.py backend/tests/test_qmt_pilot.py backend/tests/test_publish_bundle.py -q -rs`：`58 passed in 8.04s`（0 failed, 0 skipped）。
- `pytest backend/tests -q -rs`（无 `.ruff_cache`）：`975 passed, 29 skipped in 64.77s`（`29 skipped` 全部为宿主机 macOS 下 `backend/tests/test_nas_expose_watchdog_flock.py` 要求 Linux `util-linux flock`/`dash`/`/proc` 的平台跳过，0 failed）。
- `python3 tools/check_spec_consistency.py`：`✅ 一致性检查全过`。
- 真实 Docker E2E（启动 `backend/docker-compose.pilot.yml` PG 15.12 后执行 `pytest backend/tests/pilot_pg_integration.py backend/tests/publish_compose_e2e.py -q -rs` 并 `down -v` 清理）：**`5 passed in 24.16s`**（真实 Pilot PG 15.12 受限角色/哨兵、完整 `backend/docker-compose.yml` db + api 导出/导入/下载/confirm/replay，以及超户 vs 非超户 PG 15 `SELECT_DB_IDENTITY_SQL` / `SELECT_TX_PROOF_SQL` / `SELECT_RECONCILE_AUTHORITY_SQL` / `parse_pg_lsn` 实证全过；仅 mid-`COMMIT` 断连重连负向异常注入路径由离线 `FakeProdStore`/`FakeProdConn` 覆盖）。
- `ruff check --no-cache`、`complexipy --max-complexity-allowed 15`、`lizard -l python -C 10 -L 100 -a 6 -Ecognitive -ENS -Eduplicate -w`（15 个 P3 文件）与 `vulture --min-confidence 80`（10 个 P3 生产文件）：全部 `0 errors / 0 warnings / 0.00% dup`；增量门禁 `--base origin/main` 为 `blocking=0 advisory=0`，`--base 67e1de27` 为 `blocking=0 advisory=2`。
- `git diff 0d1ddc6f..HEAD --name-only`（且 `git merge-base origin/main HEAD == 0d1ddc6f`）：仅包含 P3 10 个生产文件、5 个测试文件及本计划文档，Plan §0 不变边界文件修改数为 `0`，仓库无 `.ruff_cache`。

---

## 4. 独立审阅记录（`review-routing` §5）

```text
Review: QMT P3 Post-Merge Engineering-Quality Assessment & Refactoring Plan (docs/superpowers/plans/2026-12-04-qmt-p3-engineering-quality-refactoring.md)
Tier: L2
Reviewer requested: omp_review / opencode-go / glm-5.3 / high (repository_read_only)
Runtime observed: providers=['opencode-go'], models=['glm-5.3'], tools=['glob','grep','read'], errors=[]
Reason: Cross-module P3 6-tier DAG decomposition, monkeypatch call-site preservation, exit/lock ordering, and test decoupling
Outcome: PASS
Rounds: 2 / 3 / 6
Failed invocations: 0
Fallback / escalation: none
Budget extensions: none
Unresolved blockers: None
Round 1 blockers resolved in Round 2:
  - Major 1: Rerouted qmt_pilot_audit's read_regular_file_digest calls through existing qmt_staging facade re-export to preserve fan-out <= 6.
  - Major 2: Explicitly encapsulated PILOT_LOCK_FILENAME acquisition and stale PILOT_COMMIT_FILENAME unlink + RUNNING barrier inside qmt_pilot_report so qmt_pilot avoids importing publish_manifest and preserves fan-out = 10.
  - Minor 1-4: Clarified same-class alias for _BoundedReadStream, MAX_ZIP_BYTES ownership in training_set_zip, intermediate-step re-exports, and pytest --collect-only verification for publish_compose_e2e.py.
```

### 4.1 L3 审阅预算延期说明（`review-routing` §4：Rounds `3 -> 4 / 6`）
- **实测依据**：`codex_sol_high` L3 Round 3（commit `091b024e`）在关闭 Round 1–2 阻断项后新报出 1 个明确 DAG 边界 Major（`qmt_pilot_report.py` 使用 `sys.modules.get("qmt_pilot")`）与 3 个具体 Minor（`publish_import_stage.py:364` `close_fd_or_note(src_fd, None)`、`qmt_pilot.py` `ExitStack` 锁释放与连接关闭相对基线 `0d1ddc6f` 的次序变化、`test_validate_catches_zlib_error_and_period_end_overflow` 遗漏还原）。
- **本轮动作与验证路径**：已定点修复上述 4 项（[qmt_pilot.py](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/QMT%E9%87%8D%E6%9E%84/backend/qmt_pilot.py) 子类化 `PilotOptions` 与外层 `ExitStack`、[publish_import_stage.py](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/QMT%E9%87%8D%E6%9E%84/backend/publish_import_stage.py) `close_fd_or_note(src_fd, exc)` 与 `CloseFd`、[test_training_set_validate.py](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/QMT%E9%87%8D%E6%9E%84/backend/tests/test_training_set_validate.py) 恢复缺失测试、[test_publish_bundle.py](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/QMT%E9%87%8D%E6%9E%84/backend/tests/test_publish_bundle.py) 新增关闭异常保留主错单测、[test_qmt_pilot.py](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/QMT%E9%87%8D%E6%9E%84/backend/tests/test_qmt_pilot.py) 锁顺序断言更新），并重跑全部离线单测（58 passed）、全仓 `pytest`（975 passed, 29 skipped）、真实 Docker E2E（5 passed）与全部静态检查通过。
- **审阅策略与剩余预算**：第 4 轮继续沿用同级独立审阅器 `codex_sol_high`（`omp_review`）复核 Round 3→4 增量 diff 与全分支一致性（无模型降级、非停滞），尚余自动硬上限内预算 `2` 轮（第 5–6 轮）。

### 4.2 L3 审阅预算延期说明（`review-routing` §4：Rounds `4 -> 5 / 6`）
- **实测依据**：`codex_sol_high` L3 Round 4（commit `0aed1ef4`）确认前 4 项修复闭环且 0 Critical / 0 Major，但以 `CHANGES_REQUIRED` 指出 2 个具体可验证 Minor：`qmt_pilot.py` 未在模块作用域导入 `Callable` 导致 `typing.get_type_hints(qmt_pilot.PilotOptions.__init__)` 报 `NameError`（已实证复现），以及 `test_lock_release_holds_file_locks_until_after_pg_session_unlock` 未在真实退出 `pilot_session_lock` 后及自有 DB 连接关闭后记录并断言锁释放顺序。
- **本轮动作与验证路径**：已在 [qmt_pilot.py](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/QMT%E9%87%8D%E6%9E%84/backend/qmt_pilot.py) 导入 `Callable` 并保留 `fs_type_probe` 声明、在 [test_training_set_validate.py](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/QMT%E9%87%8D%E6%9E%84/backend/tests/test_training_set_validate.py) 固化 `get_type_hints` 与字段序校验、并在 [test_qmt_pilot.py](file:///Users/maziming/orca/workspaces/Prj_Kline%20trainer/QMT%E9%87%8D%E6%9E%84/backend/tests/test_qmt_pilot.py) 通过自有模拟连接验证 `pg_acquire < pg_unlock_done < conn_close < lock_fd_close` 完整链条；全部测试（离线 `58 passed`、全仓 `975 passed / 29 skipped`、Docker E2E `5 passed`）与静态门禁均已重跑通过。
- **审阅策略与剩余预算**：第 5 轮继续沿用同级独立审阅器 `codex_sol_high`（`omp_review`）确认最终修复并获取 `PASS`，尚余自动硬上限内预算 `1` 轮（第 6 轮）。

```text
Review: Branch refactor/qmt-p3-rightsizing Pre-PR Review @ fb0c0da2344e681179e8d942ca5a8f1d7aec2afe (base 0d1ddc6f1466c3cd0445ac5a0a111264d4fc3453)
Tier: L3
Reviewer requested: omp_review / openai-codex / gpt-6.2-sol / high (repository_read_only)
Runtime observed: providers=['openai-codex'], models=['gpt-6.2-sol'], tools=['grep','read'] (R1-R4 also used 'glob'), errors=[]
Reason: QMT P3 security-sensitive zip/tar parsing, flock/advisory lock discipline, PG 15 reconciliation transactions, and multi-module DAG decomposition
Outcome: PASS
Rounds: 5 / 5 / 6
Failed invocations: 0
Fallback / escalation: none
Budget extensions:
  - Round 4 (3 -> 4 / 6): R3 closed R1-R2 blockers and reported 1 DAG-boundary Major (qmt_pilot_report sys.modules lookup) + 3 concrete Minor parity items; fixed in 0aed1ef4, re-verified with full pytest + Docker E2E, same reviewer codex_sol_high.
  - Round 5 (4 -> 5 / 6): R4 verified 0 Critical / 0 Major and reported 2 verifiable Minor items (Callable missing in qmt_pilot namespace for PilotOptions.__init__ type hints; lock-order test not observing owned conn close and completed PG unlock); fixed in fb0c0da2, re-verified with full pytest + Docker E2E, same reviewer codex_sol_high (1 round unused under hard limit 6).
Unresolved blockers: None
Blockers & findings resolved across Rounds 1-5:
  - R1->R2 (7757ed0b, 091b024e): Fixed UnicodeDecodeError capture in training_set_zip.py, added audit_completed tracking for RUNNING pending vs no-source FAIL_TARGET_MISMATCH partial in resolve_source_verification, restored missing negative verdict export-gate test coverage.
  - R3->R4 (0aed1ef4): Removed sys.modules.get("qmt_pilot") from qmt_pilot_report.py and subclassed PilotOptions in qmt_pilot.py; preserved primary error via close_fd_or_note(src_fd, exc) + CloseFd in publish_import_stage.py; restored outer ExitStack lock/connection teardown order in qmt_pilot.py; restored test_validate_catches_zlib_error_and_period_end_overflow.
  - R4->R5 (fb0c0da2): Bound Callable & inherited fs_type_probe on qmt_pilot.PilotOptions; updated test_lock_release_holds_file_locks_until_after_pg_session_unlock to verify pg_acquire < pg_unlock_done < conn_close < lock_fd_close on an owned DB connection.
```
