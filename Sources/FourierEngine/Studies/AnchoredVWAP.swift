import Foundation

extension Studies {
  static func reaction(_ d: [Candle], announce: String, timing: String) -> (
    index: Int?, reason: String
  ) {
    var lo = 0
    var hi = d.count
    while lo < hi {
      let mid = (lo + hi) / 2
      if d[mid].day < announce { lo = mid + 1 } else { hi = mid }
    }
    let exact = lo < d.count && d[lo].day == announce
    if exact && timing == "amc" { lo += 1 }
    guard lo < d.count else { return (nil, "等待反应日收盘") }
    if timing != "unknown" || !exact {
      let why = ["amc": "盘后公告后的首个交易日", "bmo": "盘前公告后的首个交易日"]
      return (lo, why[timing] ?? "休市日公告后的首个交易日")
    }
    guard lo + 1 < d.count else { return (nil, "等待下一交易日比较跳空") }
    guard lo > 0 else { return (nil, "缺少公告前收盘") }
    let first = abs(d[lo].open / d[lo - 1].close - 1)
    let second = abs(d[lo + 1].open / d[lo].close - 1)
    return (
      first >= second ? lo : lo + 1,
      "公告日与次日绝对跳空 " + fmt(first * 100) + "% / " + fmt(second * 100) + "%，取较大者"
    )
  }

  static func avwapCurve(_ candles: ArraySlice<Candle>) -> (mean: [Double], sigma: [Double]) {
    var mean: [Double] = []
    var sigma: [Double] = []
    mean.reserveCapacity(candles.count)
    sigma.reserveCapacity(candles.count)
    var shares = 0.0
    var weighted = 0.0
    var squared = 0.0
    for c in candles {
      let price = (c.high + c.low + c.close) / 3
      shares += c.volume
      weighted += price * c.volume
      squared += price * price * c.volume
      let avg = shares == 0 ? Double.nan : weighted / shares
      mean.append(avg)
      sigma.append(shares == 0 ? .nan : sqrt(max(0, squared / shares - avg * avg)))
    }
    return (mean, sigma)
  }

  static func avwap(
    _ d: [Candle], earnings: [StudyRow], anchors: [StudyRow],
    listDate: String?, params p: StudyRow
  ) -> StudyResult {
    var result = StudyResult("avwap", params: p)
    guard let last = d.indices.last else { return result }
    // Volume weights every anchor; a series that never reports volume (MSCI indices) has no AVWAP.
    guard d.contains(where: { $0.volume > 0 }) else {
      result.state("novolume", "无成交量数据", "neutral", "该标的的数据源不提供成交量，无法计算锚定 VWAP。")
      return result
    }
    var items: [(String, String, Int)] = []
    var dates = Set<Int>()
    for e in earnings.sorted(by: {
      $0.studyString("announce_date") > $1.studyString("announce_date")
    }) {
      let day = e.studyString("announce_date")
      let timing = e.studyString("timing")
      guard day <= d[last].day && day >= d[0].day else { continue }
      let (index, why) = reaction(d, announce: day, timing: timing)
      guard let index, !dates.contains(index) else { continue }
      let key = dates.isEmpty ? "earn" : "prev"
      items.append((key, dates.isEmpty ? "最近财报" : "上次财报", index))
      dates.insert(index)
      result.check(key, "财报反应日 · " + day, true, d[index].day, timing, why, [key])
      if dates.count == 2 { break }
    }
    let from = max(0, d.count - p.studyInt("year"))
    var top = from
    var bottom = from
    for i in from..<d.count {
      if d[i].high > d[top].high { top = i }
      if d[i].low < d[bottom].low { bottom = i }
    }
    let year = d[last].day.prefix(4)
    let firstInYear = d.firstIndex { $0.day.hasPrefix(year) } ?? last
    items += [("high", "52 周高点", top), ("low", "52 周低点", bottom), ("year", "年初", firstInYear)]
    if let listDate, let i = d.firstIndex(where: { $0.day == listDate }) {
      items.append(("ipo", "上市首日", i))
    }
    for a in anchors {
      if let i = d.firstIndex(where: { $0.day == a.studyString("date") }) {
        items.append(("custom" + String(a.studyInt("id")), a.studyString("label"), i))
      }
    }
    if dates.isEmpty { result.state("noearn", "缺财报日期", "neutral", "可手工补充财报公告日及公告时段。") }
    let tolerance = p.studyNumber("test_pct")
    for (key, name, start) in items {
      let sub = d[start...]
      let days = sub.map(\.day)
      let (m, s) = avwapCurve(sub)
      guard let average = m.last, average.isFinite else { continue }
      let off = (d[last].close / average - 1) * 100
      result.metric(key, name + " AVWAP", average)
      result.metric(key + "_pct", name + "偏离", off, "%")
      result.metric(key + "_age", "距" + name, Double(sub.count - 1), "日")
      result.level(name + " AVWAP", average)
      let hidden = key == "prev" || key == "ipo"
      result.line(key, name + " AVWAP", days, m, style: ["hidden": hidden])
      result.layer(
        key + "_anchor", name + "锚点", "vline", [["time": d[start].day, "text": name]],
        style: ["hidden": hidden])
      for n in [1, 2] {
        let bands: [StudyRow] = m.indices.compactMap { i in
          guard m[i].isFinite && s[i].isFinite else { return nil }
          let delta = Double(n) * s[i]
          return ["time": days[i], "low": m[i] - delta, "high": m[i] + delta]
        }
        result.layer(key + "_sigma\(n)", name + " ±\(n)σ", "band", bands, style: ["hidden": true])
      }
      if key == "earn" {
        let near = abs(off) <= tolerance
        result.state(
          key, near ? "测试中" : off > 0 ? "财报锚上方" : "财报锚下方",
          near ? "neutral" : off > 0 ? "positive" : "negative",
          "自 " + d[start].day + " 财报反应日起，加权成本 " + fmt(average) + "，收盘偏离 " + fmt(off) + "%。")
      }
      if key == "earn" || key == "high" {
        for i in max(1, sub.count - p.studyInt("event_days"))..<sub.count {
          let a = d[start + i - 1].close - m[i - 1]
          let b = d[start + i].close - m[i]
          if b > 0 && a <= 0 || b < 0 && a >= 0 {
            result.events.append(
              event(
                days[i], "cross", name + "锚" + (b > 0 ? "上穿" : "下穿"), b > 0 ? "positive" : "caution"
              ))
          }
          if abs(d[start + i].low / m[i] - 1) * 100 <= tolerance && b > 0 {
            result.events.append(event(days[i], "retest", name + "锚回踩收回", "positive"))
          }
        }
      }
    }
    return result
  }
}
