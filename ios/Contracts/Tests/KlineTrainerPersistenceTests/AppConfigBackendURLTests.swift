// ios/Contracts/Tests/KlineTrainerPersistenceTests/AppConfigBackendURLTests.swift
// spec 2026-08-14 §6.1 契约表 / §6.2 R1 族。
//
// 为什么判定逻辑在包里而不在组合根（spec §4-D4）：KlineTrainerApp.swift 在 app target 里，
// host 测试套件**根本编译不到它** —— 逻辑写在那儿等于零测试覆盖、无法变异验证。
// 这里是纯函数：收字典 + 回落地址，返回地址；不读 ProcessInfo，故任何配置下都可测。
import Foundation
import Testing
@testable import KlineTrainerPersistence

private let fallback = URL(string: "http://kline-trainer.local")!
private let key = AppConfig.backendBaseURLEnvironmentKey

private func resolve(_ value: String?) -> URL {
    AppConfig.resolveBackendBaseURL(
        environment: value.map { [key: $0] } ?? [:],
        fallback: fallback)
}

// MARK: 正向档（R1-1 / R1-2）——没有这两条，整个「应该回落」族会被空实现全绿放过

@Test("R1-1 合法 https 地址被采用")
func adoptsValidHTTPSURL() {
    #expect(resolve("https://fnos.tail9dc815.ts.net")
            == URL(string: "https://fnos.tail9dc815.ts.net")!)
}

@Test("R1-2 合法 http 地址被采用")
func adoptsValidHTTPURL() {
    #expect(resolve("http://192.168.5.229:8010")
            == URL(string: "http://192.168.5.229:8010")!)
}

// MARK: 回落族（R1-3 … R1-8）

@Test("R1-3 键缺失 → 回落")
func fallsBackWhenKeyMissing() {
    #expect(resolve(nil) == fallback)
}

@Test("R1-4 空串 → 回落")
func fallsBackOnEmptyString() {
    #expect(resolve("") == fallback)
}

@Test("R1-5 全空白 → 回落")
func fallsBackOnWhitespaceOnly() {
    #expect(resolve("   \t\n ") == fallback)
}

@Test("R1-6 不成形的文本 → 回落")
func fallsBackOnMalformedText() {
    // ⚠️ 别把这条写成「URL(string:) 返回 nil」——实测（2026-08-24）现代 Foundation 里
    //    URL(string: "not a url") **不返回 nil**，它会把空格百分号编码掉。
    //    真正挡住它的是下面 R1-7 那条 scheme 判据（这里 scheme 为 nil）。
    #expect(resolve("not a url") == fallback)
    #expect(resolve("hello") == fallback)
}

@Test("R1-7 scheme 不在 {http, https} → 回落")
func fallsBackOnForeignScheme() {
    #expect(resolve("file:///tmp/x") == fallback)
    #expect(resolve("ftp://example.com") == fallback)
}

@Test("R1-8 无 host → 回落")
func fallsBackWhenHostMissing() {
    // 实测：URL(string: "https:///path") 的 scheme 是 https 而 host 是 nil —— 只有
    // host 判据拦得住它。少了这条，App 会拿着一个连不上的地址去请求。
    #expect(resolve("https:///path") == fallback)
}

@Test("R1-7b scheme 大小写不敏感")
func acceptsUppercaseScheme() {
    #expect(resolve("HTTPS://fnos.tail9dc815.ts.net")
            == URL(string: "HTTPS://fnos.tail9dc815.ts.net")!)
}

// MARK: 形状锁（R1-9）

@Test("R1-9 base 带不带结尾斜杠，拼出的请求地址一致且正确")
func trailingSlashDoesNotChangeRequestURL() {
    // DefaultAPIClient 用 baseURL.appending(path:) 拼（实测 DefaultAPIClient.swift:32/49/68）。
    let withoutSlash = resolve("https://fnos.tail9dc815.ts.net")
    let withSlash = resolve("https://fnos.tail9dc815.ts.net/")
    #expect(withoutSlash.appending(path: "training-sets/meta")
            == withSlash.appending(path: "training-sets/meta"))
    #expect(withoutSlash.appending(path: "training-sets/meta").absoluteString
            == "https://fnos.tail9dc815.ts.net/training-sets/meta")
}

@Test("环境变量名就是 spec 定的那个（与 KLINE_SEED_FIXTURE 同前缀）")
func environmentKeyIsStable() {
    #expect(AppConfig.backendBaseURLEnvironmentKey == "KLINE_BACKEND_BASE_URL")
}

@Test("共享校验：host 规范化为小写同时保留 scheme 大小写并去尾斜杠")
func normalizesHostToLowercaseWhilePreservingSchemeCase() {
    #expect(resolve("HTTPS://FNOS.Tail9dc815.TS.net///")
            == URL(string: "HTTPS://fnos.tail9dc815.ts.net")!)
}

@Test("共享校验：拒绝内部空白、query、fragment、内嵌凭据、越界端口")
func rejectsDisallowedURLFormsAndFallsBack() {
    #expect(resolve("https://a b.com") == fallback)
    #expect(resolve("https://fnos.tail9dc815.ts.net?token=1") == fallback)
    #expect(resolve("https://fnos.tail9dc815.ts.net#section") == fallback)
    #expect(resolve("https://user:pass@fnos.tail9dc815.ts.net") == fallback)
    #expect(resolve("http://host:99999") == fallback)
    #expect(resolve("http://host:0") == fallback)
}
