# WP-A10 · 不可变训练组缓存

## 工作包范围与依赖

路线 II 保持完整 v1.0 目标。从 [WP-A9 #302](https://github.com/agateuu1234-bit/kline-trainer/pull/302) 合入的 `7e097f1e` 起，串行推进不可变缓存、版本化账本、WP-A10 条件单，再完成 WP-A11 至 WP-A13。

原 WP-A10 总规格与原无 DDL 账本规格各经 8 轮独立审查，仍存在真实阻断，原门禁已封存。所有者批准了实质性新架构及必要向后兼容的持久化契约更新，原审查记录完整保留。先交付缓存基础，后续按实际最新 main 构建版本化真实结算账本及条件单；本包的完成不代表条件单功能已交付。

- [设计规格](../specs/2026-12-18-wp-a10-immutable-cache-design.md) `35b3b103` 经 W3/L3 独立审查第 3 轮通过。
- [实施计划](../plans/2026-12-18-wp-a10-immutable-cache.md) `aa7abb7b` 经 W3/L3 独立审查第 4 轮通过。
- 本包仅改变本地缓存内容身份、发布清单、读取租约、删除及恢复。训练组 SQLite schema、PG schema、REST 协议保持原版本；M0.1 顶层契约升级至 1.25，本地 app.sqlite `0013_v1.25_immutable_cache_manifest` / user_version 11。保留 M0.1 的独立审查及 CODEOWNERS 门禁。

## 实施和验收证据

实际产品提交 `29b9c43d40a23c27508b25f7e5abb86832df1c1d`。按计划逐阶段实现并回归。

| 验收 | 可核验结果 |
|---|---|
| 本地 Host | 3566/3566，通过；Persistence 319 Swift Testing + 256 XCTest，Contracts 2863 Swift Testing + 128 XCTest |
| 原生 ThreadSanitizer | 18/18，通过，未发现数据竞态 |
| Mac Catalyst | 3153 Swift Testing + 128 XCTest，291 UIKit 测试名单精确匹配；实际 Catalyst 门禁及 58 项门禁自测通过，无需调整基线 |
| iOS App | generic iOS Simulator 构建成功；iPhone SE（第 3 代）/ iPad mini（A17 Pro）实际 6 条 UI 路径通过 |
| 源码编译 | Host、Catalyst、iOS App 零源码编译警告 |
| 版本守卫 | schema drift、AppError 守卫和 87 项后端契约检查通过 |
| 后端全量 | 本地 macOS 1541 通过、1 Docker daemon 环境失败、29 Linux 专属跳过、0 收集错误；仍须 Ubuntu CI 零失败零跳过 |
| 增量质量 | observe 零阻断候选；343 条观察项（阶段收敛前 364 条），保留既有测试覆盖及证据，按实际职责拆分并降低重复和复杂度 |

实际 UI 路径覆盖受保护缓存、释放物理文件字节提示、正常训练/保存恢复、历史复盘与重练、隐身术语、v2/v3 旧档同时采纳及部分清空、M0.1 1.24 升级至 1.25 后缺档恢复提示与数据保留。使用仓内合法合成样本、专用离线模拟器，六条实际通过路径均校验产品源码及时间序列媒体完整性。两次早期 UI harness 定位失败保留原记录，经修正定位后通过。真机物理设备体验待最终验收；未进行真实 NAS 下载或大型 iPad Pro 运行态体验。

## 独立产品体验首轮审查结果

首轮独立视觉审查对上述实际运行态证据给出 CHANGES_REQUIRED。确认 iPhone SE 底部交易按钮存在文字截断，部分清空提示缺少实际释放空间，以及旧档缺失提示需要明确恢复指引。修复并复验后才能进入最终交付门禁。保留本轮审查与原运行态证据。

## 后续门禁

交付仍须符合独立 Product Experience / Pre-PR Review、CODEOWNERS、正式 CI 与服务器保护要求。最终审查记录及合并状态以本包 PR 为准。合入后从最新 main 启动版本化账本。所有资源使用均遵循零新增现金与现行治理，脱敏资源观测及完整审查轮次保留于本地受控记录。
