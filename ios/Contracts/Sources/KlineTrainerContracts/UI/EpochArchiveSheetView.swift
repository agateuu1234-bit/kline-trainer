// ios/Contracts/Sources/KlineTrainerContracts/UI/EpochArchiveSheetView.swift
// Spec: docs/superpowers/specs/2026-12-05-training-epoch-archive-design.md §5.2.5

import SwiftUI

struct EpochArchiveSheetView: View {
    let presentation: AnalyticsEpochPresentation
    let actions: AnalyticsEpochActions
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @State private var editingRow: EpochSummaryRow?
    @State private var deleteCandidate: EpochSummaryRow?

    private var summaries: [EpochSummaryRow] {
        EpochArchiveContent.buildSummaries(
            epochs: presentation.epochs,
            records: presentation.allRecords
        )
    }

    private var activeSummary: EpochSummaryRow? {
        summaries.first(where: { $0.isActive })
    }

    private var archivedSummaries: [EpochSummaryRow] {
        summaries.filter { !$0.isActive }
    }

    private var careerSummary: AnalyticsContent {
        AnalyticsContent.build(
            records: presentation.allRecords,
            opsByRecordId: [:],
            range: .all,
            reviewMarkers: presentation.reviewMarkers,
            options: AnalyticsBuildOptions(equityMode: .normalizedNAV)
        )
    }

    var body: some View {
        NavigationStack {
            List {
                if let err = presentation.actionErrorMessage, !err.isEmpty {
                    Section {
                        errorRow(err)
                    }
                }
                careerSection
                if let active = activeSummary {
                    Section("当前活跃期") {
                        epochRowCard(active)
                    }
                }
                archivedSection
            }
            #if canImport(UIKit)
            .listStyle(.insetGrouped)
            #endif
            .navigationTitle("轮次与战绩存档")
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(item: $editingRow) { row in
                EpochMetadataEditorSheet(
                    row: row,
                    isMutating: presentation.isMutating,
                    onSave: { customName, note in
                        try await actions.onUpdateMetadata(row.id, customName, note)
                    }
                )
            }
            .alert(
                "确认删除整期存档？",
                isPresented: Binding(
                    get: { deleteCandidate != nil },
                    set: { if !$0 { deleteCandidate = nil } }
                ),
                presenting: deleteCandidate
            ) { candidate in
                Button("取消", role: .cancel) { deleteCandidate = nil }
                Button("永久删除", role: .destructive) {
                    let targetId = candidate.id
                    deleteCandidate = nil
                    Task { await actions.onDeleteArchivedEpoch(targetId) }
                }
            } message: { candidate in
                Text("将永久删除「\(candidate.titleText)」的全部对局、成交记录与复盘画线且不可恢复。")
            }
        }
    }

    private var careerSection: some View {
        Section("全生涯视角") {
            let nav = careerSummary.overview
            let isSelected = presentation.selectedScope == .career
            Button {
                Task {
                    await actions.onSelectScope(.career)
                    dismiss()
                }
            } label: {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text("全生涯复利净值")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                            if isSelected {
                                selectedPill
                            }
                        }
                        Text("跨越全部 \(presentation.epochs.count) 个轮次 · 基准 1.00")
                            .font(.system(size: 11.5))
                            .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
                    }
                    Spacer(minLength: 8)
                    VStack(alignment: .trailing, spacing: 2) {
                        Text("净值 \(nav.heroPrimaryText)")
                            .font(.system(size: 13.5, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(
                                HomeSurfaceTheme.profitSemanticColor(for: nav.totalProfitSign, colorScheme: colorScheme)
                            )
                        Text(nav.cumReturnRateText)
                            .font(.system(size: 11, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(
                                HomeSurfaceTheme.profitSemanticColor(for: nav.cumReturnSign, colorScheme: colorScheme)
                            )
                    }
                }
                .padding(.vertical, 3)
            }
            .buttonStyle(.plain)
            .disabled(presentation.isMutating)
        }
    }

    private var archivedSection: some View {
        Section("已封存历史存档") {
            if archivedSummaries.isEmpty {
                Text("暂无已封存的历史存档。在设置中重置资金后，已完成对局将封存到这里。")
                    .font(.system(size: 12))
                    .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
            } else {
                ForEach(archivedSummaries) { row in
                    epochRowCard(row)
                }
            }
        }
    }

    private func epochRowCard(_ row: EpochSummaryRow) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            epochRowHeader(row)
            if let note = row.note, !note.isEmpty {
                Text(note)
                    .font(.system(size: 11.5))
                    .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
                    .lineLimit(2)
            }
            epochRowActions(row)
        }
        .padding(.vertical, 4)
    }

    private func epochRowHeader(_ row: EpochSummaryRow) -> some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(row.titleText)
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                    if isScopeSelected(row) {
                        selectedPill
                    }
                }
                Text("\(row.subtitleText) · \(row.sessionCountText)")
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
                Text("期初 \(row.initialCapitalText)")
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
            }
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 2) {
                Text(row.netProfitText)
                    .font(.system(size: 13.5, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(
                        HomeSurfaceTheme.profitSemanticColor(for: row.profitSign, colorScheme: colorScheme)
                    )
                Text(row.returnRateText)
                    .font(.system(size: 11, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(
                        HomeSurfaceTheme.profitSemanticColor(for: row.profitSign, colorScheme: colorScheme)
                    )
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(
                        HomeSurfaceTheme.profitPillBackground(for: row.profitSign, colorScheme: colorScheme),
                        in: Capsule()
                    )
            }
        }
    }

    private func epochRowActions(_ row: EpochSummaryRow) -> some View {
        HStack(spacing: 10) {
            Button("查看战绩") {
                let targetScope: AnalyticsScope = row.isActive ? .activeEpoch : .epoch(row.id)
                Task {
                    await actions.onSelectScope(targetScope)
                    dismiss()
                }
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(HomeSurfaceTheme.accentColor(for: colorScheme))
            .buttonStyle(.plain)
            .disabled(presentation.isMutating)

            Button("编辑名称与备注") {
                editingRow = row
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
            .buttonStyle(.plain)
            .disabled(presentation.isMutating)

            Spacer()

            if row.canDelete {
                Button("删除整期存档", role: .destructive) {
                    deleteCandidate = row
                }
                .font(.system(size: 12, weight: .semibold))
                .buttonStyle(.plain)
                .disabled(presentation.isMutating)
            }
        }
        .padding(.top, 2)
    }

    private func isScopeSelected(_ row: EpochSummaryRow) -> Bool {
        switch presentation.selectedScope {
        case .activeEpoch: return row.isActive
        case .epoch(let id): return row.id == id
        case .career: return false
        }
    }

    private var selectedPill: some View {
        Text("当前视角")
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(HomeSurfaceTheme.accentColor(for: colorScheme))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(HomeSurfaceTheme.accentSoftBackground(for: colorScheme), in: Capsule())
    }

    private func errorRow(_ message: String) -> some View {
        HStack(spacing: 8) {
            Text(message)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(HomeSurfaceTheme.profitColor(for: colorScheme))
            Spacer()
            Button("清除") {
                actions.onClearEpochError()
            }
            .font(.system(size: 11.5, weight: .semibold))
        }
    }
}

private struct EpochMetadataEditorSheet: View {
    let row: EpochSummaryRow
    let isMutating: Bool
    let onSave: @MainActor (String?, String?) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @State private var nameInput: String
    @State private var noteInput: String
    @State private var isSaving = false
    @State private var saveErrorMessage: String?

    init(
        row: EpochSummaryRow,
        isMutating: Bool,
        onSave: @escaping @MainActor (String?, String?) async throws -> Void
    ) {
        self.row = row
        self.isMutating = isMutating
        self.onSave = onSave
        let defaultName = "第 \(row.epochNumber) 期"
        let prefillName = row.titleText == defaultName ? "" : row.titleText
        self._nameInput = State(initialValue: prefillName)
        self._noteInput = State(initialValue: row.note ?? "")
    }

    private var nameExceedsLimit: Bool {
        nameInput.trimmingCharacters(in: .whitespacesAndNewlines).count > TrainingEpochMetadataLimits.maxCustomNameLength
    }

    private var noteExceedsLimit: Bool {
        noteInput.trimmingCharacters(in: .whitespacesAndNewlines).count > TrainingEpochMetadataLimits.maxNoteLength
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("留空显示「第 \(row.epochNumber) 期」", text: $nameInput)
                    HStack {
                        Spacer()
                        Text("\(nameInput.count)/\(TrainingEpochMetadataLimits.maxCustomNameLength)")
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(
                                nameExceedsLimit
                                    ? HomeSurfaceTheme.profitColor(for: colorScheme)
                                    : HomeSurfaceTheme.secondaryText(for: colorScheme)
                            )
                    }
                } header: {
                    Text("轮次名称")
                }

                Section {
                    TextField("记录本轮复盘体会或交易策略（可选）", text: $noteInput, axis: .vertical)
                        .lineLimit(3...6)
                    HStack {
                        Spacer()
                        Text("\(noteInput.count)/\(TrainingEpochMetadataLimits.maxNoteLength)")
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(
                                noteExceedsLimit
                                    ? HomeSurfaceTheme.profitColor(for: colorScheme)
                                    : HomeSurfaceTheme.secondaryText(for: colorScheme)
                            )
                    }
                } header: {
                    Text("阶段复盘备注")
                }

                if let err = saveErrorMessage {
                    Section {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(HomeSurfaceTheme.profitColor(for: colorScheme))
                    }
                }
            }
            .navigationTitle("编辑期次信息")
            #if canImport(UIKit)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        submit()
                    }
                    .disabled(isSaving || isMutating || nameExceedsLimit || noteExceedsLimit)
                }
            }
        }
    }

    private func submit() {
        isSaving = true
        saveErrorMessage = nil
        Task {
            defer { isSaving = false }
            do {
                try await onSave(nameInput, noteInput)
                dismiss()
            } catch {
                saveErrorMessage = (error as? AppError)?.userMessage ?? "保存期次信息失败"
            }
        }
    }
}
