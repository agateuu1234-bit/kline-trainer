// ios/Contracts/Sources/KlineTrainerContracts/UI/SettlementView+AdaptiveLayout.swift

import SwiftUI

extension SettlementView {
    @ViewBuilder
    func adaptiveSections(layoutMode: SettlementLayoutMode, theme t: SettlementTheme) -> some View {
        switch layoutMode {
        case .twoColumn(let spacing):
            HStack(alignment: .top, spacing: spacing) {
                heroCard(theme: t)
                    .frame(maxWidth: .infinity)
                VStack(alignment: .leading, spacing: 12) {
                    kpiGrid(theme: t)
                    executionBasisSection(theme: t)
                }
                .frame(maxWidth: .infinity)
            }
        case .centeredSingleColumn(let maxWidth):
            VStack(alignment: .leading, spacing: 12) {
                heroCard(theme: t)
                kpiGrid(theme: t)
                executionBasisSection(theme: t)
            }
            .frame(maxWidth: maxWidth)
            .frame(maxWidth: .infinity)
        case .compactSingleColumn:
            heroCard(theme: t)
            kpiGrid(theme: t)
            executionBasisSection(theme: t)
        }
    }
}
