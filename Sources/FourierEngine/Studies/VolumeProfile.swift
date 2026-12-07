import Foundation

extension Studies {
  static func profile(_ d: [Candle], params p: StudyRow) -> StudyResult {
    var result = StudyResult("volume_profile", params: p)
    let anchor = p.studyString("anchor")
    let y = anchor.isEmpty ? d.suffix(p.studyInt("window")) : d.drop(while: { $0.day < anchor })
    guard let first = y.first, let last = y.last else { return result }
    let low = y.map(\.low).min()!
    let high = y.map(\.high).max()!
    let n = p.studyInt("bins")
    guard n > 0 else { return result }
    var v = Array(repeating: 0.0, count: n)
    let step = (high - low) / Double(n)
    var edges = (0...n).map { low + Double($0) * step }
    edges[n] = high  // np.linspace sets the endpoint exactly.
    let centers = (0..<n).map { (edges[$0] + edges[$0 + 1]) / 2 }
    for c in y {
      if c.high == c.low {
        var left = 0
        var right = n + 1
        while left < right {
          let i = (left + right) / 2
          if edges[i] <= c.high { left = i + 1 } else { right = i }
        }
        v[min(n - 1, max(0, left - 1))] += c.volume
      } else {
        for i in 0..<n where edges[i + 1] > c.low && edges[i] < c.high {
          v[i] += (min(c.high, edges[i + 1]) - max(c.low, edges[i])) / (c.high - c.low) * c.volume
        }
      }
    }
    let volume = v.reduce(0, +)
    guard volume > 0 else {
      if d.contains(where: { $0.volume > 0 }) {
        result.headline = "区间内缺少成交量"
      } else {
        result.state("novolume", "无成交量数据", "neutral", "该标的的数据源不提供成交量，无法计算成交量分布。")
      }
      return result
    }
    var poc = 0
    for i in v.indices where v[i] > v[poc] { poc = i }
    var a = poc
    var b = poc
    var total = v[poc]
    let target = volume * p.studyNumber("value_area")
    while total < target && (a > 0 || b < n - 1) {
      if b < n - 1 && (a == 0 || v[b + 1] > v[a - 1]) {
        b += 1
        total += v[b]
      } else {
        a -= 1
        total += v[a]
      }
    }
    let val = edges[a]
    let vah = edges[b + 1]
    let close = last.close
    let label = close > vah ? "上方" : close < val ? "下方" : "内部"
    result.state(
      "area" + label, "价值区" + label, "neutral",
      "\(y.count) 个交易日中，主要成交区间 " + fmt(val) + "–" + fmt(vah) + "。")
    for (key, value) in [("POC", centers[poc]), ("VAH", vah), ("VAL", val)] {
      result.level(key, value)
      result.metric(key, key, value)
      result.hline(key, key, value)
    }
    for (highNode, key) in [(true, "HVN"), (false, "LVN")] {
      let candidates = v.indices.filter { i in
        (i == 0 || (highNode ? v[i] >= v[i - 1] : v[i] <= v[i - 1]))
          && (i == n - 1 || (highNode ? v[i] > v[i + 1] : v[i] < v[i + 1]))
      }.sorted { i, j in highNode ? v[i] > v[j] : v[i] < v[j] }
      for (j, i) in candidates.prefix(p.studyInt("nodes")).enumerated() {
        result.metric(key + String(j), key + String(j + 1), centers[i])
        if highNode { result.level(key + String(j + 1), centers[i]) }
      }
    }
    result.check(
      "area", "收盘处于价值区", val <= close && close <= vah, fmt(close), fmt(val) + "–" + fmt(vah),
      "从最大成交量档向相邻成交量较大的一侧扩展。", ["area", "VAH", "VAL"])
    result.layer(
      "distribution", "分价成交量", "hprofile",
      v.indices.map { ["low": edges[$0], "high": edges[$0 + 1], "value": v[$0]] })
    result.layer(
      "area", "价值区", "box", [["t1": first.day, "t2": last.day, "low": val, "high": vah]])
    return result
  }
}
