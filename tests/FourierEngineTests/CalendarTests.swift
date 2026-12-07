import Foundation
import Testing

@testable import FourierEngine

struct CalendarTests {
  private static func makeCalendar() throws -> (TradingCalendar, URL) {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
    do {
      for (key, source) in [("calendars", "Resources/calendars"), ("engine", "Resources/engine")] {
        try FileManager.default.createSymbolicLink(
          at: temp.appendingPathComponent(key),
          withDestinationURL: root.appendingPathComponent(source))
      }
      let cfg: [String: Any] = [
        "markets": ["US": "XNYS", "HK": "XHKG", "CN": "XSHG", "FUT": "CMES"],
        "sync": ["calendar_warning_days": 180],
      ]
      return (try TradingCalendar(resources: temp, config: cfg), temp)
    } catch {
      try? FileManager.default.removeItem(at: temp)
      throw error
    }
  }

  @Test func halfDayLunchAndCMEOvernight() throws {
    let (calendar, temp) = try Self.makeCalendar()
    defer { try? FileManager.default.removeItem(at: temp) }
    let iso = ISO8601DateFormatter()
    // NYSE closed at 13:00 EST on the Friday after Thanksgiving 2025.
    let closing = try #require(iso.date(from: "2025-11-28T18:00:00Z"))
    #expect(try calendar.latest("IDX:SPX", now: closing.addingTimeInterval(-1)) == "2025-11-26")
    #expect(try calendar.latest("IDX:SPX", now: closing) == "2025-11-28")
    #expect(try calendar.trading("IDX:SPX", now: closing) == nil)
    #expect(try calendar.incompleteWeek("IDX:SPX", day: "2025-04-17") == false)  // Good Friday
    let lunch = try #require(iso.date(from: "2025-06-04T04:30:00Z"))
    #expect(try calendar.trading("HK:0700", now: lunch) == "2025-06-04")
    // Original API queries the exchange-local civil day. Sunday evening is excluded.
    let sunday = try #require(iso.date(from: "2025-06-01T23:30:00Z"))
    #expect(try calendar.trading("FUT:BTC.CME", now: sunday) == nil)
    let beforeListing = try #require(iso.date(from: "1990-12-02T04:00:00Z"))
    #expect(throws: EngineFailure.self) { try calendar.trading("IDX:CSI300", now: beforeListing) }
    #expect(
      try calendar.sessions("IDX:SPX", after: "2025-11-26", through: "2025-11-28") == ["2025-11-28"]
    )
  }

  @Test func localDeadlineAndThreeDayGrace() throws {
    let (calendar, temp) = try Self.makeCalendar()
    defer { try? FileManager.default.removeItem(at: temp) }
    let rows = try calendar.sessions("CN:600519.SH", after: nil, through: "9999-12-31")
    let lastDay = try #require(rows.last)
    let iso = ISO8601DateFormatter()
    let midnight = try #require(iso.date(from: lastDay + "T00:00:00+08:00"))
    let firstExpired = midnight.addingTimeInterval(4 * 86400)
    #expect(
      try calendar.latest("CN:600519.SH", now: firstExpired.addingTimeInterval(-1)) == lastDay)
    #expect(throws: EngineFailure.self) { try calendar.latest("CN:600519.SH", now: firstExpired) }
    var local = Calendar(identifier: .gregorian)
    local.timeZone = .current
    let parts = lastDay.split(separator: "-").compactMap { Int($0) }
    let last = try #require(
      local.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12)))
    let days180 = try #require(local.date(byAdding: .day, value: -180, to: last))
    let days179 = try #require(local.date(byAdding: .day, value: -179, to: last))
    #expect(try !calendar.warnings(now: days180).contains { $0.hasPrefix("XSHG ") })
    #expect(try calendar.warnings(now: days179).contains { $0.hasPrefix("XSHG ") })
  }

  @Test func allExportedBoundaries() throws {
    guard let dir = ProcessInfo.processInfo.environment["FOURIER_CALENDAR_PROBES"] else { return }
    let (calendar, temp) = try Self.makeCalendar()
    defer { try? FileManager.default.removeItem(at: temp) }
    let origin = PriceSeries.week("1970-01-01")
    for name in ["XNYS", "XHKG", "XSHG", "CMES"] {
      let data = try String(
        contentsOf: URL(fileURLWithPath: dir).appendingPathComponent(name + ".tsv"), encoding: .utf8
      )
      data.enumerateLines { line, _ in
        let fields = line.components(separatedBy: "\t")
        guard fields.count >= 5 else { return }
        // Fast path for the ~800,000 probes; record only mismatches in the testing framework.
        let i = fields[1]
        if fields[0] == "T" {
          let time = Date(timeIntervalSince1970: Double(fields[2])!)
          func capture(_ body: () throws -> String?) -> String {
            do { return try body() ?? "-" } catch { return "!" + error.localizedDescription }
          }
          let latest = capture { try calendar.latest(i, now: time) }
          let trading = capture { try calendar.trading(i, now: time) }
          if latest != fields[3] || trading != fields[4] {
            Issue.record("Mismatch \(line), latest=\(latest), trading=\(trading)")
          }
        } else {
          let day = fields[2]
          let actual = try? calendar.incompleteWeek(i, day: day)
          let days = try? calendar.sessions(i, after: fields[3], through: day)
          let expected = fields[5] == "1" ? [day] : []
          if actual != (fields[4] == "1") || days != expected
            || PriceSeries.week(day) - origin != Int(fields[6])
          {
            Issue.record("Date or W-FRI boundary mismatch \(line)")
          }
        }
      }
    }
  }
}
