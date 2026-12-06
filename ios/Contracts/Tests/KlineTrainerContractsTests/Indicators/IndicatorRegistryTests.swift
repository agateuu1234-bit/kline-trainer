import Foundation
import Testing
@testable import KlineTrainerContracts

@Suite("IndicatorRegistry 声明式注册表与源守卫门禁")
struct IndicatorRegistryTests {

    @Test("13 个主图指标与 MainIndicatorType 一一对应，22 个副图指标与 SubChartIndicatorType 一一对应且 ID 唯一")
    func registryDescriptorsAreCompleteAndValid() {
        #expect(MainIndicatorType.allCases.count == 13)
        #expect(IndicatorRegistry.mainDescriptors.count == 13)

        let expectedSubTypes = SubChartIndicatorType.allCases.filter { $0 != .none }
        #expect(expectedSubTypes.count == 22)
        #expect(IndicatorRegistry.subChartDescriptors.count == 22)
        #expect(IndicatorRegistry.allDescriptors.count == 35)

        let allIDs = IndicatorRegistry.allDescriptors.map(\.id.id)
        #expect(Set(allIDs).count == allIDs.count)

        let registeredMainTypes = Set(IndicatorRegistry.mainDescriptors.compactMap { descriptor -> MainIndicatorType? in
            if case .main(let type) = descriptor.id { return type }
            return nil
        })
        #expect(registeredMainTypes == Set(MainIndicatorType.allCases))

        let registeredSubTypes = Set(IndicatorRegistry.subChartDescriptors.compactMap { descriptor -> SubChartIndicatorType? in
            if case .subChart(let type) = descriptor.id { return type }
            return nil
        })
        #expect(registeredSubTypes == Set(expectedSubTypes))
        #expect(!registeredSubTypes.contains(.none))

        for descriptor in IndicatorRegistry.allDescriptors {
            #expect(!descriptor.displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            #expect(!descriptor.shortTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            #expect(!descriptor.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            switch descriptor.parameterLayout {
            case .scalar(let specs):
                #expect(!specs.isEmpty)
                for spec in specs {
                    #expect(!spec.key.isEmpty)
                    #expect(!spec.label.isEmpty)
                    #expect(spec.minValue < spec.maxValue)
                    #expect(spec.step > 0)
                }
            case .slotGroup(let slotCount, let defaultPeriods, let periodMin, let periodMax):
                #expect(slotCount > 0)
                #expect(defaultPeriods.count == slotCount)
                #expect(periodMin < periodMax)
                #expect(defaultPeriods.allSatisfy { $0 >= periodMin && $0 <= periodMax })
            }
        }

        for mainType in MainIndicatorType.allCases {
            let desc = IndicatorRegistry.descriptor(for: mainType)
            #expect(desc?.placement == .mainChart)
        }
        for subType in expectedSubTypes {
            let desc = IndicatorRegistry.descriptor(for: subType)
            #expect(desc?.placement == .subChart)
        }
        #expect(IndicatorRegistry.descriptor(for: SubChartIndicatorType.none) == nil)
    }

    @Test("样式与注册表源码文件绝不含 `1...5` 字串（遵守 DrawingStylePanelSourceGuardTests G5）")
    func styleAndRegistrySourcesHaveNoForbiddenRangeLiteral() throws {
        let packageRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let indicatorsDir = packageRoot
            .appendingPathComponent("Sources/KlineTrainerContracts/Indicators")

        for fileName in [
            "IndicatorLineStyle.swift",
            "IndicatorColorPalette.swift",
            "IndicatorRegistry.swift",
            "IndicatorRegistry+SubCharts.swift",
            "ChartIndicatorConfig.swift",
            "ChartIndicatorConfig+MainParams.swift",
            "ChartIndicatorConfig+SubParams.swift",
            "ChartIndicatorConfig+SubParamsExtra.swift",
            "ChartIndicatorConfig+Coding.swift",
            "ChartIndicatorConfig+CodingHelpers.swift"
        ] {
            let fileURL = indicatorsDir.appendingPathComponent(fileName)
            let content = try String(contentsOf: fileURL, encoding: .utf8)
            let squeezed = content.replacingOccurrences(of: " ", with: "")
            #expect(!squeezed.contains("1...5"), "\(fileName) 不得出现 1...5 子串")
        }
    }
}
