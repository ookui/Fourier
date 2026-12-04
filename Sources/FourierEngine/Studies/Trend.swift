import Foundation

extension Studies {
  static func trend(_ d: [Candle], mrs: [Double], params p: StudyRow) -> StudyResult {
    var result = StudyResult("trend_template", params: p)
    guard let last = d.indices.last else { return result }
    let close = d.map(\.close)
    let days = d.map(\.day)
    let fast = p.studyInt("fast")
    let mid = p.studyInt("mid")
    let slow = p.studyInt("slow")
    let year = p.studyInt("year")
    let rising = p.studyInt("rising_days")
    let neutral = p.studyInt("neutral_score")
    let lowMultiple = p.studyNumber("low_multiple")
    let highMultiple = p.studyNumber("high_multiple")
    let a = PriceSeries.mean(close, window: fast)
    let b = PriceSeries.mean(close, window: mid)
    let z = PriceSeries.mean(close, window: slow)
    let prior = z.indices.map { $0 < rising ? Double.nan : z[$0 - rising] }
    let hi = extrema(d.map(\.high), window: year, maximum: true)
    let lo = extrema(d.map(\.low), window: year, maximum: false)
    let fs = "SMA\(fast)"
    let ms = "SMA\(mid)"
    let ss = "SMA\(slow)"
    let longest = zip(b, z).map { $0.isNaN || $1.isNaN ? Double.nan : max($0, $1) }
    let rules: [(String, [Double], [Double], Bool, [String])] = [
      ("收盘高于 \(ms) 与 \(ss)", close, longest, false, ["mid", "slow"]),
      ("\(ms) 高于 \(ss)", b, z, false, ["mid", "slow"]),
      ("\(ss) 较前月上行", z, prior, false, ["slow"]),
      ("\(fs) 高于两条长均线", a, longest, false, ["fast", "mid", "slow"]),
      ("收盘高于 \(fs)", close, a, false, ["fast"]),
      ("收盘较年内低点抬升", close, lo.map { $0 * lowMultiple }, true, ["low_gate"]),
      ("收盘接近年内高点", close, hi.map { $0 * highMultiple }, true, ["high_gate"]),
      ("Mansfield RS 为正", mrs, mrs.map { $0 * 0 }, false, []),
    ]
    var scores = Array(repeating: 0, count: d.count)
    var known = 0
    var broken = false
    for (i, (name, x, y, inclusive, targets)) in rules.enumerated() {
      let pass = { (j: Int) in inclusive ? x[j] >= y[j] : x[j] > y[j] }
      for j in d.indices where pass(j) { scores[j] += 1 }
      let valid = x[last].isFinite && y[last].isFinite
      if valid { known += 1 }
      if i == 0 && valid && !pass(last) { broken = true }
      result.check(
        String(i + 1), name, valid ? pass(last) : nil, fmt(x[last]),
        (inclusive ? "≥ " : "> ") + fmt(y[last]),
        i == 7 ? "以相对基准的 MRS 代替全市场排名。" : "阈值取同一交易日的前复权数据。", targets)
    }
    let n = scores[last]
    result.state(
      "score\(n)", "\(n)/8 条成立",
      broken ? "negative" : n == 8 ? "positive" : n >= neutral ? "neutral" : "caution",
      "已判断 \(known) 条规则，\(n) 条成立。")
    result.metric("score", "模板得分", Double(n), "/8")
    result.metric("high_gap", "距年内高点", (close[last] / hi[last] - 1) * 100, "%")
    result.metric("ma_fast", fs, a[last])
    for (key, name, s) in [("fast", fs, a), ("mid", ms, b), ("slow", ss, z)] {
      result.line(key, name, days, s)
    }
    result.hline("year_high", "52 周高点", hi[last])
    result.hline("year_low", "52 周低点", lo[last])
    result.hline("low_gate", "低点 × " + p.studyLiteral("low_multiple"), lo[last] * lowMultiple)
    result.hline("high_gate", "高点 × " + p.studyLiteral("high_multiple"), hi[last] * highMultiple)
    for (name, v) in [(fs, a[last]), (ss, z[last]), ("52 周高点", hi[last]), ("52 周低点", lo[last])] {
      result.level(name, v)
    }
    result.layer("full", "模板成立区间", "bgzone", zones(days, scores.map { $0 == 8 ? 1 : 0 }))
    for i in 1..<d.count where scores[i] == 8 && scores[i - 1] < 8 {
      result.events.append(event(days[i], "template_ok", "模板成立", "positive"))
    }
    for i in 1..<d.count where scores[i] <= neutral && scores[i - 1] == 8 {
      result.events.append(event(days[i], "template_lost", "模板破坏", "negative"))
    }
    result.notes = ["原版第八条使用全市场 RS 排名 ≥ 70。本平台以 Mansfield RS > 0 替代。"]
    return result
  }
}
