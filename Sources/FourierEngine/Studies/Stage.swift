import Foundation

extension Studies {
  static func stage(_ w: [Candle], benchmark: [Double], params p: StudyRow, partial: Bool)
    -> StudyResult
  {
    var result = StudyResult("stage", "W", params: p)
    guard let last = w.indices.last else { return result }
    let days = w.map(\.day)
    let close = w.map(\.close)
    let longWeeks = p.studyInt("long_weeks")
    let maWeeks = p.studyInt("ma_weeks")
    let shortWeeks = p.studyInt("short_weeks")
    let lookback = p.studyInt("slope_lookback")
    let rsWeeks = p.studyInt("rs_ma_weeks")
    let eventWeeks = p.studyInt("event_weeks")
    let changeWeeks = p.studyInt("rs_change_weeks")
    let confirm = p.studyInt("confirm_weeks")
    let flat = p.studyNumber("slope_flat_pct")
    let breakout = p.studyNumber("breakout_vol_ratio")
    let baseMin = p.studyInt("base_min_weeks")
    let highs = w.map(\.high)
    let lows = w.map(\.low)
    let ma = PriceSeries.mean(close, window: maWeeks)
    let short = PriceSeries.mean(close, window: shortWeeks)
    let slope = ma.indices.map { i in
      i >= lookback ? (ma[i] / ma[i - lookback] - 1) * 100 / Double(lookback) : .nan
    }
    let rsMin = p.studyInt("rs_min_weeks")
    var (rs, mrs) = mansfield(w, benchmark: benchmark, window: rsWeeks, minimum: rsMin)
    // Measured against itself (the top of the benchmark chain) the ratio is always 1: no MRS.
    let selfReference = rs.contains(where: \.isFinite) && rs.allSatisfy { !$0.isFinite || abs($0 - 1) < 1e-12 }
    if selfReference { mrs = Array(repeating: .nan, count: mrs.count) }
    let rsWeeksAvailable = rs.filter(\.isFinite).count
    let hasVolume = w.contains { $0.volume > 0 }
    let vols = PriceSeries.mean(w.map(\.volume), window: p.studyInt("volume_weeks"))
    let tones = ["neutral", "neutral", "positive", "caution", "negative"]
    let names = ["待确认", "筑底", "上涨", "做顶", "下跌"]
    var active = 0
    var candidate = 0
    var streak = 0
    var duration = 0
    var prev = 0
    var recentBreak: Double?
    // First week of the latest period of each stage; a top is measured from the advance, a base
    // from the decline.
    var entry: [Int: Int] = [:]
    // Whether the average has risen (stage 2) or fallen (stage 4) since the stage began.
    var moved = false
    /// The trading range of the current base or top over weeks before `end`: from the decline
    /// low (stage 1) or the advance high (stage 3) to the last week.
    func tradingRange(_ stage: Int, before end: Int) -> (anchor: Int, low: Double, high: Double)? {
      guard stage == 1 || stage == 3,
        let start = stage == 3 ? (entry[2] ?? entry[3]) : (entry[4] ?? entry[1]), start < end
      else { return nil }
      let span = start..<end
      guard
        let anchor = stage == 3
          ? span.max(by: { highs[$0] < highs[$1] }) : span.min(by: { lows[$0] < lows[$1] }),
        let low = lows[anchor..<end].min(), let high = highs[anchor..<end].max()
      else { return nil }
      return (anchor, low, high)
    }
    var codes: [Int] = []
    var events: [StudyRow] = []
    var markers: [StudyRow] = []
    for i in w.indices {
      let s = slope[i]
      guard s.isFinite else {
        codes.append(0)
        continue
      }
      let raw: Int
      if s > flat {
        raw = close[i] > ma[i] ? 2 : 3
      } else if s < -flat {
        raw = close[i] < ma[i] ? 4 : 1
      } else if active == 2 && !moved {
        // A breakout whose average has not turned up yet: it holds above the average or fails.
        raw = close[i] > ma[i] ? 2 : 1
      } else if active == 4 && !moved {
        raw = close[i] < ma[i] ? 4 : 3
      } else {
        raw = prev == 2 || prev == 3 ? 3 : 1
      }
      // A weekly close through the range of a base or top changes the stage on that week.
      var broken = 0
      var brokenLevel = Double.nan
      if let box = tradingRange(active, before: i) {
        if close[i] > box.high && close[i] > ma[i] && s >= -flat
          && (active == 3 || i - box.anchor >= baseMin)
        {
          broken = 2
          brokenLevel = box.high
        } else if close[i] < box.low && close[i] < ma[i] && s <= flat {
          broken = 4
          brokenLevel = box.low
        }
      }
      let next = broken != 0 ? broken : raw
      let closed = !(partial && i == last)
      if next != candidate {
        candidate = next
        streak = 0
      }
      if closed {
        streak += 1
        prev = raw
      }
      if closed && next != active && (broken != 0 || streak >= confirm) {
        if broken != 0 { streak = max(streak, confirm) }
        let label = "阶段 " + (active == 0 ? "—" : String(active)) + "→" + String(next)
        let detail =
          broken == 2
          ? "收盘突破区间上沿 " + fmt(brokenLevel)
          : broken == 4 ? "收盘跌破区间下沿 " + fmt(brokenLevel) : ""
        events.append(event(days[i], "stage_change", label, tones[next], detail))
        markers.append(["time": days[i], "text": label, "value": close[i]])
        active = next
        entry[next] = i
        if next == 3 { entry[4] = nil }
        if next == 1 { entry[2] = nil }
        moved = false
        duration = 0
        if next == 2 {
          let ratio = i > 0 && vols[i - 1] != 0 ? w[i].volume / vols[i - 1] : Double.nan
          recentBreak = ratio
          if hasVolume && ratio >= breakout {
            events.append(event(days[i], "breakout", "放量突破", "positive", fmt(ratio) + " 倍"))
          }
        }
      }
      if closed && (active == 2 && s > flat || active == 4 && s < -flat) { moved = true }
      if closed && active != 0 { duration += 1 }
      codes.append(active)
    }
    result.line("short", "MA\(shortWeeks)", days, short)
    result.line("ma", "MA\(maWeeks)", days, ma)
    result.line("long", "MA\(longWeeks)", days, PriceSeries.mean(close, window: longWeeks))
    guard candidate != 0 else { return result }
    result.extra["stage_now"] = ["active": active, "candidate": candidate]
    let mismatch = active != candidate
    let label = mismatch ? "疑似进入第 \(candidate) 阶段" : "第 \(active) 阶段 · " + names[active]
    let durationText = active == 0 ? "等待周收盘确认" : "已确认 \(duration) 周"
    result.state(
      "stage\(active)", label, mismatch ? "caution" : tones[active],
      durationText + "，收盘偏离 \(maWeeks) 周线 " + fmt((close[last] / ma[last] - 1) * 100) + "%。")
    result.metric("mrs", "Mansfield RS", mrs[last])
    result.metric("slope", "均线斜率", slope[last], "%/周")
    result.metric("weeks", "阶段持续", Double(duration), "周")
    result.metric(
      "mrs_change", "MRS 变化", last >= changeWeeks ? mrs[last] - mrs[last - changeWeeks] : .nan, "点")
    result.check(
      "position", "价格在均线上方", close[last] > ma[last], fmt(close[last]) + " / " + fmt(ma[last]),
      ">", "比较周收盘与长期均线。", ["ma"])
    result.check(
      "slope", "均线向上", slope[last] > flat, fmt(slope[last]),
      "> " + p.studyLiteral("slope_flat_pct") + "%/周",
      "按回看期折算为每周变化。", ["ma"])
    result.check(
      "confirm", "连续周收盘确认", !mismatch, String(streak), "\(confirm) 周", "本周未完成时不累计确认周数。",
      ["stage_zones"])
    result.check(
      "rs", "相对强度为正", mrs[last].isFinite ? mrs[last] > 0 : nil, fmt(mrs[last]), "> 0",
      "相对基准比值与其历史均值比较。", ["mrs"])
    if active == 2, let ratio = recentBreak {
      result.check(
        "volume", "进入阶段时放量", hasVolume && ratio.isFinite ? ratio >= breakout : nil,
        hasVolume ? fmt(ratio) : "无成交量数据",
        p.studyLiteral("breakout_vol_ratio") + " 倍",
        "确认周成交量与此前平均量之比。")
    }
    let high = extrema(rs, window: max(1, rsWeeks - 1), maximum: true)
    let first = max(0, w.count - eventWeeks)
    for i in max(1, first)..<w.count {
      if mrs[i] > 0 && mrs[i - 1] <= 0 {
        events.append(event(days[i], "mrs_up", "MRS 上穿 0", "positive"))
      }
      if mrs[i] < 0 && mrs[i - 1] >= 0 {
        events.append(event(days[i], "mrs_down", "MRS 下穿 0", "caution"))
      }
      if rs[i] > high[i - 1] { events.append(event(days[i], "rs_high", "RS 创窗口新高", "positive")) }
    }
    result.events = events.filter { $0.studyString("date") >= days[first] }
    result.layer("stage_zones", "阶段区间", "bgzone", zones(days, codes))
    result.layer("changes", "阶段切换", "marker", markers)
    // A sub-pane with nothing to draw is left out rather than shown empty.
    if mrs.contains(where: \.isFinite) {
      result.line("mrs", "Mansfield RS", days, mrs, "sub1")
      result.hline("zero", "零轴", 0, "sub1")
    }
    if !selfReference {
      result.line("rs", "相对强度比值", days, rs, "sub2", style: ["hidden": true])
    }
    result.level("MA\(maWeeks) 周", ma[last])
    if let box = tradingRange(active, before: w.count) {
      result.level(active == 3 ? "顶部区间上沿" : "底部区间上沿", box.high)
      result.level(active == 3 ? "顶部区间下沿" : "底部区间下沿", box.low)
    }
    result.level("MA\(shortWeeks) 周", short[last])
    result.notes = ["相对强度以指定基准指数计算。"]
    if selfReference {
      result.notes = ["以自身为基准，不计算相对强度。"]
    } else if rsWeeksAvailable == 0 {
      result.notes.append("基准暂无可对齐的行情，暂不计算 MRS。")
    } else if rsWeeksAvailable < rsWeeks {
      result.notes.append(
        rsWeeksAvailable >= rsMin
          ? "历史不足 \(rsWeeks) 周，MRS 以已有 \(rsWeeksAvailable) 周的比值均值为参照。"
          : "历史只有 \(rsWeeksAvailable) 周，不足 \(rsMin) 周，暂不计算 MRS。")
    }
    return result
  }
}
