import AppKit
import SwiftUI

@main struct FourierApp: App {
  @StateObject private var model = Model()
  var body: some Scene {
    Window("Fourier", id: "workspace") {
      Shell().environmentObject(model)
        .frame(minWidth: 980, minHeight: 620)
        .task {
          if model.engine == nil {
            await model.start()
          }
        }
        .task(id: model.home["refresh_minutes"].number) {
          guard let minutes = model.home["refresh_minutes"].number, minutes > 0 else { return }
          while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(minutes * 60)) } catch { return }
            await model.refresh()
            await model.updateAll(staleOnly: true)
          }
        }
        .onReceive(
          NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)
        ) { _ in model.engine?.stop() }
    }
    .windowToolbarStyle(.unifiedCompact(showsTitle: false))
    .defaultSize(width: 1380, height: 860)
    .commands {
      CommandGroup(after: .newItem) {
        Button("添加资产…") {
          model.editRow = J()
          model.sheet = "add"
        }.keyboardShortcut("n").disabled(model.practice || model.home["readonly"].flag)
      }
      CommandGroup(replacing: .appSettings) {
        Button("设置…") { model.sheet = "settings" }.keyboardShortcut(",")
      }
      CommandMenu("浏览") {
        Button("后退") { Task { await model.navigate(back: true) } }
          .keyboardShortcut("[", modifiers: .command)
          .disabled(model.backHistory.isEmpty || !model.sheet.isEmpty || model.fetching)
        Button("前进") { Task { await model.navigate(back: false) } }
          .keyboardShortcut("]", modifiers: .command)
          .disabled(model.forwardHistory.isEmpty || !model.sheet.isEmpty || model.fetching)
      }
      CommandMenu("研究") {
        Button("资产观察") { model.showHome() }.keyboardShortcut("1")
        Button("更新当前资产") { Task { await model.synchronize(model.id, withBenchmark: true) } }
          .disabled(model.id.isEmpty || model.home["readonly"].flag)
        Button("全部更新") { Task { await model.updateAll() } }.disabled(model.home["readonly"].flag)
      }
    }
  }
}

struct Shell: View {
  @EnvironmentObject var m: Model
  var body: some View {
    NavigationSplitView {
      VStack(alignment: .leading, spacing: 0) {
        HStack(spacing: 8) {
          Brand().frame(width: 27, height: 27)
          Text("技术分析研习").font(.headline)
        }.padding(.horizontal, 19).padding(.vertical, 10)
        Divider()
        ScrollView {
          VStack(alignment: .leading, spacing: 4) {
            SectionTitle("工作区")
            nav("资产观察", "square.grid.2x2", m.page == "home" && m.group.isEmpty) { m.showHome() }
            nav("归档资产", "archivebox", m.archive) { m.showHome(archived: true) }
            SectionTitle("资产分组")
            ForEach(
              Array(Set(m.rows.filter { !$0["archived"].flag }.map { $0["group_name"].string }))
                .sorted(), id: \.self
            ) { g in
              nav(g, "folder", m.group == g && m.page == "home") { m.showHome(g) }
            }
            SectionTitle("学习")
            nav(m.practice ? "返回个人工作区" : "历史案例", "book.pages", m.practice) {
              Task { await m.start(practice: !m.practice) }
            }
            if m.practice {
              Text("按交易所收盘日更新").font(.caption).foregroundStyle(.secondary).padding(
                .leading, 18)
            }
          }.padding(10)
        }
        Divider()
        nav("设置与数据", "slider.horizontal.3", false) { m.sheet = "settings" }.padding(10)
      }.background(m.home["ui"]["sidebar"].string.isEmpty ? Color.clear : m.color("sidebar")).navigationSplitViewColumnWidth(min: 168, ideal: 192, max: 225)
    } detail: {
      VStack(spacing: 0) {
        if m.fetching {
          ProgressView("正在打开工作区…").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if m.page == "method" {
          MethodView().id(m.id + (m.method == "environment" ? ".benchmark" : ".asset"))
        } else if m.page == "asset" {
          AssetView().id(m.id)
        } else {
          HomeView()
        }
        if !m.notice.isEmpty {
          Divider()
          HStack {
            Image(systemName: "info.circle")
            Text(m.notice).lineLimit(2).textSelection(.enabled)
            Spacer()
            Button {
              m.notice = ""
            } label: {
              Image(systemName: "xmark")
            }.buttonStyle(.plain)
          }.font(.caption).foregroundStyle(.secondary).padding(.horizontal, 18).padding(
            .vertical, 6)
        }
      }.background(
        m.home["ui"]["background"].string.isEmpty
          ? Color(nsColor: .windowBackgroundColor) : m.color("background"))
      .toolbar {
        ToolbarItem(placement: .navigation) {
          HStack(spacing: 10) {
            Button { Task { await m.navigate(back: true) } } label: { Image(systemName: "chevron.left") }
              .buttonStyle(.borderless).disabled(m.backHistory.isEmpty || m.fetching).help("后退 (⌘[)")
            Button { Task { await m.navigate(back: false) } } label: { Image(systemName: "chevron.right") }
              .buttonStyle(.borderless).disabled(m.forwardHistory.isEmpty || m.fetching).help("前进 (⌘])")
            if m.page == "method" || m.page == "asset" {
              Button("资产观察") { m.showHome() }.buttonStyle(.plain)
              Text("/").foregroundStyle(.tertiary)
              Button(m.id) { m.showAsset() }.buttonStyle(.plain)
              if m.page == "method" {
                Text("/").foregroundStyle(.tertiary)
                Text(titles[m.method] ?? "")
              }
            } else {
              Image(systemName: m.practice ? "book" : "rectangle.3.group")
              Text(m.practice ? "历史案例工作区" : "个人研究工作区")
            }
          }.font(.callout)
        }
        ToolbarItem(placement: .primaryAction) {
          HStack(spacing: 6) {
            if !m.progress.isEmpty || !m.busy.isEmpty {
              ProgressView().controlSize(.small)
              Text(m.progress.isEmpty ? "正在更新 " + m.busy.sorted().joined(separator: "、") : m.progress)
                .lineLimit(1)
            } else if m.practice {
              Label("案例行情", systemImage: "chart.xyaxis.line")
            } else {
              Label("本地数据库", systemImage: "internaldrive")
            }
          }.font(.caption).foregroundStyle(.secondary)
        }
      }
    }
    .tint(m.accent)
    .preferredColorScheme(m.home["ui"]["theme"].string == "dark" ? .dark : .light)
    .sheet(
      isPresented: Binding(
        get: { !m.sheet.isEmpty },
        set: {
          if !$0 {
            m.sheet = ""
          }
        })
    ) {
      if m.sheet == "settings" {
        SettingsPane()
      } else {
        InstrumentForm(edit: m.sheet == "edit")
      }
    }
    .alert(
      "Fourier",
      isPresented: Binding(
        get: { !m.alert.isEmpty },
        set: {
          if !$0 {
            m.alert = ""
          }
        })
    ) {
      Button("好") { m.alert = "" }
    } message: {
      Text(m.alert)
    }
  }

  func nav(_ text: String, _ icon: String, _ active: Bool, _ action: @escaping () -> Void)
    -> some View
  {
    Button(action: action) {
      HStack {
        Image(systemName: icon).frame(width: 19)
        Text(text)
        Spacer()
      }.padding(.horizontal, 9).padding(.vertical, 7).contentShape(Rectangle())
    }.buttonStyle(.plain).background(
      active ? m.accent.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 6)
    ).foregroundStyle(active ? m.accent : .primary)
  }
}

struct Brand: View {
  @EnvironmentObject var m: Model
  var body: some View {
    Canvas { c, s in
      let r = CGRect(origin: .zero, size: s)
      c.fill(
        Path(roundedRect: r, cornerRadius: s.width * 0.24),
        with: .color(m.accent))
      for j in 0..<3 {
        var p = Path()
        for n in 0...48 {
          let x = Double(n) / 48
          let v = sin(x * 6.8 + Double(j) * 0.6) * 0.11
          let pt = CGPoint(
            x: s.width * (0.14 + x * 0.72), y: s.height * (0.32 + Double(j) * 0.15 + v))
          if n == 0 {
            p.move(to: pt)
          } else {
            p.addLine(to: pt)
          }
        }
        c.stroke(p, with: .color(.white.opacity(1 - Double(j) * 0.17)), lineWidth: s.width * 0.047)
      }
    }
  }
}

struct SectionTitle: View {
  let title: String
  init(_ t: String) {
    title = t
  }

  var body: some View {
    Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.leading, 9)
      .padding(.top, 17).padding(.bottom, 5)
  }
}

struct PanelModifier: ViewModifier {
  func body(content: Content) -> some View {
    content.padding(16).frame(maxWidth: .infinity, alignment: .leading).background(
      Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 11)
    ).overlay(RoundedRectangle(cornerRadius: 11).stroke(.primary.opacity(0.085), lineWidth: 1))
  }
}

extension View {
  func panel() -> some View {
    modifier(PanelModifier())
  }
}
struct Badge: View {
  @EnvironmentObject var m: Model
  let state: J
  var body: some View {
    let c = m.color(state.text("tone", "neutral"))
    Text(state.text("label", "待更新")).font(.caption.weight(.medium)).lineLimit(1).padding(
      .horizontal, 7
    ).padding(.vertical, 3).foregroundStyle(c).background(c.opacity(0.11), in: Capsule())
  }
}

struct Spark: View {
  let values: [Double]
  let tint: Color
  var body: some View {
    Canvas { ctx, size in
      guard values.count > 1, let hi = values.max(), let lo = values.min() else { return }
      var p = Path()
      for (i, v) in values.enumerated() {
        let pt = CGPoint(
          x: size.width * Double(i) / Double(values.count - 1),
          y: (size.height - 3) * (1 - (v - lo) / max(hi - lo, 0.00000001)) + 1.5)
        if i == 0 {
          p.move(to: pt)
        } else {
          p.addLine(to: pt)
        }
      }
      ctx.stroke(p, with: .color(tint), lineWidth: 1.6)
    }.accessibilityHidden(true)
  }
}

struct HomeView: View {
  @EnvironmentObject var m: Model
  @ViewState var order = 11
  @ViewState var asc = true
  let headers = [
    "标的", "分组", "收盘 / 涨跌", "阶段（周）", "模板", "MRS", "距年内高点", "财报锚偏离", "缠论 · 日", "缠论 · 周", "近期事件",
    "数据状态",
  ]
  let widths: [CGFloat] = [150, 62, 106, 120, 71, 65, 85, 90, 140, 140, 165, 115]
  func eventRank(_ row: J) -> Int {
    let tones = row["events"].array.map { $0["tone"].string }
    return tones.contains("negative")
      ? 0 : tones.contains("caution") ? 1 : tones.contains("positive") ? 2 : tones.isEmpty ? 4 : 3
  }

  func metric(_ row: J, _ method: String, _ key: String) -> Double? {
    row.card(method)["metrics"].array.first { $0["key"].string == key }?["value"].number
  }

  func field(_ r: J, _ col: Int) -> String {
    switch col {
    case 0: return r["name"].string
    case 1: return r["group_name"].string
    case 2: return r.numberText("close")
    case 3:
      let s = r.card("stage")
      return s["status"].text("label")
        + (metric(r, "stage", "weeks").map { " · \(Int($0))周" } ?? "")
    case 4: return r.card("trend_template")["status"].text("label")
    case 5, 6, 7:
      let n =
        col == 5
        ? metric(r, "stage", "mrs")
        : col == 6 ? metric(r, "trend_template", "high_gap") : metric(r, "avwap", "earn_pct")
      return n.map { String(format: "%.2f", $0) + (col == 5 ? "" : "%") } ?? "—"
    case 8, 9:
      let c = r.card(col == 8 ? "chan_d" : "chan_w")
      return c["status"].text("label")
        + (c["headline"].string.components(separatedBy: " · ").last.map { " · " + $0 } ?? "")
    case 10: return r["events"].array.first?.text("label") ?? "—"
    default: return r.text("status", "待更新")
    }
  }

  var visible: [J] {
    m.rows.filter { row in
      row["archived"].flag == m.archive && (m.group.isEmpty || row["group_name"].string == m.group)
        && (m.search.isEmpty
          || (row["name"].string + row["id"].string).localizedCaseInsensitiveContains(m.search))
    }
    .sorted { a, b in
      let ra = eventRank(a)
      let rb = eventRank(b)
      if ra != rb {
        return ra < rb
      }
      func numeric(_ r: J) -> Double? {
        switch order {
        case 2: return r["close"].number
        case 4: return metric(r, "trend_template", "score")
        case 5: return metric(r, "stage", "mrs")
        case 6: return metric(r, "trend_template", "high_gap")
        case 7: return metric(r, "avwap", "earn_pct")
        default: return nil
        }
      }
      if [2, 4, 5, 6, 7].contains(order) {
        let lhs = numeric(a)
        let rhs = numeric(b)
        if lhs != rhs {
          guard let lhs else { return false }
          guard let rhs else { return true }
          return asc ? lhs < rhs : lhs > rhs
        }
      }
      func key(_ r: J) -> String {
        field(r, order)
      }
      return asc
        ? key(a).localizedStandardCompare(key(b)) == .orderedAscending
        : key(b).localizedStandardCompare(key(a)) == .orderedAscending
    }
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 21) {
        HStack {
          VStack(alignment: .leading, spacing: 5) {
            Text(m.archive ? "归档资产" : m.group.isEmpty ? "资产观察" : m.group).font(
              .system(size: 29, weight: .semibold))
            Text(
              m.practice
                ? "行情按各市场收盘日更新，可在方法页逐日回放。"
                : "\(m.rows.filter { !$0["archived"].flag && $0["market"].string != "IDX" }.count) 只自选资产   ·   \(m.rows.filter { !$0["archived"].flag && $0["market"].string == "IDX" }.count) 个指数"
            ).foregroundStyle(.secondary)
          }
          Spacer()
          Group {
            Button {
              Task { await m.updateAll() }
            } label: {
              Label("全部更新", systemImage: "arrow.clockwise")
            }.disabled(!m.progress.isEmpty || m.home["readonly"].flag)
          }
          if !m.practice {
            Button {
              m.editRow = J()
              m.sheet = "add"
            } label: {
              Label("添加资产", systemImage: "plus")
            }.buttonStyle(.borderedProminent).disabled(m.home["readonly"].flag)
          }
        }
        if !m.archive {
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
                      Text(row["code"].string).font(.caption.monospaced()).foregroundStyle(
                        .secondary)
                    }
                    HStack(alignment: .bottom) {
                      Text(row.numberText("close")).font(
                        .system(size: 23, weight: .medium, design: .rounded)
                      ).monospacedDigit()
                      Spacer()
                      Spark(values: row["spark"].array.compactMap(\.number), tint: m.accent).frame(
                        width: 66, height: 24)
                    }
                    HStack {
                      Badge(state: row.card("stage")["status"])
                      Spacer()
                      Text(row.text("last", "尚无行情")).font(.caption).foregroundStyle(.secondary)
                    }
                  }.panel()
                }.buttonStyle(.plain)
              }
            }
          }
        }
        HStack {
          Text(m.archive ? "已归档" : "资产列表").font(.headline)
          Text("\(visible.count)").foregroundStyle(.secondary)
          Spacer()
          HStack {
            Image(systemName: "magnifyingglass")
            TextField("搜索名称或代码", text: $m.search).textFieldStyle(.plain)
          }.foregroundStyle(.secondary).padding(6).frame(width: 190).background(
            .primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
        }
        ScrollView(.horizontal) {
          VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
              ForEach(headers.indices, id: \.self) { n in
                Button {
                  if order == n {
                    asc.toggle()
                  } else {
                    order = n
                    asc = true
                  }
                } label: {
                  HStack(spacing: 3) {
                    Text(headers[n])
                    if order == n {
                      Image(systemName: asc ? "chevron.up" : "chevron.down").font(.caption2)
                    }
                  }.frame(width: widths[n], alignment: .leading)
                }.buttonStyle(.plain)
              }
            }.font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(11).background(
              .primary.opacity(0.04))
            ForEach(visible, id: \.selfID) { r in
              let rank = eventRank(r)
              HStack(spacing: 0) {
                ForEach(headers.indices, id: \.self) { n in
                  VStack(alignment: .leading, spacing: 3) {
                    Text(field(r, n)).lineLimit(1)
                    if n == 0 || n == 2 || n == 11 {
                      Text(
                        n == 0
                          ? r["id"].string
                          : n == 11 ? r.text("primary_source", "—") : r.numberText("change") + "%"
                      ).font(.caption.monospacedDigit()).foregroundStyle(
                        n == 2 && r["change"].number != nil
                          ? m.color((r["change"].number ?? 0) >= 0 ? "up_color" : "down_color")
                          : .secondary)
                    }
                  }
                  .frame(width: widths[n], alignment: .leading).help(field(r, n))
                }
              }.font(.callout.monospacedDigit()).padding(.horizontal, 11).frame(height: 52)
                .background(
                  rank < 2
                    ? m.color("caution").opacity(0.09)
                    : rank == 2 ? m.color("positive").opacity(0.07) : .clear
                )
                .contentShape(Rectangle()).onTapGesture {
                  if !m.archive {
                    Task { await m.open(r["id"].string) }
                  }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(r["name"].string + " " + r.selfID)
                .accessibilityAddTraits(.isButton)
                .accessibilityAction {
                  if !m.archive {
                    Task { await m.open(r.selfID) }
                  }
                }
                .contextMenu { RowMenu(row: r) }
              Divider()
            }
          }
        }.background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        if visible.isEmpty {
          ContentUnavailableView("没有匹配的资产", systemImage: "tray", description: Text("可以更改分组或搜索条件。"))
        }
        if !m.practice, !m.archive, m.rows.allSatisfy({ $0["market"].string == "IDX" }) {
          HStack(spacing: 15) {
            Image(systemName: "book.pages").font(.title).foregroundStyle(m.accent)
            VStack(alignment: .leading, spacing: 4) {
              Text("从一段真实行情开始").font(.headline)
              Text("用英伟达、腾讯或贵州茅台的历史数据，练习阶段判断和逐根回放。").foregroundStyle(.secondary)
            }
            Spacer()
            Button("打开历史案例") { Task { await m.start(practice: true) } }
          }.panel()
        }
      }.padding(25)
    }
  }
}

extension J {
  var selfID: String {
    self["id"].string
  }
}
struct RowMenu: View {
  @EnvironmentObject var m: Model
  let row: J
  var body: some View {
    if row["archived"].flag {
      Button("恢复资产") { Task { _ = await m.act("restore", ["id": row.selfID]) } }
    } else {
      if !m.home["readonly"].flag {
        Button("增量更新") { Task { await m.synchronize(row.selfID, withBenchmark: true) } }
        Button("强制全量更新") { Task { await m.synchronize(row.selfID, mode: "full") } }
        Menu("切换数据源并全量比较") {
          ForEach(["windpy", "akshare", "yfinance"], id: \.self) { src in
            Button(src) { Task { await m.synchronize(row.selfID, mode: "full", source: src) } }
          }
        }
      }
      Button("编辑资料与基准…") {
        m.editRow = row
        m.sheet = "edit"
      }
      Button("归档资产") {
        Task {
          _ = await m.act("archive", ["id": row.selfID])
          m.showHome()
        }
      }
    }
  }
}
