// ios/Contracts/Sources/KlineTrainerContracts/UI/HomeView+CorruptDiagnostics.swift
// Task 5b: Corrupt pending diagnostic card & history filter/empty-state helpers extracted from HomeView.swift.

import SwiftUI

extension HomeView {
    func corruptSlotDiagnosticCard(
        title: String,
        reason: String,
        casToken: PendingSlotCASToken,
        buttonTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        let casPrefix = String(casToken.sha256.prefix(10))
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(HomeSurfaceTheme.profitColor(for: colorScheme))
                Text(title)
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(HomeSurfaceTheme.primaryText(for: colorScheme))
                Spacer(minLength: 8)
                Text("CAS \(casPrefix)")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
            }
            Text(reason)
                .font(.system(size: 12.5))
                .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
                .fixedSize(horizontal: false, vertical: true)
            Button(action: action) {
                Text(buttonTitle)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(HomeSurfaceTheme.profitColor(for: colorScheme), in: RoundedRectangle(cornerRadius: 10))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(14)
        .background(
            HomeSurfaceTheme.profitSoftBackground(for: colorScheme),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(HomeSurfaceTheme.profitColor(for: colorScheme).opacity(0.32), lineWidth: 1)
        )
    }
}

extension HomeHistorySection {
    var filterStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(HomeHistoryFilter.allCases, id: \.self) { filter in
                    let isSelected = selectedFilter == filter
                    Button {
                        selectedFilter = filter
                    } label: {
                        Text(filter.label)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(
                                isSelected
                                    ? HomeSurfaceTheme.cardBackground(for: colorScheme)
                                    : HomeSurfaceTheme.secondaryText(for: colorScheme)
                            )
                            .padding(.horizontal, 11)
                            .padding(.vertical, 5)
                            .background(
                                isSelected
                                    ? HomeSurfaceTheme.primaryText(for: colorScheme)
                                    : HomeSurfaceTheme.cardBackground(for: colorScheme),
                                in: Capsule()
                            )
                            .overlay(
                                Capsule().stroke(
                                    isSelected
                                        ? HomeSurfaceTheme.primaryText(for: colorScheme)
                                        : HomeSurfaceTheme.hairline(for: colorScheme),
                                    lineWidth: 1
                                )
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 1)
        }
    }

    func emptyHistoryCard(message: String) -> some View {
        Text(message)
            .font(.system(size: 13))
            .foregroundStyle(HomeSurfaceTheme.secondaryText(for: colorScheme))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 36)
            .padding(.horizontal, 16)
            .background(
                HomeSurfaceTheme.cardBackground(for: colorScheme),
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(HomeSurfaceTheme.hairline(for: colorScheme), lineWidth: 1)
            )
    }
}
