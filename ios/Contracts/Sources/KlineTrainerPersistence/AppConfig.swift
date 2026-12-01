// Wave 2 顺位 11 — 生产组合根配置（spec 2026-06-08 §4.1）。纯值。
import Foundation

public struct AppConfig: Sendable {
    public let dbPath: URL          // app.sqlite 绝对路径（生产 = App Support dir）
    public let cacheRootDir: URL    // 训练集缓存根（生产 = Caches dir）
    public let backendBaseURL: URL  // P1 API base（生产 = NAS 部署后填；本 PR placeholder）
    public init(dbPath: URL, cacheRootDir: URL, backendBaseURL: URL) {
        self.dbPath = dbPath
        self.cacheRootDir = cacheRootDir
        self.backendBaseURL = backendBaseURL
    }
}

public extension AppConfig {
    /// Debug 构建下用来覆盖后端地址的环境变量名（与既有 `KLINE_SEED_FIXTURE` 同前缀）。
    static var backendBaseURLEnvironmentKey: String { "KLINE_BACKEND_BASE_URL" }

    /// 从环境变量字典解析后端地址；**任何**不可用的取值一律回落到 `fallback`（spec §6.1 契约表）。
    ///
    /// 刻意收字典而不是直接读 `ProcessInfo`：组合根在 app target 里，host 测试套件编译不到，
    /// 逻辑写在那儿等于零覆盖。这里是纯函数，任何配置下都可测、可变异验证（spec §4-D4）。
    ///
    /// 判据次序（每一条都有对应的测试档，少一条就会放一个连不上的地址进 App）：
    ///   1. 键缺失 / 空串 / 全空白 → 回落；
    ///   2. `URL(string:)` 失败 → 回落。⚠️ 别指望这一条拦住"不成形的文本"——实测现代
    ///      Foundation 会把 `"not a url"` 的空格编码掉并返回一个 URL，真正拦住它的是第 3 条；
    ///   3. scheme 不在 {http, https}（大小写不敏感）→ 回落；
    ///   4. 无 host（如 `https:///path`，scheme 合法但 host 为 nil）→ 回落。
    static func resolveBackendBaseURL(environment: [String: String], fallback: URL) -> URL {
        guard let raw = environment[backendBaseURLEnvironmentKey] else { return fallback }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return fallback }
        guard let url = URL(string: trimmed) else { return fallback }
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return fallback
        }
        guard let host = url.host(), !host.isEmpty else { return fallback }
        return url
    }
}
