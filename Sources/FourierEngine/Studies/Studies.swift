import Foundation

extension Studies {
  /// A week's denominator uses the previous N−1 completed weekly ratios and today's ratio.
  /// Every session in a week sees only information known at that session's close.
  /// Before n weekly ratios exist, the mean of all completed weeks and today's ratio is used once
  /// there are `minimum` of them.
  static func dailyMansfield(_ d: [Candle], aligned: [Double], window n: Int, minimum: Int? = nil)
    -> [Double]
  {
    let ratio = zip(d, aligned).map { $0.close / $1 }
    let week = d.map { PriceSeries.week($0.day) }
    var prior: Int?
    var indices: [Int] = []
    var weeklyRatio: [Double] = []
    for (i, group) in week.enumerated() {
      if prior != group {
        weeklyRatio.append(.nan)
        prior = group
      }
      if ratio[i].isFinite { weeklyRatio[weeklyRatio.count - 1] = ratio[i] }
      indices.append(weeklyRatio.count - 1)
    }
    let count = n - 1
    guard count > 0 else { return ratio.map { $0.isFinite ? 0 : .nan } }
    guard !weeklyRatio.isEmpty else { return [] }
    let previous = [Double.nan] + weeklyRatio.dropLast()
    let sums = PriceSeries.sum(previous, window: count)
    // Running total and count of the finite completed weeks before each week, for short histories.
    var early: [(sum: Double, count: Int)] = []
    var total = 0.0
    var seen = 0
    for value in previous {
      if value.isFinite {
        total += value
        seen += 1
      }
      early.append((total, seen))
    }
    return ratio.indices.map { i in
      let week = indices[i]
      if sums[week].isFinite { return (ratio[i] / ((sums[week] + ratio[i]) / Double(n)) - 1) * 100 }
      let prior = early[week]
      guard let minimum, ratio[i].isFinite, prior.count < count, prior.count + 1 >= minimum else {
        return .nan
      }
      return (ratio[i] / ((prior.sum + ratio[i]) / Double(prior.count + 1)) - 1) * 100
    }
  }

  static func ladder(_ results: [StudyRow], close: Double, params p: StudyRow) -> (
    StudyResult, StudyRow?
  ) {
    var ladder = StudyResult("levels")
    var groups: [[StudyRow]] = []
    let sorted = results.flatMap { $0.studyRows("levels") }.sorted {
      $0.studyNumber("price") < $1.studyNumber("price")
    }
    for level in sorted {
      let price = level.studyNumber("price")
      if let first = groups.last?.first,
        (price / first.studyNumber("price") - 1) * 100 < p.studyNumber("merge_pct"),
        (price >= close) == (first.studyNumber("price") >= close)
      {
        groups[groups.count - 1].append(level)
      } else {
        groups.append([level])
      }
    }
    var prices: [Double] = []
    var sourceCounts: [Int] = []
    for group in groups {
      let nearest = group.min {
        abs($0.studyNumber("price") - close) < abs($1.studyNumber("price") - close)
      }!
      let price = nearest.studyNumber("price")
      let name = group.map { $0.studyString("label") }.joined(separator: " / ")
      var seen = Set<String>()
      let sources = group.map { $0.studyString("source") }.filter { seen.insert($0).inserted }
      ladder.levels.append([
        "label": name, "price": price, "source": sources.joined(separator: " / "),
        "distance": (price / close - 1) * 100, "kind": price < close ? "support" : "resistance",
        "members": group,
      ])
      prices.append(price)
      sourceCounts.append(sources.count)
    }
    // Chart lines: supports S1, S2… downward and resistances R1, R2… upward from the close.
    // Only the nearest chart_nearby on each side show by default; the rest start hidden.
    var ranks = [Int: (side: String, n: Int)]()
    let below = prices.indices.filter { prices[$0] < close }.sorted { prices[$0] > prices[$1] }
    let above = prices.indices.filter { prices[$0] >= close }.sorted { prices[$0] < prices[$1] }
    for (n, i) in below.enumerated() { ranks[i] = ("S", n + 1) }
    for (n, i) in above.enumerated() { ranks[i] = ("R", n + 1) }
    let shown = max(1, p.studyInt("chart_nearby"))
    for (index, group) in groups.enumerated() {
      let rank = ranks[index] ?? ("R", Int.max)
      let labels = group.map { $0.studyString("label") }
      let names =
        labels.count > 2
        ? labels.prefix(2).joined(separator: " / ") + " 等 \(labels.count) 项" : labels.joined(separator: " / ")
      ladder.layer(
        "level\(index)", labels.joined(separator: " / "), "hline", [["value": prices[index]]],
        style: [
          "tag": rank.side + String(rank.n) + " " + fmt(prices[index]) + " · " + names,
          "tone": rank.side == "S" ? "support" : "resistance",
          // Distinct methods agreeing on the price: 1 thin dashed, 2 solid, 3 or more thick.
          "strength": sourceCounts[index], "hidden": rank.n > shown,
        ])
    }
    let nearby = p.studyInt("nearby")
    let supports = ladder.levels.reversed().filter { $0.studyNumber("price") < close }.prefix(
      nearby)
    let resistances = ladder.levels.filter { $0.studyNumber("price") > close }.prefix(nearby)
    for level in supports + resistances {
      let name = level.studyString("label")
      ladder.metric(name, name, level.studyNumber("price"))
    }
    ladder.state("ladder", "\(groups.count) 组价位", "neutral", "按收盘上下分组；相近价位合并，保留来源。")
    return (ladder, supports.first)
  }

  static func run(
    raw: [Candle], bench: [Candle], cfg: StudyRow, earnings: [StudyRow] = [],
    anchors: [StudyRow] = [], listDate: String? = nil, asOf: String? = nil,
    partial: Bool = false
  ) throws -> [String: StudyRow] {
    func config(_ key: String) throws -> StudyRow {
      guard let group = cfg[key] as? StudyRow else { throw EngineFailure("缺少配置 " + key) }
      return group
    }
    let stageParams = try config("stage")
    let trendParams = try config("trend")
    let avwapParams = try config("avwap")
    let profileParams = try config("profile")
    let levelParams = try config("levels")
    let chanParams = try config("chan")
    let sync = try config("sync")
    let playParams = try config("playbook")
    // Config files and transient parameter edits both enter through this pure function.
    for (group, keys) in [
      (
        stageParams,
        [
          "ma_weeks", "short_weeks", "long_weeks", "slope_lookback", "confirm_weeks",
          "rs_ma_weeks", "rs_change_weeks", "volume_weeks", "event_weeks",
        ]
      ),
      (trendParams, ["fast", "mid", "slow", "year", "rising_days"]),
      (avwapParams, ["year", "event_days"]), (profileParams, ["bins", "nodes", "window"]),
      (levelParams, ["nearby"]), (sync, ["event_days"]),
    ] {
      for key in keys where group.studyInt(key) < 1 { throw EngineFailure("\(key) 须为正整数") }
    }
    let cutoff = asOf.flatMap { $0.isEmpty ? nil : $0 }
    let d = PriceSeries.adjust(cutoff.map { end in Array(raw.prefix { $0.day <= end }) } ?? raw)
    let last = d.last?.day ?? cutoff
    let b = PriceSeries.adjust(last.map { end in Array(bench.prefix { $0.day <= end }) } ?? bench)
    let w = PriceSeries.weekly(d)
    let aligned = align(d, reference: b)
    let weeklyReference = Dictionary(uniqueKeysWithValues: zip(d.map(\.day), aligned))
    let s = stage(
      w, benchmark: w.map { weeklyReference[$0.day] ?? .nan }, params: stageParams, partial: partial
    )
    // Against itself the ratio is always 1: rule 8 cannot be judged.
    let selfReference = zip(d, aligned).allSatisfy { !$1.isFinite || abs($0.close / $1 - 1) < 1e-12 }
    let dailyMRS =
      selfReference
      ? Array(repeating: Double.nan, count: d.count)
      : dailyMansfield(
        d, aligned: aligned, window: stageParams.studyInt("rs_ma_weeks"),
        minimum: stageParams.studyInt("rs_min_weeks"))
    let trend = trend(d, mrs: dailyMRS, params: trendParams)
    let methods: [StudyRow] = [
      s.json, trend.json,
      avwap(d, earnings: earnings, anchors: anchors, listDate: listDate, params: avwapParams).json,
      profile(d, params: profileParams).json,
      try ChanStudy.run(d, timeframe: "D", params: chanParams),
      try ChanStudy.run(w, timeframe: "W", params: chanParams),
    ]
    var by = Dictionary(uniqueKeysWithValues: methods.map { ($0.studyString("method"), $0) })
    var summary = StudyResult("summary")
    var levels = StudyResult("levels")
    if let close = d.last?.close {
      let (ladder, support) = ladder(methods, close: close, params: levelParams)
      levels = ladder
      let message =
        support.map {
          "下方最近参照 " + fmt($0.studyNumber("price")) + "（" + fmt($0.studyNumber("distance")) + "%）。"
        } ?? "下方暂无参照价位。"
      let label = s.status["label"]!
      summary.state(
        "summary", label, s.status["tone"]!,
        label + "，趋势模板 " + trend.status["label"]! + "。" + message)
      summary.notes = ["avwap", "volume_profile", "chan_d"].compactMap {
        guard let data = by[$0], let status = data["status"] as? [String: String] else {
          return nil
        }
        return (status["label"] ?? "") + " · " + data.studyString("headline")
      }
      summary.notes += s.levels.prefix(1).map {
        "周收盘与 " + $0.studyString("label") + " " + fmt($0.studyNumber("price"))
          + " 比较，并结合均线斜率及确认周数判断阶段。"
      }
      summary.notes += trend.levels.prefix(2).map {
        "收盘跌至 " + $0.studyString("label") + " " + fmt($0.studyNumber("price"))
          + " 或以下，对应均线位置规则将不成立。"
      }
      summary.metrics = Array(
        s.metrics.prefix(1) + trend.metrics.prefix(1) + levels.metrics.prefix(1))
    }
    by["levels"] = levels.json
    by["summary"] = summary.json
    for key in order {
      guard var result = by[key] else { continue }
      result["title"] = titles[key]
      result["as_of"] = d.last?.day ?? ""
      if !d.isEmpty, key != "stage" {
        let cutoff = d[max(0, d.count - sync.studyInt("event_days"))].day
        result["events"] = result.studyRows("events").filter { $0.studyString("date") >= cutoff }
      }
      by[key] = result
    }
    let wb = PriceSeries.weekly(b)
    let env =
      b.isEmpty
      ? nil : stage(wb, benchmark: wb.map(\.close), params: stageParams, partial: partial).json
    let playbook = StudyPlaybook.run(by, close: d.last?.close, environment: env, params: playParams)
    by["summary"]?["playbook"] = playbook
    return by
  }
}
