import Foundation

enum StudyPlaybook {
  typealias Row = [String: Any]

  private static func rows(_ study: Row?, _ key: String) -> [Row] { study?[key] as? [Row] ?? [] }
  private static func text(_ row: Row?, _ key: String, fallback: String = "") -> String {
    guard let s = row?[key] as? String, !s.isEmpty else { return fallback }
    return s
  }
  private static func number(_ row: Row?, _ key: String) -> Double? {
    (row?[key] as? NSNumber)?.doubleValue
  }
  private static func metric(_ study: Row?, _ key: String) -> Double? {
    number(rows(study, "metrics").first { text($0, "key") == key }, "value")
  }
  private static func requirement(
    _ key: String, _ label: String, _ value: Bool?, _ detail: String, _ method: String
  ) -> Row {
    [
      "key": key, "label": label, "passed": value as Any? ?? NSNull(), "detail": detail,
      "method": method,
    ]
  }
  private static func warning(
    _ key: String, _ label: String, _ value: Bool?, _ detail: String, _ method: String
  ) -> Row {
    [
      "key": key, "label": label, "hit": value as Any? ?? NSNull(), "detail": detail,
      "method": method,
    ]
  }
  private static func verdict(_ checks: [Row], warnMany: Int? = nil) -> Row {
    let known = checks.compactMap { $0[warnMany == nil ? "passed" : "hit"] as? Bool }
    guard !known.isEmpty else { return ["label": "资料不足", "tone": "neutral"] }
    let n = known.filter { $0 }.count
    // Items that cannot be judged (no data, not applicable) do not count toward the total.
    let unknown = checks.count - known.count
    let suffix = unknown > 0 ? " · \(unknown) 项无法判断" : ""
    if let warnMany {
      if n == 0 { return ["label": "无警示" + suffix, "tone": "positive"] }
      return ["label": "\(n) 项警示" + suffix, "tone": n >= warnMany ? "negative" : "caution"]
    }
    if n == known.count { return ["label": "条件齐备" + suffix, "tone": "positive"] }
    if n == known.count - 1 { return ["label": "差 1 项" + suffix, "tone": "neutral"] }
    return ["label": "\(n)/\(known.count) 项具备" + suffix, "tone": "caution"]
  }
  private static func ladderLevel(_ level: Row?, _ role: String, _ label: String, _ note: String)
    -> Row?
  {
    guard let level else { return nil }
    let method = text(level, "source", fallback: "levels").components(separatedBy: " / ")[0]
    return [
      "role": role, "label": label, "name": text(level, "label"),
      "price": level["price"] ?? NSNull(),
      "distance": level["distance"] ?? NSNull(), "method": method, "note": note,
    ]
  }
  private static func priceLevel(
    _ role: String, _ label: String, _ name: String, _ price: Double,
    _ close: Double?, _ method: String, _ note: String
  ) -> Row {
    let distance = close.flatMap { $0 == 0 ? nil : (price / $0 - 1) * 100 }
    return [
      "role": role, "label": label, "name": name, "price": price,
      "distance": distance as Any? ?? NSNull(), "method": method, "note": note,
    ]
  }

  static func run(_ by: [String: Row], close: Double?, environment: Row?, params: Row) -> Row {
    let stage = by["stage"]
    let trend = by["trend_template"]
    let avwap = by["avwap"]
    let now = stage?["stage_now"] as? Row
    let env = environment?["stage_now"] as? Row
    let active = now?["active"] as? Int
    let candidate = now?["candidate"] as? Int
    let envActive = env?["active"] as? Int
    let envCandidate = env?["candidate"] as? Int
    let score = metric(trend, "score")
    let mrs = metric(stage, "mrs")
    let sma = metric(trend, "ma_fast")
    let earn = metric(avwap, "earn")
    let earnPct = metric(avwap, "earn_pct")
    let tmin = params.studyInt("template_min")
    let weak = params.studyInt("template_weak")
    let riskLimit = params.studyNumber("risk_max_pct")
    let extensionLimit = params.studyNumber("extended_pct")
    let stageLabel = text(stage?["status"] as? Row, "label", fallback: "—")
    let envLabel = text(environment?["status"] as? Row, "label", fallback: "—")
    let scoreText = score.map { "\(Int($0))/8" } ?? "—"
    let earnText = earn.map { "\(Studies.fmt($0))（偏离 \(Studies.fmt(earnPct))%）" } ?? "—"

    let ladder = rows(by["levels"], "levels")
    let marketPrice = close.flatMap { $0 == 0 ? nil : $0 }
    let below =
      marketPrice.map { c in
        ladder.filter { $0.studyNumber("price") < c }
          .sorted { $0.studyNumber("price") > $1.studyNumber("price") }
      } ?? []
    let above = marketPrice.flatMap { c in
      ladder.filter { $0.studyNumber("price") > c }
        .min { $0.studyNumber("price") < $1.studyNumber("price") }
    }
    let support = below.first
    let daily = by["chan_d"]?["latest_point"] as? Row
    let points: [(String, Row)] = ["chan_d", "chan_w"].compactMap { k in
      (by[k]?["latest_point"] as? Row).map { (k, $0) }
    }
    let sells = points.filter { $0.1["buy"] as? Bool != true }
    let stage2 = requirement(
      "stage", "周线第 2 阶段（已确认）", active.map { $0 == 2 && candidate == 2 }, stageLabel, "stage")
    let template = requirement(
      "template", "趋势模板 ≥ \(tmin)/8", score.map { $0 >= Double(tmin) }, scoreText, "trend_template")
    let hasChan = close != nil && by["chan_d"] != nil
    let entryChecks = [
      stage2, template,
      requirement("rs", "相对强度为正", mrs.map { $0 > 0 }, "MRS " + Studies.fmt(mrs), "stage"),
      requirement(
        "env", "基准不在第 4 阶段", envActive.map { $0 != 4 && envCandidate != 4 }, envLabel, "environment"
      ),
      requirement(
        "risk", "距下方支撑 ≤ \(Studies.fmt(riskLimit))%",
        number(support, "distance").map { -$0 <= riskLimit },
        support.map {
          "\(text($0, "label")) \(Studies.fmt(number($0, "price")))（\(Studies.fmt(number($0, "distance")))%）"
        } ?? "下方无参照价位", "levels"),
      requirement(
        "chan", "缠论日线近期无卖点", hasChan ? (daily == nil || daily?["buy"] as? Bool == true) : nil,
        daily.map { "\(text($0,"text")) · \(text($0,"time"))" } ?? "近期无结构标记", "chan_d"),
    ]
    let stageLevels = rows(stage, "levels")
    func rangeLevel(_ name: String, _ role: String, _ label: String, _ note: String) -> Row? {
      guard let level = stageLevels.first(where: { text($0, "label") == name }),
        let price = number(level, "price")
      else { return nil }
      return priceLevel(role, label, name, price, close, "stage", note)
    }
    let entryLevels = [
      ladderLevel(above, "breakout", "突破参照", "收盘站上此位为突破"),
      rangeLevel("底部区间上沿", "range_top", "区间突破参照", "周收盘站上此位，阶段转为 2"),
      ladderLevel(support, "support", "回踩参照 · 失效价", "回踩至此附近为参照；收盘跌破即失效"),
      ladderLevel(below.dropFirst().first, "support2", "次级支撑", "失效价下方的下一参照"),
    ].compactMap { $0 }

    // Python builds the method dictionary in this order before collecting triggers.
    let triggerTypes: Set<String> = [
      "breakout", "rs_high", "retest", "template_ok", "mrs_up", "cross",
    ]
    var triggers: [String] = []
    for method in ["stage", "trend_template", "avwap", "volume_profile", "chan_d", "chan_w"] {
      for event in rows(by[method], "events")
      where text(event, "tone") == "positive" && triggerTypes.contains(text(event, "type")) {
        let label = text(event, "label")
        if !triggers.contains(label) { triggers.append(label) }
      }
    }
    if let daily, daily["buy"] as? Bool == true, daily["dashed"] as? Bool != true {
      let label = "缠论日线 " + text(daily, "text")
      if !triggers.contains(label) { triggers.append(label) }
    }
    let extended = marketPrice.flatMap { c in sma.flatMap { $0 == 0 ? nil : (c / $0 - 1) * 100 } }
    let addChecks = [
      stage2, requirement("avwap", "收盘在最近财报 AVWAP 上方", earnPct.map { $0 > 0 }, earnText, "avwap"),
      template,
      requirement(
        "extended", "距 SMA50 ≤ \(Studies.fmt(extensionLimit))%",
        extended.map { $0 <= extensionLimit },
        extended.map { "SMA50 \(Studies.fmt(sma))（收盘偏离 \(Studies.fmt($0))%）" } ?? "—",
        "trend_template"),
      requirement(
        "trigger", "近期出现加仓触发", close == nil ? nil : !triggers.isEmpty,
        triggers.isEmpty ? "近期无突破、回踩收回或买点" : triggers.joined(separator: "、"), "levels"),
    ]
    var pullback: Row?
    if let close, close != 0 {
      // Python's tuple max breaks equal prices by name. The earnings anchor sorts after SMA50.
      let pull = [(earn, "最近财报 AVWAP", "avwap"), (sma, "SMA50", "trend_template")]
        .compactMap { (p, name, method) -> (Double, String, String)? in
          guard let p, p < close else { return nil }
          return (p, name, method)
        }.max { ($0.0, $0.1) < ($1.0, $1.1) }
      if let (price, name, method) = pull {
        pullback = priceLevel("pullback", "回踩加仓参照", name, price, close, method, "回踩至此附近并收回为参照")
      }
    }
    let addLevels = [
      ladderLevel(above, "breakout", "突破加仓参照", "收盘站上此位为突破"), pullback,
      ladderLevel(support, "defend", "加仓后防守位", "收盘跌破即加仓依据失效"),
    ].compactMap { $0 }

    let sellText = sells.map { k, v in
      (k == "chan_d" ? "日线 " : "周线 ") + text(v, "text") + " · " + text(v, "time")
    }
    let smaCheck = rows(trend, "checks").first { text($0, "key") == "5" }?["passed"] as? Bool
    let ma = stageLevels.first { text($0, "label").hasPrefix("MA") }
    let maPrice = number(ma, "price")
    let reduceChecks = [
      warning(
        "stage", "周线阶段转为 3 或 4",
        active.map { $0 == 3 || $0 == 4 || candidate == 3 || candidate == 4 }, stageLabel, "stage"),
      // Weinstein's trader exit: a weekly close below the 30-week average, often before stage 3 is confirmed.
      warning(
        "ma_week", "收盘跌破 \(text(ma, "label", fallback: "长期周均线"))",
        marketPrice.flatMap { c in maPrice.map { c < $0 } },
        maPrice.map { "\(text(ma, "label")) \(Studies.fmt($0))" } ?? "—", "stage"),
      warning(
        "sma50", "收盘跌破 SMA50", smaCheck.map { !$0 }, sma.map { "SMA50 " + Studies.fmt($0) } ?? "—",
        "trend_template"),
      warning("avwap", "收盘跌破最近财报 AVWAP", earnPct.map { $0 < 0 }, earnText, "avwap"),
      warning(
        "template", "趋势模板低于 \(weak)/8", score.map { $0 < Double(weak) }, scoreText, "trend_template"
      ),
      warning("rs", "相对强度转负", mrs.map { $0 < 0 }, "MRS " + Studies.fmt(mrs), "stage"),
      warning(
        "chan", "缠论近期出现卖点", hasChan ? !sells.isEmpty : nil,
        sells.isEmpty ? "近期无卖点" : sellText.joined(separator: "、"),
        sells.first?.0 ?? "chan_d"),
      warning(
        "env", "基准处于第 4 阶段", envActive.map { $0 == 4 || envCandidate == 4 }, envLabel, "environment"
      ),
    ]
    var secondLine: Row?
    if let ma, let price = maPrice {
      let under = close.map { $0 != 0 && price >= $0 } ?? false
      secondLine = priceLevel(
        "line2", "第二道防线", text(ma, "label"), price, close, "stage",
        under ? "周收盘已在此线下方" : "周收盘跌破对应阶段 2 结束的条件")
    }
    let reduceLevels = [
      ladderLevel(support, "line1", "第一道防线", "收盘跌破后看第二道防线"), secondLine,
      rangeLevel("顶部区间下沿", "range_low", "区间跌破参照", "周收盘跌破此位，阶段转为 4"),
      ladderLevel(above, "overhead", "上方压力", "反弹至此为上方参照"),
    ].compactMap { $0 }
    let scenarios: [Row] = [
      [
        "key": "entry", "title": "建仓", "scope": "尚未持有", "mode": "require",
        "verdict": verdict(entryChecks), "checks": entryChecks, "levels": entryLevels,
      ],
      [
        "key": "add", "title": "加仓", "scope": "已持有、处于上升结构", "mode": "require",
        "verdict": verdict(addChecks), "checks": addChecks, "levels": addLevels,
      ],
      [
        "key": "reduce", "title": "减仓 / 风控", "scope": "已持有", "mode": "warn",
        "verdict": verdict(reduceChecks, warnMany: params["warn_many"] as? Int),
        "checks": reduceChecks, "levels": reduceLevels,
      ],
    ]
    return [
      "as_of": text(by["summary"], "as_of"), "close": close as Any? ?? NSNull(),
      "scenarios": scenarios,
    ]
  }
}
