// Kline Trainer Swift Contracts — Preview/Test Fixture: P3b TrainingSetReader fake
// Spec: kline_trainer_modules_v1.4.md §11.3 line 2200 (PreviewTrainingSetDBFactory + PreviewTrainingSetReader)
//       protocol 体 §P3b line 1840-1856
// R2 修订（codex round-2 high-1）：mirror DefaultTrainingSetReader 的 isClosed + ensureOpen
//       (KlineTrainerPersistence/DefaultTrainingSetReader.swift line 15-16, 184-191)
// R3 修订（codex round-3 high-1）：mirror DefaultTrainingSetReader.loadAllCandles 全套数据校验
//       (KlineTrainerPersistence/DefaultTrainingSetReader.swift line 84-173)
//       维护契约：production validateCandles 改了 → 这里同步改。
// persistence-scope RFC：mirror 校验 1（.m3 datetime 严格递增）+ 校验 2（聚合 open 落窗口）
// fake 不持有 DatabaseQueue，但必须镜像 close-then-read = throw + data invariants 才能让
// consumer 的 "reader 返回 = 已校验" 假设在测试和生产都成立。

#if DEBUG

import Foundation

public final class PreviewTrainingSetReader: TrainingSetReader, @unchecked Sendable {
    private let meta: TrainingSetMeta
    private let candles: [Period: [KLineCandle]]
    private var isClosed: Bool = false
    private let lock = NSLock()

    // R5 修订（codex round-5 med-2）：mirror production DefaultTrainingSetReader.init 是 internal。
    // 唯一公开构造路径 = PreviewTrainingSetDBFactory.openAndVerify（已含 validateMeta）。
    // 单测可通过 @testable import KlineTrainerContracts 拿 internal 访问。
    init(meta: TrainingSetMeta, candles: [Period: [KLineCandle]]) {
        self.meta = meta
        self.candles = candles
    }

    public func loadMeta() throws -> TrainingSetMeta {
        try ensureOpen()
        return meta
    }

    public func loadAllCandles() throws -> [Period: [KLineCandle]] {
        try ensureOpen()
        try Self.validateCandles(candles)
        return candles
    }

    public func close() {
        lock.lock(); defer { lock.unlock() }
        isClosed = true
    }

    private func ensureOpen() throws {
        lock.lock(); defer { lock.unlock() }
        if isClosed {
            throw AppError.internalError(
                module: "PR5a-PreviewTrainingSetReader",
                detail: "reader closed")
        }
    }

    /// 镜像 DefaultTrainingSetReader.loadAllCandles 的全部 Slice 2 校验规则（TrainingSetPeriodSemantics.validateAllCandles）。
    /// 任一不变量违反 → AppError.persistence(.dbCorrupted)
    private static func validateCandles(_ data: [Period: [KLineCandle]]) throws {
        try TrainingSetPeriodSemantics.validateAllCandles(data)
    }
}

#endif
