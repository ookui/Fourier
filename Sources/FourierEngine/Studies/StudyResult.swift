import Foundation

typealias StudyRow = [String: Any]

struct StudyResult {
  let method: String
  let timeframe: String
  var status = ["code": "empty", "label": "历史不足", "tone": "neutral"]
  var headline = "等待足够的已收盘行情"
  var metrics: [StudyRow] = [], checks: [StudyRow] = [], events: [StudyRow] = []
  var levels: [StudyRow] = [], layers: [StudyRow] = []
  var notes: [String] = []
  var params: StudyRow
  var extra: StudyRow = [:]

  init(_ method: String, _ timeframe: String = "D", params: StudyRow = [:]) {
    self.method = method
    self.timeframe = timeframe
    self.params = params
  }

  var json: StudyRow {
    var row: StudyRow = [
      "method": method, "timeframe": timeframe, "status": status, "headline": headline,
      "metrics": metrics, "checks": checks, "events": events, "levels": levels,
      "layers": layers, "params": params, "notes": notes,
    ]
    row.merge(extra) { _, value in value }
    return row
  }

  mutating func state(_ code: String, _ label: String, _ tone: String, _ text: String) {
    status = ["code": code, "label": label, "tone": tone]
    headline = text
  }

  mutating func metric(_ key: String, _ label: String, _ value: Double, _ unit: String = "") {
    metrics.append([
      "key": key, "label": label, "value": value.isFinite ? value as Any : NSNull(),
      "unit": unit, "fmt": "0.00",
    ])
  }

  mutating func check(
    _ key: String, _ label: String, _ passed: Bool?, _ actual: String,
    _ threshold: String, _ explain: String, _ targets: [String] = []
  ) {
    checks.append([
      "key": key, "label": label, "passed": passed.map { $0 as Any } ?? NSNull(),
      "actual": actual, "threshold": threshold, "explain": explain, "targets": targets,
    ])
  }

  mutating func level(_ label: String, _ price: Double) {
    guard price.isFinite else { return }
    levels.append(["price": price, "label": label, "source": method, "kind": "reference"])
  }

  mutating func layer(
    _ key: String, _ label: String, _ type: String, _ data: [StudyRow],
    _ pane: String = "main", style: StudyRow = [:]
  ) {
    layers.append([
      "id": key, "label": label, "type": type, "data": data, "pane": pane, "style": style,
    ])
  }

  mutating func line(
    _ key: String, _ label: String, _ days: [String], _ values: [Double],
    _ pane: String = "main", style: StudyRow = [:]
  ) {
    let points: [StudyRow] = zip(days, values).compactMap { day, value in
      value.isFinite ? ["time": day, "value": value] : nil
    }
    layer(key, label, "line", points, pane, style: style)
  }

  mutating func hline(_ key: String, _ label: String, _ price: Double, _ pane: String = "main") {
    guard price.isFinite else { return }
    layer(key, label, "hline", [["value": price]], pane)
  }
}

enum Studies {
  static let order = [
    "summary", "stage", "trend_template", "avwap", "volume_profile", "chan_d", "chan_w", "levels",
  ]
  static let titles = [
    "summary": "综合摘要", "stage": "阶段与相对强度", "trend_template": "趋势模板",
    "avwap": "锚定 VWAP", "volume_profile": "成交量分布", "chan_d": "缠论 · 日线",
    "chan_w": "缠论 · 周线", "levels": "关键价位梯", "environment": "市场环境",
  ]

  // printf rounds the binary float, as Python's fixed-point formatter does. Add the
  // grouping separately to make the research text independent of the system locale.
  static func fmt(_ value: Double?) -> String {
    guard let value, value.isFinite else { return "—" }
    let raw = String(format: "%.2f", value)
    let parts = raw.split(separator: ".")
    guard parts.count == 2 else { return raw }
    let digits = parts[0].drop(while: { $0 == "-" })
    let grouped = digits.enumerated().map { i, digit in
      (i > 0 && (digits.count - i).isMultiple(of: 3) ? "," : "") + String(digit)
    }.joined()
    return (raw.hasPrefix("-") ? "-" : "") + grouped + "." + parts[1]
  }

  static func event(
    _ day: String, _ kind: String, _ label: String, _ tone: String, _ detail: String = ""
  ) -> StudyRow {
    ["date": day, "type": kind, "label": label, "tone": tone, "detail": detail]
  }

  static func zones(_ days: [String], _ groups: [Int]) -> [StudyRow] {
    var result: [StudyRow] = []
    var start = 0
    while start < groups.count {
      var end = start + 1
      while end < groups.count && groups[end] == groups[start] { end += 1 }
      if groups[start] != 0 {
        // Weekly bars carry the week's last day; a daily chart starts the zone after the prior bar.
        // Built as one literal: a subscript assignment on StudyRow stores a TOMLValue, which JSON
        // serialisation of the analysis cache rejects.
        let from: String = start > 0 ? days[start - 1] : ""
        result.append(["t1": days[start], "t2": days[end - 1], "group": groups[start], "from": from])
      }
      start = end
    }
    return result
  }

  static func align(_ d: [Candle], reference: [Candle]) -> [Double] {
    var i = 0
    var last = Double.nan
    return d.map { bar in
      while i < reference.count && reference[i].day <= bar.day {
        last = reference[i].close
        i += 1
      }
      return last
    }
  }

  /// Ratio to the benchmark and its deviation from the ratio's `window`-period mean. Before the
  /// history holds a full window, the mean of all ratios so far is used once there are `minimum`.
  static func mansfield(_ d: [Candle], benchmark: [Double], window: Int, minimum: Int? = nil)
    -> ([Double], [Double])
  {
    let ratio = zip(d, benchmark).map { $0.close / $1 }
    var avg = PriceSeries.mean(ratio, window: window)
    if let minimum, minimum > 0, minimum < window {
      var sum = 0.0
      var n = 0
      for i in ratio.indices where ratio[i].isFinite {
        sum += ratio[i]
        n += 1
        if n >= window { break }
        if n >= minimum && !avg[i].isFinite { avg[i] = sum / Double(n) }
      }
    }
    return (ratio, zip(ratio, avg).map { ($0 / $1 - 1) * 100 })
  }

  /// Monotone deque. A value is available only after a full finite window.
  static func extrema(_ values: [Double], window: Int, maximum: Bool) -> [Double] {
    var out = Array(repeating: Double.nan, count: values.count)
    guard window > 0, window <= values.count else { return out }
    var deque = [Int]()
    var head = 0
    var finite = 0
    for (i, x) in values.enumerated() {
      if i >= window && values[i - window].isFinite { finite -= 1 }
      while head < deque.count && deque[head] <= i - window { head += 1 }
      if x.isFinite {
        finite += 1
        while head < deque.count, let last = deque.last,
          maximum ? values[last] < x : values[last] > x
        {
          deque.removeLast()
        }
        deque.append(i)
      }
      if finite == window { out[i] = values[deque[head]] }
    }
    return out
  }
}

extension Dictionary where Key == String, Value == Any {
  func studyInt(_ key: String) -> Int { (self[key] as? NSNumber)?.intValue ?? 0 }
  func studyNumber(_ key: String) -> Double { (self[key] as? NSNumber)?.doubleValue ?? .nan }
  // A user may write an integer literal in a floating-point TOML setting. The UI
  // displays that literal with the same integer/float distinction as the reference.
  func studyLiteral(_ key: String) -> String {
    guard let number = self[key] as? NSNumber else { return "—" }
    let type = String(cString: number.objCType)
    return type == "d" || type == "f" ? String(number.doubleValue) : number.stringValue
  }
  func studyString(_ key: String) -> String { self[key] as? String ?? "" }
  func studyRows(_ key: String) -> [StudyRow] { self[key] as? [StudyRow] ?? [] }
}
