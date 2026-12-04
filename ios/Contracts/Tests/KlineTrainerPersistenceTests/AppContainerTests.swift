import Testing
import Foundation
@testable import KlineTrainerPersistence
import KlineTrainerContracts

@MainActor
@Suite("AppContainer")
struct AppContainerTests {
    static func tmpDir() -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    @Test("有效 config → 依赖图实例化（router 可达）+ 不抛")
    func validConfig_buildsGraph() throws {
        let dir = Self.tmpDir()
        let cfg = AppConfig(dbPath: dir.appendingPathComponent("app.sqlite"),
                            cacheRootDir: dir.appendingPathComponent("cache"),
                            backendBaseURL: URL(string: "http://kline-trainer.local")!)
        let container = try AppContainer(config: cfg)
        _ = container.router          // 预建 router 可达
        _ = container.coordinator
        _ = container.acceptance
    }

    @Test("DB 路径不可写 → init throws（DefaultAppDB 上抛）")
    func badDBPath_throws() {
        let cfg = AppConfig(dbPath: URL(fileURLWithPath: "/nonexistent-root-xyz/app.sqlite"),
                            cacheRootDir: FileManager.default.temporaryDirectory,
                            backendBaseURL: URL(string: "http://x.local")!)
        #expect(throws: (any Error).self) { _ = try AppContainer(config: cfg) }
    }

    // Task 5 — 接线集成验证：组合根已注入 TrainingResetPort，resetAllProgress 不抛「需注入端口」。
    @Test("AppContainer 接线：settings.resetAllProgress 已注入端口（不抛 internalError）")
    func settingsStore_resetAllProgress_wired() async throws {
        let dir = Self.tmpDir()
        let cfg = AppConfig(dbPath: dir.appendingPathComponent("app.sqlite"),
                            cacheRootDir: dir.appendingPathComponent("cache"),
                            backendBaseURL: URL(string: "http://debug.local")!)
        let c = try AppContainer(config: cfg)
        let rec = TrainingRecord(
            id: nil, trainingSetFilename: "t.sqlite", createdAt: 1_735_689_600,
            stockCode: "000001", stockName: "测试", startYear: 2020, startMonth: 3,
            totalCapital: 100_000, profit: 5_000, returnRate: 0.05, maxDrawdown: 0.1,
            buyCount: 1, sellCount: 1,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: false),
            finalTick: 40)
        _ = try c.db.insertRecord(rec, ops: [], drawings: [])
        try await c.settings.resetAllProgress()   // 未接端口会抛 internalError「需注入端口」
        #expect(try c.db.statistics().totalCount == 1)   // RFC-A：reset 保留历史记录
        #expect(c.settings.settings.totalCapital == AppSettings.defaultTotalCapital)
    }

    @Test("AppContainer 接线：updateInitialCapitalAndReset 持久化自定义初始资金并重置资金且保留记录")
    func settingsStore_updateInitialCapitalAndReset_preservesHistory() async throws {
        let dir = Self.tmpDir()
        let cfg = AppConfig(dbPath: dir.appendingPathComponent("app.sqlite"),
                            cacheRootDir: dir.appendingPathComponent("cache"),
                            backendBaseURL: URL(string: "http://debug.local")!)
        let c = try AppContainer(config: cfg)
        let rec = TrainingRecord(
            id: nil, trainingSetFilename: "t.sqlite", createdAt: 1_735_689_600,
            stockCode: "000001", stockName: "测试", startYear: 2020, startMonth: 3,
            totalCapital: 100_000, profit: 5_000, returnRate: 0.05, maxDrawdown: 0.1,
            buyCount: 1, sellCount: 1,
            feeSnapshot: FeeSnapshot(commissionRate: 0.0001, minCommissionEnabled: false),
            finalTick: 40)
        _ = try c.db.insertRecord(rec, ops: [], drawings: [])

        try await c.settings.updateInitialCapitalAndReset(to: 2_500_000)
        #expect(c.settings.settings.initialCapital == 2_500_000)
        #expect(c.settings.settings.totalCapital == 2_500_000)
        let persisted = try c.db.loadSettings()
        #expect(persisted.initialCapital == 2_500_000)
        #expect(persisted.totalCapital == 2_500_000)
        #expect(try c.db.statistics().totalCount == 1)
    }

    @Test("settings.update 更新 backendBaseURL 后，现有 AppContainer.api 下一次请求立即切换且无需重启")
    func settings_updateBackendBaseURL_immediatelyAffectsNextAPIRequest() async throws {
        let dir = Self.tmpDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let body = try ContractFixtures.data("lease_response_empty")
        let fake = FakeHTTPTransport(stub: .init(body: body, statusCode: 200))
        let fallbackCfg = AppConfig(
            dbPath: dir.appendingPathComponent("app.sqlite"),
            cacheRootDir: dir.appendingPathComponent("cache"),
            backendBaseURL: try #require(URL(string: "http://kline-trainer.local"))
        )
        let container = try AppContainer(config: fallbackCfg, transport: fake)

        let checker = try #require(container.api as? any BackendHealthChecking)
        #expect(checker.defaultBackendEndpoint.source == .fallback)

        _ = try await container.api.reserveTrainingSets(count: 1)
        #expect(fake.capturedRequests.count == 1)
        #expect(fake.capturedRequests[0].url?.host() == "kline-trainer.local")

        try await container.settings.update { $0.backendBaseURL = "https://fnos.tail9dc815.ts.net/" }
        _ = try await container.api.reserveTrainingSets(count: 1)
        #expect(fake.capturedRequests.count == 2)
        #expect(
            fake.capturedRequests[1].url?.absoluteString
                == "https://fnos.tail9dc815.ts.net/training-sets/meta?count=1"
        )

        try await container.settings.update { $0.backendBaseURL = nil }
        _ = try await container.api.reserveTrainingSets(count: 1)
        #expect(fake.capturedRequests.count == 3)
        #expect(fake.capturedRequests[2].url?.host() == "kline-trainer.local")

        let envDir = Self.tmpDir()
        defer { try? FileManager.default.removeItem(at: envDir) }
        let envCfg = AppConfig(
            dbPath: envDir.appendingPathComponent("app.sqlite"),
            cacheRootDir: envDir.appendingPathComponent("cache"),
            backendBaseURL: try #require(URL(string: "https://debug.tailnet.ts.net"))
        )
        let envContainer = try AppContainer(config: envCfg, transport: fake)
        let envChecker = try #require(envContainer.api as? any BackendHealthChecking)
        #expect(envChecker.defaultBackendEndpoint.source == .debugEnvironment)
    }
}
