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
        "volume_weeks": 10, "event_weeks": 4,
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
}
