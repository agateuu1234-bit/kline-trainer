# K-Line Trainer · 项目状态与 P2 启动基线 (`PROJECT_STATUS.md`)

- **最后更新：** `2026-12-19`
- **当前 `origin/main` 基线：** `c51d0464cbad89576c625db3c40de7798e82a6ae`（`PR #304` `WP-A10-VersionedLedger` 已合入，14 项 CI 成功）
- **Open PR 数：** `0`（读取时统计；以 GitHub 当前为准）
- **契约与测试基线：** `CONTRACT_VERSION = "1.26"`；Mac Catalyst 仓库声明基线为 `3211` 总测试（`.github/scripts/catalyst-total-baseline.txt`）/ `296` UIKit 测试（`.github/scripts/catalyst-uikit-baseline.txt`）（注：此为仓库声明基线数值，非本次实测运行数）
- **服务端保护（GitHub `main` Ruleset `15660830`）：** `enforcement: active`（`bypass_actors: []`、`current_user_can_bypass: "never"`），禁止删分支与强推，强制 PR 合并并要求 4 项严格状态检查：`codeowners-config-check`、`Mac Catalyst build-for-testing on macos-15`、`iOS app build-for-running on macos-15`、`backend pytest (full suite)`

---

## 1. 权威规划入口

- **全平台四轨道活文档路线图**：[docs/superpowers/parallel-roadmap.md](docs/superpowers/parallel-roadmap.md)
- **细粒度单会话拆包总计划**：[docs/superpowers/plans/2026-12-14-master-work-package-execution-plan.md](docs/superpowers/plans/2026-12-14-master-work-package-execution-plan.md)
- **M0.1 契约版本规范**：[docs/governance/m01-schema-versioning-contract.md](docs/governance/m01-schema-versioning-contract.md)

---

## 2. 已完成基线台账（`PR #287`–`#298` 及路线 II 已合入包 `#300`–`#304`）

### 轨道 1 · 苹果端客户端（`ios/**`）
- ✅ `WP-A1` / `WP-A1b`（`PR #287`, `#289`）：K 线 19 种主图形态 + 7 种副图去柱状形态 + Heikin-Ashi 视觉隔离
- ✅ `WP-A2`（`PR #290`）：4 套主题皮肤全端语义色阶覆盖（含 3 套防偷窥隐身皮肤零红绿泄露）
- ✅ `WP-A3`（`PR #291`）：两档文案脱敏与局内快捷外观切换弹窗
- ✅ `WP-A4`（`PR #293`）：多周期跨屏联动十字光标（方案 A）
- ✅ `WP-A5`（`PR #296`）：iPad 多宫格 `1×1~3×3` 布局内核、红框活跃格与动态副图容量（`D2b-1`）
- ✅ `WP-A6`（`PR #298`）：iPad 单格放大/还原、跨格画线、智能放大镜与 9 屏性能收口（`D2b-2`）
- ✅ `WP-A7`（`PR #300`）：当日分时图与五日分时（复用现有 v3 `1m` 数据）
- ✅ `WP-A8`（`PR #301`）：VPVR 右侧成交量价格分布筹码峰（方案 A）
- ✅ `WP-A9`（`PR #302`）：自定义仓位快捷档（比例 / 金额 / 股数；真机验收仍待补）
- ✅ `WP-A10-ImmutableCache`（`PR #303`）：不可变 SQLite 缓存、原子发布、读取租约与删除恢复
- ✅ `WP-A10-VersionedLedger`（`PR #304`，merge SHA `c51d0464cbad89576c625db3c40de7798e82a6ae`，14 项 CI 成功）：版本化真实结算现金与账本持久化（含 M0.1 `CONTRACT_VERSION = "1.26"`）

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

## 4. 路线 II 工作包队列与当前收尾状态

> **当前收尾汇总（`2026-12-19`）：**
> - **已合入部分：** `WP-A7`（`#300`）、`WP-A8`（`#301`）、`WP-A9`（`#302`）、`WP-A10-ImmutableCache`（`#303`）、`WP-A10-VersionedLedger`（`#304`，`c51d0464cbad89576c625db3c40de7798e82a6ae`，14 项 CI 成功）已合入 `main`。
> - **此前执行排序调整说明（不改变权威计划原依赖）：** `WP-A10` 条件单 Spec 在 W3/L3 审查阻塞后，此前经授权曾合法暂缓 `WP-A10` / `WP-A11`，先转向推进 `WP-A12 → WP-A13` 独立里程碑（`WP-A12` 的工程前置为已合入的 `WP-B1` / `WP-B2`，`WP-A13` 的工程前置为已合入的 `WP-B4` 与 `WP-A12`）。该调整仅为此前已决定的执行排序调整，不改变权威计划原有的产品范围与依赖定义。
> - **整体阻塞与验收状态：** 目前所有授权内尚未交付工程包（`WP-A10`、`WP-A11`、`WP-A12`、`WP-A13`）均被规格门禁或上游依赖阻塞，**完整 `v1.0` 未达验收**。既有真机待补事实（包括 `WP-A9` 实机验收及 `WP-A12` 真机 Sign in with Apple 登录验收等）仍待完成，不将 CI 或模拟器验证视为最终验收。原产品范围、零新增现金（`$0.00`）、服务端保护及满足审查/验证/CI 与服务端门禁后自主合并授权均保持不变。

| 序号 | WP ID | 范围概要 | 前置条件 | 默认级别 | 状态 |
|---|---|---|---|---|---|
| 1 | **`WP-A7`** | 当日分时图与五日分时（复用现有 v3 `1m` 数据） | `WP-A6`（已合入） | `W2 / L2` | **MERGED #300** |
| 2 | **`WP-A8`** | VPVR 右侧成交量价格分布筹码峰 | `WP-A7` | `W3 / L3` | [**MERGED #301** · 方案 A，原审查 8/8 封存](docs/superpowers/state/wp-a8-vpvr-state.md) |
| 3 | **`WP-A9`** | 自定义仓位快捷档（比例 / 金额 / 股数） | `WP-A6` / `WP-A8` | `W2 / L2` | [**MERGED #302** · 真机验收待补](docs/superpowers/state/wp-a9-position-presets-state.md) |
| 4a | **`WP-A10-ImmutableCache`** | 不可变 SQLite 缓存、原子发布、读取租约与删除恢复 | `WP-A9` | `W3 / L3` | [**MERGED #303** · 全部门禁通过](docs/superpowers/state/wp-a10-immutable-cache-state.md) |
| 4b | **`WP-A10-VersionedLedger`** | 版本化真实结算现金与账本持久化 | `WP-A10-ImmutableCache` | `W3 / L3` | [**MERGED #304** · merge SHA `c51d0464cbad89576c625db3c40de7798e82a6ae`，14 项 CI 成功](docs/superpowers/plans/2026-12-18-wp-a10-versioned-ledger.md) |
| 4c | **`WP-A10`** | 条件单 & 止盈止损（TP/SL）与 `1m` 高低价精确撮合 | `WP-A10-VersionedLedger`（已合入） | `W3 / L3` | **BLOCKED** · W3/L3 Spec 阻塞（累计 `12/12` 轮且唯一 `1x` 结构替换已完 `1/1`，R12 `2 Critical / 9 Major / 3 Minor`；未进入实施、未开 PR） |
| 5 | **`WP-A11`** | 开/收盘集合竞价轻量挂单 | `WP-A10` | `W2 / L2` | **BLOCKED（等待 `WP-A10`）** · 上游 `WP-A10` 阻塞，未启动 |
| 6 | **`WP-A12`** | iOS Auth UI、Keychain 会话、一键删号、**关闭 `PR11-R1`** & 缓存防扒 | 工程前置：`WP-B1`/`B2`（已合入）；权威计划原序在 `WP-A11` 后（此前授权排序调整曾暂缓 `WP-A10`/`A11` 先行推进） | `W3 / L3` | **BLOCKED** · W3/L3 Spec 阻塞（累计 `12/12` 轮、`replacement 1/1`，最后审查 `0 Critical / 8 Major / 2 Minor`；内部 Plan 未通过且已冻结四轮；未进入实施、未开 PR；`PR11-R1` 仍未关闭、真机 Sign in with Apple 验收待完成） |
| 7 | **`WP-A13`** | iOS 双路离线同步引擎与跨设备静默续训 | `WP-B4`（已合入）+ `WP-A12` | `W3 / L3` | **BLOCKED（等待 `WP-A12`）** · 上游 `WP-A12` 阻塞，未启动 |

---

## 5. 明确排除 / 延后范围（本次 P2 不得启动）

- **`WP-C1`–`WP-C6`**（外部全 A 股不复权历史数据采购、`Schema v4`、自由复权切换、经典 CYQ、离线战法打标与自定义训练）：需先审批采购预算，本次 P2 不启动。
- **`WP-L1`–`WP-L2`**（买云一键部署、关闭 Wave 3 `formal-closure`、ICP 备案与 App Store 提审）：本次 P2 不启动。
- **v2.0（`WP-D1`–`WP-D7c`）与 v3.0（`WP-E1`–`WP-E8`）**：超出完整 `v1.0` 边界，本次 P2 不启动。

---

## 6. 历史遗留闭环追踪

| 遗留编号 | 内容 | 指定关闭归属 |
|---|---|---|
| **`PR11-R1`** | `ios/KlineTrainer/KlineTrainer/KlineTrainerApp.swift` Release 占位地址 `http://kline-trainer.local`（`WP-A12` 阻塞，尚未关闭） | **`WP-A12`** |
| **Wave 3 `formal-closure`** | 运行时矩阵实测记录补齐 | **`WP-L1`**（上线前） |
| **`backend/import_csv.py` (`2A`)** | 极少数特殊股票名/文件名清洗边缘细节 | **`WP-C2a`** |
| **飞牛 NAS `backups/` 清理** | 旧版 ~20 GB 训练组备份目录 | **独立手工确认** |

---

## 7. 状态变更历史日志

| 日期 | 变更摘要 |
|---|---|
| 2026-12-17 | 初始化路线 II（完整 `v1.0`）P2 启动基线（`origin/main` 含 `PR #287`–`#298`） |
| 2026-12-18/19 | 路线 II 陆续合入 `WP-A7`（`#300`）、`WP-A8`（`#301`）、`WP-A9`（`#302`）、`WP-A10-ImmutableCache`（`#303`） |
| 2026-12-19 | 同步 `origin/main` 至 `c51d0464cbad89576c625db3c40de7798e82a6ae`（`PR #304` `WP-A10-VersionedLedger` 合入，14 项 CI 成功，`CONTRACT_VERSION = "1.26"`，open PR `0`，声明基线 `3211` / `296`）；记录路线 II 收尾阻塞状态：`WP-A10` 条件单 W3/L3 Spec `BLOCKED`（12/12, replacement 1/1, R12 `2 Critical / 9 Major / 3 Minor`）、`WP-A11` 等待 `WP-A10`；经此前授权执行排序调整曾合法暂缓 `WP-A10`/`A11` 先转向 `WP-A12 → WP-A13` 独立里程碑（不改变原依赖），`WP-A12` W3/L3 Spec 同样 `BLOCKED`（12/12, replacement 1/1, 最后审查 `0 Critical / 8 Major / 2 Minor`，内部 Plan 未通过且冻结四轮，`PR11-R1` 未关闭、真机 Sign in with Apple 登录验收待完成）、`WP-A13` 等待 `WP-A12`；完整 `v1.0` 未达验收 |
