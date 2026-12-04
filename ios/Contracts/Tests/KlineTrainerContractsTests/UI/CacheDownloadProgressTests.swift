import Foundation
import Testing
@testable import KlineTrainerContracts

@Suite("CacheDownloadProgressState")
struct CacheDownloadProgressTests {

    private func sampleFile(_ id: Int) -> TrainingSetFile {
        TrainingSetFile(
            id: id,
            filename: "set_\(id).sqlite",
            localURL: URL(fileURLWithPath: "/tmp/set_\(id).sqlite"),
            schemaVersion: 2,
            lastAccessedAt: 100,
            downloadedAt: 100
        )
    }

    @Test("begin 与 applyProgress：实时百分比与计数更新")
    func beginAndApplyProgress() {
        var state = CacheDownloadProgressState()
        #expect(state.progressFraction == 0)
        #expect(state.percentText == "0%")

        state.begin(totalCount: 4, firstLabel: "set_1.sqlite")
        #expect(state.isRunning == true)
        #expect(state.isCancelling == false)
        #expect(state.totalCount == 4)
        #expect(state.currentItemLabel == "set_1.sqlite")
        #expect(state.percentText == "0%")

        state.applyProgress(DownloadBatchProgressUpdate(
            completedCount: 1,
            totalCount: 4,
            currentItemLabel: "set_1.sqlite",
            latestOutcome: .confirmed(sampleFile(1))
        ))
        #expect(state.confirmedCount == 1)
        #expect(state.completedCount == 1)
        #expect(abs(state.progressFraction - 0.25) < 1e-9)
        #expect(state.percentText == "25%")

        state.applyProgress(DownloadBatchProgressUpdate(
            completedCount: 1,
            totalCount: 4,
            currentItemLabel: "set_2.sqlite",
            latestOutcome: nil
        ))
        #expect(state.currentItemLabel == "set_2.sqlite")
        #expect(state.confirmedCount == 1)
    }

    @Test("取消下载：保留已确认与待确认项，不计入失败")
    func cancellationPreservesSavedItems() {
        var state = CacheDownloadProgressState()
        state.begin(totalCount: 3, firstLabel: "set_1.sqlite")
        state.markCancelling()
        #expect(state.isCancelling == true)

        state.finish(
            outcomes: [.confirmed(sampleFile(1)), .cancelled, .cancelled],
            wasCancelled: true
        )
        #expect(state.isRunning == false)
        #expect(state.isCancelling == false)
        #expect(state.confirmedCount == 1)
        #expect(state.pendingCount == 0)
        #expect(state.failedCount == 0)
        #expect(state.cancelledCount == 2)
        #expect(state.summaryText == "已取消下载（已保存 1 组）")
        #expect(state.toastMessage == "已取消剩余下载任务")

        state.begin(totalCount: 3, firstLabel: "set_1.sqlite")
        state.finish(
            outcomes: [
                .confirmed(sampleFile(1)),
                .pendingConfirmation(sampleFile(2), .network(.timeout)),
                .cancelled
            ],
            wasCancelled: true
        )
        #expect(state.summaryText == "已取消下载（已保存 2 组，待确认 1 组）")
        #expect(state.toastMessage == "已取消剩余下载任务")
    }

    @Test("pendingConfirmation 不计入失败，诚实区分三态")
    func pendingConfirmationNotCountedAsFailure() {
        var state = CacheDownloadProgressState()
        state.begin(totalCount: 2, firstLabel: "set_1.sqlite")
        state.finish(
            outcomes: [
                .confirmed(sampleFile(1)),
                .pendingConfirmation(sampleFile(2), .network(.timeout))
            ],
            wasCancelled: false
        )
        #expect(state.confirmedCount == 1)
        #expect(state.pendingCount == 1)
        #expect(state.failedCount == 0)
        #expect(state.failureReasons.isEmpty)
        #expect(state.summaryText == "完成：成功 1 · 待确认 1 · 失败 0")
        #expect(state.toastMessage?.contains("待确认") == true)
        #expect(state.toastMessage?.contains("失败") == false)
    }

    @Test("相同/不同失败原因去重并截断最多 3 条")
    func deduplicateAndCapFailureReasons() {
        var state = CacheDownloadProgressState()
        state.begin(totalCount: 4, firstLabel: "set_1.sqlite")
        state.finish(
            outcomes: [
                .failed(.trainingSet(.crcFailed)),
                .failed(.trainingSet(.crcFailed)),
                .failed(.trainingSet(.crcFailed)),
                .failed(.trainingSet(.crcFailed))
            ],
            wasCancelled: false
        )
        #expect(state.failedCount == 4)
        #expect(state.failureReasons == [AppError.trainingSet(.crcFailed).userMessage])
        #expect(state.toastMessage == "4 组失败：\(AppError.trainingSet(.crcFailed).userMessage)")

        state.begin(totalCount: 5, firstLabel: "set_1.sqlite")
        state.finish(
            outcomes: [
                .failed(.trainingSet(.crcFailed)),
                .failed(.trainingSet(.unzipFailed)),
                .failed(.network(.offline)),
                .failed(.persistence(.diskFull)),
                .failed(.trainingSet(.crcFailed))
            ],
            wasCancelled: false
        )
        #expect(state.failedCount == 5)
        #expect(state.failureReasons == [
            AppError.trainingSet(.crcFailed).userMessage,
            AppError.trainingSet(.unzipFailed).userMessage,
            AppError.network(.offline).userMessage
        ])
        #expect(state.toastMessage?.contains("等") == true)
        #expect(state.toastMessage?.contains(AppError.persistence(.diskFull).userMessage) == false)
    }

    @Test("全成功与错误设置状态")
    func allConfirmedAndErrorStates() {
        var state = CacheDownloadProgressState()
        state.begin(totalCount: 2, firstLabel: "set_1.sqlite")
        state.finish(outcomes: [.confirmed(sampleFile(1)), .confirmed(sampleFile(2))], wasCancelled: false)
        #expect(state.summaryText == "完成：成功 2 · 待确认 0 · 失败 0")
        #expect(state.toastMessage == "离线缓存下载完成（+2 组）")

        state.setValidationError("请输入 1~20 的整数")
        #expect(state.isRunning == false)
        #expect(state.summaryText == "请输入 1~20 的整数")
        #expect(state.toastMessage == "请输入 1~20 的整数")

        state.setRequestError("无网络连接")
        #expect(state.isRunning == false)
        #expect(state.summaryText == "无网络连接")
        #expect(state.toastMessage == "无网络连接")
    }
}
