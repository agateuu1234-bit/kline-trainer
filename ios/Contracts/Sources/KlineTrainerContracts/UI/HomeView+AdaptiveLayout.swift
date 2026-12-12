// ios/Contracts/Sources/KlineTrainerContracts/UI/HomeView+AdaptiveLayout.swift

import SwiftUI

extension HomeView {
    @ViewBuilder
    func adaptiveSections(layoutMode: HomeLayoutMode) -> some View {
        switch layoutMode {
        case .centeredSingleColumn:
            assetCardView
            primaryCTASection
            historySectionView
        case .compactSingleColumn:
            assetCardView
            primaryCTASection
            historySectionView
        }
    }
}
