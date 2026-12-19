# K-Line Trainer · 项目状态与 P2 启动基线 (`PROJECT_STATUS.md`)

- **最后更新：** `2026-12-19`
- **当前 `origin/main` 基线：** `9c49be08c2ef0b5750ba2c2a9cb79f15588d98e1`（`PR #303` `WP-A10-ImmutableCache` 已合入）
- **Open PR 数：** `0`（以 GitHub 当前为准；本状态随文档 PR 合入同步刷新）
- **契约与测试基线：** `CONTRACT_VERSION = "1.26"`；Mac Catalyst 基线 `3211` 总测试（`.github/scripts/catalyst-total-baseline.txt`）/ `296` UIKit 测试（`.github/scripts/catalyst-uikit-baseline.txt`）
- **服务端保护（GitHub `main` Ruleset `15660830`）：** `enforcement: active`（`bypass_actors: []`、`current_user_can_bypass: "never"`），禁止删分支与强推，强制 PR 合并并要求 4 项严格状态检查：`codeowners-config-check`、`Mac Catalyst build-for-testing on macos-15`、`iOS app build-for-running on macos-15`、`backend pytest (full suite)`

---

## 1. 权威规划入口

- **全平台四轨道活文档路线图**：[docs/superpowers/parallel-roadmap.md](docs/superpowers/parallel-roadmap.md)
- **细粒度单会话拆包总计划**：[docs/superpowers/plans/2026-12-14-master-work-package-execution-plan.md](docs/superpowers/plans/2026-12-14-master-work-package-execution-plan.md)
- **M0.1 契约版本规范**：[docs/governance/m01-schema-versioning-contract.md](docs/governance/m01-schema-versioning-contract.md)

---

## 2. 已完成基线台账（`PR #287`–`#298` 已全部合入 `main`）

### 轨道 1 · 苹果端客户端（`ios/**`）
- ✅ `WP-A1` / `WP-A1b`（`PR #287`, `#289`）：K 线 19 种主图形态 + 7 种副图去柱状形态 + Heikin-Ashi 视觉隔离
- ✅ `WP-A2`（`PR #290`）：4 套主题皮肤全端语义色阶覆盖（含 3 套防偷窥隐身皮肤零红绿泄露）
- ✅ `WP-A3`（`PR #291`）：两档文案脱敏与局内快捷外观切换弹窗
- ✅ `WP-A4`（`PR #293`）：多周期跨屏联动十字光标（方案 A）
- ✅ `WP-A5`（`PR #296`）：iPad 多宫格 `1×1~3×3` 布局内核、红框活跃格与动态副图容量（`D2b-1`）
- ✅ `WP-A6`（`PR #298`）：iPad 单格放大/还原、跨格画线、智能放大镜与 9 屏性能收口（`D2b-2`）

### 轨道 2 · 云端后端账号、同步与运维（`backend/**`）
- ✅ `WP-B1`（`PR #288`）：纯邮箱账号、`scrypt` 有界池、Refresh 轮换与 `0008`
- ✅ `WP-B2`（`PR #292`）：Sign in with Apple RS256 与加密 `apple_revocation_outbox`（`0009`）
- ✅ `WP-B3`（`PR #294`）：跨设备同步 A 路已结算增量流、级联墓碑与 `O(1)` 配额（`0010`）
- ✅ `WP-B4`（`PR #295`）：跨设备同步 B 路可变状态流、乐观锁 `409` 与 A/B 一致水位（`0011`）
- ✅ `WP-B5`（`PR #297`）：生产容器出网隔离、云/NAS 运维手册与 ops 守卫加固

---

## 3. 已锁定 P2 自主开发路线与硬性边界（所有者确认 `2026-12-17`）

- **产品路线：** **路线 II · 完整 `v1.0`**
- **P2 自主开发范围：** 仅覆盖完整 `v1.0` 剩余工作包 **`WP-A7` → `WP-A8` → `WP-A9` → `WP-A10` → `WP-A11` → `WP-A12` → `WP-A13`**（完成上述本地验证与 CI 全绿 PR 后即停，等待进一步授权）。
- **硬性红线与协作纪律：**
  1. **零新增现金支出（`$0.00`）**：禁止采购外部历史数据、云服务器、对象存储或域名。
  2. **逐包合并**：按 [2026-12-18 路线 II 执行记录](docs/superpowers/state/wp-a8-vpvr-state.md)，本次路线 II 各包在独立 Review、测试、CI 和服务端保护全部满足后可自主合并。此授权取代旧规划中逐包等待人工合并的要求，保留所有审查限额。
  3. **轨道 1 物理严格串行**：任意涉及 `ios/**` 的 PR（因为增删或改动 SwiftPM/Catalyst 测试会碰撞 `.github/scripts/catalyst-total-baseline.txt` / `catalyst-uikit-baseline.txt`，且共享核心渲染与状态文件），同一时间仅允许 **1 个涉及 `ios/**` 的 PR** 在途，必须合入后再基于最新 `origin/main` 启动下一包。
  4. **独立工作区启动**：新开发必须基于最新 `origin/main` 新建干净工作区 / worktree，严禁直接复用滞后的本地根目录或历史旧工作区。
  5. **遵循全局治理与独立 Review**：按 `~/.gemini/config/GEMINI.md`、`Workflow Routing`、`Review Routing`（Spec / Plan / Pre-PR 独立对抗性审查，`WP-A10` / `WP-A12` / `WP-A13` 需达到 `W3 / L3` 级审查）、`Resource Routing` 与 `Engineering Quality` 执行。

---

## 4. P2 剩余工作包队列（按依赖顺序串行推进）

| 序号 | WP ID | 范围概要 | 前置条件 | 默认级别 | 状态 |
|---|---|---|---|---|---|
| 1 | **`WP-A7`** | 当日分时图与五日分时（复用现有 v3 `1m` 数据） | `WP-A6`（已合入） | `W2 / L2` | **MERGED #300** |
| 2 | **`WP-A8`** | VPVR 右侧成交量价格分布筹码峰 | `WP-A7` | `W3 / L3` | [**MERGED #301** · 方案 A，原审查 8/8 封存](docs/superpowers/state/wp-a8-vpvr-state.md) |
| 3 | **`WP-A9`** | 自定义仓位快捷档（比例 / 金额 / 股数） | `WP-A6` / `WP-A8` | `W2 / L2` | [**MERGED #302** · 真机验收待补](docs/superpowers/state/wp-a9-position-presets-state.md) |
| 4a | **`WP-A10-ImmutableCache`** | 不可变 SQLite 缓存、原子发布、读取租约与删除恢复 | `WP-A9` | `W3 / L3` | [**MERGED #303** · 全部门禁通过](docs/superpowers/state/wp-a10-immutable-cache-state.md) |
| 4b | **`WP-A10-VersionedLedger`** | 版本化真实结算现金与账本持久化 | `WP-A10-ImmutableCache` | `W3 / L3` | [**IN_PROGRESS** · Task 1–6、R1 源码修复与终门（Host 3671/3671、TSan 82/82 across 13 suites、Targeted 42/42、Catalyst 3211+128/296 UIKit、iOS Debug/Release 0 source warnings、Backend 194/194 targeted + 1548 passed/29 Linux-only skipped/1 本地 Docker daemon 不可用 Caddy 失败）已验证，独立产品体验审查 R5 PASS（5/5/6，R4 缺失交互证据已补齐）、DEBUG 种子记录回撤与真实复盘已验证，独立 L3 Pre-PR R2 审查待完成](docs/superpowers/plans/2026-12-18-wp-a10-versioned-ledger.md) |
| 4c | **`WP-A10`** | 条件单 & 止盈止损（TP/SL）与 `1m` 高低价精确撮合 | `WP-A10-VersionedLedger` | `W3 / L3` | **QUEUED** |
| 5 | **`WP-A11`** | 开/收盘集合竞价轻量挂单 | `WP-A10` | `W2 / L2` | **QUEUED** |
| 6 | **`WP-A12`** | iOS Auth UI、Keychain 会话、一键删号、**关闭 `PR11-R1`** & 缓存防扒 | `WP-B1`/`B2`（已合入）+ `WP-A11` | `W3 / L3` | **QUEUED** |
| 7 | **`WP-A13`** | iOS 双路离线同步引擎与跨设备静默续训 | `WP-B4`（已合入）+ `WP-A12` | `W3 / L3` | **QUEUED** |

---

## 5. 明确排除 / 延后范围（本次 P2 不得启动）

- **`WP-C1`–`WP-C6`**（外部全 A 股不复权历史数据采购、`Schema v4`、自由复权切换、经典 CYQ、离线战法打标与自定义训练）：需先审批采购预算，本次 P2 不启动。
- **`WP-L1`–`WP-L2`**（买云一键部署、关闭 Wave 3 `formal-closure`、ICP 备案与 App Store 提审）：本次 P2 不启动。
- **v2.0（`WP-D1`–`WP-D7c`）与 v3.0（`WP-E1`–`WP-E8`）**：超出完整 `v1.0` 边界，本次 P2 不启动。

---

## 6. 历史遗留闭环追踪

| 遗留编号 | 内容 | 指定关闭归属 |
|---|---|---|
| **`PR11-R1`** | `ios/KlineTrainer/KlineTrainer/KlineTrainerApp.swift` Release 占位地址 `http://kline-trainer.local` | **`WP-A12`** |
| **Wave 3 `formal-closure`** | 运行时矩阵实测记录补齐 | **`WP-L1`**（上线前） |
| **`backend/import_csv.py` (`2A`)** | 极少数特殊股票名/文件名清洗边缘细节 | **`WP-C2a`** |
| **飞牛 NAS `backups/` 清理** | 旧版 ~20 GB 训练组备份目录 | **独立手工确认** |
