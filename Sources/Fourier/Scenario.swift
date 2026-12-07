import SwiftUI

/// Short descriptions shown from the “?” button of each method.
let methodBlurbs = [
  "summary": "汇总阶段、趋势模板和关键价位。图上显示 SMA50 与 SMA200（周线为 MA10 与 MA30 周），以及当前场景的参照价位。",
  "stage": "用周收盘与 30 周均线及其斜率划分四个阶段：筑底、上涨、做顶、下跌。Mansfield RS 比较资产与基准的相对表现，大于 0 表示强于基准。",
  "trend_template": "Minervini 趋势模板的八条规则：50/150/200 日均线排列、200 日线方向、距年内高低点的位置和相对强度。8 条同时成立的区间以阴影标出。",
  "avwap": "从财报反应日、年内高低点、年初等锚点起累计的成交量加权均价，可视为锚点之后买入者的平均成本。可以点选 K 线添加自定义锚点。",
  "volume_profile": "近一年成交量按价格的分布。POC 是成交最密集的价位，VAH 与 VAL 围出 70% 成交量所在的价值区。",
  "chan_d": "缠论日线结构：笔、线段、中枢与结构买卖点。虚线和带问号的标记尚未确认，可能随新 K 线修正。",
  "chan_w": "缠论周线结构，与日线独立计算。适合观察中期中枢位置和级别更高的买卖点。",
  "levels": "把各方法给出的均线、锚定成本、成交密集区和中枢边界按价格排序，合并收盘同侧相距不足 1% 的价位。",
  "environment": "资产所对应基准指数的阶段与趋势状态，用来核对市场所处阶段。",
]

/// One of 建仓 / 加仓 / 减仓·风控 on a grey track; the selected one is a raised white tab.
struct ScenarioChip: View {
  @EnvironmentObject var m: Model
  let scenario: J
  let on: Bool
  let action: () -> Void
  @ViewState private var hovered = false
  var body: some View {
    Button(action: action) {
      VStack(alignment: .leading, spacing: 3) {
        Text(scenario["title"].string).font(.callout.weight(.semibold)).lineLimit(1)
          .foregroundStyle(m.tag(scenario.scenarioKey))
        Text(scenario["verdict"]["label"].string).font(.caption.weight(.medium)).lineLimit(1)
          .foregroundStyle(m.color(scenario["verdict"]["tone"].string))
      }
      .padding(.horizontal, 8).padding(.vertical, 6)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        on ? Color(nsColor: .controlBackgroundColor) : Color.primary.opacity(hovered ? 0.06 : 0),
        in: RoundedRectangle(cornerRadius: 6)
      )
      .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(on ? 0.08 : 0), lineWidth: 0.5))
      .shadow(color: .black.opacity(on ? 0.12 : 0), radius: 1.5, y: 0.5)
      .opacity(on || hovered ? 1 : 0.85)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .onHover { hovered = $0 }
    .animation(.easeOut(duration: 0.12), value: hovered)
  }
}

/// Short method names for the small reference tags in the scenario list.
let shortTitles = [
  "summary": "摘要", "stage": "阶段", "trend_template": "模板", "avwap": "AVWAP",
  "volume_profile": "成交量", "chan_d": "缠论日", "chan_w": "缠论周", "levels": "价位", "environment": "基准",
]

/// Toolbar control. Unselected: dark grey text on a light grey ground. Selected, `raised`: a white
/// tab with a soft shadow, like a native segmented control; otherwise filled with `tint`.
/// Hovering deepens the ground so the control reads as clickable.
struct TagButtonStyle: ButtonStyle {
  var tint: Color
  var filled = false
  var raised = false
  /// Sits on a shared grey track, so the unselected state needs no ground of its own.
  var inTrack = false
  var compact = false
  var size: CGFloat = 12
  func makeBody(configuration: Configuration) -> some View {
    TagBody(
      configuration: configuration, tint: tint, filled: filled, raised: raised, inTrack: inTrack,
      compact: compact, size: size)
  }
}

private struct TagBody: View {
  let configuration: ButtonStyleConfiguration
  @Environment(\.colorScheme) private var scheme
  let tint: Color
  let filled: Bool
  let raised: Bool
  let inTrack: Bool
  let compact: Bool
  let size: CGFloat
  @ViewState private var hovered = false

  var ground: Color {
    let pressed = configuration.isPressed
    if filled && raised { return Color(nsColor: .controlBackgroundColor) }
    if filled { return tint.opacity(pressed ? 0.8 : hovered ? 0.88 : 1) }
    if inTrack { return Color.primary.opacity(pressed ? 0.10 : hovered ? 0.06 : 0) }
    return Color.primary.opacity(pressed ? 0.16 : hovered ? 0.11 : 0.06)
  }

  var ink: Color {
    // Bright dark-theme tints read better with dark text on the filled ground.
    if filled && !raised { return scheme == .dark ? Color.black.opacity(0.85) : .white }
    return Color.primary.opacity(filled || hovered ? 0.92 : 0.7)
  }

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: inTrack ? 5 : 6)
    configuration.label
      .font(.system(size: compact ? 11 : size, weight: filled ? .semibold : .medium))
      .padding(.horizontal, compact ? 7 : size > 12 ? 11 : 9).padding(.vertical, compact ? 3 : size > 12 ? 5 : 4)
      .foregroundStyle(ink)
      .background(ground, in: shape)
      .overlay(shape.fill(Color.primary.opacity(filled && raised && hovered ? 0.06 : 0)).allowsHitTesting(false))
      .overlay(shape.stroke(Color.primary.opacity(filled && raised ? (hovered ? 0.16 : 0.08) : 0), lineWidth: 0.5))
      .shadow(color: .black.opacity(filled && raised ? (hovered ? 0.18 : 0.12) : 0), radius: hovered ? 2.5 : 1.5, y: 0.5)
      .contentShape(Rectangle())
      .onHover { hovered = $0 }
      .animation(.easeOut(duration: 0.12), value: hovered)
  }
}

/// Darkens a view slightly while the pointer is over it, to show it can be clicked.
struct HoverHighlight: ViewModifier {
  var radius: CGFloat = 6
  var strength: Double = 0.05
  @ViewState private var hovered = false
  func body(content: Content) -> some View {
    content
      .overlay(
        RoundedRectangle(cornerRadius: radius).fill(Color.primary.opacity(hovered ? strength : 0))
          .allowsHitTesting(false)
      )
      .onHover { hovered = $0 }
      .animation(.easeOut(duration: 0.12), value: hovered)
  }
}

extension View {
  func hoverHighlight(radius: CGFloat = 6, strength: Double = 0.05) -> some View {
    modifier(HoverHighlight(radius: radius, strength: strength))
  }
}

/// A row of mutually exclusive options on one grey track; the selected one is a raised white tab.
struct TagPicker<V: Hashable>: View {
  let options: [(String, V)]
  @Binding var selection: V
  let tint: Color
  var body: some View {
    HStack(spacing: 1) {
      ForEach(options.indices, id: \.self) { i in
        Button(options[i].0) { selection = options[i].1 }
          .buttonStyle(TagButtonStyle(tint: tint, filled: selection == options[i].1, raised: true, inTrack: true))
      }
    }
    .padding(2)
    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
  }
}

/// Entry, add-on and risk scenarios with their rule states and reference prices.
struct ScenarioPanel: View {
  @EnvironmentObject var m: Model
  let playbook: J
  @Binding var selection: String
  @Binding var showLevels: Bool
  let replay: Bool
  /// Next earnings date; highlighted when it is within two weeks of the latest close.
  var earnings: (text: String, near: Bool)?
  let onLevel: (String?) -> Void
  let onCheck: (String) -> Void

  var scenarios: [J] { playbook["scenarios"].array }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text("场景要点").font(.headline)
        if replay {
          Text("回放 " + playbook["as_of"].string).font(.caption.monospaced()).foregroundStyle(m.accent)
        }
        Spacer()
        Toggle("图上标出价位", isOn: $showLevels).toggleStyle(.checkbox).font(.caption)
          .tint(m.control)
      }
      if let e = earnings {
        Label(e.text, systemImage: "calendar").font(.caption)
          .foregroundStyle(e.near ? m.color("caution") : Color.secondary)
          .help("财报公告日前后常有跳空，可能越过失效价。")
      }
      if scenarios.isEmpty {
        Text("等待已收盘行情。更新资产后，这里按建仓、加仓、减仓列出条件与参照价位。")
          .font(.callout).foregroundStyle(.secondary)
      } else {
        HStack(spacing: 2) {
          ForEach(scenarios, id: \.scenarioKey) { sc in chip(sc) }
        }
        .padding(2)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
        if let sc = scenarios.first(where: { $0.scenarioKey == selection }) ?? scenarios.first {
          content(sc)
        }
      }
    }.panel()
  }

  func chip(_ sc: J) -> some View {
    ScenarioChip(scenario: sc, on: sc.scenarioKey == selection) { selection = sc.scenarioKey }
  }

  func content(_ sc: J) -> some View {
    let warn = sc["mode"].string == "warn"
    return VStack(alignment: .leading, spacing: 6) {
      Text("适用：" + sc["scope"].string + (warn ? " · 列出已出现的警示" : " · 列出需要满足的条件"))
        .font(.caption).foregroundStyle(.secondary)
      VStack(spacing: 0) {
        ForEach(sc["checks"].array, id: \.metricKey) { c in
          Button {
            onCheck(c["method"].string)
          } label: {
            HStack(alignment: .top, spacing: 8) {
              mark(c, warn).frame(width: 16)
              VStack(alignment: .leading, spacing: 1) {
                Text(c["label"].string).font(.callout)
                Text(c["detail"].string).font(.caption).foregroundStyle(.secondary).lineLimit(2)
              }
              Spacer(minLength: 4)
              methodTag(c["method"].string).padding(.top, 2)
            }.padding(.vertical, 5).contentShape(Rectangle())
          }.buttonStyle(.plain).help("查看依据：" + (titles[c["method"].string] ?? ""))
          Divider()
        }
      }
      if !sc["levels"].array.isEmpty {
        Text("参照价位").font(.subheadline.weight(.semibold)).padding(.top, 4)
        ForEach(sc["levels"].array, id: \.roleKey) { l in level(l) }
      }
      Text("按现有规则与价位归类，只描述状态，不构成交易指令。")
        .font(.caption2).foregroundStyle(.tertiary).padding(.top, 2)
    }
  }

  func methodTag(_ key: String) -> some View {
    let tint = m.methodColor(key)
    return Text(shortTitles[key] ?? key).font(.system(size: 10, weight: .medium))
      .padding(.horizontal, 5).padding(.vertical, 1)
      .foregroundStyle(tint).background(tint.opacity(0.12), in: Capsule())
  }

  @ViewBuilder func mark(_ c: J, _ warn: Bool) -> some View {
    let state = warn ? c["hit"] : c["passed"]
    if state.empty {
      Image(systemName: "questionmark.circle").foregroundStyle(.secondary).help("资料不足")
    } else if warn {
      if state.flag {
        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(m.tag("warn"))
      } else {
        Image(systemName: "checkmark.circle").foregroundStyle(m.tag("pass").opacity(0.75))
      }
    } else if state.flag {
      Image(systemName: "checkmark.circle.fill").foregroundStyle(m.tag("pass"))
    } else {
      Image(systemName: "xmark.circle").foregroundStyle(m.tag("fail"))
    }
  }

  func level(_ l: J) -> some View {
    let tint = m.color(roleTone(l["role"].string))
    return HStack(spacing: 8) {
      RoundedRectangle(cornerRadius: 1).fill(tint).frame(width: 3, height: 30)
      VStack(alignment: .leading, spacing: 1) {
        Text(l["label"].string).font(.callout)
        Text(l["name"].string + " · " + l["note"].string).font(.caption).foregroundStyle(.secondary)
          .lineLimit(2)
      }
      Spacer(minLength: 4)
      VStack(alignment: .trailing, spacing: 1) {
        Text(l.numberText("price")).font(.callout.monospacedDigit())
        Text((l["distance"].number.map { $0 >= 0 ? "+" : "" } ?? "") + l.numberText("distance") + "%")
          .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
      }
    }
    .padding(.vertical, 3).contentShape(Rectangle())
    .onHover { inside in onLevel(inside ? l["role"].string : nil) }
    .onTapGesture { onCheck(l["method"].string) }
    .help("鼠标移入突出图中此线；点击查看来源方法")
  }
}

/// Wraps items onto further rows when the chart panel is narrow.
struct FlowRows: Layout {
  var spacing: CGFloat = 6
  private func arrange(_ width: CGFloat, _ views: Subviews) -> ([CGPoint], CGSize) {
    var points = [CGPoint]()
    var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
    for view in views {
      let size = view.sizeThatFits(.unspecified)
      if x > 0 && x + size.width > width {
        x = 0
        y += rowHeight + spacing
        rowHeight = 0
      }
      points.append(CGPoint(x: x, y: y))
      widest = max(widest, x + size.width)
      x += size.width + spacing
      rowHeight = max(rowHeight, size.height)
    }
    return (points, CGSize(width: widest, height: y + rowHeight))
  }
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let size = arrange(proposal.width ?? .infinity, subviews).1
    return CGSize(width: proposal.width ?? size.width, height: size.height)
  }
  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    for (view, p) in zip(subviews, arrange(bounds.width, subviews).0) {
      view.place(at: CGPoint(x: bounds.minX + p.x, y: bounds.minY + p.y), anchor: .topLeading, proposal: .unspecified)
    }
  }
}

/// Method buttons above the chart. The name shows the method; the small “叠加” beside it draws
/// that method's layers together with the one being shown.
struct MethodStrip: View {
  @EnvironmentObject var m: Model
  let card: (String) -> J
  var body: some View {
    FlowRows(spacing: 6) {
      ForEach(Array(methodOrder.enumerated()), id: \.element) { n, key in
        MethodChip(key: key, index: n + 1, card: card(key))
      }
    }
  }
}

struct MethodChip: View {
  @EnvironmentObject var m: Model
  @Environment(\.colorScheme) private var scheme
  let key: String
  let index: Int
  let card: J
  @ViewState private var hovered = false

  var tooltip: String {
    var lines = [(titles[key] ?? key) + "（⌥\(index)）", methodBlurbs[key] ?? ""]
    let headline = card["headline"].string
    if !headline.isEmpty { lines.append("当前：" + card["status"].text("label") + " · " + headline) }
    return lines.joined(separator: "\n")
  }

  func overlayHelp(_ overlaid: Bool) -> String {
    let name: String = titles[key] ?? key
    return overlaid ? "从图上移除\(name)的图层" : "把\(name)的图层叠加到当前图上"
  }

  var body: some View {
    let active = m.method == key
    let overlaid = m.overlays.contains(key)
    let tint = m.methodColor(key)
    // Neutral tab; the method's colour is a dot, and only the selected method is filled.
    HStack(spacing: 2) {
      Button {
        m.drill(key)
      } label: {
        HStack(spacing: 5) {
          Circle().fill(active ? (scheme == .dark ? Color.black.opacity(0.7) : Color.white.opacity(0.9)) : tint)
            .frame(width: 6, height: 6)
          Text(shortTitles[key] ?? titles[key] ?? key).font(.system(size: 12, weight: active ? .semibold : .medium))
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .foregroundStyle(
          active ? (scheme == .dark ? Color.black.opacity(0.85) : Color.white) : Color.primary.opacity(hovered ? 0.92 : 0.72)
        )
        .background(
          active ? tint : Color.primary.opacity(hovered ? 0.09 : 0.05), in: RoundedRectangle(cornerRadius: 6)
        )
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(overlaid ? tint : .clear, lineWidth: 1.2))
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .onHover { hovered = $0 }
      .help(tooltip)
      .accessibilityLabel(titles[key] ?? key)
      .accessibilityAddTraits(active ? .isSelected : [])
      if m.canOverlay(key) || overlaid {
        Button {
          m.toggleOverlay(key)
        } label: {
          Image(systemName: overlaid ? "square.stack.3d.up.fill" : "square.stack.3d.up")
            .font(.system(size: 10))
            .foregroundStyle(overlaid ? tint : Color.secondary.opacity(0.7))
            .frame(width: 16, height: 20)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(overlayHelp(overlaid))
        .accessibilityLabel(overlaid ? "取消叠加" : "叠加")
      }
    }
  }
}

/// Drag to resize the right panel.
struct SplitHandle: View {
  @Binding var width: Double
  let range: ClosedRange<Double>
  @ViewState private var start: Double?
  @ViewState private var hovered = false
  var body: some View {
    Rectangle().fill(Color.clear).frame(width: 12).contentShape(Rectangle())
      .overlay(
        Capsule().fill(Color.secondary.opacity(hovered || start != nil ? 0.55 : 0.22)).frame(width: 3, height: 38)
      )
      .onHover { inside in
        hovered = inside
        if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
      }
      .gesture(
        DragGesture(minimumDistance: 1)
          .onChanged { v in
            let base = start ?? width
            if start == nil { start = width }
            width = min(range.upperBound, max(range.lowerBound, base - v.translation.width))
          }
          .onEnded { _ in start = nil }
      )
      .help("拖动调整右栏宽度")
  }
}

extension J {
  var scenarioKey: String { self["key"].string }
  var roleKey: String { self["role"].string }
}
