import SwiftUI

struct HomeColumn: Identifiable {
  let id: String
  let title: String
  let width: CGFloat
  let extra: Bool
  let help: String
}

let homeColumns = [
  HomeColumn(id: "name", title: "标的", width: 160, extra: false, help: "名称与代码"),
  HomeColumn(id: "close", title: "收盘 / 涨跌", width: 104, extra: false, help: "最近收盘价与日涨跌"),
  HomeColumn(id: "stage", title: "周线阶段", width: 140, extra: false, help: "阶段分析：周收盘相对 30 周均线及其斜率"),
  HomeColumn(id: "entry", title: "建仓", width: 80, extra: false, help: "建仓场景的条件汇总"),
  HomeColumn(id: "add", title: "加仓", width: 80, extra: false, help: "加仓场景的条件汇总"),
  HomeColumn(id: "reduce", title: "风控", width: 84, extra: false, help: "减仓 / 风控场景的警示数"),
  HomeColumn(id: "support", title: "下方支撑", width: 116, extra: false, help: "收盘下方最近的参照价位及距离"),
  HomeColumn(id: "events", title: "近期事件", width: 160, extra: false, help: "最近几个交易日的规则事件，警示优先"),
  HomeColumn(id: "status", title: "数据", width: 86, extra: false, help: "行情是否已更新到最近收盘"),
  HomeColumn(id: "group", title: "分组", width: 70, extra: true, help: "资产分组"),
  HomeColumn(id: "template", title: "趋势模板", width: 80, extra: true, help: "趋势模板八条规则成立数"),
  HomeColumn(id: "mrs", title: "MRS", width: 66, extra: true, help: "Mansfield 相对强度，大于 0 表示强于基准"),
  HomeColumn(id: "high_gap", title: "距年内高点", width: 86, extra: true, help: "收盘距 52 周高点"),
  HomeColumn(id: "earn", title: "财报锚偏离", width: 88, extra: true, help: "收盘相对最近财报 AVWAP 的偏离"),
  HomeColumn(id: "chan_d", title: "缠论 · 日", width: 140, extra: true, help: "日线中枢位置与最近结构标记"),
  HomeColumn(id: "chan_w", title: "缠论 · 周", width: 140, extra: true, help: "周线中枢位置与最近结构标记"),
]

struct HomeView: View {
  @EnvironmentObject var m: Model
  @ViewState var order = ""
  @ViewState var asc = true
  @ViewState var selected: String?
  @FocusState var listFocused: Bool
  @AppStorage("FourierHomeExtraColumns") var extraColumns = ""

  var columns: [HomeColumn] {
    let extras = Set(extraColumns.split(separator: ",").map(String.init))
    return homeColumns.filter { !$0.extra || extras.contains($0.id) }
  }

  func toggleExtra(_ id: String) {
    var extras = Set(extraColumns.split(separator: ",").map(String.init))
    if extras.contains(id) { extras.remove(id) } else { extras.insert(id) }
    extraColumns = extras.sorted().joined(separator: ",")
  }

  func eventRank(_ row: J) -> Int {
    let tones = row["events"].array.map { $0["tone"].string }
    return tones.contains("negative")
      ? 0 : tones.contains("caution") ? 1 : tones.contains("positive") ? 2 : tones.isEmpty ? 4 : 3
  }

  func metric(_ row: J, _ method: String, _ key: String) -> Double? {
    row.card(method)["metrics"].array.first { $0["key"].string == key }?["value"].number
  }

  func scenario(_ row: J, _ key: String) -> J {
    row["playbook"]["scenarios"].array.first { $0["key"].string == key } ?? J()
  }

  func support(_ row: J) -> J {
    scenario(row, "entry")["levels"].array.first { $0["role"].string == "support" } ?? J()
  }

  /// Text shown in a cell; also the sort key for text columns.
  func text(_ r: J, _ col: String) -> String {
    switch col {
    case "name": return r.text("name", r.selfID)
    case "close": return r.numberText("close")
    case "stage":
      return r.card("stage")["status"].text("label", "待更新")
        + (metric(r, "stage", "weeks").map { " · \(Int($0))周" } ?? "")
    case "entry", "add", "reduce": return scenario(r, col)["verdict"].text("label")
    case "support":
      let s = support(r)
      return s["distance"].number.map { String(format: "%.1f%%", $0) } ?? "—"
    case "events": return r["events"].array.first?.text("label") ?? "—"
    case "status":
      return r["provisional"].empty ? r.text("status", "待更新") : "盘中 " + String(r["provisional"].text("time").suffix(5))
    case "group": return r.text("group_name")
    case "template": return r.card("trend_template")["status"].text("label")
    case "mrs", "high_gap", "earn":
      return numeric(r, col).map { String(format: "%.2f", $0) + (col == "mrs" ? "" : "%") } ?? "—"
    case "chan_d", "chan_w":
      let c = r.card(col)
      return c["status"].text("label")
        + (c["headline"].string.components(separatedBy: " · ").last.map { " · " + $0 } ?? "")
    default: return ""
    }
  }

  func numeric(_ r: J, _ col: String) -> Double? {
    switch col {
    case "close": return r["close"].number
    case "mrs": return metric(r, "stage", "mrs")
    case "high_gap": return metric(r, "trend_template", "high_gap")
    case "earn": return metric(r, "avwap", "earn_pct")
    case "template": return metric(r, "trend_template", "score").map { -$0 }
    case "support": return support(r)["distance"].number.map { -$0 }
    case "entry", "add", "reduce":
      // Most conditions met first; for 风控, fewest warnings first.
      let sc = scenario(r, col)
      let checks = sc["checks"].array
      guard !checks.isEmpty else { return nil }
      if col == "reduce" { return Double(checks.filter { $0["hit"].flag }.count) }
      return -Double(checks.filter { $0["passed"].flag }.count) / Double(checks.count)
    case "events": return Double(eventRank(r))
    default: return nil
    }
  }

  func subtitle(_ r: J, _ col: String) -> (String, Color)? {
    switch col {
    case "name": return (r.selfID, .secondary)
    case "close":
      guard let c = r["change"].number else { return ("—", .secondary) }
      return (r.numberText("change") + "%", m.color(c >= 0 ? "up_color" : "down_color"))
    case "support":
      let s = support(r)
      return s.empty ? nil : (s["name"].string, .secondary)
    case "status": return (r.text("primary_source", "—"), .secondary)
    default: return nil
    }
  }

  var visible: [J] {
    m.rows.filter { row in
      row["archived"].flag == m.archive && (m.group.isEmpty || row["group_name"].string == m.group)
        && (m.search.isEmpty
          || (row["name"].string + row["id"].string).localizedCaseInsensitiveContains(m.search))
    }
    .sorted { a, b in
      if order.isEmpty {
        let ra = eventRank(a), rb = eventRank(b)
        if ra != rb { return ra < rb }
        return a.text("name", a.selfID).localizedStandardCompare(b.text("name", b.selfID)) == .orderedAscending
      }
      if numeric(a, order) != nil || numeric(b, order) != nil {
        let lhs = numeric(a, order), rhs = numeric(b, order)
        if lhs != rhs {
          guard let lhs else { return false }
          guard let rhs else { return true }
          return asc ? lhs < rhs : lhs > rhs
        }
      }
      let ka = text(a, order), kb = text(b, order)
      return asc
        ? ka.localizedStandardCompare(kb) == .orderedAscending
        : kb.localizedStandardCompare(ka) == .orderedAscending
    }
  }

  var personalCount: Int {
    m.rows.filter { !$0["archived"].flag && $0["market"].string != "IDX" }.count
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 20) {
        titleRow
        if !m.home["source_alert"].string.isEmpty {
          Button { m.sheet = "settings" } label: {
            Label(m.home["source_alert"].string, systemImage: "exclamationmark.triangle.fill")
              .foregroundStyle(m.color("caution"))
          }.buttonStyle(.plain)
        }
        if !m.archive, personalCount == 0 { GettingStarted() }
        if !m.archive { environment }
        listHeader
        table
        if visible.isEmpty, personalCount > 0 || m.archive {
          ContentUnavailableView("没有匹配的资产", systemImage: "tray", description: Text("可以更改分组或搜索条件。"))
        }
      }.padding(25)
    }
  }

  var titleRow: some View {
    HStack {
      VStack(alignment: .leading, spacing: 5) {
        Text(m.archive ? "归档资产" : m.group.isEmpty ? "全部资产" : m.group).font(.system(size: 29, weight: .semibold))
        Text(
          "\(personalCount) 只自选资产   ·   \(m.rows.filter { !$0["archived"].flag && $0["market"].string == "IDX" }.count) 个指数"
        ).foregroundStyle(.secondary)
      }
      Spacer()
      Button {
        Task { await m.updateAll() }
      } label: {
        Label("全部更新", systemImage: "arrow.clockwise")
      }.buttonStyle(TagButtonStyle(tint: m.color("action"), filled: true, raised: true, size: 13))
        .disabled(!m.progress.isEmpty || m.home["readonly"].flag)
      Button {
        m.editRow = J()
        m.sheet = "add"
      } label: {
        Label("添加资产", systemImage: "plus")
      }.buttonStyle(TagButtonStyle(tint: m.color("action"), filled: true, raised: true, size: 13)).disabled(m.home["readonly"].flag)
        .help("添加资产（⌘N）")
    }
  }

  var environment: some View {
    VStack(alignment: .leading, spacing: 9) {
      Text("市场环境").font(.headline)
      HStack(spacing: 11) {
        ForEach(m.home["benchmarks"].array.map(\.string), id: \.self) { id in
          let row = m.rows.first { $0["id"].string == id } ?? J()
          Button {
            Task { await m.open(id) }
          } label: {
            VStack(alignment: .leading, spacing: 11) {
              HStack {
                Text(row.text("name", id)).font(.headline)
                Spacer()
                Text(row["code"].string).font(.caption.monospaced()).foregroundStyle(.secondary)
              }
              HStack(alignment: .bottom) {
                Text(row.numberText("close")).font(.system(size: 23, weight: .medium, design: .rounded))
                  .monospacedDigit()
                Spacer()
                Spark(values: row["spark"].array.compactMap(\.number), tint: m.accent).frame(width: 66, height: 24)
              }
              HStack {
                Badge(state: row.card("stage")["status"])
                Spacer()
                Text(row["provisional"].empty ? row.text("last", "尚无行情") : "盘中 " + String(row["provisional"].text("time").suffix(5)))
                  .font(.caption).foregroundStyle(row["provisional"].empty ? AnyShapeStyle(.secondary) : AnyShapeStyle(m.color("caution")))
              }
            }.panel().hoverHighlight(radius: 11, strength: 0.035)
          }.buttonStyle(.plain)
        }
      }
    }
  }

  var listHeader: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 10) {
        Text(m.archive ? "已归档" : "资产列表").font(.headline)
        Text("\(visible.count)").foregroundStyle(.secondary)
        Spacer()
        if !order.isEmpty {
          Button("恢复默认排序") { order = "" }.buttonStyle(.plain).foregroundStyle(m.control).font(.caption)
            .padding(.horizontal, 5).padding(.vertical, 2).hoverHighlight(radius: 4, strength: 0.07)
        }
        Menu {
          Text("在默认列之外显示")
          ForEach(homeColumns.filter(\.extra)) { c in
            Toggle(c.title, isOn: Binding(get: { columns.contains { $0.id == c.id } }, set: { _ in toggleExtra(c.id) }))
          }
        } label: {
          Label("更多列", systemImage: "tablecells")
        }.fixedSize()
        HStack {
          Image(systemName: "magnifyingglass")
          TextField("搜索名称或代码", text: $m.search).textFieldStyle(.plain)
        }.foregroundStyle(.secondary).padding(6).frame(width: 190).background(
          .primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
      }
      HStack(spacing: 12) {
        Label("警示事件", systemImage: "circle.fill").foregroundStyle(m.color("caution"))
        Label("积极事件", systemImage: "circle.fill").foregroundStyle(m.color("positive"))
        Text("建仓 / 加仓 / 风控为场景要点汇总。单击资产打开，↑↓ 选择、回车打开，列头可排序。")
          .foregroundStyle(.secondary)
      }.font(.caption).labelStyle(LegendLabel())
    }
  }

  var table: some View {
    ScrollView(.horizontal) {
      VStack(alignment: .leading, spacing: 0) {
        HStack(spacing: 0) {
          ForEach(columns) { c in
            Button {
              if order == c.id { asc.toggle() } else { order = c.id; asc = true }
            } label: {
              HStack(spacing: 3) {
                Text(c.title)
                if order == c.id { Image(systemName: asc ? "chevron.up" : "chevron.down").font(.caption2) }
              }.frame(width: c.width, alignment: .leading).contentShape(Rectangle())
                .hoverHighlight(radius: 4, strength: 0.06)
            }.buttonStyle(.plain).help(c.help + "。点击排序")
          }
        }.font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(11).background(.primary.opacity(0.04))
        ForEach(visible, id: \.selfID) { r in
          row(r)
          Divider()
        }
      }
    }
    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
    .focusable()
    .focused($listFocused)
    .focusEffectDisabled()
    .onKeyPress(.downArrow) { move(1) }
    .onKeyPress(.upArrow) { move(-1) }
    .onKeyPress(.return) {
      guard let id = selected, !m.archive else { return .ignored }
      Task { await m.open(id) }
      return .handled
    }
  }

  func move(_ delta: Int) -> KeyPress.Result {
    let ids = visible.map(\.selfID)
    guard !ids.isEmpty else { return .ignored }
    let i = selected.flatMap { ids.firstIndex(of: $0) } ?? (delta > 0 ? -1 : ids.count)
    selected = ids[min(ids.count - 1, max(0, i + delta))]
    return .handled
  }

  func row(_ r: J) -> some View {
    let isSelected = selected == r.selfID
    return HStack(spacing: 0) {
      ForEach(columns) { c in
        cell(r, c.id).frame(width: c.width, alignment: .leading).help(text(r, c.id))
      }
    }
    .font(.callout.monospacedDigit()).padding(.horizontal, 11).frame(height: 50)
    .background(isSelected ? m.accent.opacity(0.10) : Color.clear)
    .hoverHighlight(radius: 0, strength: 0.04)
    .contentShape(Rectangle())
    .onTapGesture {
      selected = r.selfID
      listFocused = true
      if !m.archive { Task { await m.open(r.selfID) } }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(r["name"].string + " " + r.selfID)
    .accessibilityAddTraits(.isButton)
    .accessibilityAction { if !m.archive { Task { await m.open(r.selfID) } } }
    .contextMenu { RowMenu(row: r) }
  }

  @ViewBuilder func cell(_ r: J, _ col: String) -> some View {
    switch col {
    case "entry", "add", "reduce":
      let v = scenario(r, col)["verdict"]
      Text(v.text("label")).font(.caption.weight(.medium)).lineLimit(1)
        .padding(.horizontal, 6).padding(.vertical, 3)
        .foregroundStyle(v.empty ? .secondary : m.color(v["tone"].string))
        .background(v.empty ? Color.clear : m.color(v["tone"].string).opacity(0.10), in: Capsule())
    case "events":
      if let e = r["events"].array.first {
        HStack(spacing: 5) {
          Circle().fill(m.color(e["tone"].string == "negative" ? "caution" : e["tone"].string)).frame(width: 7, height: 7)
          Text(e["label"].string).lineLimit(1)
          if r["events"].array.count > 1 {
            Text("+\(r["events"].array.count - 1)").font(.caption).foregroundStyle(.secondary)
          }
        }
      } else {
        Text("—").foregroundStyle(.secondary)
      }
    default:
      VStack(alignment: .leading, spacing: 3) {
        Text(text(r, col)).lineLimit(1)
        if let (sub, tint) = subtitle(r, col) {
          Text(sub).font(.caption.monospacedDigit()).foregroundStyle(tint).lineLimit(1)
        }
      }
    }
  }
}

struct LegendLabel: LabelStyle {
  func makeBody(configuration: Configuration) -> some View {
    HStack(spacing: 4) {
      configuration.icon.font(.system(size: 7))
      configuration.title.foregroundStyle(.secondary)
    }
  }
}
