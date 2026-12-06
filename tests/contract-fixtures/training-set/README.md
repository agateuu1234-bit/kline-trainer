# 训练组跨端契约 fixture

`999003.SZ_1774972800.zip` 是 v3 跨端共用的训练组样本（`1m` 原子轴 + 9 周期），由后端**生产**装配函数
`assemble_from_windows` 产出（spec [`docs/superpowers/specs/2026-12-05-trainingset-v3-1m-9periods-design.md`](../../docs/superpowers/specs/2026-12-05-trainingset-v3-1m-9periods-design.md) §4.1；历史 v2 契约见 [`2026-09-01-trainingset-timestamp-semantics-design.md`](../../docs/superpowers/specs/2026-09-01-trainingset-timestamp-semantics-design.md) §4.1）。

> [!NOTE]
> 历史 v2 样本 `999002.SZ_1774972800.zip`（`user_version = 2`、6 周期、47 行）在轨道 C1.5（`v3-iOS`）期间与 v3 样本并存，供 Swift 端双兼容回归测试消费（详见 `CrossEndContractFixtureIntegrationTests.swift`）。

`999003.SZ_1774972800.zip` 同时被三方钉住：

1. **手写期望值** —— `backend/tests/test_trainingset_contract_fixture.py` 里的字面量，
   由人工按 v3 契约公式独立推算，⛔ 不是「跑一遍生成器抄回来」的；
2. **已提交的这份产物** —— 本目录里的 `999003.SZ_1774972800.zip`；
3. **当前生成器的现场输出** —— 每次后端 CI 都重跑一次 `assemble_from_windows`，
   与本文件按**逻辑内容**比对（`test_committed_fixture_matches_current_generator`）。

⇒ 三方任何一方漂移都会红。轨道 C `C1.5（v3-iOS）` 已将 App 侧的「解压 → 校验 → 打开 → 读取 → 缓存 → 引擎推进」链路接到**这一份** `999003.SZ_1774972800.zip` 上
（⛔ 不是另造一份），并保留 `999002.SZ_1774972800.zip` 双版本兼容测试，确保双端语义严丝合缝。

## 逻辑形态速查（`999003.SZ_1774972800.zip`）

| 项 | 值 |
|---|---|
| 压缩包成员 | 恰好 1 个：`999003.SZ_1774972800.db`（⛔ 无 sidecar） |
| `PRAGMA user_version` | `3` |
| `meta` | 1 行：`999003.SZ` / `跨端契约样例v3` / `1774972800` / `1775059199` |
| `klines` 行数 | 99 = monthly 4 + weekly 2 + daily 5 + 60m 4 + 30m 8 + 15m 8 + 5m 16 + 3m 20 + 1m 32 |
| 1m 轴 | 4 个交易日（2026-03-27 / 03-30 / 03-31 / 04-01）× 每日 8 根（09:31 / 09:33 / 09:35 / 11:27 / 11:30 / 14:55 / 14:57 / 15:00） |
| `end_global_index` | `1m` `[0..31]` · `3m` `[1,3,4,6,7,9,11,12,14,15,17,19,20,22,23,25,27,28,30,31]` · `5m` `[2,4,5,7,10,12,13,15,18,20,21,23,26,28,29,31]` · `15m` `[4,7,12,15,20,23,28,31]` · `30m` `[4,7,12,15,20,23,28,31]` · `60m` `[7,15,23,31]` · `daily` `[0,7,15,23,31]` · `weekly` `[0,7]` · `monthly` `[0,0,23,31]` |

三类刻意做进去的特征（spec §4.1）：

- ① `monthly` 前两根落在 `end_global_index = 0`（月末早于 1m 轴首）；
- ② `1m` / `3m` / `5m` / `15m` / `30m` / `60m` 覆盖首分钟 `09:31`、`3m/5m` 交错时刻（`09:33` vs `09:35`、`14:55` vs `14:57`）、跨**午休**（11:30 → 14:55）与跨**日**（15:00 → 次日 09:31）；
- ③ 起点 2026-04-01 是**周三**，`select_period_window` 把 2026-03-30 那根周线删掉 ⇒ 周线序列**有洞**。

## ⛔ 没有记录 content_hash / 字节数，这是有意的

SQLite 文件头 offset 96 存的是「最后写这个库的 sqlite 库的版本号」（本机实测 `3053003` = 3.53.3）
⇒ 换一台机器、升一次 sqlite，zip 的字节与 CRC32 都会变。所以：

- ⛔ 任何测试都**不得**断言 `content_hash` 字面量，也**不得**比 zip 原始字节；
- ✅ 比对一律走**逻辑内容**：压缩包成员清单 + `PRAGMA user_version` + `sqlite_master` + `meta` 与 `klines` 的全部行。

## 怎么重新生成

```bash
python3 backend/scripts/regen_trainingset_contract_fixture.py
```

⚠️ **重新生成 = 改契约。**
⛔ 如果你是因为 `test_committed_fixture_matches_current_generator` 红了才来跑这条命令，**先停下**：
那道闸红了说明**生成器的行为变了**。先判断那是不是有意的 ——

- **有意**（比如又 bump 了一代产物）⇒ 重生 fixture，并把 `C1.5 (v3-iOS)` 侧读取链路一并重跑；
- **无意** ⇒ 这就是回归，该改的是生成器，不是 fixture。
