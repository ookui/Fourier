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
    let ma = PriceSeries.mean(close, window: maWeeks)
    let short = PriceSeries.mean(close, window: shortWeeks)
    let slope = ma.indices.map { i in
      i >= lookback ? (ma[i] / ma[i - lookback] - 1) * 100 / Double(lookback) : .nan
    }
    let (rs, mrs) = mansfield(w, benchmark: benchmark, window: rsWeeks)
    let vols = PriceSeries.mean(w.map(\.volume), window: p.studyInt("volume_weeks"))
    let tones = ["neutral", "neutral", "positive", "caution", "negative"]
    let names = ["待确认", "筑底", "上涨", "做顶", "下跌"]
    var active = 0
    var candidate = 0
    var streak = 0
    var duration = 0
    var prev = 0
    var recentBreak: Double?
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
      } else {
        raw = prev == 2 || prev == 3 ? 3 : 1
      }
      let closed = !(partial && i == last)
      if raw != candidate {
        candidate = raw
        streak = 0
      }
      if closed {
        streak += 1
        prev = raw
      }
      if closed && raw != active && streak >= confirm {
        let label = "阶段 " + (active == 0 ? "—" : String(active)) + "→" + String(raw)
        events.append(event(days[i], "stage_change", label, tones[raw]))
        markers.append(["time": days[i], "text": label, "value": close[i]])
        active = raw
        duration = 0
        if raw == 2 {
          let ratio = i > 0 && vols[i - 1] != 0 ? w[i].volume / vols[i - 1] : Double.nan
          recentBreak = ratio
          if ratio >= breakout {
            events.append(event(days[i], "breakout", "放量突破", "positive", fmt(ratio) + " 倍"))
          }
        }
      }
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
        "volume", "进入阶段时放量", ratio >= breakout, fmt(ratio),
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
    result.line("mrs", "Mansfield RS", days, mrs, "sub1")
    result.hline("zero", "零轴", 0, "sub1")
    result.line("rs", "相对强度比值", days, rs, "sub2", style: ["hidden": true])
    result.level("MA\(maWeeks) 周", ma[last])
    result.level("MA\(shortWeeks) 周", short[last])
    result.notes = ["相对强度以指定基准指数计算。"]
    return result
  }
}
