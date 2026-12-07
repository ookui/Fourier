import Foundation
import Testing

@testable import FourierEngine

struct IndicatorTests {
  private func candles(_ prices: [Double]) -> [Candle] {
    let start = Date(timeIntervalSince1970: 1_262_304_000)
    return prices.enumerated().map { i, price in
      let day = start.addingTimeInterval(Double(i * 86400))
        .formatted(.iso8601.year().month().day().dateSeparator(.dash))
      return Candle(
        day: day, open: price, high: price, low: price, close: price,
        volume: 100, factor: 1)
    }
  }

  @Test func splitAndEarningsGap() {
    var raw = candles([100, 50, 52])
    raw[1].factor = 2
    raw[2].factor = 2
    let adjusted = PriceSeries.adjust(raw)
    #expect(Studies.avwapCurve(adjusted[...]).mean.last == 50.5)
    let d = candles([100, 101, 120])
    #expect(Studies.reaction(d, announce: d[1].day, timing: "unknown").index == 2)
    #expect(Studies.reaction(d, announce: d[1].day, timing: "bmo").index == 1)
    #expect(Studies.reaction(d, announce: d[1].day, timing: "amc").index == 2)
    #expect(Studies.reaction(Array(d.prefix(2)), announce: d[1].day, timing: "amc").index == nil)
  }

  @Test func missingBenchmarkAndPriceNodes() {
    let d = candles([10, 12, 15])
    var b = candles([5, 6, 10])
    b.remove(at: 1)
    let aligned = Studies.align(d, reference: b)
    let (ratio, mrs) = Studies.mansfield(d, benchmark: aligned, window: 2)
    #expect(abs(ratio[1] - 2.4) < 1e-12)
    #expect(abs(mrs[2] - (1.5 / 1.95 - 1) * 100) < 1e-12)
    // Short history: the mean of the ratios so far, once there are `minimum` of them.
    let short = Studies.mansfield(d, benchmark: [1, 1, 1], window: 52, minimum: 2).1
    #expect(short[0].isNaN)
    #expect(abs(short[1] - (12 / 11.0 - 1) * 100) < 1e-12)
    #expect(abs(short[2] - (15 / (37 / 3.0) - 1) * 100) < 1e-12)
    #expect(Studies.mansfield(d, benchmark: [1, 1, 1], window: 52, minimum: 4).1.allSatisfy { $0.isNaN })
    var samples = candles([1, 2, 3])
    for i in samples.indices { samples[i].volume = [10, 80, 10][i] }
    let levels = Studies.profile(
      samples, params: ["window": 252, "bins": 3, "value_area": 0.7, "nodes": 3]
    ).levels
    let prices = levels.compactMap { $0["price"] as? Double }
    #expect(abs(prices[0] - 2) < 1e-12)
    #expect(abs(prices[1] - (1 + 4.0 / 3)) < 1e-12)
    #expect(abs(prices[2] - (1 + 2.0 / 3)) < 1e-12)
  }

  @Test func stageConfirmationAndTrend() {
    var prices = Array((151...240).reversed()) + Array(repeating: 151, count: 50)
    prices += Array(152..<260) + Array(repeating: 260, count: 50) + Array((152...259).reversed())
    let w = candles(prices.map(Double.init))
    let stage = Studies.stage(
      w, benchmark: w.map(\.close),
      params: [
        "ma_weeks": 30, "short_weeks": 10, "long_weeks": 40, "slope_lookback": 4,
        "slope_flat_pct": 0.15,
        "confirm_weeks": 2, "rs_ma_weeks": 52, "rs_change_weeks": 13, "breakout_vol_ratio": 2.0,
        "volume_weeks": 10, "event_weeks": 4, "base_min_weeks": 13,
      ], partial: false)
    let changes =
      stage.layers.first { $0["id"] as? String == "changes" }?["data"] as? [StudyRow] ?? []
    #expect(changes.compactMap { ($0["text"] as? String)?.last } == Array("41234"))
    let trend: StudyRow = [
      "fast": 50, "mid": 150, "slow": 200, "rising_days": 21, "year": 252, "low_multiple": 1.3,
      "high_multiple": 0.75, "neutral_score": 6,
    ]
    var d = candles((100..<500).map(Double.init))
    #expect(
      Studies.trend(d, mrs: Array(repeating: 2, count: d.count), params: trend)
        .checks.allSatisfy { $0["passed"] as? Bool == true })
    d[d.count - 1].close = 10
    #expect(
      Studies.trend(d, mrs: Array(repeating: -2, count: d.count), params: trend).status["tone"]
        == "negative")
  }

  private func stageParams(baseMin: Int = 13) -> StudyRow {
    [
      "ma_weeks": 30, "short_weeks": 10, "long_weeks": 40, "slope_lookback": 4,
      "slope_flat_pct": 0.15, "confirm_weeks": 2, "base_min_weeks": baseMin, "rs_ma_weeks": 52,
      "rs_change_weeks": 13, "breakout_vol_ratio": 2.0, "volume_weeks": 10, "event_weeks": 520,
    ]
  }

  private func stageChanges(_ prices: [Double], baseMin: Int = 13) -> [(day: String, text: String)] {
    let w = candles(prices)
    let stage = Studies.stage(
      w, benchmark: w.map { $0.close }, params: stageParams(baseMin: baseMin), partial: false)
    let rows = stage.layers.first { $0["id"] as? String == "changes" }?["data"] as? [StudyRow] ?? []
    return rows.map { (row: StudyRow) -> (day: String, text: String) in
      (day: row["time"] as? String ?? "", text: row["text"] as? String ?? "")
    }
  }

  /// Against itself and without volume (an MSCI index): no MRS pane, no volume judgement, no AVWAP.
  @Test func selfBenchmarkWithoutVolume() {
    var w = candles((0..<120).map { 100 + Double($0) })
    for i in w.indices { w[i].volume = 0 }
    let stage = Studies.stage(w, benchmark: w.map { $0.close }, params: stageParams(), partial: false)
    let panes = stage.layers.compactMap { $0["pane"] as? String }
    #expect(!panes.contains("sub1") && !panes.contains("sub2"))
    #expect(stage.notes == ["以自身为基准，不计算相对强度。"])
    let rs = stage.checks.first { ($0["key"] as? String) == "rs" }
    #expect(rs?["passed"] is NSNull)
    let volume = stage.checks.first { ($0["key"] as? String) == "volume" }
    #expect(volume == nil || volume?["passed"] is NSNull)
    let avwap = Studies.avwap(w, earnings: [], anchors: [], listDate: nil, params: ["test_pct": 1.0, "event_days": 5, "year": 252])
    #expect(avwap.status["code"] == "novolume")
    let profile = Studies.profile(w, params: ["window": 252, "bins": 10, "value_area": 0.7, "nodes": 3])
    #expect(profile.status["code"] == "novolume")
  }

  /// A weekly close below the top's range starts stage 4 that week, before the average turns down.
  @Test func stageRangeBreakdown() {
    var top: [Double] = (0..<60).map { (k: Int) -> Double in 100 + Double(k) * 100 / 59 }
    top += (0..<30).map { (k: Int) -> Double in k % 2 == 1 ? 191 : 199 }
    top += (0..<20).map { (k: Int) -> Double in 185 - 2 * Double(k) }
    let w = candles(top)
    let changes = stageChanges(top)
    let texts: [String] = changes.map { $0.text }
    #expect(texts == ["阶段 —→2", "阶段 2→3", "阶段 3→4"])
    #expect(changes.last?.day == w[90].day)
    let stage = Studies.stage(w, benchmark: w.map { $0.close }, params: stageParams(), partial: false)
    let breakdown = stage.events.first { ($0["label"] as? String) == "阶段 3→4" }
    #expect((breakdown?["detail"] as? String ?? "").hasPrefix("收盘跌破区间下沿"))
  }

  /// A base must last base_min_weeks from the decline low before a close above it starts stage 2.
  @Test func stageBaseBreakoutNeedsTime() {
    var base: [Double] = (0..<60).map { (k: Int) -> Double in 200 - Double(k) * 100 / 59 }
    base += (0..<40).map { (k: Int) -> Double in k % 2 == 1 ? 101 : 104 }
    base += (0..<30).map { (k: Int) -> Double in 110 + Double(k) }
    let w = candles(base)
    let early = stageChanges(base)
    let texts: [String] = early.map { $0.text }
    #expect(texts == ["阶段 —→4", "阶段 4→1", "阶段 1→2"])
    #expect(early.last?.day == w[100].day)
    #expect(stageChanges(base, baseMin: 200).last?.day == w[103].day)
  }
}
