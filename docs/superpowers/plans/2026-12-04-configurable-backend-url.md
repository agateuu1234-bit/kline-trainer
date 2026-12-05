# App 内可配置后端服务器地址与连通性检测 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 在 K-Line Trainer 设置页新增「服务器地址」二级配置与 `/health` 连通性检测能力，支持持久化和保存后无需重启 App 立即生效。

**Architecture:** 在 `KlineTrainerContracts` 中落纯 Foundation 配置解析层（`BackendURLConfig`）与窄健康检查协议/诊断器（`BackendHealthModels`），在 `AppSettings` / `SettingsDAOImpl` 复用既有 key-value `settings` 表存取 `backend_base_url`；在 `AppContainer` 通过 `@MainActor @Sendable` 闭包（M0.5 Path A）向 `DefaultAPIClient` 动态提供当前有效地址；`SettingsPanel` 经 `dependencies.api as? any BackendHealthChecking` 注入 `SettingsServerView`，全程不触碰 `AppRootView`、`AppRouter` 等并行禁区。

**Tech Stack:** Swift 6 / SwiftPM (`KlineTrainerContracts`, `KlineTrainerPersistence`) / SwiftUI / Swift Testing (`Testing`) & XCTest / `GRDB 6.29.3` / Xcode (Mac Catalyst & iOS Simulator) / SwiftLint

**Spec:** [docs/superpowers/specs/2026-12-04-configurable-backend-url-design.md](../specs/2026-12-04-configurable-backend-url-design.md)

---

## Global Constraints

1. **配置优先级（决议 1）**：`App 内保存的自定义地址 > Debug 环境变量 KLINE_BACKEND_BASE_URL > 兜底占位地址（http://kline-trainer.local）`；点击「恢复默认」删除 `backend_base_url` 键并回落。
2. **明文 HTTP 与保存策略（决议 2 & 默认 4）**：允许保存与测试纯 `http://` 地址，同时展示温和黄色 iOS ATS 警告提示推荐 `https://` Tailscale Serve 地址；保存前**不强制**通过连通性测试。
3. **设置入口位置与摘要（决议 3）**：挂载于 `SettingsPanel`「训练数据与缓存」分组（「离线缓存管理」下方），右侧副标题显示生效 `host`（带显式端口显示 `host:port`，IPv6 带方括号如 `[::1]:8010`），回落默认占位时显示 `"未配置"`。
4. **冻结边界**：不修改 `CONTRACT_VERSION`（`"1.17"`）、`TRAINING_SET_SCHEMA_VERSION`（`2`）、SQLite schema 迁移、Wave 0 `APIClient` 3 方法签名、`AppError` 枚举 case 与 `KlineTrainerApp.swift`。
5. **并行隔离红线（严禁触碰）**：`HomeView.swift`、`HomeAssetCardView.swift`、`HomeContent.swift`、`AppRootView.swift`、`AppRouter.swift`、`SettlementView.swift`、`SettlementContent.swift`、`ios/**/Drawing/**`、`ios/**/Render/**`、`TrainingView.swift`、`Models.swift`、`backend/**`、`docs/runbooks/**`。
6. **治理与质量门禁**：
   - `m04-apperror-translation-gate.md` + `scripts/check_p1_apperror_gate.sh`（规则 1/2/3 + Gate 1 11 项失败注入矩阵，允许 `CancellationError` 协作取消例外）；
   - `m05-concurrency-contract.md`（不新增 `actor`；跨 actor 捕获用 `@MainActor @Sendable` Path A；新增值类型全标 `Sendable`）；
   - `.swiftlint.yml`（文件 `< 500` 行、类型 `< 350` 行、函数 `< 60` 行、圈复杂度 `< 10`、嵌套 `type <= 2` / `function <= 3`、参数 `<= 6`、行宽 `< 140`）；
   - `.github/scripts/catalyst-gate.sh` G4（`ios/Contracts/Sources/` 零编译警告）。

## Review Focus

以下 5 类高危边界条件必须由对应任务单测钉死：
1. **Foundation `URLComponents` 端口溢出与 `:0` 语义**：`URLComponents(string: "http://host:99999")` 返回非 `nil` 且 `port == 99999`，`:0` 返回 `port == 0`；须显式校验 `1...65535` 并对 `components.url` 做 `nil` guard（Task 1 钉死）。
2. **IPv6 字面量去括号与十六进制大小写**：`URL.host()` 对 `http://[::1]:8010` 返回无方括号 `"::1"`，`settingsRowSummary` 含 `":"` 时须补齐 `[\(host)]` 渲染 `"[::1]:8010"`，且 `URLComponents.host` 规范化小写（Task 1 钉死）。
3. **无 scheme 的 `host:port` 输入**：`URLComponents(string: "192.168.1.10:8010")` 会把 `192.168.1.10` 解析为 scheme，必须先校验 `"://"` 分隔符并返回 `.missingScheme`（Task 1 钉死）。
4. **数据库物理行数守卫与空串容错**：`backendBaseURL == nil` 时 `saveSettings` 须 `DELETE` `backend_base_url` 行（保持 `DefaultSettingsDAOTests` 物理 4 行断言）；DB 存空串/全空白安全回落 `nil`（不锁死交易），非空非法串抛 `.dbCorrupted`；`repairAllToDefaults` 须删除该键（Task 2 钉死）。
5. **草稿输入改写与视图生命周期取消清理**：修改 `urlInput` 时取消在途探测并清空旧结果（防止陈旧绿色成功态误导未测新地址）；`.onDisappear` 取消 `healthCheckTask`；`SettingsStore.loadError != nil` 时清晰呈错不静默吞错（Task 5 钉死）。

---

## File Structure

### 新建文件（Sources）
- `ios/Contracts/Sources/KlineTrainerContracts/Settings/BackendURLConfig.swift` — 纯 Foundation URL 校验、规范化、优先级解析、ATS 提示与摘要格式化
- `ios/Contracts/Sources/KlineTrainerContracts/Network/BackendHealthModels.swift` — `BackendHealthReport`、`BackendHealthFailureDiagnostic`、`BackendHealthChecking`、`BackendHealthDiagnostics`
- `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsServerView.swift` — 「服务器地址」二级设置页（4 张 `HomeSurfaceTheme` 卡片）

### 修改文件（Sources）
- `ios/Contracts/Sources/KlineTrainerContracts/AppState.swift` — `AppSettings` 新增可选 `backendBaseURL: String? = nil`（6 参 init，既有 `SettingsStore.zeroDefault` 靠默认参自动获 `nil` 无需改动）
- `ios/Contracts/Sources/KlineTrainerContracts/PreviewFakes/InMemoryFakes.swift` — `InMemorySettingsDAO` 镜像校验/规范化与保留/重置逻辑
- `ios/Contracts/Sources/KlineTrainerPersistence/Internal/SettingsDAOImpl.swift` — 读写/删除 `backend_base_url` 键及 `repairAllToDefaults` 清理
- `ios/Contracts/Sources/KlineTrainerPersistence/AppConfig.swift` — `resolveBackendBaseURL` 委托 `BackendURLConfig.parsePreservingSchemeCase`
- `ios/Contracts/Sources/KlineTrainerPersistence/DefaultAPIClient.swift` — 遵从 `BackendHealthChecking`、动态 `baseURLProvider`、实现 `checkHealth(at:)`
- `ios/Contracts/Sources/KlineTrainerPersistence/AppContainer.swift` — 调整初始化顺序并经 `@MainActor @Sendable` Path A 注入动态 `baseURLProvider`（增设默认 `transport` 缝）
- `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsRoute.swift` — 新增 `case server`
- `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsPanel.swift` — 「训练数据与缓存」新增入口行、`.server` 路由及 Preview 适配

### 新建/修改文件（Tests & Baselines）
- 新建：`ios/Contracts/Tests/KlineTrainerContractsTests/Settings/BackendURLConfigTests.swift`
- 新建：`ios/Contracts/Tests/KlineTrainerContractsTests/Network/BackendHealthDiagnosticsTests.swift`
- 新建：`ios/Contracts/Tests/KlineTrainerContractsTests/UI/SettingsServerViewSourceGuardTests.swift`
- 修改：`ios/Contracts/Tests/KlineTrainerPersistenceTests/DefaultSettingsDAOTests.swift`
- 修改：`ios/Contracts/Tests/KlineTrainerPersistenceTests/AppConfigBackendURLTests.swift`
- 修改：`ios/Contracts/Tests/KlineTrainerPersistenceTests/DefaultAPIClientTests.swift`
- 修改：`ios/Contracts/Tests/KlineTrainerPersistenceTests/AppContainerTests.swift`
- 按需同步：`.github/scripts/catalyst-total-baseline.txt`（仅当 `KlineTrainerContractsTests` 用例数跨出当前基线 `±30` 窗口时）

---

### Task 1: 纯 Foundation URL 配置校验与健康诊断层 (`KlineTrainerContracts`)

**Files:**
- Create: `ios/Contracts/Sources/KlineTrainerContracts/Settings/BackendURLConfig.swift`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/Network/BackendHealthModels.swift`
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/Settings/BackendURLConfigTests.swift`
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/Network/BackendHealthDiagnosticsTests.swift`

**Interfaces:**
- Consumes: `Foundation` (`URL`, `URLComponents`)、`AppError`（`NetworkReason`, `Module "P1"`）
- Produces:
  - `BackendBaseURLSource` (`.custom`, `.debugEnvironment`, `.fallback`)
  - `BackendResolvedEndpoint(url: URL, source: BackendBaseURLSource)`
  - `BackendURLSecurityHint` (`.none`, `.cleartextHTTP`)
  - `BackendURLValidationError` (`.missingScheme`, `.unsupportedScheme`, `.missingHost`, `.containsWhitespace`, `.invalidPort`, `.queryOrFragmentNotAllowed`, `.credentialsNotAllowed`, `.malformedURL`)
  - `BackendURLValidation` (`.empty`, `.valid(URL, securityHint: BackendURLSecurityHint)`, `.invalid(BackendURLValidationError)`)
  - `BackendURLConfig`: `fallbackBaseURL`, `fallbackEndpoint`, `validate(_:)`, `parsePreservingSchemeCase(_:)`, `defaultEndpoint(for:)`, `resolveEffectiveEndpoint(customURLString:defaultEndpoint:)`, `settingsRowSummary(effective:)`, `validationErrorMessage(_:)`, `securityHintMessage(_:)`, `sourceBadgeText(_:)`
  - `BackendHealthReport(status: String, repository: String?, latencyMs: Int, checkedURL: URL)`
  - `BackendHealthFailureDiagnostic(reason: String, hint: String)`
  - `BackendHealthChecking` (`defaultBackendEndpoint: BackendResolvedEndpoint`, `checkHealth(at baseURL: URL) async throws -> BackendHealthReport`)
  - `BackendHealthDiagnostics`: `successSummary(for:)`, `describeFailure(_:)`

- [ ] **Step 1: 编写 `BackendURLConfigTests.swift` 与 `BackendHealthDiagnosticsTests.swift` 失败测试**

在 `BackendURLConfigTests.swift`（仅 `import Foundation` / `Testing`）覆盖以下断言：
- 合法输入与规范化：`"  https://FNOS.Tail9dc815.TS.net///  "` → `.valid(URL("https://fnos.tail9dc815.ts.net")!, securityHint: .none)`；`"http://192.168.1.10:8010/api/"` → `.valid(URL("http://192.168.1.10:8010/api")!, securityHint: .cleartextHTTP)`；
- IPv6（Review Focus #2）：`"http://[::1]:8010"` 与 `"http://[2408:8207:1234:ABCD::1]:8010/"` 小写规范化为 `"[2408:8207:1234:abcd::1]"`，`settingsRowSummary` 输出 `"[::1]:8010"`；
- `parsePreservingSchemeCase`：`"HTTPS://FNOS.tail9dc815.ts.net/"` 保留 `"HTTPS"` scheme 且 host 小写；
- 非法输入（含 Review Focus #1/#3）：`""`/`"  \n"` → `.empty`；`"https://a b.com"` → `.invalid(.containsWhitespace)`；`"192.168.1.10:8010"` / `"fnos.tail9dc815.ts.net"` → `.invalid(.missingScheme)`；`"ftp://a.com"` / `"ws://a.com"` / `"file:///tmp/x"` → `.invalid(.unsupportedScheme)`；`"https:///path"` / `"https://"` → `.invalid(.missingHost)`；`"http://host:0"` / `"http://host:99999"` → `.invalid(.invalidPort)`；`"http://host:abc"` → `.invalid(.malformedURL)`；`"https://host?a=1"` / `"https://host#frag"` → `.invalid(.queryOrFragmentNotAllowed)`；`"https://user:pass@host"` → `.invalid(.credentialsNotAllowed)`；
- 优先级与摘要：`resolveEffectiveEndpoint` 满足 `custom > debugEnvironment > fallback`（`custom == nil` 或非法时安全回落 `defaultEndpoint`）；`defaultEndpoint(for:)` 识别与 `fallbackBaseURL` 等价（含尾斜杠/大写）为 `.fallback`，其余为 `.debugEnvironment`；`settingsRowSummary` 对 `.fallback` 返回 `"未配置"`，对 `https://fnos.tail9dc815.ts.net` 返回 `"fnos.tail9dc815.ts.net"`，对带端口返回 `"host:port"`；`validationErrorMessage` / `securityHintMessage` / `sourceBadgeText` 返回预期中文文案。

在 `BackendHealthDiagnosticsTests.swift` 覆盖以下断言：
- `successSummary`：`repository: "asyncpg"` → `"已连接 · 38ms · asyncpg"`；`repository: nil` → `"已连接 · 38ms"`；
- `describeFailure`：`.network(.timeout)`、`.network(.offline)`、`.network(.serverError(code: 503))`、`.internalError(module: "P1", detail: "url_error_-1022")`（ATS 提示改用 `https://`）、`"url_error_-1200"` .. `"url_error_-1206"`（TLS 握手提示）、`"http_404"`（含 `"404"`）、`"health_decode_failed"` / `"health_not_ok"`、`"invalid_base_url"` 与未知错误兜底。

- [ ] **Step 2: 运行新建测试确认失败（Red）**

Run: `swift test --package-path ios/Contracts --filter "BackendURLConfigTests|BackendHealthDiagnosticsTests"`
Expected: FAIL（编译报错找不到 `BackendURLConfig`、`BackendHealthDiagnostics` 等类型）。

- [ ] **Step 3: 实现 `BackendURLConfig.swift` 与 `BackendHealthModels.swift`**

按 Spec §4.1 与 §4.3 定义全部 `Sendable` 类型与纯函数：
- `BackendURLConfig` 将输入预检与 `URLComponents` 校验/规范化拆为私有辅助函数 `precheckRawInput(_:)` 与 `normalizeValidatedComponents(_:preserveSchemeCase:)`（确保各函数圈复杂度 `< 10`）；
- 显式检验 `if let port = components.port, !(1...65535).contains(port) { return .invalid(.invalidPort) }` 及 `guard let normalizedURL = components.url else { return .invalid(.malformedURL) }`；
- 小写化 `host` 时若 `host.contains(":")`（IPv6 字面量），通过 `components.encodedHost = host.lowercased()` 赋值（保留方括号且规避旧版 Foundation `.host` 回写与废弃 API 问题），由 Task 1 IPv6 用例钉死；
- `settingsRowSummary` 对含 `":"` 且非 `"["` 开头的 IPv6 host 自动补方括号；
- `BackendHealthDiagnostics` 拆出私有辅助 `describeP1InternalError(_ detail: String)`，用 `String(detail.dropFirst("http_".count))` 提取状态码并覆盖 `-1200 ... -1206` TLS/SSL 码集合。

- [ ] **Step 4: 运行测试确认通过（Green）**

Run: `swift test --package-path ios/Contracts --filter "BackendURLConfigTests|BackendHealthDiagnosticsTests"`
Expected: PASS（全用例通过，零警告）。

- [ ] **Step 5: Commit Task 1**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/Settings/BackendURLConfig.swift \
        ios/Contracts/Sources/KlineTrainerContracts/Network/BackendHealthModels.swift \
        ios/Contracts/Tests/KlineTrainerContractsTests/Settings/BackendURLConfigTests.swift \
        ios/Contracts/Tests/KlineTrainerContractsTests/Network/BackendHealthDiagnosticsTests.swift
git commit -m "feat(contracts): add BackendURLConfig and BackendHealthModels with unit tests"
```

---

### Task 2: 持久化设置扩展 (`AppSettings` + `SettingsDAOImpl` + `InMemorySettingsDAO`)

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/AppState.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/PreviewFakes/InMemoryFakes.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/Internal/SettingsDAOImpl.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerPersistenceTests/DefaultSettingsDAOTests.swift`

**Interfaces:**
- Consumes: `BackendURLConfig.validate(_:)`
- Produces:
  - `AppSettings.backendBaseURL: String?`（默认 `nil`，`AppSettings.init` 保持 6 参）
  - `SettingsDAOImpl` key `"backend_base_url"`（缺失/空串 → `nil`，非法非空 → `.persistence(.dbCorrupted)`，非法保存 → `AppError.internalError(module: "P4-SettingsDAO", detail: "saveSettings refused: backendBaseURL invalid")`，`nil` 保存/`repairAllToDefaults` → `DELETE`，`resetCapital` 保留）
  - `InMemorySettingsDAO` 镜像同校验与规范化口径（非法保存 → `AppError.internalError(module: "PR5a-InMemorySettingsDAO", detail: "saveSettings refused: backendBaseURL invalid")`）

- [ ] **Step 1: 在 `DefaultSettingsDAOTests.swift` 新增 `backend_base_url` 失败测试**

在 `DefaultSettingsDAOTests.swift` 末尾新增用例（不改动既有物理 4 行测试）：
- `test_loadSettings_missing_backendBaseURL_returns_nil`
- `test_loadSettings_empty_or_whitespace_backendBaseURL_returns_nil`（Review Focus #4：空串/空白不抛 `.dbCorrupted`）
- `test_saveSettings_and_load_backendBaseURL_roundtrips_and_normalizes`（写入带尾斜杠和大写地址，读出规范化小写且无尾斜杠；随后二次覆盖保存另一有效 URL 并验证往返更新）
- `test_saveSettings_nil_backendBaseURL_deletes_row`（先存后置 `nil`，物理检查表内无 `backend_base_url` 行且总数回 4 行）
- `test_loadSettings_malformed_backendBaseURL_throws_dbCorrupted`
- `test_saveSettings_invalid_backendBaseURL_throws_internalError`
- `test_resetCapital_preserves_backendBaseURL`
- `test_repairAllToDefaults_clears_backendBaseURL`

- [ ] **Step 2: 运行 `DefaultSettingsDAOTests` 确认新测试失败（Red）**

Run: `swift test --package-path ios/Contracts --filter DefaultSettingsDAOTests`
Expected: FAIL（`AppSettings` 尚无 `backendBaseURL` 属性）。

- [ ] **Step 3: 更新 `AppState.swift`、`SettingsDAOImpl.swift` 与 `InMemoryFakes.swift`**

- `AppState.swift`：`AppSettings` 增加 `public var backendBaseURL: String?`，`init` 增加第 6 参 `backendBaseURL: String? = nil`，`AppSettings.default` 设为 `nil`（`SettingsStore.zeroDefault` 靠默认参自动为 `nil`）；
- `SettingsDAOImpl.swift`：新增 `keyBackendBaseURL = "backend_base_url"` 及私有 `parseBackendBaseURL(_:)` / `validateBackendBaseURLForSave(_:)`；`loadSettings` 缺失/空串返 `nil`、`.valid(url, _)` 返 `url.absoluteString`、`.invalid` 抛 `.persistence(.dbCorrupted)`；`saveSettings` 有效则规范化 `INSERT OR REPLACE`，非法抛 `AppError.internalError(module: "P4-SettingsDAO", detail: "saveSettings refused: backendBaseURL invalid")`，`nil` 则 `DELETE FROM settings WHERE key = ?`；`repairAllToDefaults` 删除 `backend_base_url` 行；
- `InMemoryFakes.swift`：`InMemorySettingsDAO` 在锁外对非 `nil` `backendBaseURL` 做相同校验（非法抛 `AppError.internalError(module: "PR5a-InMemorySettingsDAO", detail: "saveSettings refused: backendBaseURL invalid")`）并存入规范化字符串，`resetCapital` 保留 `settings.backendBaseURL`，`repairAllToDefaults` 重置为 `.default`（`nil`）。

- [ ] **Step 4: 运行全套 Settings 与 Persistence 测试确认通过（Green）**

Run: `swift test --package-path ios/Contracts --filter "DefaultSettingsDAOTests|AppSettingsDefaultTests|SettingsStore"`
Expected: PASS（含既有 `test_saveSettings_overwrites_existing` 物理 4 行断言）。

- [ ] **Step 5: Commit Task 2**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/AppState.swift \
        ios/Contracts/Sources/KlineTrainerContracts/PreviewFakes/InMemoryFakes.swift \
        ios/Contracts/Sources/KlineTrainerPersistence/Internal/SettingsDAOImpl.swift \
        ios/Contracts/Tests/KlineTrainerPersistenceTests/DefaultSettingsDAOTests.swift
git commit -m "feat(settings): persist optional backendBaseURL in settings key-value store"
```

---

### Task 3: `AppConfig` DRY 委托与 `DefaultAPIClient` 动态地址 + `/health` 探测

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/AppConfig.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/DefaultAPIClient.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerPersistenceTests/AppConfigBackendURLTests.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerPersistenceTests/DefaultAPIClientTests.swift`

**Interfaces:**
- Consumes: `BackendURLConfig`, `BackendHealthReport`, `BackendHealthChecking`, `APIErrorMapping`
- Produces:
  - `AppConfig.resolveBackendBaseURL(environment:fallback:)`（委托 `BackendURLConfig.parsePreservingSchemeCase`）
  - `DefaultAPIClient: APIClient, BackendHealthChecking`
  - `DefaultAPIClient.defaultBackendEndpoint: BackendResolvedEndpoint`（`public nonisolated let`）
  - `DefaultAPIClient.init(defaultEndpoint:baseURLProvider:transport:healthTimeout:)`（4 参，默认 `URLSession.shared` 与 `8.0`s）
  - `DefaultAPIClient.checkHealth(at baseURL: URL) async throws -> BackendHealthReport`

- [ ] **Step 1: 在 `AppConfigBackendURLTests.swift` 与 `DefaultAPIClientTests.swift` 新增失败测试**

1. `AppConfigBackendURLTests.swift`：保留全部 R1-1..R1-9，新增验证共享校验行为增量：
   - host 大写规范化小写而保留 scheme 大小写（`"HTTPS://FNOS.Tail9dc815.TS.net/"` → `URL(string: "HTTPS://fnos.tail9dc815.ts.net")`）；
   - 拒绝内部空格、query `?`、fragment `#`、内嵌凭据 `user:pass@`、越界端口 `:99999` 与 `:0`（均回落 `fallback`）。
2. `DefaultAPIClientTests.swift`：
   - 动态切换地址：用 `FakeHTTPTransport` + 线程安全可变 `URL` provider 构造 `DefaultAPIClient`，分别在两次调用 `reserveTrainingSets` / `downloadTrainingSet` / `confirmTrainingSet` 之间切换 provider 地址，断言 `capturedRequests[0].url?.host()` 与 `capturedRequests[1].url?.host()` 各自命中旧/新地址；
   - `checkHealth(at:)` 成功用例：200 + `{"status":"ok","repository":"asyncpg"}` 返回 `status == "ok"`、`repository == "asyncpg"`、`latencyMs >= 0`、`checkedURL` 规范化；200 无 `repository`（或空空白）返回 `repository == nil`；验证请求为 `GET`、路径 `"/health"`、`timeoutInterval == 8.0`、`cachePolicy == .reloadIgnoringLocalAndRemoteCacheData`；
   - M0.4 Gate 1 完整 11 项失败注入矩阵（每项独立断言精确 `AppError` 或 `CancellationError`）：
     1. 非法 `baseURL`（如 `https:///path`）→ `.internalError(module: "P1", detail: "invalid_base_url")` 且 zero requests
     2. `URLError(.timedOut)` → `.network(.timeout)`
     3. `URLError(.notConnectedToInternet)` / `.cannotFindHost` → `.network(.offline)`
     4. `URLError(.appTransportSecurityRequiresSecureConnection)` (`-1022`) → `.internalError(module: "P1", detail: "url_error_-1022")`
     5. `URLError(.secureConnectionFailed)` (`-1200`) → `.internalError(module: "P1", detail: "url_error_-1200")`
     6. `returnNonHTTPResponse: true` → `.internalError(module: "P1", detail: "non_http_response")`
     7. HTTP 503 / 429 → `.network(.serverError(code: ...))`
     8. HTTP 404 → `.internalError(module: "P1", detail: "http_404")`
     9. HTTP 200 畸形 JSON → `.internalError(module: "P1", detail: "health_decode_failed")`
     10. HTTP 200 `{"status":"error"}` → `.internalError(module: "P1", detail: "health_not_ok")`
     11. `CancellationError()` 与 `URLError(.cancelled)` → 重抛 `CancellationError`

- [ ] **Step 2: 运行测试确认失败（Red）**

Run: `swift test --package-path ios/Contracts --filter "AppConfigBackendURLTests|DefaultAPIClientTests"`
Expected: FAIL（`DefaultAPIClient` 尚无动态构造器与 `checkHealth`）。

- [ ] **Step 3: 实现 `AppConfig.swift` 与 `DefaultAPIClient.swift`**

- `AppConfig.swift`：`resolveBackendBaseURL(environment:fallback:)` 调用 `BackendURLConfig.parsePreservingSchemeCase(raw) ?? fallback`；
- `DefaultAPIClient.swift`：
  - 声明 `public actor DefaultAPIClient: APIClient, BackendHealthChecking` 与 `public nonisolated let defaultBackendEndpoint: BackendResolvedEndpoint`；
  - 保留既有 2 参 `init(baseURL:transport:)`（内部转调动态 provider 构造器），新增 4 参 `init(defaultEndpoint:baseURLProvider:transport:healthTimeout:)`；
  - `reserveTrainingSets` / `downloadTrainingSet` / `confirmTrainingSet` 每次求值 `let baseURL = await baseURLProvider()`；
  - 新增 `private struct HealthResponse: Decodable { let status: String; let repository: String? }` 与 `private func decodeHealth(_ data: Data) throws -> HealthResponse`（规避 `self.decode` 写法触发 P1 gate DANGER 误判，直接调 `decoder.decode` 于 `private` helper 内并译为 `AppError`）；
  - `checkHealth(at baseURL: URL)` 使用 `ContinuousClock` 计耗时，经 `send` + `requireStatus(response, 200)` + `decodeHealth(data)` 完成，`public` 方法体内**零 raw 危险 `try`**。

- [ ] **Step 4: 运行测试与 P1 AppError 门禁确认通过（Green）**

Run:
1. `bash scripts/check_p1_apperror_gate.sh`
2. `swift test --package-path ios/Contracts --filter "AppConfigBackendURLTests|DefaultAPIClientTests"`
Expected: P1 gate 输出 `OK: P1 边界全 throw 走 AppError + public 方法零 raw 危险 try`；单测全通过。

- [ ] **Step 5: Commit Task 3**

```bash
git add ios/Contracts/Sources/KlineTrainerPersistence/AppConfig.swift \
        ios/Contracts/Sources/KlineTrainerPersistence/DefaultAPIClient.swift \
        ios/Contracts/Tests/KlineTrainerPersistenceTests/AppConfigBackendURLTests.swift \
        ios/Contracts/Tests/KlineTrainerPersistenceTests/DefaultAPIClientTests.swift
git commit -m "feat(network): support dynamic baseURL provider and /health check in DefaultAPIClient"
```

---

### Task 4: `AppContainer` 组合根动态接线 (`@MainActor @Sendable` Path A)

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerPersistence/AppContainer.swift`
- Modify: `ios/Contracts/Tests/KlineTrainerPersistenceTests/AppContainerTests.swift`

**Interfaces:**
- Consumes: `SettingsStore`, `BackendURLConfig`, `DefaultAPIClient.init(defaultEndpoint:baseURLProvider:transport:healthTimeout:)`
- Produces: `AppContainer.init(config: AppConfig, debugSeedFixtures: Bool = false, transport: HTTPRequesting = URLSession.shared) throws`（3 参 `<= 6`，向后兼容）

- [ ] **Step 1: 在 `AppContainerTests.swift` 新增动态即时生效与 loadError 回落集成测试**

使用 `FakeHTTPTransport(stub: .init(body: try ContractFixtures.data("lease_response_empty"), statusCode: 200))` 注入 `AppContainer`：
- `settings_updateBackendBaseURL_immediatelyAffectsNextAPIRequest`：
  1. 用 fallback 地址 `http://kline-trainer.local` 构造 `AppContainer(..., transport: fake)`；
  2. 发起 `try await container.api.reserveTrainingSets(count: 1)` → 断言请求 `host == "kline-trainer.local"`；
  3. 调用 `try await container.settings.update { $0.backendBaseURL = "https://fnos.tail9dc815.ts.net/" }`；
  4. 不重建 `AppContainer` 直接再发 `reserveTrainingSets(count: 1)` → 断言请求 URL 立即切换为 `https://fnos.tail9dc815.ts.net/training-sets/meta?count=1`；
  5. 调用 `try await container.settings.update { $0.backendBaseURL = nil }` → 再发请求立即回落 `kline-trainer.local`；
  6. 同时验证 `container.api as? any BackendHealthChecking` 非 `nil` 且 `defaultBackendEndpoint.source == .fallback`（及传入 debug URL 时 `.debugEnvironment`）。

- [ ] **Step 2: 运行 `AppContainerTests` 确认失败（Red）**

Run: `swift test --package-path ios/Contracts --filter AppContainerTests`
Expected: FAIL（`AppContainer.init` 尚无 `transport:` 参，且未动态绑定 `settings`）。

- [ ] **Step 3: 实现 `AppContainer.swift` 动态接线**

按 Spec §4.4.3 重排 `init`：
1. `db` → `cache` → `dbFactory` → `#if DEBUG if debugSeedFixtures` → `settings`；
2. `let defaultEndpoint = BackendURLConfig.defaultEndpoint(for: config.backendBaseURL)`；
3. 构造 `let readCustomBackendURL: @MainActor @Sendable () -> String? = { [weak settings] in settings?.settings.backendBaseURL }`（M0.5 Path A 扩展，Swift 6 严格并发安全无非 Sendable 捕获）；
4. 构造 `DefaultAPIClient(defaultEndpoint: defaultEndpoint, baseURLProvider: { ... }, transport: transport)`。

- [ ] **Step 4: 运行 `AppContainerTests` 与 `AppCompositionRootSourceGuardTests` 确认通过（Green）**

Run: `swift test --package-path ios/Contracts --filter "AppContainerTests|AppCompositionRootSourceGuardTests"`
Expected: PASS。

- [ ] **Step 5: Commit Task 4**

```bash
git add ios/Contracts/Sources/KlineTrainerPersistence/AppContainer.swift \
        ios/Contracts/Tests/KlineTrainerPersistenceTests/AppContainerTests.swift
git commit -m "feat(app-container): wire SettingsStore backendBaseURL dynamically into DefaultAPIClient"
```

---

### Task 5: 设置菜单入口与二级页 (`SettingsRoute` + `SettingsPanel` + `SettingsServerView`)

**Files:**
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsRoute.swift`
- Modify: `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsPanel.swift`
- Create: `ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsServerView.swift`
- Create: `ios/Contracts/Tests/KlineTrainerContractsTests/UI/SettingsServerViewSourceGuardTests.swift`

**Interfaces:**
- Consumes: `SettingsStore`, `BackendHealthChecking`, `BackendURLConfig`, `BackendHealthDiagnostics`, `HomeSurfaceTheme`, `ToastState`
- Produces:
  - `SettingsRoute.server`
  - `SettingsServerView(settings:healthChecker:onClose:)`（3 参 `<= 6`）
  - `SettingsPanel`「训练数据与缓存」分组新增「服务器地址」入口（不改 `SettingsPanelDependencies.init` 6 参签名）

- [ ] **Step 1: 编写 `SettingsServerViewSourceGuardTests.swift` 失败测试**

参考 `TrackDUIViewSourceGuardTests.swift` 复用 `SourceGuardScanner`：
- 验证 `SettingsRoute.swift` 经 `squeezedSource` 扫描包含 `"caseserver"`（对应源码 `case server`）；
- 验证 `SettingsPanel.swift` 经 `squeezedSource` 扫描在 `trainingDataSection` 挂载 `SettingsRoute.server` 与 `SettingsServerEntryRow`、在 `destinationView(for:)` 包含 `dependencies.apias?anyBackendHealthChecking`（`SettingsPanel.swift` 总行数 `< 500`，且 `SettingsPanelDependencies.init` 不含 `healthChecker:` 形参）；
- 验证 `SettingsServerView.swift` 原始文本包含 `"服务器地址"`，并覆盖以下守卫断言：
  - `.autocorrectionDisabled(true)` 与 `#if canImport(UIKit)` `.keyboardType(.URL)` / `.textInputAutocapitalization(.never)`；
  - `.onAppear` 预填优先级（`settings.settings.backendBaseURL` → 非 fallback 默认地址）、`.textSelection(.enabled)` 与草稿成功提醒 `"当前测试的是尚未保存的输入地址，请点击保存生效"`；
  - `onChange(of:` 取消在途探测与清空结果、`.onDisappear` 取消 `healthCheckTask`（Review Focus #5）；
  - `settings.update` 失败捕获呈错分支（`actionErrorMessage` + `presentToast`，覆盖 `SettingsStore.loadError != nil` 写阻塞场景，Review Focus #5）；
  - 使用 `HomeSurfaceTheme` 令牌（`canvasBackground`、`cardBackground`、`warningColor`/`warningSoftBackground`、`accentGradient`）且不依赖任何禁止文件。

- [ ] **Step 2: 运行 `SettingsServerViewSourceGuardTests` 确认失败（Red）**

Run: `swift test --package-path ios/Contracts --filter SettingsServerViewSourceGuardTests`
Expected: FAIL（`SettingsRoute.server` 与 `SettingsServerView.swift` 尚未存在）。

- [ ] **Step 3: 更新 `SettingsRoute.swift`、`SettingsPanel.swift` 并新建 `SettingsServerView.swift`**

- `SettingsRoute.swift`：新增 `case server`；
- `SettingsPanel.swift`（当前已 473 行，`.swiftlint.yml` `file_length` 警告阈值为 `500`）：
  - 将入口行封装在 `SettingsServerView.swift` 的 `SettingsServerEntryRow`（含图标徽章与 `BackendURLConfig.settingsRowSummary` 展示），确保 `SettingsPanel.swift` 本身仅增约 12~16 行、总行数严格保持 `< 500`（若接近 500 则将 `_PreviewSettingsAPIClient` / `SettingsRowBadge` 移出）；
  - 在 `trainingDataSection`「离线缓存管理」下方挂载 `NavigationLink(value: SettingsRoute.server) { SettingsServerEntryRow(settings: dependencies.settings, api: dependencies.api) }`；
  - `destinationView(for:)` 新增 `.server` 分支，向 `SettingsServerView` 传入 `dependencies.api as? any BackendHealthChecking`；
  - `#if DEBUG` `_PreviewSettingsAPIClient` 遵从 `BackendHealthChecking`；
- `SettingsServerView.swift`：
  - 拆分为 `statusCard`、`editorCard`、`healthResultCard`、`helpCard` 四个私有计算属性与 `runHealthCheck()` / `saveAddress()` / `restoreDefault()` / `presentToast(_:)` 小函数（严格保持文件 `< 350` 行、单函数 `< 60` 行、圈复杂度 `< 10`）；
  - 全面对齐 Spec §4.5.2 全部交互、`.onAppear` 预填、草稿探测、`http://` 黄色 ATS 提示、加载/成功（含未保存草稿提醒）/失败（含 `loadError` 阻塞呈错）与生命周期取消逻辑。

- [ ] **Step 4: 运行 host 测试与源码守卫确认通过（Green）**

Run: `swift test --package-path ios/Contracts --filter "SettingsServerViewSourceGuardTests|TrackDUIViewSourceGuardTests|SettingsPanelContentTests"`
Expected: PASS。

- [ ] **Step 5: Commit Task 5**

```bash
git add ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsRoute.swift \
        ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsPanel.swift \
        ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsServerView.swift \
        ios/Contracts/Tests/KlineTrainerContractsTests/UI/SettingsServerViewSourceGuardTests.swift
git commit -m "feat(ui): add server configuration entry in SettingsPanel and SettingsServerView"
```

---

### Task 6: 全量验证门禁、Catalyst 基线同步与增量质量检查

**Files:**
- Inspect/Sync if needed: `.github/scripts/catalyst-total-baseline.txt`

- [ ] **Step 1: 运行 P1 AppError 边界门禁与全量 Host `swift test`**

Run:
1. `bash scripts/check_p1_apperror_gate.sh`
2. `swift test --package-path ios/Contracts`
Expected: P1 gate PASS；`swift test` 全部测试通过、零失败、零跳过。

- [ ] **Step 2: 运行 Mac Catalyst 测试与 Gate（必要时同步总数基线）**

Run:
1. `bash .github/scripts/catalyst-gate.test.sh`
2. 在 `ios/Contracts` 下执行：
   ```bash
   set -o pipefail
   xcodebuild test \
     -scheme KlineTrainerContracts-Package \
     -destination 'platform=macOS,variant=Mac Catalyst' \
     -only-testing:KlineTrainerContractsTests \
     -derivedDataPath /tmp/derived-trackb \
     -resultBundlePath /tmp/catalyst-trackb.xcresult 2>&1 | tee /tmp/catalyst-trackb.log
   ```
3. `bash .github/scripts/catalyst-gate.sh /tmp/catalyst-trackb.log`
4. 若日志中 `swift-testing` 实际总数超出 `2295 + 30`（触发 G7 上限提示），将 `.github/scripts/catalyst-total-baseline.txt` 同步为实际总数并重跑 `bash .github/scripts/catalyst-gate.sh /tmp/catalyst-trackb.log` 与 `bash .github/scripts/catalyst-gate.test.sh`（若改动了基线则独立 commit）；清理 `/tmp/derived-trackb`、`/tmp/catalyst-trackb.*`。

- [ ] **Step 3: 运行 iOS Simulator App 全目标构建验证**

Run:
`xcodebuild build -project ios/KlineTrainer/KlineTrainer.xcodeproj -scheme KlineTrainer -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO`
Expected: `** BUILD SUCCEEDED **`。

- [ ] **Step 4: 运行 Swift 增量工程质量检查与并行隔离 diff 审计**

Run:
1. `./scripts/quality-check.sh --swift`
2. `git diff --name-only origin/main`
Expected: SwiftLint 无新增违例或超阈回归；改动文件列表零触碰并行禁区（`HomeView`、`AppRootView`、`AppRouter`、`Settlement*`、`Drawing/`、`Render/`、`TrainingView`、`Models`、`backend/`、`docs/runbooks/`、`CONTRACT_VERSION`、DB migrations）。

---

## Plan Review 记录

### Review Routing V1.7.1 报告摘要

```text
Review: W3 Implementation Plan Review (docs/superpowers/plans/2026-12-04-configurable-backend-url.md)
Tier: L2
Reviewer requested: omp / opencode-go / glm-5.3 / high (go_glm53, repository_read_only: read,grep,glob)
Runtime observed: opencode-go / glm-5.3 (Round 1: exit 0, 6705 JSONL events, 56 tool calls [read:36, grep:19, glob:1], errors=[]; Round 2: exit 0, 1614 JSONL events, 14 tool calls [read:10, grep:4], errors=[]; Round 3: exit 0, 358 JSONL events, 3 tool calls [grep:2, read:1], errors=[]). Effort not independently observable in JSONL event schema.
Reason: W3 Plan Review 强制门禁；核查与已审批 Spec v2 一致性、TDD 可执行步骤、SwiftLint 规模约束、Catalyst gate 命令与并行隔离红线。
Outcome: PASS
Rounds: 3 / 3 / 6
Failed invocations: 0
Fallback / escalation: none
Budget extensions: none
Unresolved blockers: none
```

### 评审修订闭环

1. **Round 1 → Round 2（F1–F6, F8 已关闭）**：
   - **F1（Major，已关闭）**：`SettingsPanel.swift` 已有 473 行，将 `SettingsServerEntryRow` 抽至 `SettingsServerView.swift` 并加 `SettingsPanel.swift < 500` 守卫断言，避免触及 `.swiftlint.yml` `file_length: 500` 警告阈值；
   - **F2/F3（Minor，已关闭）**：补齐 `SettingsServerViewSourceGuardTests` 对 `loadError`/写失败呈错、`.onAppear` 预填、`.textSelection(.enabled)` 与未保存草稿提醒的守卫断言；
   - **F4/F6（Minor，已关闭）**：补齐 `DefaultSettingsDAOTests` 二次覆盖更新断言与精确 `P4-SettingsDAO`/`PR5a-InMemorySettingsDAO` 拒写错误信息；
   - **F5（Minor，已关闭）**：明确 IPv6 通过 `components.encodedHost = host.lowercased()` 赋值保留方括号；
   - **F8（Suggestion，已关闭）**：移除冗余 `SettingsStore.swift` 修改（第 6 参默认 `nil` 已满足 `zeroDefault`）；
   - **F7（说明）**：Task 6 采用 `.github/workflows/catalyst-build.yml` 真实必需检查命令（`-scheme KlineTrainerContracts-Package`，cwd `ios/Contracts`），替代 Spec §5.3 第 3 项的简写命令。
2. **Round 2 → Round 3（N1–N2 已关闭）**：明确 `SettingsRoute.swift` 走 `squeezedSource` 匹配 `"caseserver"`、`SettingsPanel.swift` 走 `squeezedSource` 匹配 `dependencies.apias?anyBackendHealthChecking`、`SettingsServerView.swift` 走原始文本匹配 `"服务器地址"`。
