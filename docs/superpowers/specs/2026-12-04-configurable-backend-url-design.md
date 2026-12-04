# App 内可配置后端服务器地址与连通性检测设计规范

> **状态**：已审批（Spec v2，已通过独立 L2 Spec Review）
> **分支基线**：`feat/configurable-backend-url`（基于 `origin/main` `9592c04f`）
> **工作流级别**：W3（`Workflow Routing V1.0.0`：`brainstorming` 口径拍板 → 正式 Spec + 独立 L2 Spec Review → 正式 Plan + 独立 L2 Plan Review → TDD 实施 → 全量验证与增量质量核查 → 独立 L2 Pre-PR Review）
> **治理与契约锚点**：
> - `docs/governance/m04-apperror-translation-gate.md` + `scripts/check_p1_apperror_gate.sh`（P1 `APIClient` / `DefaultAPIClient` 所有方法仅抛 `AppError` 或协作取消 `CancellationError`）
> - `docs/governance/m05-concurrency-contract.md`（`@MainActor`、`Sendable`、跨 actor 隔离）
> - `ios/Contracts/Tests/KlineTrainerContractsTests/AppCompositionRootSourceGuardTests.swift`（组合根源码守卫）
> - `ios/Contracts/Tests/KlineTrainerPersistenceTests/AppConfigBackendURLTests.swift`（后端地址纯函数解析基线）
> - `.swiftlint.yml`（文件 `< 500` 行、类型 `< 350` 行、函数 `< 60` 行、圈复杂度 `< 10`、嵌套 `<= 3`、参数 `<= 6`、行宽 `< 140`）

---

## 一、背景、目标、非目标与并行隔离红线

### 1.1 背景与目标

当前版本的 `KlineTrainerApp.swift` 硬编码兜底地址 `http://kline-trainer.local`（`PR11-R1`），且仅在 `#if DEBUG` 下通过环境变量 `KLINE_BACKEND_BASE_URL` 覆盖。真机测试飞牛 NAS 时只能连接 MacBook 执行 `devicectl --environment-variables KLINE_BACKEND_BASE_URL=...` 临时注入；脱离电脑后冷启动即退回不可达的 `.local` 占位地址。

本次迭代旨在：
1. **持久化扩展**：在不触碰 SQLite schema 迁移与 `CONTRACT_VERSION` 的前提下，通过既有 key-value `settings` 表持久化用户自定义的后端地址，支持随时恢复默认；
2. **即时生效**：让 `DefaultAPIClient` 在每次发起请求时动态解析当前有效 `baseURL`，用户在设置页保存新地址后，切回「离线缓存管理」点击下载**无需重启 App 立即生效**；
3. **连通性探测（`GET /health`）**：支持直接测试输入框中的草稿地址或当前生效地址，展示延迟耗时（ms）与后端 `repository` 引擎（如 `asyncpg` / `inmemory`），或在失败时展示友好的中文故障原因与排查提示；
4. **设置二级页**：在新版 `SettingsPanel`（InsetGrouped Sheet + `NavigationStack`）中挂载「服务器地址」入口与二级设置页 `SettingsServerView`，100% 沿用 `HomeSurfaceTheme` 浅/暗双色板卡片风格。

### 1.2 非目标与冻结边界

1. **契约与 Schema 冻结**：不修改 `CONTRACT_VERSION`（保持 `"1.17"`），不修改 `TRAINING_SET_SCHEMA_VERSION`（保持 `2`），不新增任何 SQLite schema 迁移，不修改 `app_schema_v1.sql`。
2. **Wave 0 `APIClient` 协议冻结**：不修改 `APIClient` 既有 3 个业务方法签名（`reserveTrainingSets`、`downloadTrainingSet`、`confirmTrainingSet`），通过独立窄协议 `BackendHealthChecking` 暴露 `/health` 探测与默认端点元数据，避免破坏既有测试替身与消费者。
3. **`AppError` 枚举冻结**：不新增 `AppError` / `NetworkReason` case；UI 诊断层直接解析既有 `AppError`（含 `P1` 的 `detail` 错误码）生成中文原因与排查建议。
4. **组合根入口冻结**：不修改 `KlineTrainerApp.swift`（保留 `#if DEBUG` 内恰好 1 处 `AppConfig.resolveBackendBaseURL(...)` 调用，确保 `AppCompositionRootSourceGuardTests` 持续通过），不引入 Info.plist / xcconfig Release 编译期配置通道。
5. **不修改并行禁区文件（严禁触碰）**：
   - `HomeView.swift`、`HomeAssetCardView.swift`、`HomeContent.swift`、`AppRootView.swift`、`AppRouter.swift`
   - `SettlementView.swift`、`SettlementContent.swift`、`ios/**/Drawing/**`、`ios/**/Render/**`、`TrainingView.swift`、`Models.swift`
   - `backend/**`、`docs/runbooks/**`

---

## 二、用户已拍板决议（全部锁定）

| 编号 | 议题 | 最终拍板决议 |
|---|---|---|
| **决议 1** | **配置优先级** | `App 内保存的自定义地址 > Debug 环境变量 KLINE_BACKEND_BASE_URL > 兜底占位地址（http://kline-trainer.local）`。点击「恢复默认」清空自定义地址后，自动回落至环境变量（Debug 若配置）或兜底占位地址；Release 下无环境变量，行为一致。 |
| **决议 2** | **纯 `http://` 输入处理** | **允许保存与测试连接，同时在 UI 展示温和的黄色 iOS ATS 警告提示**（提示真机默认 ATS 可能拦截明文 HTTP，推荐优先使用 `https://` Tailscale Serve 地址），保留局域网 IP / 模拟器调试能力，并与 `AppConfigBackendURLTests` R1-2 放行口径一致。 |
| **决议 3** | **设置菜单入口分组** | 挂载在 `SettingsPanel` **「训练数据与缓存」** 分组（紧邻「离线缓存管理」），右侧副标题显示当前生效 `host`（含非默认端口时显示 `host:port`），回落兜底占位地址时显示「未配置」。 |
| **默认决议 4** | **保存前是否强制测通** | **不强制先通过「测试连接」**：只要 URL 格式校验合法即可保存（方便无网环境下提前预置地址）；「测试连接」独立按钮可随时探测输入框草稿地址或当前生效地址。 |

---

## 三、架构方案对比（Approaches）

| 方案 | 描述 | 权衡与结论 |
|---|---|---|
| **方案 1（选用）**：纯 Foundation 校验/诊断层 + `BackendHealthChecking` 窄协议 + `DefaultAPIClient` 动态 `baseURLProvider` | 1. 在 `KlineTrainerContracts` 新增纯 Foundation 的 `BackendURLConfig` 与 `BackendHealthModels`（含 `BackendHealthChecking` 协议与 `BackendHealthDiagnostics`）；<br>2. 在 `AppSettings` 新增可选 `backendBaseURL: String?`，`SettingsDAOImpl` 读写既有 `settings` 表的 `backend_base_url` 键；<br>3. `DefaultAPIClient` 实现 `BackendHealthChecking` 并支持注入 `@Sendable () async -> URL` provider；`AppContainer` 在构造时将 `[weak settings]` 的读取闭包注入 `DefaultAPIClient`；<br>4. `SettingsPanel` 通过 `dependencies.api as? any BackendHealthChecking` 向下传给 `SettingsServerView`。 | **选用理由**：<br>- **零触碰并行禁区**：无需修改 `AppRootView.swift`、`AppRouter.swift` 与 `SettingsPanelDependencies.init` 签名；<br>- **严格遵循 M0.4 / M0.5 / SwiftLint**：核心校验与诊断逻辑全在 Foundation 纯值层可测，接口参数均 `<= 6`；<br>- **无需重启即时生效**：每次业务请求动态求值 `baseURLProvider()`。 |
| **方案 2（拒绝）**：扩展 `APIClient` 协议或向 `AppRootView` / `SettingsPanelDependencies` 新增独立依赖参数 | 把 `checkHealth` 直接塞进 `APIClient`，或由 `AppRootView` 新增 `healthChecker` 参数穿透传递。 | **拒绝理由**：<br>- 触碰并行禁区 `AppRootView.swift`；<br>- 迫使所有测试中 mock `APIClient` 的结构体全部修改，且让 `SettingsPanelDependencies.init` 突破 `.swiftlint.yml` 6 参数上限。 |
| **方案 3（拒绝）**：使用 `UserDefaults` 存储自定义地址或仅在 App 启动时生效 | 单独用 `UserDefaults` 存服务器地址并在 `KlineTrainerApp.init` 读取。 | **拒绝理由**：<br>- 脱离 `SettingsStore` 的 `settings` 表事务与 `retryReload` / `forceResetAndReload` 损坏恢复体系；<br>- 无法满足「保存后无需重启即时生效」的核心业务目标。 |

---

## 四、详细模块设计与接口契约

> **代码规模守卫**：所有新建与修改的 Swift 文件及方法严格满足 `.swiftlint.yml`（文件 `< 500` 行，类型 `< 350` 行，函数 `< 60` 行，圈复杂度 `< 10`，嵌套 `<= 3`，公开函数与构造器参数 `<= 6`，单行 `< 140` 字符）。

### 4.1 纯 Foundation URL 校验、规范化与优先级解析：`BackendURLConfig.swift`

- 路径：`ios/Contracts/Sources/KlineTrainerContracts/Settings/BackendURLConfig.swift`（仅 `import Foundation`，host `swift test` 直接全覆盖）

#### 4.1.1 模型定义

```swift
public enum BackendBaseURLSource: String, Equatable, Sendable {
    case custom
    case debugEnvironment
    case fallback
}

public struct BackendResolvedEndpoint: Equatable, Sendable {
    public let url: URL
    public let source: BackendBaseURLSource

    public init(url: URL, source: BackendBaseURLSource) {
        self.url = url
        self.source = source
    }
}

public enum BackendURLSecurityHint: Equatable, Sendable {
    case none
    case cleartextHTTP
}

public enum BackendURLValidationError: Equatable, Sendable {
    case missingScheme
    case unsupportedScheme
    case missingHost
    case containsWhitespace
    case invalidPort
    case queryOrFragmentNotAllowed
    case credentialsNotAllowed
    case malformedURL
}

public enum BackendURLValidation: Equatable, Sendable {
    case empty
    case valid(URL, securityHint: BackendURLSecurityHint)
    case invalid(BackendURLValidationError)
}
```

#### 4.1.2 校验、规范化与解析规则

1. **兜底常量**：
   - `public static let fallbackBaseURL = URL(string: "http://kline-trainer.local")!`
   - `public static let fallbackEndpoint = BackendResolvedEndpoint(url: fallbackBaseURL, source: .fallback)`
2. **输入校验与规范化（`validate(_ raw: String) -> BackendURLValidation`）**：
   - **Step 1（首尾裁剪）**：`let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)`；若为空返回 `.empty`。
   - **Step 2（内部空白拒绝）**：若 `trimmed.contains(where: \.isWhitespace)` 返回 `.invalid(.containsWhitespace)`（避免 Foundation `URL(string:)` 自动把空格百分号编码）。
   - **Step 3（显式 scheme 分隔符）**：必须包含 `"://"`；缺失时返回 `.invalid(.missingScheme)`（避免 `URLComponents(string: "192.168.1.10:8010")` 将 IP 前段误判为 scheme）。
   - **Step 4（scheme 白名单）**：提取 `"://"` 前缀并小写，仅允许 `"http"` 或 `"https"`；其余返回 `.invalid(.unsupportedScheme)`。
   - **Step 5（禁止 query / fragment）**：若 `trimmed.contains("?") || trimmed.contains("#")` 返回 `.invalid(.queryOrFragmentNotAllowed)`（Base URL 不应携带查询参数或锚点）。
   - **Step 6（结构化解析）**：`guard var components = URLComponents(string: trimmed) else { return .invalid(.malformedURL) }`（拦截非数字端口如 `:abc` 或非法语法）。
   - **Step 7（禁止内嵌凭据）**：若 `components.user != nil || components.password != nil` 返回 `.invalid(.credentialsNotAllowed)`。
   - **Step 8（端口范围校验）**：实测 Foundation `URLComponents` 会把 `:0` 与 `:99999` 分别解析为 `port == 0` / `port == 99999` 而非返回 `nil`，因此显式校验 `if let port = components.port, !(1...65535).contains(port) { return .invalid(.invalidPort) }`。
   - **Step 9（非空 host）**：`guard let host = components.host, !host.isEmpty`；缺失则返回 `.invalid(.missingHost)`。
   - **Step 10（规范化与最终构建）**：
     - 将 `components.scheme`（`preserveSchemeCase == false` 时）与 `components.host` 规范化为小写（含域名与 IPv6 十六进制字母）；
     - 剥除 `components.path` 尾部所有连续 `"/"`（如 `"/"` → `""`，`"/api/"` → `"/api"`）；
     - `guard let normalizedURL = components.url else { return .invalid(.malformedURL) }`（兜底不可构造 URL）；
     - 生成 `securityHint = (scheme == "http") ? .cleartextHTTP : .none`，返回 `.valid(normalizedURL, securityHint: securityHint)`。
   - **复杂度拆解（SwiftLint `< 10` 守卫）**：将 Step 1–5 拆入私有辅助函数 `precheckRawInput(_:) -> BackendURLValidation?`，将 Step 6–10 拆入 `normalizeValidatedComponents(_:preserveSchemeCase:)`，确保每个函数圈复杂度 `< 10`。
3. **环境变量兼容解析（`parsePreservingSchemeCase(_ raw: String) -> URL?`）**：
   - 复用上述同一套严格校验与尾斜杠剥除辅助函数（`preserveSchemeCase: true`），保留原始 `scheme` 大小写并小写化 `host`，供 `AppConfig.resolveBackendBaseURL(environment:fallback:)` 调用；
   - **行为增量说明（vs 旧版 `AppConfig.resolveBackendBaseURL`）**：旧版仅校验 `URL(string:)`、`scheme` 与 `host`，会放行含内部空格、`?query`、`#fragment`、`user:pass@`、端口 `0`/`>65535` 的值且保留 host 大写与尾斜杠；委托共享校验后将统一拦截这些非法形态并将 host 小写化，同时 100% 保持 `AppConfigBackendURLTests`（含 `R1-7b` 大写 `HTTPS://...` 与 `R1-9` 尾斜杠一致）全绿通过。
4. **默认端点分类（`defaultEndpoint(for bootURL: URL) -> BackendResolvedEndpoint`）**：
   - 将 `bootURL` 与 `fallbackBaseURL` 经同一规范化口径比对（忽略大小写与尾斜杠）：一致则 source 为 `.fallback`，否则为 `.debugEnvironment`（供设置页区分当前是「Debug 环境变量」还是「默认占位」）。
5. **优先级解析（`resolveEffectiveEndpoint(customURLString: String?, defaultEndpoint: BackendResolvedEndpoint) -> BackendResolvedEndpoint`）**：
   - 若 `customURLString` 非空且通过 `validate(_:)` 得到 `.valid(let url, _)`，返回 `BackendResolvedEndpoint(url: url, source: .custom)`；
   - 否则（`nil`、空串或非法残留）安全回落至 `defaultEndpoint`。
6. **UI 展示与摘要辅助函数**：
   - `settingsRowSummary(effective: BackendResolvedEndpoint) -> String`：
     - 当 `effective.source == .fallback` 时返回 `"未配置"`；
     - 当 `effective.source == .custom` 或 `.debugEnvironment` 时取 `effective.url.host()`：若 `host` 含 `":"` 且未带方括号（`URL.host()` 对 IPv6 字面量如 `http://[::1]:8010` 返回无方括号的 `"::1"`），先补齐为 `"[\(host)]"`；若存在显式端口则返回 `"\(displayHost):\(port)"`，否则返回 `displayHost`。
   - `validationErrorMessage(_ error: BackendURLValidationError) -> String?`：面向用户的清晰中文提示（如「请包含 http:// 或 https://」「不能包含空格」「不支持的协议，仅支持 http:// 或 https://」等）。
   - `securityHintMessage(_ hint: BackendURLSecurityHint) -> String?`：`.cleartextHTTP` 返回 `"明文 HTTP 连接在真机上可能被 iOS ATS 拦截，推荐优先使用 https://（如 Tailscale Serve 地址）"`；`.none` 返回 `nil`。
   - `sourceBadgeText(_ source: BackendBaseURLSource) -> String`：`.custom` → `"自定义地址"`，`.debugEnvironment` → `"环境变量"`，`.fallback` → `"默认占位"`。

---

### 4.2 持久化扩展：`AppSettings` + `SettingsDAOImpl` + `InMemorySettingsDAO`

#### 4.2.1 `AppSettings`（`ios/Contracts/Sources/KlineTrainerContracts/AppState.swift`）

- 新增可选属性 `public var backendBaseURL: String?`（默认 `nil`）：
  ```swift
  public init(commissionRate: Double,
              minCommissionEnabled: Bool,
              totalCapital: Double,
              displayMode: DisplayMode,
              initialCapital: Double = AppSettings.defaultTotalCapital,
              backendBaseURL: String? = nil)
  ```
  总参数数恰好为 **6**（符合 `.swiftlint.yml` `function_parameter_count` warning 阈值，且所有既有调用方无需改动）。
- `AppSettings.default` 与 `SettingsStore.zeroDefault` 中 `backendBaseURL` 均为 `nil`。

#### 4.2.2 `SettingsDAOImpl`（`ios/Contracts/Sources/KlineTrainerPersistence/Internal/SettingsDAOImpl.swift`）

- 在既有 key-value 表 `settings(key, value)` 新增第 6 个已知键：`private static let keyBackendBaseURL = "backend_base_url"`（**零 DB schema 迁移**）。
- **`loadSettings(_ db: Database)`**：
  - 若 `dict[keyBackendBaseURL]` 缺失（老库升级/首次启动）：返回 `nil`；
  - 若存在：调用 `BackendURLConfig.validate(raw)`：
    - `.valid(let normalized, _)` → 返回 `normalized.absoluteString`；
    - `.empty`（空串/纯空白）→ 视为未配置安全返回 `nil`（R1 将 malformed 标为 `.dbCorrupted` 的动机是防财务参数被静默置 0，空字符串 URL 无财务污染风险，若标为 `.dbCorrupted` 会锁死交易流程且强迫破坏性重置）；
    - `.invalid(_)`（非空但不可解析）→ 遵循 R1 `missing vs malformed` 原则，抛出 `AppError.persistence(.dbCorrupted)`。
- **`saveSettings(_ db: Database, settings s: AppSettings)`**：
  - 若 `let raw = s.backendBaseURL`：经 `BackendURLConfig.validate(raw)` 校验：
    - 合法 → 将规范化后的 `normalized.absoluteString` 通过 `INSERT OR REPLACE INTO settings(key, value)` 写入 `backend_base_url`；
    - 非法 → 抛出 `AppError.internalError(module: "P4-SettingsDAO", detail: "saveSettings refused: backendBaseURL invalid")`（与 `commissionRate` / `initialCapital` 同口径双层防毒化）；
  - 若 `s.backendBaseURL == nil`：**删除** `backend_base_url` 行（`DELETE FROM settings WHERE key = ?`），从而实现「恢复默认」清空存储，同时完全保持既有 `DefaultSettingsDAOTests.test_saveSettings_overwrites_existing` 对未配置自定义地址时 `settings` 表恰好 4 行的物理断言。
- **`resetCapital(_ db: Database)`**：保持不修改 `backend_base_url`。
- **`repairAllToDefaults(_ db: Database)`**：将 `backend_base_url` 行删除（恢复为 `nil`），同时写回其余 5 个默认键。

#### 4.2.3 `InMemorySettingsDAO`（`ios/Contracts/Sources/KlineTrainerContracts/PreviewFakes/InMemoryFakes.swift`）

- 镜像 `SettingsDAOImpl` 校验逻辑：
  - `saveSettings` 在锁外校验 `s.backendBaseURL`（非 `nil` 时必须 `.valid`，否则抛 `AppError.internalError(module: "PR5a-InMemorySettingsDAO", detail: ...)`，并将存储值规范化）；
  - `resetCapital()` 保留 `settings.backendBaseURL`；
  - `repairAllToDefaults()` 重置为 `.default`（`backendBaseURL == nil`）。

---

### 4.3 连通性检测模型、诊断与窄能力协议：`BackendHealthModels.swift`

- 路径：`ios/Contracts/Sources/KlineTrainerContracts/Network/BackendHealthModels.swift`（仅 `import Foundation`）

```swift
public struct BackendHealthReport: Equatable, Sendable {
    public let status: String
    public let repository: String?
    public let latencyMs: Int
    public let checkedURL: URL

    public init(status: String, repository: String?, latencyMs: Int, checkedURL: URL) {
        self.status = status
        self.repository = repository
        self.latencyMs = latencyMs
        self.checkedURL = checkedURL
    }
}

public struct BackendHealthFailureDiagnostic: Equatable, Sendable {
    public let reason: String
    public let hint: String

    public init(reason: String, hint: String) {
        self.reason = reason
        self.hint = hint
    }
}

public protocol BackendHealthChecking: Sendable {
    var defaultBackendEndpoint: BackendResolvedEndpoint { get }
    func checkHealth(at baseURL: URL) async throws -> BackendHealthReport
}
```

- **纯诊断格式化器 `BackendHealthDiagnostics`**：
  - `successSummary(for report: BackendHealthReport) -> String`：
    - 当 `report.repository` 非空时返回 `"已连接 · \(report.latencyMs)ms · \(repo)"`（如 `"已连接 · 38ms · asyncpg"`）；
    - 为 `nil` 时返回 `"已连接 · \(report.latencyMs)ms"`。
  - `describeFailure(_ error: AppError) -> BackendHealthFailureDiagnostic`：
    - `.network(.timeout)` → 原因 `"连接超时，服务器未在限定时间内响应"` + 提示 `"请确认手机与飞牛 NAS 网络连通（Tailscale 已开启），以及后端服务正在运行"`；
    - `.network(.offline)` → 原因 `"无法连接服务器（域名不可达或网络离线）"` + 提示 `"请检查地址拼写、手机网络连接，并确认飞牛 Tailscale / expose.sh 窗口已打开"`；
    - `.network(.serverError(let code))` → 原因 `"服务器返回异常状态码（HTTP \(code)）"` + 提示 `"后端服务可能未就绪或反向代理异常，请检查飞牛容器与 expose.sh 状态"`；
    - `.internalError(module: "P1", detail: let detail)`（拆入私有辅助函数 `describeP1InternalError(_ detail: String)` 以保持函数圈复杂度 `< 10`）：
      - `detail == "url_error_-1022"` → 原因 `"iOS ATS 策略拒绝明文 HTTP 连接"` + 提示 `"请改用 https:// 开头的 Tailscale Serve 地址（如 https://fnos.tail9dc815.ts.net）"`；
      - `detail` 命中 TLS/SSL 集合 `["url_error_-1200", "url_error_-1201", "url_error_-1202", "url_error_-1203", "url_error_-1204", "url_error_-1205", "url_error_-1206"]`（对应 `NSURLErrorSecureConnectionFailed` 至 `NSURLErrorClientCertificateRequired`）→ 原因 `"HTTPS/TLS 安全握手失败"` + 提示 `"请检查 Tailscale Serve HTTPS 证书或设备系统时间是否正确"`；
      - `detail.hasPrefix("http_")` → 提取 `let codeText = String(detail.dropFirst("http_".count))`，原因 `"服务端拒绝或端点不存在（HTTP \(codeText)）"` + 提示 `"请确认填写的是基础服务地址（不含 /health 等多余子路径），并检查代理配置"`；
      - `detail == "health_decode_failed" || detail == "health_not_ok"` → 原因 `"目标服务响应不符合 /health 健康检查格式"` + 提示 `"请确认地址指向正确的 K-Line Trainer 后端服务"`；
      - `detail == "invalid_base_url"` → 原因 `"服务器地址格式无效"` + 提示 `"请输入有效的 http:// 或 https:// 地址"`；
      - 其他 `P1` internalError → 原因 `"请求失败（\(detail)）"` + 通用网络检查提示；
    - 兜底 → `reason = error.userMessage` + 通用排查提示。

---

### 4.4 动态地址与 `/health` 实现：`DefaultAPIClient` + `AppConfig` + `AppContainer`

#### 4.4.1 `DefaultAPIClient`（`ios/Contracts/Sources/KlineTrainerPersistence/DefaultAPIClient.swift`）

- 协议遵循：`public actor DefaultAPIClient: APIClient, BackendHealthChecking`
- 构造器（保留既有 2 参构造器向后兼容，新增动态 provider 构造器 4 参）：
  - `public nonisolated let defaultBackendEndpoint: BackendResolvedEndpoint`
  - `private let baseURLProvider: @Sendable () async -> URL`
  - `private let healthTimeout: TimeInterval`
  - 既有：`public init(baseURL: URL, transport: HTTPRequesting = URLSession.shared)` → 以 `BackendURLConfig.defaultEndpoint(for: baseURL)` 作为 `defaultBackendEndpoint`、以 `{ baseURL }` 作为 `baseURLProvider`、`healthTimeout = 8.0`。
  - 新增：`public init(defaultEndpoint: BackendResolvedEndpoint, baseURLProvider: @escaping @Sendable () async -> URL, transport: HTTPRequesting = URLSession.shared, healthTimeout: TimeInterval = 8.0)`（4 参数，`<= 6`）。
- **动态地址解析**：
  - `reserveTrainingSets(count:)`、`downloadTrainingSet(id:)`、`confirmTrainingSet(id:leaseId:)` 在每次拼装 `URLRequest` 前执行 `let baseURL = await baseURLProvider()`，彻底消除构造期捕获静态 `baseURL` 的陈旧问题。
- **`checkHealth(at baseURL: URL) async throws -> BackendHealthReport`**：
  1. 校验输入地址：调用 `BackendURLConfig.validate(baseURL.absoluteString)`；非 `.valid(let normalizedBase, _)` 时立即 `throw AppError.internalError(module: "P1", detail: "invalid_base_url")`（不发网络请求）。
  2. 构造请求：`GET <normalizedBase>/health`（`URLRequest(url: normalizedBase.appending(path: "health"), cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: healthTimeout)`）。
  3. 耗时统计：使用 `ContinuousClock` 记录发起到收到响应的时长并换算为非负整数毫秒 `latencyMs`。
  4. 传输与错误边界（严格遵守 `scripts/check_p1_apperror_gate.sh` 3 条规则）：
     - `public` 方法体内**零 raw 危险 try**；
     - 网络请求经既有 `private func send(_ req: URLRequest)`（内部封装 `perform { try await self.transport.data(for: req) }`）；
     - HTTP 状态校验经既有 `requireStatus(response, 200)`（200 通过，5xx/429 映射 `.network(.serverError)`，4xx 映射 `.internalError(module: "P1", detail: "http_<code>")`，非 HTTP 映射 `.internalError(module: "P1", detail: "non_http_response")`）；
     - JSON 解码经新增 `private func decodeHealth(_ data: Data) throws -> HealthResponse`（解码失败抛 `AppError.internalError(module: "P1", detail: "health_decode_failed")`）；
     - 校验 `health.status.lowercased() == "ok"`，否则抛 `AppError.internalError(module: "P1", detail: "health_not_ok")`;
     - 对可选 `repository` 做 `trimmingCharacters(in: .whitespacesAndNewlines)`（空串归为 `nil`），返回 `BackendHealthReport`。

#### 4.4.2 `AppConfig`（`ios/Contracts/Sources/KlineTrainerPersistence/AppConfig.swift`）

- 保持现有属性与 `backendBaseURLEnvironmentKey` 不变；
- `resolveBackendBaseURL(environment:fallback:)` 内部改为委托 `BackendURLConfig.parsePreservingSchemeCase(raw) ?? fallback`，在完全保留 `AppConfigBackendURLTests` 全量行为的前提下消除重复校验逻辑。

#### 4.4.3 `AppContainer`（`ios/Contracts/Sources/KlineTrainerPersistence/AppContainer.swift`）

- 调整 `init(config: AppConfig, debugSeedFixtures: Bool = false)` 构造顺序（遵循 `m05-concurrency-contract.md` §跨 actor 捕获路径 A：先在 `@MainActor` 上下文构造 `@MainActor @Sendable` 读闭包，使外层 `@Sendable` 闭包不直接捕获非 `Sendable` 的 `SettingsStore` 引用，无循环引用、Swift 6 严格并发安全编译）：
  1. 先初始化 `db`、`cache`、`dbFactory`、可选 `#if DEBUG` seed 与 `settings: SettingsStore`；
  2. 计算 `let defaultEndpoint = BackendURLConfig.defaultEndpoint(for: config.backendBaseURL)`；
  3. 构造 `@MainActor @Sendable` 读取器并注入 `DefaultAPIClient`：
     ```swift
     let readCustomBackendURL: @MainActor @Sendable () -> String? = { [weak settings] in
         settings?.settings.backendBaseURL
     }
     let api = DefaultAPIClient(
         defaultEndpoint: defaultEndpoint,
         baseURLProvider: {
             let custom = await readCustomBackendURL()
             return BackendURLConfig.resolveEffectiveEndpoint(
                 customURLString: custom,
                 defaultEndpoint: defaultEndpoint
             ).url
         }
     )
     ```
- `SettingsStore` 若处于 `loadError` 阻塞态，其 `settings.backendBaseURL` 为 `nil`（`zeroDefault`），`baseURLProvider` 安全回落 `defaultEndpoint.url`；用户恢复设置或更新地址后，下一次请求立即生效。

---

### 4.5 设置菜单入口与二级页面：`SettingsRoute` + `SettingsPanel` + `SettingsServerView`

#### 4.5.1 `SettingsRoute.swift` & `SettingsPanel.swift`

- `SettingsRoute` 新增 `case server`。
- **`SettingsPanelDependencies` 零增参**：不新增构造器参数（保持 6 参数），直接通过 `dependencies.api as? any BackendHealthChecking` 获取健康检查器与 `defaultBackendEndpoint`（缺省时安全回退 `BackendURLConfig.fallbackEndpoint`）。
- **`trainingDataSection`（「训练数据与缓存」）**：
  - 在「离线缓存管理」行下方新增 `NavigationLink(value: SettingsRoute.server)`：
    - 图标徽章：`SettingsRowBadge(systemName: "server.rack", color: HomeSurfaceTheme.accentColor(for: colorScheme))`
    - 标题：`"服务器地址"`
    - 右侧副标题：`BackendURLConfig.settingsRowSummary(effective: currentEndpoint)`（`.font(.subheadline)`、`.foregroundStyle(.secondary)`、`.lineLimit(1)`、`.truncationMode(.middle)`）
- **`destinationView(for:)`**：
  - `.server` 路由至 `SettingsServerView(settings: dependencies.settings, healthChecker: dependencies.api as? any BackendHealthChecking, onClose: { closeSheet() })`。
- **`#if DEBUG` Preview**：
  - `_PreviewSettingsAPIClient` 补充遵循 `BackendHealthChecking`（返回 `BackendURLConfig.fallbackEndpoint` 及 mock `BackendHealthReport`），确保 Xcode Preview 正常编译预览。

#### 4.5.2 `SettingsServerView.swift`（`ios/Contracts/Sources/KlineTrainerContracts/UI/SettingsServerView.swift`）

沿用 `HomeSurfaceTheme` 浅/暗双色板卡片风格（与 `SettingsInitialCapitalView` / `SettingsCommissionView` / `SettingsCacheManagementView` 完全一致），页面结构自上而下为 4 个区域：

1. **卡片 1：当前生效地址状态卡**
   - 标题行：「当前生效服务器」 + 右侧来源胶囊徽标（`自定义地址` 强调色 / `环境变量` 警告色 / `默认占位` 柔和底色）；
   - 当前生效 URL 等宽展示（`font(.system(size: 13, design: .monospaced))`，支持文本选中复制 `.textSelection(.enabled)`）；
   - 副说明：「保存后立即生效，无需重启 App」。
2. **卡片 2：地址配置与操作卡**
   - 输入框：`TextField("例如 https://fnos.tail9dc815.ts.net", text: $urlInput)`：
     - `#if canImport(UIKit)` 配置 `.keyboardType(.URL)`、`.textInputAutocapitalization(.never)`、`.textContentType(.URL)`；
     - 通用 `.autocorrectionDisabled(true)`；
     - 绑定 `.onChange(of: urlInput)`：清空持久化错误提示并取消上一次在途的草稿探测结果（防止旧地址测试结果误导新输入）。
   - 实时提示区：
     - 若输入不为空且格式校验失败：红色/主题警示字显示 `validationErrorMessage`；
     - 若输入为合法 `http://` 地址：黄色温馨提示框（`HomeSurfaceTheme.warningSoftBackground` + `warningColor`），展示 ATS 提醒并推荐 `https://` Tailscale Serve 地址；
     - 若保存发生存储错误（如 `SettingsStore` 处于 `loadError` 阻塞态）：展示具体错误信息。
   - 操作按钮区：
     - **「测试连接」**按钮（次按钮样式）：当输入框非空且校验合法时探测输入框地址，输入框为空时探测当前生效地址；加载态展示 `ProgressView()` +「测试中…」；
     - **「保存地址」**按钮（主按钮 `accentGradient` 样式）：仅当输入通过 `BackendURLConfig.validate`（`.valid`）且未在提交中时可点击；保存规范化 URL 至 `settings.update { $0.backendBaseURL = normalized.absoluteString }`，更新输入框为规范化文本并弹出 Toast「已保存服务器地址，立即生效」；
     - **「恢复默认」**按钮（破坏性/柔和按钮样式）：仅当 `settings.settings.backendBaseURL != nil` 且未在提交中时可点击；执行 `settings.update { $0.backendBaseURL = nil }`，将输入框回填为默认地址（若非 fallback）或清空，弹出 Toast「已恢复默认服务器地址」。
3. **卡片 3：连通性检测结果卡（按状态展示）**
   - **测试中**：显示加载指示与正在探测的目标 URL；
   - **连接成功**：绿色/正常状态徽标 + `"已连接 · \(latencyMs)ms · \(repository)"`（或无 `repository` 时省略引擎名）；若所测 URL 与当前已保存生效 URL 不一致，附加提醒「当前测试的是尚未保存的输入地址，请点击保存生效」；
   - **连接失败**：红涨/告警状态徽标 + 中文失败原因 + 分条排查提示（Tailscale 开关、飞牛 `expose.sh` 窗口等）。
4. **卡片 4：使用说明卡**
   - 简明说明 Tailscale Serve `https://` 地址推荐用法、恢复默认的回落行为以及设置仅存本机。
5. **生命周期与取消清理**：
   - `.onAppear`：初始化 `urlInput`（优先预填 `settings.settings.backendBaseURL`，为 `nil` 时预填非 fallback 的环境变量地址，否则留空显示 placeholder）；
   - `.onDisappear`：取消在途的 `healthCheckTask`，避免视图退出后回调更新已销毁状态。

---

## 五、并发安全、M0.4 守卫与测试验证门禁

### 5.1 M0.4 边界翻译门禁（Gate 1 + Gate 2）

- **Gate 2 静态门禁**：`bash scripts/check_p1_apperror_gate.sh` 必须返回 0；`DefaultAPIClient.checkHealth(at:)` 所有 `throw` 走 `AppError` 或协作取消 `CancellationError`，`public` 方法体内零 raw 危险 `try`。
- **Gate 1 运行时失败注入矩阵**（全部在 `DefaultAPIClientTests.swift` 显式断言精确 `AppError` / `CancellationError`）：
  1. 非法 `baseURL`（如无 host `https:///path` 或非 `http/https`）→ `.internalError(module: "P1", detail: "invalid_base_url")`（且 zero HTTP requests）；
  2. `URLError(.timedOut)` → `.network(.timeout)`；
  3. `URLError(.notConnectedToInternet)` / `.cannotFindHost` / `.cannotConnectToHost` → `.network(.offline)`；
  4. `URLError(.appTransportSecurityRequiresSecureConnection)`（`-1022`）→ `.internalError(module: "P1", detail: "url_error_-1022")`；
  5. `URLError(.secureConnectionFailed)`（`-1200`）→ `.internalError(module: "P1", detail: "url_error_-1200")`；
  6. 非 HTTP 响应 → `.internalError(module: "P1", detail: "non_http_response")`；
  7. HTTP `500` / `503` / `429` → `.network(.serverError(code: ...))`；
  8. HTTP `404` / `401` → `.internalError(module: "P1", detail: "http_404")` 等；
  9. HTTP `200` 但畸形 JSON → `.internalError(module: "P1", detail: "health_decode_failed")`；
  10. HTTP `200` 但 `status != "ok"`（如 `"error"`）→ `.internalError(module: "P1", detail: "health_not_ok")`；
  11. `CancellationError` 与 `URLError(.cancelled)` → 重抛 `CancellationError`（协作取消例外）。

### 5.2 新增与更新单测覆盖

1. **`BackendURLConfigTests.swift`**（ContractsTests，仅 Foundation）：
   - 合法 `https://` / `http://` + 端口 + 子路径、大写 `HTTPS://` 与混合大小写 host 规范化小写（含 `parsePreservingSchemeCase` 仅保留 scheme 大小写而小写化 host）、尾斜杠（单/多 `/`）剥离、首尾空白裁剪；
   - IPv6 字面量：`http://[::1]:8010`、`http://[2408:8207:1234:ABCD::1]:8010/` 规范化为小写且 `settingsRowSummary` 正确渲染 `"[::1]:8010"`；
   - 全部非法输入分支：空串、纯空白、内部空格、缺 scheme（`fnos.tail9dc815.ts.net`、`192.168.1.1:8000`）、不支持协议（`ftp://`、`ws://`、`file://`）、缺失 host（`https:///path`）、端口 `0` / 非数字端口 `:abc` / 越界端口 `:99999`、包含 query `?` / fragment `#`、包含 `user:pass@`；
   - ATS 安全提示（`http` → `.cleartextHTTP`，`https` → `.none`）；
   - 优先级解析（`custom > debugEnvironment > fallback`，`custom == nil` 或非法时回落）与 `settingsRowSummary`（`"未配置"` vs `host` vs `host:port` vs IPv6）。
2. **`BackendHealthDiagnosticsTests.swift`**（ContractsTests，仅 Foundation）：
   - `successSummary`（含 `repository` 如 `"asyncpg"` 与 `repository == nil` 场景）；
   - `describeFailure` 覆盖超时、离线、5xx、4xx、ATS（`-1022`）、TLS（`-1200`）、解码失败、非 ok 状态与兜底路径。
3. **`DefaultSettingsDAOTests.swift`**（PersistenceTests）：
   - 老库缺键 `backend_base_url` → `loadSettings().backendBaseURL == nil`；
   - 数据库中存在空字符串/纯空白 `backend_base_url` → 安全回落 `nil`（不抛 `.dbCorrupted`）；
   - 保存有效 URL → 读取规范化往返；
   - 二次覆盖更新新 URL；
   - 设为 `nil` 保存 → 删除 `backend_base_url` 行（保持物理表行数回归守卫）；
   - 数据库中存在畸形 `backend_base_url` 值 → 抛 `.persistence(.dbCorrupted)`；
   - `saveSettings` 传入非法 `backendBaseURL` → 抛 `.internalError`；
   - `repairAllToDefaults` 清除 `backend_base_url` 行并恢复 `nil`；
   - `resetCapital` 保留已保存的 `backendBaseURL`。
4. **`DefaultAPIClientTests.swift`**（PersistenceTests）：
   - 动态 `baseURLProvider`：同一 `DefaultAPIClient` 实例在两次 `reserveTrainingSets` / `downloadTrainingSet` / `confirmTrainingSet` 调用间切换 provider 返回地址，验证第二次请求真实发往新地址；
   - `checkHealth(at:)` 成功路径（含 `repository: "asyncpg"`、无 `repository`、验证 `timeoutInterval == 8.0`、`cachePolicy == .reloadIgnoringLocalAndRemoteCacheData`、`httpMethod == "GET"`、请求路径 `/health`）；
   - 上述 §5.1 全部 11 项 Gate 1 失败注入与取消用例。
5. **`AppContainerTests.swift`**（PersistenceTests）：
   - 端到端接线集成测试：构造 `AppContainer` → 初始使用传入的 fallback/debug URL → 调用 `container.settings.update { $0.backendBaseURL = ... }` 保存新地址（经 `SettingsStore` → `DefaultAppDB`）→ 验证 `DefaultAPIClient` 下一次请求目标立即切换为新地址，无需重建容器；再次更新为 `nil` 恢复默认后立即回落。
6. **既有守卫保持全绿**：
   - `AppConfigBackendURLTests.swift`（R1-1..R1-9）
   - `AppCompositionRootSourceGuardTests.swift`（R2-0..R2-2）

### 5.3 五项全量验证门禁

实施完成后按顺序跑通全部检查并留存实际命令输出：
1. `bash scripts/check_p1_apperror_gate.sh`
2. `swift test --package-path ios/Contracts`
3. Mac Catalyst 测试与 Gate：`xcodebuild test -project ios/KlineTrainer/KlineTrainer.xcodeproj -scheme KlineTrainer -destination 'platform=macOS,variant=Mac Catalyst' ...` + `bash .github/scripts/catalyst-gate.sh` + `bash .github/scripts/catalyst-gate.test.sh`（若新增单测导致总用例数增长，按仓内流程同步基线）
4. iOS Simulator 构建验证：`xcodebuild build -project ios/KlineTrainer/KlineTrainer.xcodeproj -scheme KlineTrainer -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO`
5. 增量质量检查：`./scripts/quality-check.sh --swift`

---

## 六、风险与回滚

- **风险 1（Mac Catalyst 预期测试基线变化）**：新增 host 单测会使 `KlineTrainerContractsTests` / `KlineTrainerPersistenceTests` 用例总数增加。
  - **缓解**：以真实 Catalyst `xcodebuild test` 输出同步基线文件，并运行 `catalyst-gate.test.sh` 验证门禁脚本本身无退化。
- **风险 2（用户输入改写后残留旧探测结果）**：若用户测试旧地址成功后修改输入框未再测试，界面若继续显示绿色「已连接」会产生误导。
  - **缓解**：在 `onChange(of: urlInput)` 中主动取消在途 `healthCheckTask` 并清空 `healthResult`；且成功卡片显式提示所测 URL 与已保存地址不一致时需点击「保存地址」。
- **风险 3（`SettingsStore` 处于 `loadError` 损坏阻塞态）**：此时任何 `settings.update` 都会被 `SettingsStore` 拒绝。
  - **缓解**：`SettingsServerView` 捕获错误并以行内提示 + Toast 告知用户先在设置主页面「系统与状态」恢复本地设置；`baseURLProvider` 自动安全回落 `defaultEndpoint.url`，不阻断 App 运行。
- **风险 4（既有行为耦合：`DebugSeed` 与损坏全量重置）**：
  - `AppContainer+DebugSeed.swift` 通过 `s == pristineSettings` 判断全新库，一旦用户保存了自定义 `backendBaseURL`，`s != pristineSettings` 会自动跳过 debug fixture seeding（良性保护，避免覆盖用户配置）；
  - `SettingsStore.forceResetAndReload` 触发 `repairAllToDefaults()` 时会刻意删除 `backend_base_url` 并恢复 `nil`（与「全量恢复出厂默认设置」语义一致）。
- **回滚**：零 DB schema 迁移、零 `CONTRACT_VERSION` 修改、零并行禁区文件修改，任何异常均可整支安全回滚。

---

## 七、Spec Review 记录

### Review Routing V1.7.1 报告摘要

```text
Review: W3 Formal Design Spec Review (docs/superpowers/specs/2026-12-04-configurable-backend-url-design.md)
Tier: L2
Reviewer requested: omp / opencode-go / glm-5.3 / high (go_glm53, repository_read_only: read,grep,glob)
Runtime observed: opencode-go / glm-5.3 (Round 1: exit 0, 7072 JSONL events, 45 tool calls [read:34, grep:10, glob:1], errors=[]; Round 2: exit 0, 3310 JSONL events, 17 tool calls [read:10, grep:4, glob:3], errors=[]). Effort not independently observable in JSONL event schema.
Reason: W3 Spec Review 强制门禁；核查需求覆盖度、Swift 6 严格并发、m04/m05 治理契约、.swiftlint.yml 阈值、Foundation URLComponents 边界与并行隔离红线。
Outcome: PASS
Rounds: 2 / 3 / 6
Failed invocations: 0
Fallback / escalation: none
Budget extensions: none
Unresolved blockers: none
```

### Round 1 → Round 2 关键修订闭环

1. **F1（Major，已关闭）**：将 `AppContainer.init` 中 `baseURLProvider` 捕获 `SettingsStore` 的方式修正为先在 `@MainActor` 上下文构造 `@MainActor @Sendable () -> String?` 读取闭包，避免外层 `@Sendable` 闭包直接捕获非 `Sendable` 的 `SettingsStore`，满足 Swift 6 严格并发与 `m05-concurrency-contract.md` §跨 actor 捕获路径 A。
2. **F2（Major，已关闭）**：基于本地 Foundation 实测（`URLComponents` 将 `:0` / `:99999` 解析为 `port == 0` / `99999` 而非返回 `nil`），在 Step 8 显式增加 `!(1...65535).contains(port)` 范围校验，并在 Step 10 增加 `guard let normalizedURL = components.url` 防护。
3. **F3（Minor，已关闭）**：将 `validate(_:)` 拆为 `precheckRawInput(_:)` + `normalizeValidatedComponents(_:preserveSchemeCase:)`，将 `describeFailure(_:)` 拆出 `describeP1InternalError(_:)`，使各函数圈复杂度均 `< 10`。
4. **F4（Minor，已关闭）**：在 `settingsRowSummary` 中补齐 IPv6 字面量方括号回填（如 `[::1]:8010`），并新增 IPv6 规范化单测。
5. **F5（Minor，已关闭）**：明确 `parsePreservingSchemeCase` 相对旧版 `AppConfig.resolveBackendBaseURL` 的行为增量（拦截内部空白/query/fragment/userinfo/非法端口并小写化 host，保留 scheme 大小写以兼容 `AppConfigBackendURLTests` R1-7b/R1-9）。
6. **F6（Minor，已关闭）**：在 §六登记与 `AppContainer+DebugSeed.swift`（`pristineSettings`）及 `SettingsStore.forceResetAndReload`（`repairAllToDefaults` 清空自定义地址）的耦合关系。
7. **F7（Minor，已关闭）**：将数据库 `backend_base_url` 空串/纯空白值（`.empty`）温和回落为 `nil`，避免无财务风险的空串误触发 `.dbCorrupted` 阻塞交易流，非空非法值仍 fail-closed 抛 `.dbCorrupted`。
8. **F8（Suggestion，已关闭）**：明确 `http_` 状态码提取方式（`String(detail.dropFirst("http_".count))`）及 TLS/SSL `URLError` 码集合（`-1200` 至 `-1206`）。
