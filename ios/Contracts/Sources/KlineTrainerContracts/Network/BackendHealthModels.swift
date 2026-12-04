import Foundation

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

/// Narrow capability protocol for probing `/health` against arbitrary candidate backend base URLs.
public protocol BackendHealthChecking: Sendable {
    var defaultBackendEndpoint: BackendResolvedEndpoint { get }
    func checkHealth(at baseURL: URL) async throws -> BackendHealthReport
}

/// Pure formatter turning `/health` reports and `AppError` failures into user-facing Chinese diagnostics.
public enum BackendHealthDiagnostics {
    private static let defaultTroubleshootingHint =
        "请确认手机已开启 Tailscale、飞牛 NAS 后端服务与 expose.sh 正在运行，且地址填写正确"
    private static let tlsErrorCodes: Set<String> = Set(
        (-1206 ... -1200).map { "url_error_\($0)" }
    )

    public static func successSummary(for report: BackendHealthReport) -> String {
        if let repository = report.repository, !repository.isEmpty {
            return "已连接 · \(report.latencyMs)ms · \(repository)"
        }
        return "已连接 · \(report.latencyMs)ms"
    }

    public static func describeFailure(_ error: AppError) -> BackendHealthFailureDiagnostic {
        switch error {
        case .network(.timeout):
            return BackendHealthFailureDiagnostic(
                reason: "连接超时，服务器未在限定时间内响应",
                hint: "请确认手机与飞牛 NAS 网络连通（Tailscale 已开启），以及后端服务正在运行"
            )
        case .network(.offline):
            return BackendHealthFailureDiagnostic(
                reason: "无法连接服务器（域名不可达或网络离线）",
                hint: "请检查地址拼写、手机网络连接，并确认飞牛 Tailscale / expose.sh 窗口已打开"
            )
        case .network(.serverError(let code)):
            return BackendHealthFailureDiagnostic(
                reason: "服务器返回异常状态码（HTTP \(code)）",
                hint: "后端服务可能未就绪或反向代理异常，请检查飞牛容器与 expose.sh 状态"
            )
        case .internalError(module: "P1", detail: let detail):
            return describeP1InternalError(detail)
        default:
            return BackendHealthFailureDiagnostic(
                reason: error.userMessage,
                hint: defaultTroubleshootingHint
            )
        }
    }

    private static func describeP1InternalError(_ detail: String) -> BackendHealthFailureDiagnostic {
        if detail == "url_error_-1022" {
            return BackendHealthFailureDiagnostic(
                reason: "iOS ATS 策略拒绝明文 HTTP 连接",
                hint: "请改用 https:// 开头的 Tailscale Serve 地址（如 https://fnos.tail9dc815.ts.net）"
            )
        }
        if tlsErrorCodes.contains(detail) {
            return BackendHealthFailureDiagnostic(
                reason: "HTTPS/TLS 安全握手失败",
                hint: "请检查 Tailscale Serve HTTPS 证书或设备系统时间是否正确"
            )
        }
        if detail.hasPrefix("http_") {
            let codeText = String(detail.dropFirst("http_".count))
            return BackendHealthFailureDiagnostic(
                reason: "服务端拒绝或端点不存在（HTTP \(codeText)）",
                hint: "请确认填写的是基础服务地址（不含 /health 等多余子路径），并检查代理配置"
            )
        }
        if detail == "health_decode_failed" || detail == "health_not_ok" {
            return BackendHealthFailureDiagnostic(
                reason: "目标服务响应不符合 /health 健康检查格式",
                hint: "请确认地址指向正确的 K-Line Trainer 后端服务"
            )
        }
        if detail == "invalid_base_url" {
            return BackendHealthFailureDiagnostic(
                reason: "服务器地址格式无效",
                hint: "请输入有效的 http:// 或 https:// 地址"
            )
        }
        return BackendHealthFailureDiagnostic(
            reason: "请求失败（\(detail)）",
            hint: defaultTroubleshootingHint
        )
    }
}
