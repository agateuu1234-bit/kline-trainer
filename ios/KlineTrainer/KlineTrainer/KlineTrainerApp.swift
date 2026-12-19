import SwiftUI
import KlineTrainerContracts
import KlineTrainerPersistence
#if canImport(UIKit) && !targetEnvironment(macCatalyst)
import UIKit

final class KlineTrainerAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        AppOrientationController.shared.supportedInterfaceOrientations
    }
}
#endif

@main
struct KlineTrainerApp: App {
    #if canImport(UIKit) && !targetEnvironment(macCatalyst)
    @UIApplicationDelegateAdaptor(KlineTrainerAppDelegate.self) private var appDelegate
    #endif
    @State private var container: AppContainer?
    @State private var initError: Error?

    @MainActor
    init() {
        do {
            let fm = FileManager.default
            let support = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            let caches = try fm.url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            // 生产（Release）仍然是这个硬编码占位地址 —— PR11-R1 依旧 OPEN，
            // Release 配置通道（Info.plist / xcconfig）不在本次范围内。
            let fallbackBackendBaseURL = URL(string: "http://kline-trainer.local")!
            // debug-only 通道：仅 Debug 构建读 KLINE_BACKEND_BASE_URL，用于真机连 NAS 验收。
            // 判定逻辑在 KlineTrainerPersistence 里的纯函数（本文件在 app target，测不到）。
            #if DEBUG
            let backendBaseURL = AppConfig.resolveBackendBaseURL(
                environment: ProcessInfo.processInfo.environment,
                fallback: fallbackBackendBaseURL)
            #else
            let backendBaseURL = fallbackBackendBaseURL
            #endif
            let cfg = AppConfig(dbPath: support.appendingPathComponent("app.sqlite"),
                                cacheRootDir: caches.appendingPathComponent("training-sets"),
                                backendBaseURL: backendBaseURL)
            // 运行时 opt-in（默认关）：仅 env KLINE_SEED_FIXTURE=1 时 seed fixture，使运行时验收矩阵可在真
            // composition root 跑。seed 在 AppContainer.init 内（SettingsStore 构造前，settings 不 stale）+
            // 全空 guard（不破坏真实数据）。Release 二进制无 seed 代码（AppContainer 内 seed 块 #if DEBUG）。
            #if DEBUG
            let env = ProcessInfo.processInfo.environment
            let seedFixtures = env["KLINE_SEED_FIXTURE"] == "1"
            let ledgerScenario = seedFixtures
                ? env["KLINE_LEDGER_SCENARIO"].flatMap(DebugFixtureData.LedgerScenario.init(rawValue:))
                : nil
            let container = try AppContainer(
                config: cfg,
                debugSeedFixtures: seedFixtures,
                debugLedgerScenario: ledgerScenario
            )
            #else
            let container = try AppContainer(config: cfg, debugSeedFixtures: false)
            #endif
            _container = State(initialValue: container)
        } catch {
            _initError = State(initialValue: error)
        }
    }

    var body: some Scene {
        WindowGroup {
            if let c = container {
                AppRootView(router: c.router, settings: c.settings, api: c.api, cache: c.cache, acceptance: c.acceptance)
            } else {
                AppLaunchErrorView(message: (initError as? AppError)?.userMessage ?? "应用数据初始化失败")
            }
        }
    }
}
