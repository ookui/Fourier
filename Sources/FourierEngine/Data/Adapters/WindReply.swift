import Foundation

/// The wrapper serializes all values as strings, including numbers and empty cells.
struct WindReply {
  let code: Int
  let days: [String]
  let rows: [StoreRow]
  let fields: [String]
  let matrix: [[String]]
  var validRows: Int { rows.filter { $0.values.contains { !($0 is NSNull) } }.count }

  init(raw: StoreRow, requested: [String], columnsFirst: Bool = false) throws {
    guard let rc = raw["errorCode"] as? Int else { throw EngineFailure("Wind SDK 响应缺少错误码") }
    code = rc
    let names = raw["fields"] as? [String] ?? []
    fields = (names.isEmpty ? requested : names).map {
      $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
    matrix = raw["data"] as? [[String]] ?? []
    days = (raw["times"] as? [String] ?? []).map { Self.date($0) ?? "" }
    if matrix.isEmpty || matrix.allSatisfy(\.isEmpty) || rc != 0 {
      rows = []
      return
    }
    let width = fields.count
    let across = matrix.allSatisfy { $0.count == width }
    let columnCount = matrix[0].count
    let rectangular = matrix.allSatisfy { $0.count == columnCount }
    let down = matrix.count == width && rectangular
    guard width > 0 && (across || down) else { throw EngineFailure("Wind SDK 返回的字段数与数据矩阵不匹配") }
    let rowWise = across && (!down || !columnsFirst)
    var values: [StoreRow] = []
    for i in 0..<(rowWise ? matrix.count : matrix[0].count) {
      var row = StoreRow()
      for (j, name) in fields.enumerated() {
        row[name] = Self.scalar(rowWise ? matrix[i][j] : matrix[j][i], field: name)
      }
      values.append(row)
    }
    rows = values
  }

  private static func scalar(_ value: String, field: String) -> Any {
    let s = value.trimmingCharacters(in: .whitespacesAndNewlines)
    if s.isEmpty || ["null", "nan", "none", "--", "n/a", "#n/a"].contains(s.lowercased()) {
      return NSNull()
    }
    switch field {
    case "sec_name", "trade_currency": return s
    case "stm_issuingdate", "ipo_date", "rt_date": return date(s) as Any? ?? NSNull()
    case "rt_time":
      if s.contains(":") { return s.replacingOccurrences(of: ":", with: "") }
      return number(s) as Any? ?? NSNull()
    default: return number(s) as Any? ?? NSNull()
    }
  }

  private static func number(_ s: String) -> Double? {
    guard let value = Double(s), value.isFinite else { return nil }
    return value
  }

  static func date(_ value: Any?) -> String? {
    guard let value = value as? String else { return nil }
    let text = value.replacingOccurrences(of: "/", with: "-")
    if text.count >= 10, text[text.index(text.startIndex, offsetBy: 4)] == "-" {
      return String(text.prefix(10))
    }
    if let n = number(text), n >= 10_000_101, n <= 99_991_231, n == n.rounded() {
      return MarketDay.date(String(Int(n)))
    }
    return nil
  }

  static func timestamp(_ row: StoreRow, midnight: Bool = false) -> String {
    guard let day = date(row["rt_date"]) else { return "" }
    let raw = QuoteRows.number(row["rt_time"]) ?? (midnight ? 0 : -1)
    guard raw.isFinite, raw >= 0, raw <= 235959 else { return "" }
    let time = Int(raw)
    guard time % 100 < 60, time / 100 % 100 < 60 else { return "" }
    return day + String(format: " %02d:%02d:%02d", time / 10000, time / 100 % 100, time % 100)
  }

  static func quarters(ending day: String) throws -> [String] {
    let f = MarketDay.formatter("yyyy-MM-dd")
    guard let end = f.date(from: day) else { throw EngineFailure("无效的财报查询日期") }
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = .gmt
    let year = cal.component(.year, from: end)
    let month = cal.component(.month, from: end)
    let first = cal.date(
      from: DateComponents(year: year, month: 1 + 3 * ((month - 1) / 3), day: 1))!
    let after = cal.date(byAdding: .month, value: 3, to: first)!
    let boundary = cal.date(byAdding: .day, value: -1, to: after)! <= end ? after : first
    return (0..<8).reversed().map { i in
      let next = cal.date(byAdding: .month, value: -3 * i, to: boundary)!
      return f.string(from: cal.date(byAdding: .day, value: -1, to: next)!)
    }
  }
}
