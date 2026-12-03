# QMT 4b 切片 S5（七条源边界闸 + 源复校与三级定级 + `committed_bytes` 读侧必需键 + `qmt_fetch` CLI）契约

**写于 2026-12-02。本文件是 S5 实施的唯一契约（单副本设计）。**

---

## 0. 治理、优先级与范围边界

### 0.1 治理分级
- **Workflow Routing V1.0.0**：**W3 — Full**（涉及七条源边界闸、挂载实例绑定与嵌套/同设备绑定挂载隔离、`.staging.lock`/`.staging_owner.json` 生命周期与 CLI 入口、`committed_bytes` 进读侧必需键及 `manifest_version` 升级、D5 持久防线补拉前置复校与收尾三级定级）。必经：`brainstorming`（5 项核心决策已拍板）→ 本单副本契约 + **独立 Spec Review（L3）** → `writing-plans` + **独立 Plan Review（L2，若暴露新信任边界风险升 L3）** → TDD 实施 + `verification-before-completion` → **全分支 diff 独立 Pre-PR Review（L3）**。
- **Review Routing V1.7.1**：Spec Review 与 Pre-PR Review 定级 **L3 — Flagship**（符合安全信任边界、schema 破坏性版本升级、并发锁生命周期与数据一致性判据）；Plan Review 默认 **L2 — Deep**。

### 0.2 与大 spec、S4a/S4b 契约的关系（优先级写死）
- **适用范围仅限 S5**（源边界闸、源一致性复校与定级、`committed_bytes` 进读侧必需键 + `manifest_version` bump、`qmt_fetch` CLI 与规范锁生命周期）。
- **本文件与 `2026-07-27-qmt-plan4b-fetch-design.md`、`2026-09-18-qmt-4b-s4a-contract.md`、`2026-12-01-qmt-4b-s4b-contract.md` 冲突时，在 S5 范围内以本文件为准。** 被覆盖、细化或承接的语句在下方 **§4** 按字面量枚举并逐句列名；**不列名即不覆盖**，本文件不去修改大 spec 任何一句。
- **Linux CI 零 skip 口径**：全套测试仅依赖 `backend/requirements-test.txt` 已有依赖，严禁新增第三方依赖，严禁因无真实 SMB 挂载或无 `fcntl.F_FULLFSYNC` 而使用 `pytest.skip` / `pytest.mark.skipif`。

### 0.3 明确不做 & 并行隔离禁区（严禁触碰）
- **不做 Plan 4c**：`qmt_pilot` CLI、`import_qmt_stock` 提取、`assemble_from_windows` 的 `output_dir_fd` 改造、`--output` 目录与 pilot 报告 schema。4b 只声明自己产生的错误码集合（含 `FAIL_SOURCE_BOUNDARY` / `FAIL_STAGING_INTEGRITY` / `FAIL_MANIFEST_INVALID`），不定义 4c verdict 报告 schema。
- **不动 4a 残留**：严禁修改 `backend/qmt_pilot_db.py`。
- **并行轨道占用禁区**：严禁修改 `ios/**`、`backend/generate_training_sets.py`、`backend/rebuild_training_sets.py`、`backend/generate_rebuild_sql.py`、`docs/runbooks/**`。

---

## 1. 模块落位与对外契约（已拍板：2A & 5A）

1. **新增共享源边界模块 `backend/qmt_source_boundary.py`**（配套 `backend/tests/test_qmt_source_boundary.py`）：
   - 承载挂载表解析（兼容 macOS `/sbin/mount` 与 Linux `/proc/self/mountinfo` / `mount`）、`normalize_smb_device`（复用共享无密码不回显校验器）、`resolve_mount_identity`、`assert_source_fd_still_at`（挂载感知无跟随重开比对，抛出 `SourceMountForkedError(BoundaryError)` 或 `MountProbeUnavailableError(BoundaryError)`）、七条源边界闸生产入口 `verify_source_boundary`（无探针注入参数，固定走真实系统探测并签发 `system_verified=True` 的凭据）、仅限测试使用的私有入口 `_verify_source_boundary_with_probes`（不入 `__all__`，固定签发 `system_verified=False`）、不透明绑定凭据 **`SourceMountProof` / `verify_mount_proof`**、运行期探针缺失异常 **`MountProbeUnavailableError(BoundaryError)`**、哨兵常量 **`UNSET_MOUNT_ID = object()`**，以及跨模块共用的源树约束打开原语 `open_source_confined`（同时核对 `st_dev` 与 `mount_id`，防跨设备及同设备绑定嵌套子挂载逃逸）。
   - 供本片 `qmt_fetch_cli` / `qmt_fetch` / `qmt_fetch_run` 与未来 4c `qmt_pilot` 共用（4c 传 `out_fd` / `out_abs_path`，4b 传 `None`）。
2. **最小向后兼容扩展 `backend/qmt_fsroot.py`**（配套 `backend/tests/test_qmt_fsroot.py`）：
   - **完全保持**既有公开 `assert_lock_still_held` 与 `_open_regular_probe` 的契约及异常语义 100% 不变；
   - 新增专有异常 `class LockFileMissingError(FileNotFoundError)`；
   - `acquire_lock(dir_fd, lock_name, *, tool: str, write_holder: bool = True, create: bool = True) -> int`：
     - `create=False` 时通过直接调用 `open_under(dir_fd, lock_name, flags=os.O_RDWR | os.O_NONBLOCK)` 精确隔离初始打开结果：**仅当这一次直接 `open_under` 抛出 `FileNotFoundError` 时**，才转为抛出 `LockFileMissingError`（零字节写入、零新建文件）；若初始 `open_under` 抛出 `PathEscapeError`/`IsADirectoryError` → 转 `LockDisciplineError`；若抛出其它 `OSError`（如 `EACCES`/`ENXIO`）并做 `os.stat(..., follow_symlinks=False)` 探测以识别非普通文件（`NotARegularFileError` → `LockDisciplineError`）而 `os.stat` 碰巧撞 `FileNotFoundError` → 重新上抛原 `OSError`（绝不误抛 `LockFileMissingError`）；而在已打开锁文件、`flock(LOCK_EX | LOCK_NB)` 之后调用未修改的 `assert_lock_still_held(dir_fd, lock_name, lock_fd)` 若撞 `FileNotFoundError`，则**仅在 `acquire_lock(..., create=False)` 内部本地捕获**并转为 `LockDisciplineError`；
     - `write_holder=False` 时完成上述复核后直接返回 `lock_fd`，不写 `.holder`；
     - 默认值 `write_holder=True, create=True` 100% 保持既有 S1/S4b 调用行为与公开函数语义零变更；
   - 导出公开辅助 `write_lock_holder(dir_fd: int, lock_name: str, *, tool: str) -> None`，供复用路径在全部只读准入闸、完整复用账本校验与锁后复核均通过后原子落盘 `.staging.lock.holder`。
3. **最小外科更新 `backend/qmt_manifest.py`**（配套 `backend/tests/test_qmt_manifest.py`）：
   - `MANIFEST_VERSION` 统一单次 bump `1 → 2`；
   - `committed_bytes` 正式纳入 `REQUIRED_KEYS` 与自包含形状前件的唯一共享下界校验 `_validate_committed_bytes`；
   - `source_mount.gmt_token` 与 `source_snapshot.gmt_token` 严格对称存在与同值校验（全 `source_verification` 级别在 `validate_manifest` 读/写共享层生效）；`snapshot` 级同时校验 `mount_check.gmt_token == source_snapshot.gmt_token`；
   - 导出并强制单一无内部例外链的非回显 SMB 凭据核验器 `check_smb_device` / `validate_and_canonicalize_smb_device` 与 `redact_device_for_diagnostic`（彻底废除 `qmt_manifest.py:241-243, :300` 与 `qmt_fetch_run.py:480-485` 上针对 `device` 的 `{value!r}` 回显校验，保证由设备校验源头产生的异常对象、消息、`__cause__`、validator 自身 `__context__` 及 `notes` 全零凭据泄漏）。
4. **最小扩展 `backend/qmt_fetch.py`**（配套 `backend/tests/test_qmt_fetch.py`）：
   - `_open_source_leaf(src_fd, rel, *, expected_mount_id=UNSET_MOUNT_ID, _fd_mount_id_reader=None)`、**`copy_one(..., expected_src_mount_id=UNSET_MOUNT_ID, _fd_mount_id_reader=None)`** 与 **`copy_stock(..., expected_src_mount_id=UNSET_MOUNT_ID, _fd_mount_id_reader=None)`**：增加向后兼容默认关键字参数（缺省哨兵 `UNSET_MOUNT_ID = qmt_source_boundary.UNSET_MOUNT_ID`，使独立调用在 Linux 上仍自动探测 `src_fd` 并校验 `mount_id`；仅显式传 `None` 时代表平台无 `mount_id`），将运行期钉死的 `expected_src_mount_id` 与选定 `fd_mount_id_reader` 沿 `copy_stock → copy_one → _open_source_leaf` 全链路透传至 `qmt_source_boundary.open_source_confined`（遭遇跨设备或同设备嵌套子挂载时抛出 `SourceMountCrossedError`；运行期探针不可用时抛出 `MountProbeUnavailableError(BoundaryError)`；公开生产 `run_fetch` 固定传 `_fd_mount_id_reader=None` 走系统实现，仅 `_run_fetch_for_test` 透传测试注入 reader）；
   - `_settle_rollback`（`:1097`）将 `(RunTerminated, PathEscapeError)` 扩展为 `(RunTerminated, PathEscapeError, BoundaryError)`，保证回滚失败时 `SourceMountCrossedError` 与 `MountProbeUnavailableError` 原样透传（挂 `__rollback_errors__` 与 `add_note`）而不被吞入 `RollbackIncomplete`；
   - 文件末尾增加极薄 `if __name__ == "__main__":` 委托至 `qmt_fetch_cli.main()`。
5. **向后兼容扩展 `backend/qmt_fetch_run.py`**（配套 `backend/tests/test_qmt_fetch_run.py`）：
   - 新增向后兼容导出辅助 `validate_resume_manifest_read_only(manifest: Mapping[str, object]) -> None`（与现有 `__all__` 符号并存：保留 `run_fetch`, `RunReport`, `DEFAULT_MAX_BYTES`, `STAGING_OWNER_MARKER`, `STAGING_LOCK_NAME`，另供 `qmt_fetch_cli` 复用）；
   - `RunReport` 末尾新增向后兼容字段 `failure_code: str | None = None`；
   - 公开生产入口 `run_fetch` 新增可选关键字参数 `snapshot_gmt_token` / `confirm_no_export_window` / `mount_proof` / `expected_mode` / `expected_manifest_digest` / `expected_export_log_sha256`（统一以 `skip_existing_verify` 为唯一跳过开关，凡传入 `mount_proof` 即无条件经 `verify_mount_proof(..., allow_test_proof=False)` 核验，且请求 `"snapshot"` 或 `"full"` 定级以及复用冻结快照账本均强制持有经验证的 `mount_proof`），另提供私有测试入口 `_run_fetch_for_test`（不入 `__all__`，仅测试夹具显式调用，允许 `allow_test_proof=True`）；清除 S4b `lacks_cb` 运行期回填与重复下界校验；另提供仅供 `qmt_fetch_cli` 调用的私有内部辅助 `_record_admitted_source_escape(...)`（不入 `__all__`，不作为公开库 API 导出，仅在写盘前校验边界、锁与账本摘要）。
6. **新增 CLI 入口模块 `backend/qmt_fetch_cli.py`**（配套 `backend/tests/test_qmt_fetch_cli.py`）：
   - 负责 `.staging_owner.json` 认领/复用/未认领三分支探测、`.staging.lock` 无 `O_CREAT` 复用取锁（仅捕获 `LockFileMissingError` 触发受控的缺失锁后准入重建，先完整跑完 `validate_resume_manifest_read_only` 等全量只读准入后再建锁/写 `.holder`）、O4-F7 启动序列（含缺失锁分支覆盖声明）、调用生产 `verify_source_boundary` 与 `run_fetch`（`main` 绝不注入测试探针；私有 `_run_cli_for_test` 专供测试注入）、映射退出码 `0 / 1 / 2` 与结构化 stderr/stdout 输出。

---

## 2. 核心决定（单副本：规则与验收判据同处）

### D-S5-1 · `committed_bytes` 进读侧必需键 + `MANIFEST_VERSION` 单次 bump `1 → 2` + `snapshot`/凭据闭环（已拍板：1A）

1. **版本与必需键收口（S4a §4-#13 + 大 spec O2-F8）**：
   - `backend/qmt_manifest.py` 中 `MANIFEST_VERSION = 2`（仅此一次 bump；除 `committed_bytes` 外，`failures` / `batches` / `inflight_rollbacks` / `prefilter_stats` / `quota` / `operator_attestation` / `inflight_recovery_state` 均继续走可选/条件顶层键与未知键保留通道，绝不第二次 bump）。
   - `REQUIRED_KEYS` 严格扩展为 **11 键**（原 10 键 + `"committed_bytes"`）：
     `("manifest_version", "seed", "source_snapshot", "source_mount", "pool_order", "cursor", "files", "staged_export_log", "source_verification", "source_verification_evidence", "committed_bytes")`。
   - 抽出唯一共享下界校验 `_validate_committed_bytes(payload, where="manifest")`，同时服务读侧 `validate_manifest` 与写侧 `_require_intrinsic_payload_ok`（鉴于 `_require_intrinsic_payload_ok` 在 `commit_stock`/`commit_final` 时早于 `validate_manifest` 运行，该函数**必须自包含前置形状守卫**，在任何下标索引之前通过 `_require(...)` 校验）：
     - `isinstance(payload, dict)` 且 `"committed_bytes" in payload`、为非 `bool` 且 `>= 0` 的 `int`；
     - `payload.get("files")` 必须为 `list`、每一项为 `dict` 且 `f.get("bytes")` 为非 `bool` 且 `>= 0` 的 `int`；`payload.get("staged_export_log")` 必须为 `dict` 且 `sel.get("bytes")` 为非 `bool` 且 `>= 0` 的 `int`（任意形状违规一律抛 `ManifestInvalidError`，**绝不**因提前索引漏出裸 `KeyError` 或 `TypeError`）；
     - 必须满足 `committed_bytes >= sum(f["bytes"] for f in payload["files"]) + payload["staged_export_log"]["bytes"]`（不符即抛 `ManifestInvalidError`）。
   - `check_version` 仍严格先于形状校验执行（O4-F10）：缺失 `manifest_version`（视为 `0`）或 `manifest_version == 1` → 抛 `ManifestVersionError(kind="older", found=0|1, expected=2)`；`manifest_version > 2` → 抛 `ManifestVersionError(kind="newer", found=v, expected=2)`；非整数或 `bool` → `ManifestInvalidError`。不做旧版迁移（O2-F8）。
   - `_carry_forward_persisted_keys` 因 `committed_bytes in REQUIRED_KEYS` 而不再在调用方省略它时静默回填它（缺失即由写入前/读侧校验拒掉）。
2. **`snapshot` 级与 `source_mount.gmt_token` 严格对称存在与同值校验（覆盖读/写与全定级，对齐大 spec `:802`）**：
   - **键存在对称性 + 双侧全量校验（适用于 `"partial"` / `"full"` / `"snapshot"` 全部级别）**：在 `_validate_source_mount` 与 `validate_manifest`（同时覆盖读侧 `validate_manifest` 与写侧 `_require_intrinsic_payload_ok`）执行严格对称门：
     - `has_sm = "gmt_token" in payload["source_mount"]`、`has_ss = "gmt_token" in payload["source_snapshot"]`；
     - 必须满足 **`has_sm == has_ss`**（拒绝一侧含 `"gmt_token": None` 而另一侧省略的假相等状态！）；
     - 只要 `has_sm`（即两者均有 `"gmt_token"` 键）：`source_mount["gmt_token"]` 与 `source_snapshot["gmt_token"]` **双方均必须**为匹配 `_GMT_TOKEN_RE` 的 `str`（拒 `None` / 非 `str` / 畸形串）且 **`source_mount["gmt_token"] == source_snapshot["gmt_token"]`**；否则一律抛 `ManifestInvalidError`。
     - 同步对齐既有测试夹具：`backend/tests/test_qmt_manifest.py:1264-1332, :1394-1408, :1504-1510` 补全 `source_mount.gmt_token` / `mount_check.gmt_token`；**`backend/tests/test_qmt_fetch_run.py:103-129, :2160-2180`**（`test_finalize_run_projects_snapshot_manifest_to_partial` 源自 `_seed_manifest()`，除补全 `mount_check.gmt_token` 外**必须同步在 `snapshot_manifest["source_mount"]["gmt_token"]` 写入同款 `@GMT-2026.12.01-12.00.00`** 并使用 `MANIFEST_VERSION` 才能通过 `begin_run`）；而 `backend/tests/test_qmt_fetch_run.py:6172-6174` 为 `source_verification = "full"` 零清单对账测试，删去误混入 `source_snapshot` 的多余 `"gmt_token"` 以保持非快照 `v2` `full` 账本自洽。
   - `_validate_verification_evidence` 在 `level == "snapshot"` 时，除校验 `mc.get("verified_against_mount") is True` 外，**必须同时校验 `mc.get("gmt_token") == payload["source_snapshot"]["gmt_token"]`**。
3. **端到端单一不回显 SMB 凭据红线（彻底废除既有 `!r` 回显检查并准确约束设备校验异常图）**：
   - `qmt_manifest` 导出无例外副作用的纯核验核心 `check_smb_device(raw_device: object, *, label: str = "source_mount.device") -> tuple[str | None, str | None]`（通过返 `(canonical, None)`，失败返 `(None, safe_reason)`）、公共入口 `validate_and_canonicalize_smb_device(raw_device: object, *, label: str = "source_mount.device") -> str` 与诊断脱敏函数 `redact_device_for_diagnostic(raw_device: object) -> str`：
     - **合法语法闭合集合**：仅接受非空 `str` 的无密码 `//...` SMB 形态（`//host/share[/...]` 或 `//[domain;]user@host/share[/...]`，支持 Unicode 主机名如 `//别人/share`）；剥除尾斜杠，拒绝任何非 `str`、空串、替代协议 URI（如 `smb://...`、`\\host\share`）、控制字符、`?`、`#`、`\`、authority 内空白、多个 `@`、空/`.`/`..` share 段、host 含 `:`、以及 **`userinfo` 含 `:`**（即任何 `user:password@` 或 `domain;user:password@`）。通过则剥去可选 `[domain;][user@]` 并将 `host` 转小写返回规范串 `f"//{host.lower()}/{share_path}"`。
     - **零回显与准确作用域下的全异常图零泄漏约束**：`check_smb_device` **不构造或抛出任何携带原始输入的异常**；三个核验边界（`qmt_manifest._validate_source_mount`、`qmt_fetch_run._validate_scalar_run_args`、`qmt_source_boundary.normalize_smb_device`）直接从 `check_smb_device` 获取 `safe_reason` 并在自身控制流构造目标异常，因此**所有由设备校验自身引发的异常对象**在 `args`、`__cause__`、validator 产生的 `__context__` 与 `__notes__` 中均绝不含 `raw_device` 或 `"secret"`。**诚实作用域声明**：若外部调用方在自身已经激活的 `except` 块内调用校验，Python 会将调用方既有的活动异常挂为 `__context__`；`qmt_fetch_run` 与 `qmt_fetch_cli` 严禁在任何活动异常、诊断或 `notes` 中写入未脱敏设备凭据。`redact_device_for_diagnostic` 仅对合法无密码 `//` 形态返回 `f"//<redacted>@{host.lower()}/{share_path}"`，其余一律返回 `"<redacted-invalid-device>"`。
   - **明确彻底替换既有回显路径**：
     - 在 `backend/qmt_manifest.py:300` 删除 `_require_nonempty_str(mount["device"], ...)`（其委托 `:241-243` 会用 `{value!r}` 回显原始值），改用 `check_smb_device` 直接抛 `ManifestInvalidError(safe_reason)`；
     - 在 `backend/qmt_fetch_run.py:480-485` 将 `"fstype"` 与 `"device"` 拆开校验——`"fstype"` 保持原有校验，`"device"` 彻底删除 `{val!r}` 分支，改为直接调用 `check_smb_device`（类型非 `str` 抛 `TypeError(safe_reason)`，内容非法抛 `ValueError(safe_reason)`）。
   - **明确策略（O2-F13 + §4.1）**：合法的无密码用户名（`//[domain;]user@host/share`）保留写入 `source_mount["device"]` 留痕，仅在规范比对时剥除、在错误诊断中脱敏。
4. **全面废止 S4b `lacks_cb` 运行期回填与重复下界校验，保留 R1 白盒防御**：
   - **保留** `qmt_manifest._require_no_progress_rollback` 内部对 `ob is None` 的 R1 纵深防御（R2/R4），并保留 `test_qmt_manifest.py` 中 `U21` / `U22` / `U23` 白盒单测（调整 `_r1_drop_committed_bytes`：对基准 `full` 先调 `validate_manifest` 验明合法后，再摘除 `committed_bytes` 喂入 `_require_no_progress_rollback`）。
   - **全面清除 `qmt_fetch_run.py` 中的 `lacks_cb` 运行期回填与重复下界校验**：
     - 简化 `_manifest_committed_bytes(manifest)`（`:123-143`, `:346`）：仅当 `manifest is None` 返回 `0`，其余情况在已校验 `v2` 账本上直接读取 `manifest["committed_bytes"]`（彻底移除缺键时按 `sum(files)+sel` 兜底重算的兼容分支）；
     - 删除 `_commit_stock_checked`（`:737-745`）、`_finalize_run`（`:902-925`、`lacks_cb` 与 `:933-934` 回填）、`_run_startup`（`:2282-2286`）与 `run_fetch`（`:4851-4854`）的所有缺键兼容/回填分支；
     - 删除 `qmt_fetch_run.py` 重复的下界校验 `_manifest_required_min_bytes`（`:1675-1694`、`1732-1740`、`1898-1904`），统一由 `qmt_manifest._validate_committed_bytes` 承担（`qmt_fetch_run._validate_resume_manifest` 调 `qmt_manifest.validate_manifest` 即一步闭合）；
     - 保留 `qmt_fetch_run.py:3766`/`:3788` 的 Tier 3 恢复精确退款算术 `ob - removed_bytes` 与 `:3661` 防御断言。
   - 更新既有测试夹具版本号为 `MANIFEST_VERSION`（`2`），并将原 `test_omitting_a_persisted_extension_field_carries_it_forward` 的 `committed_bytes` 参数档改钉为「省略必需键 `committed_bytes` 必被拒绝」；更新 `test_qmt_fetch_run.py` 原 `lacks_cb` 用例为双层验证（`begin_run` 直接抛 `ManifestVersionError` / `ManifestInvalidError`，且 `run_fetch` 返回结构化 `status="startup_rejected"`、`failure_code="manifest_version_mismatch"` / `"manifest_invalid"`、零写入零删除）。

**D-S5-1 验收判据**：
1. `MANIFEST_VERSION == 2` 且 `REQUIRED_KEYS` 精确为上述 11 键（不含顶层 `universe`）。
2. `manifest_version` 缺失（视为 0）/ `1` → `ManifestVersionError(kind="older", expected=2)`；`3` → `ManifestVersionError(kind="newer", expected=2)`；先于形状校验触发。
3. `v2` 账本缺 `committed_bytes`、`committed_bytes` 为 `bool`/`str`/负数、或 `committed_bytes < sum(files[].bytes) + staged_export_log.bytes` → `validate_manifest` 与 `commit_stock`/`commit_final`（含畸形 `files`/`staged_export_log` 触发 `_require_intrinsic_payload_ok`）均抛 `ManifestInvalidError`，绝不漏出裸 `KeyError`/`TypeError`。
4. 任意级别（`partial`/`full`/`snapshot`）下若 `"gmt_token"` 在 `source_mount` 与 `source_snapshot` 间存在不对称（含一侧为 `null` 一侧省略）、值为 `null`/非 `@GMT-...`、或二者不等，以及 `snapshot` 级缺少 `mount_check.gmt_token` 或不等于 `source_snapshot.gmt_token` → `validate_manifest` 抛 `ManifestInvalidError`。
5. `source_mount.device` 传入 `//u:secret@h/s`、`smb://u:secret@h/s`、`\\u:secret@h\s` 或非 `str` 时，`validate_manifest`、`_write_manifest`、直调 `run_fetch`、`normalize_smb_device` 与 CLI stderr 均拒绝，且由设备校验自身产生的异常文案、`__cause__`、validator `__context__`、`_collect_exception_diagnostics` 输出、stderr 与任何序列化输出均**零含 `"secret"` 或原始设备串**。
6. `U21` / `U22` / `U23` 白盒守卫单测全绿；`v1` 与缺 `committed_bytes` 的 `v2` 账本在 `begin_run` 抛预期异常并在 `run_fetch` 返回 `startup_rejected`（零写入零删除）。

---

### D-S5-2 · 七条源边界闸 + 挂载实例绑定与嵌套/绑定挂载隔离 + `SourceMountProof`（已拍板：4A）

承载模块：`backend/qmt_source_boundary.py`（并供 `qmt_fetch._open_source_leaf` 与 `qmt_fetch_run` 共用）。

1. **核心数据结构、不透明 `SourceMountProof` 与异常**：
   ```python
   @dataclass(frozen=True)
   class MountEntry:
       device: str
       mountpoint: str
       fstype: str
       options: tuple[str, ...] = ()
       gmt_token: str | None = None
       dev_id: tuple[int, int] | None = None   # Linux /proc/self/mountinfo 字段 2: (major, minor)
       mount_id: int | None = None             # Linux /proc/self/mountinfo 字段 0: 内核挂载实例 ID
       fs_root: str | None = None              # Linux /proc/self/mountinfo 字段 3: 挂载在文件系统内的根

   @dataclass(frozen=True)
   class SourceMountIdentity:
       fstype: str
       device: str                     # 原始无密码挂载设备串（如 //agate@192.168.5.151/QMT_Export）
       canonical_device: str           # 剥掉 [domain;][user@] 后的 //server/share
       mountpoint: str                 # 本次挂载点绝对路径（仅供留痕，不进比对判据）
       source_root: str                # 本次 norm_src（仅供留痕，不进比对判据）
       source_root_relative: str       # 导出根相对于挂载点的路径（允许空串 ""）
       gmt_token: str | None           # 仅当验证通过且请求 snapshot 模式或比较冻结快照时非 None
       export_log_sha256: str
   ```
   - `SourceMountIdentity.as_manifest_source_mount() -> dict`：产出 `{"fstype", "device", "mountpoint", "source_root", "source_root_relative", ...}`；**仅当 `self.gmt_token is not None` 时包含 `"gmt_token": self.gmt_token`**。
   - **不透明挂点凭据句柄 `SourceMountProof`**（与 `qmt_manifest.RunLedger` 同规格：`__slots__ = ("__weakref__",)`，无公开构造路径，由模块内部 `WeakKeyDictionary` 保存记录）：
     - 记录字段：`(src_dev, src_ino, src_mnt_id, canonical_device, source_root_relative, gmt_token, verified_snapshot_against_mount: bool, system_verified: bool)`。
     - **生产签发与测试签发严格物理分轨**：
       - **公开生产入口 `verify_source_boundary(...)`** 绝不接受任何可注入探针参数，固定使用真实系统探针，仅当全部闸门通过后签发 **`system_verified = True`** 的 `SourceMountProof`；
       - **私有测试入口 `_verify_source_boundary_with_probes(...)`**（不入 `__all__`，禁止被生产 `qmt_fetch_cli.main()` 或默认 `run_fetch` 调用）接受注入探针用于 `tmp_path`/CI 测试，且**无条件签发 `system_verified = False`** 的 `SourceMountProof`。
     - **单一统一无条件核验与提取入口 `verify_mount_proof(proof, src_fd, *, expected_canonical_device: str, expected_source_root_relative: str, expected_gmt_token: str | None = None, require_snapshot: bool = False, fd_mount_id_reader=None, allow_test_proof: bool = False) -> int | None`**：
       1. `proof` 确为模块私有 `_PROOF_REGISTRY` 内的真实 `SourceMountProof`；
       2. **`allow_test_proof or rec.system_verified`**（公开生产 `run_fetch` 固定传 `allow_test_proof=False`，即使面对 `_verify_source_boundary_with_probes` 签发的真实句柄也会拒绝）；
       3. `os.fstat(src_fd)` 的 `(st_dev, st_ino) == (rec.src_dev, rec.src_ino)`，且若 `rec.src_mnt_id is not None` 则 `(fd_mount_id_reader or default_fd_mount_id_reader)(src_fd) == rec.src_mnt_id`；
       4. **`rec.canonical_device == expected_canonical_device` 且 `rec.source_root_relative == expected_source_root_relative`**（阻止将共享 A 签发的凭据拼接到调用方或冻结账本中的共享 B）；
       5. 若 `require_snapshot` 为 `True`：`rec.verified_snapshot_against_mount is True` 且 `rec.gmt_token == expected_gmt_token`；
       6. 若 `expected_gmt_token is not None`（含 `require_snapshot=False` 时复用冻结快照账本）：`rec.gmt_token == expected_gmt_token`。
       - **移除独立 `proof_mount_id` 函数**：`verify_mount_proof` 在且仅在以上全部不变量校验通过后返回 `rec.src_mnt_id`（杜绝未经核验的 `proof` 影响运行期 `mount_id` 钉死状态！）；任何伪造、测试凭据越权、换 fd 或器件/相对根/token 不匹配一律抛 `ValueError`。
   - `SOURCE_BOUNDARY_ERROR_CODES`（闭合枚举）：
     `frozenset({"source_not_found", "source_path_escape", "source_mount_crossed", "source_not_readonly", "source_path_overlap", "export_log_missing", "export_log_mismatch", "mount_table_unavailable", "mount_identity_mismatch", "source_root_mismatch", "snapshot_token_mismatch", "source_forked"})`。
   - `class SourceBoundaryError(Exception)`：携带 `verdict = "FAIL_SOURCE_BOUNDARY"`、`error_code: str`、`gate: str`、`detail: str`、`escape: dict | None = None`、`admitted_source_root: bool = False`、`admitted_src_fd: int | None = None`、`admitted_src_mount_id: int | None = None`。
   - `class SourceMountForkedError(BoundaryError)`：继承自 `BoundaryError`（供 `assert_source_fd_still_at` 抛出并由 `qmt_fetch_run._assert_boundary` 原样按 `BoundaryError` 路由至 `boundary_lost`）。
   - `class MountProbeUnavailableError(BoundaryError)`：继承自 `BoundaryError`（当运行期 Linux `/proc/self/fdinfo/<fd>` 缺失或无 `mnt_id` 等挂载探针不可用时抛出；`verify_source_boundary` 准入期将其转为 `SourceBoundaryError(error_code="mount_table_unavailable")`，`qmt_fetch_run` 运行期将其统一结构化路由为 `status="boundary_lost", failure_code="mount_table_unavailable"`，与 `"source_mount_crossed"` 及 `None` 严格区分）。
   - `class SourceMountCrossedError(BoundaryError)`：从 `src_fd` 向下读取/遍历时发现跨设备或同设备异 `mount_id` 的嵌套子挂载（继承 `BoundaryError`）。

2. **`normalize_smb_device(raw_device: str) -> str`（复用共享不回显红线）**：
   - 在正常控制流调用 `qmt_manifest.check_smb_device(raw_device, label="source_mount.device")`；若不合法，直接 `raise SourceBoundaryError(error_code="mount_identity_mismatch", gate="gate_4", detail=safe_reason)`（`__cause__ is None`，全无内部凭证泄漏）。

3. **挂载表解析 `parse_mount_output`、内核挂载实例绑定 `resolve_mount_identity` 与挂载感知重开 `assert_source_fd_still_at`（P2-F4 + R91-F1）**：
   - **生产默认零旁路（P2-F4）**：
     - `mount_table_reader`：macOS 调用 `/sbin/mount`；Linux 读 `/proc/self/mountinfo`（不可读时回退 `mount`）。**严禁**任何 CLI flag 或环境变量覆盖/跳过。
     - `fd_mount_id_reader(fd: int) -> int | None`：Linux 读 `/proc/self/fdinfo/<fd>` 解析精确的 `mnt_id:\t<int>` 行（仅用标准库；Linux 上缺 `/proc/self/fdinfo/<fd>` 或无 `mnt_id` 时 fail-closed 抛 **`MountProbeUnavailableError`**）；macOS 返回 `None`。
     - **零猜测快照 token 单一来源**：`actual_token` **仅从已绑定到 `src_fd` 的挂载表条目 `entry.gmt_token` 获取**（解析自 macOS `/sbin/mount` 显式选项 `snapshot=<@GMT-...>` 或 Linux `/proc/self/mountinfo` 超级块选项 `snapshot=<@GMT-...>`，严格匹配 `_GMT_TOKEN_RE`；在真机实测验证过 `smbutil statshares` JSON 结构前，**不引入未实证的 `smbutil` 二次猜键回退**——挂载表条目无显式 `@GMT-...` 时即 `actual_token = None`，任意 `snapshot` 请求或对比均直接 fail-closed 拒为 `snapshot_token_mismatch`）。
   - **双平台格式严格解析**：
     - macOS `/sbin/mount`：`<device> on <mountpoint> (<fstype>, <opt1>, ...)`——右起定位最后 `" (" ... ")"` 并在左侧查 `" on "` 切分；仅提取显式 `snapshot=<token>`（严格匹配 `_GMT_TOKEN_RE`）。
     - Linux `/proc/self/mountinfo`：还原八进制转义，解析字段 `0` 为 `mount_id: int`、字段 `2` 为 `dev_id: (major, minor)`、字段 `3` 为 `fs_root: str`、字段 `4` 为 `mountpoint: str`、`- <fstype> <mount_source> <super_options>`，仅从 `super_options` 显式 `snapshot=<token>` 提取 `gmt_token`。
   - **挂载感知无跟随 `--source` 身份复核 `assert_source_fd_still_at(norm_src, src_fd, *, expected_mount_id=None, fd_mount_id_reader=..., label="--source") -> None`**：
     - 通过 `open_root(norm_src, create_leaf=False)`（不跟随末级符号链接，finally 中关闭重开 `re_fd`）核验 `(fstat(re_fd).st_dev, fstat(re_fd).st_ino) == (fstat(src_fd).st_dev, fstat(src_fd).st_ino)`；
     - 若 `expected_mount_id is not None`，同时核验 `fd_mount_id_reader(src_fd) == expected_mount_id` 与 `fd_mount_id_reader(re_fd) == expected_mount_id`（彻底封堵「同 `(st_dev, st_ino)` 异 `mount_id` 替换挂载恰好落在 `--source` 本身」的窗口！）；任一不符或重开失败即抛 **`SourceMountForkedError(BoundaryError)`**（`verify_source_boundary` 闸 4b/4c/终门将其转为 `SourceBoundaryError(error_code="source_forked")`；`qmt_fetch_run._assert_boundary` 使其直接按 `BoundaryError` 触发 `boundary_lost`）。
   - **将挂载记录严格绑定到已打开 `src_fd`（彻底封堵同设备绑定挂载与子树挂载）**：
     - 取 `src_st = os.fstat(src_fd)`、`src_dev_pair = (os.major(src_st.st_dev), os.minor(src_st.st_dev))`、`src_mnt_id = fd_mount_id_reader(src_fd)`；
     - **当 `src_mnt_id is not None`（Linux 及绑定挂载测试路径）**：
       1. 精确匹配 `entry.mount_id == src_mnt_id`（绝不退回按路径或仅按 `st_dev` 匹配）；若不存在或出现重复冲突，抛 `mount_identity_mismatch`；
       2. 校验 `entry.dev_id is None or entry.dev_id == src_dev_pair`；
       3. **禁止子树绑定挂载**：要求 `entry.fs_root == "/"`（若 `entry.fs_root != "/"` 或缺失，例如共享内部子树绑定 `/backup_2026_06`，直接拒 `mount_identity_mismatch`！）；
       4. 要求 `split_components(entry.mountpoint)` 是 `split_components(norm_src)` 的前缀；
     - **当 `src_mnt_id is None`（macOS `/sbin/mount` 路径）**：
       1. 对候选通过 `open_root(entry.mountpoint, create_leaf=False)`（测试注入 `stat_fn` 时调 `stat_fn`）比对 `st_dev == src_st.st_dev`；
       2. **禁止同 `st_dev` 歧义多挂载布局**：若挂载表中命中 `st_dev == src_st.st_dev` 的条目数量 `!= 1`（或 `split_components(entry.mountpoint)` 不是 `split_components(norm_src)` 前缀），一律 fail-closed 拒 `mount_identity_mismatch`；
     - **双平台统一禁止 `--source` 之下的嵌套子挂载**：扫描全挂载表，若存在任意其它挂载条目 `other` 满足 `split_components(norm_src)` 是 `split_components(other.mountpoint)` 的**严格前缀**（目录级或单文件级嵌套挂载均命中），立即抛 `SourceBoundaryError(error_code="source_mount_crossed")`！

4. **同挂载实例源树 constrained 打开原语 `open_source_confined(...)`**：
   - 定义哨兵 `UNSET_MOUNT_ID = object()`（供 `open_source_confined` 与 `qmt_fetch._open_source_leaf` / `copy_one` / `copy_stock` 共享）；
   - `open_source_confined(src_fd: int, relpath: str, *, expected_dev: int | None = None, expected_mount_id: int | None | object = UNSET_MOUNT_ID, fd_mount_id_reader=..., is_dir: bool = False) -> tuple[int, os.stat_result]`：
     - `expected_dev` 缺省取 `os.fstat(src_fd).st_dev`；**仅当 `expected_mount_id is UNSET_MOUNT_ID`** 时调用 `(fd_mount_id_reader or default_fd_mount_id_reader)(src_fd)` 自动探测并钉死 `mount_id`（因此 `copy_one` / `copy_stock` / `_open_source_leaf` 独立调用即使不传 `expected_src_mount_id`，在 Linux 上仍自动校验 `mount_id`！）；**仅显式传入 `expected_mount_id=None`** 时表示已验证平台本身无 `mount_id`（如 macOS）从而仅校验 `st_dev`；
     - 逐分量以 `O_RDONLY | O_DIRECTORY | O_NOFOLLOW` 下钻所有父目录，**每一步打开目录 fd 后**及**最终打开目标（`is_dir=True` 为 `O_RDONLY | O_DIRECTORY | O_NOFOLLOW`，`is_dir=False` 为 `open_regular_probe(..., flags=os.O_RDONLY)`）后**立即核对：
       1. `os.fstat(cur_fd).st_dev == expected_dev`；
       2. 若 `expected_mount_id is not None`：`fd_mount_id_reader(cur_fd) == expected_mount_id`（同时拦截跨设备子挂载与同设备目录/单文件绑定挂载！）。
     - 遇 `ELOOP`/`ENOTDIR` → 补全 `exc.relative_path = relpath`、`exc.escape_kind = "source_path_escape"` 原样上抛 `PathEscapeError`；
     - 遇设备或挂载实例 ID 不符 → 关闭全部中间与目标 fd 后抛出 `SourceMountCrossedError`。
   - **全源侧五处 + 拷贝下钻透传**：`verify_source_boundary` 闸 3（`export_log.csv`）、`qmt_fetch._open_source_leaf`（接收 `copy_stock` → `copy_one` 透传的 `expected_mount_id` 与 `_fd_mount_id_reader`）、`qmt_fetch_run._build_source_index`（周期目录打开）、`qmt_fetch_run` 源侧 `_verify_source_export_log` / 补拉前置复校 / 收尾复校、以及 `qmt_fetch_run._check_revisited_fatal_path`（`fatal_kind == "source_path_escape"` 分支）。

5. **七条源边界闸与权威双模式 `verify_source_boundary(...) -> tuple[int, SourceMountIdentity, SourceMountProof]`**：
   - 公开生产签名：`(src_abs_path: str, *, stg_fd: int, stg_abs_path: str, mode: Literal["baseline", "comparison"], manifest: Mapping | None = None, out_fd: int | None = None, out_abs_path: str | None = None, snapshot_gmt_token: str | None = None, keep_src_fd_on_admitted_escape: bool = False)`（**无任何探针覆盖参数**；内部私有 `_verify_source_boundary_with_probes(...)` 额外接收 `mount_table_reader` / `fd_mount_id_reader` / `stat_fn` / `fstatvfs_fn` 注入且将 `system_verified` 置 `False`）。
   - **执行顺序（先把根边界全部钉死再读 `export_log.csv`）**：
     - **全闸门 `MountProbeUnavailableError` 严格保留不降级**：准入期间 `fd_mount_id_reader` / `assert_source_fd_still_at` 抛出的 `MountProbeUnavailableError` **绝不**被任意局部重检的 `except` 吞为 `source_forked`——各局部重检块仅能 `except SourceMountForkedError:`（或先 `except MountProbeUnavailableError: raise`），由 `verify_source_boundary` 唯一外层处理器统一关 `src_fd` 并精确转为 `SourceBoundaryError(error_code="mount_table_unavailable")`！
     - **第 0 步（R84-F1）**：`src_fd = open_root(norm_src, create_leaf=False)`（失败分流：`PathEscapeError` → `source_path_escape`；其余 → `source_not_found`）。之后除「已准入 `comparison` 闸 3 `PathEscapeError` 且 `keep_src_fd_on_admitted_escape=True`」情况外，任意闸抛错必经 `_close_or_note(src_fd, exc)` 关 `src_fd`。
     - **闸 1（只读，R5-F3）**：`fstatvfs_fn(src_fd).f_flag & os.ST_RDONLY`（失败 → `source_not_readonly`）。
     - **闸 2（不重叠 + inode 互异，R4-F4 + R84-F1）**：`assert_no_path_overlap` + `assert_distinct_inodes`（失败 → `source_path_overlap`）。
     - **闸 4（挂载实例身份 + 快照 token，R19-F2 + R91-F1）**：
       - 调 `resolve_mount_identity`（含 `fs_root == "/"`、唯一性及无嵌套子挂载检查）；强制 `entry.fstype == "smbfs"` 且共享无密码 `normalize_smb_device(entry.device)` 合法；`"comparison"` 模式与 `manifest["source_mount"]` 比对（含对称校验 `source_snapshot` 与 `source_mount` 的 `gmt_token`）；
       - **单一权威快照基准 `source_snapshot.gmt_token`（`actual_token = entry.gmt_token`）**：
         - `"baseline"`：传 `snapshot_gmt_token` 时要求 `actual_token is not None and actual_token == snapshot_gmt_token` 并记 `verified_snapshot = True`、`identity.gmt_token = snapshot_gmt_token`、`proof.gmt_token = snapshot_gmt_token`；未传时 `identity.gmt_token = None`、`verified_snapshot = False`、`proof.gmt_token = None`。
         - `"comparison"`：`expected_tok = manifest["source_snapshot"].get("gmt_token")`；`source_mount` 与 `source_snapshot` 的 `"gmt_token"` 键存在性及值必完全对称相符；若 `expected_tok is not None` 要求 `actual_token is not None and actual_token == expected_tok`，**且无论本次是否请求 `--snapshot-gmt-token` 定级**均固定写入 `identity.gmt_token = expected_tok` 与 `proof.gmt_token = expected_tok`（同时若传 `snapshot_gmt_token` 亦须 `== expected_tok`；仅当传了 `snapshot_gmt_token` 时 `verified_snapshot = True`，否则 `verified_snapshot = False` 但凭据仍完整携带已核实的冻结快照 token）；若 `expected_tok is None` 且传 `snapshot_gmt_token` → `snapshot_token_mismatch`。
     - **闸 4b（相对导出根 + 反向验证 + 反向后挂载表稳定性复核，O2-F6 + S2-F1 + R91-F1 + R93-F2）**：
       - (i) 计算 `source_root_relative`（允许 `""`）；(ii) `"comparison"` 模式要求相等；
       - (iii) 反向 `rev_fd = open_root(normpath(join(entry.mountpoint, rel)))`，要求 `(fstat(rev_fd).st_dev, fstat(rev_fd).st_ino) == (src_st.st_dev, src_st.st_ino)` 且（若 `src_mnt_id is not None`）`fd_mount_id_reader(rev_fd) == src_mnt_id`；
       - (iv) **反向后挂载稳定性复核**：重读一次 `mount_table_reader()`，重新以 `src_fd` 解析确认 `(entry.mountpoint, entry.mount_id, entry.fs_root, entry.fstype, canonical_device, actual_token)` 均未变化、无嵌套子挂载且 `assert_source_fd_still_at(norm_src, src_fd, expected_mount_id=src_mnt_id, fd_mount_id_reader=...)` 成立（仅将 `SourceMountForkedError` 转 `source_forked`；`MountProbeUnavailableError` 原样上抛由外层转 `mount_table_unavailable`）。
     - **闸 4c（挂载感知分叉检查，R84-F1）**：调用 `assert_source_fd_still_at(norm_src, src_fd, expected_mount_id=src_mnt_id, fd_mount_id_reader=..., label="--source")`（**仅捕获 `SourceMountForkedError` 转为 `SourceBoundaryError(error_code="source_forked")`**；`MountProbeUnavailableError` 透传由外层转 `mount_table_unavailable`）。
     - **闸 3（`export_log.csv` 存在、普通文件确认与哈希验证，经 `open_source_confined` 读，R18-F1 + R84-F1）**：
       - 调 `fd, st = open_source_confined(src_fd, "export_log.csv", ...)`：
       - **读取/哈希前必须先显式检查 `stat.S_ISREG(st.st_mode)`**（FIFO/目录等非普通对象即使 `O_NONBLOCK` 打开成功，立即关闭 `fd` 并抛 `SourceBoundaryError(error_code="export_log_missing")`）；
       - 撞 `MountProbeUnavailableError` → 关 `src_fd`，转 `SourceBoundaryError(error_code="mount_table_unavailable")`；
       - 撞 `SourceMountCrossedError` → 关 `src_fd`，抛 `SourceBoundaryError(error_code="source_mount_crossed")`；
       - 撞 `PathEscapeError` → 当 `mode == "comparison"` 且 `keep_src_fd_on_admitted_escape=True` 时，**先复核 `assert_source_fd_still_at`**（仅捕获 `SourceMountForkedError` 关 `src_fd` 抛 `source_forked`；`MountProbeUnavailableError` 关 `src_fd` 转 `mount_table_unavailable`），再**保持 `src_fd` 打开**并连同准入期钉死的 `admitted_src_mount_id=src_mnt_id` 移交至 `SourceBoundaryError(error_code="source_path_escape", escape=..., admitted_source_root=True, admitted_src_fd=src_fd, admitted_src_mount_id=src_mnt_id)`（调用方在 `try...finally` 负责关闭）；否则常规关 `src_fd` 抛出；
       - 撞 `FileNotFoundError`/`IsADirectoryError`/`NotARegularFileError` → `SourceBoundaryError(error_code="export_log_missing")`；
       - `"comparison"` 模式校验流式 `sha256 == manifest["source_snapshot"]["export_log_sha256"]`（不符 → `export_log_mismatch`）。
     - 再次执行 `assert_source_fd_still_at(norm_src, src_fd, expected_mount_id=src_mnt_id, fd_mount_id_reader=...)`（**仅将 `SourceMountForkedError` 转 `source_forked`**；`MountProbeUnavailableError` 转 `mount_table_unavailable`），签发并返回 `(src_fd, identity, mount_proof)`。

**D-S5-2 验收判据**：
1. **七条闸独立失效 + 探针丢失精准不降级 + 同设备绑定/子树/同 inode 替换挂载拦截钉**：覆盖全部 7 闸单点失效、`mountinfo` `fs_root != "/"` 子树挂载拒绝、准入期间 `--source` 同 `(st_dev, st_ino)` 异 `mount_id` 替换挂载（在 `verify_source_boundary` 触发 `source_forked`，在 `run_fetch._assert_boundary` 触发 `BoundaryError`→`boundary_lost`）、**在 Gate 4b 稳定复核、Gate 4c、Gate 3 逃逸复核与终门复核 4 处单点注入 `MountProbeUnavailableError` 均精确报出 `mount_table_unavailable`（绝不误报 `source_forked`）**、**同 `st_dev` 异 `mount_id` 目录绑定挂载与单文件绑定挂载**（在 Gate 3、K 线拷贝、源索引扫描、前置复校、收尾复校与 fatal 重走中均抛出 `SourceMountCrossedError`）、以及 `--source` 下出现嵌套挂载点拦截（`source_mount_crossed`）。
2. **R91-F1 克隆调包 + Gate 3 `S_ISREG` 钉**：FIFO/目录 `export_log.csv` 在 Gate 3 被 `S_ISREG` 拦截为 `export_log_missing`（绝不参与哈希）；克隆调包被 `mount_id`/`st_dev` + 反向 `open_root` + 稳定性复核抓获。
3. **无密码红线 + 空相对根 + 含空格挂载点 + 双平台解析 + 挂载表无显式 token 闭锁钉**：`user:password@`、`smb://u:secret@h/s`、`\\u:secret@h\s` 被拒且校验异常及 `notes` 零回显零泄漏；合法 `user@` 留痕；`source_root_relative == ""`；macOS `/sbin/mount`（挂载条目无显式 `snapshot=<@GMT-...>` 时请求/比对快照一律 fail-closed 拒为 `snapshot_token_mismatch`）与 Linux `/proc/self/mountinfo` 均正确解析。
4. **`SourceMountProof` 6 不变量 + 生产防注入钉**：伪造 `SourceMountProof`、跨 fd 复用、`gmt_token`/`canonical_device`/`source_root_relative` 不匹配、以及**使用 `_verify_source_boundary_with_probes` 签发的合成凭据传入公开 `run_fetch`** 均被拒绝；comparison 模式即便未传 `snapshot_gmt_token` 也在 `identity` 与 `proof` 中保留冻结 `gmt_token`；基线不传 `--snapshot-gmt-token` 时 `source_mount` 不写 `gmt_token`；Linux CI 上零 `pytest.skip`。

---

### D-S5-3 · 补拉前置全量源复校 + 收尾全量源复校与三级定级 + 源重走隔离（已拍板：2A, 3a-1, 3b-1, 3c）

承载模块：`backend/qmt_fetch_run.py`（并协同 `backend/qmt_fetch.py`）。

1. **`run_fetch` 公开生产签名 vs `_run_fetch_for_test` 私有测试入口、`validate_resume_manifest_read_only` & `RunReport.failure_code`**：
   ```python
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
       snapshot_gmt_token: str | None = None,
       confirm_no_export_window: bool = False,
       mount_proof: SourceMountProof | None = None,
       expected_mode: Literal["baseline", "comparison"] | None = None,
       expected_manifest_digest: str | None = None,
       expected_export_log_sha256: str | None = None,
   ) -> RunReport:
   ```
   - `VALID_STATUSES` 扩展至 18 项（新增 `"source_file_vanished"` 与 `"source_verification_failed"`，均 `exit_code = 1`）。
   - `RunReport` 末尾追加 `failure_code: str | None = None`。
   - **共享只读复用校验入口 `validate_resume_manifest_read_only(manifest)`**：即既有 `_validate_resume_manifest`（逐层叠加 `qmt_manifest.validate_manifest`、`source_snapshot.universe` 全局不重复、`failures` 列表与不重复、`inflight_rollbacks`、`batches` 列表类型、以及 `_validate_inflight_recovery_state`——纯内存校验、零盘写），供 `qmt_fetch_cli` 与 `run_fetch` 共用。
   - **生产/测试物理隔离**：公开 `run_fetch` 固定传入 `_allow_test_proof=False` 与系统默认 `fd_mount_id_reader`（绝无探针旁路参数）；仅私有 `_run_fetch_for_test(..., _fd_mount_id_reader=..., _allow_test_proof=True)` 供 `qmt_fetch_cli._run_cli_for_test` 与测试注入使用（不入 `__all__`）。
   - **单一跳过政策**：仅 `skip_existing_verify` 一个跳过开关（同时受 `begin_run` `SkipVerifyWithEscapeError` 与凭据互斥保护）。
   - **将标量校验与只读 fd/探针核验清晰分阶段，并精确区分「Tier A 调用方前置违反 → `TypeError`/`ValueError`」与「Tier B 磁盘态/账本态失配 → 结构化 `startup_rejected`（零写零删）」**：
     - **Tier A — `_validate_scalar_run_args`（纯标量校验，严格零 I/O，不依赖盘上状态）**：
       - `confirm_no_export_window` 必为 `bool`；
       - `snapshot_gmt_token` 为 `None` 或匹配 `_GMT_TOKEN_RE`；
       - `snapshot_gmt_token is not None` 与 `confirm_no_export_window` 互斥；`skip_existing_verify` 与前述两者均互斥；
       - 独立校验 `source_mount["fstype"]` 为非空 `str`、`source_mount["source_root_relative"]` 为 `str`，并用 `qmt_manifest.check_smb_device(source_mount["device"])` 校验并取得 `caller_canonical_device`（在正常控制流直接抛 `TypeError(safe_reason)` / `ValueError(safe_reason)`，绝不触发 `qmt_fetch_run.py:480-485` 原 `{val!r}` 回显）；
       - 若 `"gmt_token" in source_mount`，其值必须为匹配 `_GMT_TOKEN_RE` 的 `str`（拒 `None`/非 `str`/畸形）；
       - **调用方请求出货级定级（`"snapshot"` 或 `"full"`）却未传 `mount_proof`**：`(snapshot_gmt_token is not None or confirm_no_export_window) and mount_proof is None` → 立即抛 `ValueError`（确保两种出货级标签 `"snapshot"` 与 `"full"` 均受经核验的 `SourceMountProof` 护航，生产 `run_fetch` 拒绝合成测试凭据）；
       - **调用方参数自相矛盾（无视 `expected_mode` 取值，含 `expected_mode=None`）**：只要 `snapshot_gmt_token is not None` 且 `"gmt_token" in source_mount`，其值必须等于 `snapshot_gmt_token`（不相等即抛 `ValueError`）；若 `expected_mode == "baseline"`，进一步要求 `("gmt_token" in source_mount) == (snapshot_gmt_token is not None)` 且相等（否则抛 `ValueError`）；
       - `expected_mode` 与 `expected_manifest_digest` / `expected_export_log_sha256` 合法性校验。
     - **Tier A — `_verify_startup_mount_proof`（只读 fd/探针核验，紧随标量校验且严格早于 `begin_run` 与任何写盘/遍历）**：
       - **只要 `mount_proof is not None`**（无论 `snapshot_gmt_token` 是否为 `None`！）：**无条件**调用 `expected_src_mount_id = verify_mount_proof(mount_proof, src_fd, expected_canonical_device=caller_canonical_device, expected_source_root_relative=source_mount["source_root_relative"], expected_gmt_token=snapshot_gmt_token, require_snapshot=(snapshot_gmt_token is not None), fd_mount_id_reader=..., allow_test_proof=_allow_test_proof)`（伪造/测试越权/换 fd/不匹配 `ValueError` 原样上抛，若 `fd_mount_id_reader` 抛 **`MountProbeUnavailableError`** → 立即返回 `status="boundary_lost", failure_code="mount_table_unavailable", manifest=None, exit_code=1`）；
       - **若 `mount_proof is None`（信任边界如实界定）**：`qmt_fetch_cli.main()` 是唯一生产入口，必定先跑完七条源边界闸并传入 `system_verified=True` 的 `SourceMountProof`；直调 `run_fetch(..., mount_proof=None)` 仅保留用于向后兼容 S4b 既有内部库级单测（例如 `backend/tests/test_qmt_fetch_run.py:6065-6084, :7177, :7228` 等验证 `source_path_escape` 生命周期的直接调用），**绝不可能产出 `"snapshot"` 或 `"full"` 定级，也绝不能复用冻结快照账本**，同时仍通过 `expected_src_mount_id = fd_mount_id_reader(src_fd)` 钉死运行期 `mount_id` 并在后续全链路执行 `open_source_confined` 与 `_assert_boundary`（若 `fd_mount_id_reader` 抛 `MountProbeUnavailableError` → 返回 `status="boundary_lost", failure_code="mount_table_unavailable", manifest=None, exit_code=1`）。
   - **边界守护携带经核验的 `mount_id`**：`_assert_boundary`（`:504-526`）在存在 `norm_src_abs` 时对 `--source` 调用 `assert_source_fd_still_at(norm_src_abs, src_fd, expected_mount_id=expected_src_mount_id, fd_mount_id_reader=...)`（其抛出 `SourceMountForkedError(BoundaryError)` 或 `MountProbeUnavailableError(BoundaryError)`，且 `_assert_boundary` 防御性地将任何 `SourceBoundaryError` 亦转为 `BoundaryError`，确保 `_check_startup_boundary:546`、`_finalize_run:954`、`_assert_recovery_boundary:2784` 与 `_handle_copy_stock_exception` 统一路由至 `status="boundary_lost"`，并区分 `failure_code="mount_table_unavailable"` 与普通失锁 `failure_code=None`）。

2. **CLI 预判摘要绑定 & 引导态精确异常路由（含 Tier B 引导态 token 核验与 `copy_one` 透传）**：
   - `begin_run` 后立刻核对 `expected_mode` 与 `expected_manifest_digest`（不符 → 零写零删 `status="startup_rejected", failure_code="manifest_state_changed"`）。
   - **Tier B 引导态（`not ledger.existed`，含 `expected_mode=None`）在任何清扫/写入之前**：同时校验 **`("gmt_token" in source_mount) == (snapshot_gmt_token is not None)` 且 `(snapshot_gmt_token is None or source_mount["gmt_token"] == snapshot_gmt_token)`**（不符即零写零删返 `status="startup_rejected", failure_code="snapshot_token_mismatch", manifest=None, exit_code=1`）。
   - **引导态（`not ledger.existed`）**：
     - `copy_one(src_fd, stg_fd, "export_log.csv", budget, expected_src_mount_id=expected_src_mount_id, _fd_mount_id_reader=...)`（透传钉死的 `mount_id` 与选定 reader 至 `_open_source_leaf`）异常分流：
       - `MountProbeUnavailableError` → `status="boundary_lost", failure_code="mount_table_unavailable", manifest=None`（CLI 映 `FAIL_SOURCE_BOUNDARY` `rc=1`）；
       - `SourceMountCrossedError` → `status="boundary_lost", failure_code="source_mount_crossed", manifest=None`（CLI 映 `FAIL_SOURCE_BOUNDARY` `rc=1`）；
       - `qmt_fetch.StockCopyFailed`（Gate 3 后源 `export_log.csv` 消失或变非普通）→ `status="startup_rejected", failure_code="source_export_log_invalid", manifest=None`（CLI 映 `FAIL_SOURCE_BOUNDARY` `rc=1`）；
     - `os.replace("export_log.csv.part", "export_log.csv")` 正前方核对 `expected_export_log_sha256`（不符 → 清理 `.part` 退账、零 manifest、`status="source_changed_mid_run", failure_code="export_log_changed_mid_run"`）；
     - **权威派生写入 `source_snapshot.gmt_token` 与 `source_mount.gmt_token`**：当 `snapshot_gmt_token is not None` 时，由已通过 `verify_mount_proof(..., require_snapshot=True)` 验证的凭据与 `snapshot_gmt_token` 同步填入 `init_manifest["source_snapshot"]["gmt_token"]` 与 `init_manifest["source_mount"]["gmt_token"]`；当 `snapshot_gmt_token is None` 时两者均不写 `"gmt_token"` 键（严格满足 D-S5-1 §2 存在对称性）。
     - 区分 `QmtSchemaError` 来源：仅 `qmt_ingest.parse_export_log` 或 `qmt_pool.prefilter` 抛出的 `(QmtSchemaError, UnicodeDecodeError)` 记 `failure_code="export_log_schema_error"`（`rc=2`）；`freeze_universe` 失败记 `failure_code="bootstrap_universe_invalid"`（`rc=1`）；
     - **引导态 `max_bytes` 触顶（O4-F8）**：无 manifest 可写，删 `.part` 保持引导态，`status="max_bytes", manifest=None, exit_code=1`。

3. **复用态源 `export_log` / staged log 校验、冻结快照强制凭据绑定、及补拉前置全量源复校**：
   - `validate_resume_manifest_read_only(manifest)` 后**严格在任何 staging 清理、恢复或写入之前**，将调用方 `source_mount` 与 `mount_proof` **强制绑定到已落盘的冻结账本**（独立于是否请求 `--snapshot-gmt-token` 定级！）：
     - 解析冻结身份 `frozen_canonical = qmt_manifest.validate_and_canonicalize_smb_device(manifest["source_mount"]["device"])`、`frozen_rel = manifest["source_mount"]["source_root_relative"]`、`frozen_fstype = manifest["source_mount"]["fstype"]`、`has_frozen_tok = "gmt_token" in manifest["source_snapshot"]`、`frozen_tok = manifest["source_snapshot"].get("gmt_token")`；
     - 校验调用方 `source_mount` 的 `(fstype, caller_canonical_device, source_root_relative)` 必须与 `(frozen_fstype, frozen_canonical, frozen_rel)` 完全一致（否则零写零删返 `status="startup_rejected", failure_code="mount_identity_mismatch", exit_code=1`）；
     - 校验调用方 `source_mount` 的 `gmt_token` **键存在性与值双对称**：必须满足 `("gmt_token" in source_mount) == has_frozen_tok` 且（当 `has_frozen_tok` 为真）`source_mount["gmt_token"] == frozen_tok`，且若 `snapshot_gmt_token is not None` 亦须 `has_frozen_tok and frozen_tok == snapshot_gmt_token`（否则零写零删返 `status="startup_rejected", failure_code="snapshot_token_mismatch", exit_code=1`）；
     - **冻结快照账本无条件强制持有效 `mount_proof`**：只要 `has_frozen_tok` 为 `True`（即使本次调用未传 `snapshot_gmt_token` 定级！），若 `mount_proof is None` → 零写零删返 `status="startup_rejected", failure_code="snapshot_token_mismatch", exit_code=1`；
     - 只要 `mount_proof is not None`（冻结快照账本必入此支）：再次调用 `verify_mount_proof(mount_proof, src_fd, expected_canonical_device=frozen_canonical, expected_source_root_relative=frozen_rel, expected_gmt_token=frozen_tok, require_snapshot=(snapshot_gmt_token is not None), fd_mount_id_reader=..., allow_test_proof=_allow_test_proof)`（`ValueError` → 零写零删返 `status="startup_rejected"`，token 不符记 `"snapshot_token_mismatch"` 其余记 `"mount_identity_mismatch"`；`MountProbeUnavailableError` → `status="boundary_lost", failure_code="mount_table_unavailable"`）。
   - `_verify_source_export_log`（`:1909`）：经 `open_source_confined` 校验源 `export_log.csv`；捕获 `MountProbeUnavailableError` → `status="boundary_lost", failure_code="mount_table_unavailable"`；捕获 `SourceMountCrossedError` → `status="boundary_lost", failure_code="source_mount_crossed"`；捕获 `PathEscapeError` → `escape_stop("source_path_escape")`；捕获缺失/非普通/不符 → `status="startup_rejected", failure_code="source_export_log_invalid"`。
   - `_verify_staged_export_log_no_recheck` 任何缺失/非普通/不符统一设 `status="startup_rejected", failure_code="staged_export_log_invalid"`（CLI 映 `FAIL_STAGING_INTEGRITY` `rc=1`）。
   - **补拉前置全量源复校**（`ledger.existed` 且 `not skip_existing_verify`，排在 staging 复校通过之后、**严格早于 `_recover_inflight` 与拷贝循环**）：
     - 逐条校验 `manifest["files"]`，每条拆成两个独立 `try` 块：
       1. `try: _assert_boundary(...)` 失败 → `status="boundary_lost"`（`MountProbeUnavailableError` → `failure_code="mount_table_unavailable"`；其余 `BoundaryError`/`LockDisciplineError` → `failure_code=None`）；
       2. `try: fd, st = open_source_confined(src_fd, rel, ...)` + 显式 `if not stat.S_ISREG(st.st_mode)` 拒非普通 + 流式 `n_bytes`/`sha256` 比对：
          - `except MountProbeUnavailableError` → `status="boundary_lost", failure_code="mount_table_unavailable", exit_code=1`（CLI → `FAIL_SOURCE_BOUNDARY`）；
          - `except SourceMountCrossedError` → `status="boundary_lost", failure_code="source_mount_crossed", exit_code=1`（CLI → `FAIL_SOURCE_BOUNDARY`）；
          - `except PathEscapeError` → 零 staging 文件删除、零进度推进，仅经 `_finalize_run(..., outcome=escape_stop("source_path_escape", ...))` 落生命周期态（保留既有 `staging_path_escape` 优先规则）；
          - `except FileNotFoundError` → 零写零删返 `status="source_file_vanished", exit_code=1`；
          - `except (NotARegularFileError, _FileVerifyMismatch)` 或非 `S_ISREG` → 零写零删返 `status="source_verification_failed", exit_code=1`；
          - `except OSError` → 零写零删返 `status="os_error", exit_code=1`。
   - **既有 S4b 回归夹具最小精确迁移**：
     - 对 `test_qmt_fetch_run.py` 中刻意在 `src_path` 缺失旧文件以测拷贝循环单股分支的 3 处 S4b 测试（`5900`、`5922`、`7075`）显式传 `skip_existing_verify=True`；
     - 对 `backend/tests/test_qmt_fetch_run.py:6644-6653`（`copy_one_and_plant_part_symlink`）与 `:7101-7110`（`plant_1m_part_symlink_then_copy`）两处 4 位置参 monkeypatch 包装器：改为接受并向 `real_copy_one` 透传 `**kwargs`（以兼容新增 `expected_src_mount_id` 与 `_fd_mount_id_reader` 关键字参数）；
     - 对 `backend/tests/test_qmt_fetch_run.py:6957-6983`（`# 8. SourceChangedMidRun`）：**严禁用 `skip_existing_verify=True` 绕过**！保持 `src_path / rel_1m` 在补拉前置全量源复校期间完好通过，随后通过测试钩子/monkeypatch 仅在前置复校通过后、`copy_stock` 执行前向 `src_path / rel_1m` 注入变更字节，完整保真 D5 `source_changed_mid_run` 回归覆盖；
     - 对 `backend/tests/test_qmt_fetch_run.py:7327-7346`（`revisit_fatal_eio`）：因 `_check_revisited_fatal_path`（`fatal_kind == "source_path_escape"`）改用 `open_source_confined`（内部走 `open_under`/`open_regular_probe` + `fstat` 而非普通叶 `os.stat`），同步将该测试的 `OSError(errno.EIO)` 注入点迁至新路径实际执行的 `qmt_source_boundary.open_source_confined`（当 `relpath == rel_1m` 时抛 `OSError(errno.EIO)`），完整保留 `os_error` 覆盖。

4. **`_build_source_index`、拷贝环透传/异常图遍历与收尾全量源复校/三级定级（大 spec §4.4 + §9-5f + 已拍板 3a-1 / 3b-1）**：
   - **`_build_source_index`（`:4028`）**：改由 `open_source_confined(src_fd, period_dir, expected_dev=..., expected_mount_id=..., is_dir=True)` 打开源周期目录；捕获 `MountProbeUnavailableError` → `status="boundary_lost", failure_code="mount_table_unavailable", manifest=last_committed_manifest`；捕获 `SourceMountCrossedError` → `status="boundary_lost", failure_code="source_mount_crossed", manifest=last_committed_manifest`。
   - **股级拷贝全链路透传 `expected_src_mount_id` 与 `_fd_mount_id_reader`**：拷贝循环调用 `copy_stock(..., expected_src_mount_id=expected_src_mount_id, _fd_mount_id_reader=...)` → `copy_one(..., expected_src_mount_id=expected_src_mount_id, _fd_mount_id_reader=...)` → `_open_source_leaf(..., expected_mount_id=expected_src_mount_id, _fd_mount_id_reader=...)` → `open_source_confined`（公开 `run_fetch` 固定传 `_fd_mount_id_reader=None`，`_run_fetch_for_test` 透传测试注入 reader，保证真实拷贝链路完整拦截同设备绑定挂载与探针丢失）。
   - **`_handle_copy_stock_exception`（`:4281`，与 `qmt_fetch._settle_rollback:1097` 联动）**：
     - 对 `exc`、`__cause__`、`__context__`、`__rollback_errors__`、`RollbackIncomplete.original`/`errors` 做统一有界图扫描（BFS 去重），按如下不可颠倒的全局严重度优先路由：
       1. 若存在任何 `staging_path_escape`（包括来自回滚清理的 staging 符号链接）→ 沿用 S4b `staging_path_escape` 优先级（附单次重读耐久核验与全诊断）；
       2. 否则若存在任何 `LockDisciplineError` 或 `BoundaryError`（例如 `SourceMountCrossedError`、`MountProbeUnavailableError`、`SourceMountForkedError`、锁/fd 失配、或携带 `BoundaryError` 的异常链）：停机返 `status="boundary_lost"`，**按次序确定 `failure_code`：若图中含 `SourceMountCrossedError` 取 `"source_mount_crossed"`，否则若含 `MountProbeUnavailableError` 取 `"mount_table_unavailable"`，否则取 `None`**；同步执行 S4b `:4305-4328` 的 `ledger.digest != pre_call_digest` 单次重读核验并保留完整诊断与回滚错误；
       3. 否则若存在 `source_path_escape` → 落 `source_path_escape` 生命周期态；
       4. 其余沿用既有 Step 2（`RunTerminated` / D6）与 Step 3（单股失败计 `failures`）。
   - **股级 `max_bytes` 触顶（3b-1）**：不跑收尾源复校，写 `partial` (`passes=[]`)。
   - **`_check_revisited_fatal_path` 源侧挂载约束（`:4195`）**：当 `fatal_kind == "source_path_escape"` 时，全部父目录与最终目标（周期目录或叶文件）一律经 `open_source_confined`（核对 `st_dev` 与 `mount_id`）打开；**继续保持非普通叶返回 `False` 的 S4b 契约**；若遇 `MountProbeUnavailableError` 或 `SourceMountCrossedError` → 立即停机返回 `status="boundary_lost", failure_code=("mount_table_unavailable" | "source_mount_crossed"), exit_code=1, manifest=last_committed_manifest`（**绝不调用 `commit_final`，磁盘保留原 `fetch_fatal_error`**）。
   - **正常跑完（`_check_revisited_fatal_path` 之后、`commit_final` 正前方）**：
     - 若本次收尾保留 `fetch_fatal_error`（`not revisited`）或 `skip_existing_verify` 为 `True`：不升格，落盘 `partial` (`passes=[]`)；
     - 否则按请求级别跑 **1 趟**（`snapshot` 或无凭据 3a-1）或 **2 趟**（`full`）：每趟前后调 `_assert_boundary` 与每条校验调 `open_source_confined` 严格分轨：
       - **外侧 `_assert_boundary` 失败** → `status="boundary_lost"`（`MountProbeUnavailableError` → `failure_code="mount_table_unavailable"`；其余普通锁/fd/分叉失绑 → `failure_code=None`，**绝不**错标 `source_mount_crossed`）；
       - **`open_source_confined` 抛 `MountProbeUnavailableError`** → `status="boundary_lost", failure_code="mount_table_unavailable"`；
       - **`open_source_confined` 抛 `SourceMountCrossedError`** → `status="boundary_lost", failure_code="source_mount_crossed"`；
       - `PathEscapeError` → `_finalize_run(..., outcome=escape_stop("source_path_escape", ...))`；
       - `FileNotFoundError` → 不调 `commit_final`，`status="source_file_vanished", exit_code=1`；
       - 失配 / 非普通 / 两趟不一致 → 不调 `commit_final`，`status="source_verification_failed", exit_code=1`；
     - 通过后单次原子 `commit_final` 落盘：`snapshot`（须持已通过 6 不变量校验的 `mount_proof`，写 `mount_check: {"gmt_token": snapshot_gmt_token, "verified_against_mount": True}` + `passes: [pass1]`）、`full`（`passes: [pass1, pass2]`, `passes_agree: True`, `operator_attestation`）、或 3a-1 无凭据（`partial`, `passes: []`）。

5. **CLI 专属私有内部已准入源根逃逸兜底 `_record_admitted_source_escape(...)`（不入 `__all__`，仅 `qmt_fetch_cli` 内部调用）**：
   - 威胁边界说明：`qmt_fetch` 为单机本地 CLI 工具，其真实信任边界是 `qmt_fetch_cli.main()` 对外应对外部挂载与文件系统竞态（而非防备已能在同进程执行任意 Python 代码的恶意调用者）；因此不引入第二套公开能力句柄，而是将 `_record_admitted_source_escape` 收回为仅供 `qmt_fetch_cli` 调用的私有内部辅助（不入 `qmt_fetch_run.__all__`）。
   - 私有签名：`_record_admitted_source_escape(src_fd: int, stg_fd: int, *, lock_fd: int, stg_abs_path: str, src_abs_path: str, expected_manifest_digest: str, escape: Mapping[str, str], expected_src_mount_id: int | None, skip_existing_verify: bool = False, _fd_mount_id_reader=None) -> RunReport`（生产 `qmt_fetch_cli.main()` 固定传 `_fd_mount_id_reader=None`，仅 `_run_cli_for_test` 传入测试注入 reader）。
   - **严格写前绑定（任意前置失败零写盘）**：
     1. 调 `_assert_boundary(stg_fd, lock_fd=lock_fd, norm_stg_abs=..., norm_src_abs=..., src_fd=src_fd, expected_src_mount_id=expected_src_mount_id, fd_mount_id_reader=...)`（`MountProbeUnavailableError` → `status="boundary_lost", failure_code="mount_table_unavailable"`；其余边界或锁失配 → `status="boundary_lost"`）；
     2. 调 `loaded_manifest, loaded_digest = _read_manifest_with_digest(stg_fd)` 与 `ledger = begin_run(stg_fd, skip_existing_verify=skip_existing_verify)` 并强制 `ledger.existed and loaded_digest == expected_manifest_digest and ledger.digest == expected_manifest_digest`（任一不符或异常 → 零写盘 `status="startup_rejected", failure_code="manifest_state_changed"`）；
     3. 仅以上全部通过后，以随 `expected_manifest_digest` 一并读出的 **`loaded_manifest`**（而非 `RunLedger`）作为 `last_committed_manifest`，连同复制规范后的 `escape` 调用 `_finalize_run(stg_fd, loaded_manifest, outcome=escape_stop("source_path_escape", ...), ledger=ledger, ...)`。
   - **严格遵循 S4b `_finalize_run` 优先级表（`qmt_fetch_run.py:988-1015`）**：① 遇 `staging_path_escape` 升级为 `status="staging_path_escape"`；② 提交前失锁/源 fd 失绑降为 `boundary_lost`（含 `MountProbeUnavailableError` → `failure_code="mount_table_unavailable"`）；③ 其余 `commit_final` 普通 `OSError` **保留主停机状态 `status="source_path_escape"`**，同时在 `notes` 与诊断中写入 `final_commit_durability=...` 与具体 `OSError`。

**D-S5-3 验收判据**：
1. 直调 `run_fetch(..., snapshot_gmt_token=...)` 或 `run_fetch(..., confirm_no_export_window=True)` 若未传合法 `mount_proof`、传错 `device`/`source_root_relative`、换 `src_fd`、**传入 `_verify_source_boundary_with_probes` 签发的合成测试凭据**、或在 `snapshot_gmt_token=None` 时传入未通过 6 不变量校验/跨共享 `mount_proof` → 在参数校验抛 `ValueError` 被拒（零写盘）；`expected_mode=None` 且 `snapshot_gmt_token` 与 `source_mount.gmt_token` 不等/不对称 → 零写零清扫被拒；**冻结快照账本复用缺失 `mount_proof`（含源字节全相符且 `snapshot_gmt_token=None` 的直调复用）、调用方 `source_mount.gmt_token` 缺失/不对称、或拿共享 A 的真实凭据与 `source_mount` A 续跑已冻结共享 B（即使 `@GMT-...` token 相同）** → 均在恢复与写盘之前拒为 `startup_rejected`（`snapshot_token_mismatch` / `mount_identity_mismatch`, 0 写 0 删)；确认 `_record_admitted_source_escape` 不在 `qmt_fetch_run.__all__` 中，且其遇 `expected_manifest_digest` 失配或边界/探针丢失时均零写盘拒绝。
2. 补拉前置复校与全源侧异常路由：`source_file_vanished` / `source_verification_failed` / `SourceMountCrossedError`（`failure_code="source_mount_crossed"`）/ **`MountProbeUnavailableError`（在 `_verify_startup_mount_proof`、`_assert_boundary`、引导 `copy_one`、股级 `copy_stock`、`_open_source_leaf` 与全部 confined open 调用点均精确路由为 `boundary_lost` + `failure_code="mount_table_unavailable"`，与普通失锁 `failure_code=None` 严格区分）**；确认独立调用 `copy_one` / `copy_stock` / `_open_source_leaf` 使用默认哨兵 `UNSET_MOUNT_ID` 时在 Linux 路径仍自动探测 `fd_mount_id_reader(src_fd)` 并拦截同 `st_dev` 异 `mount_id` 绑定挂载；staged `export_log.csv` 无 P2-F3 欠账失效设为 `staged_export_log_invalid`；`test_qmt_fetch_run.py:6644-6653` / `:7101-7110` 包装器透传 `**kwargs`、`:6957-6983`（D5 回归）与 `:7327-7346`（重走 `EIO`）完整迁移保真，`:103-129, :2160-2180`（snapshot 投影 `partial`）对齐 `v2` 通过 `begin_run`。
3. `_check_revisited_fatal_path` 在源侧遇跨设备或同设备绑定挂载（或探针不可用）→ 返回 `boundary_lost` (`source_mount_crossed` / `mount_table_unavailable`)、不调 `commit_final`、磁盘 `fetch_fatal_error` 原样保留（非普通叶仍返 `False`）。
4. 三级定级（`snapshot`/`full`/3a-1 `partial`/3b-1 `max_bytes`/引导 `max_bytes` 零 manifest/零工作量升级复跑/独立边界探针 `ENOENT`→`boundary_lost`）全部闭环。

---

### D-S5-4 · 规范锁生命周期与 `qmt_fetch` CLI（已拍板：5A）

承载模块：`backend/qmt_fetch_cli.py`（公开生产入口 `main(argv=None) -> int`，仅使用真实系统探针与生产 `verify_source_boundary`/`run_fetch`；另提供私有测试入口 `_run_cli_for_test(argv, *, mount_table_reader=..., fd_mount_id_reader=..., stat_fn=..., fstatvfs_fn=...)` 仅走 `_verify_source_boundary_with_probes` / `_run_fetch_for_test`，不入 `__all__` 且不被 `main()` 调用）+ `backend/qmt_fetch.py` 末尾 `if __name__ == "__main__": raise SystemExit(main())`。

1. **CLI 参数（对齐大 spec §4.4 / §4.6）**：
   - 必需：`--source <path>`、`--dest <path>`、`--seed <str>`；
   - 可选：`--quota SH=..,SZ=..,BJ=..`、`--max-bytes <int>`（默认 3 GiB）、`--skip-existing-verify`、`--snapshot-gmt-token <token>`、`--confirm-no-export-window`。
   - **严禁出现** `--skip-first`、`--output`、`--allow-nonsmb-source` 或任何 env 旁路。任意参数非法 / 互斥 → stderr 输出明确原因，退出码 **`2`**。

2. **权威启动序列、复用准入改动约束与统一 `RunReport` 映射（O4-F7 + R65-F1 + R91-F2 + O2-F8）**：
   1. **纯路径规范化与早重叠检查**（零 `realpath()`，O4-F17）：先调 `assert_no_path_overlap({"--source": norm_src, "--dest": norm_dest})`（重叠即报 `FAIL_SOURCE_BOUNDARY` / `source_path_overlap`，`rc=1`，不碰 `--dest`）。
   2. **`--dest` 认领 / 复用准入与规范锁 `.staging.lock` 获取**：
      - **首次使用分支**（`claim_dir`）：创建 `<dest>`、`.staging.lock`、`.staging.lock.holder`、`.staging_owner.json`（若后续源边界闸失败，这 4 个合规的 R60-F3 引导态产物合法留存于盘上供修好后原样重跑自愈）。
      - **复用分支**（`claim_dir` 抛 `DirectoryExistsError`）的改动不变量明确分档（且 `.staging.lock.holder` **绝不在全部准入与锁后复核完成之前写入**）：
        - **正常复用（`.staging.lock` 已存在）**：遵守大 spec §4.6 `:858-864`「先 `open_root(--dest)` → 锁前归属检查 → 取 `.staging.lock` → 持锁读 manifest 判模式 → 源边界闸」；直到**全部复用准入与锁/源复核通过之后**才写 `.staging.lock.holder`（从而对包括 `v1`/`v3` 账本、畸形账本、`seed` 不符、P2-F3 互斥、源边界拒绝或锁后漂移在内的任意启动拒绝均**严格保持 0-byte / 0-file delta**）；
        - **缺失锁复用（`.staging.lock` 初始 `open_under` 即缺失的已归属目录，依大 spec §4.5 `:682` 仅在 S5 §4 显式覆盖范围下对 `:858-864` 取锁顺序做受控收窄调整）**：
          - 触发条件**严格唯一限定**为 `acquire_lock(..., write_holder=False, create=False)` 的初始 `open_under` 抛出 **`LockFileMissingError`**（而 `assert_lock_still_held` 公有行为 100% 不变，仅在 `acquire_lock(..., create=False)` 内部本地将 `flock` 后的 `FileNotFoundError` 转为 `LockDisciplineError`，且初始打开的二次 `os.stat` 竞态 `ENOENT` 亦不抛 `LockFileMissingError`，**绝不**误入缺失锁重建分支！）；
          - 在全部只读准入未通过前 **绝不创建 `.staging.lock` 或 `.holder`**（全部只读预准入拒绝均严格保持 **0-byte / 0-file delta**，且必须包含 **`qmt_fetch_run.validate_resume_manifest_read_only(manifest)`** 校验扩展字段/恢复状态）；仅当全部只读准入闸（含 `comparison` 模式下闸 3 命中 `admitted_source_root=True`）均通过后，方才调用 `acquire_lock(..., write_holder=False, create=True)` 重建并锁定 `.staging.lock`（此时唯一新建 `.staging.lock` 属**明确允许的后准入恢复增量**，且**严禁**为凑零增量而 `unlink` 已发布的锁文件），随后立即执行完整持锁复核（`assert_fd_still_at`、`verify_owner_marker`、`seed`、重读 `_read_manifest_with_digest` + `validate_resume_manifest_read_only`、与 `assert_source_fd_still_at`），通过后再写 `.staging.lock.holder`；
        1. `stg_fd = open_root(norm_dest, create_leaf=False)`；
        2. 锁前只读核验归属：`owner = verify_owner_marker(...)` + `owner.get("seed") == seed`（缺/坏标记 → `probe_unclaimed_dir(stg_fd, STAGING_LOCK_NAME)` 三分支指引 `rc=1`，**0 字节写入**；`PathEscapeError` → `FAIL_STAGING_INTEGRITY` `rc=1`；`seed` 不符 → `FAIL_MANIFEST_INVALID` `rc=1`）；
        3. **无 `O_CREAT` 打开并取复用锁**：尝试 `lock_fd = acquire_lock(stg_fd, STAGING_LOCK_NAME, tool="qmt_fetch", write_holder=False, create=False)`：
           - **锁文件存在（正常复用）**：零写盘取得内核 `flock` → 持锁后复核 `assert_fd_still_at(norm_dest, stg_fd)` + `owner2 = verify_owner_marker(...)` + **`owner2.get("seed") == seed`** → 只读读取 `_read_manifest_with_digest(stg_fd)` 并调用 **`validate_resume_manifest_read_only(manifest)`**（覆盖全部扩展字段与恢复状态）并判定模式/检查 `seed`/检查 P2-F3 `skip_existing_verify` 互斥 → 运行 `verify_source_boundary(..., keep_src_fd_on_admitted_escape=True)`。正常准入返回 `(src_fd, identity, mount_proof)` 后立即在 `try...finally` 托管 `src_fd` 并包裹 `try: src_mnt_id = verify_mount_proof(mount_proof, src_fd, expected_canonical_device=identity.canonical_device, expected_source_root_relative=identity.source_root_relative, expected_gmt_token=identity.gmt_token, require_snapshot=(snapshot_gmt_token is not None), fd_mount_id_reader=..., allow_test_proof=...) except MountProbeUnavailableError:`（**显式关闭 `src_fd`、不写 `.holder`、退出 `rc=1` 输出 `FAIL_SOURCE_BOUNDARY` + `mount_table_unavailable`**；成功则保留准入期钉死的 `src_mnt_id`，**绝不在后续步骤直接重读 `fd_mount_id_reader(src_fd)`**）。任一失败即在写 `.holder` 前以 **0-byte / 0-file delta** 退出 `1`；
           - **锁文件初始 `open_under` 缺失（捕获 `LockFileMissingError`，已被归属目录上外部删锁）**：**绝不**在准入前 `O_CREAT` 创建锁文件！先全部只读执行 `_read_manifest_with_digest(stg_fd)` + **`validate_resume_manifest_read_only(manifest)`** + `seed` + P2-F3 互斥 + `verify_source_boundary(..., keep_src_fd_on_admitted_escape=True)`（正常准入立即按同上 `try...finally` 托管 `src_fd` 并 `try...except MountProbeUnavailableError:` 包裹 `verify_mount_proof(...)` 提取 `src_mnt_id`，若探针不可用则关闭 `src_fd`、**不建锁不写 `.holder`** 并退出 `rc=1` 输出 `FAIL_SOURCE_BOUNDARY` + `mount_table_unavailable`；若命中已准入逃逸则直接取 `src_mnt_id = err.admitted_src_mount_id`；上述任意只读预准入拒绝即以 **0-byte / 0-file delta** 退出 `1`）；仅当全部只读准入通过（含 `admitted_source_root=True` 逃逸），方才调用 `lock_fd = acquire_lock(stg_fd, STAGING_LOCK_NAME, tool="qmt_fetch", write_holder=False, create=True)`（此唯一新建 `.staging.lock` 为受控的后准入增量），并在持锁后立即完整复核 `assert_fd_still_at(norm_dest, stg_fd)` + `verify_owner_marker`（含 `seed`）+ 重读 `_read_manifest_with_digest(stg_fd)` 确认摘要仍等于 `existing_digest`（引导态仍 `None`）及 `validate_resume_manifest_read_only(manifest)` + `assert_source_fd_still_at(norm_src, src_fd, expected_mount_id=src_mnt_id, fd_mount_id_reader=...)`——**显式先 `except MountProbeUnavailableError:`**（不写 `.holder`、不调 `run_fetch`、`FAIL_SOURCE_BOUNDARY` + `mount_table_unavailable` 停机退出 `1`），其余 `BoundaryError`/失配均 fail-closed 退出 `1`（**绝不写 `.holder` 或进入 `run_fetch`**，且绝不 `unlink` 已创建的 `.staging.lock`）；
        4. **全部准入闸、全量只读复用校验与锁后复核通过、发布 `.staging.lock.holder` 正前方**：使用准入期钉死的 `src_mnt_id`（正常准入来自 `verify_mount_proof`，已准入逃逸来自 `err.admitted_src_mount_id`，**绝不重新探测 `fd_mount_id_reader(src_fd)`**）再次执行 `assert_fd_still_at(norm_dest, stg_fd, label="--dest")`、`assert_lock_still_held(stg_fd, STAGING_LOCK_NAME, lock_fd)` 与 `assert_source_fd_still_at(norm_src, src_fd, expected_mount_id=src_mnt_id, fd_mount_id_reader=...)`（**显式先 `except MountProbeUnavailableError:` → 阻止写 `.holder` 并以 `FAIL_SOURCE_BOUNDARY` + `mount_table_unavailable` 退出 `rc=1`**；失锁则以 `boundary_lost` 退出 `rc=1`，绝不往被替换目录下写 `.holder`！），通过后方才调用 `write_lock_holder(stg_fd, STAGING_LOCK_NAME, tool="qmt_fetch")`；
        5. **处理已准入源根闸 3 逃逸**：若 `verify_source_boundary(..., keep_src_fd_on_admitted_escape=True)` 抛 `SourceBoundaryError(admitted_source_root=True, admitted_src_fd=..., admitted_src_mount_id=..., escape=...)`，CLI 立即在 `try...finally` 托管 `admitted_src_fd`（确保 `_close_or_note` 必关闭）并固定取 `src_mnt_id = err.admitted_src_mount_id`，经第 3/4 步同款锁/fd/源挂载复核（若缺失锁则按第 3 步先建锁并复核；**并在调用 `write_lock_holder` 正前方重读 `cur_manifest, cur_digest = _read_manifest_with_digest(stg_fd)` 核验 `cur_digest == existing_digest` 与 `validate_resume_manifest_read_only(cur_manifest)`**，若期间被外部替换则拒绝写 `.holder`、拒绝调 `_record_admitted_source_escape` 并以 `FAIL_MANIFEST_INVALID` / `manifest_state_changed` 退出 `rc=1` 保持已有锁复用零增量；**若遇 `MountProbeUnavailableError` 直接以 `FAIL_SOURCE_BOUNDARY` + `mount_table_unavailable` 并附带观察到的 `source_path_escape` 诊断退出 `rc=1`，不写 `.holder`**；若其余失锁则直接按 `boundary_lost` + 附带观察到的 `source_path_escape` 诊断退出 `rc=1`，不写 `.holder`），全部通过后再写 `write_lock_holder` 并调用 `report = qmt_fetch_run._record_admitted_source_escape(..., src_abs_path=norm_src, expected_manifest_digest=existing_digest, escape=err.escape, expected_src_mount_id=src_mnt_id, _fd_mount_id_reader=...)`（`main()` 传 `_fd_mount_id_reader=None`，`_run_cli_for_test` 传入注入 reader），**并将返回的权威 `RunReport` 交由下方统一 `RunReport` 映射器处理**——遵从 S4b `_finalize_run` 优先级表（`staging_path_escape` → `FAIL_STAGING_INTEGRITY`；提交前失锁/失绑/探针不可用 → `boundary_lost`；主 `source_path_escape` 连带 `commit_final` 普通 `OSError` → 保持 **`FAIL_SOURCE_BOUNDARY`** 同时完整输出 `final_commit_durability=...` 与 I/O 错误诊断），绝不掩盖任何收尾失败或耐久不确定注记；
        6. 正常准入后调用 `run_fetch`（测试入口调 `_run_fetch_for_test`），传入 `src_abs_path=norm_src, mount_proof=mount_proof, expected_mode=mode, expected_manifest_digest=existing_digest, expected_export_log_sha256=(identity.export_log_sha256 if mode == "baseline" else None)`，经同一映射器输出并退出。

3. **统一 `RunReport` → 退出码与声明错误码映射（精确无二义）**：
   - **`rc = 0`**：`report.status == "completed"`；stdout 打印运行摘要（`status`、`source_verification`、`added`/`skipped`/`failed`、`committed_bytes`）。
   - **`rc = 2`**：仅两种情形——① CLI 参数非法/互斥；② `report.status == "startup_rejected" and report.failure_code == "export_log_schema_error"`（源 `export_log.csv` 为普通文件且内容违反 schema；缺失/非普通走 `FAIL_SOURCE_BOUNDARY` `rc=1`）。
   - **`rc = 1`**：其余一切失败，stderr 按 `status` 与 `failure_code` 精确打印（若 `report.notes` / `report.diagnostics` 含 `final_commit_durability=` 等耐久附注，必须随错误诊断一并输出到 stderr）：
     - `source_path_escape`、`failure_code in {"source_mount_crossed", "source_export_log_invalid", "mount_table_unavailable"}` 或准入 `SourceBoundaryError` → **`FAIL_SOURCE_BOUNDARY`**（含 `source_boundary_error: ...` / `mount_table_unavailable`）；
     - `source_file_vanished`、`source_verification_failed`、`source_changed_mid_run`、`source_ambiguous` → 对应错误码与换新 staging 指引；
     - `staging_path_escape`、`staging_recheck_failed`、`tracked_target_corrupted`、`tracked_target_repair_failed`、`LockDisciplineError`、`failure_code in {"staged_export_log_invalid", "skip_verify_with_escape", "owner_marker_invalid"}` → **`FAIL_STAGING_INTEGRITY`**；
     - `ManifestInvalidError`、`ManifestVersionError`、`failure_code in {"manifest_invalid", "manifest_version_mismatch", "seed_mismatch", "manifest_state_changed", "inflight_invalid", "snapshot_token_mismatch", "mount_identity_mismatch"}` → **`FAIL_MANIFEST_INVALID`**；
     - `max_bytes`、`LockUnavailableError`、`boundary_lost`、`rollback_incomplete`、`os_error` 等 → 对应状态码与完整诊断/`notes`。

**D-S5-4 验收判据**：
1. **O4-F7 启动序列钉**：引导/首次与复用均严格先 `_read_manifest_with_digest(stg_fd)` 后 `open_root(--source)`。
2. **复用准入改动约束 + 全量只读复用校验 + 探针丢失禁写 `.holder` + 开放至持锁间删锁钉**：① `.staging.lock` 在盘复用遇 `v1`/`v3`、畸形 manifest、**扩展字段异常（如 `batches: {}`）**、`seed` 不符、源边界拒绝或 `source_mount.gmt_token` 失配时，断言 `--dest` 下文件集合/内容/mtime（含 `.staging.lock.holder`）**0-byte / 0-file delta**；② `.staging.lock` 初始打开缺失（`LockFileMissingError`）目录遇上述任意**只读预准入拒绝**（含 `v1`/`v3`/seed/`batches: {}`/Gates 0-4c/3-mismatch/3-missing）时，同样断言 **0-byte / 0-file delta**（绝不新建 `.staging.lock`）；③ 缺失锁目录全部只读准入通过后新建 `.staging.lock` 并做全套持锁重验（重验漂移时拒绝写 `.holder` 并拒绝执行 `run_fetch`，保留新建的 `.staging.lock` 且不违规 `unlink`；**在缺失锁持锁后重验及写 `.holder` 前终检处注入 `MountProbeUnavailableError`** 时均阻止写 `.holder`、拒绝调 `run_fetch`/`_record_admitted_source_escape` 并输出 `FAIL_SOURCE_BOUNDARY` + `mount_table_unavailable`）；④ 若 `.staging.lock` 初始打开成功而在 `flock` 之后被外部删去，仅在 `acquire_lock(..., create=False)` 内部本地将 `assert_lock_still_held` 的 `FileNotFoundError` 转为 `LockDisciplineError`（`FAIL_STAGING_INTEGRITY` + 0-byte delta，**绝不**误走缺失锁重建；同时单测证实公开 `assert_lock_still_held` 保持原 `FileNotFoundError` 不变，且 `_open_regular_probe` 式二次 `os.stat` 竞态 `ENOENT` 不抛 `LockFileMissingError`）；⑤ 锁在源边界闸期间被调包时，阻止 `.staging.lock.holder` 写入并以 `boundary_lost` 停机。
3. **已准入逃逸收尾优先钉**：闸 3 撞源侧符号链接（含传下真实 `admitted_src_fd`），覆盖 4 种收尾结局——① `commit_final` 遇 `fetch_manifest.json` 符号链接 → `FAIL_STAGING_INTEGRITY`；② 锁失控/源 fd 失绑 → `boundary_lost`；③ `commit_final` 遇普通 `EIO` → `FAIL_SOURCE_BOUNDARY` 且 stderr 明确含 `final_commit_durability=...` 与主源逃逸及 I/O 诊断；④ 写 `.holder` 正前方重读发现外部替换 manifest → 阻止写 `.holder`、保持已有锁零增量并以 `FAIL_MANIFEST_INVALID` / `manifest_state_changed` 退出 `rc=1`（另覆盖在步骤 3 紧接准入后 `verify_mount_proof` 抛 `MountProbeUnavailableError` 时关闭 `src_fd`、不建锁不写 `.holder` 并以 `FAIL_SOURCE_BOUNDARY` + `mount_table_unavailable` 退出 `rc=1`）。
4. **§9-5n 真实子进程 `SIGKILL` 锁释放与 Tier 1 恢复钉**：使用**仅存在于 `backend/tests/` 的测试子进程夹具**（调用私有测试入口 `qmt_fetch_cli._run_cli_for_test`，通过函数签名注入 `mount_table_reader` 与 `fstatvfs_fn`，并在 `qmt_fetch.copy_stock` 的 `"before_commit"` 钩子处写就绪信号后挂起，生产 `main()` 零测试旁路），父进程收到信号后发送 `SIGKILL`、记录 `.staging.lock` 的 `(st_dev, st_ino)` 并确认 `.staging.lock` 与 `.inflight.json` 仍留盘，随后再次调用 `qmt_fetch_cli._run_cli_for_test(...)` 无需手工删锁，断言：① `.staging.lock` 的 `(st_dev, st_ino)` 原封复用；② `rc == 0`；③ 落盘 `v2` manifest 精确记录 Tier 1 恢复（`inflight_rollbacks[f"{market}:{idx}"] == 1`、`inflight_recovery_state` 已清除、`.inflight.json` 已删、合法 `committed_bytes` 与 `source_verification`）。
5. **退出码与声明错误码钉**：覆盖 `rc=0`、`rc=2`（bad CLI args / `export_log_schema_error`）、`rc=1`（`FAIL_SOURCE_BOUNDARY` 含晚发 `export_log` 消失与 `source_mount_crossed`、`FAIL_STAGING_INTEGRITY` 含 `staged_export_log_invalid`、`FAIL_MANIFEST_INVALID`、`source_file_vanished`、`source_verification_failed`、`max_bytes`、`LockUnavailableError`）；`python -m qmt_fetch` 与 `python backend/qmt_fetch.py` 入口可用，且生产 `main()` 绝不接受任何探针注入或环境变量旁路。

---

## 3. S4a / S4b 交接清单逐条核销表

| 来源条目 | 交接事项 | S5 落位与闭合方式 |
|---|---|---|
| S4a §4-#13 | `committed_bytes` 进读侧必需键，并与其它必需键改动合并只 bump 一次 `manifest_version` | **D-S5-1**：单次 bump `MANIFEST_VERSION = 2`，`committed_bytes` 进 `REQUIRED_KEYS` |
| S4a §4-#14 | D5 持久防线（补拉前置全量源复校）改动须保底 | **D-S5-3**：`run_fetch` 复用态恢复前全量源复校，零删除拒启动 |
| S4b §0.3 | 七条源边界闸（`mount` 解析、`resolve_mount_identity`、`open_root`/`claim_dir`/`acquire_lock` CLI） | **D-S5-2 + D-S5-4**：`qmt_source_boundary.py` + `qmt_fetch_cli.py` + `qmt_fsroot` 复用无创建锁与延迟 holder |
| S4b §0.3 & §5 | 补拉前置全量源 CSV 哈希复校（含 `source_file_vanished`） | **D-S5-3**：`run_fetch` 恢复前全量复校，区分 `source_file_vanished`、`source_verification_failed` 与 `source_mount_crossed` |
| S4b §0.3 & §5 | 收尾全量源复校与 `source_verification`（`snapshot` / `full` / `partial`）定级 | **D-S5-3**：`run_fetch` 在 `commit_final` 前执行收尾复校与三级定级（含 `SourceMountProof` 绑定） |
| S4b §2.1 | 规范锁 `.staging.lock` 内核 `flock` 获取、归属核验与调用 `run_fetch` 契约 | **D-S5-4**：`qmt_fetch_cli.py` 按规范常量与 O4-F7 序列取锁并全程持有 |

---

## 4. 本文件在 S5 范围内覆盖或细化的上游语句表（按字面量枚举，逐句列名）

**不列名即不覆盖。** 未列于下表的大 spec 与 S4a/S4b 契约语句继续有效。

| 上游出处 | 原语句要点 | 被本文件哪条覆盖 / 细化 |
|---|---|---|
| 大 spec §4.4 :371 & §9-5f :1169 | 「收尾复校对每一次 fetch 都要跑（首次也不例外）」「未传凭据时定级 `partial`」 | **D-S5-3（3a-1 / 3b-1）**：① 股级 `max_bytes` 触顶不做收尾定级（保持 `partial` / `passes=[]`），引导 `export_log.csv` 触顶不提交 manifest（O4-F8）；② 正常跑完即使未传 `snapshot`/`full` 凭据（且未 `--skip-existing-verify`），仍跑 1 趟收尾全量源复校（漂移/缺失必败），通过后按 `qmt_manifest.py:644` 落盘 `partial` (`passes=[]`) |
| 大 spec §4.6 :858-864 | 「`open_root(--dest)` → 取 `.staging.lock (LOCK_EX)` → 读 manifest 判模式 → 源边界闸」无例外锁先于读序列 | **D-S5-4（仅初始打开缺失锁复用分支受控收窄）**：正常存在锁复用严格保留原锁先于读序列；仅当已归属目录上初始直接 `open_under(O_RDWR | O_NONBLOCK)` `.staging.lock` 抛出 `LockFileMissingError` 时，依 §4.5 `:682` 先全部只读完成归属、全量 `validate_resume_manifest_read_only`、P2-F3 与源边界准入，全通过后再 `create=True` 重建锁并于持锁下全量重验后方可写 `.holder`（公有 `assert_lock_still_held` 保持 100% 不变；仅 `acquire_lock(..., create=False)` 内部本地将 `flock` 后的 `FileNotFoundError` 转为 `LockDisciplineError`，绝不误入重建） |
| 大 spec §4.6 :927 & :1019 | `source_mount` 原始 `device` 全文写入留痕；`snapshot` 级另比 `gmt_token` | **D-S5-1 & D-S5-2（Decision 3c + 4A）**：① 强化 §4.1 零凭据落盘边界，抽出不回显无内部异常链 `check_smb_device`，遇 `user:password@`、替代协议或非 `str` 彻底替换 `qmt_manifest.py:241-243,:300` 与 `qmt_fetch_run.py:480-485` 原 `{value!r}` 报错并保证由设备校验源头产生的异常对象/文案/validator `__context__`/`__cause__` 全零凭据泄漏（无密码 `user@` 保留留痕）；② `snapshot` 凭据严格单源取自已绑定挂载表条目的显式 `snapshot=<@GMT-...>` 选项，不引入未经实证的 `smbutil` 二次猜键；并强制 `source_snapshot.gmt_token` 与 `source_mount.gmt_token` 键存在对称与同值及 `SourceMountProof` 6 不变量绑定 |
| 大 spec §4.4 :350-353 & S4b §0.3 :22 | 补拉默认对「所有先前已拷文件」重算源 sha256（含 `source_file_vanished`） | **D-S5-3**：固化执行顺序为「`export_log.csv` 与 P2-F3 staging 复校之后、`.inflight.json` 崩溃恢复之前」，按「源漂移/缺失零写零删 vs 已准入源树逃逸仅落生命周期 vs 跨挂载 `source_mount_crossed` vs 探针丢失 `mount_table_unavailable`」严格分流 |
| S4b 契约 §2.2 :167 & `RunReport` | `RunReport.status` 闭合集合 16 项、16 字段 | **D-S5-3**：`status` 扩展至 18 项（新增 `source_file_vanished`、`source_verification_failed`）；`RunReport` 末尾追加默认 `None` 的 `failure_code` |
| S4b 契约 D-S4b-1 :227, :231, :243-250, :273, :275, :285, :287, :293; D-S4b-2 :302, :343-344, :369, :386-387, :395, :399; D-S4b-3 :417; D-S4b-4 :430, :436, :441, :447, :449, :470, :496(c), :497(b) 及 `qmt_fetch_run.py` :123-143, :346, :737-745, :902-934, :1675-1694, :1732-1740, :1898-1904, :2282-2286, :4851-4854 | 旧账本缺 `committed_bytes`（`lacks_cb`）的启动期兼容、运行期回填分支、`_manifest_committed_bytes` 兜底求和及重复下界校验 | **D-S5-1（Decision 1A）**：`MANIFEST_VERSION` 升至 `2` 且 `committed_bytes` 进 `REQUIRED_KEYS` 后，正式**废止**上述全部 S4b 运行期 `lacks_cb` 兼容/回填分支、`qmt_fetch_run` 重复下界校验及 `_manifest_committed_bytes` 缺键求和兜底（仅 `manifest is None` 返 `0`，`v1` 与缺键 `v2` 在 `begin_run` 即拒，下界校验统一收口于自包含形状前件的 `qmt_manifest._validate_committed_bytes`）；保留 Tier 3 退款算术与 `qmt_manifest._require_no_progress_rollback` 内部 `ob is None` 白盒防御（`U21/U22/U23`） |
| S4b 契约 §2.2 :250 & `qmt_fetch_run.py:935-936` | `_finalize_run` 强制写 `source_verification = "partial"` 与 `passes = []` | **D-S5-3**：`_finalize_run` 默认仍投影为 `partial`（保持既有单测兼容），当 `run_fetch` 收尾源复校并定级 `"snapshot"`（需 `SourceMountProof`）/ `"full"` 时，经 `_finalize_run` 单次原子写入 `commit_final` |
| S4b 契约 D-S4b-4 Steps 0–1 :451-458 | `copy_stock` 异常混合链中 Step 0（`LockDisciplineError`/`BoundaryError`）绝对先于 Step 1（`staging_path_escape`） | **D-S5-3（`_handle_copy_stock_exception`）**：在完整 BFS 异常图扫描中调整混合图优先级为 **`staging_path_escape` > `LockDisciplineError`/`BoundaryError`（按 `SourceMountCrossedError` > `MountProbeUnavailableError` > 普通 `None` 定 `failure_code`） > `source_path_escape`**，确保即便携带 `BoundaryError` 也不掩盖同链回滚导致的 `staging_path_escape` |
| S4b 契约 D-S4b-4 step 4 & `qmt_fetch_run.py:4195-4263` | `_check_revisited_fatal_path` 独立走查源目录并用 `lstat` 判定 | **D-S5-3**：`fatal_kind == "source_path_escape"` 分支改由 `open_source_confined` 统一走查，保持非普通叶返回 `False` 语义，遇跨设备、同设备绑定嵌套挂载或探针不可用时立即返回 `boundary_lost`（`source_mount_crossed` / `mount_table_unavailable`）且不调 `commit_final` |
| `qmt_fetch.py:431,644,1404` & `:1097` | `_open_source_leaf` 仅走 `parent_fd_under` + `open_regular_probe`、`copy_stock`/`copy_one` 不传递 `mount_id`/reader；`_settle_rollback` 仅对 `(RunTerminated, PathEscapeError)` 原样透传 | **D-S5-2 & D-S5-3**：`copy_stock → copy_one → _open_source_leaf` 全链路新增默认关键字参数（缺省哨兵 `UNSET_MOUNT_ID`，使独立调用仍自动探测并校验 Linux `mount_id`）透传 `expected_src_mount_id` 与 `_fd_mount_id_reader` 至 `open_source_confined`；`_settle_rollback` 扩展为 `(RunTerminated, PathEscapeError, BoundaryError)`，确保拷贝/遍历中触发的 `SourceMountCrossedError` 与 `MountProbeUnavailableError` 在回滚失败时不被吞入 `RollbackIncomplete` |
| `qmt_fetch_run.py:1909,4028,4281` | 源 `export_log`、源索引扫描与拷贝异常未识别 `SourceMountCrossedError` / `MountProbeUnavailableError` | **D-S5-3**：`open_source_confined` 全面接入并在各源侧调用点精确路由为 `boundary_lost`（`failure_code="source_mount_crossed"` / `"mount_table_unavailable"`）且保持 `staging_path_escape` 最高优先级 |
| S4a 契约 §2 D7 :240-241 & `qmt_manifest.py:43-58` | `committed_bytes` 暂不进读侧必需键、`MANIFEST_VERSION = 1` | **D-S5-1**：`MANIFEST_VERSION = 2`、`committed_bytes` 进 `REQUIRED_KEYS` 并受自包含形状守卫的共享 `_validate_committed_bytes` 校验 |
| `qmt_manifest.py:283-305, 678-684` | `source_mount` 未约束 `gmt_token` 与 `source_snapshot` 对称一致性、`snapshot` 证据未校验 `mount_check.gmt_token` | **D-S5-1**：在 `validate_manifest` 读/写共享层强制全级别 `"gmt_token"` 键存在对称与值合规相等，且 `snapshot` 级同时校验 `mount_check.gmt_token == source_snapshot.gmt_token` |

---

## 5. ⛔ 交付诚实口径

S5 交付后，仅代表「**QMT Plan 4b（S1–S5）全切片在 `tmp_path` + 可注入挂载表/系统调用伪源自动化测试下闭环完成，`qmt_fetch` CLI、七条源边界闸、源复校与三级定级、`v2` manifest 已就位**」。

**平台隔离与快照探测能力边界如实声明**：
- **Linux**：通过 `/proc/self/fdinfo/<fd>` 读取内核 `mnt_id` 并与 `/proc/self/mountinfo` 的 `mount_id`、`dev_id` 及 `fs_root == "/"` 绑定，可在内核层阻止子树绑定挂载、同 `(st_dev, st_ino)` 异 `mount_id` 替换挂载以及同设备目录/单文件绑定挂载。
- **macOS**：XNU 不提供 `/proc/self/fdinfo` 亦无 Linux 式 `mount --bind`，隔离建立在 XNU 每挂载独立 `st_dev`、唯一 `st_dev` 匹配、禁止挂载表嵌套挂载点、反向 `open_root` 与反向后挂载表稳定性复核之上；此外 **S5 对快照 `gmt_token` 仅解析并信任绑定挂载表条目中的显式 `snapshot=<@GMT-...>` 选项，不引入未经实机 JSON 输出验证的 `smbutil statshares` 二次探测**（挂载表条目未显示 token 时在 `snapshot` 模式下直接 fail-closed 拒为 `snapshot_token_mismatch`）。

**绝对不得宣称**：「真机 SMB / `mount_smbfs -t @GMT-...` / macOS `smbutil statshares` 探针 L3 人工实测已完成」「Plan 4c（`qmt_pilot` / 出货 verdict / 入库出货）已完成」「真实数据集已出货」。真实 SMB 挂载的 `fstype == "smbfs"` 以及若真实 `mount_smbfs -t @GMT-...` 未在 `/sbin/mount` 输出中暴露 `snapshot=<token>` 时是否需要接入 `smbutil statshares` 等问题，均需在后续具备真实 SMB 挂载的 L3 人工验收中取得经脱敏的真实输出后再行定版与验证（P2-F4）。

---

## 6. 独立评审记录（Review Routing V1.7.1 §5）

```text
Review: S5 Contract Spec (docs/superpowers/specs/2026-12-02-qmt-4b-s5-contract.md, Rounds 1-8)
Tier: L3
Reviewer requested: omp / openai-codex / gpt-6.2-sol / high (R1-R8; R8 fallback attempt on kimi-code/k3.1-pro/max before Codex quota reset)
Runtime observed: R1-R8 substantive rounds completed on openai-codex/gpt-6.2-sol (exit 0, empty stderr, tools=[read,grep,(glob)]); server-side effort/billing metadata not independently observable
Reason: Trust boundaries (source mount gates, bind/subtree isolation, flock lifecycle, manifest v1->v2 breaking bump) require L3 Flagship spec review.
Outcome: BLOCKED (Rounds 1-8 hard cap reached; user-authorized final sign-off below)
Rounds: 8 / 8 / 8
Failed invocations: 2 (prior R8 selection before quota reset: codex_sol_high usage_limit_reached; kimi_k31_pro_max 429 exceeded_current_quota_error)
Fallback / escalation: Wait/user quota-reset resumption on codex_sol_high after both pools were temporarily exhausted; hard cap 8 reached on R8 CHANGES_REQUIRED -> BLOCKED (per Review Routing V1.7.1 §4, no Round 9 requested)
Budget extensions: R4-R6 autonomous (auto hard limit 6); R7-R8 explicit user-authorized final extension (hard cap 8)
Unresolved blockers: R8 verified R7-M3 & R7-M4 resolved and returned 2 remaining spec-level points: (1) R7-C1 follow-up: CLI step 5 writes .staging.lock.holder before verifying unchanged manifest digest inside _record_admitted_source_escape, and _record_admitted_source_escape must pass the loaded manifest paired with expected_manifest_digest to _finalize_run (begin_run returns RunLedger, not manifest payload); (2) R7-M2 follow-up: D-S5-4 §2.2 step 3 immediate verify_mount_proof() call can raise MountProbeUnavailableError before steps 3-4 handlers and must explicitly specify closing src_fd and failing closed with FAIL_SOURCE_BOUNDARY / mount_table_unavailable without lock creation or .holder write.
User resolution (2026-12-02): Both remaining R8 points above were applied to D-S5-3 §5 and D-S5-4 §2.2 steps 3 & 5; the user explicitly approved the contract spec and authorized proceeding to writing-plans (with downstream L2 Plan Review, full TDD suite, and L3 Pre-PR Review).
```
