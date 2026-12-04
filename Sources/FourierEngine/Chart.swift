import Foundation

enum ChartOutput {
  static func bars(_ series: [Candle]) -> [StudyRow] {
    // pandas' chart serialization retains nine decimal places; indicator curves keep full precision.
    func rounded(_ x: Double) -> Double { (x * 1e9).rounded() / 1e9 }
    return series.map { c in
      [
        "date": c.day, "open": rounded(c.open), "high": rounded(c.high), "low": rounded(c.low),
        "close": rounded(c.close), "volume": rounded(c.volume),
      ]
    }
  }

  static func movingAverages(_ series: [Candle], windows: [(id: String, label: String, n: Int)])
    throws -> [StudyRow]
  {
    let close = series.map(\.close)
    let days = series.map(\.day)
    var result = StudyResult("chart")
    for (id, label, n) in windows {
      guard n > 0 else { throw EngineFailure("缺少均线窗口") }
      result.line(id, label, days, PriceSeries.mean(close, window: n))
    }
    return result.layers
  }
}
