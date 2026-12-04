import Foundation

typealias QuoteRow = [String: Any]

enum QuoteRows {
  static func number(_ value: Any?) -> Double? {
    if let n = value as? NSNumber { return n.doubleValue }
    if let s = value as? String { return Double(s) }
    return nil
  }

  static func normalized(
    _ rows: [QuoteRow], sessions: Set<String>, tolerance: Double, settlement: Bool
  ) throws -> [QuoteRow] {
    var byDay = [String: QuoteRow]()
    for row in rows {
      guard let day = row["date"] as? String, sessions.contains(day),
        let c = number(row["close"]), c > 0
      else { continue }
      guard c.isFinite, let o = number(row["open"]), o > 0, o.isFinite,
        let f = number(row["factor"]), f > 0, f.isFinite,
        let v = number(row["volume"]), v >= 0, v.isFinite
      else { throw EngineFailure("行情或复权因子缺失") }
      let bodyHigh = max(o, c)
      let bodyLow = min(o, c)
      var h = number(row["high"]) ?? .nan
      var l = number(row["low"]) ?? .nan
      if settlement {
        h = h.isNaN ? bodyHigh : max(h, bodyHigh)
        l = l.isNaN ? bodyLow : min(l, bodyLow)
      }
      guard h.isFinite, h > 0, l.isFinite, l > 0 else { throw EngineFailure("行情或复权因子缺失") }
      guard h * (1 + tolerance) >= max(bodyHigh, l), l * (1 - tolerance) <= bodyLow else {
        throw EngineFailure("最高、最低价不一致")
      }
      byDay[day] = [
        "date": day, "open": o, "high": h, "low": l, "close": c, "volume": v,
        "factor": f,
        "amount": number(row["amount"]).flatMap { $0.isFinite ? $0 : nil } as Any? ?? NSNull(),
      ]
    }
    guard !byDay.isEmpty else { throw EngineFailure("此区间无行情") }
    return byDay.keys.sorted().compactMap { byDay[$0] }
  }

  static func usable(_ row: QuoteRow) -> QuoteRow? {
    var result = row
    for k in ["open", "high", "low", "close", "volume"] {
      guard let n = number(row[k]), n.isFinite, k == "volume" ? n >= 0 : n > 0 else { return nil }
      result[k] = n
    }
    let o = result["open"] as! Double
    let c = result["close"] as! Double
    result["high"] = max(result["high"] as! Double, o, c)
    result["low"] = min(result["low"] as! Double, o, c)
    return result
  }
}

enum MarketDay {
  static let daySeconds = 86_400.0
  static func formatter(_ pattern: String, zone: TimeZone = .gmt) -> DateFormatter {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = zone
    f.dateFormat = pattern
    return f
  }
  static func offset(_ day: String, by days: Int) throws -> String {
    let f = formatter("yyyy-MM-dd")
    guard let date = f.date(from: day) else { throw EngineFailure("无效日期 " + day) }
    return f.string(from: date.addingTimeInterval(Double(days) * daySeconds))
  }
  static func date(_ raw: Any?) -> String? {
    let s = (raw as? String) ?? (raw as? NSNumber)?.stringValue ?? ""
    if s.count >= 10, s.dropFirst(4).first == "-" { return String(s.prefix(10)) }
    if s.count == 8 && s.allSatisfy(\.isNumber) {
      return "\(s.prefix(4))-\(s.dropFirst(4).prefix(2))-\(s.suffix(2))"
    }
    return nil
  }
}
