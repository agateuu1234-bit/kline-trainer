import XCTest
@testable import KlineTrainerPersistence
import KlineTrainerContracts

final class DefaultAPIClientTests: XCTestCase {
    private let base = URL(string: "http://nas.local:8000")!
    private let validLease = "6f8a9c1d-2b3e-4f50-8a12-7d9e0f1b2c3d"  // openapi format=uuid

    private func client(_ stub: FakeHTTPTransport.Stub) -> (DefaultAPIClient, FakeHTTPTransport) {
        let fake = FakeHTTPTransport(stub: stub)
        return (DefaultAPIClient(baseURL: base, transport: fake), fake)
    }

    // MARK: reserveTrainingSets

    func test_reserve_full_decodes_lease_response() async throws {
        let body = try ContractFixtures.data("lease_response_full")
        let (api, fake) = client(.init(body: body, statusCode: 200))
        let lease = try await api.reserveTrainingSets(count: 2)
        XCTAssertEqual(lease.sets.count, 2)
        XCTAssertEqual(lease.sets[0].stockCode, "600519")
        XCTAssertEqual(lease.sets[0].contentHash, "deadbeef")
        let req = fake.capturedRequests.first!
        XCTAssertEqual(req.url?.path(), "/training-sets/meta")
        XCTAssertTrue(req.url?.query()?.contains("count=2") == true)
    }

    func test_reserve_empty_returns_empty_sets_no_throw() async throws {
        let body = try ContractFixtures.data("lease_response_empty")
        let (api, _) = client(.init(body: body, statusCode: 200))
        let lease = try await api.reserveTrainingSets(count: 5)
        XCTAssertEqual(lease.sets.count, 0)
    }

    func test_reserve_partial_returns_fewer_than_requested() async throws {
        let body = try ContractFixtures.data("lease_response_partial")
        let (api, _) = client(.init(body: body, statusCode: 200))
        let lease = try await api.reserveTrainingSets(count: 3)
        XCTAssertEqual(lease.sets.count, 1)
    }

    func test_reserve_invalid_count_throws_without_issuing_request() async {
        for bad in [0, -1, 101] {
            let (api, fake) = client(.init(body: Data(), statusCode: 200))
            do {
                _ = try await api.reserveTrainingSets(count: bad)
                XCTFail("count=\(bad) should throw")
            } catch let err as AppError {
                guard case .internalError(let module, _) = err else {
                    return XCTFail("count=\(bad): expected internalError, got \(err)")
                }
                XCTAssertEqual(module, "P1")
            } catch { XCTFail("count=\(bad): non-AppError: \(error)") }
            XCTAssertTrue(fake.capturedRequests.isEmpty, "count=\(bad) must not issue side-effecting reserve")
        }
    }

    func test_reserve_overfull_response_throws_internalError() async {
        let body = try! ContractFixtures.data("lease_response_full")  // 2 sets
        let (api, _) = client(.init(body: body, statusCode: 200))
        do {
            _ = try await api.reserveTrainingSets(count: 1)
            XCTFail("overfull response should throw")
        } catch let err as AppError {
            guard case .internalError(let module, _) = err else {
                return XCTFail("expected internalError, got \(err)")
            }
            XCTAssertEqual(module, "P1")
        } catch { XCTFail("non-AppError: \(error)") }
    }

    func test_reserve_malformed_body_throws_internalError_p1() async {
        let (api, _) = client(.init(body: Data("{not json".utf8), statusCode: 200))
        do {
            _ = try await api.reserveTrainingSets(count: 1)
            XCTFail("expected throw")
        } catch let err as AppError {
            guard case .internalError(let module, _) = err else {
                return XCTFail("expected internalError, got \(err)")
            }
            XCTAssertEqual(module, "P1")
        } catch { XCTFail("non-AppError: \(error)") }
    }

    func test_reserve_http_500_throws_serverError() async {
        let (api, _) = client(.init(body: Data(), statusCode: 500))
        await assertThrowsAppError(.network(.serverError(code: 500))) {
            _ = try await api.reserveTrainingSets(count: 1)
        }
    }

    func test_reserve_timeout_throws_network_timeout() async {
        let (api, _) = client(.init(error: URLError(.timedOut)))
        await assertThrowsAppError(.network(.timeout)) {
            _ = try await api.reserveTrainingSets(count: 1)
        }
    }

    func test_reserve_offline_throws_network_offline() async {
        let (api, _) = client(.init(error: URLError(.notConnectedToInternet)))
        await assertThrowsAppError(.network(.offline)) {
            _ = try await api.reserveTrainingSets(count: 1)
        }
    }

    func test_reserve_non_http_response_throws_internalError() async {
        let body = try! ContractFixtures.data("lease_response_full")
        let (api, _) = client(.init(body: body, statusCode: 200, returnNonHTTPResponse: true))
        do {
            _ = try await api.reserveTrainingSets(count: 1)
            XCTFail("expected throw")
        } catch let err as AppError {
            guard case .internalError = err else { return XCTFail("expected internalError, got \(err)") }
        } catch { XCTFail("non-AppError: \(error)") }
    }

    // MARK: confirmTrainingSet

    func test_confirm_200_succeeds_and_builds_url() async throws {
        let (api, fake) = client(.init(body: try ContractFixtures.data("confirm_ok"), statusCode: 200))
        try await api.confirmTrainingSet(id: 42, leaseId: validLease)
        let req = fake.capturedRequests.first!
        XCTAssertEqual(req.httpMethod, "POST")
        XCTAssertEqual(req.url?.path(), "/training-set/42/confirm")
        XCTAssertTrue(req.url?.query()?.contains("lease_id=\(validLease)") == true)
    }

    func test_confirm_idempotent_repeat_200() async throws {
        let (api, _) = client(.init(body: try ContractFixtures.data("confirm_ok"), statusCode: 200))
        try await api.confirmTrainingSet(id: 1, leaseId: validLease)
        try await api.confirmTrainingSet(id: 1, leaseId: validLease)
    }

    func test_confirm_invalid_lease_id_throws_without_request() async {
        let (api, fake) = client(.init(body: Data(), statusCode: 200))
        do {
            try await api.confirmTrainingSet(id: 1, leaseId: "not-a-uuid")
            XCTFail("invalid leaseId should throw")
        } catch let err as AppError {
            guard case .internalError(let module, _) = err else {
                return XCTFail("expected internalError, got \(err)")
            }
            XCTAssertEqual(module, "P1")
        } catch { XCTFail("non-AppError: \(error)") }
        XCTAssertTrue(fake.capturedRequests.isEmpty, "invalid leaseId must not issue confirm")
    }

    func test_confirm_200_malformed_body_throws_decode_failed() async {
        let (api, fake) = client(.init(body: Data("{not json".utf8), statusCode: 200))
        do {
            try await api.confirmTrainingSet(id: 1, leaseId: validLease)
            XCTFail("malformed 200 body should throw")
        } catch let err as AppError {
            guard case .internalError(let module, let detail) = err else {
                return XCTFail("expected internalError, got \(err)")
            }
            XCTAssertEqual(module, "P1")
            XCTAssertEqual(detail, "confirm_decode_failed")
        } catch { XCTFail("non-AppError: \(error)") }
        XCTAssertEqual(fake.capturedRequests.count, 1)
    }

    func test_confirm_200_ok_false_throws_not_ok() async {
        let (api, fake) = client(.init(body: Data(#"{"ok":false}"#.utf8), statusCode: 200))
        do {
            try await api.confirmTrainingSet(id: 1, leaseId: validLease)
            XCTFail("{ok:false} should throw")
        } catch let err as AppError {
            guard case .internalError(let module, let detail) = err else {
                return XCTFail("expected internalError, got \(err)")
            }
            XCTAssertEqual(module, "P1")
            XCTAssertEqual(detail, "confirm_not_ok")
        } catch { XCTFail("non-AppError: \(error)") }
        XCTAssertEqual(fake.capturedRequests.count, 1)
    }

    func test_confirm_409_throws_leaseExpired() async {
        let (api, _) = client(.init(body: try! ContractFixtures.data("error_lease_expired"), statusCode: 409))
        await assertThrowsAppError(.network(.leaseExpired)) {
            try await api.confirmTrainingSet(id: 1, leaseId: validLease)
        }
    }

    func test_confirm_404_throws_leaseNotFound() async {
        let (api, _) = client(.init(body: try! ContractFixtures.data("error_not_found"), statusCode: 404))
        await assertThrowsAppError(.network(.leaseNotFound)) {
            try await api.confirmTrainingSet(id: 1, leaseId: validLease)
        }
    }

    func test_confirm_500_throws_serverError() async {
        let (api, _) = client(.init(body: Data(), statusCode: 500))
        await assertThrowsAppError(.network(.serverError(code: 500))) {
            try await api.confirmTrainingSet(id: 1, leaseId: validLease)
        }
    }

    // codex branch-diff F2：非预期 4xx = terminal（不可重试）。
    func test_reserve_http_400_throws_terminal_internalError() async {
        let (api, _) = client(.init(body: Data(), statusCode: 400))
        await assertInternalErrorP1(detail: "http_400") {
            _ = try await api.reserveTrainingSets(count: 1)
        }
        XCTAssertFalse(AppError.internalError(module: "P1", detail: "http_400").isRecoverable)
    }

    func test_confirm_403_throws_terminal_internalError() async {
        let (api, _) = client(.init(body: Data(), statusCode: 403))
        await assertInternalErrorP1(detail: "http_403") {
            try await api.confirmTrainingSet(id: 1, leaseId: validLease)
        }
    }

    // MARK: downloadTrainingSet

    func test_download_200_returns_file_with_contents() async throws {
        let payload = Data("PK\u{03}\u{04}fakezip".utf8)
        let (api, fake) = client(.init(statusCode: 200, downloadFileContents: payload))
        let url = try await api.downloadTrainingSet(id: 7)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(try Data(contentsOf: url), payload)
        XCTAssertEqual(fake.capturedRequests.first?.url?.path(), "/training-set/7/download")
        try? FileManager.default.removeItem(at: url)
    }

    func test_download_404_throws_fileNotFound_terminal() async {
        let (api, _) = client(.init(statusCode: 404))
        await assertThrowsAppError(.trainingSet(.fileNotFound)) {
            _ = try await api.downloadTrainingSet(id: 7)
        }
        XCTAssertFalse(AppError.trainingSet(.fileNotFound).isRecoverable)
    }

    func test_download_500_throws_serverError() async {
        let (api, _) = client(.init(statusCode: 500))
        await assertThrowsAppError(.network(.serverError(code: 500))) {
            _ = try await api.downloadTrainingSet(id: 7)
        }
    }

    func test_download_offline_throws_network_offline() async {
        let (api, _) = client(.init(error: URLError(.networkConnectionLost)))
        await assertThrowsAppError(.network(.offline)) {
            _ = try await api.downloadTrainingSet(id: 7)
        }
    }

    func test_download_non200_cleans_temp_file() async {
        let (api, fake) = client(.init(statusCode: 500, downloadFileContents: Data("garbage".utf8)))
        do {
            _ = try await api.downloadTrainingSet(id: 7)
            XCTFail("500 download should throw")
        } catch { /* 预期抛错；类型不重要，此处只验证临时文件清理 */ }
        let temp = fake.lastDownloadTempURL
        XCTAssertNotNil(temp)
        XCTAssertFalse(FileManager.default.fileExists(atPath: temp!.path), "temp file must be cleaned on failure")
    }

    // MARK: cancellation

    func test_reserve_cancellationError_rethrows_as_cancellation() async {
        let (api, _) = client(.init(error: CancellationError()))
        do {
            _ = try await api.reserveTrainingSets(count: 1)
            XCTFail("expected CancellationError")
        } catch is CancellationError {
        } catch { XCTFail("expected CancellationError, got \(error)") }
    }

    func test_download_urlerror_cancelled_rethrows_as_cancellation() async {
        let (api, fake) = client(.init(error: URLError(.cancelled)))
        do {
            _ = try await api.downloadTrainingSet(id: 7)
            XCTFail("expected CancellationError")
        } catch is CancellationError {
        } catch { XCTFail("expected CancellationError, got \(error)") }
        XCTAssertNil(fake.lastDownloadTempURL, "cancel before file write → 无临时文件")
    }

    // MARK: meta 字段契约校验

    func test_reserve_invalid_lease_id_in_meta_throws() async {
        let bad = #"{"lease_id":"not-a-uuid","expires_at":"2026-05-22T12:00:00Z","sets":[]}"#
        let (api, _) = client(.init(body: Data(bad.utf8), statusCode: 200))
        await assertInternalErrorP1(detail: "meta_invalid_lease_id") {
            _ = try await api.reserveTrainingSets(count: 1)
        }
    }

    func test_reserve_invalid_expires_at_throws() async {
        let bad = #"{"lease_id":"6f8a9c1d-2b3e-4f50-8a12-7d9e0f1b2c3d","expires_at":"not-a-date","sets":[]}"#
        let (api, _) = client(.init(body: Data(bad.utf8), statusCode: 200))
        await assertInternalErrorP1(detail: "meta_invalid_expires_at") {
            _ = try await api.reserveTrainingSets(count: 1)
        }
    }

    func test_reserve_invalid_content_hash_throws() async {
        let bad = #"""
        {"lease_id":"6f8a9c1d-2b3e-4f50-8a12-7d9e0f1b2c3d","expires_at":"2026-05-22T12:00:00Z","sets":[{"id":1,"stock_code":"600519","stock_name":"x","filename":"a.zip","schema_version":1,"content_hash":"ZZZZ"}]}
        """#
        let (api, _) = client(.init(body: Data(bad.utf8), statusCode: 200))
        await assertInternalErrorP1(detail: "meta_invalid_content_hash") {
            _ = try await api.reserveTrainingSets(count: 1)
        }
    }

    func test_reserve_accepts_fractional_seconds_expires_at() async throws {
        let body = #"{"lease_id":"6f8a9c1d-2b3e-4f50-8a12-7d9e0f1b2c3d","expires_at":"2026-05-22T12:34:56.123Z","sets":[]}"#
        let (api, _) = client(.init(body: Data(body.utf8), statusCode: 200))
        let lease = try await api.reserveTrainingSets(count: 1)
        XCTAssertEqual(lease.sets.count, 0)  // 带毫秒的合法 expires_at 不应被拒
    }

    // MARK: - helpers
    private func assertThrowsAppError(
        _ expected: AppError, _ op: () async throws -> Void,
        file: StaticString = #filePath, line: UInt = #line
    ) async {
        do {
            try await op()
            XCTFail("expected throw \(expected)", file: file, line: line)
        } catch let err as AppError {
            XCTAssertEqual(err, expected, file: file, line: line)
        } catch {
            XCTFail("non-AppError thrown: \(error)", file: file, line: line)
        }
    }

    private func assertInternalErrorP1(
        detail expected: String, _ op: () async throws -> Void,
        file: StaticString = #filePath, line: UInt = #line
    ) async {
        do {
            try await op()
            XCTFail("expected internalError \(expected)", file: file, line: line)
        } catch let err as AppError {
            guard case .internalError(let module, let detail) = err else {
                return XCTFail("expected internalError, got \(err)", file: file, line: line)
            }
            XCTAssertEqual(module, "P1", file: file, line: line)
            XCTAssertEqual(detail, expected, file: file, line: line)
        } catch {
            XCTFail("non-AppError thrown: \(error)", file: file, line: line)
        }
    }

    // MARK: - Dynamic baseURLProvider

    private final class MutableURLBox: @unchecked Sendable {
        private let lock = NSLock()
        private var current: URL

        init(_ initial: URL) {
            self.current = initial
        }

        func get() -> URL {
            lock.withLock { current }
        }

        func set(_ newURL: URL) {
            lock.withLock { current = newURL }
        }
    }

    func test_dynamic_baseURLProvider_switches_across_requests_without_recreating_client() async throws {
        let initialURL = try XCTUnwrap(URL(string: "http://old.nas.local:8000"))
        let updatedURL = try XCTUnwrap(URL(string: "https://fnos.tail9dc815.ts.net"))
        let urlBox = MutableURLBox(initialURL)
        let body = try ContractFixtures.data("lease_response_empty")
        let fake = FakeHTTPTransport(stub: .init(
            body: body,
            statusCode: 200,
            downloadFileContents: Data("zip-bytes".utf8)
        ))
        let api = DefaultAPIClient(
            defaultEndpoint: BackendURLConfig.defaultEndpoint(for: initialURL),
            baseURLProvider: { urlBox.get() },
            transport: fake
        )

        _ = try await api.reserveTrainingSets(count: 1)
        urlBox.set(updatedURL)
        _ = try await api.reserveTrainingSets(count: 1)

        XCTAssertEqual(fake.capturedRequests[0].url?.host(), "old.nas.local")
        XCTAssertEqual(fake.capturedRequests[1].url?.host(), "fnos.tail9dc815.ts.net")

        urlBox.set(initialURL)
        let dl1 = try await api.downloadTrainingSet(id: 7)
        try? FileManager.default.removeItem(at: dl1)
        urlBox.set(updatedURL)
        let dl2 = try await api.downloadTrainingSet(id: 7)
        try? FileManager.default.removeItem(at: dl2)

        XCTAssertEqual(fake.capturedRequests[2].url?.host(), "old.nas.local")
        XCTAssertEqual(fake.capturedRequests[3].url?.host(), "fnos.tail9dc815.ts.net")

        urlBox.set(initialURL)
        let confirmFake = FakeHTTPTransport(stub: .init(body: Data(#"{"ok":true}"#.utf8), statusCode: 200))
        let confirmAPI = DefaultAPIClient(
            defaultEndpoint: BackendURLConfig.defaultEndpoint(for: initialURL),
            baseURLProvider: { urlBox.get() },
            transport: confirmFake
        )
        try await confirmAPI.confirmTrainingSet(id: 7, leaseId: validLease)
        urlBox.set(updatedURL)
        try await confirmAPI.confirmTrainingSet(id: 7, leaseId: validLease)

        XCTAssertEqual(confirmFake.capturedRequests[0].url?.host(), "old.nas.local")
        XCTAssertEqual(confirmFake.capturedRequests[1].url?.host(), "fnos.tail9dc815.ts.net")
    }

    // MARK: - checkHealth(at:)

    func test_checkHealth_success_decodes_status_repository_and_request_shape() async throws {
        let target = try XCTUnwrap(URL(string: "https://FNOS.Tail9dc815.TS.net///"))
        let payload = #"{"status":"ok","repository":"asyncpg"}"#
        let (api, fake) = client(.init(body: Data(payload.utf8), statusCode: 200))

        let report = try await api.checkHealth(at: target)

        XCTAssertEqual(report.status, "ok")
        XCTAssertEqual(report.repository, "asyncpg")
        XCTAssertGreaterThanOrEqual(report.latencyMs, 0)
        XCTAssertEqual(report.checkedURL.absoluteString, "https://fnos.tail9dc815.ts.net/health")

        let req = try XCTUnwrap(fake.capturedRequests.first)
        XCTAssertEqual(req.httpMethod, "GET")
        XCTAssertEqual(req.url?.path(), "/health")
        XCTAssertEqual(req.timeoutInterval, 8.0, accuracy: 0.01)
        XCTAssertEqual(req.cachePolicy, .reloadIgnoringLocalAndRemoteCacheData)
    }

    func test_checkHealth_missing_or_blank_repository_returns_nil_repository() async throws {
        let target = try XCTUnwrap(URL(string: "https://fnos.tail9dc815.ts.net"))
        for body in [
            #"{"status":"ok"}"#,
            #"{"status":"ok","repository":"   "}"#,
            #"{"status":"ok","repository":null}"#
        ] {
            let (api, _) = client(.init(body: Data(body.utf8), statusCode: 200))
            let report = try await api.checkHealth(at: target)
            XCTAssertNil(report.repository)
        }
    }

    func test_checkHealth_failure_matrix_matches_m04_gate1() async throws {
        let validTarget = try XCTUnwrap(URL(string: "https://fnos.tail9dc815.ts.net"))

        // 1. Invalid baseURL -> .internalError("P1", "invalid_base_url") + zero requests
        let invalidTarget = try XCTUnwrap(URL(string: "https:///path"))
        let (invalidClient, invalidFake) = client(.init(statusCode: 200))
        await assertInternalErrorP1(detail: "invalid_base_url") {
            _ = try await invalidClient.checkHealth(at: invalidTarget)
        }
        XCTAssertTrue(invalidFake.capturedRequests.isEmpty)

        // 2. Timeout -> .network(.timeout)
        let (timeoutClient, _) = client(.init(error: URLError(.timedOut)))
        await assertThrowsAppError(.network(.timeout)) {
            _ = try await timeoutClient.checkHealth(at: validTarget)
        }

        // 3. Offline / cannotFindHost -> .network(.offline)
        for offlineCode in [URLError.Code.notConnectedToInternet, .cannotFindHost] {
            let (offlineClient, _) = client(.init(error: URLError(offlineCode)))
            await assertThrowsAppError(.network(.offline)) {
                _ = try await offlineClient.checkHealth(at: validTarget)
            }
        }

        // 4. ATS -1022 -> .internalError("P1", "url_error_-1022")
        let (atsClient, _) = client(.init(error: URLError(.appTransportSecurityRequiresSecureConnection)))
        await assertInternalErrorP1(detail: "url_error_-1022") {
            _ = try await atsClient.checkHealth(at: validTarget)
        }

        // 5. TLS -1200 -> .internalError("P1", "url_error_-1200")
        let (tlsClient, _) = client(.init(error: URLError(.secureConnectionFailed)))
        await assertInternalErrorP1(detail: "url_error_-1200") {
            _ = try await tlsClient.checkHealth(at: validTarget)
        }

        // 6. Non-HTTPURLResponse -> .internalError("P1", "non_http_response")
        let (nonHTTPClient, _) = client(.init(returnNonHTTPResponse: true))
        await assertInternalErrorP1(detail: "non_http_response") {
            _ = try await nonHTTPClient.checkHealth(at: validTarget)
        }

        // 7. HTTP 503 / 429 -> .network(.serverError(code: ...))
        for code in [503, 429] {
            let (serverErrClient, _) = client(.init(statusCode: code))
            await assertThrowsAppError(.network(.serverError(code: code))) {
                _ = try await serverErrClient.checkHealth(at: validTarget)
            }
        }

        // 8. HTTP 404 -> .internalError("P1", "http_404")
        let (notFoundClient, _) = client(.init(statusCode: 404))
        await assertInternalErrorP1(detail: "http_404") {
            _ = try await notFoundClient.checkHealth(at: validTarget)
        }

        // 9. Malformed JSON -> .internalError("P1", "health_decode_failed")
        let (badJSONClient, _) = client(.init(body: Data("{broken".utf8), statusCode: 200))
        await assertInternalErrorP1(detail: "health_decode_failed") {
            _ = try await badJSONClient.checkHealth(at: validTarget)
        }

        // 10. Non-ok status -> .internalError("P1", "health_not_ok")
        let (notOKClient, _) = client(.init(body: Data(#"{"status":"error"}"#.utf8), statusCode: 200))
        await assertInternalErrorP1(detail: "health_not_ok") {
            _ = try await notOKClient.checkHealth(at: validTarget)
        }

        // 11. CancellationError and URLError(.cancelled) -> rethrows CancellationError
        for cancelErr: Error in [CancellationError(), URLError(.cancelled)] {
            let (cancelClient, _) = client(.init(error: cancelErr))
            do {
                _ = try await cancelClient.checkHealth(at: validTarget)
                XCTFail("Expected CancellationError for \(cancelErr)")
            } catch is CancellationError {
                // expected cooperative cancellation
            } catch {
                XCTFail("Expected CancellationError, got \(error)")
            }
        }
    }
}
