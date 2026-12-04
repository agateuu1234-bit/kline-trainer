import Foundation
import Testing
@testable import KlineTrainerContracts

@Suite("BackendHealthDiagnostics")
struct BackendHealthDiagnosticsTests {
    @Test("successSummary formats latency and optional repository")
    func successSummaryFormatting() throws {
        let url = try #require(URL(string: "https://fnos.tail9dc815.ts.net"))
        let withRepo = BackendHealthReport(
            status: "ok",
            repository: "asyncpg",
            latencyMs: 38,
            checkedURL: url
        )
        #expect(BackendHealthDiagnostics.successSummary(for: withRepo) == "已连接 · 38ms · asyncpg")

        let withoutRepo = BackendHealthReport(
            status: "ok",
            repository: nil,
            latencyMs: 38,
            checkedURL: url
        )
        #expect(BackendHealthDiagnostics.successSummary(for: withoutRepo) == "已连接 · 38ms")
    }

    @Test("describeFailure produces specific Chinese diagnostics for network and P1 internal errors")
    func failureDiagnosticsMapping() {
        let timeout = BackendHealthDiagnostics.describeFailure(.network(.timeout))
        #expect(timeout.reason.contains("超时"))
        #expect(timeout.hint.contains("Tailscale"))

        let offline = BackendHealthDiagnostics.describeFailure(.network(.offline))
        #expect(offline.reason.contains("无法连接"))
        #expect(offline.hint.contains("expose.sh"))

        let server503 = BackendHealthDiagnostics.describeFailure(.network(.serverError(code: 503)))
        #expect(server503.reason.contains("503"))
        #expect(server503.hint.isEmpty == false)

        let ats = BackendHealthDiagnostics.describeFailure(
            .internalError(module: "P1", detail: "url_error_-1022")
        )
        #expect(ats.reason.contains("ATS"))
        #expect(ats.hint.contains("https://"))

        for code in -1206 ... -1200 {
            let tls = BackendHealthDiagnostics.describeFailure(
                .internalError(module: "P1", detail: "url_error_\(code)")
            )
            #expect(tls.reason.contains("TLS") || tls.reason.contains("HTTPS"))
            #expect(tls.hint.contains("证书"))
        }

        let http404 = BackendHealthDiagnostics.describeFailure(
            .internalError(module: "P1", detail: "http_404")
        )
        #expect(http404.reason.contains("404"))
        #expect(http404.hint.contains("/health"))

        let decodeFailed = BackendHealthDiagnostics.describeFailure(
            .internalError(module: "P1", detail: "health_decode_failed")
        )
        #expect(decodeFailed.reason.contains("/health"))

        let notOK = BackendHealthDiagnostics.describeFailure(
            .internalError(module: "P1", detail: "health_not_ok")
        )
        #expect(notOK.reason.contains("/health"))

        let invalidURL = BackendHealthDiagnostics.describeFailure(
            .internalError(module: "P1", detail: "invalid_base_url")
        )
        #expect(invalidURL.reason.contains("格式无效"))

        let fallback = BackendHealthDiagnostics.describeFailure(
            .persistence(.dbCorrupted)
        )
        #expect(fallback.reason.isEmpty == false)
        #expect(fallback.hint.isEmpty == false)
    }
}
