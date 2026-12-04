import AppKit

// Usage: swift icon.swift <iconset-dir> <bg,c1,c2,c3> [style] [spec-json]
// Spec styles (spec-json from [ui.icon_styles.<style>]): paper (default) · night · teal · single —
//   three harmonic light ribbons (1×, 3×, 5×) twisting on one centre line, with their sum, a soft
//   square wave, drawn through them as one line that is thick on the plateaus and thin on the edges.
// Palette styles (bg,c1,c2,c3): ribbon · prism · rows · lens · halo · square · spectrum · epicycle
func color(_ hex: Substring) -> NSColor {
  let n = UInt32(hex.drop(while: { $0 == "#" }), radix: 16)!
  return NSColor(srgbRed: CGFloat(n >> 16) / 255, green: CGFloat(n >> 8 & 255) / 255, blue: CGFloat(n & 255) / 255, alpha: 1)
}
#if SWIFT_PACKAGE
import TOMLKit
guard CommandLine.arguments.count == 3 else {
  throw NSError(domain: "FourierIcon", code: 1, userInfo: [NSLocalizedDescriptionKey: "用法：FourierIcon tamon.toml Fourier.icns"])
}
let template = try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
let table = try TOMLTable(string: template)
let json = try JSONEncoder().encode(table)
guard let config = try JSONSerialization.jsonObject(with: json) as? [String: Any],
      let ui = config["ui"] as? [String: Any], let colours = ui["icon_colors"] as? [String],
      colours.count == 4, colours.allSatisfy({ $0.range(of: #"^#[0-9a-fA-F]{6}$"#, options: .regularExpression) != nil })
else { throw NSError(domain: "FourierIcon", code: 2, userInfo: [NSLocalizedDescriptionKey: "图标需要四个有效的 #RRGGBB 颜色"]) }
let palette = colours.map { color($0[...]) }
let style = ui["icon_style"] as? String ?? "paper"
let spec = (ui["icon_styles"] as? [String: [String: Any]])?[style]
#else
let palette = CommandLine.arguments[2].split(separator: ",").map(color)
let style = CommandLine.arguments.count > 3 ? CommandLine.arguments[3] : "paper"
/// Spec style parameters, as JSON from [ui.icon_styles.<style>]; nil for palette styles.
let spec: [String: Any]? = {
  guard CommandLine.arguments.count > 4,
    let obj = try? JSONSerialization.jsonObject(with: Data(CommandLine.arguments[4].utf8)) as? [String: Any],
    !obj.isEmpty
  else { return nil }
  return obj
}()
#endif
let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
#if !SWIFT_PACKAGE
let dir = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
#endif
let space = CGColorSpaceCreateDeviceRGB()
let ink = NSColor(srgbRed: 0.16, green: 0.19, blue: 0.25, alpha: 1)

func wave(_ g: CGContext, x0: Double, width: Double, mid: Double, steps: Int = 300, _ f: (Double) -> Double) -> CGMutablePath {
  let p = CGMutablePath()
  for i in 0...steps {
    let x = Double(i) / Double(steps)
    let pt = CGPoint(x: x0 + x * width, y: mid + f(x))
    if i == 0 { p.move(to: pt) } else { p.addLine(to: pt) }
  }
  return p
}

func stroke(_ g: CGContext, _ p: CGPath, _ c: NSColor, _ w: CGFloat) {
  g.addPath(p)
  g.setStrokeColor(c.cgColor)
  g.setLineWidth(w)
  g.setLineCap(.round)
  g.setLineJoin(.round)
  g.strokePath()
}

/// Strokes a path with a horizontal gradient through the three harmonic colours.
func gradientStroke(_ g: CGContext, _ p: CGPath, _ w: CGFloat, from: Double, to: Double) {
  g.saveGState()
  g.addPath(p)
  g.setLineWidth(w)
  g.setLineCap(.round)
  g.setLineJoin(.round)
  g.replacePathWithStrokedPath()
  g.clip()
  let colors = [palette[1].cgColor, palette[2].cgColor, palette[3].cgColor] as CFArray
  g.drawLinearGradient(
    CGGradient(colorsSpace: space, colors: colors, locations: [0.1, 0.5, 0.9])!,
    start: CGPoint(x: from, y: 0), end: CGPoint(x: to, y: 0), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
  g.restoreGState()
}

func draw(_ g: CGContext) {
  let box = CGRect(x: 32, y: 32, width: 448, height: 448)
  if let spec { drawSpec(g, spec, box); return }
  let bg = palette[0]
  let light = (bg.usingColorSpace(.sRGB)?.brightnessComponent ?? 0) > 0.6
  g.saveGState()
  g.addPath(CGPath(roundedRect: box, cornerWidth: 100, cornerHeight: 100, transform: nil))
  g.clip()
  let top = light ? bg.cgColor : bg.blended(withFraction: 0.11, of: .white)!.cgColor
  let bottom = light ? bg.blended(withFraction: 0.07, of: NSColor(srgbRed: 0.2, green: 0.25, blue: 0.35, alpha: 1))!.cgColor : bg.cgColor
  g.drawLinearGradient(
    CGGradient(colorsSpace: space, colors: [top, bottom] as CFArray, locations: [0, 1])!,
    start: CGPoint(x: 256, y: 480), end: CGPoint(x: 256, y: 32), options: [])

  switch style {
  case "synthesis":
    // Faint harmonics behind; their sum drawn once as the signal.
    let x0 = 102.0, w = 308.0, mid = 256.0
    let parts: [(Double, Double)] = [(1, 62), (2, 31), (3, 21)]
    for (j, part) in parts.enumerated() {
      let p = wave(g, x0: x0, width: w, mid: mid) { sin($0 * 2 * .pi * part.0) * part.1 }
      stroke(g, p, palette[j + 1].withAlphaComponent(0.28), 7)
    }
    let sum = wave(g, x0: x0, width: w, mid: mid) { x in
      parts.reduce(0) { $0 + sin(x * 2 * .pi * $1.0) * $1.1 }
    }
    gradientStroke(g, sum, 27, from: x0, to: x0 + w)
  case "weave":
    let x0 = 96.0, w = 320.0, mid = 256.0
    let parts: [(Double, Double, CGFloat)] = [(1, 92, 26), (2, 60, 21), (3, 38, 16)]
    g.setBlendMode(light ? .multiply : .screen)
    for (j, part) in parts.enumerated() {
      let p = wave(g, x0: x0, width: w, mid: mid) { sin($0 * 2 * .pi * part.0) * part.1 }
      stroke(g, p, palette[j + 1].withAlphaComponent(0.9), part.2)
    }
    g.setBlendMode(.normal)
  case "ribbon", "lens", "halo":
    // Superposition: three harmonics on one centre line under a common bell envelope.
    // Each is a filled ribbon whose width follows the envelope, so every end tapers to a point.
    let x0 = 58.0, w = 396.0, mid = 256.0
    let parts: [(freq: Double, amp: Double, width: Double, phase: Double)] =
      style == "lens"
      ? [(1.5, 104, 0, 0), (2.5, 76, 0, 0.0), (3.5, 52, 0, 0.0)]
      : [(1.0, 132, 47, 0), (2.0, 95, 37, 0.0), (3.0, 64, 29, 0.0)]
    func env(_ x: Double) -> Double { pow(sin(.pi * x), 1.25) }
    for j in (0..<3).reversed() {
      let part = parts[j]
      let n = 320
      let shape = CGMutablePath()
      var upper = [CGPoint](), lower = [CGPoint]()
      for i in 0...n {
        let x = Double(i) / Double(n)
        let e = env(x)
        let y = sin(x * 2 * .pi * part.freq + part.phase) * part.amp * e
        if style == "lens" {
          upper.append(CGPoint(x: x0 + x * w, y: mid + y))
          lower.append(CGPoint(x: x0 + x * w, y: mid - y))
        } else {
          let half = part.width / 2 * pow(e, 0.75)
          // Offset along the normal so the ribbon keeps an even width on steep parts.
          let dy = cos(x * 2 * .pi * part.freq + part.phase) * part.amp * e * 2 * .pi * part.freq / w
          let len = sqrt(1 + dy * dy)
          upper.append(CGPoint(x: x0 + x * w - half * dy / len, y: mid + y + half / len))
          lower.append(CGPoint(x: x0 + x * w + half * dy / len, y: mid + y - half / len))
        }
      }
      shape.addLines(between: upper)
      shape.addLines(between: lower.reversed())
      shape.closeSubpath()
      g.addPath(shape)
      g.setFillColor(palette[j + 1].withAlphaComponent(style == "lens" ? 0.55 : 0.92).cgColor)
      g.fillPath()
    }
    if style == "halo" {
      // A thin ink line for the sum of the three, drawn over the ribbons.
      let sum = wave(g, x0: x0, width: w, mid: mid) { x in
        parts.reduce(0) { $0 + sin(x * 2 * .pi * $1.freq + $1.phase) * $1.amp } * env(x) * 0.42
      }
      stroke(g, sum, ink, 9)
    }
  case "prism":
    // One signal enters from the left and splits, like light through a prism, into its harmonics.
    let x0 = 86.0, x1 = 426.0, xs = 222.0, mid = 252.0
    let parts: [(freq: Double, amp: Double, offset: Double, width: CGFloat)] = [
      (1, 24, 98, 22), (2, 17, 0, 21), (3, 12, -98, 20),
    ]
    func smooth(_ t: Double) -> Double { let u = min(1, max(0, t)); return u * u * (3 - 2 * u) }
    // Signal: a calm composite wave that arrives at the split point on the centre line.
    func signalY(_ x: Double) -> Double {
      let t = (xs - x) / (xs - x0)
      return mid + 30 * sin(t * 2 * .pi * 0.75) + 15 * sin(t * 2 * .pi * 2.25)
    }
    let joint = CGPoint(x: xs, y: signalY(xs))
    for j in (0..<3).reversed() {
      let p = CGMutablePath()
      p.move(to: joint)
      for i in 1...240 {
        let u = Double(i) / 240
        let x = xs + (x1 - xs) * u
        let k = smooth(u * 1.6)
        let target = mid + parts[j].offset + sin(u * 2 * .pi * parts[j].freq) * parts[j].amp
        p.addLine(to: CGPoint(x: x, y: joint.y + (target - joint.y) * k))
      }
      stroke(g, p, palette[j + 1], parts[j].width)
    }
    let signal = CGMutablePath()
    for i in 0...160 {
      let x = x0 + (xs - x0) * Double(i) / 160
      let pt = CGPoint(x: x, y: signalY(x))
      if i == 0 { signal.move(to: pt) } else { signal.addLine(to: pt) }
    }
    stroke(g, signal, ink, 25)
    g.addEllipse(in: CGRect(x: joint.x - 16, y: joint.y - 16, width: 32, height: 32))
    g.setFillColor(ink.cgColor); g.fillPath()
  case "square":
    // Partial sums of a square wave: 1, 2 and 3 odd harmonics converge on the edge.
    let x0 = 100.0, w = 312.0, mid = 256.0, a = 88.0
    let edge = CGMutablePath()
    edge.move(to: CGPoint(x: x0, y: mid))
    edge.addLine(to: CGPoint(x: x0, y: mid + a)); edge.addLine(to: CGPoint(x: x0 + w / 2, y: mid + a))
    edge.addLine(to: CGPoint(x: x0 + w / 2, y: mid - a)); edge.addLine(to: CGPoint(x: x0 + w, y: mid - a))
    edge.addLine(to: CGPoint(x: x0 + w, y: mid))
    g.addPath(edge); g.setStrokeColor(ink.withAlphaComponent(0.16).cgColor); g.setLineWidth(6)
    g.setLineJoin(.round); g.setLineCap(.round); g.strokePath()
    for n in 1...3 {
      let p = wave(g, x0: x0, width: w, mid: mid) { x in
        (0..<n).reduce(0) { sum, k in
          let h = Double(2 * k + 1)
          return sum + sin(x * 2 * .pi * h) / h
        } * a * 4 / .pi * 0.92
      }
      stroke(g, p, palette[n], n == 3 ? 17 : 13)
    }
  case "epicycle":
    // Three circles chained tip to tip; the last tip draws the signal to the right.
    var c = CGPoint(x: 166, y: 262)
    let radii: [Double] = [66, 33, 17]
    let angles: [Double] = [0.62, 1.55, 0.2]
    var tip = c
    for (j, r) in radii.enumerated() {
      let ring = CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)
      g.addEllipse(in: ring); g.setFillColor(palette[j + 1].withAlphaComponent(0.10).cgColor); g.fillPath()
      g.addEllipse(in: ring); g.setStrokeColor(palette[j + 1].cgColor); g.setLineWidth(j == 0 ? 11 : j == 1 ? 10 : 9); g.strokePath()
      tip = CGPoint(x: c.x + r * cos(angles[j]), y: c.y + r * sin(angles[j]))
      c = tip
    }
    let start = 278.0
    let trace = wave(g, x0: start, width: 140, mid: 262) { x in
      34 * sin(x * 2 * .pi * 1.0 + 1.1) + 14 * sin(x * 2 * .pi * 2.0 + 0.6)
    }
    let first = CGPoint(x: start, y: 262 + 34 * sin(1.1) + 14 * sin(0.6))
    let link = CGMutablePath(); link.move(to: tip); link.addLine(to: first)
    g.addPath(link); g.setStrokeColor(ink.withAlphaComponent(0.30).cgColor); g.setLineWidth(5)
    g.setLineDash(phase: 0, lengths: [9, 9]); g.setLineCap(.round); g.strokePath(); g.setLineDash(phase: 0, lengths: [])
    stroke(g, trace, ink, 16)
    g.addEllipse(in: CGRect(x: tip.x - 10, y: tip.y - 10, width: 20, height: 20))
    g.setFillColor(ink.cgColor); g.fillPath()
  case "spectrum":
    // Time domain above, its three frequency components below (amplitudes 1, 1/2, 1/3).
    let parts: [(Double, Double)] = [(1, 40), (2, 20), (3, 13.3)]
    let sum = wave(g, x0: 116, width: 280, mid: 330) { x in
      parts.reduce(0) { $0 + sin(x * 2 * .pi * $1.0 + .pi) * $1.1 }
    }
    stroke(g, sum, ink, 17)
    let base = 132.0
    let line = CGMutablePath(); line.move(to: CGPoint(x: 120, y: base - 10)); line.addLine(to: CGPoint(x: 392, y: base - 10))
    stroke(g, line, ink.withAlphaComponent(0.14), 5)
    let heights = [114.0, 57, 38]
    for (j, h) in heights.enumerated() {
      let x = 180 + Double(j) * 76
      let rect = CGRect(x: x - 21, y: base, width: 42, height: h)
      g.addPath(CGPath(roundedRect: rect, cornerWidth: 11, cornerHeight: 11, transform: nil))
      g.setFillColor(palette[j + 1].cgColor); g.fillPath()
    }
  default:
    let rows: [(y: Double, amp: Double, freq: Double, width: CGFloat)] = [(342, 34, 1, 24), (248, 24, 2, 21), (158, 20, 3, 18)]
    for (j, r) in rows.enumerated() {
      stroke(g, wave(g, x0: 106, width: 300, mid: r.y) { sin($0 * 2 * .pi * r.freq) * r.amp }, palette[j + 1], r.width)
    }
  }
  g.restoreGState()
  if light {
    g.addPath(CGPath(roundedRect: box.insetBy(dx: 1.5, dy: 1.5), cornerWidth: 99, cornerHeight: 99, transform: nil))
    g.setStrokeColor(NSColor(white: 0, alpha: 0.10).cgColor)
    g.setLineWidth(3)
    g.strokePath()
  }
}

// MARK: Spec styles


func cg(_ hex: String, _ alpha: Double = 1) -> CGColor {
  let n = UInt32(hex.drop(while: { $0 == "#" }), radix: 16) ?? 0
  return CGColor(
    srgbRed: CGFloat(n >> 16) / 255, green: CGFloat(n >> 8 & 255) / 255, blue: CGFloat(n & 255) / 255,
    alpha: CGFloat(alpha))
}

func brightness(_ hex: String) -> Double {
  let n = UInt32(hex.drop(while: { $0 == "#" }), radix: 16) ?? 0
  return Double(max(n >> 16, n >> 8 & 255, n & 255)) / 255
}

func smoothstep(_ a: Double, _ b: Double, _ x: Double) -> Double {
  let t = min(1, max(0, (x - a) / (b - a)))
  return t * t * (3 - 2 * t)
}

/// 0 at both ends of the stroke, 1 in between; `a` is the length of each taper (fraction of the stroke).
func taper(_ u: Double, _ a: Double) -> Double { smoothstep(0, a, u) * smoothstep(1, 1 - a, u) }

/// Central differences, one-sided at the ends.
func derivative(_ v: [Double]) -> [Double] {
  let n = v.count
  return (0..<n).map { i -> Double in
    if i == 0 { return v[1] - v[0] }
    if i == n - 1 { return v[n - 1] - v[n - 2] }
    return (v[i + 1] - v[i - 1]) / 2
  }
}

/// Gaussian smoothing over samples, edges padded with the end values.
func gaussian(_ v: [Double], _ sigma: Int) -> [Double] {
  let r = 3 * sigma
  var kernel = (-r...r).map { (i: Int) -> Double in exp(-0.5 * pow(Double(i) / Double(sigma), 2)) }
  let total = kernel.reduce(0, +)
  kernel = kernel.map { $0 / total }
  let n = v.count
  return (0..<n).map { i -> Double in
    var acc = 0.0
    for (j, k) in kernel.enumerated() { acc += k * v[min(n - 1, max(0, i + j - r))] }
    return acc
  }
}

/// A variable-width stroke as a union of discs stamped along the path (no self-intersecting
/// outlines where a wide band turns tightly). Fill or clip with the non-zero rule.
func brushPath(_ xs: [Double], _ ys: [Double], _ ws: [Double], step: Double = 0.6) -> CGPath {
  let p = CGMutablePath()
  var next = 0.0
  for i in 0..<(xs.count - 1) {
    let dx = xs[i + 1] - xs[i], dy = ys[i + 1] - ys[i]
    let len = hypot(dx, dy)
    var d = next
    while d <= len {
      let f = len > 0 ? d / len : 0
      let w = ws[i] + (ws[i + 1] - ws[i]) * f
      if w > 0.05 {
        p.addEllipse(in: CGRect(x: xs[i] + dx * f - w / 2, y: ys[i] + dy * f - w / 2, width: w, height: w))
      }
      d += step
    }
    next = d - len
  }
  return p
}

/// Fills `path` with a horizontal gradient from x0 to x1.
func fillGradient(
  _ g: CGContext, _ path: CGPath, _ stops: [(Double, CGColor)], x0: Double, x1: Double,
  blend: CGBlendMode = .normal
) {
  g.saveGState()
  g.addPath(path)
  g.clip()
  g.setBlendMode(blend)
  let gradient = CGGradient(
    colorsSpace: srgb, colors: stops.map { $0.1 } as CFArray, locations: stops.map { CGFloat($0.0) })!
  g.drawLinearGradient(
    gradient, start: CGPoint(x: x0, y: 0), end: CGPoint(x: x1, y: 0),
    options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
  g.restoreGState()
}

func drawSpec(_ g: CGContext, _ p: [String: Any], _ box: CGRect) {
  func num(_ key: String, _ fallback: Double) -> Double { (p[key] as? NSNumber)?.doubleValue ?? fallback }
  func nums(_ key: String, _ fallback: [Double]) -> [Double] {
    (p[key] as? [NSNumber])?.map { $0.doubleValue } ?? fallback
  }
  let tile = p["tile"] as? [String] ?? ["#FFFFFF", "#ECEEF4"]
  let light = brightness(tile[0]) > 0.6
  g.saveGState()
  g.addPath(CGPath(roundedRect: box, cornerWidth: 100, cornerHeight: 100, transform: nil))
  g.clip()
  g.drawLinearGradient(
    CGGradient(colorsSpace: srgb, colors: [cg(tile[0]), cg(tile[1])] as CFArray, locations: [0, 1])!,
    start: CGPoint(x: 256, y: 480), end: CGPoint(x: 256, y: 32), options: [])
  if let back = p["backglow"] as? String {
    let centre = CGPoint(x: 256, y: 262)
    g.drawRadialGradient(
      CGGradient(
        colorsSpace: srgb, colors: [cg(back, num("backglow_alpha", 0.2)), cg(back, 0)] as CFArray,
        locations: [0, 1])!,
      startCenter: centre, startRadius: 0, endCenter: centre, endRadius: 230, options: [])
  }

  // One window for all four curves: 1.5 periods by default, so the square wave shows three edges.
  let n = 1600, x0 = 72.0, w = 368.0, mid = 256.0
  let periods = num("periods", 1.5), start = num("start", -0.25), amp = num("amplitude", 88)
  let us = (0..<n).map { Double($0) / Double(n - 1) }
  let xs = us.map { x0 + $0 * w }
  let ts = us.map { start + $0 * periods }

  // Harmonics 1×, 3×, 5× of the square wave, amplitude 4/(πk). Each is a ribbon whose width
  // breathes with |cos| of half its phase, so it reads as a band turning in space.
  let blend: CGBlendMode = (p["blend"] as? String) == "screen" ? .screen : .multiply
  let colours = p["harmonics"] as? [[String]] ?? []
  let alphas = nums("alpha", [0.9, 0.8, 0.7]), widths = nums("widths", [52, 30, 19])
  let twist = [0.2, 1.3, 2.4]
  for (j, order) in [1.0, 3.0, 5.0].enumerated() where j < colours.count {
    let ys = ts.map { (t: Double) -> Double in mid + amp * 4 / Double.pi * sin(2 * Double.pi * order * t) / order }
    let ws = (0..<n).map { (i: Int) -> Double in
      let half: Double = Double.pi * order * ts[i] + twist[j]
      return widths[j] * (0.12 + 0.88 * abs(cos(half))) * taper(us[i], 0.17) + 0.3
    }
    let c = colours[j], a = alphas[j]
    fillGradient(
      g, brushPath(xs, ys, ws),
      [(0, cg(c[0], 0)), (0.18, cg(c[0], a)), (0.82, cg(c[1], a)), (1, cg(c[1], 0))],
      x0: x0, x1: x0 + w, blend: blend)
  }

  // Their sum, abstracted as a soft square wave (tanh of the fundamental): thick where flat,
  // thin on the edges, width taken from the smoothed slope. Drawn larger than the harmonics so it
  // leads the mark; a lower sharpness leans the edges and rounds the corners.
  let sharp = num("square_sharpness", 4.2), squareAmp = num("square_amplitude", amp * 0.84)
  let sq = ts.map { (t: Double) -> Double in mid + squareAmp * tanh(sharp * sin(2 * Double.pi * t)) / tanh(sharp) }
  let dy = derivative(sq), dx = derivative(xs)
  let slope = gaussian((0..<n).map { dy[$0] / dx[$0] }, 10).map { abs($0) }
  let lw = nums("line_width", [7, 2.6]), lineTaper = num("line_taper", 0.13)
  let wl = (0..<n).map { (i: Int) -> Double in
    (lw[1] + (lw[0] - lw[1]) * exp(-slope[i] * slope[i])) * taper(us[i], lineTaper) + 0.3
  }
  if let glow = p["glow"] as? String {
    for (extra, a) in [(26.0, 0.045), (14.0, 0.08), (7.0, 0.15)] {
      g.addPath(brushPath(xs, sq, wl.map { $0 + extra }))
      g.setFillColor(cg(glow, a))
      g.fillPath()
    }
  }
  let line = p["line"] as? [String] ?? ["#141A33", "#141A33"]
  fillGradient(g, brushPath(xs, sq, wl), [(0, cg(line[0])), (1, cg(line[line.count - 1]))], x0: x0, x1: x0 + w)

  let sheen = num("sheen", 0)
  if sheen > 0 {
    g.drawLinearGradient(
      CGGradient(colorsSpace: srgb, colors: [cg("#FFFFFF", sheen), cg("#FFFFFF", 0)] as CFArray, locations: [0, 1])!,
      start: CGPoint(x: 256, y: 480), end: CGPoint(x: 256, y: 300), options: [])
  }
  g.restoreGState()
  if light {
    g.addPath(CGPath(roundedRect: box.insetBy(dx: 1.5, dy: 1.5), cornerWidth: 99, cornerHeight: 99, transform: nil))
    g.setStrokeColor(NSColor(white: 0, alpha: 0.10).cgColor)
    g.setLineWidth(3)
    g.strokePath()
  }
}

func bitmap(_ px: Int) -> NSBitmapImageRep {
  let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
    hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
  NSGraphicsContext.saveGraphicsState()
  NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
  let g = NSGraphicsContext.current!.cgContext
  g.scaleBy(x: CGFloat(px) / 512, y: CGFloat(px) / 512)
  draw(g)
  NSGraphicsContext.restoreGraphicsState()
  return rep
}

#if SWIFT_PACKAGE
// Assemble PNG representations directly; AppKit's iconutil conversion can require a WindowServer.
func chunk(_ tag: String, _ bytes: Data) -> Data {
  var size = UInt32(bytes.count + 8).bigEndian
  return Data(tag.utf8) + withUnsafeBytes(of: &size) { Data($0) } + bytes
}
var contents = Data()
for (tag, n) in [("icp4",16), ("icp5",32), ("icp6",64), ("ic07",128), ("ic08",256), ("ic09",512), ("ic10",1024)] {
  guard let png = bitmap(n).representation(using: .png, properties: [:]) else {
    throw NSError(domain: "FourierIcon", code: 3, userInfo: [NSLocalizedDescriptionKey: "无法生成图标"])
  }
  contents.append(chunk(tag, png))
}
try chunk("icns", contents).write(to: URL(fileURLWithPath: CommandLine.arguments[2]), options: .atomic)
#else
for n in [16, 32, 128, 256, 512] {
  for scale in [1, 2] {
    let name = "icon_\(n)x\(n)" + (scale == 2 ? "@2x" : "") + ".png"
    try bitmap(n * scale).representation(using: .png, properties: [:])!.write(to: dir.appendingPathComponent(name))
  }
}
#endif
