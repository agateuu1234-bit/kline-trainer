import Foundation

/// 看盘指标配置双向同步核：同步更新训练内存引擎并异步持久化至 SettingsStore。
@MainActor
public enum ChartIndicatorSync {

    @discardableResult
    public static func apply(
        _ config: ChartIndicatorConfig,
        settingsStore: SettingsStore,
        engine: TrainingEngine? = nil
    ) async -> String? {
        let normalized = config.normalized()
        // 先同步写入当前训练引擎，保证看盘立即重绘，不阻塞在磁盘写队列后。
        engine?.chartIndicatorConfig = normalized

        do {
            try await settingsStore.update { settings in
                settings.chartIndicatorConfig = normalized
            }
            return nil
        } catch {
            let reason = (error as? AppError)?.userMessage ?? "请检查本地设置状态"
            if engine != nil {
                return "已临时生效（未持久化）：\(reason)"
            }
            return "保存失败：\(reason)"
        }
    }

    @discardableResult
    public static func resetToDefault(
        settingsStore: SettingsStore,
        engine: TrainingEngine? = nil
    ) async -> String? {
        await apply(.default, settingsStore: settingsStore, engine: engine)
    }
}
