import Foundation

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

/// Pure Foundation backend URL validation, normalization, priority resolution, and UI summary helpers.
public enum BackendURLConfig {
    public static let fallbackBaseURL: URL = URL(string: "http://kline-trainer.local") ?? URL(fileURLWithPath: "/")
    public static let fallbackEndpoint = BackendResolvedEndpoint(url: fallbackBaseURL, source: .fallback)

    /// Validates and normalizes user-entered backend base URLs (lowercasing scheme and host, stripping trailing slashes).
    public static func validate(_ raw: String) -> BackendURLValidation {
        runValidation(raw, preserveSchemeCase: false)
    }

    /// Validates and normalizes environment-injected URLs while preserving original scheme casing.
    public static func parsePreservingSchemeCase(_ raw: String) -> URL? {
        guard case .valid(let url, _) = runValidation(raw, preserveSchemeCase: true) else {
            return nil
        }
        return url
    }

    /// Classifies a process boot URL as `.fallback` or `.debugEnvironment` using normalized equivalence.
    public static func defaultEndpoint(for bootURL: URL) -> BackendResolvedEndpoint {
        if case .valid(let normalizedBootURL, _) = validate(bootURL.absoluteString) {
            if normalizedBootURL == fallbackBaseURL {
                return fallbackEndpoint
            }
            return BackendResolvedEndpoint(url: normalizedBootURL, source: .debugEnvironment)
        }
        return BackendResolvedEndpoint(url: bootURL, source: .debugEnvironment)
    }

    /// Resolves effective backend endpoint according to `custom > defaultEndpoint`.
    public static func resolveEffectiveEndpoint(
        customURLString: String?,
        defaultEndpoint: BackendResolvedEndpoint
    ) -> BackendResolvedEndpoint {
        guard let customURLString, case .valid(let url, _) = validate(customURLString) else {
            return defaultEndpoint
        }
        return BackendResolvedEndpoint(url: url, source: .custom)
    }

    /// Formats the settings row subtitle for the current effective endpoint.
    public static func settingsRowSummary(effective: BackendResolvedEndpoint) -> String {
        if effective.source == .fallback {
            return "未配置"
        }
        guard let host = effective.url.host(), !host.isEmpty else {
            return effective.url.absoluteString
        }
        let displayHost = (host.contains(":") && !host.hasPrefix("[")) ? "[\(host)]" : host
        if let port = effective.url.port {
            return "\(displayHost):\(port)"
        }
        return displayHost
    }

    public static func validationErrorMessage(_ error: BackendURLValidationError) -> String? {
        switch error {
        case .missingScheme:
            return "请包含协议前缀（例如 https:// 或 http://）"
        case .unsupportedScheme:
            return "不支持的协议，仅支持 http:// 或 https://"
        case .missingHost:
            return "请输入完整的服务器域名或 IP 地址"
        case .containsWhitespace:
            return "服务器地址不能包含空格或换行"
        case .invalidPort:
            return "端口号无效，请使用 1～65535 范围内的端口"
        case .queryOrFragmentNotAllowed:
            return "基础地址不能包含查询参数（?）或锚点（#）"
        case .credentialsNotAllowed:
            return "出于安全考虑，地址中不支持内嵌用户名或密码"
        case .malformedURL:
            return "服务器地址格式无效，请检查域名、IP 与端口"
        }
    }

    public static func securityHintMessage(_ hint: BackendURLSecurityHint) -> String? {
        switch hint {
        case .none:
            return nil
        case .cleartextHTTP:
            return "明文 HTTP 连接在真机上可能被 iOS ATS 拦截，推荐优先使用 https://（如 Tailscale Serve 地址）"
        }
    }

    public static func sourceBadgeText(_ source: BackendBaseURLSource) -> String {
        switch source {
        case .custom:
            return "自定义地址"
        case .debugEnvironment:
            return "环境变量"
        case .fallback:
            return "默认占位"
        }
    }

    // MARK: - Private Validation Helpers

    private static func runValidation(_ raw: String, preserveSchemeCase: Bool) -> BackendURLValidation {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let precheckResult = precheckTrimmedInput(trimmed) {
            return precheckResult
        }
        switch parseAndValidateComponents(trimmed) {
        case .invalid(let error):
            return .invalid(error)
        case .parsed(let components):
            return normalizeComponents(components, preserveSchemeCase: preserveSchemeCase)
        }
    }

    private enum ComponentParseOutcome {
        case parsed(URLComponents)
        case invalid(BackendURLValidationError)
    }

    private static func precheckTrimmedInput(_ trimmed: String) -> BackendURLValidation? {
        if trimmed.isEmpty {
            return .empty
        }
        if trimmed.contains(where: \.isWhitespace) {
            return .invalid(.containsWhitespace)
        }
        guard let schemeRange = trimmed.range(of: "://") else {
            return .invalid(.missingScheme)
        }
        let scheme = String(trimmed[..<schemeRange.lowerBound]).lowercased()
        if scheme != "http" && scheme != "https" {
            return .invalid(.unsupportedScheme)
        }
        if trimmed.contains("?") || trimmed.contains("#") {
            return .invalid(.queryOrFragmentNotAllowed)
        }
        return nil
    }

    private static func parseAndValidateComponents(_ trimmed: String) -> ComponentParseOutcome {
        guard let components = URLComponents(string: trimmed) else {
            return .invalid(.malformedURL)
        }
        if components.user != nil || components.password != nil {
            return .invalid(.credentialsNotAllowed)
        }
        if let port = components.port, !(1 ... 65535).contains(port) {
            return .invalid(.invalidPort)
        }
        return .parsed(components)
    }

    private static func normalizeComponents(
        _ source: URLComponents,
        preserveSchemeCase: Bool
    ) -> BackendURLValidation {
        var components = source
        guard let host = components.host, !host.isEmpty else {
            return .invalid(.missingHost)
        }
        let lowerScheme = components.scheme?.lowercased()
        if !preserveSchemeCase {
            components.scheme = lowerScheme
        }
        if host.contains(":") {
            components.encodedHost = host.lowercased()
        } else {
            components.host = host.lowercased()
        }
        while components.path.hasSuffix("/") {
            components.path.removeLast()
        }
        guard let normalizedURL = components.url else {
            return .invalid(.malformedURL)
        }
        let hint: BackendURLSecurityHint = lowerScheme == "http" ? .cleartextHTTP : .none
        return .valid(normalizedURL, securityHint: hint)
    }
}
