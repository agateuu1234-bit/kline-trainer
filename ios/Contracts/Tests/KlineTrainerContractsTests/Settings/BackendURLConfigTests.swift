import Foundation
import Testing
@testable import KlineTrainerContracts

@Suite("BackendURLConfig")
struct BackendURLConfigTests {
    @Test("Valid HTTPS URL trims whitespace, lowercases host, strips trailing slashes")
    func validateValidHTTPS() throws {
        let expected = try #require(URL(string: "https://fnos.tail9dc815.ts.net"))
        let result = BackendURLConfig.validate("  https://FNOS.Tail9dc815.TS.net///  ")
        #expect(result == .valid(expected, securityHint: .none))
    }

    @Test("Valid cleartext HTTP URL keeps subpath without trailing slash and emits cleartext hint")
    func validateValidCleartextHTTP() throws {
        let expected = try #require(URL(string: "http://192.168.1.10:8010/api"))
        let result = BackendURLConfig.validate("http://192.168.1.10:8010/api/")
        #expect(result == .valid(expected, securityHint: .cleartextHTTP))
    }

    @Test("IPv6 literals preserve brackets, lowercase hex, and render bracketed host:port summary")
    func ipv6NormalizationAndSummary() throws {
        let expectedLoopback = try #require(URL(string: "http://[::1]:8010"))
        #expect(BackendURLConfig.validate("http://[::1]:8010") == .valid(expectedLoopback, securityHint: .cleartextHTTP))

        let expectedHex = try #require(URL(string: "http://[2408:8207:1234:abcd::1]:8010"))
        #expect(
            BackendURLConfig.validate("http://[2408:8207:1234:ABCD::1]:8010/")
                == .valid(expectedHex, securityHint: .cleartextHTTP)
        )

        let endpoint = BackendResolvedEndpoint(url: expectedLoopback, source: .custom)
        #expect(BackendURLConfig.settingsRowSummary(effective: endpoint) == "[::1]:8010")
    }

    @Test("parsePreservingSchemeCase preserves uppercase scheme while lowercasing host and stripping trailing slash")
    func parsePreservingSchemeCase() throws {
        let parsed = try #require(BackendURLConfig.parsePreservingSchemeCase("HTTPS://FNOS.tail9dc815.ts.net/"))
        #expect(parsed.absoluteString == "HTTPS://fnos.tail9dc815.ts.net")
        #expect(BackendURLConfig.parsePreservingSchemeCase("https://a b.com") == nil)
        #expect(BackendURLConfig.parsePreservingSchemeCase("http://host:99999") == nil)
    }

    @Test("Empty and whitespace-only inputs resolve to .empty")
    func validateEmptyInputs() {
        #expect(BackendURLConfig.validate("") == .empty)
        #expect(BackendURLConfig.validate("  \n\t ") == .empty)
    }

    @Test("Invalid inputs map to deterministic BackendURLValidationError cases")
    func validateInvalidInputs() {
        #expect(BackendURLConfig.validate("https://a b.com") == .invalid(.containsWhitespace))
        #expect(BackendURLConfig.validate("192.168.1.10:8010") == .invalid(.missingScheme))
        #expect(BackendURLConfig.validate("fnos.tail9dc815.ts.net") == .invalid(.missingScheme))
        #expect(BackendURLConfig.validate("ftp://a.com") == .invalid(.unsupportedScheme))
        #expect(BackendURLConfig.validate("ws://a.com") == .invalid(.unsupportedScheme))
        #expect(BackendURLConfig.validate("file:///tmp/x") == .invalid(.unsupportedScheme))
        #expect(BackendURLConfig.validate("https:///path") == .invalid(.missingHost))
        #expect(BackendURLConfig.validate("https://") == .invalid(.missingHost))
        #expect(BackendURLConfig.validate("http://host:0") == .invalid(.invalidPort))
        #expect(BackendURLConfig.validate("http://host:99999") == .invalid(.invalidPort))
        #expect(BackendURLConfig.validate("http://host:abc") == .invalid(.malformedURL))
        #expect(BackendURLConfig.validate("https://host?a=1") == .invalid(.queryOrFragmentNotAllowed))
        #expect(BackendURLConfig.validate("https://host#frag") == .invalid(.queryOrFragmentNotAllowed))
        #expect(BackendURLConfig.validate("https://user:pass@host") == .invalid(.credentialsNotAllowed))
    }

    @Test("Priority order satisfies custom > debugEnvironment > fallback")
    func endpointPriorityAndDefaultClassification() throws {
        let fallbackNormalized = try #require(URL(string: "HTTP://KLINE-TRAINER.LOCAL/"))
        let detectedFallback = BackendURLConfig.defaultEndpoint(for: fallbackNormalized)
        #expect(detectedFallback == BackendURLConfig.fallbackEndpoint)

        let envURL = try #require(URL(string: "https://nas-dev.local:8010"))
        let envDefault = BackendURLConfig.defaultEndpoint(for: envURL)
        #expect(envDefault == BackendResolvedEndpoint(url: envURL, source: .debugEnvironment))

        let customEffective = BackendURLConfig.resolveEffectiveEndpoint(
            customURLString: "https://fnos.tail9dc815.ts.net/",
            defaultEndpoint: envDefault
        )
        #expect(customEffective.source == .custom)
        #expect(customEffective.url.absoluteString == "https://fnos.tail9dc815.ts.net")

        let nilFallback = BackendURLConfig.resolveEffectiveEndpoint(
            customURLString: nil,
            defaultEndpoint: envDefault
        )
        #expect(nilFallback == envDefault)

        let invalidFallback = BackendURLConfig.resolveEffectiveEndpoint(
            customURLString: "not-a-url",
            defaultEndpoint: BackendURLConfig.fallbackEndpoint
        )
        #expect(invalidFallback == BackendURLConfig.fallbackEndpoint)
    }

    @Test("Row summary and Chinese user messages match contract")
    func summaryAndMessages() throws {
        #expect(BackendURLConfig.settingsRowSummary(effective: BackendURLConfig.fallbackEndpoint) == "未配置")

        let tailnetURL = try #require(URL(string: "https://fnos.tail9dc815.ts.net"))
        #expect(
            BackendURLConfig.settingsRowSummary(
                effective: BackendResolvedEndpoint(url: tailnetURL, source: .custom)
            ) == "fnos.tail9dc815.ts.net"
        )

        let portURL = try #require(URL(string: "http://192.168.1.10:8010"))
        #expect(
            BackendURLConfig.settingsRowSummary(
                effective: BackendResolvedEndpoint(url: portURL, source: .debugEnvironment)
            ) == "192.168.1.10:8010"
        )

        #expect(BackendURLConfig.validationErrorMessage(.missingScheme)?.contains("http://") == true)
        #expect(BackendURLConfig.validationErrorMessage(.containsWhitespace)?.contains("空格") == true)
        #expect(BackendURLConfig.validationErrorMessage(.unsupportedScheme)?.contains("不支持") == true)
        #expect(BackendURLConfig.validationErrorMessage(.missingHost)?.isEmpty == false)
        #expect(BackendURLConfig.validationErrorMessage(.invalidPort)?.contains("端口") == true)
        #expect(BackendURLConfig.validationErrorMessage(.queryOrFragmentNotAllowed)?.isEmpty == false)
        #expect(BackendURLConfig.validationErrorMessage(.credentialsNotAllowed)?.isEmpty == false)
        #expect(BackendURLConfig.validationErrorMessage(.malformedURL)?.isEmpty == false)

        #expect(BackendURLConfig.securityHintMessage(.none) == nil)
        #expect(BackendURLConfig.securityHintMessage(.cleartextHTTP)?.contains("https://") == true)

        #expect(BackendURLConfig.sourceBadgeText(.custom) == "自定义地址")
        #expect(BackendURLConfig.sourceBadgeText(.debugEnvironment) == "环境变量")
        #expect(BackendURLConfig.sourceBadgeText(.fallback) == "默认占位")
    }
}
