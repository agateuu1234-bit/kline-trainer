# QMT 4b 切片 S4b（运行编排与崩溃恢复）契约

**写于 2026-12-01。本文件是 S4b 实施的唯一契约（单副本设计）。**

---

## 0. 治理、优先级与范围边界

### 0.1 治理分级
- **Workflow Routing V1.0.0**：**W3 — Full**（涉及运行状态机、三档崩溃恢复与带 `unlink` 的破坏性恢复路径、O2-F1 耐久顺序屏障及多项 S4a §4 交接拍板）。必经：`brainstorming`（已完成决策对齐）→ 本单副本契约 + **独立 Spec Review** → `writing-plans` + **独立 Plan Review** → TDD 实施 + `verification-before-completion` → **独立 Pre-PR Review**。
- **Review Routing V1.7.1**：Spec Review 与 Pre-PR Review 定级 **L3**（符合 `transactional integrity or data consistency` 判据）；Plan Review 定级 **L2**（若暴露新风险按规则升级）。

### 0.2 与大 spec、S4a 契约及 R1 闭合的关系（优先级写死）
- **适用范围仅限 S4b**（运行编排与崩溃恢复）。
- **本文件与 `2026-07-27-qmt-plan4b-fetch-design.md` 冲突时，在 S4b 范围内以本文件为准。** 被覆盖或明确移交 S5 的语句在下方 **§5** 按字面量枚举并逐句列名；**不列名即不覆盖**，本文件不去修改大 spec 任何一句。
- **本文件承接并拍板 `2026-09-18-qmt-4b-s4a-contract.md` §4 的全部 S4b 交接项**（逐条对应见 **§4**）。其中对 S4a §2 D2/D7 的继承或收窄均在本文件明文登记（§5 一并列名）。
- **R1 已闭合（2026-10-01，#203）**：`2026-10-01-qmt-r1-committed-bytes-refund-design.md` 确立的 `RecoveryScope` 恢复提交规则（R2 精确退还被移除记录的 `bytes`、R4 恢复提交严禁夹带新增记录、R5 缺 `committed_bytes` 基准拒绝恢复）是 `backend/qmt_manifest.py` 的现行硬守卫，本文件严格遵循。

### 0.3 并行隔离禁区（非目标，严禁触碰）
- **不做 S5**（明确移交 S5，不在 S4b 实施）：
  - 七条源边界闸（`assert_readonly_fd` / `assert_no_path_overlap` / `resolve_mount_identity` 等 `mount` 解析与校验）及 `open_root` / `claim_dir` / `acquire_lock` CLI 入口（含 `qmt_fetch` 命令行）；
  - **补拉前置全量源 CSV 哈希复校**（大 spec §4.4 `:350-353`、`:386`、§5 `:1047`、§11 `:1217` 的 `source_file_vanished`）——与源边界闸、收尾全量源复校同属「源一致性校验」族，一并由 S5 承担；
  - **收尾全量源复校与 `source_verification`（`snapshot` / `full`）定级**（大 spec §4.4 `:355`、§4.5 `:461`、§5 `:1040` 及 §9-5f `:1169`）；
  - `committed_bytes` 进读侧 `REQUIRED_KEYS` 或 bump `manifest_version`。
- **不做 Plan 4c**：`qmt_pilot`、`import_qmt_stock`、`assemble_from_windows` 改造。
- **禁改路径与模块**：`ios/**`、`backend/rebuild_training_sets.py`、`backend/generate_training_sets.py`、`docs/runbooks/**`、`backend/qmt_fsroot.py`、`backend/qmt_manifest.py`、`backend/qmt_pool.py`、`backend/qmt_ingest.py`、`backend/qmt_normalize.py`。

---

## 1. 模块落位与对 `backend/qmt_fetch.py` 的最小外科扩展

### 1.1 模块拆分（已拍板：6-M1）
- 新增编排模块 **`backend/qmt_fetch_run.py`** 与对应测试文件 **`backend/tests/test_qmt_fetch_run.py`**，承载 S4b 全部启动校验、引导、复校、崩溃恢复、路径索引、续跑循环与结构化停机报告逻辑。
- **S4a 既有测试全绿与单处有意安全加固**：`backend/tests/test_qmt_fetch.py` 全套保持 100% 原样通过；本片对 `qmt_fetch.py` 仅在 §1.2 第 4 项对 `_cleanup_part` 遭遇已植入 `.part` 符号链接的行为作一处有意安全加固（仍绝不 `unlink` 符号链接，但改由静默返回为抛出 `PathEscapeError`，使回滚途中的 `.part` 符号链接不被吞没并经 `_settle_rollback` 向上汇报；已在 §5 显式登记）。

### 1.2 `backend/qmt_fetch.py` 允许的最小公开扩展（仅以下六项）
1. **导出 `.inflight.json` 形状、长度上限与预发布超限异常，并在写侧先量后写（§4-#7 + 大 spec §9-3r + R13-Major #2 & R14-Major #1/#2）**：
   ```python
   INFLIGHT_FIELDS = ("code", "universe_idx", "targets", "parts", "started_at")
   INFLIGHT_MAX_BYTES = 64 * 1024

   class InflightMarkerTooLargeError(ValueError):
       """序列化后的 .inflight.json 超过 INFLIGHT_MAX_BYTES（绝未发起写入）。"""
   ```
   - `build_inflight_marker` 的产出键集合必须与 `INFLIGHT_FIELDS` 一致；
   - `_write_inflight_marker(stg_fd, slot, rel_1m, rel_daily)` 先构造 `marker = build_inflight_marker(slot, rel_1m, rel_daily)`，调用与 `atomic_write_json` 完全同一套序列化器 **`encoded = qmt_fsroot.encode_json(marker)`**（`qmt_fsroot.py:884–905`）测量精确字节数：若 **`len(encoded) > INFLIGHT_MAX_BYTES`**，立即抛出 **`InflightMarkerTooLargeError`**（不调用 `atomic_write_json`，不碰磁盘）；校验通过后继续原样调用 **`atomic_write_json(stg_fd, INFLIGHT, marker, full_sync=True)`**，保证 `backend/tests/test_qmt_fetch.py:3181–3216` 对 `qmt_fetch.atomic_write_json` 的监听测试与 S4a D6 验收 2（`:220`）100% 保持原样通过；
   - 在 `copy_stock` 的写标记异常处理（`qmt_fetch.py:1324–1334`）中，`except InflightMarkerTooLargeError as exc:` **排在通用 `BaseException` 之前**：因为此时 `atomic_write_json` 根本未调用（已证明未发布标记），**无条件执行 `_settle_rollback(exc, _rollback_all(stg_fd, [rel + PART for rel in rels], list(written.values()), budget))` 并重抛**——即使此时 `os.stat(INFLIGHT)` 会报 `EIO`/`probe_error`，也必删 `.part` 并全额退还预算（同时完整保留 `.part` 清理遭遇符号链接升 `PathEscapeError` 或 `RollbackIncomplete` 的语义）。
   - `qmt_fetch_run.py` 直接导入 `INFLIGHT`、`PART`、`INFLIGHT_FIELDS`、`INFLIGHT_MAX_BYTES`、`InflightMarkerTooLargeError`，不另写副本。
2. **导出删标记原语 `remove_inflight_marker(stg_fd: int, *, full_sync: bool = False) -> None`**（已拍板：5A & Minor #1）：
   - 先执行 `os.unlink(INFLIGHT, dir_fd=stg_fd)`（容忍 `FileNotFoundError` 直接返回，不加 note；若 `unlink` 自身抛异常则原样重抛，**不附加** `"marker_deletion_durability=uncertain"`）；
   - `os.unlink` 成功后，根据 `full_sync` 调用 `qmt_fsroot.full_fsync(stg_fd)`（`full_sync=True`，专供崩溃恢复）或 `fsync_dir(stg_fd)`（`full_sync=False`，现有 `_remove_inflight_marker` 委托本函数保持不变）；若该**删后同步阶段**抛出 `OSError`，在原异常上调用 **`exc.add_note("marker_deletion_durability=uncertain")`** 后重抛，使 S4b 能严格区分「`unlink` 自身失败（不加耐久不确定 note）」与「`unlink` 已成但删后 `full_fsync` 失败（删除持久性不确定）」；
   - 若其内部撞 `PathEscapeError`，设置 `exc.escape_kind = "staging_path_escape"` 后原样重抛。
3. **导出单源三态在途标记探针 `probe_inflight_marker(stg_fd: int) -> tuple[Literal["present", "absent", "probe_error"], OSError | None]`**：
   - 使用 `os.stat(INFLIGHT, dir_fd=stg_fd, follow_symlinks=False)`：成功 → `("present", None)`；`FileNotFoundError` → `("absent", None)`；其余任意 `OSError` → `("probe_error", exc)`。
   - S4a 既有 `_inflight_marker_on_disk(stg_fd)` 改为单行委托 `return probe_inflight_marker(stg_fd)[0] != "absent"`（100% 保留 S4a 布尔语义与 `test_qmt_fetch.py` 行为）。
   - S4b 的 `qmt_fetch_run.py` 直接导入并调用 `probe_inflight_marker(stg_fd)` 服务于契约 D6 位置门（D-S4b-4 步骤 2）与 `_assert_recovery_boundary` 缺席断言（D-S4b-2），不在 S4b 复制第二份 `os.stat(INFLIGHT, ..., follow_symlinks=False)` 逻辑。
4. **保持 `PathEscapeError.relative_path` 完整根相对路径并附加 `escape_kind`**（修复整段源走查与基名截断缺口）：
   - **整个 `_open_source_leaf(src_fd, rel)` 函数**（同时包住 `parent_fd_under(src_fd, rel)` 与 `open_regular_probe(pfd, leaf, ...)`，`qmt_fetch.py:428-440`）在捕获 `PathEscapeError` 时：若因传入 `pfd, leaf` 导致 `exc.relative_path` 仅剩基名，**必须**恢复为完整根相对路径 **`exc.relative_path = rel`**（保留真实 `exc.component` 与 `exc.errno`），并设 `exc.escape_kind = "source_path_escape"` 后原样 `raise`（**不包装、不替换异常实例与类型**）；
   - **整个 `classify_target(stg_fd, rel, record)`**（同时包住 `parent_fd_under(stg_fd, rel)` 与 `open_regular_probe(pfd, leaf, ...)`，`qmt_fetch.py:826-837`）捕获 `PathEscapeError` 时，同样恢复 **`exc.relative_path = rel`** 并设 `exc.escape_kind = "staging_path_escape"` 后原样 `raise`；
   - 其余接收完整根相对路径的 staging 内部操作（`_open_part`、`_part_is_non_regular`、`_publish_part`、`_cleanup_part`、`_replace_part_to_final`、`_write_inflight_marker`、`remove_inflight_marker`）捕获 `PathEscapeError` 时设 `exc.escape_kind = "staging_path_escape"`（`_cleanup_part` 内部也同样恢复 `exc.relative_path = name` 以防仅传基名情况）后原样 `raise`。
   - **`_cleanup_part(stg_fd, name)` 对 `S_ISLNK` 与其它非普通对象的分流**：`lstat` 确认叶节点为 `S_ISLNK` 时，**仍然绝不执行 `os.unlink`**（保留 `test_cleanup_keeps_a_planted_symlink_at_part` 的「不删符号链接」语义），同时**显式抛出 `PathEscapeError(relative_path=name, component=leaf, errno=errno.ELOOP)`** 并设 `exc.escape_kind = "staging_path_escape"`；仅当非普通对象为目录/FIFO/socket 等非符号链接对象时维持静默返回。由此，`copy_one` / `copy_stock` 在回滚 `.part` 途中遇到符号链接会将其收入 `_settle_rollback` 的 `errors`（注意：对主异常为 `StockCopyFailed` 且回滚途中遇到已植入 `.part` 符号链接的场景，`_settle_rollback` 现按此有意加固改为抛出包裹该 `PathEscapeError` 的 `RollbackIncomplete` 而不再静默返回 `StockCopyFailed`，进而由 S4b 按统一逃逸优先级升级为 `staging_path_escape`；已在 §5 登记）。
   - **理由**：`src_fd` 与 `stg_fd` 共用同一条 `relative_path`，而 `_open_source_leaf` 中间目录分量逃逸发生在 `parent_fd_under`（line 429），叶子逃逸发生在 `open_regular_probe`（line 436）；两处不统一标记会在异常上浮后失去根路径前缀或被误归为 staging 逃逸；若 `_cleanup_part` 对 `S_ISLNK` 静默返回，则会把 `MaxBytesExhausted` 清理期间的 staging 符号链接误判为 `max_bytes`。
5. **在 `_settle_rollback` 追加结构化清理异常列表**（闭环跨阶段嵌套清理逃逸检测）：
   - 在 `_settle_rollback(original, errors)`（`qmt_fetch.py:1018-1046`）中，当 `errors` 非空且保留原异常（`RunTerminated` / `PathEscapeError` / 非 `Exception` 的 `BaseException`）时，将清理异常**追加**（而非覆盖，因 `copy_one` 与 `copy_stock` 可能对同一个 `exc` 各自调用一次 `_settle_rollback`）：
     ```python
     prev = getattr(original, "__rollback_errors__", ())
     original.__rollback_errors__ = prev + tuple(e for _label, e in errors)
     ```
   - 不改变任何异常类型、继承关系、字符串消息与 `test_qmt_fetch.py` 既有行为，却让 S4b 能识别「`MaxBytesExhausted`（经由 `copy_one` 或 `copy_stock`）回滚 `.part` 途中撞 `PathEscapeError`」并升级为 `staging_path_escape`。
6. **在 `copy_stock` 新增两个可选内部钩子参数 `checkpoint: Callable[[str], None] | None = None` 与 `prepare_commit: Callable[[dict, bool], dict] | None = None`**：
   - 两者均默认 `None`（既有 S4a 调用与 `test_qmt_fetch.py` 行为零变更）；
   - **`checkpoint` 的精确插桩位置**（Critical #2）：
     1. `"before_marker"`：必须放在 `try: _write_inflight_marker(...)` 回滚处理块（`qmt_fetch.py:1324-1334`）**正外部且严格早于 `try:`**——使 `"before_marker"` 抛 `LockDisciplineError` / `BoundaryError` 时**绝不进入** `_rollback_all`，保持零文件删除与零写入；
     2. `"before_replace"`：发布两条 `.part` 到最终目标前（`qmt_fetch.py:1338` 正前方）；
     3. `"before_commit"`：在 `prepare_commit` 返回后、`commit_stock` 调用正前方（`qmt_fetch.py:1343` 之前）；
     4. `"before_remove_marker"`：调用 `_remove_inflight_marker` 正前方（`qmt_fetch.py:1344` 之前）。
     若 `checkpoint` 抛出异常，`copy_stock` 立即原样传播，不得在其后继续执行文件写入、删除或 manifest 提交。
   - **`prepare_commit` 的精确行为**（Major #5）：
     - 在 `_apply_stock_records(manifest, slot, new_records, budget.used)` 计算得到 `new_manifest`（`qmt_fetch.py:1342`）后，对比调用前与 `_apply_stock_records` 后的 `pool_order[slot.market]` 计算 `newly_pooled = (not was_in_pool) and now_in_pool`；
     - 若 `prepare_commit is not None`，**严禁原地修改调用方传入的 `manifest` 字典**，将其产出覆盖为 `new_manifest = prepare_commit(new_manifest, newly_pooled)`，随后再调用 `checkpoint("before_commit")` 与 `commit_stock(stg_fd, new_manifest, ledger=ledger)`。

---

## 2. 公开入口、前置边界与停机报告（`run_fetch`、`RunReport`）

### 2.1 函数签名、前置纯参数校验与强制归属/持锁前提
```python
DEFAULT_MAX_BYTES = 3 * 1024 * 1024 * 1024  # 3 GiB，与大 spec §4.4 一致
STAGING_OWNER_MARKER = ".staging_owner.json"
STAGING_LOCK_NAME = ".staging.lock"

def run_fetch(
    src_fd: int,
    stg_fd: int,
    *,
    lock_fd: int,
    stg_abs_path: str,
    seed: str,
    source_mount: Mapping[str, object],
    quota: Mapping[str, int] | None = None,
    max_bytes: int | None = DEFAULT_MAX_BYTES,
    skip_existing_verify: bool = False,
    src_abs_path: str | None = None,
) -> RunReport:
```
- **锁与归属文件名写死为规范常量**（`STAGING_LOCK_NAME = ".staging.lock"`、`STAGING_OWNER_MARKER = ".staging_owner.json"`），**不开放为调用方参数**，防止两个调用方在同一棵 staging 上各自锁不同文件名导致锁失效（Finding #3）。
- **前置纯参数校验（不碰文件系统、不产生副作用，失败直接抛 `ValueError` / `TypeError`）**：
  - `src_fd`、`stg_fd`、`lock_fd` 必须为非负 `int`（排除 `bool`）；
  - `stg_abs_path` 必须经 `qmt_fsroot.normalize_abs_path` 规范化；若传入 `src_abs_path`，亦须非空且过 `normalize_abs_path`；
  - `seed` 必须是非空 `str`；
  - `max_bytes` 必须是 `None` 或非负 `int`（排除 `bool`）；
  - `skip_existing_verify` 必须是 `bool`；
  - `quota` 经 `qmt_pool.resolve_quota(quota)` 解析校验；
  - `source_mount` 必须为 `Mapping`，含 `fstype`（非空 `str`）、`device`（非空 `str`）、`source_root_relative`（`str`，允许空串 `""`；可选留痕字段原样浅拷贝）。
- **`KeyboardInterrupt` / `SystemExit`（非 `Exception` 的 `BaseException`）永不捕获**，立即原样上抛。
- **职责切分与强制归属/持锁边界校验（大 spec §4.1/§4.5/§9-5b/5n）**：
  - **调用方（生产中为 S5 CLI，测试中为夹具）职责与并发威胁模型边界**：在调用 `run_fetch` 前经 `open_root` / `claim_dir` / `acquire_lock` 钉住 `stg_fd`、`src_fd` 并实际持有 `.staging.lock` 的内核 `flock(LOCK_EX | LOCK_NB)`，直至 `run_fetch` 返回。`assert_lock_still_held` 只校验目录项 `.staging.lock` 仍指向 `lock_fd` 的 inode（无法跨进程证明未降级或外部调包），持续内核互斥由调用方持有的 `lock_fd` 承担。**并发威胁模型写死为「合作写者受内核 `flock` 互斥约束」**：S4b 在各关键节点重校验锁/fd/账本与在途标记摘要、以及在验证与删标记间持续持有打开 fd，均属于针对陈旧状态、误操作与目录调包的**纵深 fail-closed 防御**；在 POSIX 用户态语义下，任何检查均无法对**绕过 `.staging.lock` 内核互斥锁的恶意并发写者**提供检查与 `unlink` 之间的原子可线性化保证。
  - **S4b 启动只读身份与归属门槛**（按以下精确顺序执行，先于任何清扫或写入）：
    1. `assert_fd_still_at(norm_stg_abs, stg_fd, label="--dest/--staging")`（以及若传 `src_abs_path` 则 `assert_fd_still_at(norm_src_abs, src_fd, label="--source")`）；
    2. `assert_lock_still_held(stg_fd, STAGING_LOCK_NAME, lock_fd)`；
    3. `owner = verify_owner_marker(stg_fd, STAGING_OWNER_MARKER, expect_tool="qmt_fetch", self_field="dest", self_value=norm_stg_abs)`，并校验 `owner.get("seed") == seed`（不符即拒绝启动，**绝不清理未证明归属的目录**）。
  - **破坏性与提交边界的持续复核点**：在引导态清扫前、引导 `export_log.csv` 落盘前、引导首份 `commit_stock` 前、每次恢复的 `ledger.digest` 验证与 4 路径预检/删除/预删屏障前、每次恢复 `commit_stock` 与删标记前、每只股循环调用 `copy_stock` 前（以及 `copy_stock` 异常后若需执行 S4b 级 `commit_stock`/`commit_final` 前）、跳槽清理 `commit_stock` 前、以及 `commit_final` 前——均须重新执行 `assert_lock_still_held` 与 `assert_fd_still_at`（含可选 `src_abs_path`）。**同时**，S4b 必须向每次 `copy_stock(..., checkpoint=..., prepare_commit=...)` 传入边界检查回调，在 `"before_marker"`、`"before_replace"`、`"before_commit"`、`"before_remove_marker"` 四个内部屏障正前方重新执行 `assert_lock_still_held` 与 `assert_fd_still_at`（若回调中 `assert_lock_still_held`/`assert_fd_still_at` 抛出 `OSError`/`FileNotFoundError`，回调以 `raise BoundaryError(str(exc)) from exc` 保留原始异常链并由 `_collect_exception_diagnostics` 通过 `__cause__` 提取 errno 与 `__notes__`，或直接保留 `LockDisciplineError`/`BoundaryError` 原样上抛，使 D-S4b-4 Step 0 独占识别为 `boundary_lost`）。
  - **边界异常分流**：
    - `assert_lock_still_held` / `assert_fd_still_at` 抛出 `FileNotFoundError` / `LockDisciplineError` / `BoundaryError` / 其它 `OSError` → 立即停机，**不再执行任何文件删除或提交**，返回 `status="boundary_lost", exit_code=1`；
    - `verify_owner_marker` 抛 `MarkerInvalidError` / `NotARegularFileError` / `RecursionError`（超深嵌套 JSON，`qmt_fsroot.py:985–988`）或 `owner["seed"] != seed` → 零写入零删除，返回 `status="startup_rejected", exit_code=1, manifest=None`（保留原异常诊断与 `__notes__`）；
    - `verify_owner_marker` 抛 `PathEscapeError` → 零写入零删除，设 `escape_kind="staging_path_escape"`，返回 `status="staging_path_escape", exit_code=1, manifest=None`（设置 `current_escape`）；
    - `verify_owner_marker` 抛其余 `OSError`（例如读取 `.staging_owner.json` 遇 `EIO`）→ 零写入零删除，返回 `status="os_error", exit_code=1, manifest=None`（保留原异常诊断与 `__notes__`）。

### 2.2 `RunReport` 独立快照与统一诊断提取策略
```python
@dataclass(frozen=True)
class RunReport:
    exit_code: int
    status: str
    manifest: dict | None
    stopped_reason: str | None
    stopped_reason_secondary: str | None
    fetch_fatal_error: dict | None
    current_escape: dict | None
    batch_added: tuple[str, ...]
    batch_skipped: tuple[str, ...]
    batch_failed: tuple[dict, ...]
    inflight_recovered: dict | None
    committed_bytes: int
    error_type: str | None
    error_message: str | None
    rollback_errors: tuple[str, ...]
    notes: tuple[str, ...]
```
- **独立快照与冻结字段绑定**：`RunReport` 为 `frozen=True` 数据类（字段绑定不可重新赋值），构造时对全部可变复合载荷（`manifest`、`fetch_fatal_error`、`current_escape`、`batch_failed` 的每项 dict、`inflight_recovered`）执行 `copy.deepcopy`，确保其完全脱离 `run_fetch` 内部或后续运行状态（提示：其内部 `dict`/`list` 对象本身仍为标准 Python 容器，属于「隔离快照」而非深层只读代理）。
- **结构化子载荷形状**：
  - `batch_failed`：元素形状 `{"stock_code": str, "market": str, "universe_idx": int, "reason": str, "attempts": int}`；**入选口径（R13-Minor #2）**：仅收录**本次运行期间真实提交落盘到 `manifest["failures"]` 的股级失败/升级条目**——包括 D-S4b-3 源缺文件（`fetch_missing_file`）、D-S4b-4 标记前未入池股 `StockCopyFailed`、以及 D-S4b-2 档 ①/③ 第 3 次回滚转换（`fetch_interrupted_rollback`，含 `refunded` 重放 Commit 2）；**不包含**历史遗留且本轮未递增的旧 failure、Stage 2 延后（deferred）槽位及整次停机故障；
  - `inflight_recovered`：`None`（无标记或未触发恢复，**唯一例外**是 D-S4b-2 中 `inflight_recovery_state["phase"] == "completed"` 且盘上 `.inflight.json` 已缺失的清理重放分支：此时虽无盘上标记文件，仍须按 `inflight_recovery_state` 如实填充本字段与 `tier`）或 `{"code": str, "market": str, "universe_idx": int, "tier": int, "action": str, "rollback_count": int | None, "converted_to_failure": bool}`。**字段语义（R13-Minor #2）**：
    - `tier` 固定取 `1 | 2 | 3`（重放分支直接由 `inflight_recovery_state["tier"]` 原样还原）；
    - `action`、`rollback_count`、`converted_to_failure` 闭合映射如下：
      - 首次恢复档 ②：`"kept_committed"`，`rollback_count=None`，`converted_to_failure=False`；
      - 首次恢复档 ①（`new_count < 3`）：`"cleaned_uncommitted"`，`rollback_count=new_count`，`converted_to_failure=False`；
      - 首次恢复档 ①（`new_count >= 3`）：`"converted_to_failure"`，`rollback_count=new_count`，`converted_to_failure=True`；
      - 首次恢复档 ③（`new_count < 3`）：`"rolled_back_committed"`，`rollback_count=new_count`，`converted_to_failure=False`；
      - 首次恢复档 ③（`new_count >= 3`）：`"rolled_back_and_failed"`，`rollback_count=new_count`，`converted_to_failure=True`；
      - 重放 `phase == "refunded"`（Commit 2 收口）：`"replayed_refunded_to_failure"`，`tier=3`，`rollback_count=rollbacks[rb_key]`，`converted_to_failure=True`；
      - 重放 `phase == "completed"` + 盘上标记仍在：`"replayed_completed_cleanup"`，`tier=state["tier"]`，`rollback_count=rollbacks[rb_key]`，`converted_to_failure=(rollbacks[rb_key] >= 3)`；
      - 重放 `phase == "completed"` + 盘上标记缺失：`"replayed_completed_state_clear"`，`tier=state["tier"]`，`rollback_count=rollbacks[rb_key]`，`converted_to_failure=(rollbacks[rb_key] >= 3)`；
  - `current_escape` vs `fetch_fatal_error`：**`current_escape`** 记本次运行刚刚捕获的四字段 `{kind, relative_path, component, errno}`（未撞逃逸则为 `None`）；**`fetch_fatal_error`** 记最终磁盘账本（即 `RunReport.manifest`：`clean_finish`/`max_bytes`/`escape_stop` 成功提交后的最终账本；`commit_final` 失败时若单次重读观测到 `disk_changed=true` 则反映可见磁盘账本，若未变或不可读则反映 `last_committed_manifest`，并在 `notes` 严格区分可见状态与持久性结论）。当旧账本带更严的 `staging_path_escape`、本次撞 `source_path_escape` 时，`resolve_final_lifecycle` 保留旧 `staging_path_escape`，两字段分别如实体现本次事件与磁盘状态。
- **`PathEscapeError.errno` 到符号串的精确转换**：`escape_stop`（`qmt_manifest.FATAL_ERRNOS = {"ELOOP", "ENOTDIR"}`）要求 `str` 型 `errno`。辅助函数 `_escape_errno_name(err_int: int) -> str` 仅映射 `errno.ELOOP -> "ELOOP"` 与 `errno.ENOTDIR -> "ENOTDIR"`；若收到其它整型，说明违反 `qmt_fsroot` 契约，直接抛 `ValueError` fail-closed（绝不静默伪造）。
- **`status` 闭合集合**：
  `"completed"` / `"completed_with_retained_fatal"` / `"max_bytes"` / `"source_path_escape"` / `"staging_path_escape"` / `"staging_recheck_failed"` / `"source_changed_mid_run"` / `"rollback_incomplete"` / `"post_marker_error"` / `"post_commit_cleanup_error"` / `"tracked_target_corrupted"` / `"tracked_target_repair_failed"` / `"source_ambiguous"` / `"os_error"` / `"boundary_lost"` / `"startup_rejected"`。
- **`exit_code` 规则**：仅当 `status == "completed"`（整批正常完成且最终落盘 manifest 既无 `fetch_fatal_error` 也无 `stopped_reason`）时 `exit_code == 0`；其余**一切**状态（含 `"completed_with_retained_fatal"`）均返回 `exit_code = 1`。
- **跨阶段统一异常遍历与诊断提取策略（§4-#12, #16, #18）**：
  - 对所有阶段（引导、恢复、对账/游标/失败记账提交、主循环、`commit_final`）捕获的 `Exception`，通过单一辅助遍历函数 `_collect_exception_diagnostics(root_exc)` 按 BFS（`seen: set[int]` 按 `id(obj)` 防环）遍历：
    1. 异常自身、`getattr(obj, "original", None)`、`getattr(obj, "__cause__", None)`、`getattr(obj, "__context__", None)`；
    2. `getattr(obj, "errors", ())`（`RollbackIncomplete.errors`）与 `getattr(obj, "__rollback_errors__", ())`（`_settle_rollback` 追加的结构化清理异常）。
  - 提取规则：
    - **逃逸升级与严重度优先扫描（Major #3）**：收集 BFS 遍历中遇到的**全部** `PathEscapeError` 实例（主异常、`original`、`__cause__`/`__context__`、`.errors`、`__rollback_errors__`；若某条来自清理/回滚容器的逃逸未设 `escape_kind`，缺省为 `"staging_path_escape"`）。只要整条异常链中出现**任意** `escape_kind == "staging_path_escape"`（**即使主异常本身已是 `"source_path_escape"`**，例如第二周期打开源撞符号链接而回滚 `.part` 时又撞 staging 符号链接），S4b **必须优先选择 `"staging_path_escape"`** 作为 `escape_stop` / `current_escape` / `status`（确保 `qmt_manifest` 在下次启动时强制 P2-F3 staging 全量复校，不被源侧逃逸掩盖），同时将主异常 `source_path_escape` 如实保留在 `error_type`、`error_message`、`rollback_errors` 与 `notes` 中；
    - **`rollback_errors`**：按遍历顺序收集 `.errors` 与 `.__rollback_errors__` 中每个异常的 `f"{type(e).__name__}: {e}"`；
    - **`notes`**：收集所有被遍历异常上的 `getattr(e, "__notes__", ())`（保序去重），确保 `qmt_fetch._close_or_note` 与 `qmt_fsroot._close_or_note` 的关 fd 诊断无遗漏。
  - **收尾发布与独立提交失败（统一转交 `D-S4b-1` 唯一真源）**：
    - `_finalize_run` 失败严格执行 `D-S4b-1` 唯一状态优先级表与盘面重读规则：提交前 `boundary_lost` **不**调用 `commit_final` 且 **0 次额外盘面重读**；当 `commit_final` 自身抛出异常时强制 `exit_code = 1`，**先完成 1 次只读 `_read_manifest_with_digest(stg_fd)`（不重试发布，不做第二次重读），对 `[commit_exc, reread_exc]` 统一标定来自 `fetch_manifest.json` 读写路径的无标签 `PathEscapeError` 为 `"staging_path_escape"` 并合并诊断后再按唯一优先级表定 `status` 与 `current_escape`**（使重读阶段新捕获的逃逸同样参与优先级判定）。
    - 全部位于 `copy_stock` 与 `_finalize_run` 之外的**独立 `commit_stock` 调用**（引导首份 manifest、恢复 Commit 1/2/清状态、启动对账、源缺文件记账及 Stage 2 跳槽推游标）统一经 `D-S4b-1` 的 **`_commit_stock_checked`** 执行：失败即刻停机、零后续写入/删除/退款/删标记、单独保留 `last_committed_manifest`，并按同一顺序（**先执行 1 次只读 `_read_manifest_with_digest(stg_fd)`，再合并 `[commit_exc, reread_exc]` 并统一标定逃逸与定 `status`**）汇报真实磁盘与持久状态。
  - **全局默认 I/O 故障停机不变量（仅限未由专用门处理的 `OSError`，R14-Major #3 & R15-Major #1/#2 & R16-Major #1）**：具体阶段与子类路由**严格优先**于本默认兜底（含：`FileNotFoundError` 与 `NotARegularFileError`[其继承 `OSError`] 均按各自所处阶段专有规则处置——如 `.staging_owner.json` / `fetch_manifest.json` / `.inflight.json` 校验或档 ② 复查 → `startup_rejected`、P2-F3 全量复校 → `staging_recheck_failed`、档 ② 初检 → 退档 ③、初始 `.inflight.json` 缺失 → 3×3 恢复矩阵缺失列、空源周期目录、预删 `ENOENT` 容错；`begin_run` `OSError` 与 `_assert_recovery_boundary` 缺席探针 `OSError` → `startup_rejected`；锁与 fd 检查 → `boundary_lost`；以及 `PathEscapeError`、D6、`_finalize_run`、`_commit_stock_checked`、`RollbackIncomplete`）。仅对贯穿 `run_fetch` 全部阶段中**未被以上专用路由截获的其余 `OSError`**（如 `EIO`/`EACCES`/`ENOSPC`），一律由编排层统一截获并结构化返回 `RunReport(exit_code=1, status="os_error", manifest=(copy.deepcopy(last_committed_manifest) if last_committed_manifest is not None else None), ...)`（经 `_collect_exception_diagnostics` 保留完整 `error_type`、`error_message`、`notes` 及 `__notes__`），**绝不继续执行任何文件写入、文件删除、`commit_stock`/`commit_final` 或 `budget.refund`**。在**全部恢复路径**（档 ①、档 ②、档 ③ 及 `completed`/`refunded` 重放）中统一适用下列在途标记收尾规则：**尚未执行 `os.unlink(INFLIGHT)` 前发生异常时，保留盘上现存的 `.inflight.json`（若仍在盘）不删；在 `remove_inflight_marker(..., full_sync=True)` 阶段，若 `os.unlink(INFLIGHT)` 遇 `FileNotFoundError` 按 §1.2 第 2 项容忍为无操作继续，若 `os.unlink(INFLIGHT)` 自身抛其余未处理 `OSError` 则不附加 `"marker_deletion_durability=uncertain"`、不重建亦不继续删除（若盘上标记仍在则原样保留）并直接返回 `status="os_error", exit_code=1`；一旦 `os.unlink(INFLIGHT)` 成功而在紧随的 `full_fsync(stg_fd)` 抛 `OSError`，绝不重建 `.inflight.json` 也绝不清除 `inflight_recovery_state`，直接返回 `status="os_error", exit_code=1` 并在 `RunReport.notes` 中如实保留 `"marker_deletion_durability=uncertain"`**。

---

## 3. 核心决定（单副本：规则与验收判据同处）

### D-S4b-1 · 启动序列（`begin_run` 首步、引导态与复用态、复校先于恢复）

1. **只读归属/锁门槛 → 首步 `begin_run`（§4-#5，S2-F20）**：
   - 执行 §2.1 只读三项归属/锁门槛检查。
   - **随后的第一个状态/账本调用必须是 `ledger = qmt_manifest.begin_run(stg_fd, skip_existing_verify=skip_existing_verify)`**，早于任何目录扫描、文件删除、子目录创建、`copy_one` 或提交。
   - `begin_run` 抛 `ManifestInvalidError` / `ManifestVersionError` / `SkipVerifyWithEscapeError` / `OSError` → 返回 `status="startup_rejected", exit_code=1, manifest=None`（零写入零删除）；抛 `PathEscapeError` → 不写任何文件，返回 `status="staging_path_escape", exit_code=1`。

2. **引导态（`not ledger.existed`）**：
   - **完整递归布局与 K 线 CSV 守卫（先于任何删除）**：
     - 从 `stg_fd` 起经 `with os.scandir(stg_fd) as entries:`（CPython 会内部复制并随上下文退出自动关闭，不泄漏调用方 fd）及对子目录经 `open_under(stg_fd, subdir, flags=os.O_RDONLY | os.O_DIRECTORY, create_dirs=False)` 递归遍历整棵 staging 树（严禁跟随符号链接）：
       1. 任一位置出现符号链接（`entry.is_symlink()` 或 `PathEscapeError`）→ 零删除，返回 `status="staging_path_escape", exit_code=1`；
       2. 出现任何**不属于**已知两周期目录 `("1分钟K线_前复权", "日K线_前复权")` 的子目录，或周期目录内再出现嵌套子目录 → 零删除，返回 `status="startup_rejected", exit_code=1`；
       3. 整棵树任意位置出现匹配 `qmt_normalize.parse_qmt_filename` 的完整 `.csv` 文件 → 零删除，返回 `status="startup_rejected", exit_code=1`；
       4. 出现任何非系统准入文件（`.staging_owner.json` / `.staging.lock` / `.staging.lock.holder`）且不属于下文引导产物白名单的未知文件 → 零删除，返回 `status="startup_rejected", exit_code=1`。
   - **引导产物清扫白名单（大 spec §4.1:179 + 决策 6 + 写者崩溃残留闭环，Finding #2）**：
     - 复核锁与 fd 身份后，仅清理以下精确白名单中的普通文件（`os.lstat` 确认非符号链接且 `S_ISREG`，容忍 `ENOENT`；非普通对象拒绝清理并返 `startup_rejected`）：
       1. 根目录：`export_log.csv`、`export_log.csv.part`、`.inflight.json`；
       2. 根目录匹配工具自身 `O_EXCL` 写者临时文件精确格式的崩溃残留（正则严格锚定，非通用 glob）：
          - `^export_log\.csv\.part\.\d+\.[0-9a-f]{12}\.tmp\Z`（`copy_one` 引导写临时文件残留）
          - `^fetch_manifest\.json\.\d+\.[0-9a-f]{12}\.tmp\Z`（首份 manifest 尚未 `os.replace` 前的 `atomic_write_bytes` 残留）
          - `^\.staging\.lock\.holder\.\d+\.[0-9a-f]{12}\.tmp\Z`（`acquire_lock` 写持有者诊断时的残留）
          - `^\.staging_owner\.json\.\d+\.[0-9a-f]{12}\.tmp\Z`（`write_owner_marker` 残留）
       3. 根目录与已存在周期目录 `("1分钟K线_前复权", "日K线_前复权")` 内所有以 `.part` 结尾的普通文件（即大 spec 明写的 `*.part`）。
     - **严禁触碰** `.staging_owner.json`、`.staging.lock`、`.staging.lock.holder`。
   - **原子落盘 staged `export_log.csv`（O2-F2 / O4-F8 / R38-F1）**：
     - 复核锁与 fd 身份后初始化 `budget = ByteBudget(limit=max_bytes, used=0)`，调用 `log_res = copy_one(src_fd, stg_fd, "export_log.csv", budget)`：
       - 仅当异常链中含 `PathEscapeError`（经 `_collect_exception_diagnostics(exc)` 按 §2.2 严重度优先扫描，若同时含两类逃逸优先取 `"staging_path_escape"`）→ 不提交 manifest，返回对应逃逸状态（`status=kind, manifest=None, exit_code=1`）并填充 `current_escape`；
       - 若因 `MaxBytesExhausted` 失败：**绝不提交 manifest**（O4-F8），目录安全留在引导态；若回滚临时文件（流式期尚未发布的 `export_log.csv.part.<pid>.<hex>.tmp` 或已发布的 `.part`）途中另产生非逃逸清理错误（`rollback_errors` 非空），返回 `status="rollback_incomplete", manifest=None, exit_code=1`；否则返回 `status="max_bytes", manifest=None, exit_code=1`；
       - 若因 `StockCopyFailed`（源 `export_log.csv` 缺失或非普通）失败：返回 `status="startup_rejected", manifest=None, exit_code=1`；
       - 其余 `SourceChangedMidRun` / `RollbackIncomplete` / 裸 `OSError`：不提交 manifest，按统一异常路由分别返回 `source_changed_mid_run` / `rollback_incomplete` / `os_error`（`manifest=None, exit_code=1`）。
     - 复核锁与 fd 身份后 `os.replace("export_log.csv.part", "export_log.csv", src_dir_fd=stg_fd, dst_dir_fd=stg_fd)` 并立即 `fsync_dir(stg_fd)`。
   - **同字节证明、构建宇宙并提交首份 manifest（先于任何 K 线拷贝）**：
     - 经 `open_regular_probe(stg_fd, "export_log.csv", flags=os.O_RDONLY)` 读回刚发布的字节（确认 `S_ISREG`），必须验证 **`len(raw) == log_res.n_bytes` 且 `hashlib.sha256(raw).hexdigest() == log_res.sha256`**（不符 → `startup_rejected`, `manifest=None`）；
     - 以 `io.BytesIO(raw)` 调用 `qmt_ingest.parse_export_log` → `qmt_pool.prefilter` → `qmt_pool.freeze_universe(codes, seed=seed)`（若抛 `(QmtSchemaError, UnicodeDecodeError, ValueError)`，零 manifest 提交并保留原诊断，返回 `status="startup_rejected", manifest=None, exit_code=1`，R13-Major #3）；
     - 复核锁与 fd 身份后构造初始 `manifest`（`manifest_version=MANIFEST_VERSION`、`seed`、`source_snapshot`、`source_mount`、`pool_order`、`cursor`、`files=[]`、`staged_export_log`、`source_verification="partial"`、`source_verification_evidence={"level": "partial", "passes": []}`、`committed_bytes=log_res.n_bytes`、`prefilter_stats`、`quota`、`failures=[]`、`batches=[]`、`inflight_rollbacks={}`），经 **`_commit_stock_checked(stg_fd, init_manifest, ledger=ledger, last_committed_manifest=None)`** 提交首份 manifest 并更新 `last_committed_manifest`（若失败按独立提交单次重读规则停机）。

3. **复用态（`ledger.existed`）**：
   - **单次绑定原始摘要的账本快照读取（Critical #2 & R11-Major #3）**：S4b 实现只读辅助函数 `_read_manifest_with_digest(stg_fd) -> tuple[dict, str] | None`（严禁改 `qmt_manifest.py`）：经 `open_regular_probe(stg_fd, MANIFEST_NAME, flags=os.O_RDONLY)` 确认 `S_ISREG`、按 `qmt_manifest` 同规格 64 MiB 上限流式读取并在 `finally` 中以 `_close_or_note` 关 fd、算 `hashlib.sha256(raw).hexdigest()`、`json.loads`（`(UnicodeDecodeError, ValueError, RecursionError)` 转 `ManifestInvalidError`）并通过 `qmt_manifest.validate_manifest(payload)`。因 `qmt_fsroot` / `qmt_manifest` 对 `fetch_manifest.json` 抛出的 `PathEscapeError` 默认不带 `escape_kind`，本函数与后文 `_finalize_run` / `_commit_stock_checked` 在边界捕获到无标签 `PathEscapeError`（`getattr(exc, "escape_kind", None) is None`）时，**必须立即统一标记 `exc.escape_kind = "staging_path_escape"`**（并保留/补全 `relative_path = MANIFEST_NAME`）后再上抛或送入诊断。`begin_run` 之后**必须**立即调用 `_read_manifest_with_digest(stg_fd)` 并断言 **`snap_digest == ledger.digest`**（若返回 `None` 或摘要不相等 → 零写入零删除，返回 `status="startup_rejected", exit_code=1`；其它 `ManifestInvalidError` / `ManifestVersionError` / `OSError` / `PathEscapeError` 按统一策略 fail-closed）。同时保存 `last_committed_manifest = copy.deepcopy(manifest)` 供未入账回填基准使用。
   - **Seed、账本扩展字段与 `inflight_recovery_state` 可达性前校验（先于任何删除/写入，Finding #5 & Major #3）**：
     - `manifest["seed"] != seed` → `startup_rejected`（零写入零删除）；
     - **冻结宇宙全局去重校验（R10-Major #1 & R11-Major #1）**：校验 **`manifest["source_snapshot"]["universe"]`**（`SH`/`SZ`/`BJ`，与 `qmt_manifest.py:267-280` 字段名严格一致）任意单层内及跨三层均**不存在重复股票代码**（防止 `[A, A]` 同时在 `pool_order` 与后续索引上制造锚点歧义）；出现重复代码 → 零写入零删除，返回 `status="startup_rejected", exit_code=1`；
     - 校验 `failures`（存在时须为列表且通过 `qmt_pool._validated_failures` 全项校验且 `stock_code` 无重复）、`inflight_rollbacks`（存在时须为 `dict[str, non-bool int >= 0]`）、`batches`（存在时须为 `list`）、`committed_bytes`（存在时须为非 `bool` 的 `int >= sum(f["bytes"] for f in manifest["files"]) + manifest["staged_export_log"]["bytes"]`）。
     - **`inflight_recovery_state` 精确模式、必需基线与独立可达性不变量校验（含 `completed` 缺标记场景，Major #3 & Minor #1）**：若该键存在且不为 `None`，必须同时满足下列**全部**条件：
       1. 为 `dict` 且键集严格等于 `{"marker_digest", "phase", "tier", "pre_refund_cursor", "code", "market", "universe_idx"}`；
       2. `marker_digest` 为 64 位小写十六进制 `str`；`phase` 为 `"refunded"` 或 `"completed"`；`tier` 为非 `bool` `int` 且属于 `{1, 3}`；`market` 属于 `("SH", "SZ", "BJ")`；
       3. **`committed_bytes` 强制存在且合法（Major #3）**：因为一切非空 `inflight_recovery_state` 的唯一写入者均是 `commit_stock`（写入时硬要求 `committed_bytes`）且 R1 禁止无基线档 ③，故**必须满足 `"committed_bytes" in manifest`** 且为非 `bool` `int >= sum(f["bytes"] for f in manifest["files"]) + manifest["staged_export_log"]["bytes"]`（缺失或非法一律在任何 `unlink` / 提交前零写入拒启动）；
       4. `universe_idx` 为非 `bool` `int` 且 `0 <= universe_idx < len(universe[market])`；`code` 为 `str` 且锚定 `code == universe[market][universe_idx]`；
       5. `pre_refund_cursor` 为非 `bool` `int` 且 `0 <= pre_refund_cursor <= len(universe[market])`；
       6. `state["code"]` **同时不存在于** `manifest["files"]`（`stock_code`）与 `manifest["pool_order"][state["market"]]`（`code`）；
       7. `rb_key = f"{state['market']}:{state['universe_idx']}"`：`manifest.get("inflight_rollbacks", {}).get(rb_key)` 为非 `bool` `int >= 1`；
       8. **阶段与档位专属不变量**：
          - 若 `phase == "refunded"`：**`tier == 3`** **且** `inflight_rollbacks[rb_key] >= 3` **且** `manifest["cursor"][state["market"]] == min(state["pre_refund_cursor"], state["universe_idx"])`；
          - 若 `phase == "completed"`：
            - 当 `inflight_rollbacks[rb_key] >= 3` 时：`failures` 含 `stock_code == state["code"]`、`reason == "fetch_interrupted_rollback"` 且非 `bool` `attempts >= 1` 的条目，**且严格相等** **`manifest["cursor"][state["market"]] == max(state["pre_refund_cursor"], state["universe_idx"] + 1)`**（恢复清理前不可能推进游标，Major #2）；
            - 当 `1 <= inflight_rollbacks[rb_key] < 3` 时：若 `tier == 1`，`manifest["cursor"][state["market"]] == state["pre_refund_cursor"]`；若 `tier == 3`，`manifest["cursor"][state["market"]] == min(state["pre_refund_cursor"], state["universe_idx"])`。
     - **任一不合规 → 零删除、零写入、保留 `.inflight.json`，返回 `status="startup_rejected", exit_code=1`。**
   - **前置建立已提交字节基线与统一 `_finalize_run` 规则（早于任意 `export_log.csv` 探查，Major #1 & Major #6）**：
     - 在上述校验通过后、**早于**源/staged `export_log.csv` 探查及 P2-F3 复校前立即初始化 `budget`：
       - `init_committed = manifest["committed_bytes"] if "committed_bytes" in manifest else sum(f["bytes"] for f in manifest["files"]) + manifest["staged_export_log"]["bytes"]`；
       - `budget = ByteBudget(limit=max_bytes, used=init_committed)`；
       - **严格依据最新真实提交快照决定是否回填（Major #1）**：不再使用启动期固化的 `has_cb` 开关。`last_committed_manifest` **仅**在真实完成一次 `commit_stock`（恢复/对账/单股提交/跳槽推游标）后更新为返回载荷的深拷贝（`"skipped"` **绝不**更新 `last_committed_manifest`）。
     - **统一收尾辅助 `_finalize_run(stg_fd, last_committed_manifest, *, outcome, ledger)` 规则**：
       - 基于**当前最新真实已提交快照**判定 `lacks_cb = ("committed_bytes" not in last_committed_manifest)`：
         - **唯一禁止调用 `commit_final` 的例外**：`lacks_cb` **且** `ledger.owes_staging_recheck` **且** `recheck != "passed"`（同时适用于早期源 `export_log.csv` 逃逸、`.inflight.json` 读探逃逸、staged `export_log.csv`/P2-F3 逃逸及 P2-F3 复校失败——此时原样保留磁盘 `fetch_fatal_error` 并直接返回对应非 0 `status`）；
         - 其余一切合法 `commit_final` 路径（`clean_finish`、`max_bytes_stop`、`escape_stop`）：① 基于 `copy.deepcopy(last_committed_manifest)` 构建收尾载荷，**仅当 `"committed_bytes" not in payload` 时**才回填 `payload["committed_bytes"] = sum(f["bytes"] for f in payload["files"]) + payload["staged_export_log"]["bytes"]`（若旧账本此前已通过修复或新增提交建立了更高的累计 `committed_bytes`，必须**原样保留**，绝不倒算覆盖）；② 强制将 **`payload["source_verification"] = "partial"`** 与 **`payload["source_verification_evidence"] = {"level": "partial", "passes": []}`** 写入每份 S4b 终态载荷（Major #6）；③ 在调用 `commit_final` 前先记录 `pre_final_digest = ledger.digest` 并复核 `assert_lock_still_held` 与 `assert_fd_still_at`（含可选 `src_abs_path`），再调用 `commit_final`；提交成功后以返回值更新 `last_committed_manifest`。
         - **提交前失锁 vs `commit_final` 抛错的唯一裁决表（R10-Major #3）**：
           - **提交前边界拒绝（调用 `commit_final` 前复核 `assert_lock_still_held` / `assert_fd_still_at` 失败）**：**0 次 `commit_final` 调用且 0 次额外 `_read_manifest_with_digest` 盘面重读**；直接返回 `status="boundary_lost", exit_code=1`，`RunReport.manifest = last_committed_manifest`，`RunReport.fetch_fatal_error = last_committed_manifest.get("fetch_fatal_error")`，并完整保留并合并主停机诊断（`current_escape`、`error_type`、`error_message`、`rollback_errors`、`notes`）与边界异常；
           - **`commit_final` 自身抛出异常 `fin_exc`**：**`exit_code` 始终为 `1`**（即使 `outcome` 原为 `clean_finish` 也绝不返回 `0`）。**必须先执行 1 次只读 `_read_manifest_with_digest(stg_fd)`（不重试发布、不做第二次重读，若重读抛异常则捕获 `reread_exc`）**，对 `fin_exc` 与 `reread_exc` 异常链上全部**来自 `fetch_manifest.json` 读写路径的无标签 `PathEscapeError`（`escape_kind is None`）统一标记为 `exc.escape_kind = "staging_path_escape"`**（R11-Major #3），合并 `[fin_exc, reread_exc]` 的全部诊断（`error_type` / `error_message` / `rollback_errors` / `notes`）后，再按下列**自上而下唯一优先级表**（先匹配者胜出，**R12-Major #1**）定 `status` 与 `current_escape`（**所有调用方一律直接返回 `_finalize_run(...)` 产出的 `RunReport`，绝不在调用方以原主停机状态覆写 `_finalize_run` 结果**）：

             | 优先级 | 匹配条件 | 最终 `status` 与 `current_escape` 规则 |
             |---|---|---|
             | **1** | 合并后的 `[fin_exc, reread_exc]` 异常链（`_collect_exception_diagnostics`，含已在辅助入口标定为 staging 的 `fetch_manifest.json` 无标签逃逸）含 `escape_kind == "staging_path_escape"` 的 `PathEscapeError`（无论主停机为 `max_bytes` / `source_path_escape` / `staging_recheck_failed` / `clean_finish`） | **`status = "staging_path_escape"`**；`current_escape` 填入该 `staging_path_escape` 四字段（向调用方如实报告本次 staging 逃逸；P2-F3 全量复校欠账仅来自磁盘已持久化的 `fetch_fatal_error` 中 `kind=="staging_path_escape"` 或 `staging_recheck_failed` 状态，见 `qmt_manifest.py:1811–1814,2118–2130`；重启若再次在 `fetch_manifest.json` 撞符号链接会在 `begin_run` 直接中止而非计算复校欠账）；主停机详情保留于合并诊断 |
             | **2** | 第 1 项不成立，且主停机为非干净停机（`max_bytes` / `source_path_escape` / `staging_path_escape` / `staging_recheck_failed`） | **保留主停机 `status`**；保留原 `current_escape`（若原为 `None` 且合并异常链含 `source_path_escape` 则填入 `current_escape`） |
             | **3** | 第 1–2 项不成立（即 `clean_finish`），且合并后的 `[fin_exc, reread_exc]` 异常链含 `source_path_escape` | **`status = "source_path_escape"`**；填入 `current_escape` |
             | **4** | 以上皆不成立（即 `clean_finish` 遇其它失败） | **`status = "os_error"`** |

             单次重读对比规则（对照 `pre_final_digest`）：
             - 重读成功且 `disk_digest == pre_final_digest`：保留 `RunReport.manifest = last_committed_manifest`、`fetch_fatal_error = last_committed_manifest.get("fetch_fatal_error")`，在 `notes` 追加 `"final_commit_durability=not_published_or_unchanged; disk_matches_ledger=true"`；
             - 重读成功且 `disk_digest != pre_final_digest`（例如 `commit_final` 内 `os.replace` 已改盘随后目录 `full_fsync` 失败）：**将 `RunReport.manifest = disk_manifest`**、`RunReport.fetch_fatal_error = disk_manifest.get("fetch_fatal_error")`、`stopped_reason` / `stopped_reason_secondary` / `committed_bytes` 与可见 `disk_manifest` 对齐（**不**晋升 `last_committed_manifest` 掩盖持久性未知），并在 `notes` 追加 `"final_commit_durability=uncertain; disk_changed=true"`；
             - 重读失败（返回 `None` 或抛异常 `reread_exc`）：保留 `RunReport.manifest = last_committed_manifest`、`fetch_fatal_error = last_committed_manifest.get("fetch_fatal_error")`，把重读异常详情及 `__notes__` 记入诊断，并在 `notes` 追加 `"final_commit_durability=uncertain; disk_state=unverified"`。
     - **统一独立提交辅助 `_commit_stock_checked(stg_fd, payload, *, ledger, last_committed_manifest, recovery=None, preflight=None)`（R10-Major #4 & R11-Major #2/#3 & R12-Major #1）**：
       - 供一切位于 `copy_stock` 与 `_finalize_run` 之外的 `commit_stock` 调用复用（引导首份 manifest、恢复提交、启动对账、源缺文件 `failures` 提交、Stage 2 `"skipped"` 游标推进提交）。
       - **唯一最终前置检查语义（R11-Major #2）**：若未传入 `preflight`，则在 `commit_stock` 前执行 `assert_lock_still_held` 与 `assert_fd_still_at`；**若传入 `preflight`（恢复路径一律将 `_assert_recovery_boundary(...)` 作为 `preflight` 传入），则直接执行 `preflight()` 作为紧邻 `commit_stock` 调用正前方的唯一且最后一道前置检查（`preflight()` 内部已含锁/fd 校验 + 账本摘要 + 标记摘要/缺席校验，严禁在其后再运行额外锁/fd 复核）**。前置检查拒绝/失败则立即停机（0 次 `commit_stock`、0 次额外盘面重读）；通过后记录 `pre_commit_digest = ledger.digest if ledger.existed else None` 并调用 `commit_stock`。
       - 成功：直接返回已持久化载荷（调用方立即更新 `last_committed_manifest = copy.deepcopy(committed_manifest)`）。
       - 若 `commit_stock` 抛出异常 `exc`：**立即终止整次运行**（`exit_code = 1`；零后续写文件、零删文件/删 `.inflight.json`、零 `budget.refund`、零 `commit_final`、绝不晋升 `last_committed_manifest`），**必须先执行 1 次只读 `_read_manifest_with_digest(stg_fd)`（不重试提交、不做第二次重读，若重读抛异常则捕获 `reread_exc`）**，对 `[exc, reread_exc]` 中来自 `fetch_manifest.json` 读写路径的无标签 `PathEscapeError` 统一标记 `escape_kind = "staging_path_escape"` 并合并诊断后再按合并链定 `status`（含 `PathEscapeError` 时按 §2.2 严重度优先定逃逸 `status` 并填 `current_escape`；为 `LockDisciplineError`/`BoundaryError` 定 `"boundary_lost"`；其余定 `"os_error"`），同时按本次单次重读结果确定盘面快照与持久性结论：
         - 引导首份（`pre_commit_digest is None`）：重读返回 `None` → `RunReport.manifest = None`, `committed_bytes = 0`, `notes` 加 `"commit_durability=not_published_or_unchanged; disk_matches_ledger=true"`；重读返回 `(disk_manifest, _)`（`os.replace` 已发布首份 manifest 但目录 sync 失败）→ **`RunReport.manifest = disk_manifest`**、`fetch_fatal_error` 与 `committed_bytes` 对齐 `disk_manifest`、`notes` 加 `"commit_durability=uncertain; disk_changed=true"`；重读抛异常 → `RunReport.manifest = None`, `committed_bytes = 0`, 记入重读异常及 `"commit_durability=uncertain; disk_state=unverified"`；
         - 复用提交（`pre_commit_digest is not None`）：`disk_digest == pre_commit_digest` → `RunReport.manifest = last_committed_manifest` + `"commit_durability=not_published_or_unchanged; disk_matches_ledger=true"`；`disk_digest != pre_commit_digest` → `RunReport.manifest = disk_manifest`（`fetch_fatal_error` 与 `committed_bytes` 对齐 `disk_manifest`）+ `"commit_durability=uncertain; disk_changed=true"`；重读失败（返回 `None` 或抛异常）→ `RunReport.manifest = last_committed_manifest` + 重读异常及 `"commit_durability=uncertain; disk_state=unverified"`。
       - 在所有**非 Tier ③** 的 `_commit_stock_checked` 调用中，若 `last_committed_manifest` 原缺 `committed_bytes`，按 `sum(files) + sel` 填入 `committed_bytes`；若已存在则保留其当前累计值。
   - **源 `export_log.csv` 校验（R2-F2）**：
     - 经 `open_regular_probe(src_fd, "export_log.csv", flags=os.O_RDONLY)` 读源日志算 sha256：`PathEscapeError` → 直接返回 `_finalize_run(stg_fd, last_committed_manifest, outcome=escape_stop("source_path_escape", ...), ledger=ledger)` 的 `RunReport`（含旧账本欠未过复校不写例外）；缺失/非普通/sha256 不等于 `manifest["source_snapshot"]["export_log_sha256"]` → `startup_rejected`（绝不修改 staged `export_log.csv`）。
   - **staged `export_log.csv` 核验与 P2-F3 复校协同（决策 3A + Major #2）**：
     - **无论是否欠复校（`not ledger.owes_staging_recheck` 与 `ledger.owes_staging_recheck`）**，均须核验 `manifest["staged_export_log"]["relative_path"] == "export_log.csv"` 并经 `open_regular_probe(stg_fd, "export_log.csv", flags=os.O_RDONLY)` 探查规范根路径 `"export_log.csv"` 的 `(S_ISREG, len, sha256)` 等于 `manifest["staged_export_log"]`：
       - **当 `not ledger.owes_staging_recheck` 时**：立即执行上述核验：
         - `PathEscapeError` → 直接返回 `_finalize_run(stg_fd, last_committed_manifest, outcome=escape_stop("staging_path_escape", ...), ledger=ledger)` 的 `RunReport`；
         - `relative_path != "export_log.csv"` / 缺失 / 非普通 / 不符 → `startup_rejected`（零写入不覆盖）；
         - 精确相符 → **真正空操作**（0 字节写盘、`committed_bytes` **+0**）。
       - **当 `ledger.owes_staging_recheck` 为 `True` 时**：`staged_export_log` 本身正是 P2-F3 全量 staging 复校的一等成员！故将「`relative_path == "export_log.csv"` + 规范根 `open_regular_probe(stg_fd, "export_log.csv", flags=os.O_RDONLY)` + 字节/sha256」并入紧接的 P2-F3 全量复校中统一执行（使缺失/损坏/`relative_path` 被篡改的 `export_log.csv` 诚实触发 `attest_staging_recheck(ledger, passed=False)` 与 `staging_recheck_failed`，而非被前置 `startup_rejected` 绕开）。
   - **staging 全量复校先于崩溃恢复（P2-F3 + `qmt_manifest` 守卫）**：
     - 若 `ledger.owes_staging_recheck` 为 `True`：
       - 先核验 `manifest["staged_export_log"]["relative_path"] == "export_log.csv"` 并经 `open_regular_probe(stg_fd, "export_log.csv", flags=os.O_RDONLY)` 检查规范根 `"export_log.csv"` 的 `S_ISREG`、`st_size == rec["bytes"]` 与 `sha256 == rec["sha256"]`；再对 `manifest["files"]` 的每一条记录，经 `parent_fd_under` + `open_regular_probe(..., flags=os.O_RDONLY)` 检查 `S_ISREG`、`st_size == rec["bytes"]` 与 `sha256 == rec["sha256"]`。任一 `PathEscapeError`（恢复完整 `relative_path` 与设 `escape_kind="staging_path_escape"`）→ 直接返回 `_finalize_run(stg_fd, last_committed_manifest, outcome=escape_stop("staging_path_escape", ...), ledger=ledger)` 的 `RunReport`（遵守 `lacks_cb and ledger.owes_staging_recheck and recheck != "passed"` 例外）；
       - 全部完好 → `attest_staging_recheck(ledger, passed=True)`，继续执行 D-S4b-2 崩溃恢复（此时 staged `export_log.csv` 已由复校证明完好且为真空操作 +0，后续任意 `escape_stop` / `max_bytes_stop` / `clean_finish` 均已通过复校，`_finalize_run` 按上述规则安全落盘）；
       - 任一缺失、非普通、`staged_export_log["relative_path"] != "export_log.csv"` 或内容不符 → `attest_staging_recheck(ledger, passed=False)` → 直接返回 `_finalize_run(stg_fd, last_committed_manifest, outcome=clean_finish(revisited_fatal_path=False, staging_recheck="failed"), ledger=ledger)` 的 `RunReport`（`lacks_cb` 为真时触发唯一不写例外保留磁盘 `fetch_fatal_error` 并返 `staging_recheck_failed`, `exit_code=1`；否则正常提交并返回 `staging_recheck_failed` 或按唯一优先级表处理 `commit_final` 失败）。
   - **执行 `.inflight.json` 崩溃恢复（D-S4b-2）**。

**D-S4b-1 验收判据**：
1. **归属/持锁、启动 I/O 路由、摘要绑定与首步 `begin_run` 钉（R12-Major #3 & R13-Major #3 & R13-Minor #1）**：无 `.staging_owner.json`、错 `seed`、错 `dest` 自指、`verify_owner_marker` 抛 `NotARegularFileError` / `RecursionError`（`status="startup_rejected"`）、**`.staging_owner.json` 为符号链接 / `PathEscapeError`（`status="staging_path_escape"`、`current_escape` 填充、零写入零删除且未调用 `begin_run`）**、或 `OSError(EIO)`（`status="os_error"`）、或失效/被换/被删 `lock_fd`（`boundary_lost`）→ 零写入零清扫、`exit_code=1` 并保留原异常诊断；`begin_run` 必为第一个账本调用；`begin_run` 后读取账本摘要不等于 `ledger.digest` → 零写入零删除 `startup_rejected`；`--skip-existing-verify` 撞带 `fetch_fatal_error` 账本时零写入拒启动。
2. **引导态递归守卫与写者崩溃残留恢复钉**：任意子目录出现未知文件/嵌套目录/完整 CSV → 零删除 `startup_rejected`；引导期 `fetch_manifest.json.<pid>.<hex>.tmp` / `.staging.lock.holder.<pid>.<hex>.tmp` / `export_log.csv.part.<pid>.<hex>.tmp` 崩溃残留 → 引导自愈成功；`export_log.csv` 触 `--max-bytes` → `.part` 已删、无 manifest、`status=="max_bytes"`；**引导期 `export_log.csv` 为非 UTF-8（`parse_export_log` 抛 `UnicodeDecodeError`）→ 零提交 manifest、`status=="startup_rejected"`、`exit_code==1`（R13-Major #3）**；**引导期 `export_log.csv` 通过大小预检后于流式拷贝中触 `MaxBytesExhausted` 且在试图 `unlink` 尚未发布的临时叶文件 `export_log.csv.part.<pid>.<hex>.tmp` 时遇 `OSError(EIO)` → 断言确实尝试 `unlink` 该 `.tmp` 叶、`manifest is None`、`status=="rollback_incomplete"`、`exit_code==1` 且同时保留主 `MaxBytesExhausted` 与 `rollback_errors` 中的 `EIO`（R10-Minor #1）**；**引导首份 manifest 提交在 `os.replace` 后目录 `full_fsync` 失败 → 经 `_commit_stock_checked` 立即停机（0 只 K 线拷贝）、返回 `status=="os_error"`、`exit_code==1`、单次重读反映盘上可见首份 `RunReport.manifest` 且 `notes` 含 `"commit_durability=uncertain; disk_changed=true"`（R10-Major #4）**；重读字节与 `log_res` 不符 → 拒提交首份 manifest。
3. **复校协同、旧账本早期逃逸与状态校验守卫钉**：(a) 欠复校时缺失/损坏/被改 `relative_path` 的 `staged_export_log` 触发 `staging_recheck_failed`（带 `committed_bytes` 时落盘，`lacks_cb=True` 时保留磁盘 fatal 且不崩）；(b) **旧账本早期 `export_log.csv` 逃逸**：无欠复校时先建基线并回填 `sum(files)+sel` 成功提交 `escape_stop`，有未过欠复校时安全保留磁盘 fatal 不崩；(c) 坏 `failures`/`inflight_rollbacks`/`committed_bytes` 或不合法/矛盾 `inflight_recovery_state`（含 `completed` + 缺标记但 `cursor` 比 `max(pre_refund_cursor, idx + 1)` 多推进 1 格、以及 **`phase="refunded"` 或 `phase="completed"` 携带非空 `inflight_recovery_state` 却缺少 `committed_bytes`**）在任何 `unlink` 与写入之前拒启动（`startup_rejected`, 0 删除 0 写入）。
4. **补拉 `export_log.csv` 计账钉**：相符即真 no-op（`committed_bytes` +0）；不欠复校时缺失/不符拒启动且不覆盖。

---

### D-S4b-2 · `.inflight.json` 校验、4 路径预检、幂等状态矩阵与 O2-F1 顺序屏障

1. **安全读取、单源形状校验与 3×3 幂等状态矩阵（§4-#7 + Finding #1, #2, #1-Major）**：
   - 经 `open_regular_probe(stg_fd, INFLIGHT, flags=os.O_RDONLY)` 探读 `.inflight.json`（注意：**先读盘上是否真有标记，再对照 `manifest.get("inflight_recovery_state")` 判矩阵**）：
     - `PathEscapeError` → 零删除，直接返回 `_finalize_run(stg_fd, last_committed_manifest, outcome=escape_stop("staging_path_escape", ...), ledger=ledger)` 的 `RunReport`（遵守未通过欠复校旧账本不写例外与强制 `partial` 投影）；
     - **`FileNotFoundError`**：判定为「`.inflight.json` 缺失」，直接进入下方 3×3 恢复矩阵「`.inflight.json` 缺失」列（不走 `os_error`）；
     - `NotARegularFileError` / 非 `S_ISREG` / 超 `INFLIGHT_MAX_BYTES`（`64 KiB`）/ JSON 解析失败 / 形状校验失败 → 零删除、保留现场，返回 `status="startup_rejected", exit_code=1`；
     - **其余未处理 `OSError`（排除上述 `FileNotFoundError` 与 `NotARegularFileError`，如打开或读取 `.inflight.json` 遇 `EIO`，R14-Major #3 & R15-Major #1）**：遵 §2.2 全局默认 I/O 停机不变量，零写入零删除、**完整保留 `.inflight.json`**，返回 `status="os_error", exit_code=1, manifest=last_committed_manifest`（保留原诊断与 `__notes__`）；
     - 若文件存在且为合法普通文件：流式读取至多 **`INFLIGHT_MAX_BYTES + 1` 字节**以确认 EOF——若 `len(raw_marker) > INFLIGHT_MAX_BYTES`（严禁对有界前缀截断静默解析）则直接零删除保留现场返 `status="startup_rejected", exit_code=1`；计算 `marker_digest = hashlib.sha256(raw_marker).hexdigest()`，执行全类型安全的**单源形状校验**（`set(marker) == set(INFLIGHT_FIELDS)`、合法 `code` 与 `market`、非 `bool` `universe_idx` 锚定 `universe[market][universe_idx] == code`、非空 `started_at`、`targets` 与 `parts` 各 2 条过 `split_relative_components`、basename 解析符合 `(code, "1m")` 与 `(code, "daily")`、且 `parts == [targets[0] + PART, targets[1] + PART]`）。
   - **持久幂等恢复状态键 `inflight_recovery_state` 形状**：
     ```jsonc
     "inflight_recovery_state": {
       "marker_digest": "<64位小写hex>",
       "phase": "refunded" | "completed",
       "tier": 1 | 3,
       "pre_refund_cursor": 12,
       "code": "600000.SH",
       "market": "SH",
       "universe_idx": 0
     }
     ```
   - **在途标记预删耐久化、恢复全绑定边界与嵌套祖先链 O2-F1 屏障（Critical #1, #2 & R7-Critical #1 & Major #2, #3）**：
     - **全叶节点根相对路径归一化纪律（R7-Major #2）**：凡 D-S4b-2 内涉及叶子探查之处（档 ② `open_regular_probe(chain_i[-1], leaf_i, flags=os.O_RDONLY)` 与 `os.stat`、4 路径预检 `parent_fd_under` + `os.lstat`、`_fence_inflight_marker_durable` 及 `parts` 删除），只要撞 `PathEscapeError` 或测得 `S_ISLNK`，**必须把 `exc.relative_path` 恢复为完整 staging 根相对路径**（`target_i`、`part_i` 或 `INFLIGHT`，绝不留裸基名 `leaf_i`）并设 `exc.escape_kind = "staging_path_escape"`，保留真实 `component=leaf` 与 `errno`，安全关闭已开 fd，保持零进一步删除后经 `_finalize_run` 落盘。
     - **`_fence_inflight_marker_durable(stg_fd, expected_marker_digest)`（R7-Critical #1，解决 `os.replace` 发布 `.inflight.json` 后根目录 sync 失败的断电窗口）**：
       1. 经 `open_regular_probe(stg_fd, INFLIGHT, flags=os.O_RDONLY)` 打开 `.inflight.json`（`PathEscapeError` 恢复 `relative_path=INFLIGHT`、`escape_kind="staging_path_escape"`），确认 `S_ISREG`、流式校验 `<= INFLIGHT_MAX_BYTES` 与 `sha256(raw) == expected_marker_digest`（缺失/非普通/不符 → 零删除返 `startup_rejected`）；
       2. 在该同一打开的 `marker_fd` 上调用 **`qmt_fsroot.full_fsync(marker_fd)`**（并在 `finally` 中通过 `_close_or_note` 关闭 `marker_fd`）；
       3. 在 `stg_fd` 上调用 **`qmt_fsroot.full_fsync(stg_fd)`** 将已验证 `.inflight.json` 的根目录项持久化到盘；
       若步骤 2/3 抛 `OSError`，立即终止（**零文件删除**，返回 `status="os_error", exit_code=1`）。
     - **`_assert_recovery_boundary(stg_fd, lock_fd, norm_stg_abs, *, expected_manifest_digest: str, expected_marker_digest: str | None, ...)`**：
       1. 复核 `assert_lock_still_held` 与 `assert_fd_still_at`（含可选 `src_abs_path`）；
       2. 单次调用 `_read_manifest_with_digest(stg_fd)` 确认 **`current_digest == expected_manifest_digest`**（`None` 或不相等 → 立即停止、零进一步删除、保留现场，返回 `status="startup_rejected", exit_code=1`；`PathEscapeError` → 零进一步删除、`staging_path_escape`）；
       3. **同步绑定在途标记摘要 / 持续缺席（Critical #2）**：
          - 当 `expected_marker_digest is not None` 时：经 `open_regular_probe(stg_fd, INFLIGHT, flags=os.O_RDONLY)`（`S_ISREG`、`INFLIGHT_MAX_BYTES` 上限、`_close_or_note` 关 fd）流式重读 `.inflight.json` 并确认 **`hashlib.sha256(raw).hexdigest() == expected_marker_digest`**（`PathEscapeError` → 零进一步删除走 `staging_path_escape`；缺失/非普通/摘要不符 → 零进一步删除、保留现盘 `.inflight.json`，返回 `status="startup_rejected", exit_code=1`）；
          - 当 `expected_marker_digest is None`（用于 `completed` 缺标记分支清除 `inflight_recovery_state = None` 前）时：调用自 `qmt_fetch` 导入的 `probe_inflight_marker(stg_fd)` 确认 **`probe == "absent"`**（若标记重现或探针失败，将任何 `probe_exc` 记入 `notes`，零写入返 `status="startup_rejected", exit_code=1`）。
     - **全父链走查原语 `_walk_parent_chain_for_recovery(stg_fd, relpath)` & 缺席屏障 `_sync_target_absence_barrier(stg_fd, target_rel, *, do_unlink: bool, assert_before_unlink)`（Major #2 & #3）**：
       - 走查 `comps = split_relative_components(relpath)` 的所有父目录分量 `comps[:-1]`，从 `stg_fd` 出发记录整条打开的目录 fd 链 `chain = [stg_fd, d0_fd, ...]`（`finally` 中经 `_close_or_note` 仅关闭新打开的子目录 fd `chain[1:]`，绝不关 `stg_fd`）。
       - **显式 `PathEscapeError` 转换（Major #3）**：当 `os.open(d, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=cur)` 遇到 `OSError` 且 `e.errno in (errno.ELOOP, errno.ENOTDIR)`（对齐 `qmt_fsroot._raise_walk_error` `backend/qmt_fsroot.py:179-191`），**必须显式构造并抛出 `PathEscapeError(relative_path=relpath, component=d, errno=e.errno)`** 且设 **`exc.escape_kind = "staging_path_escape"`**（绝不原样抛出裸 `OSError`）。
       - **逐级自底向上全父链 `full_fsync`（Major #2）**：
         - 若走查中间目录时遇 `FileNotFoundError`：停止继续下钻，在 **`reversed(chain)` 的每一层已存在目录 fd** 上依次执行 **`qmt_fsroot.full_fsync(dir_fd)`**（例如 `a/b/c/stock.csv` 中 `c` 缺失而 `a`、`b` 存在时，依次 `full_fsync` `b`、`a` 与 `stg_fd`，确证整条祖先路径每一级目录项均持久）；
         - 若全部父分量存在：当 `do_unlink=True`（首次 Tier ①/③）时，**在已拿到末级父目录 `chain[-1]` 之后、`os.unlink(leaf, dir_fd=chain[-1])` 正前方**调用 `assert_before_unlink()`（即 `_assert_recovery_boundary`，Critical #1/#2），再执行 `os.unlink(leaf, dir_fd=chain[-1])`（容忍 `FileNotFoundError`，O4-F4）；随后（无论 `do_unlink` 真假）对 **`reversed(chain)` 的全部目录 fd** 依次执行 **`qmt_fsroot.full_fsync(dir_fd)`**。
   - **严格闭合的 3×3 状态矩阵（先于任何 Tier ①/②/③ 分流与路径门）**：

     | `manifest["inflight_recovery_state"]` | `.inflight.json` 缺失 | `.inflight.json` 存在且 `digest == state.marker_digest` | `.inflight.json` 存在且 `digest != state.marker_digest` |
     |---|---|---|---|
     | **`None` / 缺省** | 无需恢复，直接跳过 | **进入首次恢复分流**（见下文第 2 步） | （同左，首次恢复） |
     | **`phase == "completed"`** | **双边界摘要/缺席校验 + 同步标记缺失后清理状态**：调 `_assert_recovery_boundary(..., expected_manifest_digest=ledger.digest, expected_marker_digest=None)`；执行 `full_fsync(stg_fd)` 确证缺失已落盘；经 `_commit_stock_checked(..., preflight=lambda: _assert_recovery_boundary(..., expected_manifest_digest=ledger.digest, expected_marker_digest=None))`（以双边界缺失校验为紧贴 `commit_stock` 前的最后一道前置门）清 `inflight_recovery_state = None`（`committed_bytes` 已在启动期通过强制校验）；更新 `last_committed_manifest`；按 `state["tier"]` 如实填回 `RunReport.inflight_recovered["tier"]`；不重复递增任何计数 | **重放交叉校验 + 标记耐久前置 + 全链边界重验 + 4 路径预检 + 全父链同步 + 删标记收口（Critical #1, #2 & R7）**：① **零删除前先交叉校验**：`state["code"] == marker["code"]`、`state["market"]`/`state["universe_idx"]` 一致，且已在 D-S4b-1 通过 `state["code"]` 缺席、必需 `committed_bytes` 与严格等式阶段可达性不变量；② **4 路径（`targets`/`parts`）`parent_fd_under` + `os.lstat` 预检**：遇逃逸/`S_ISLNK` → 恢复完整路径、零删除走 `staging_path_escape`；遇非普通对象 → 零删除返 `startup_rejected`；**若任意 `targets[i]` 在磁盘上仍存在（O2-F1 屏障后终文件重现冲突）→ 零删除、保留 `.inflight.json`、绝不重删，返回 `status="startup_rejected", exit_code=1`**；③ 调 `_fence_inflight_marker_durable(stg_fd, marker_digest)` 确证 `.inflight.json` 持久落盘，再清理可能残留的 `parts[0]`、`parts[1]`（每条在获取 `(pfd, leaf)` 后、实际 `os.unlink` 正前方调 `_assert_recovery_boundary(..., expected_manifest_digest=ledger.digest, expected_marker_digest=marker_digest)`），对 `targets[0]`、`targets[1]` 执行 `_sync_target_absence_barrier(..., do_unlink=False)`（含全父链自底向上及 `stg_fd` 的 `full_fsync`，钉牢缺失子树与 `fetch_manifest.json` 根目录项）；④ **删 `.inflight.json` 正前方再次调 `_assert_recovery_boundary(..., expected_manifest_digest=ledger.digest, expected_marker_digest=marker_digest)`** → `remove_inflight_marker(stg_fd, full_sync=True)` → 经 `_commit_stock_checked(..., preflight=lambda: _assert_recovery_boundary(..., expected_manifest_digest=ledger.digest, expected_marker_digest=None))` 清 `inflight_recovery_state = None`（更新 `last_committed_manifest` 与 `ledger.digest`）；按 `state["tier"]` 填回 `RunReport.inflight_recovered["tier"]`；绝不重计 `inflight_rollbacks`/`failures` | **不可能/矛盾态 → fail-closed**：零删除、保留现场，返回 `status="startup_rejected", exit_code=1` |
     | **`phase == "refunded"`**（仅档 ③ 第 3 次 Commit 1 后留存） | **不可能/矛盾态 → fail-closed**：标记在 Commit 2 完成前消失，绝不静默丢掉第 3 次 failure，返回 `status="startup_rejected", exit_code=1` | **重放交叉校验 + 标记耐久前置 + 全链边界重验 + 4 路径预检 + 续接档 ③ Commit 2（Critical #1, #2 & R7 & R10-Major #2 & R11-Major #2）**：① **零删除前先交叉校验**：`state["code"] == marker["code"]`、`state["market"]`/`state["universe_idx"]` 一致、`state["tier"] == 3`，且 D-S4b-1 已通过 `refunded` 专属计数/游标/必需 `committed_bytes` 与 `files`/`pool_order` 缺席校验；② 同上执行 4 路径预检（含**若任意 `targets[i]` 仍存在于磁盘则零删除、绝不重删、保留 `.inflight.json` 并返 `status="startup_rejected", exit_code=1`**）；③ 调 `_fence_inflight_marker_durable(stg_fd, marker_digest)`，再清理残余 `parts[0]`、`parts[1]`（每条在获取 `(pfd, leaf)` 后、`os.unlink` 正前方调 `_assert_recovery_boundary(..., expected_manifest_digest=ledger.digest, expected_marker_digest=marker_digest)`），并对 `targets[0]`、`targets[1]` 执行 `_sync_target_absence_barrier(..., do_unlink=False)`（全父链 + `stg_fd` `full_fsync`）；④ **将 `_assert_recovery_boundary(..., expected_manifest_digest=ledger.digest, expected_marker_digest=marker_digest)` 作为 `preflight` 传入 `_commit_stock_checked`（紧贴 Commit 2 调用正前方的最后一道检查）** 执行 Commit 2（写 `failures` `fetch_interrupted_rollback`、`attempts += 1`、`cursor = max(pre_refund_cursor, idx + 1)`、`phase = "completed"`、`"tier": 3`，更新 `last_committed_manifest`）→ **删 `.inflight.json` 正前方再次调 `_assert_recovery_boundary(..., expected_manifest_digest=ledger.digest, expected_marker_digest=marker_digest)`（验证最新已推进 `ledger.digest` 与 marker 摘要）** → `remove_inflight_marker(..., full_sync=True)` → 经 `_commit_stock_checked(..., preflight=lambda: _assert_recovery_boundary(..., expected_manifest_digest=ledger.digest, expected_marker_digest=None))` 清 `inflight_recovery_state = None`（更新 `last_committed_manifest`）；`RunReport.inflight_recovered["tier"] = 3`；排除出本轮重试 | **不可能/矛盾态 → fail-closed**：零删除、保留现场，返回 `status="startup_rejected", exit_code=1` |

     注：若 `phase == "completed"` 分支对应的 `inflight_rollbacks.get(f"{market}:{universe_idx}", 0) >= 3` 且已为本张标记记录了 `fetch_interrupted_rollback`，同样将其排除出本轮 `plan_batch` 重试队列。

2. **首次恢复分流（仅当 `state is None` 且 `.inflight.json` 存在时进入）**：
   - **授权路径与入池锚点一致闸（Finding #1 & R10-Major #1）**：
     - 从 `manifest["files"]` 提取 `code` 记录 `rec_1m`、`rec_daily`，并提取 `pool_order` 中 `code` 的全部条目：
       - 若恰存在 2 条记录，**必须同时满足**：① `[rec_1m["relative_path"], rec_daily["relative_path"]] == marker["targets"]`；② `manifest["pool_order"][marker_market]` 中存在精确锚点 `{"code": code, "universe_idx": marker["universe_idx"]}`，且三层 `pool_order` 中不存在 `code` 的任何其它索引或跨市场条目；任一不符 → **先于档 ②/③ 任何删除，保留 `.inflight.json` 与盘上终文件**，返回 `status="startup_rejected", exit_code=1`；
       - 若无记录，要求三层 `pool_order` 均不含 `code`，且 `targets[0]` 为精确 2 分量 `["1分钟K线_前复权", <basename>]`、`targets[1]` 为 `["日K线_前复权", <basename>]`；否则零删除拒启动。
   - **档 ②（已提交且两文件完好 —— 持 fd 贯穿删标记 + 先重算再从根重走 + 终门重验账本与标记，Critical #1, #2 & R7-Major #1, #2 & Minor #1）**：
     - 仅当 `rec_1m` 与 `rec_daily` 均存在时尝试档 ②，在一个受控 `finally` 清理上下文中保持两条目标的**完整父链 `chain_i = [stg_fd, d0_fd, ...]`（含根目录 `stg_fd`，与 `_walk_parent_chain_for_recovery` 及自底向上 `full_fsync` 完全一致；`finally` 中仅关闭新增子目录 fd `chain_i[1:]`，绝不关闭 `stg_fd`）与打开的文件描述符 `file_fd_i` 全程处于打开状态，直到 `remove_inflight_marker` 执行完成或中止后才关闭**：
       1. 对两对 `(target_i, rec_i)`：经带 `PathEscapeError` 转换的 `_walk_parent_chain_for_recovery(stg_fd, target_i)` 获取 `(chain_i, leaf_i)`，再调 `file_fd_i, st_i = open_regular_probe(chain_i[-1], leaf_i, flags=os.O_RDONLY)`（必须使用关键字参数 `flags=os.O_RDONLY`；若任一撞 `PathEscapeError` 或 `S_ISLNK`，按叶节点归一化纪律恢复 **`exc.relative_path = target_i`**、`exc.escape_kind = "staging_path_escape"`，关闭已开 fd、零删除、经 `_finalize_run` 收尾）；
       2. 在该**同一 `file_fd_i`** 上核验 `stat.S_ISREG(st_i.st_mode)` 并流式计算 `n_bytes` 与 `sha256`：若任一路径 `FileNotFoundError`、非普通文件、或 `n_bytes != rec_i["bytes"]` / `sha256 != rec_i["sha256"]` → 退出上下文（关闭全部已开 fd），**转为进入档 ③**；
       3. 两文件初检均通过后，对每个 `(target_i, rec_i, chain_i, leaf_i, file_fd_i, st_i)`：
          - 调 `_assert_recovery_boundary(..., expected_manifest_digest=ledger.digest, expected_marker_digest=marker_digest)` → 在**同一 `file_fd_i`** 执行 `qmt_fsroot.full_fsync(file_fd_i)`；
          - 在**仍然打开的同一 `file_fd_i`** 上执行 `os.lseek(file_fd_i, 0, os.SEEK_SET)`、验证 `stat.S_ISREG(os.fstat(file_fd_i).st_mode)` 且流式重算 `n_bytes`/`sha256 == rec_i`（捕获就地覆写），并先用 `os.stat(leaf_i, dir_fd=chain_i[-1], follow_symlinks=False)` 分流判定叶节点身份（R11-Major #4）：
            - 若测得 `stat.S_ISLNK(st_after.st_mode)`（或捕获 `PathEscapeError`）：立即构造/归一化 `PathEscapeError(relative_path=target_i, component=leaf_i, errno=errno.ELOOP)`、设 `escape_kind = "staging_path_escape"`，保留 `.inflight.json` 与关闭已开 fd，并直接返回 `_finalize_run(..., outcome=escape_stop("staging_path_escape", ...), ledger=ledger)` 的 `RunReport`；
            - 仅当非符号链接时：若遇 `FileNotFoundError`、非 `S_ISREG` 或 `(st_after.st_dev, st_after.st_ino) != (st_i.st_dev, st_i.st_ino)` → 零删除、保留 `.inflight.json`、关闭已开 fd，返回 `status="startup_rejected", exit_code=1`；
          - **自底向上同步整条父链**：`for dir_fd in reversed(chain_i): qmt_fsroot.full_fsync(dir_fd)`（覆盖全部中间祖先及 `stg_fd` 对 `fetch_manifest.json` 的根目录项）；
       4. **严格终门序列（仍持有双 `file_fd_i` 与全父链打开，R7-Major #1 & #2）**：
          - **第 1 步（持 fd 全量重算哈希）**：对仍在手上的双 `file_fd_i` 执行 `os.lseek(file_fd_i, 0, os.SEEK_SET)` + `fstat` + 流式校验 `n_bytes`/`sha256 == rec_i`（拦截就地同 inode 等长覆写，不符 → 返回 `startup_rejected`，**完整保留 `.inflight.json`**）；
          - **第 2 步（从 `stg_fd` 重新完整走查两条路径并逐级比对祖先目录与叶节点身份，R8-Minor #1）**：经 `_walk_parent_chain_for_recovery(stg_fd, target_i)` 获取 `fresh_chain_i` 与 `leaf_i`，再对终文件执行 `os.stat(leaf_i, dir_fd=fresh_chain_i[-1], follow_symlinks=False)`（在 `finally` 中通过 `_close_or_note` 关 `fresh_chain_i[1:]`）：**必须同时满足 `len(fresh_chain_i) == len(chain_i)`、链上每一对祖先目录 `(old_dir_fd, fresh_dir_fd)` 的 `(os.fstat(fd).st_dev, os.fstat(fd).st_ino)` 完全一致、以及终文件 `(st_rewalk.st_dev, st_rewalk.st_ino) == (st_i.st_dev, st_i.st_ino)`**（若任一祖先目录被替换——即使原叶节点 inode 被移入新目录——或目标已失附着，一律返回 `startup_rejected`，**完整保留 `.inflight.json`**；若撞 `S_ISLNK`/逃逸 → 恢复完整 `relative_path = target_i`、`escape_kind="staging_path_escape"`，**完整保留 `.inflight.json`** 后 `_finalize_run`）；
          - **第 3 步（紧邻删标记前的最后一道终门）**：**把 `_assert_recovery_boundary(..., expected_manifest_digest=ledger.digest, expected_marker_digest=marker_digest)` 作为 `remove_inflight_marker` 正前方的最后一次校验**（拦截前述重算或重走期间发生的账本或 `.inflight.json` 替换）；
       5. 仍持有全部打开 fd 调用 `remove_inflight_marker(stg_fd, full_sync=True)`（`finally` 中经 `_close_or_note` 关闭双 `file_fd_i` 与 `chain_i[1:]`）。**保证范围边界（Minor #1 & R14-Major #3 & R15-Major #1/#2 & R16-Minor #1）**：以上 ①–④ 全部预删检查与屏障失败均保证 **`.inflight.json` 完整保留**；①–④ 期间凡遭遇**未由上述各步专门分流（保留：初检缺失/非普通退档 ③、复查缺失/非普通返 `startup_rejected`、锁/fd I/O 返 `boundary_lost`、`PathEscapeError`/`S_ISLNK` 返 `staging_path_escape`）的其余 `OSError`**（例如 `full_fsync(file_fd_i)`、`os.lseek`/读重算、或祖先链 `full_fsync(dir_fd)` 遇 `EIO`），在 `finally` 安全关闭已开 `file_fd_i` 与 `chain_i[1:]` 后遵 §2.2 全局默认 I/O 停机不变量：**零进一步删除/提交/退款、完整保留 `.inflight.json`**，返回 `status="os_error", exit_code=1, manifest=last_committed_manifest`；若步骤 ⑤（及同适用 §2.2 的档 ①/③/重放删标记步骤）已执行 `os.unlink(INFLIGHT)` 而紧随的删后 `full_fsync(stg_fd)` 抛 `OSError`，依 §2.2 统一规则：`remove_inflight_marker` 附注 `marker_deletion_durability=uncertain`，不重建标记亦不清除 `inflight_recovery_state`，S4b 直接返回 `status="os_error", exit_code=1` 并采集进 `RunReport.notes`；若 `os.unlink(INFLIGHT)` 自身因**非 `FileNotFoundError` 的其它 `OSError`** 失败，则**不**附该 note 且保留盘上现存的 `.inflight.json`（若仍在盘；`FileNotFoundError` 依 §1.2 第 2 项容忍并直接返回）。
   - **档 ①（无记录）与 档 ③（有记录但未过档 ②）**：
     1. **旧账本档 ③ 前置拦截（Finding #5）**：若为档 ③ 且 `"committed_bytes" not in manifest`，**先于任何删除**返回 `status="startup_rejected", exit_code=1`（R5）。
     2. **4 路径全量预检 → 档 ③ 破坏前遗留重叠对账 → 预删在途标记耐久性屏障（Finding #1 & R7-Critical #1 & R7-Major #2 & R8-Major #1）**：
        - 先逐一经 `parent_fd_under` + `os.lstat` 检查 `targets[0], targets[1], parts[0], parts[1]`（容忍父目录或叶子 `FileNotFoundError`）：
          - 任一撞 `PathEscapeError` 或叶子 `S_ISLNK` → 恢复完整根相对 `relative_path`（`target_i` 或 `part_i`）并设 `escape_kind = "staging_path_escape"`，立即关闭全部已打开 `pfd`，**零删除、保留 `.inflight.json`**，并直接返回 `_finalize_run(..., outcome=escape_stop("staging_path_escape", ...), ledger=ledger)` 的 `RunReport`；
          - 任一为目录/FIFO/socket 等非普通对象 → 立即关闭全部已打开 `pfd`，**零删除、保留 `.inflight.json`**，返回 `status="startup_rejected", exit_code=1`；
        - **档 ③ 破坏前遗留 `pool_order`+`files`+`failures` 重叠独立对账提交（R8-Major #1）**：严格在上面 R5 `committed_bytes` 检查与 4 路径预检**均已通过之后**、且在 `_fence_inflight_marker_durable` 与首次 `os.unlink` **之前**——若当前为档 ③ 且 `code` 仍出现在 `manifest.get("failures", [])` 中（`attempts` 为任意值含已耗尽的 `2`）：
          1. 在该股仍持有 `pool_order` 与 2 条 `files` 自证成功记录（满足 `qmt_manifest.py:1741-1756`）的前提下，将 `_assert_recovery_boundary(..., expected_manifest_digest=ledger.digest, expected_marker_digest=marker_digest)` 作为 `preflight` 传入 `_commit_stock_checked(..., recovery=None, preflight=...)` 执行独立对账提交，从 `failures` 移出 `code` 并（若尚未在 `batches` 历史中）按 D-S4b-4 第 1 步同款可选历史 `quota` 溯源规则追加对账 `batches` 条目；
          2. 立即更新 `manifest`、`last_committed_manifest = copy.deepcopy(manifest)`，并将后续所有 `_assert_recovery_boundary` 重绑至更新后的最新 **`ledger.digest`**（从而在随后档 ③ 退款摘池后不被遗留 `attempts=2` 条目永久困死）。
        - **首次 `os.unlink` 之前先行持久化授权凭据（R7-Critical #1）**：调用 `_fence_inflight_marker_durable(stg_fd, marker_digest)`（`full_fsync(marker_fd)` + `full_fsync(stg_fd)`），确保 `.inflight.json` 及其根目录项在任何已提交文件被删除之前已达磁盘耐久；随后立即调 `_assert_recovery_boundary(..., expected_manifest_digest=ledger.digest, expected_marker_digest=marker_digest)`。
     3. **逐条独立边界重验删除 + 全父链祖先 O2-F1 顺序屏障（Critical #1, #2 & Major #2, #3）**：
        - 依次对 `targets[0]` 与 `targets[1]` 调用 `_sync_target_absence_barrier(stg_fd, target, do_unlink=True, assert_before_unlink=...)`：每条在取得末级父目录后、实际 `os.unlink(leaf)` **正前方**都独立调用一次 `_assert_recovery_boundary(..., expected_manifest_digest=ledger.digest, expected_marker_digest=marker_digest)`（防第 1 个 target `full_fsync` 期间账本或标记被调包后继续删第 2 个 target），并随后自底向上对 `reversed(chain)` 每一级已存在祖先目录 fd（直到 `stg_fd`）执行 `qmt_fsroot.full_fsync`；
        - 依次对 `parts[0]` 与 `parts[1]` 打开父目录（若父目录存在且叶存在则在实际 `os.unlink(leaf, dir_fd=pfd)` **正前方**独立调用 `_assert_recovery_boundary(..., expected_manifest_digest=ledger.digest, expected_marker_digest=marker_digest)`；容忍 `FileNotFoundError`，豁免 `.part` 目录 `fsync`；撞逃逸均归一化为完整 `part_i`），关闭 `pfd`；
        - 删除/同步途中撞 `PathEscapeError` → 停止后续动作、保留 `.inflight.json` 并直接返回 `_finalize_run(..., outcome=escape_stop("staging_path_escape", ...), ledger=ledger)` 的 `RunReport`；
        - **`targets`/`parts` 的 `os.unlink` 或全父链祖先 `full_fsync` 遇未由专用门处理的 `OSError`（如 `EIO`，明确让位于上述 `assert_lock_still_held`/`assert_fd_still_at` 的 `boundary_lost`、`_assert_recovery_boundary` 的 `startup_rejected`、`FileNotFoundError` 容错与 `PathEscapeError`；本步骤其余未处理的 `OSError` 按 §2.2 全局默认条款同口径停机，R13-Major #3 & R16-Major #1 & R17-Major #1）**：立即终止（**零进一步删除、零恢复 `_commit_stock_checked`、零 `budget.refund`、完整保留 `.inflight.json`**），返回 `status="os_error", exit_code=1, manifest=last_committed_manifest` 并保留原异常诊断与 `__notes__`。
     4. **唯一终门双摘要重验后提交 manifest（`rb_key = f"{market}:{universe_idx}"`，R10-Major #2 & #4 & R11-Major #2）**：
        - `new_count = rollbacks.get(rb_key, 0) + 1`；
        - **每一次依赖现存 `.inflight.json` 的恢复提交都必须把 `_assert_recovery_boundary(..., expected_manifest_digest=ledger.digest, expected_marker_digest=marker_digest)` 作为 `preflight` 参数传入 `_commit_stock_checked(..., preflight=...)`**（作为紧贴 `commit_stock` 调用正前方的**唯一且最后一道**前置检查，不再在其后再做额外锁/fd 校验），以拦截末次 target sync / parts 清理之后至提交正前方的标记或账本掉包：
          - **档 ①（`new_count < 3`）**：`_commit_stock_checked(..., recovery=None, preflight=...)` 写 `inflight_rollbacks[rb_key] = new_count`、`inflight_recovery_state = {..., "phase": "completed", "tier": 1, "pre_refund_cursor": old_cursor}`（若 `last_committed_manifest` 缺 `committed_bytes` 按 `sum(files)+sel` 补全）；
          - **档 ①（`new_count >= 3`）**：`_commit_stock_checked(..., recovery=None, preflight=...)` 写 `inflight_rollbacks[rb_key] = new_count`、记 `failures`（`reason="fetch_interrupted_rollback"`, `attempts += 1`）、推进 `cursor[market] = max(old_cursor, idx + 1)`、`inflight_recovery_state = {..., "phase": "completed", "tier": 1, "pre_refund_cursor": old_cursor}`（若 `last_committed_manifest` 缺 `committed_bytes` 按 `sum(files)+sel` 补全）；
          - **档 ③（`new_count < 3`）**：`_commit_stock_checked(..., recovery=RecoveryScope(code, market, idx), preflight=...)` 移除 `code` 的 2 条 `files` 与 `pool_order` 条目、置 `cursor[market] = min(old_cursor, idx)`、精确退还 `committed_bytes = ob - removed_bytes`、写 `inflight_rollbacks[rb_key] = new_count` 与 `inflight_recovery_state = {..., "phase": "completed", "tier": 3, "pre_refund_cursor": old_cursor}`；**提交成功后再调 `budget.refund(removed_bytes)`**；
          - **档 ③（`new_count >= 3`，两步原子提交）**：
            - Commit 1（`recovery=RecoveryScope(...)`）：经 `_commit_stock_checked(..., preflight=...)` 移除 `code` 条目、`cursor[market] = min(old_cursor, idx)`、精确退还 `committed_bytes = ob - removed_bytes`、写 `inflight_rollbacks[rb_key] = new_count` 与 `inflight_recovery_state = {..., "phase": "refunded", "tier": 3, "pre_refund_cursor": old_cursor}`；**Commit 1 成功后再调 `budget.refund(removed_bytes)`**（更新 `last_committed_manifest` 与 `ledger.digest`）；
            - Commit 2（`recovery=None`）：同样经 `_commit_stock_checked(..., preflight=lambda: _assert_recovery_boundary(..., expected_manifest_digest=ledger.digest, expected_marker_digest=marker_digest))`（以 Commit 1 推进后的新 `ledger.digest` 与原 `marker_digest` 作为紧贴 `commit_stock` 前的唯一最终检查）写 `failures`（`reason="fetch_interrupted_rollback"`, `attempts += 1`）、置 `cursor[market] = max(old_cursor, idx + 1)`、`inflight_recovery_state.phase = "completed"`（保持 `"tier": 3`）；
        - 以上每次 `_commit_stock_checked` 成功后立即同步更新 `last_committed_manifest = copy.deepcopy(manifest)`；任一失败则由 `_commit_stock_checked` 立即停机并做单次盘面重读对照（零后续退款、零删标记）。
     5. **全边界重验（账本 + 标记）+ 高强度删标记 + 清除恢复状态（Critical #1, #2 & 已拍板：5A）**：
        - **删 `.inflight.json` 正前方**调用 `_assert_recovery_boundary(..., expected_manifest_digest=ledger.digest, expected_marker_digest=marker_digest)`（同时核验最新 `ledger.digest` 与原 `marker_digest`），再调用 `remove_inflight_marker(stg_fd, full_sync=True)`（`os.unlink(INFLIGHT)` + `qmt_fsroot.full_fsync(stg_fd)`）；
        - 经 `_commit_stock_checked(..., preflight=lambda: _assert_recovery_boundary(..., expected_manifest_digest=ledger.digest, expected_marker_digest=None))` 将 `inflight_recovery_state` 置为 `None`（并确保 `committed_bytes` 已设置，更新 `last_committed_manifest`）；

**D-S4b-2 验收判据**：
1. **O2-F1 全序列双向顺序屏障、预删标记持久化、全级祖先链同步与重现冲突钉（§4-#17，Finding #13 & R7-Critical #1）**：在 **`qmt_fsroot` 接口层**（打桩记录 `os.unlink`、`qmt_fsroot.full_fsync`、`commit_stock`、禁止探测 `fcntl.F_FULLFSYNC` 或 `pytest.skip`），① **发布期 sync 失败后的修复级联回滚（R7-Critical #1）**：构造 tracked 股一条已损另一条完好且 `.inflight.json` 经 `os.replace` 发布但根目录 `full_fsync` 曾失败的现场，断言重启走档 ③ 时 **`full_fsync(marker_fd)` → `full_fsync(stg_fd)` 严格早于首次 `os.unlink(target_0)`**，且向该预删标记持久化屏障注入 `OSError` 时 **0 次文件删除（完好终文件与 `.inflight.json` 均完整保留）**；② 断言档 ① 与档 ③ 严格满足完整事件序列：**标记持久化 → 两个 target 的 `unlink(target_i)` 均已完成且两个 target 各自父目录链 fd 的 `full_fsync` 均已发生在对应 `unlink` 之后且早于第一次恢复 `commit_stock` → `commit_stock` → `unlink(INFLIGHT)` → `full_fsync(stg_fd)`**；③ **多层嵌套路径缺父目录（Major #2）**：构造深于一层目录的 tracked 路径 `a/b/c/stock.csv` 并移除 `c`（保留 `a` 与 `b`），断言恢复与重放均在恢复 `commit_stock` 与 `unlink(INFLIGHT)` 之前依次对 **`b`、`a` 与 `stg_fd`** 调用了 `qmt_fsroot.full_fsync`；④ **走查中间父目录替换逃逸（Major #3）**：在 4 路径预检通过后、`_sync_target_absence_barrier` 走查前把父目录换成符号链接 → 必须转换抛出 `PathEscapeError`（`staging_path_escape`）、保留 `.inflight.json`，且重启强制触发 P2-F3 全量复校；⑤ 断言 **`fetch_manifest.json` 仅过 `os.replace` 而目录 `full_fsync` 失败后重启**：档 ②（持 fd 验证、`full_fsync(file_fd)`、重算、`full_fsync(parent_chain)`、从根重走、终门双摘要复验）与 `completed` 重放（全父链 `full_fsync`）均在 **`unlink(INFLIGHT)` 之前** 完成对应预删耐久屏障、并在删后保留 `full_fsync(stg_fd)`；向预删屏障注入异常时 **`.inflight.json` 必须完整保留不被删除**；⑥ **`remove_inflight_marker` 阶段区分（Minor #1）**：分别测试 `os.unlink(INFLIGHT)` 抛 `OSError`（`notes` **不含** `marker_deletion_durability=uncertain` 且标记留在盘上）与 `os.unlink` 成功后 `full_fsync(stg_fd)` 抛 `OSError`（由 `remove_inflight_marker` 附带 `marker_deletion_durability=uncertain` 进 `notes`）；⑦ 断言在耐久完成 `refunded` 或 `completed` 恢复提交后若在删标记前于磁盘上**重新出现任一 `targets[i]`（O2-F1 终文件重现冲突）**，重放必须立刻拒启动（`status="startup_rejected", exit_code=1`），**0 次删除且 `.inflight.json` 完整保留**（绝不二次删 target）；⑧ 覆盖「一个 target 已缺 `ENOENT` 但其父目录仍存在」仍对其父目录链 `full_fsync` 的重放场景。
2. **全点账本/标记双向摘要绑定、档 ② 重走全祖先身份比对、叶路径保真、入池锚点门、提交前防调包与遗留重叠档 ③ 对账钉（R7-Major #1, #2 & R8-Major #1 & R8-Minor #1 & R10-Major #1, #2）**：(a) **每次 `unlink` 间账本调包（Critical #1）**：在 `targets[0]` 的目录 `full_fsync` 期间把磁盘 `fetch_manifest.json` 调包为另一份合法账本 → **`targets[1]`、`parts[0]`、`parts[1]` 与 `.inflight.json` 全部零删除，返回 `startup_rejected`**；(b) **在途标记调包（含末次 sync 后提交前调包）与缺失分支重现（Critical #2 & R10-Major #2）**：分别在预删同步期间调包 `.inflight.json`、**在末次 `target[1]` 父链 `full_fsync` 期间（且 `parts` 已不在盘上时）调包 `.inflight.json`**、以及**`refunded` 重放 Commit 2 正前方调包 `.inflight.json`** → 均拦截于 `_assert_recovery_boundary`，**0 次恢复 `commit_stock` 调用**、返回 `startup_rejected` 且保留新标记；并在 `completed` + 缺标记分支清空状态前重植 `.inflight.json`（零写入返回 `startup_rejected`）；(c) **档 ② 同 inode 覆写、祖先目录替换移入原 inode、同步期叶符号链接替换与重算期标记调包（R7-Major #1 & R8-Minor #1 & R11-Major #4）**：分别注入 ① 同 inode 就地等长覆写、② 预删同步期间**替换任一祖先目录并将原文件 inode 移入替换目录**（被 `fresh_chain_i` 与 `chain_i` 祖先 `(st_dev, st_ino)` 逐级比对截获）、③ **最终流式重算哈希期间调包 `.inflight.json`**（被最后一道 `_assert_recovery_boundary` 截获）→ 三者均返 `startup_rejected` 且保留现场标记；**④ 在第 3 步 `full_fsync(file_fd_i)` 期间把 `leaf_i` 替换为符号链接 → 先判 `S_ISLNK`（不被 inode 不等吞并为 `startup_rejected`），保留 `.inflight.json` 并返回 `status="staging_path_escape"`，且 `fetch_fatal_error.relative_path` 为完整 `target_i` 根相对路径**；(d) **档 ② 嵌套叶节点符号链接全路径保真（R7-Major #2）**：在嵌套 `targets[i]`（如 `1分钟K线_前复权/...`）植入符号链接触发档 ② `open_regular_probe` 撞 `PathEscapeError` → `fetch_fatal_error.relative_path` 必为完整根相对路径而非基名；随后恢复正确字节重跑 → 过 P2-F3、经档 ② 删标记并正确复探嵌套路径清掉粘性 fatal；(e) **遗留 `pool_order`+`files`+`failures(attempts=2)` 重叠股触发 `rollback_count < 3` 档 ③（R8-Major #1）**：验证 R5/4 路径预检后、档 ③ 删文件前先独立对账移出 `failures` 并补入 `batches`、重绑 `ledger.digest`，随后完成档 ③ 退还与游标回退，同次运行经 `plan_batch` 成功重拉恢复而不被永久困死（同一重叠发生在无 `committed_bytes` 旧账本时仍走 R5 零写入拒启动）；(f) **重放 `tier` 如实还原（R7-Minor #1）**：分别对档 ① 与档 ③ 触发崩于删标记前的 `completed` / `refunded` 重放 → `RunReport.inflight_recovered["tier"]` 精确还原为 `1` 或 `3`；(g) 第 4 条路径（`parts[1]`）被换符号链接或目录 → 前 3 条与标记 100% 保留；(h) tracked 股路径与 `.inflight.json` 不匹配 → 零删除拒启动；**(i) `source_snapshot["universe"]` 重复代码端到端拦截与冗余 `pool_order` 锚点闸隔离单测（R10-Major #1 & R11-Major #1）**：① **端到端**：`manifest["source_snapshot"]["universe"]` 含重复代码（如 `["600000.SH", "600000.SH"]`）且盘上有对应 `.inflight.json` 与完好终文件 → 启动即拒（`startup_rejected`、零写入零删除），断言完好终文件与 `.inflight.json` 完整留存；② **隔离单测冗余锚点闸**：通过直接调用恢复分支或受控注入绕过启动去重校验（传入股 `A` 入池于 `universe_idx=0`、`targets[0]` 缺失、`targets[1]` 完好，而 `.inflight.json` 声称 `universe_idx=1`）→ 在**任何 `os.unlink` 之前**遭入池锚点闸拒绝（`startup_rejected`），**断言完好的 `targets[1]` 与 `.inflight.json` 完整保留未被删除**；(j) 合法非规范化 tracked 股走档 ③ Commit 1 后崩于删标记前 → 重放识别 `inflight_recovery_state` 不触发未跟踪布局闸而顺利完成收口。
3. **3×3 幂等状态矩阵全覆盖、独立恢复提交失败、恢复与读取 `EIO`、标记精确上限与矛盾态拒绝钉（R10-Major #4 & R13-Major #2/#3 & R14-Major #2/#3 & Suggestion）**：分别测试 Commit 1 后重跑、Commit 2 后重跑、`unlink(INFLIGHT)` 后（含 `full_fsync` 失败）重跑、**初始读取 `.inflight.json` 与档 ② `full_fsync(file_fd_i)` 遇 `OSError(EIO)`（返回 `status=="os_error", exit_code==1, manifest==last_committed_manifest` 且保留 `.inflight.json`）**、**档 ③ Commit 1 在 `os.replace` 后目录 `full_fsync` 失败（经 `_commit_stock_checked` 立即停机、0 次 `budget.refund`、0 次 `remove_inflight_marker`、`.inflight.json` 留存、单次重读反映可见新盘面且 `notes` 含 `"commit_durability=uncertain; disk_changed=true"`）**、**档 ①/③ 在 `targets` `os.unlink` 或祖先链 `full_fsync` 遇 `OSError(EIO)`（立即返回 `status=="os_error", exit_code==1`，0 次进一步删除/恢复提交/退款且保留 `.inflight.json`）**、**嵌套 tracked 路径使序列化 `.inflight.json` 超 `INFLIGHT_MAX_BYTES`（抛出 `InflightMarkerTooLargeError`，即便此时注入 `os.stat(INFLIGHT)` 报 `OSError(EIO)` 仍无条件删 `.part`、全额退预算、跳过 D6 返回 `status=="startup_rejected"`；若回滚 `.part` 途中撞符号链接或 `EIO` 仍照旧升级为 `staging_path_escape` 或 `rollback_incomplete`）**、**精确极限边界单测（Suggestion：恰好 `INFLIGHT_MAX_BYTES` 字节的合法 `.inflight.json` 接受，同一合法 JSON 末尾追加 1 字节空白得 `INFLIGHT_MAX_BYTES + 1` 字节时必拒为 `startup_rejected`）**、`refunded` + 标记缺失（必拒）、不同 `marker_digest` 撞未清理 `inflight_recovery_state`（必拒且零删除）、**不合法/不可达 `inflight_recovery_state`**（`refunded` 且回滚计数 `< 3` 或游标非 `min(...)`；`completed` 且标记缺失但游标/计数/缺席不自洽 → 零删除 `startup_rejected` 且保留现场），验证 `inflight_rollbacks` 与 `failures.attempts` 精确只计一次。
4. **市场隔离与 R1 退还钉**：`SH:0` 不影响 `SZ:0`；档 ③ 退还后重拉 `committed_bytes` 回到原基线。

---

### D-S4b-3 · 由 `Slot` 解析 `(rel_1m, rel_daily)` 与源目录扫描策略（已拍板：1A，§4-#1 & #2）

- **一次性源索引构建**（恢复与对账完成后、循环开始前）：
  - 对固定两个周期目录 `("1分钟K线_前复权", "日K线_前复权")`（S2-F1），经 `open_under(src_fd, period_dir, flags=os.O_RDONLY | os.O_DIRECTORY, create_dirs=False)` 打开后以 `os.scandir(dir_fd)` 扫描：
    - 撞 `PathEscapeError` → 直接返回 `_finalize_run(..., outcome=escape_stop("source_path_escape", ...), ledger=ledger)` 的 `RunReport`；
    - 遇 `FileNotFoundError` → 该周期视为空索引；
    - **遇其它 `OSError`（例如 `open_under` 或 `os.scandir` 报 `EIO`，R14-Major #3）**：遵 §2.2 全局默认 I/O 停机不变量，零写入零删除、不改 manifest，返回 `status="os_error", exit_code=1, manifest=last_committed_manifest`（保留原诊断与 `__notes__`）；
  - 对每个通过 `parse_qmt_filename(entry.name)` 且周期等于目录期望周期的条目：校验 `split_relative_components(f"{period_dir}/{entry.name}")` 后追加进 `index[(code, period)]`。
- **逐 `Slot` 路径解析规则**：
  1. **已入池股优先复用账本路径（§4-#2）**：若 `slot.code` 在 `manifest["files"]` 中已有记录，直接取账本的 `(rec_1m["relative_path"], rec_daily["relative_path"])` 传入 `copy_stock`（不做静默 `RecoveryScope` 改名迁移）。
  2. **未入池股查源索引**：
     - 任一周期命中数 **`> 1`** → 立即终止整次运行（`status="source_ambiguous", exit_code=1`，不写 `failures`、不推 `cursor`、不改 manifest）；
     - 任一周期命中数 **`== 0`** → 复核锁/fd 后记 `failures`（`reason="fetch_missing_file"`, `attempts += 1`）、推进 `cursor[market] = max(cursor, idx + 1)`、基于 `last_committed_manifest` 兼容补 `committed_bytes` 后经 `_commit_stock_checked` 提交并更新 `last_committed_manifest`，再继续下一股（提交失败按独立提交单次重读规则停机）；
     - 两周期均命中 `1` → 传入 `(rel_1m, rel_daily)` 给 `copy_stock`。

**D-S4b-3 验收判据**：
1. 源改名导致新旧文件名不同：已入池且本地完好 → `TARGET_SKIP`；本地损坏且旧文件名在源消失 → `tracked_target_repair_failed`（不污染 `failures`）。
2. 源同周期同股出现多个文件 → `source_ambiguous` 停机，不改 manifest。
3. 未入池股源缺文件 → `fetch_missing_file` 进 `failures`、推 `cursor`、继续下一股；源索引 `open_under` / `os.scandir` 遇 `OSError(EIO)` → `status=="os_error", exit_code==1, manifest==last_committed_manifest`。

---

### D-S4b-4 · 续跑循环、`failures` 对账（含 `batches`）、扩展 2A、D6 前置门与 `revisited_fatal_path` 判据表

1. **启动期 `failures` 与池自证对账（含 `batches` 历史，Finding #7 & Major #4 & R8-Major #1）**：
   - 在崩溃恢复完成后（以及对刚触发档 ③ 的重叠股已于 D-S4b-2 破坏性删除前先行对账后的剩余条目）、构造工作单前，检查 `manifest.get("failures", [])`：若其中任意条目 `code` 已同时存在于 `manifest["pool_order"][market]` 与 `manifest["files"]`（2 条记录），将它们一并从 `failures` 移出，并在**同一次 `_commit_stock_checked` 原子提交**中向 `batches` 追加一条对账历史（仅当 `code` 尚未出现在既有 `batches` 历史中时：若历史 `manifest.get("quota")` 为 `Mapping` 且含全部市场键 `("SH", "SZ", "BJ")` 的非 `bool` 非负整型，写 `{"seed": manifest["seed"], "quota": dict(hist_quota), "added": [reconciled_codes], "reconciled": True}`；若缺失、为 `None` 或非法，一律回退为 `{"seed": manifest["seed"], "quota": dict(resolved_quota), "quota_source": "current_run", "added": [reconciled_codes], "reconciled": True}`，既不因 `"quota": None` 抛 `TypeError`，也不把本次配额冒充原始批配额），同时确保 `committed_bytes` 已基于 `last_committed_manifest` 设置并随后更新 `last_committed_manifest`。消除「`copy_stock` 成功提交后、清理前崩溃」与「遗留重叠进档 ③ 退款后被 `attempts=2` 永久困死」的窗口。

2. **单调检查点兼容的工作单调度、缩减配额延后门与跳槽游标推进（Finding #6 & Major #2）**：
   - 先由 `qmt_pool.plan_batch(universe, cursor, resolved_quota, failures=manifest.get("failures", []))` 生成工作单（仅剔除本轮恢复第 3 次转记的槽位），并预先计算各层**已耗尽重试次数**的不可重开失败下标集合 `exhausted_idxs[mk] = {f["universe_idx"] for f in manifest.get("failures", []) if f_market == mk and f["attempts"] >= RETRY_LIMIT}`，按检查点分为两段执行：
     - **阶段 1（`slot.universe_idx < cursor[slot.market]` 的重试槽位）**：先执行；因下标严格小于当前 `cursor[mk]`，`copy_stock` 推进 `max(cursor, idx + 1)` 绝不会跨过尚未尝试的新槽位；
     - **阶段 2（`slot.universe_idx >= cursor[slot.market]` 的剩余槽位，含因档 ③ 回退而落到 `cursor` 之上的普通槽位与高下标重试槽位）**：按各市场内部 `universe_idx` 升序逐个检查并执行；**降额游标跨跳过护栏（Major #2）**：派发每个 `slot` 前，若 `slot.universe_idx > manifest["cursor"][slot.market]` **且** 区间 `range(manifest["cursor"][slot.market], slot.universe_idx)` 内存在任意未落入 `exhausted_idxs[slot.market]` 的下标 `j`（例如 Tier ③ 刚把 `SH` 游标回退到 `2`，而当前 `quota["SH"] = 2` 导致新放开的槽位 `2` 未进本批 `fresh_slots`，仅高下标重试槽位 `7` 在工作单中），**必须延后（defer）** 该高下标槽位：本轮不派发、不写/不删其 `failures` 条目，也不推进 `cursor`。
     - 当某可派发 Stage 2 槽位返回 `("skipped", manifest)` 时，若 `slot.universe_idx >= manifest["cursor"][slot.market]`，S4b 复核锁/fd 后推进 `cursor[slot.market] = max(cursor[slot.market], slot.universe_idx + 1)` 并经 `_commit_stock_checked` 提交（缺 `committed_bytes` 时基于 `last_committed_manifest` 补全；更新 `last_committed_manifest`）。
   - **严禁**在进 `copy_stock` 前用 `pool_order` 预过滤（D8：对可到达区间 `idx >= cursor` 内已入池但本地损坏/丢失的股，照常送进四象限触发 `TARGET_RECOPY`/`TARGET_COPY`）。
   - **恢复后首次预算闸与零工作量统一收尾（R12-Major #2）**：**按经过上述 Stage 2 延后过滤后的实际可执行工作单**判空：若实际可执行工作单为空，**统一进入下文第 4 步干净收尾流程**（先完成 `revisited_fatal_path` 探查再以 `clean_finish(revisited_fatal_path=revisited, staging_recheck=("passed" if ledger.owes_staging_recheck else None))` 调用 `_finalize_run`，绝不跳过第 4 步直接裸调 `clean_finish()`）；否则（非空）若 `max_bytes is not None and budget.used > max_bytes`，直接返回 `_finalize_run(..., outcome=max_bytes_stop(), ledger=ledger)` 的 `RunReport`。

3. **`copy_stock` 返回与异常处置（严格次序：边界门 → 逃逸扫描 → D6 位置门 → 候选/终止族）**：
   - **准备调用前**：复核 `assert_lock_still_held` 与 `assert_fd_still_at`，并记录 `pre_call_digest = ledger.digest`、`was_in_pool = any(item.get("code") == slot.code for item in manifest["pool_order"][slot.market])`、`was_retry = any(f.get("stock_code") == slot.code for f in manifest.get("failures", []))`；传入 `copy_stock` 的 `manifest` 须为独立副本，若原账本缺 `committed_bytes` 则在该传参副本中基于 **`last_committed_manifest`（即 `sum(f["bytes"] for f in last_committed_manifest["files"]) + last_committed_manifest["staged_export_log"]["bytes"]`，绝不污染 `last_committed_manifest`）** 填入初始基准供 `copy_stock` 内部按实际写入递增；同时传入上文 §2.1 所述的 `checkpoint` 回调与 **§1.2 第 6 项 `prepare_commit(new_manifest, newly_pooled)` 钩子（Major #5）**：
     - **`prepare_commit` 在 `copy_stock` 内部的同一原子 `commit_stock` 事务中随同落盘**：
       1. 若 `newly_pooled` 为 `True`：构造新 `batches` 列表副本，追加不可变条目 `{"seed": seed, "quota": dict(resolved_quota), "added": [slot.code]}`（严格只追加，完全满足 `qmt_manifest.py:1700` 前缀不变量；消除普通首次入池股在中途崩溃或无写收尾停机时永久丢失 `batches` 溯源历史的窗口）；
       2. 若 `slot.code` 存在于 `new_manifest.get("failures", [])` 中：从新 `failures` 列表副本中移除 `slot.code`（避免重试成功后还多留一笔清除窗口）。
   - **正常返回 `("committed", new_manifest)` / `("skipped", _ignored)`**：
     - **`"committed"`**：更新 `manifest = new_manifest` 及 **`last_committed_manifest = copy.deepcopy(new_manifest)`**；
     - **`"skipped"`（Major #1）**：因 `copy_stock` 未写盘且传入的可能含合成 `committed_bytes` 视图，**绝不把 `_ignored` 晋升为 `last_committed_manifest`**；改由 `manifest = copy.deepcopy(last_committed_manifest)` 回稳。仅当下文需推进 Stage 2 跳槽游标并成功完成 `_commit_stock_checked` 提交后，方才用返回的真实已提交载荷更新 `manifest` 与 `last_committed_manifest`；
     - **基于入池前后对比识别净新增股（Major #5）**：以 `now_in_pool = any(item.get("code") == slot.code for item in manifest["pool_order"][slot.market])` 计算 `is_newly_added = (not was_in_pool) and now_in_pool`——仅当 `"committed"` 且 `is_newly_added` 时计入内存汇报 `RunReport.batch_added`（若是对已入池股的本地修复 `TARGET_COPY`/`TARGET_RECOPY`，`copy_stock` 同样返回 `"committed"`，但 `was_in_pool` 已为 `True`，`newly_pooled` 为 `False`，既不写入 `batches` 也不计入 `batch_added`）；仅 `"skipped"` 时计入 `batch_skipped`；
     - 若 `"skipped"` 且 `slot.universe_idx >= manifest["cursor"][slot.market]`：复核锁/fd 后推进 `cursor[slot.market] = max(..., slot.universe_idx + 1)`（缺 `committed_bytes` 时按 `last_committed_manifest` 填 `sum(files)+sel`）经 `_commit_stock_checked` 落盘，随后更新 `manifest` 与 `last_committed_manifest`（收尾与 `max_bytes` 停机不再重复追加内存批历史）。
   - **异常路径（严格按以下 0 → 1 → 2 → 3 次序判定）**：
     0. **步骤 0（边界/持锁损失优先门，Critical #2 & Major #4）**：若异常为 `LockDisciplineError` 或 `BoundaryError`（含 `checkpoint` 内部通过 `raise BoundaryError(str(exc)) from exc` 转换的锁/边界 `OSError`）：**立即停机**，禁止任何文件删除、`commit_stock` 或 `commit_final`；若 `ledger.digest != pre_call_digest`（例如在 `before_remove_marker` 失锁，此前 `commit_stock` 已成功），尝试一次只读 `_read_manifest_with_digest(stg_fd)`：
        - 读回成功且 **`disk_digest == ledger.digest`**：刷新 `RunReport.manifest = disk_manifest` 与 `committed_bytes`，`notes` 记 `"commit_durability=durable_at_ledger_digest; disk_matches_ledger=true"`；
        - 读回成功且 **`disk_digest != ledger.digest`**：不宣称磁盘当前内容等于已提交账本，保持或明确标注分歧，`notes` 记 `"commit_durability=durable_at_ledger_digest; disk_state=diverged_from_ledger"`；
        - 读回失败：记入异常与 `"commit_durability=durable_at_ledger_digest; disk_state=unverified"`；
        直接返回 `status="boundary_lost", exit_code=1`（按 §2.2 提取诊断字段）。
     1. **步骤 1（统一逃逸与严重度优先扫描，含清理期逃逸，Major #3）**：调用 `_collect_exception_diagnostics(exc)` 收集异常链中的全部 `PathEscapeError`。若非空：
        - **严重度优先规则**：只要存在任意 `escape_kind == "staging_path_escape"`，**必须选其作为 `pe` 且设 `kind = "staging_path_escape"`**（即使主异常为 `"source_path_escape"`）；否则取首个 `PathEscapeError` 并设 `kind = getattr(pe, "escape_kind", None) or "staging_path_escape"`（同时在 `error_type`、`error_message`、`rollback_errors`、`notes` 中保留主异常信息）；
        - 若 `ledger.digest != pre_call_digest` 先尝试经 `_read_manifest_with_digest(stg_fd)` 在 `disk_digest == ledger.digest` 时刷新 `last_committed_manifest`；基于**`last_committed_manifest`（绝不用含未提交 `.part` 字节的 live `budget.used`！）** 调用并**直接返回 `_finalize_run(stg_fd, last_committed_manifest, outcome=escape_stop(kind=kind, relative_path=pe.relative_path, component=pe.component, errno=_escape_errno_name(pe.errno)), ledger=ledger)` 的 `RunReport`**（不删 `.inflight.json`；若收尾期间失锁或 `commit_final` 遇更严逃逸/失败，遵循 D-S4b-1 唯一优先级表）；
     2. **步骤 2（D6 位置门——先于 `StockCopyFailed` 与裸 `OSError`，Finding #8 & Major #4 & R13-Major #1 & R14-Major #2）**：
        - **已知写前拒绝直通豁免（R14-Major #2）**：若 `ledger.digest == pre_call_digest` **且**（`isinstance(exc, InflightMarkerTooLargeError)` 或 `isinstance(exc, RollbackIncomplete) and isinstance(exc.original, InflightMarkerTooLargeError)`），说明 `_write_inflight_marker` 已在调用 `atomic_write_json` 之前拒绝（绝未发起盘上写标记），**跳过 `probe_inflight_marker` 与 D6** 直接转入步骤 3（仍由前面步骤 1 保证回滚 `.part` 撞 `PathEscapeError` 时优先升级 `staging_path_escape`，由步骤 3 保证回滚 `.part` 撞 `EIO` 走 `rollback_incomplete`、裸超限走 `startup_rejected`）；
        - 其余异常调用自 `qmt_fetch` 导入的单源三态探针 `probe, probe_exc = probe_inflight_marker(stg_fd)` 判定标记现场（`probe_exc` 非 `None` 时记入 `notes`）；只要 **`probe != "absent"` 或 `ledger.digest != pre_call_digest`**：
          - **必须先通过单次只读 `_read_manifest_with_digest(stg_fd)`** 读取磁盘 `(disk_manifest, disk_digest)`（若重读抛异常则捕获 `reread_exc`；绝不执行进一步写入、删除或重试）；
          - 先按 `ledger.digest` 与 `pre_call_digest` 关系及 `probe` 计算本次 D6 的持久性与标记现场诊断及目标报告快照（同下表，保留完整 `manifest_durability`/`commit_durability`/`disk_state`/`marker_cleanup` notes）：
            - 当 `ledger.digest == pre_call_digest`（`probe in ("present", "probe_error")`）：`marker_state = "pending" | "probe_unavailable"`；重读成功 `disk_digest == pre_call_digest` → `manifest=last_committed_manifest` + `manifest_changed=false; manifest_durability=pre_commit_or_unchanged`；重读成功 `disk_digest != pre_call_digest` → `manifest=disk_manifest` + `manifest_changed=true; manifest_durability=uncertain`；重读失败 → `manifest=last_committed_manifest` + `disk_state=unverified; manifest_durability=uncertain`（均附 `; marker_cleanup={marker_state}`）；
            - 当 `ledger.digest != pre_call_digest`（本次 `ledger.digest` 对应提交已确定耐久）：重读成功 `disk_digest == ledger.digest` → 刷新 `manifest=disk_manifest` + `commit_durability=durable_at_ledger_digest; disk_matches_ledger=true`；重读成功 `disk_digest != ledger.digest` → `manifest=last_committed_manifest` + `commit_durability=durable_at_ledger_digest; disk_state=diverged_from_ledger`；重读失败 → `manifest=last_committed_manifest` + `commit_durability=durable_at_ledger_digest; disk_state=unverified`（按 `probe` 分别合并 `marker_cleanup=failed_marker_retained` / `probe_unavailable` / `unlinked_dir_sync_uncertain`）；
          - **再对合并链 `[exc, probe_exc, reread_exc]` 运行统一逃逸优先判定（R13-Major #1）**：先将来自 `fetch_manifest.json`（及 `.inflight.json`）读写路径的无标签 `PathEscapeError` 统一标记 `escape_kind = "staging_path_escape"`，按 `_collect_exception_diagnostics` 提取合并诊断。**若合并链含任意 `PathEscapeError`**（例如 `copy_stock` 在标记发布后抛 `EIO` 且本次单次 D6 重读撞 `fetch_manifest.json` 符号链接）：按 §2.2 严重度优先定 `status`（`"staging_path_escape"` 优先）与填充 `current_escape`，**零进一步写文件/删文件/重试提交/二次重读**，直接返回 `RunReport`（完整保留上述已生成的 D6 `manifest_durability`/`commit_durability`/`disk_state`/`marker_cleanup` notes 与对应快照）；否则直接返回对应 D6 默认状态（`probe == "absent"` 且 `ledger.digest != pre_call_digest` 为 `"post_commit_cleanup_error"`，其余为 `"post_marker_error"`；均 `exit_code = 1`）。
     3. **步骤 3（确认处于标记发布之前，按异常族分流）**：
        - **`StockCopyFailed`**：
          - **扩展 2A（已拍板：2A + Finding #7）**：若 `slot.code` 已存在于 `manifest["pool_order"][slot.market]`（`item["code"]`）或 `manifest["files"]`（`f["stock_code"]`），**严禁写入 `failures`**，立即终止：`exc.reason == "untracked_target_file"` → `status="tracked_target_corrupted", exit_code=1`；其余 `reason` → `status="tracked_target_repair_failed", exit_code=1`；
          - 未入池股 → 复核锁/fd 后更新/追加 `failures`（`attempts += 1`, `reason = exc.reason`）、推进 `cursor[market] = max(cursor[market], slot.universe_idx + 1)`、经 `_commit_stock_checked` 提交（仅当 `last_committed_manifest` 缺 `committed_bytes` 时按 `sum(files)+sel` 补齐，随后更新 `last_committed_manifest`）后继续下一股（提交失败按独立提交单次重读规则停机）。
        - **`SourceChangedMidRun`（D5，§4-#3）**：不写 manifest 任何字段，返回 `status="source_changed_mid_run", exit_code=1`。
        - **`MaxBytesExhausted`（R8-Major #2）**：不记 `failures`、不推 `cursor`；**`batches` 已随前面每股 `copy_stock` 原子落盘**，不再从内存补写。先检查经 `_collect_exception_diagnostics(exc)` 提取的 `rollback_errors`：若**非空**（例如第二周期触顶而回滚首条 `.part` 时撞 `OSError`/`EIO`），**绝不**调用 `max_bytes_stop()` 或写 manifest，直接返回 **`status="rollback_incomplete", exit_code=1`**（带齐主异常、`rollback_errors`、`notes`）；仅当 `rollback_errors` 为空时，直接返回 `_finalize_run(stg_fd, last_committed_manifest, outcome=max_bytes_stop(), ledger=ledger)` 的 `RunReport`（提交前失锁或 `commit_final` 遇 `fetch_manifest.json` 符号链接时由 `_finalize_run` 唯一优先级表如实覆盖 `status`）。
        - **`RollbackIncomplete`（不含 `PathEscapeError`）**：不改 manifest，返回 `status="rollback_incomplete", exit_code=1`（带齐 `.original`、`rollback_errors`、`notes`）。
        - **标记前 `InflightMarkerTooLargeError` / `ValueError`（如序列化 `.inflight.json` 超过 `INFLIGHT_MAX_BYTES`，R13-Major #2 & R14-Major #2）**：不写 manifest、不记 `failures`、不推 `cursor`（`copy_stock` 已无条件清 `.part` 并退还 `budget`），返回 `status="startup_rejected", exit_code=1`（保留原异常诊断）。
        - **标记前裸 `OSError`（已拍板：4A，§4-#10）**：不记 `failures`、不推 `cursor`、不改 manifest，返回 `status="os_error", exit_code=1`（带齐诊断与 `__notes__`）。

4. **干净收尾与默认 `False` 的 `revisited_fatal_path` 判据表（O2-F7，Finding #4）**：
   - 若 `ledger.lifecycle.get("fetch_fatal_error")` 存在，按下列**默认 `False`** 判据表对 `fatal["relative_path"]` 执行完整根相对路径探查：
     - 目标根：`src_fd`（`fatal["kind"] == "source_path_escape"`）或 `stg_fd`（`fatal["kind"] == "staging_path_escape"`）。
     - 分量：`comps = split_relative_components(fatal["relative_path"])`。
     - 逐一检查所有父分量 `comps[:-1]`：必须存在且以 `O_RDONLY | O_DIRECTORY | O_NOFOLLOW` 打开成功。
       - 撞 `PathEscapeError` → 记新逃逸并直接返回 `_finalize_run(stg_fd, last_committed_manifest, outcome=escape_stop(kind=fatal["kind"], ...), ledger=ledger)` 的 `RunReport`；
       - 任一父分量 `FileNotFoundError` → **`revisited = False`**。
     - 到达末段 `leaf = comps[-1]`：
       - 若 `leaf` 为周期目录（`leaf in ("1分钟K线_前复权", "日K线_前复权")`）：以 `O_RDONLY | O_DIRECTORY | O_NOFOLLOW` 打开——撞 `PathEscapeError`（含普通文件占住目录位置报 `ENOTDIR`）→ 重新记逃逸并停机；`FileNotFoundError` → **`revisited = False`**；打开成功（真目录）→ `revisited = True`；
       - 否则（文件级路径）：执行 `os.lstat(leaf, dir_fd=pfd)`：
         - `S_ISLNK` → 抛 `PathEscapeError` → 重新记逃逸并停机；
         - `S_ISREG` → `revisited = True`；
         - `S_ISDIR` 或其它非普通对象 → `revisited = False`；
         - `FileNotFoundError` → **`revisited = True` 仅当** `fatal["kind"] == "staging_path_escape"` 且 `leaf` 为已获准的瞬态文件（`leaf == INFLIGHT`、`leaf.endswith(".part")` 或 `.part.<pid>.<12hex>.tmp`）且父目录真实存在并干净；对于 `export_log.csv`、`fetch_manifest.json` 或任何 K 线 `.csv` 文件，缺失一律 **`revisited = False`**。
   - 复核锁与 fd 身份后经 `_finalize_run(stg_fd, last_committed_manifest, outcome=clean_finish(revisited_fatal_path=revisited, staging_recheck=("passed" if ledger.owes_staging_recheck else None)), ledger=ledger)` 收尾：
     - **仅当 `_finalize_run` 成功完成**：最终 manifest 仍带 `fetch_fatal_error` → `status="completed_with_retained_fatal", exit_code=1`；否则 → `status="completed", exit_code=0`。
     - **当 `_finalize_run` 失败**（提交前 `boundary_lost` 或 `commit_final` 抛异常）：严格执行 `D-S4b-1` `_finalize_run` 失败规则——提交前 `boundary_lost` 做 0 次 `commit_final` 与 0 次额外盘面重读；`commit_final` 抛错做 1 次 `_read_manifest_with_digest` 对照并按唯一优先级表定 `status`，始终返回 **`exit_code = 1`**（绝不返回 `"completed"` / `0`）。

**D-S4b-4 验收判据**：
1. **原子批历史、对账、旧账本保留与缩减配额调度钉（Major #1, #2, #5, #6 & R6-Major #4 & R12-Major #2）**：(a) **普通首次成功入池股提交后立刻于下一只股前崩溃或 `source_changed_mid_run` 终止（无任何 `failures` 条目）→ `batches` 中已持久含该股记录，重跑不丢失批历史**；(b) 启动期对账清理历史残留「已入池 + `failures`」并补记 `batches`；**当历史旧账本含 `"quota": None` 或非法 `quota` 时，对账仍安全使用 `resolved_quota` + `"quota_source": "current_run"` 成功完成不崩（R6-Major #4）**；(c) **旧账本修复 + 跳过收尾不降级（Major #1）**：缺 `committed_bytes` 的旧账本先成功修复已入池股（累计 `committed_bytes` 高于 `sum(files)+sel`），随后遇一只 `"skipped"` 股并正常收尾 → `"skipped"` 不覆写 `last_committed_manifest`，且 `_finalize_run` 保留修复后的较高 `committed_bytes` 成功落盘；(d) **档 ③ 回退 `SH` 游标至 `2`、配额降为 `quota["SH"]=2` 且在 `7` 处有未耗尽重试 → 本轮延后槽位 `7`（`cursor["SH"]` 保持 `2`、不跳过 `2..6`、`failures` 不动）；下轮 `quota["SH"]=8` 时依次处理 `2..6` 并完成重试 `7`**；(e) 已入池股触发 `TARGET_COPY`/`TARGET_RECOPY` 本地修复返回 `"committed"` 时，**不重复加入** `batch_added` 与 `batches.added`；(f) **零工作量复跑原为 `full` 或 `snapshot` 的干净账本（含在 `.inflight.json` 撞逃逸分支）→ 最终落盘 `source_verification == "partial"` 且 `source_verification_evidence == {"level": "partial", "passes": []}`**；**另测：带已持久化 `staging_path_escape` 且 staging 已修复、P2-F3 复校通过但可执行工作单为空的复跑 → 经第 4 步完成 `revisited_fatal_path` 探查并传 `staging_recheck="passed"`，清掉 `fetch_fatal_error` 返回 `status=="completed", exit_code==0`（R12-Major #2）**。
2. **内部检查点、`boundary_lost`、混合逃逸优先、D6 证据绑定与失败收尾发布钉（Major #1, #3, #4 & Minor #1 & R10-Major #3 & R12-Major #1 & Suggestion）**：(a) `before_marker`（`try` 外，零 `.part` 删除）与 `before_remove_marker`（失锁为 `OSError`/`FileNotFoundError` 时通过 `BoundaryError(str(exc)) from exc`）失锁/漂移 → 独占停机为 `boundary_lost`，`before_remove_marker` 时按只读刷新并仅在 `disk_digest == ledger.digest` 时宣称与耐久账本一致（分歧标 `disk_state=diverged_from_ledger`，不可读标 `disk_state=unverified`）；(b) 旧账本首只股标前流式写满部分 `.part` 随后在标记后撞逃逸（尚未 `commit_stock`）→ 回填的 `committed_bytes` 严格等于**上次已提交载荷之和**（绝不含未提交 `.part` 字节）；(c) **混合逃逸优先级（Major #3）**：第二周期源侧撞符号链接（主异常 `source_path_escape`）且回滚首条 `.part` 时撞 staging 符号链接 → 最终停机发布为 **`staging_path_escape`**（非 `source_path_escape`），diagnostics 保留主异常详情，下次重跑强制执行 P2-F3 全量 staging 复校；(d) `commit_stock` 内 `os.replace` 已改盘而 `full_fsync(dir_fd)` 失败（`ledger.digest == pre_call_digest`）→ `post_marker_error`、单次 `_read_manifest_with_digest` 刷新快照并报告 `manifest_changed=true; manifest_durability=uncertain; marker_cleanup=pending`；(e) `commit_stock` 推进 `ledger.digest != pre_call_digest` 后：`unlink(INFLIGHT)` 失败（`probe == "present"`）→ `marker_cleanup=failed_marker_retained`；`stat` 探针报 `EACCES`/`EIO`（`probe == "probe_error"`）→ `post_marker_error` 且报 `marker_cleanup=probe_unavailable`（不误报 `failed_marker_retained`）；若重读到被掉包账本 → `disk_state=diverged_from_ledger`；`unlink(INFLIGHT)` 成功而 `fsync_dir(stg_fd)` 失败 → `post_commit_cleanup_error` 且 `marker_cleanup=unlinked_dir_sync_uncertain`；**另测（R13-Major #1）：标后 `copy_stock` 抛 `OSError(EIO)` 且 D6 单次 `_read_manifest_with_digest` 撞上已植入 `fetch_manifest.json` 符号链接 → 合并 `[exc, reread_exc]` 升级为 `status == "staging_path_escape"`、`current_escape` 填充、完整保留 D6 耐久与 `marker_cleanup` notes 且零进一步写/删/二次重读**；(f) **失败 `_finalize_run` / `commit_final` 全分支对照钉（R10-Major #3 & R12-Major #1 & Suggestion）**：① **`clean_finish` 在 `commit_final` 内 `os.replace` 已改盘后于目录 `full_fsync` 抛 `OSError`** → **`exit_code == 1`**、`status == "os_error"`、`RunReport.manifest` 反映盘上可见新账本、`notes` 含 `"final_commit_durability=uncertain; disk_changed=true"`；② **`clean_finish` 在 `os.replace` 前失败** → `exit_code == 1`、`status == "os_error"`、`RunReport.manifest == last_committed_manifest`、`notes` 含 `"final_commit_durability=not_published_or_unchanged; disk_matches_ledger=true"`；③ **`max_bytes` 停机时 `commit_final` 遇植入 `fetch_manifest.json` 符号链接** → 优先级表第 1 档 **`status == "staging_path_escape"`** 胜出（填充 `current_escape`、合并 `max_bytes` 诊断并做 1 次重读）；④ **`staging_recheck_failed` 与 `escape_stop` 在 `commit_final` 抛错**（分别覆盖 `os.replace` 后失败得 `disk_changed=true` 与重读亦失败得 `disk_state=unverified`）→ 保留主停机 `status` 与 `exit_code == 1`；⑤ **调用 `commit_final` 前 `assert_lock_still_held` 失锁（提交前边界拒绝）** → 断言 **0 次 `commit_final` 调用、0 次额外 `_read_manifest_with_digest` 重读**、`status == "boundary_lost"`、`exit_code == 1`、`RunReport.manifest == last_committed_manifest`；**⑥ `commit_final`（如 `max_bytes` 或 `clean_finish`）或独立 `commit_stock` 自身抛普通 `OSError` 且随后的 1 次诊断重读 `_read_manifest_with_digest` 撞上已植入的 `fetch_manifest.json` 符号链接 → 合并 `[commit_exc, reread_exc]` 后按优先级表升级为 `status == "staging_path_escape"`、`current_escape` 填充、`notes` 含 `disk_state=unverified` 且仅 1 次重读/0 次重试提交（R12-Major #1）**。
3. **扩展 2A 与嵌套清理/失败回滚路由钉（R8-Major #2）**：(a) 已入池股撞 `untracked_target_file` → `tracked_target_corrupted`；撞 `fetch_missing_file` → `tracked_target_repair_failed`；(b) `MaxBytesExhausted` 在 `copy_one` 或 `copy_stock` 回滚 `.part` 途中遇到已植入的符号链接 → `_cleanup_part` 保留该符号链接不删并抛出 `PathEscapeError` 写入 `original.__rollback_errors__`，S4b 将其升级为 `status="staging_path_escape"`（非 `max_bytes`）且确认盘上符号链接未被删除；(c) **普通 `.part` 清理 `EIO` 触发于 `MaxBytesExhausted`（R8-Major #2）**：第二周期触及 `--max-bytes` 后回滚首条 `.part` 遇 `OSError(EIO)` → 不调用 `max_bytes_stop()`（磁盘 manifest 不出现 `stopped_reason="max_bytes"`），返回 `status="rollback_incomplete", exit_code=1` 且 `rollback_errors` 记录该 `EIO`。
4. **整段源走查标签、`relative_path` 保真与 `revisited_fatal_path` 边界钉**：(a) 源侧中间目录符号链接（`parent_fd_under`）与叶子符号链接（`open_regular_probe`）均保留完整 `relative_path`（含周期目录前缀）与 `escape_kind="source_path_escape"`，根目录同名诱饵无法误清；(b) 父目录缺失 → `revisited=False`；(c) 周期目录被换成普通文件 → 重新报逃逸。

---

## 4. `2026-09-18-qmt-4b-s4a-contract.md` §4 交接清单（1–18 条）逐条承接表

| §4 条目 | 内容摘要 | 归属与处置 | 本契约对应位置 |
|---|---|---|---|
| **1** | 由 `Slot` 解析两条相对路径，满足 D1 四条读侧硬约束 | **S4b 实施（决策 1A）**：`open_under` + `os.scandir` 一次性源索引 + `split_relative_components` + `parse_qmt_filename` | D-S4b-3 |
| **2** | 路径须与账本已有 `relative_path` 一致（改名/ST 场景） | **S4b 实施（决策 1A）**：已入池股直接复用账本 `relative_path`，不做静默 `RecoveryScope` 迁移 | D-S4b-3 |
| **3** | 接住 D5 `SourceChangedMidRun` 终止运行、不写 manifest | **S4b 实施**：`status="source_changed_mid_run"`，`exit_code=1`，零 manifest 写入 | D-S4b-4 |
| **4** | 续跑不得在进四象限前用 `pool_order` 预过滤（D8） | **S4b 实施**：用 `plan_batch` 驱动，按检查点分段调度，不按 `pool_order` 预过滤 | D-S4b-4 |
| **5** | 启动序列第一步调 `begin_run`（S2-F20） | **S4b 实施**：身份/锁只读核验后第一步调 `begin_run` | D-S4b-1 |
| **6** | D6 标记写下后只有两条出路，配测试钉住 | **S4b 实施**：D6 位置门排在候选/裸 `OSError` 之前（覆盖 `post_marker_error` 与 `post_commit_cleanup_error`） | D-S4b-4 |
| **7** | 导入 S4a `.inflight.json` 形状常量（不另写副本）+ §9-3r 对齐 | **S4b 实施**：导出并导入 `INFLIGHT`/`PART`/`INFLIGHT_FIELDS`，配对齐测试 | §1.2, D-S4b-2 |
| **8** | D2 有记录半边造成 `pool_order`+`files` 与 `failures` 双存在 | **S4b 拍板（决策 2A，扩展至全部 tracked 失败）**：已入池股撞 `StockCopyFailed` 一律终止运行并启动期对账清理历史双存在 | D-S4b-4 |
| **9** | 补拉 staged `export_log.csv` 空操作与计账口径 | **S4b 拍板（决策 3A）**：核对存在+普通文件+字节+sha256 相符即真空操作（+0）；缺失/不符在不欠复校时拒启动、欠复校时走 `staging_recheck_failed` | D-S4b-1 |
| **10** | 标记前裸 `OSError` 二选一策略 | **S4b 拍板（决策 4A）**：一律终止运行（`os_error`）、写结构化停机报告、不记 failure/不推 cursor | D-S4b-4 |
| **11** | T1 `.part.<pid>.<rand>.tmp` 残骸策略 | **S4b 拍板（决策 6，用户 2026-12-01 批准）**：常规恢复保持只删 4 条显式路径；仅引导态清根目录精确匹配的 `export_log` / `manifest` / `holder` / `owner` `.tmp` 写者残骸 | D-S4b-1, D-S4b-2 |
| **12** | 接 `RollbackIncomplete`，先扫 `.errors` 映射 `PathEscapeError` → `staging_path_escape` | **S4b 实施 + 补测**：跨阶段统一遍历 `.errors` 与 `.__rollback_errors__` 映射逃逸；否则 `rollback_incomplete` | §1.2, §2.2, D-S4b-4 |
| **13** | `committed_bytes` 进读侧必需键与 version bump | **移交 S5**（本片禁区，不做） | §0.3 |
| **14** | D5 持久防线（补拉前置复校与 pilot 三方校验） | **移交 S5 / 4c**（本片不动） | §0.3 |
| **15** | R1 崩溃恢复退还字节 | **已闭合（#203）**：S4b 恢复档 ③ 按 R1 精确退还并受 R2/R4/R5 约束 | §0.2, D-S4b-2 |
| **16** | `qmt_fetch` 关 fd 失败进 `__notes__`，停机报告须采集 | **S4b 实施**：`RunReport.notes` 跨异常链统一采集 `__notes__` | §2.2 |
| **17** | `.inflight.json` 删标记耐久等级 + O2-F1 接口层测试（Linux CI 零 skip） | **S4b 拍板（决策 5A）**：正常提交不变；崩溃恢复传 `full_sync=True`；配 `qmt_fsroot` 接口层全序列 O2-F1 测试 | §1.2, D-S4b-2 |
| **18** | `qmt_fsroot` 关 fd 失败进 `__notes__`，缩小裸 `OSError` 范围 | **S4b 实施**：同 #16 统一采集 `__notes__` | §2.2 |

---

## 5. 本文件在 S4b 范围内覆盖或移交的上游语句（按字面量枚举，逐句列名）

**不列名即不覆盖。** 未列于下表的大 spec 与 S4a 契约语句继续有效。

| 上游出处 | 原语句要点 | 被本文件哪条覆盖 / 细化 / 移交 |
|---|---|---|
| 大 spec §4.1 :179 及 §5 :1057 | 引导态「只清理已知的引导产物（`export_log.csv`、任何 `*.part`、`.inflight.json`）」 | **D-S4b-1**：清扫前先递归校验整树无未解释目录/文件/完整 CSV，白名单补充根目录工具自身 `O_EXCL` 写者 `.tmp`（`export_log.csv.part.` / `fetch_manifest.json.` / `.staging.lock.holder.` / `.staging_owner.json.`），不做宽泛 glob |
| 大 spec §4.4 :346、:434 及 §4.5 :581 | 「相等才允许把源 `export_log.csv` 覆盖到 staging」「补拉时重复拷贝 staged `export_log.csv` 的字节：相等时覆盖是空操作」「补拉时仅在源哈希与 `source_snapshot.export_log_sha256` 相等时才覆盖」 | **D-S4b-1（决策 3A）**：三处副本统一收窄为补拉时先核验 staged `export_log.csv` 相符即真空操作（0 写入、+0 计账）；不欠复校时缺失或不符拒启动、欠复校时走 `staging_recheck_failed` |
| 大 spec §4.4 :350-353、:386、§5 :1047、§11 :1217 | 补拉默认对「所有先前已拷文件」重算源 sha256（含 `source_file_vanished`） | **§0.3（明确移交 S5）**：与七条源边界闸、收尾源复校同属 S5 源一致性验证阶段，S4b `run_fetch` 不承担跨代源扫描 |
| 大 spec §4.4 :355、§4.5 :461、§5 :1040 及 §9-5f :1169 | 「收尾复校对每一次 fetch 都要跑（给 `source_verification` 定级之前）」「源漂移由 §4.4 的收尾复校负责」 | **§0.3（明确移交 S5）**：`run_fetch` 产出 `partial` 级编排态账本，收尾全量源复校与 `snapshot`/`full` 定级由 S5 承担 |
| 大 spec §4.4 :394 及 §5 :1048 | 「补拉时先重试 `attempts < 2` 的条目，再从 `cursor` 继续；重试成功即把该条目移出 `failures` 并计入 `batches` 历史」 | **D-S4b-4**：① 保留重试优先于新槽位，但当 `cursor` 因档 ③ 回退至高下标重试之前时，拆分为「`< cursor` 重试 → `>= cursor` 升序槽位」，避免高下标重试跳过未修槽位；② 重试成功并在同一 `commit_stock`（或启动期对账）原子移出 `failures` 并计入 `batches` |
| 大 spec §4.5 :474、:605、:607、:620、:623 及 §5 :1064 | `.inflight.json` 形状校验「`resolve()` 后落在 staging 之内」及其四处表述；并规定所有路径校验/改名/删除/目录 `fsync` 一律依赖 `parent_fd_under` | ① **D-S4b-2（S2-F6 对齐）**：四处 `.inflight.json` 形状校验一并改为使用 `qmt_fsroot.split_relative_components` 纯分量规则，**不使用 `resolve()`**；② **D-S4b-2 `_walk_parent_chain_for_recovery`（R10-Minor #3 & R11-Minor #3，窄化 O2-F4 覆盖）**：非恢复路径及恢复 4 路径预检继续调用 `parent_fd_under`，仅崩溃恢复在目标校验/`unlink`/自底向上 `full_fsync` 时按分量使用 `O_RDONLY \| O_DIRECTORY \| O_NOFOLLOW` 持全父链 fd 完成整条祖先同步，并在 `ELOOP`/`ENOTDIR` 时按完全一致语义显式转抛 `PathEscapeError` |
| S4a `backend/qmt_fetch.py` :973–982, :1036–1046 | `_cleanup_part` 对非普通 `.part` 对象（含符号链接）静默返回，故主异常为 `StockCopyFailed` 且回滚遇 `.part` 符号链接时返回 `StockCopyFailed` | **§1.2 第 4 项（R10-Minor #2，有意安全加固）**：保留 `test_cleanup_keeps_a_planted_symlink_at_part`「绝不 `unlink` 符号链接」不变量，但让 `_cleanup_part` 显式抛出 `PathEscapeError(escape_kind="staging_path_escape")`；当主异常为 `StockCopyFailed` 且回滚撞 `.part` 符号链接时，`_settle_rollback` 改为抛出包裹它的 `RollbackIncomplete`，由 S4b 统一识别为 `staging_path_escape` |
| 大 spec §4.5 :490 及 §5 :1038 | 崩溃恢复「删标记，记一条基础设施遥测 `inflight_rollbacks[universe_idx] += 1`，提交 manifest」 | **D-S4b-2**：① 次序更正为 **先 `commit_stock`（带 `inflight_recovery_state` 幂等状态）提交 manifest、后删 `.inflight.json`**；② 遥测键格式定为 **`f"{market}:{universe_idx}"`** 以消除三层下标冲突 |
| 大 spec §4.5 :594 | 「`qmt_fetch`：在任何改动 staging 的动作之前取得（`.staging.lock`），直到最后一次 manifest 提交后释放」 | **§2.1（职责切分）**：锁获取与全程 `flock` 持有由调用方/S5 承担（`qmt_fetch_run` 不开放可替换 `lock_name`）；S4b 以 `lock_fd` + `stg_abs_path` 归属核验与 `assert_lock_still_held` 持续复核作为不可绕过前提 |
| 大 spec §4.5 :675-676、闭合清单 :694、§6 :1096-1099 及 §11 :1212 | 「manifest 提交与 O2-F1 顺序屏障两处改用 `F_FULLFSYNC`，其余落地点保留 `fsync`」「`.inflight.json` 的创建与删除 → 各自之后 `fsync(staging)`」 | **D-S4b-2（决策 5A）**：四处副本统一在 S4a 已覆盖「创建」半句的基础上，将「**崩溃恢复路径**中 `.inflight.json` 的删除」升级为 `full_sync=True`（`qmt_fsroot.full_fsync`）；正常每股提交的删除保持 `fsync_dir` |
| 大 spec §9-5b :1165 及 §9-5n :1137 | 「staging 生命周期锁 `.staging.lock`……进程死亡即释放」 | **§2.1（职责切分）**：内核 `flock` 获取与进程崩溃自动释放归调用方/S5，S4b 强制校验规范锁 `.staging.lock` 与归属标记 `.staging_owner.json` |
| 大 spec §4.5 :587 | 「`pool_order[market]` 按序追加该层新拉到的 code……并记一条 `batches: [{seed, quota, added: [...]}]` 历史」 | **D-S4b-4（Major #5）**：为遵守 `qmt_manifest.py:1700` 对 `batches` 的只追加前缀守卫并消除首试成功股在收尾前崩溃永久丢失 `batches` 溯源历史的窗口，S4b 通过 `copy_stock(..., prepare_commit=...)` 对每只净新增入池股在同一原子 `commit_stock` 事务中即时追加 `{"seed": seed, "quota": dict(resolved_quota), "added": [code]}`，辅以启动期对账清理遗留历史 |
| 大 spec §9-5k :1164 | 「manifest 每股提交一次」 | **D-S4b-4（补充）**：在保持每只股一次事务提交的基础上，允许于启动期对账、`skipped` 推进回退游标及恢复收尾清除 `inflight_recovery_state` 时执行 `commit_stock`（重试移出 `failures` 与净新增股记入 `batches` 已并入单股 `copy_stock` 内部原子 `commit_stock`） |
| S4a 契约 §2 D2 :104–110 | 有记录半边撞 `untracked_target_file` 时继续按普通 failure 写入 `failures`，容许 `pool_order`+`files` 与 `failures` 双存在 | **D-S4b-4（决策 2A 扩展）**：已入池股撞任何 `StockCopyFailed` 一律终止整次运行（`tracked_target_corrupted` / `tracked_target_repair_failed`），不再写入 `failures`，维护 O2-F14 不变量 |
| S4a 契约 §2 D7 :227 | 「崩溃恢复第③档删掉某股记录时原值不动」 | **已由 R1（#203）取代**，本契约 §0.2 与 D-S4b-2 同步按 `committed_bytes == ob - removed_bytes` 精确退还执行 |
| 大 spec §4.5 :544–545、§5 :1062 及 §9-3s :1144 | 「本次干净跑完（或干净 `max_bytes` 触顶）→ 同一次提交内写入本次 `stopped_reason` 并删除 `fetch_fatal_error`；本次又撞 escape → 覆盖为本次的」及其正文同义句 | **已由 `backend/qmt_manifest.py:2182–2206`（R3/R11/R12 等既有规则，S4b 严格继承）取代（R13-Minor #3 & R14-Minor #1）**：① `max_bytes` 停止**保留**粘性 `fetch_fatal_error`（记 `stopped_reason_secondary="max_bytes"`）；② 本次撞更弱的 `source_path_escape` 时**不降级覆盖**已存在需全量 staging 复校的 `staging_path_escape` / `staging_recheck_failed` |

---

## 6. ⛔ 交付诚实口径

S4b 交付后，仅代表「**S1–S4b 的运行编排、续跑与三档崩溃恢复立住了，且已在 `tmp_path` 伪源自动化测试下验证通过**」。
**绝对不得宣称**：「QMT Plan 4b 全部完成」「`qmt_fetch` CLI 可用」「S5 七条源边界闸与源复校完成」「Plan 4c 完成」「真实 SMB 数据已拉取/出货」。
在 S5 完成源边界闸、源复校定级与命令行入口之前，操作者仍无法通过 CLI 运行 `qmt_fetch`。

---

## 7. 独立评审记录（Review Routing V1.7.1 §5）

```text
Review: Phase 1 Spec Contract (docs/superpowers/specs/2026-12-01-qmt-4b-s4b-contract.md, R18 final revision)
Tier: L3
Reviewer requested: omp / openai-codex / gpt-6.2-sol / high (repository_read_only: read,grep,glob)
Runtime observed: provider=openai-codex, model=gpt-6.2-sol, stopReason=stop, tools=[glob, grep, read], stderr=empty (server-side billing/reasoning effort not independently observable)
Reason: Core crash-recovery transactional integrity, filesystem durability barriers, and manifest/budget state consistency
Outcome: PASS
Rounds: 18 / 18 / 18
Failed invocations: 2 (Round 12 initial attempt: openai-codex/gpt-6.2-sol usage_limit_reached; fallback kimi-code/k3.1-pro 429 exceeded_current_quota_error — gate properly marked BLOCKED until user confirmed quota restored)
Fallback / escalation: none (R12 quota fallback attempted once per pool then BLOCKED; resumed on codex_sol_high after user confirmation)
Budget extensions: R4–R6 automatic concrete-repair extensions within 6-round cap; R7–R18 explicitly authorized by user
Unresolved blockers: none
```
