import Foundation
#if canImport(Observation)
import Observation
#endif

/// 看盘指标跨页面统一保存协调态（按 SettingsStore 隔离，保证概览页与参数管理页切换不丢改）。
@MainActor
@Observable
final class ChartIndicatorSaveState {
    private(set) var pendingDraft: ChartIndicatorConfig?
    private(set) var lastFailureToken: UInt64 = 0
    private(set) var lastFailureGeneration: UInt64 = 0
    private(set) var lastFailureMessage: String?

    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var tailTask: Task<Void, Never>?
    @ObservationIgnored private var lastConsumedFailureToken: UInt64 = 0

    var hasPendingSave: Bool {
        pendingDraft != nil
    }

    func isCurrentGeneration(_ gen: UInt64) -> Bool {
        generation == gen
    }

    func effectiveConfig(settingsStore: SettingsStore, engine: TrainingEngine?) -> ChartIndicatorConfig {
        if let pendingDraft {
            return pendingDraft
        }
        return (engine?.chartIndicatorConfig ?? settingsStore.settings.chartIndicatorConfig).normalized()
    }

    func consumePendingFailureIfCurrent() -> String? {
        guard lastConsumedFailureToken != lastFailureToken,
              isCurrentGeneration(lastFailureGeneration),
              let message = lastFailureMessage else {
            return nil
        }
        lastConsumedFailureToken = lastFailureToken
        return message
    }

    @discardableResult
    func stageDraft(_ config: ChartIndicatorConfig, engine: TrainingEngine?) -> UInt64 {
        let normalized = config.normalized()
        engine?.chartIndicatorConfig = normalized
        generation &+= 1
        pendingDraft = normalized
        return generation
    }

    @discardableResult
    func flushStagedDraftIfCurrent(
        _ config: ChartIndicatorConfig,
        stagedGeneration: UInt64,
        settingsStore: SettingsStore,
        engine: TrainingEngine?
    ) -> Task<ChartIndicatorSync.SaveResult, Never>? {
        guard isCurrentGeneration(stagedGeneration) else {
            return nil
        }
        return enqueue(config, settingsStore: settingsStore, engine: engine)
    }

    @discardableResult
    func enqueue(
        _ config: ChartIndicatorConfig,
        settingsStore: SettingsStore,
        engine: TrainingEngine?
    ) -> Task<ChartIndicatorSync.SaveResult, Never> {
        let normalized = config.normalized()
        // 先同步写入当前训练引擎，保证看盘立即重绘，不阻塞在磁盘写队列后。
        engine?.chartIndicatorConfig = normalized

        generation &+= 1
        let gen = generation
        pendingDraft = normalized

        let previousTask = tailTask
        let task = Task<ChartIndicatorSync.SaveResult, Never> { @MainActor [weak self] in
            await previousTask?.value
            guard let self, self.generation == gen else {
                return ChartIndicatorSync.SaveResult(errorMessage: nil, isLatest: false, generation: gen)
            }

            let errorMessage: String?
            do {
                try await settingsStore.update { settings in
                    settings.chartIndicatorConfig = normalized
                }
                errorMessage = nil
            } catch {
                let reason = (error as? AppError)?.userMessage ?? "请检查本地设置状态"
                if engine != nil {
                    errorMessage = "已临时生效（未持久化）：\(reason)"
                } else {
                    errorMessage = "保存失败：\(reason)"
                }
            }

            guard self.generation == gen else {
                return ChartIndicatorSync.SaveResult(errorMessage: nil, isLatest: false, generation: gen)
            }

            self.pendingDraft = nil
            self.tailTask = nil
            if let errorMessage {
                self.lastFailureGeneration = gen
                self.lastFailureMessage = errorMessage
                self.lastFailureToken &+= 1
            }
            return ChartIndicatorSync.SaveResult(errorMessage: errorMessage, isLatest: true, generation: gen)
        }
        tailTask = Task { _ = await task.value }
        return task
    }
}

/// 看盘指标配置双向同步核：同步更新训练内存引擎并串行持久化至 SettingsStore。
@MainActor
public enum ChartIndicatorSync {

    struct SaveResult: Sendable {
        let errorMessage: String?
        let isLatest: Bool
        let generation: UInt64
    }

    private static let states = NSMapTable<SettingsStore, ChartIndicatorSaveState>.weakToStrongObjects()

    static func state(for settingsStore: SettingsStore) -> ChartIndicatorSaveState {
        if let existing = states.object(forKey: settingsStore) {
            return existing
        }
        let created = ChartIndicatorSaveState()
        states.setObject(created, forKey: settingsStore)
        return created
    }

    public static func effectiveConfig(
        settingsStore: SettingsStore,
        engine: TrainingEngine? = nil
    ) -> ChartIndicatorConfig {
        state(for: settingsStore).effectiveConfig(settingsStore: settingsStore, engine: engine)
    }

    @discardableResult
    public static func apply(
        _ config: ChartIndicatorConfig,
        settingsStore: SettingsStore,
        engine: TrainingEngine? = nil
    ) async -> String? {
        await state(for: settingsStore)
            .enqueue(config, settingsStore: settingsStore, engine: engine)
            .value
            .errorMessage
    }

    @discardableResult
    public static func resetToDefault(
        settingsStore: SettingsStore,
        engine: TrainingEngine? = nil
    ) async -> String? {
        await apply(.default, settingsStore: settingsStore, engine: engine)
    }
}
