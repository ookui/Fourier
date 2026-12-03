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

struct PriceChart: View {
  @EnvironmentObject var m: Model
  let all: [Candle], layers: [J], count: Int, focus: String, highlights: Set<String>
  var focusRevision = 0
  var seriesKey = ""
  var onPick: ((String) -> Void)?
  @ViewState private var hoverFraction: Double?
  @ViewState private var hoverY: CGFloat?
  @ViewState private var viewport = ChartViewport()

  func initialViewport() -> ChartViewport {
    var next = ChartViewport()
    let index = focus.isEmpty ? nil : all.firstIndex { $0.date >= focus }
    next.reset(total: all.count, preset: count, focus: index)
    return next
  }

  var body: some View {
    let view = viewport.total == all.count ? viewport : initialViewport()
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
          Button { viewport = initialViewport() } label: { Image(systemName: "arrow.counterclockwise") }
            .buttonStyle(.borderless).help("恢复所选日期范围").accessibilityLabel("恢复所选日期范围")
        }.font(.caption.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.65)
        GeometryReader { g in
          let width = max(1, g.size.width - 64)
          let step = width / Double(data.count)
          ZStack(alignment: .topLeading) {
            Canvas { ctx, size in draw(ctx, size, data) }
            if let yy = hoverY, yy < g.size.height - 20 {
              Path { p in
                p.move(to: .init(x: 0, y: yy))
                p.addLine(to: .init(x: width, y: yy))
              }.stroke(.secondary.opacity(0.52), style: .init(lineWidth: 0.8, dash: [3, 3]))
            }
            if let h = hover, h < data.count {
              Path { p in
                let x = (Double(h) + 0.5) * step
                p.move(to: .init(x: x, y: 0))
                p.addLine(to: .init(x: x, y: g.size.height - 20))
              }.stroke(.secondary.opacity(0.7), style: .init(lineWidth: 0.8, dash: [3, 3]))
            }
            ChartInput(zoom: { scale, anchor in
              viewport.zoom(by: scale, at: anchor, minimum: Int(m.home["ui"]["min_bars"].number ?? 8))
            }, pan: { viewport.pan(byFraction: $0) }, hover: { p in
              hoverY = p?.y
              hoverFraction = p.map { $0.x / width }
            }, pick: { x in
              onPick?(data[min(data.count - 1, max(0, Int(x / step)))].date)
            })
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("股价图")
            .accessibilityValue("\(data.first!.date) 至 \(data.last!.date)，\(data.count) 根 K 线")
            .padding(.trailing, 64)
          }
        }
      }
    }.accessibilityLabel("K 线图，\(data.first?.date ?? "") 至 \(data.last?.date ?? "")")
    .onAppear { viewport = initialViewport() }
    .onChange(of: count) { viewport = initialViewport() }
    .onChange(of: seriesKey) { viewport = initialViewport(); hoverFraction = nil }
    .onChange(of: all.count) { old, new in
      if old == 0 || viewport.total == 0 { viewport = initialViewport() }
      else { viewport.resize(total: new) }
    }
    .onChange(of: focusRevision) {
      if let index = all.firstIndex(where: { $0.date >= focus }) { viewport.center(on: index) }
    }
  }

  func draw(_ context: GraphicsContext, _ size: CGSize, _ d: [Candle]) {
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
    for (l, points) in selected where l["pane"].string == "main" && l["type"].string != "hprofile" {
      for p in points {
        for k in ["value", "low", "high"] {
          if let v = p[k].number {
            lo = min(lo, v)
            hi = max(hi, v)
          }
        }
      }
    }
    let spread = max(hi - lo, max(abs(hi) * 0.002, 0.001))
    lo -= spread * 0.05
    hi += spread * 0.07
    func py(_ v: Double) -> Double {
      bottom * (1 - (v - lo) / (hi - lo))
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
      label(String(format: "%.2f", hi - (hi - lo) * Double(n) / 4), w + 4, y)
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
    for (n, item) in selected.enumerated() {
      let (l, ps) = item
      let k = l["id"].string
      let typ = l["type"].string
      let pane = l["pane"].string
      let tint = color(Int(l["style"]["colorIndex"].number ?? Double(n))).opacity(
        highlights.isEmpty || highlights.contains(k) ? 0.98 : 0.22)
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
          stroke(.init(x: 0, y: y(v)), .init(x: w, y: y(v)), tint, width, true)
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
    for (n, anchor) in [(0, UnitPoint.leading), (d.count / 2, .center), (d.count - 1, .trailing)] {
      label(
        d[n].date, min(w, max(0, (Double(n) + 0.5) * step)), size.height - 9, .secondary, anchor)
    }
    if !focus.isEmpty, focus >= first.date, focus <= last.date {
      stroke(.init(x: x(focus), y: 0), .init(x: x(focus), y: h), m.accent, 1.5, true)
    }
  }
}
