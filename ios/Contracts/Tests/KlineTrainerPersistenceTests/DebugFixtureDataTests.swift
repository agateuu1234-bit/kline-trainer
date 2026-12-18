import Testing
import Foundation
@testable import KlineTrainerPersistence
@testable import KlineTrainerContracts

#if DEBUG
@Suite("DebugFixtureData：确定性 rich 训练组蜡烛生成（§C，host 全测）")
struct DebugFixtureDataTests {

    @Test("m3 蜡烛满足 reader 不变量：0 基严格递增 + global==end + 有效 OHLC + volume>=0")
    func m3Candles_satisfyReaderInvariants() {
        let data = DebugFixtureData.make(m3Count: 240)
        let m3 = data.candles.first(where: { $0.period == .m3 })!.rows
        #expect(m3.count == 240)
        for (i, c) in m3.enumerated() {
            #expect(c.globalIndex == i)
            #expect(c.endGlobalIndex == i)
            #expect(c.high >= max(c.open, c.close, c.low))
            #expect(c.low <= min(c.open, c.close, c.high))
            #expect(c.open > 0 && c.close > 0 && c.high > 0 && c.low > 0)
            #expect(c.open.isFinite && c.close.isFinite && c.high.isFinite && c.low.isFinite)
            #expect(c.volume >= 0)
        }
    }

    @Test("daily 蜡烛：global_index nil + end_global_index <= max m3 end + 递增")
    func dailyCandles_endIndexWithinM3Range() {
        let data = DebugFixtureData.make(m3Count: 240)
        let m3 = data.candles.first(where: { $0.period == .m3 })!.rows
        let maxM3End = m3.map(\.endGlobalIndex).max()!
        let daily = data.candles.first(where: { $0.period == .daily })!.rows
        #expect(!daily.isEmpty)
        var prevDt: Int64 = -1
        for c in daily {
            #expect(c.globalIndex == nil)
            #expect(c.endGlobalIndex <= maxM3End)
            #expect(c.datetime > prevDt)
            prevDt = c.datetime
        }
        #expect(daily.last!.endGlobalIndex == maxM3End)
    }

    @Test("MA66：前 65 根 NULL，第 66 根起 = 近 66 根 close 均值")
    func ma66_rollingMean() {
        let data = DebugFixtureData.make(m3Count: 240)
        let m3 = data.candles.first(where: { $0.period == .m3 })!.rows
        #expect(m3[0].ma66 == nil)
        #expect(m3[64].ma66 == nil)
        let expected65 = (0...65).map { m3[$0].close }.reduce(0, +) / 66.0
        #expect(abs((m3[65].ma66 ?? -1) - expected65) < 1e-4)   // D7：ma66 现 round 4dp
    }

    @Test("确定性：两次生成完全相同（无随机）")
    func deterministic() {
        let a = DebugFixtureData.make(m3Count: 100)
        let b = DebugFixtureData.make(m3Count: 100)
        let am3 = a.candles.first(where: { $0.period == .m3 })!.rows
        let bm3 = b.candles.first(where: { $0.period == .m3 })!.rows
        #expect(am3.map(\.close) == bm3.map(\.close))
    }

    @Test("records/pending/settings 描述非空且自洽")
    func seedDescriptors_present() {
        let data = DebugFixtureData.make(m3Count: 240)
        #expect(data.records.count >= 2)
        #expect(data.pending != nil)
        #expect(data.settings.totalCapital == AppSettings.defaultTotalCapital)
        #expect(data.trainingSetFilename.hasSuffix(".sqlite"))
        #expect(data.pending!.trainingSetFilename == data.trainingSetFilename)
        // seed pending 的周期组合**必须是 periodCombos 阶梯里相邻一档**——否则 switchPeriodCombo 永久 no-op
        // （历史 bug：曾误设 (m3,daily) 非法档，单指竖滑切不动）。默认 60分/日线（路线图 P1）。
        #expect(data.pending!.upperPeriod == .m60)
        #expect(data.pending!.lowerPeriod == .daily)
    }

    // codex-13b-R2-F1：全 6 周期非空（make 默认 .m60/.daily + 周期切换 combo 须全覆盖 → fresh start/review/replay 可开）。
    @Test("全 6 周期非空 + 满足 v2 reader 语义 <= max m3 end（含 make 默认 .m60/.daily）")
    func allSixPeriods_present_andValid() {
        let data = DebugFixtureData.make(m3Count: 240)
        let maxM3End = data.candles.first(where: { $0.period == .m3 })!.rows.map(\.endGlobalIndex).max()!
        for period in TrainingSetPeriodSemantics.requiredPeriods(forSchemaVersion: data.schemaVersion)! {
            guard let pc = data.candles.first(where: { $0.period == period }) else {
                Issue.record("周期 \(period) 缺失"); continue
            }
            #expect(!pc.rows.isEmpty, "周期 \(period) 须非空")
            var prevDt: Int64 = -1
            for c in pc.rows {
                #expect(c.endGlobalIndex <= maxM3End)
                if period != .m3 { #expect(c.globalIndex == nil) }
                #expect(c.datetime > prevDt)
                prevDt = c.datetime
            }
        }
        #expect(data.candles.first(where: { $0.period == .m60 })?.rows.isEmpty == false, "make 默认上区 .m60")
        #expect(data.candles.first(where: { $0.period == .daily })?.rows.isEmpty == false, "make 默认下区 .daily")
    }

    // 13c-R2 根治：满载 fixture——每周期 ≥ defaultVisibleCount(80)，默认面板 .m60/.daily ≥ maxVisibleCount(240)。
    // 断言用渲染常量（非循环），把 fixture 直接绑到真实渲染负载。
    @Test("满载常量 fullLoadM3Count：每周期 ≥ defaultVisibleCount(80)，默认面板 .m60/.daily ≥ maxVisibleCount(240)")
    func fullLoadFixture_everyPeriodMeetsRenderLoad() {
        let data = DebugFixtureData.make(m3Count: DebugFixtureData.fullLoadM3Count)
        for period in TrainingSetPeriodSemantics.requiredPeriods(forSchemaVersion: data.schemaVersion)! {
            let count = data.candles.first(where: { $0.period == period })?.rows.count ?? 0
            #expect(count >= RenderStateBuilder.defaultVisibleCount,
                    "周期 \(period) 蜡烛数 \(count) 须 ≥ defaultVisibleCount(\(RenderStateBuilder.defaultVisibleCount))（非欠载）")
        }
        let m60 = data.candles.first(where: { $0.period == .m60 })?.rows.count ?? 0
        let daily = data.candles.first(where: { $0.period == .daily })?.rows.count ?? 0
        #expect(m60 >= PinchZoomModel.maxVisibleCount,
                "默认上区 .m60 蜡烛数 \(m60) 须 ≥ maxVisibleCount(\(PinchZoomModel.maxVisibleCount))（pinch 最远档满载）")
        #expect(daily >= PinchZoomModel.maxVisibleCount,
                "默认下区 .daily 蜡烛数 \(daily) 须 ≥ maxVisibleCount(\(PinchZoomModel.maxVisibleCount))（pinch 最远档满载）")
    }

    // 满载根数（19200）下，v2 reader 不变量仍成立（非 .m3 允许 0 桶并列，末行覆盖到 max m3 end）。
    @Test("满载下：全 6 周期满足 v2 reader 不变量 + <= max m3 end + 末行 == max m3 end")
    func fullLoadFixture_invariantsStillHold() {
        let data = DebugFixtureData.make(m3Count: DebugFixtureData.fullLoadM3Count)
        let maxM3End = data.candles.first(where: { $0.period == .m3 })!.rows.map(\.endGlobalIndex).max()!
        let m3Rows = data.candles.first(where: { $0.period == .m3 })!.rows
        let m3Dts = m3Rows.map(\.datetime)
        for period in TrainingSetPeriodSemantics.requiredPeriods(forSchemaVersion: data.schemaVersion)! {
            guard let rows = data.candles.first(where: { $0.period == period })?.rows else {
                Issue.record("周期 \(period) 缺失于满载 fixture"); continue
            }
            #expect(!rows.isEmpty)
            var prevDt: Int64 = -1
            var prevPe: Int64 = -1
            for c in rows {
                #expect(c.endGlobalIndex <= maxM3End)
                #expect(c.datetime > prevDt)
                prevDt = c.datetime
                if period != .m3 {
                    #expect(c.globalIndex == nil)
                    let pe = TrainingSetPeriodSemantics.periodEnd(datetime: c.datetime, period: period)
                    #expect(pe > prevPe)
                    prevPe = pe
                    #expect(c.endGlobalIndex == TrainingSetPeriodSemantics.derivedEndGlobalIndex(
                        datetime: c.datetime, period: period, m3Datetimes: m3Dts))
                }
            }
            #expect(rows.last!.endGlobalIndex == maxM3End, "周期 \(period) 末行 end 须覆盖到 max m3 end")
        }
        #expect(data.candles.first(where: { $0.period == .weekly })!.rows.filter { $0.endGlobalIndex == 0 }.count >= 1)
        #expect(data.candles.first(where: { $0.period == .monthly })!.rows.filter { $0.endGlobalIndex == 0 }.count >= 1)
    }

    // 监 #7 指标看不到回归：满载下每周期暖机后 MA66/BOLL/MACD 均非 nil（每周期满载根数：m3=19200..monthly=80，均 ≥66/≥20）
    @Test("满载：每周期暖机后 MA66@65 / BOLL@19 三轨 / MACD@0 均非 nil（监 #7）")
    func fullLoad_everyPeriodHasIndicators() {
        let data = DebugFixtureData.make(m3Count: DebugFixtureData.fullLoadM3Count)
        for period in TrainingSetPeriodSemantics.requiredPeriods(forSchemaVersion: data.schemaVersion)! {
            let rows = data.candles.first(where: { $0.period == period })!.rows
            #expect(rows.count >= 66, "周期 \(period) 满载根数应 ≥66")
            #expect(rows[65].ma66 != nil, "周期 \(period) MA66@65 应非 nil")
            #expect(rows[19].bollUpper != nil && rows[19].bollMid != nil && rows[19].bollLower != nil,
                    "周期 \(period) BOLL@19 三轨应非 nil")
            #expect(rows[0].macdDiff != nil && rows[0].macdDea != nil && rows[0].macdBar != nil,
                    "周期 \(period) MACD@0 应非 nil（无暖机）")
        }
    }

    @Test("满载：所有非 nil 指标值均有限")
    func fullLoad_indicatorsFinite() {
        let data = DebugFixtureData.make(m3Count: DebugFixtureData.fullLoadM3Count)
        for pc in data.candles {
            for c in pc.rows {
                for v in [c.ma66, c.bollUpper, c.bollMid, c.bollLower, c.macdDiff, c.macdDea, c.macdBar] {
                    if let v { #expect(v.isFinite) }
                }
            }
        }
    }

    // 监 D4：旧版聚合周期 ma66=nil；现逐周期算 → 聚合周期 MA66 亦非 nil
    @Test("MA66 在 m3 与聚合周期(daily)均非 nil（监 D4 旧版聚合 nil 缺陷）")
    func ma66_presentOnAggregatedPeriods() {
        let data = DebugFixtureData.make(m3Count: DebugFixtureData.fullLoadM3Count)
        let m3 = data.candles.first(where: { $0.period == .m3 })!.rows
        let daily = data.candles.first(where: { $0.period == .daily })!.rows
        #expect(m3[65].ma66 != nil)
        #expect(daily[65].ma66 != nil, "聚合周期 daily 的 MA66 现应非 nil（旧版为 nil）")
    }

    @Test("满载 before/after 结构：真实日历周/月下界 + 权威分/日计数 + startDatetime 指起始点 + 末行覆盖")
    func fullLoadBeforeAfterStructure() {
        let data = DebugFixtureData.make(m3Count: DebugFixtureData.fullLoadM3Count,
                                         beforeM3Count: DebugFixtureData.fullLoadBeforeM3Count)
        func rows(_ p: Period) -> [DebugFixtureData.CandleRow] { data.candles.first { $0.period == p }!.rows }
        func total(_ p: Period) -> Int { rows(p).count }
        #expect(total(.m3) == 19_200)
        #expect(total(.m15) == 3_840)
        #expect(total(.m60) == 960)
        #expect(total(.daily) == 240)
        #expect(total(.weekly) >= 80)
        #expect(total(.monthly) >= 80)
        #expect(rows(.weekly).last!.endGlobalIndex == 19_199)
        #expect(rows(.monthly).last!.endGlobalIndex == 19_199)
        // 起始点 = 第 12000 根 m3 的 datetime（before=12000 根历史在其前）
        let m3 = rows(.m3)
        #expect(data.meta.startDatetime == m3[12_000].datetime)
        // before 段：m3[0..<12000] datetime 严格 < startDatetime
        #expect(m3[11_999].datetime < data.meta.startDatetime)
        // 真实 Asia/Shanghai A 股交易日历（跳过周六周日）与派生 records 年月
        let cal = TrainingSetPeriodSemantics.shanghaiCalendar
        for c in m3 {
            let wd = cal.component(.weekday, from: Date(timeIntervalSince1970: TimeInterval(c.datetime)))
            #expect(wd != 1 && wd != 7, "m3 不得落在周末")
        }
        let ym = TrainingSetPeriodSemantics.startYearMonth(from: data.meta.startDatetime)
        #expect(data.records.allSatisfy { $0.startYear == ym.year && $0.startMonth == ym.month })
    }

    @MainActor
    @Test("V10 满载 DebugFixtureData：写入 → openAndVerify(2) → loadAllCandles() → startNewNormalSession 烟测")
    func fullLoadFixture_writeOpenReadAndStartSessionSmoke() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DebugFixtureSmoke-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let seed = DebugFixtureData.make(
            m3Count: DebugFixtureData.fullLoadM3Count,
            beforeM3Count: DebugFixtureData.fullLoadBeforeM3Count
        )
        let dbURL = dir.appendingPathComponent(seed.trainingSetFilename)
        try DebugTrainingSetWriter.write(seed: seed, to: dbURL)

        let reader = try DefaultTrainingSetDBFactory().openAndVerify(
            file: dbURL, expectedSchemaVersion: seed.schemaVersion)
        let loaded = try reader.loadAllCandles()
        reader.close()
        #expect(loaded[.m3]?.count == DebugFixtureData.fullLoadM3Count)
        #expect((loaded[.monthly]?.count ?? 0) >= 80)

        let db = try DefaultAppDB(dbPath: dir.appendingPathComponent("app.sqlite"))
        let cache = try DefaultFileSystemCacheManager(cacheRoot: dir.appendingPathComponent("cache"), manifestStore: db)
        _ = try cache.store(downloadedZip: dbURL, meta: TrainingSetMetaItem(
            id: 1, stockCode: seed.meta.stockCode, stockName: seed.meta.stockName,
            filename: seed.trainingSetFilename, schemaVersion: TRAINING_SET_SCHEMA_VERSION, contentHash: "debug"))
        let coord = TrainingSessionCoordinator(
            dbFactory: DefaultTrainingSetDBFactory(),
            recordRepo: db, pendingRepo: db, pendingReplayRepo: db, reviewArchiveRepo: db,
            finalization: db, settingsDAO: db, cache: cache, settings: SettingsStore(settingsDAO: db))
        let engine = try await coord.startNewNormalSession()
        #expect(engine.tick.globalTickIndex == DebugFixtureData.fullLoadBeforeM3Count)
    }

    @Test("默认 beforeM3Count=0 → startDatetime 仍为首根（向后兼容）")
    func defaultZeroBeforeBackCompat() {
        let data = DebugFixtureData.make(m3Count: 240)
        let m3 = data.candles.first { $0.period == .m3 }!.rows
        #expect(data.meta.startDatetime == m3[0].datetime)
    }

    // 整改①：pending/交易须落在复盘窗口内（(beforeM3Count, m3Count-1) 内），否则续训完打复盘报「训练组数据为空」。
    @Test func fixtureRecords_tradesWithinReviewWindow_and_pendingWithin() {
        let seed = DebugFixtureData.make(m3Count: DebugFixtureData.fullLoadM3Count,
                                         beforeM3Count: DebugFixtureData.fullLoadBeforeM3Count)
        let start = DebugFixtureData.fullLoadBeforeM3Count      // metaStartTick
        let finalTick = DebugFixtureData.fullLoadM3Count - 1
        for ops in seed.recordOps {
            for op in ops { #expect(op.globalTick > start && op.globalTick < finalTick) }
        }
        #expect(seed.pending!.globalTickIndex > start && seed.pending!.globalTickIndex < DebugFixtureData.fullLoadM3Count)
    }

    @Test func fixtureRecords_foldEqualsStoredProfit() {
        let seed = DebugFixtureData.make(m3Count: DebugFixtureData.fullLoadM3Count,
                                         beforeM3Count: DebugFixtureData.fullLoadBeforeM3Count)
        let m3 = seed.candles.first { $0.period == .m3 }!.rows
        for (rec, ops) in zip(seed.records, seed.recordOps) {
            let st = try! ReviewLedger.state(atTick: rec.finalTick, ops: ops,
                                             initialCapital: rec.totalCapital,
                                             markPriceAtTick: { t in m3[min(max(t,0), m3.count-1)].close })
            #expect(abs((st.totalCapital - rec.totalCapital) - rec.profit) < 1e-4)
        }
    }

    @Test func fixtureRecords_capitalChainsAcrossRecords() {
        // 累计本金链：record[i+1] 起始本金 == record[i] 结束本金（totalCapital + profit）——codex plan R-med
        let seed = DebugFixtureData.make(m3Count: DebugFixtureData.fullLoadM3Count,
                                         beforeM3Count: DebugFixtureData.fullLoadBeforeM3Count)
        for i in 0..<(seed.records.count - 1) {
            #expect(abs(seed.records[i + 1].totalCapital
                        - (seed.records[i].totalCapital + seed.records[i].profit)) < 1e-4)
        }
    }

    @Test func fixture_narrowAndTailWindows_tradesAndPendingStrictlyInterior() {
        // 边界：窄尾窗口 W=m3Count-before=6（before 靠近 m3Count），交易/pending 仍严格内部——codex plan R-med
        for (m3, before) in [(100, 94), (240, 234), (50, 44)] {
            let seed = DebugFixtureData.make(m3Count: m3, beforeM3Count: before)
            let finalTick = m3 - 1
            for ops in seed.recordOps { for op in ops {
                #expect(op.globalTick > before && op.globalTick < finalTick)
            }}
            #expect(seed.pending!.globalTickIndex > before && seed.pending!.globalTickIndex < m3)
        }
    }
}
#endif
