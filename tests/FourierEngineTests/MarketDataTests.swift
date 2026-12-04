import Foundation
import Testing

@testable import FourierEngine

struct MarketDataTests {
  func candle(_ date: String) -> [String: Any] {
    [
      "date": date, "open": 100.0, "low": 99.0, "high": 105.0, "close": 102.0, "volume": 23.0,
      "factor": 1.0,
    ]
  }
  @Test func historyRejectsZeroOpenAndMissingFactors() {
    var zero = candle("2026-01-02")
    zero["open"] = 0
    #expect(throws: EngineFailure.self) {
      try QuoteRows.normalized([zero], sessions: ["2026-01-02"], tolerance: 1e-7, settlement: false)
    }
    zero["open"] = 100.0
    zero.removeValue(forKey: "factor")
    #expect(throws: EngineFailure.self) {
      try QuoteRows.normalized([zero], sessions: ["2026-01-02"], tolerance: 1e-7, settlement: false)
    }
  }
  @Test func settlementAndMissingSessions() throws {
    var c = candle("2026-01-02")
    c["close"] = 112.0
    var placeholder = candle("2026-01-05")
    placeholder["close"] = 0.0
    let rows = try QuoteRows.normalized(
      [c, placeholder, candle("2026-01-03")],
      sessions: ["2026-01-02", "2026-01-05"],
      tolerance: 1e-7, settlement: true)
    #expect(rows.count == 1)
    #expect(rows[0]["high"] as? Double == 112.0)
  }
  @Test func parseEarningsCalendar() throws {
    let html =
      "<table><tr><th>Symbol</th><th>Earnings Date</th></tr><tr><td>NVDA</td><td>November 18, 2026 at 4 PM EST</td></tr></table>"
    let results = try YahooMarketData.earningsTable(Data(html.utf8), region: "US")
    #expect(results.count == 1)
    #expect(results[0]["timing"] as? String == "amc")
    #expect(results[0]["announce_date"] as? String == "2026-11-18")
  }

  @Test func recordedYahooResponseMatchesPythonRows() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    let bytes = try Data(
      contentsOf: root.appendingPathComponent("tests/fixtures/yahoo_nvda_wire.json"))
    let fixture = try #require(try JSONSerialization.jsonObject(with: bytes) as? QuoteRow)
    let input = try JSONSerialization.data(withJSONObject: fixture["payload"]!)
    let parsed = try YahooMarketData.decodeChart(
      input, start: fixture["start"] as! String, end: fixture["end"] as! String)
    let expected = try #require(fixture["expected"] as? [QuoteRow])
    let actual = try QuoteRows.normalized(
      parsed.rows, sessions: Set(fixture["sessions"] as! [String]), tolerance: 1e-7,
      settlement: false)
    #expect(actual.count == expected.count)
    for (row, reference) in zip(actual, expected) {
      #expect(row["date"] as? String == reference["date"] as? String)
      for key in ["open", "high", "low", "close", "volume", "factor"] {
        let v = try #require(QuoteRows.number(row[key]))
        let r = try #require(QuoteRows.number(reference[key]))
        #expect(abs(v - r) <= max(1, abs(r)) * 1e-9)
      }
    }
  }
}
