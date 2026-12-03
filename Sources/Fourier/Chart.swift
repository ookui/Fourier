import SwiftUI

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
  /// Crosshair mode: a click on the chart shows the pointer's value and date on the axes.
  @ViewState private var crosshair = false
  @ViewState private var hoverFraction: Double?
  @ViewState private var hoverY: CGFloat?
  @ViewState private var viewport = ChartViewport()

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
          Text(b.date).fontWeight(.semibold)
          ForEach([("开", b.o), ("高", b.h), ("低", b.l), ("收", b.c)], id: \.0) { k, v in
            Text(k + " " + String(format: "%.2f", v))
          }
          Text("量 " + b.v.formatted(.number.notation(.compactName))).foregroundStyle(.secondary)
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
          ZStack(alignment: .topLeading) {
            Canvas { ctx, size in draw(ctx, size, data, hover: hover) }
            if let yy = hoverY, yy < g.size.height - 20 {
              Path { p in
                p.move(to: .init(x: 0, y: yy))
                p.addLine(to: .init(x: width, y: yy))
              }.stroke(
                Color.primary.opacity(crosshair ? 0.55 : 0.3),
                style: .init(lineWidth: crosshair ? 0.9 : 0.8, dash: crosshair ? [] : [3, 3]))
            }
            if let h = hover, h < data.count {
              Path { p in
                let x = (Double(h) + 0.5) * step
                p.move(to: .init(x: x, y: 0))
                p.addLine(to: .init(x: x, y: g.size.height - 20))
              }.stroke(
                Color.primary.opacity(crosshair ? 0.55 : 0.4),
                style: .init(lineWidth: crosshair ? 0.9 : 0.8, dash: crosshair ? [] : [3, 3]))
            }
            ChartInput(zoom: { scale, anchor in
              viewport.zoom(by: scale, at: anchor, minimum: Int(m.home["ui"]["min_bars"].number ?? 8))
              publish()
            }, pan: { viewport.pan(byFraction: $0); publish() }, hover: { p in
              hoverY = p?.y
              hoverFraction = p.map { $0.x / width }
            }, pick: { x in
              if picking {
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
            })
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("股价图。单击开关十字光标，上下方向键缩放")
            .accessibilityValue("\(data.first!.date) 至 \(data.last!.date)，\(data.count) 根 K 线")
            .padding(.trailing, 64)
          }
        }
      }
    }.accessibilityLabel("K 线图，\(data.first?.date ?? "") 至 \(data.last?.date ?? "")")
    .onAppear { apply(initialViewport()) }
    .onChange(of: rangeID) { apply(presetViewport()) }
    .onChange(of: seriesKey) { hoverFraction = nil }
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

  func draw(_ context: GraphicsContext, _ size: CGSize, _ d: [Candle], hover: Int? = nil) {
    guard let first = d.first, let last = d.last else { return }
    let w = max(1, size.width - 64)
    let h = max(10, size.height - 24)
    var subs: [String] = []
    for layer in layers {
      let pane = layer["pane"].string
      if pane != "main", !subs.contains(pane) { subs.append(pane) }
    }
    let bottom = h * (subs.isEmpty ? 0.80 : max(0.45, 0.67 - 0.05 * Double(subs.count)))
    let volH = h * (subs.isEmpty ? 0.16 : 0.10)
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
    let up = m.color("up_color")
    let down = m.color("down_color")
    let palette = m.home["ui"]["palette"].array.map { Color(hex: $0.string) }
    func color(_ n: Int) -> Color {
      palette.isEmpty ? m.accent : palette[n % palette.count]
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
      _ text: String, _ x: Double, _ y: Double, _ tint: Color = .secondary,
      _ anchor: UnitPoint = .leading
    ) {
      context.draw(
        Text(text).font(.system(size: 10, design: .monospaced)).foregroundColor(tint),
        at: .init(x: x, y: y), anchor: anchor)
    }
    for n in 0...4 {
      let y = bottom * Double(n) / 4
      stroke(.init(x: 0, y: y), .init(x: w, y: y), .secondary.opacity(0.16), 0.6)
      label(String(format: "%.2f", inv(thi - (thi - tlo) * Double(n) / 4)), w + 4, y)
    }
    for (_, points) in selected.filter({ $0.0["type"].string == "bgzone" }) {
      for p in points {
        let tint = color(Int(p["group"].number ?? 0))
        context.fill(
          Path(
            CGRect(
              x: x(p["t1"].string) - step / 2, y: 0,
              width: max(step, x(p["t2"].string) - x(p["t1"].string) + step), height: bottom)),
          with: .color(tint.opacity(0.09)))
      }
    }
    let maxVol = max(1, d.map(\.v).max() ?? 1)
    for (n, b) in d.enumerated() {
      let px = (Double(n) + 0.5) * step
      let tint = b.c >= b.o ? up : down
      stroke(.init(x: px, y: py(b.h)), .init(x: px, y: py(b.l)), tint, min(1, step))
      let bw = max(0.6, step * 0.65)
      context.fill(
        Path(
          CGRect(
            x: px - bw / 2, y: min(py(b.o), py(b.c)), width: bw,
            height: max(1, abs(py(b.o) - py(b.c))))), with: .color(tint))
      let vh = volH * b.v / maxVol
      context.fill(
        Path(CGRect(x: px - bw / 2, y: bottom + volH - vh + 5, width: bw, height: vh)),
        with: .color(tint.opacity(0.48)))
    }
    for (n, pane) in subs.enumerated() {
      let height = max(1, (h - subTop) / Double(subs.count))
      let top = subTop + Double(n) * height
      stroke(.init(x: 0, y: top), .init(x: w, y: top), .secondary.opacity(0.25), 0.6)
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
    for (n, item) in selected.enumerated() {
      let (l, ps) = item
      let k = l["id"].string
      let typ = l["type"].string
      let pane = l["pane"].string
      let hex = l["style"]["hex"].string
      let tint = (hex.isEmpty ? color(Int(l["style"]["colorIndex"].number ?? Double(n))) : Color(hex: hex))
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
      switch typ {
      case "line", "histogram":
        var path = Path()
        for (j, p) in ps.enumerated() {
          let px = x(p["time"].string)
          let v = p["value"].number ?? 0
          let pt = CGPoint(x: px, y: y(v))
          if typ == "histogram" {
            stroke(.init(x: px, y: y(0)), pt, v >= 0 ? up : down, max(0.6, step * 0.55))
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
            if !tag.isEmpty {
              label((v > hi ? "↑ " : "↓ ") + tag, 4, v > hi ? 8 : bottom - 8, tint)
            }
          } else {
            stroke(.init(x: 0, y: y(v)), .init(x: w, y: y(v)), tint, width, true)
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
        context.fill(path, with: .color(tint.opacity(0.11)))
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
            context.fill(path, with: .color(tint.opacity(0.11)))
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
          let t = tint.opacity(p["dashed"].flag ? 0.55 : 1)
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
        with: .color(Color(nsColor: .controlBackgroundColor).opacity(0.88)))
      context.draw(text, at: .init(x: 4, y: t.y), anchor: .leading)
    }
    for (n, anchor) in [(0, UnitPoint.leading), (d.count / 2, .center), (d.count - 1, .trailing)] {
      label(
        d[n].date, min(w, max(0, (Double(n) + 0.5) * step)), size.height - 9, .secondary, anchor)
    }
    if !focus.isEmpty, focus >= first.date, focus <= last.date {
      stroke(.init(x: x(focus), y: 0), .init(x: x(focus), y: h), m.accent, 1.5, true)
    }
    // Crosshair: value at the pointer on the right axis, its date on the bottom axis.
    if crosshair, let hy = hoverY.map(Double.init), let hi = hover, hi < d.count {
      let ground = m.color("action")
      func tag(_ text: String, right: Bool, at position: Double) {
        let t = context.resolve(
          Text(text).font(.system(size: 10.5, weight: .semibold, design: .monospaced)).foregroundColor(.white))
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
      } else if hy >= bottom + 5, hy <= bottom + volH + 5 {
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
