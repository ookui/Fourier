import SwiftUI

/// An event on the time axis: an earnings date (E) or a custom anchor (A).
struct ChartMark {
  let date: String
  let kind: String
  let text: String
}

struct Candle {
  let date: String, o: Double, h: Double, l: Double, c: Double, v: Double
  init(_ r: J) {
    date = r["date"].string
    o = r["open"].number ?? 0
    h = r["high"].number ?? 0
    l = r["low"].number ?? 0
    c = r["close"].number ?? 0
    v = r["volume"].number ?? 0
  }
}

/// Visible date range the user has chosen; kept when the method or timeframe changes.
struct DateWindow: Equatable {
  var first: String
  var last: String
}

struct PriceChart: View {
  @EnvironmentObject var m: Model
  let all: [Candle], layers: [J], count: Int, focus: String, highlights: Set<String>
  var focusRevision = 0
  var seriesKey = ""
  /// Changes only when the user picks another range preset.
  var rangeID = 0
  /// Price axis on a logarithmic scale: equal percentage moves span equal heights.
  var logScale = false
  var window: Binding<DateWindow?>? = nil
  /// A click picks a date (anchor mode) instead of toggling the crosshair.
  var picking = false
  var onPick: ((String) -> Void)?
  /// Earnings dates and anchors marked along the bottom of the price pane.
  var marks: [ChartMark] = []
  /// The active scenario's invalidation price; the ruler reports risk and R multiple against it.
  var stop: Double?
  /// The instrument drawn, when it is not the asset itself (the 基准 view shows its benchmark).
  var subject = ""
  /// Crosshair mode: a click on the chart shows the pointer's value and date on the axes.
  @ViewState private var crosshair = false
  @ViewState private var hoverFraction: Double?
  @ViewState private var hoverY: CGFloat?
  @ViewState private var viewport = ChartViewport()
  /// ⇧-drag ruler: start and end in chart coordinates; cleared by the next click.
  @ViewState private var ruler: (CGPoint, CGPoint)?

  func presetViewport() -> ChartViewport {
    var next = ChartViewport()
    let index = focus.isEmpty ? nil : all.firstIndex { $0.date >= focus }
    next.reset(total: all.count, preset: count, focus: index)
    return next
  }

  /// The saved date window mapped onto the current bars, or the range preset.
  func initialViewport() -> ChartViewport {
    if let w = window?.wrappedValue, !all.isEmpty,
      let lo = all.firstIndex(where: { $0.date >= w.first }),
      let hi = all.lastIndex(where: { $0.date <= w.last }),
      hi - lo + 1 >= Int(m.home["ui"]["min_bars"].number ?? 8)
    {
      var next = ChartViewport()
      next.show(total: all.count, from: lo, to: hi + 1)
      return next
    }
    return presetViewport()
  }

  func apply(_ next: ChartViewport) {
    viewport = next
    publish()
  }

  func publish() {
    let r = viewport.range
    guard let window, !r.isEmpty, r.upperBound <= all.count else { return }
    let value = DateWindow(first: all[r.lowerBound].date, last: all[r.upperBound - 1].date)
    if window.wrappedValue != value { window.wrappedValue = value }
  }

  var body: some View {
    let view = viewport.total == all.count ? viewport : presetViewport()
    let data = Array(all[view.range])
    VStack(alignment: .leading, spacing: 6) {
      if data.isEmpty {
        ContentUnavailableView(
          "暂无行情", systemImage: "chart.xyaxis.line", description: Text("更新资产后可查看 K 线。")
        ).frame(maxHeight: .infinity)
      } else {
        let hover = hoverFraction.map { min(data.count - 1, max(0, Int($0 * Double(data.count)))) }
        let b = data[hover ?? (data.count - 1)]
        HStack(spacing: 12) {
          if !subject.isEmpty {
            Label(subject, systemImage: "globe.asia.australia").fontWeight(.semibold)
              .foregroundStyle(m.methodColor("environment"))
          }
          Text(b.date).fontWeight(.semibold)
          ForEach([("开", b.o), ("高", b.h), ("低", b.l), ("收", b.c)], id: \.0) { k, v in
            Text(k + " " + String(format: "%.2f", v))
          }
          if all.contains(where: { $0.v > 0 }) {
            Text("量 " + b.v.formatted(.number.notation(.compactName))).foregroundStyle(.secondary)
          }
          Spacer(minLength: 0)
          if crosshair {
            Text("十字光标 · 再次单击图表关闭").foregroundStyle(.secondary)
          }
          Button { apply(presetViewport()) } label: { Image(systemName: "arrow.counterclockwise") }
            .buttonStyle(.borderless).help("恢复所选日期范围").accessibilityLabel("恢复所选日期范围")
        }.font(.caption.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.65)
        GeometryReader { g in
          let width = max(1, g.size.width - 64)
          let step = width / Double(data.count)
          let ink = m.chartColor("text", "#F2F2F2")
          ZStack(alignment: .topLeading) {
            Canvas { ctx, size in draw(ctx, size, data, hover: hover, offset: view.range.lowerBound) }
            // The horizontal line follows the pointer only with the crosshair on; the hand cursor shows the bar alone.
            if crosshair, let yy = hoverY, yy < g.size.height - 20 {
              Path { p in
                p.move(to: .init(x: 0, y: yy))
                p.addLine(to: .init(x: width, y: yy))
              }.stroke(ink.opacity(0.7), style: .init(lineWidth: 0.9))
            }
            if let h = hover, h < data.count {
              Path { p in
                let x = (Double(h) + 0.5) * step
                p.move(to: .init(x: x, y: 0))
                p.addLine(to: .init(x: x, y: g.size.height - 20))
              }.stroke(
                ink.opacity(crosshair ? 0.7 : 0.35),
                style: .init(lineWidth: crosshair ? 0.9 : 0.8, dash: crosshair ? [] : [3, 3]))
            }
            ChartInput(zoom: { scale, anchor in
              viewport.zoom(by: scale, at: anchor, minimum: Int(m.home["ui"]["min_bars"].number ?? 8))
              publish()
            }, pan: { viewport.pan(byFraction: $0); publish() }, hover: { p in
              hoverY = p?.y
              hoverFraction = p.map { $0.x / width }
            }, pick: { x in
              if ruler != nil {
                ruler = nil
              } else if picking {
                onPick?(data[min(data.count - 1, max(0, Int(x / step)))].date)
              } else {
                crosshair.toggle()
              }
            }, step: { direction in
              // Zoom on the time axis around the pointer, or the latest bar when the pointer is away.
              viewport.zoom(
                by: direction > 0 ? 0.8 : 1.25, at: hoverFraction ?? 1,
                minimum: Int(m.home["ui"]["min_bars"].number ?? 8))
              publish()
              return true
            }, crosshair: crosshair, picking: picking, measure: { a, b in ruler = (a, b) })
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("股价图。单击开关十字光标，按住 Shift 拖动测量，上下方向键缩放")
            .accessibilityValue("\(data.first!.date) 至 \(data.last!.date)，\(data.count) 根 K 线")
            .padding(.trailing, 64)
          }
        }
        .background(m.chartColor("background", "#000000"), in: RoundedRectangle(cornerRadius: 4))
      }
    }.accessibilityLabel("K 线图，\(data.first?.date ?? "") 至 \(data.last?.date ?? "")")
    .onAppear { apply(initialViewport()) }
    .onChange(of: rangeID) { apply(presetViewport()) }
    .onChange(of: seriesKey) {
      hoverFraction = nil
      ruler = nil
    }
    .onChange(of: (all.first?.date ?? "") + "|" + String(all.count)) { old, _ in
      // Another series (timeframe or benchmark): restore the same dates.
      // Same series with more or fewer bars (replay): keep the span and the right edge.
      if viewport.total == 0 || !old.hasPrefix((all.first?.date ?? "") + "|") {
        apply(initialViewport())
      } else {
        viewport.resize(total: all.count)
        publish()
      }
    }
    .onChange(of: focusRevision) {
      if let index = all.firstIndex(where: { $0.date >= focus }) {
        viewport.center(on: index)
        publish()
      }
    }
  }

  /// `offset` is the index of `d[0]` in `all`, so averages can look back before the visible range.
  func draw(_ context: GraphicsContext, _ size: CGSize, _ d: [Candle], hover: Int? = nil, offset: Int = 0) {
    guard let first = d.first, let last = d.last else { return }
    let w = max(1, size.width - 64)
    let h = max(10, size.height - 24)
    var subs: [String] = []
    for layer in layers {
      let pane = layer["pane"].string
      if pane != "main", !subs.contains(pane) { subs.append(pane) }
    }
    // Series without any volume (MSCI indices publish none) get no volume pane; price takes its space.
    let hasVolume = all.contains { $0.v > 0 }
    let volumeShare = subs.isEmpty ? 0.19 : 0.14
    let bottom =
      h * ((subs.isEmpty ? 0.76 : max(0.42, 0.62 - 0.05 * Double(subs.count))) + (hasVolume ? 0 : volumeShare))
    let volH = hasVolume ? h * volumeShare : 0
    let subTop = bottom + volH + 10
    let step = w / Double(d.count)
    let dates = d.map(\.date)
    var byDate = [String: Int]()
    for (n, date) in dates.enumerated() {
      byDate[date] = n
    }
    func index(_ date: String) -> Int {
      if let n = byDate[date] {
        return n
      }
      var l = 0
      var r = dates.count
      while l < r {
        let mid = (l + r) / 2
        if dates[mid] < date {
          l = mid + 1
        } else {
          r = mid
        }
      }
      return min(d.count - 1, l)
    }
    func x(_ date: String) -> Double {
      (Double(index(date)) + 0.5) * step
    }
    func visible(_ v: J) -> Bool {
      if !v["time"].string.isEmpty {
        return v["time"].string >= first.date && v["time"].string <= last.date
      }
      if !v["t1"].string.isEmpty {
        return v["t2"].string >= first.date && v["t1"].string <= last.date
      }
      return true
    }
    let selected = layers.map { ($0, $0["data"].array.filter(visible)) }
    var lo = d.map(\.l).min()!
    var hi = d.map(\.h).max()!
    for (l, points) in selected
    where l["pane"].string == "main" && l["type"].string != "hprofile" && !l["style"]["noscale"].flag {
      for p in points {
        for k in ["value", "low", "high"] {
          if let v = p[k].number {
            lo = min(lo, v)
            hi = max(hi, v)
          }
        }
      }
    }
    // Price axis: linear, or logarithmic when every value is positive.
    let useLog = logScale && lo > 0
    func fwd(_ v: Double) -> Double { useLog ? log(max(v, 1e-9)) : v }
    func inv(_ t: Double) -> Double { useLog ? exp(t) : t }
    var tlo = fwd(lo)
    var thi = fwd(hi)
    let spread = max(thi - tlo, useLog ? 0.002 : max(abs(hi) * 0.002, 0.001))
    tlo -= spread * 0.05
    thi += spread * 0.07
    lo = inv(tlo)
    hi = inv(thi)
    func py(_ v: Double) -> Double {
      bottom * (1 - (fwd(v) - tlo) / (thi - tlo))
    }
    // [ui.chart]: Bloomberg-style hollow white up candles and solid blue down candles on black,
    // or the quote colours of [ui] when candles = "quote".
    let quote = m.chart["candles"].string == "quote"
    let up = quote ? m.color("up_color") : m.chartColor("candle_up", "#FFFFFF")
    let down = quote ? m.color("down_color") : m.chartColor("candle_down", "#1F7BFF")
    let canvas = m.chartColor("background", "#000000")
    let grid = m.chartColor("grid", "#3A3A3A")
    let axis = m.chartColor("axis", "#C8C8C8")
    let rise = m.chartTrend(up: true)
    let fall = m.chartTrend(up: false)
    let volumeTint = m.chartColor("volume", "#7D8FAF").opacity(m.chartNumber("volume_alpha", 0.85))
    let zoneAlpha = m.chartNumber("zone_alpha", 0.16)
    let ink = m.chartColor("text", "#F2F2F2")
    let volumeHigh = m.chartColor("volume_high", "#4A5A78")
    // Volume average over the whole series, so the first visible bars already have one.
    let maWindow = max(1, Int(m.chartNumber("volume_ma", 50)))
    let spikeRatio = m.chartNumber("volume_spike", 1.5)
    var prefix = [0.0]
    prefix.reserveCapacity(all.count + 1)
    for c in all { prefix.append(prefix[prefix.count - 1] + c.v) }
    func volumeAverage(_ i: Int) -> Double? {
      guard i >= maWindow - 1, i < all.count else { return nil }
      return (prefix[i + 1] - prefix[i + 1 - maWindow]) / Double(maWindow)
    }
    let cursor = min(d.count - 1, max(0, hover ?? d.count - 1))
    func short(_ v: Double) -> String {
      abs(v) >= 100_000 ? v.formatted(.number.notation(.compactName)) : String(format: "%.2f", v)
    }
    func color(_ n: Int) -> Color {
      m.chartPalette(n)
    }
    func stroke(
      _ a: CGPoint, _ b: CGPoint, _ tint: Color, _ width: Double = 1, _ dash: Bool = false
    ) {
      var p = Path()
      p.move(to: a)
      p.addLine(to: b)
      context.stroke(
        p, with: .color(tint), style: .init(lineWidth: width, dash: dash ? [4, 3] : []))
    }
    func label(
      _ text: String, _ x: Double, _ y: Double, _ tint: Color? = nil,
      _ anchor: UnitPoint = .leading
    ) {
      context.draw(
        Text(text).font(.system(size: 10, design: .monospaced)).foregroundColor(tint ?? axis),
        at: .init(x: x, y: y), anchor: anchor)
    }
    func gridLine(_ a: CGPoint, _ b: CGPoint) {
      var p = Path()
      p.move(to: a)
      p.addLine(to: b)
      context.stroke(p, with: .color(grid), style: .init(lineWidth: 0.6, dash: [2, 3]))
    }
    for n in 0...4 {
      let y = bottom * Double(n) / 4
      gridLine(.init(x: 0, y: y), .init(x: w, y: y))
      label(String(format: "%.2f", inv(thi - (thi - tlo) * Double(n) / 4)), w + 4, y)
    }
    // Vertical grid at the dated ticks of the time axis.
    let ticks = (0...5).map { k in (d.count - 1) * k / 5 }
    for n in ticks.dropFirst().dropLast() {
      gridLine(.init(x: (Double(n) + 0.5) * step, y: 0), .init(x: (Double(n) + 0.5) * step, y: h))
    }
    for (n, item) in selected.enumerated() where item.0["type"].string == "bgzone" {
      let (l, points) = item
      let stages = m.chartValue("stage_zones").array.map(\.string)
      let role = m.layerRoleKeys(l["id"].string).first ?? ""
      for p in points {
        let group = Int(p["group"].number ?? 0)
        let tint: Color
        if role == "stage_zones", group >= 1, group <= stages.count {
          tint = Color(hex: stages[group - 1])
        } else if m.chartRole(role).isEmpty {
          tint = color(group)
        } else {
          tint = m.layerColor(l, index: n)
        }
        // A weekly zone covers the whole week: from the bar after the prior week's last day.
        var left = x(p["t1"].string)
        if !p["from"].string.isEmpty {
          let from = p["from"].string
          var n = index(from)
          if n < dates.count && dates[n] <= from { n += 1 }
          left = min(left, (Double(n) + 0.5) * step)
        }
        context.fill(
          Path(
            CGRect(
              x: left - step / 2, y: 0,
              width: max(step, x(p["t2"].string) - left + step), height: bottom)),
          with: .color(tint.opacity(zoneAlpha)))
      }
    }
    let maxVol = max(1, d.map(\.v).max() ?? 1)
    for (n, b) in d.enumerated() {
      let px = (Double(n) + 0.5) * step
      let rising = b.c >= b.o
      let tint = rising ? up : down
      stroke(.init(x: px, y: py(b.h)), .init(x: px, y: py(b.l)), tint, min(1, step))
      let bw = max(0.6, step * 0.65)
      let candleBody = CGRect(
        x: px - bw / 2, y: min(py(b.o), py(b.c)), width: bw, height: max(1, abs(py(b.o) - py(b.c))))
      if rising && !quote && bw >= 3 {
        // Hollow up candle: clear the wick inside the body, then outline it.
        context.fill(Path(candleBody), with: .color(canvas))
        context.stroke(Path(candleBody.insetBy(dx: 0.5, dy: 0.5)), with: .color(tint), lineWidth: 1)
      } else {
        context.fill(Path(candleBody), with: .color(tint))
      }
      guard hasVolume else { continue }
      let vh = volH * b.v / maxVol
      let spike = volumeAverage(offset + n).map { b.v > spikeRatio * $0 } ?? false
      context.fill(
        Path(CGRect(x: px - bw / 2, y: bottom + volH - vh + 5, width: bw, height: vh)),
        with: .color(quote ? tint.opacity(spike ? 0.85 : 0.4) : spike ? volumeHigh : volumeTint))
    }
    // Volume pane: its own separator, scale and average line.
    if hasVolume {
      stroke(.init(x: 0, y: bottom + 2), .init(x: w, y: bottom + 2), grid, 0.8)
      label(maxVol.formatted(.number.notation(.compactName)), w + 4, bottom + 12)
    }
    var averagePath = Path()
    var averageStarted = false
    for n in d.indices where hasVolume {
      guard let a = volumeAverage(offset + n) else { continue }
      let pt = CGPoint(x: (Double(n) + 0.5) * step, y: bottom + volH + 5 - volH * min(a, maxVol) / maxVol)
      if averageStarted { averagePath.addLine(to: pt) } else { averagePath.move(to: pt) }
      averageStarted = true
    }
    context.stroke(averagePath, with: .color(ink.opacity(0.75)), lineWidth: 1)
    for (n, pane) in subs.enumerated() {
      let height = max(1, (h - subTop) / Double(subs.count))
      let top = subTop + Double(n) * height
      stroke(.init(x: 0, y: top), .init(x: w, y: top), grid, 0.8)
      let values = selected.filter { $0.0["pane"].string == pane }.flatMap {
        $0.1.compactMap { $0["value"].number }
      }
      if let v = values.max() {
        label(String(format: "%.2f", v), w + 4, top + 6)
      }
    }
    let bounds = subs.reduce(into: [String: (Double, Double)]()) { dict, pane in
      let values = selected.filter { $0.0["pane"].string == pane }.flatMap {
        $0.1.compactMap { $0["value"].number }
      }
      dict[pane] = (min(0, values.min() ?? 0), max(0, values.max() ?? 1))
    }
    var tags: [(y: Double, text: String, tint: Color)] = []
    // Right-axis tags: each line's latest visible value, plus the latest close.
    var axisTags: [(y: Double, text: String, fill: Color, top: Double, bottom: Double)] = []
    // In-chart legend: each line's value at the cursor, one row per pane.
    var legend: [String: [(String, Color)]] = [:]
    let cursorDate = d[cursor].date
    // Right ends of the flag rows at the top of the price pane, so flags never overlap.
    var flagEnds: [Double] = []
    for (n, item) in selected.enumerated() {
      let (l, ps) = item
      let k = l["id"].string
      let typ = l["type"].string
      let pane = l["pane"].string
      let tint = m.layerColor(l, index: n)
        .opacity(highlights.isEmpty || highlights.contains(k) ? 0.98 : 0.22)
      let width = (l["style"]["width"].number ?? 1.35) + (highlights.contains(k) ? 1.6 : 0)
      func y(_ v: Double) -> Double {
        if let b = bounds[pane], let i = subs.firstIndex(of: pane) {
          let sh = (h - subTop) / Double(subs.count)
          return subTop + Double(i) * sh + 3 + (sh - 6)
            * (1 - (v - b.0) / max(0.00000001, b.1 - b.0))
        }
        return py(v)
      }
      if typ == "line" || typ == "histogram" {
        let paneTop = pane == "main" ? 0.0 : subTop + Double(subs.firstIndex(of: pane) ?? 0) * (h - subTop) / Double(max(1, subs.count))
        let paneBottom = pane == "main" ? bottom : paneTop + (h - subTop) / Double(max(1, subs.count))
        let plain = m.layerColor(l, index: n)
        if let v = ps.first(where: { $0["time"].string == cursorDate })?["value"].number {
          var name = l["label"].string
          if name.count > 16 { name = String(name.prefix(15)) + "…" }
          legend[pane, default: []].append((name + " " + short(v), plain))
        }
        if typ == "line", highlights.isEmpty || highlights.contains(k), let v = ps.last?["value"].number {
          axisTags.append((y(v), short(v), plain, paneTop, paneBottom))
        }
      }
      switch typ {
      case "line", "histogram":
        var path = Path()
        for (j, p) in ps.enumerated() {
          let px = x(p["time"].string)
          let v = p["value"].number ?? 0
          let pt = CGPoint(x: px, y: y(v))
          if typ == "histogram" {
            stroke(.init(x: px, y: y(0)), pt, (v >= 0 ? rise : fall).opacity(0.5), max(0.6, step * 0.55))
          } else if j == 0 {
            path.move(to: pt)
          } else {
            path.addLine(to: pt)
          }
        }
        if typ == "line" {
          context.stroke(path, with: .color(tint), lineWidth: width)
        }
      case "hline":
        if let v = ps.first?["value"].number {
          let tag = l["style"]["tag"].string
          if pane == "main", v > hi || v < lo {
            // Reference prices outside the visible range: mark the edge instead of rescaling.
            // Edge labels join the tag list so several of them do not overlap.
            if !tag.isEmpty { tags.append((v > hi ? 24 : bottom - 22, (v > hi ? "↑ " : "↓ ") + tag, tint)) }
          } else {
            // Ladder levels carry how many methods agree: 1 thin dashed and dimmed, 2 solid, 3 or more thick.
            let strength = l["style"]["strength"].number.map { Int($0) }
            let lineWidth = strength.map { ($0 >= 3 ? 2.2 : $0 == 2 ? 1.4 : 1.0) + (highlights.contains(k) ? 1.2 : 0) } ?? width
            stroke(
              .init(x: 0, y: y(v)), .init(x: w, y: y(v)), strength == 1 ? tint.opacity(0.6) : tint, lineWidth,
              strength.map { $0 <= 1 } ?? true)
            if !tag.isEmpty { tags.append((y(v) - 7, tag, tint)) }
          }
        }
      case "vline":
        for p in ps {
          let px = x(p["time"].string)
          stroke(.init(x: px, y: 1), .init(x: px, y: bottom), tint, 1, true)
          label(p["text"].string, px + 2, 9, tint)
        }
      case "band":
        var path = Path()
        for (j, p) in ps.enumerated() {
          let pt = CGPoint(x: x(p["time"].string), y: y(p["high"].number ?? 0))
          if j == 0 {
            path.move(to: pt)
          } else {
            path.addLine(to: pt)
          }
        }
        for p in ps.reversed() {
          path.addLine(to: .init(x: x(p["time"].string), y: y(p["low"].number ?? 0)))
        }
        path.closeSubpath()
        context.fill(path, with: .color(tint.opacity(0.12)))
      case "box", "polyline":
        for p in ps {
          let a = CGPoint(x: x(p["t1"].string), y: y(p["low"].number ?? 0))
          let b = CGPoint(x: x(p["t2"].string), y: y(p["high"].number ?? 0))
          let dashed = p["dashed"].flag
          if typ == "box" {
            let rect = CGRect(
              x: min(a.x, b.x), y: min(a.y, b.y), width: max(1, abs(a.x - b.x)),
              height: max(1, abs(a.y - b.y)))
            let path = Path(rect)
            context.fill(path, with: .color(tint.opacity(0.14)))
            context.stroke(
              path, with: .color(tint), style: .init(lineWidth: width, dash: dashed ? [4, 3] : []))
          } else {
            stroke(a, b, tint, width, dashed)
          }
        }
      case "marker":
        for p in ps {
          let px = x(p["time"].string)
          let yy = y(p["value"].number ?? 0)
          if p["buy"].empty, pane == "main" {
            // State changes (阶段 1→2) sit as flags along the top of the price pane, clear of the candles,
            // with a dotted leader to the bar. The border takes the colour of the stage entered.
            let text = p["text"].string
            let stages = m.chartValue("stage_zones").array.map(\.string)
            let target = text.last.flatMap { Int(String($0)) }
            let edge = target.flatMap { $0 >= 1 && $0 <= stages.count ? Color(hex: stages[$0 - 1]) : nil } ?? tint
            let t = context.resolve(
              Text(text).font(.system(size: 10, weight: .semibold, design: .monospaced)).foregroundColor(ink))
            let sz = t.measure(in: CGSize(width: 200, height: 20))
            let left = min(max(0, px - sz.width / 2 - 4), w - sz.width - 8)
            var row = 0
            while row < flagEnds.count, flagEnds[row] > left - 4 { row += 1 }
            if row == flagEnds.count { flagEnds.append(0) }
            flagEnds[row] = left + sz.width + 8
            let box = CGRect(x: left, y: 30 + Double(row) * 18, width: sz.width + 8, height: sz.height + 4)
            if yy > box.maxY + 2 {
              var leader = Path()
              leader.move(to: .init(x: px, y: box.maxY))
              leader.addLine(to: .init(x: px, y: yy - 3))
              context.stroke(leader, with: .color(edge.opacity(0.8)), style: .init(lineWidth: 0.8, dash: [2, 2]))
            }
            context.fill(Path(roundedRect: box, cornerRadius: 3), with: .color(canvas))
            context.fill(Path(roundedRect: box, cornerRadius: 3), with: .color(edge.opacity(0.14)))
            context.stroke(Path(roundedRect: box, cornerRadius: 3), with: .color(edge), lineWidth: 1.2)
            context.draw(t, at: CGPoint(x: box.midX, y: box.midY), anchor: .center)
            context.fill(Path(ellipseIn: CGRect(x: px - 2.5, y: yy - 2.5, width: 5, height: 5)), with: .color(edge))
            continue
          }
          // Buy and sell marks carry rising / falling meaning; other marks keep the layer colour.
          let base = p["buy"].empty ? tint : m.chartTrend(up: p["buy"].flag)
          let t = base.opacity(p["dashed"].flag ? 0.55 : 1)
          context.fill(
            Path(ellipseIn: CGRect(x: px - 2, y: yy - 2, width: 4, height: 4)), with: .color(t))
          label(p["text"].string, px, yy + (p["buy"].flag ? 9 : -8), t, .center)
        }
      case "hprofile":
        let mx = ps.compactMap { $0["value"].number }.max() ?? 1
        for p in ps {
          let a = py(p["high"].number ?? 0)
          let b = py(p["low"].number ?? 0)
          let len = w * 0.26 * (p["value"].number ?? 0) / max(mx, 1)
          let top = max(0, a)
          let bot = min(bottom, b)
          if bot > top {
            context.fill(
              Path(CGRect(x: w - len, y: top, width: len, height: max(0.5, bot - top))),
              with: .color(tint.opacity(0.28)))
          }
        }
      default: break
      }
    }
    // Keep labels of nearby reference lines from overlapping.
    tags.sort { $0.y < $1.y }
    for i in tags.indices.dropFirst() where tags[i].y - tags[i - 1].y < 12 {
      tags[i].y = tags[i - 1].y + 12
    }
    for t in tags {
      let text = context.resolve(
        Text(t.text).font(.system(size: 10, design: .monospaced)).foregroundColor(t.tint))
      let size = text.measure(in: CGSize(width: w, height: 20))
      context.fill(
        Path(roundedRect: CGRect(x: 2, y: t.y - size.height / 2 - 1, width: size.width + 4, height: size.height + 2),
             cornerRadius: 2),
        with: .color(canvas.opacity(0.85)))
      context.draw(text, at: .init(x: 4, y: t.y), anchor: .leading)
    }
    // Events along the bottom of the price pane: E for earnings, A for anchors.
    let pill = m.chartColor("pill", "#FB8B1E")
    var hovered: [String] = []
    for mark in marks where mark.date >= first.date && mark.date <= last.date {
      let n = index(mark.date)
      let px = (Double(n) + 0.5) * step
      let tint = mark.kind == "earning" ? pill : ink.opacity(0.75)
      context.fill(Path(ellipseIn: CGRect(x: px - 6, y: bottom - 16, width: 12, height: 12)), with: .color(tint))
      context.draw(
        Text(mark.kind == "earning" ? "E" : "A").font(.system(size: 8, weight: .bold)).foregroundColor(canvas),
        at: CGPoint(x: px, y: bottom - 10))
      if n == cursor { hovered.append(mark.text) }
    }
    func legendRow(_ items: [(String, Color)], at top: Double) {
      var xx = 4.0
      for (text, tint) in items {
        let t = context.resolve(
          Text(text).font(.system(size: 10, weight: .medium, design: .monospaced)).foregroundColor(tint))
        let sz = t.measure(in: CGSize(width: w, height: 20))
        guard xx + sz.width < w - 4 else { break }
        context.fill(
          Path(roundedRect: CGRect(x: xx - 2, y: top - sz.height / 2 - 1, width: sz.width + 4, height: sz.height + 2),
               cornerRadius: 2),
          with: .color(canvas.opacity(0.85)))
        context.draw(t, at: CGPoint(x: xx, y: top), anchor: .leading)
        xx += sz.width + 12
      }
    }
    legendRow((legend["main"] ?? []) + hovered.map { ($0, pill) }, at: 9)
    var volumeItems = [("量 " + d[cursor].v.formatted(.number.notation(.compactName)), ink.opacity(0.8))]
    if let a = volumeAverage(offset + cursor) {
      volumeItems.append(("均量\(maWindow) " + a.formatted(.number.notation(.compactName)), ink.opacity(0.8)))
    }
    if hasVolume { legendRow(volumeItems, at: bottom + 12) }
    for (n, pane) in subs.enumerated() {
      legendRow(legend[pane] ?? [], at: subTop + Double(n) * (h - subTop) / Double(subs.count) + 9)
    }
    // ⇧-drag ruler: price change, percentage and bars; against the invalidation price, risk and R multiple.
    if let span = ruler {
      let ya = min(max(Double(span.0.y), 0), bottom), yb = min(max(Double(span.1.y), 0), bottom)
      let p0 = inv(thi - (thi - tlo) * ya / bottom), p1 = inv(thi - (thi - tlo) * yb / bottom)
      let i0 = min(d.count - 1, max(0, Int(Double(span.0.x) / step)))
      let i1 = min(d.count - 1, max(0, Int(Double(span.1.x) / step)))
      // A highlighter colour used nowhere else on the chart, so the ruler never reads as a candle.
      let tint = m.chartColor("ruler", "#F2B705")
      let rect = CGRect(
        x: min(Double(span.0.x), Double(span.1.x)), y: min(ya, yb),
        width: abs(Double(span.1.x - span.0.x)), height: abs(yb - ya))
      context.fill(Path(rect), with: .color(tint.opacity(0.16)))
      context.stroke(Path(rect), with: .color(tint), style: .init(lineWidth: 1.2, dash: [5, 3]))
      stroke(.init(x: Double(span.0.x), y: ya), .init(x: Double(span.1.x), y: yb), ink, 1.2)
      for point in [CGPoint(x: Double(span.0.x), y: ya), CGPoint(x: Double(span.1.x), y: yb)] {
        context.fill(Path(ellipseIn: CGRect(x: point.x - 3, y: point.y - 3, width: 6, height: 6)), with: .color(ink))
      }
      let change = p1 - p0
      let sign = change >= 0 ? "+" : ""
      var lines = [
        (change >= 0 ? "▲ " : "▼ ") + sign + String(format: "%.2f", change) + "（" + sign
          + String(format: "%.2f", p0 == 0 ? 0 : change / p0 * 100)
          + "%）· \(abs(i1 - i0)) 根"
      ]
      if let stop, p0 > stop, change > 0 {
        let risk = p0 - stop
        lines.append(
          "距失效价 " + String(format: "%.2f", risk / p0 * 100) + "% · R " + String(format: "%.1f", change / risk))
      }
      let t = context.resolve(
        Text(lines.joined(separator: "\n")).font(.system(size: 10.5, weight: .semibold, design: .monospaced))
          .foregroundColor(canvas))
      let sz = t.measure(in: CGSize(width: 320, height: 60))
      let box = CGRect(
        x: min(max(0, Double(span.1.x) + 8), w - sz.width - 10),
        y: min(max(0, yb - sz.height - 12), bottom - sz.height - 6), width: sz.width + 10, height: sz.height + 6)
      context.fill(Path(roundedRect: box, cornerRadius: 3), with: .color(ink))
      context.stroke(Path(roundedRect: box, cornerRadius: 3), with: .color(tint), lineWidth: 1.5)
      context.draw(t, at: CGPoint(x: box.midX, y: box.midY), anchor: .center)
    }
    var dated = Set<Int>()
    for (k, n) in ticks.enumerated() where dated.insert(n).inserted {
      let anchor: UnitPoint = k == 0 ? .leading : k == ticks.count - 1 ? .trailing : .center
      label(d[n].date, min(w, max(0, (Double(n) + 0.5) * step)), size.height - 9, nil, anchor)
    }
    if !focus.isEmpty, focus >= first.date, focus <= last.date {
      stroke(.init(x: x(focus), y: 0), .init(x: x(focus), y: h), pill, 1.5, true)
    }
    // Latest close and each line's latest value on the right axis; tags in a pane push apart
    // so none overlaps, and stay inside their pane.
    if last.c >= lo, last.c <= hi {
      axisTags.append((py(last.c), String(format: "%.2f", last.c), m.chartColor("last", "#FFFFFF"), 0, bottom))
    }
    axisTags.sort { $0.y < $1.y }
    for i in axisTags.indices.dropFirst() where axisTags[i].top == axisTags[i - 1].top
      && axisTags[i].y - axisTags[i - 1].y < 15
    {
      axisTags[i].y = axisTags[i - 1].y + 15
    }
    for tag in axisTags where tag.y >= tag.top && tag.y <= tag.bottom + 8 {
      let t = context.resolve(
        Text(tag.text).font(.system(size: 10, weight: .semibold, design: .monospaced)).foregroundColor(canvas))
      let sz = t.measure(in: CGSize(width: 220, height: 20))
      let rect = CGRect(x: w + 1, y: tag.y - sz.height / 2 - 2, width: max(62, sz.width + 8), height: sz.height + 4)
      context.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(tag.fill))
      context.draw(t, at: CGPoint(x: rect.midX, y: rect.midY), anchor: .center)
    }
    // Crosshair: value at the pointer on the right axis, its date on the bottom axis.
    if crosshair, let hy = hoverY.map(Double.init), let hi = hover, hi < d.count {
      let ground = pill
      func tag(_ text: String, right: Bool, at position: Double) {
        let t = context.resolve(
          Text(text).font(.system(size: 10.5, weight: .semibold, design: .monospaced)).foregroundColor(canvas))
        let sz = t.measure(in: CGSize(width: 220, height: 20))
        let rect =
          right
          ? CGRect(x: w + 1, y: position - sz.height / 2 - 2, width: max(62, sz.width + 8), height: sz.height + 4)
          : CGRect(
            x: min(max(0, position - sz.width / 2 - 4), max(0, w - sz.width - 8)), y: size.height - 18,
            width: sz.width + 8, height: sz.height + 4)
        context.fill(Path(roundedRect: rect, cornerRadius: 3), with: .color(ground))
        context.draw(t, at: CGPoint(x: rect.midX, y: rect.midY), anchor: .center)
      }
      var value: String?
      if hy <= bottom {
        value = String(format: "%.2f", inv(thi - (thi - tlo) * hy / bottom))
      } else if hasVolume, hy >= bottom + 5, hy <= bottom + volH + 5 {
        value = (maxVol * (bottom + volH + 5 - hy) / volH).formatted(.number.notation(.compactName))
      } else {
        let sh = (h - subTop) / Double(max(1, subs.count))
        for (n, pane) in subs.enumerated() {
          let top = subTop + Double(n) * sh
          if hy >= top, hy <= top + sh, let b = bounds[pane] {
            value = String(format: "%.2f", b.0 + (b.1 - b.0) * (1 - (hy - top - 3) / max(1, sh - 6)))
          }
        }
      }
      if let value { tag(value, right: true, at: min(max(hy, 8), h)) }
      tag(crosshairDate(d[hi].date), right: false, at: (Double(hi) + 0.5) * step)
    }
  }

  /// 2026-09-23 → 2026/09/23(三)
  func crosshairDate(_ day: String) -> String {
    guard let date = parseDay(day) else { return day }
    let names = ["日", "一", "二", "三", "四", "五", "六"]
    let weekday = Calendar(identifier: .gregorian).component(.weekday, from: date)
    return day.replacingOccurrences(of: "-", with: "/") + "(" + names[(weekday - 1) % 7] + ")"
  }
}
