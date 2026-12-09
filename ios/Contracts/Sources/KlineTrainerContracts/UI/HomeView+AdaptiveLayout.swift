// ios/Contracts/Sources/KlineTrainerContracts/UI/HomeView+AdaptiveLayout.swift

import SwiftUI

extension HomeView {
    @ViewBuilder
    func adaptiveSections(layoutMode: HomeLayoutMode) -> some View {
        switch layoutMode {
        case .twoColumn(let leftColumnWidth, let spacing):
            HStack(alignment: .top, spacing: spacing) {
                VStack(alignment: .leading, spacing: 14) {
                    assetCardView
                    primaryCTASection
                }
                .frame(width: leftColumnWidth)

                historySectionView
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
        case .centeredSingleColumn(let maxWidth):
            VStack(alignment: .leading, spacing: 14) {
                assetCardView
                primaryCTASection
                historySectionView
            }
            .frame(maxWidth: maxWidth)
            .frame(maxWidth: .infinity)
        case .compactSingleColumn:
            assetCardView
            primaryCTASection
            historySectionView
        }
    }
}
