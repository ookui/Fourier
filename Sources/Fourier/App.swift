import FourierEngine
import AppKit
import SwiftUI

@main enum FourierMain {
  @MainActor static func main() async {
    let args = CommandLine.arguments
    if args.dropFirst().first == "--wind-worker" {
      WindWorker.run(frameworks: Bundle.main.privateFrameworksURL ?? Bundle.main.bundleURL)
    } else {
      FourierApp.main()
    }
  }
}

struct FourierApp: App {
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
        ) { _ in model.stopAll() }
    }
    .windowToolbarStyle(.unifiedCompact(showsTitle: false))
    .defaultSize(width: 1380, height: 860)
    .commands {
      CommandGroup(after: .newItem) {
        Button("添加资产…") {
          model.editRow = J()
          model.sheet = "add"
        }.keyboardShortcut("n").disabled(model.home["readonly"].flag)
        Button("快速打开资产…") { model.sheet = "quick" }.keyboardShortcut("k")
          .disabled(model.fetching || model.rows.isEmpty)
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
        Button("全部资产") { model.showHome() }.keyboardShortcut("1")
        Button("更新当前资产") { Task { await model.synchronize(model.id, withBenchmark: true, live: true) } }
          .disabled(model.id.isEmpty || model.home["readonly"].flag)
        Button("全部更新") { Task { await model.updateAll() } }.disabled(model.home["readonly"].flag)
        Divider()
        ForEach(Array(methodOrder.enumerated()), id: \.element) { n, key in
          Button(titles[key] ?? key) { model.drill(key) }
            .keyboardShortcut(KeyEquivalent(Character(String(n + 1))), modifiers: .option)
            .disabled(model.page != "asset" || !model.sheet.isEmpty)
        }
        Divider()
        Button("开关历史回放") { model.requestReplay(0) }.keyboardShortcut("r", modifiers: .option)
          .disabled(model.page != "asset" || !model.sheet.isEmpty)
        Button("回放上一根") { model.requestReplay(-1) }.keyboardShortcut(.leftArrow, modifiers: .option)
          .disabled(model.page != "asset" || !model.sheet.isEmpty)
        Button("回放下一根") { model.requestReplay(1) }.keyboardShortcut(.rightArrow, modifiers: .option)
          .disabled(model.page != "asset" || !model.sheet.isEmpty)
      }
      CommandGroup(replacing: .help) {
        Button("Fourier 使用说明") { model.sheet = "guide" }.keyboardShortcut("?", modifiers: .command)
      }
    }
  }
}

struct Shell: View {
  @EnvironmentObject var m: Model
  @AppStorage("FourierLessonsCollapsed") var lessonsCollapsed = false
  /// Expanded asset groups in the sidebar, one "g:<name>" entry per group, separated by U+001F.
  @AppStorage("FourierExpandedGroups") var expandedGroups = ""
  var body: some View {
    NavigationSplitView {
      VStack(alignment: .leading, spacing: 0) {
        HStack(spacing: 10) {
          Brand().frame(width: 32, height: 32)
          Text("Fourier").font(.system(size: 21, weight: .semibold, design: .rounded))
        }.padding(.horizontal, 17).padding(.vertical, 9)
        Divider()
        ScrollView {
          VStack(alignment: .leading, spacing: 2) {
            SidebarHeader("资产")
            nav("全部资产", "square.grid.2x2", isList && !m.archive && m.group.isEmpty,
                count: m.rows.filter { !$0["archived"].flag }.count) { m.showHome() }
            ForEach(
              Array(Set(m.rows.filter { !$0["archived"].flag }.map { $0["group_name"].string }))
                .sorted(), id: \.self
            ) { g in
              let items = m.rows.filter { !$0["archived"].flag && $0["group_name"].string == g }
              groupRow(g, items: items)
              if items.count > 1, isExpanded(g) {
                ForEach(items, id: \.selfID) { row in
                  nav(row.text("name", row.selfID), "", m.page == "asset" && m.id == row.selfID,
                      leading: 52, help: row.selfID) {
                    Task { await m.open(row.selfID, inGroup: g) }
                  }.contextMenu { RowMenu(row: row) }
                }
              }
            }
            nav("归档", "archivebox", m.archive, count: m.rows.filter { $0["archived"].flag }.count) {
              m.showHome(archived: true)
            }
            SidebarHeader("指标学习", collapsed: $lessonsCollapsed)
            if !lessonsCollapsed {
              ForEach(lessons, id: \.key) { l in
                nav(l.title, l.icon, m.page == "learn" && m.lesson == l.key, tint: m.methodColor(l.color)) {
                  m.showLesson(l.key)
                }
              }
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
        } else if m.page == "asset" {
          Workbench().id(m.id)
        } else if m.page == "learn" {
          LessonView(key: m.lesson)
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
            if m.page == "asset" {
              Button(m.group.isEmpty ? "全部资产" : groupTitle(m.group)) { m.showHome(m.group) }.buttonStyle(.plain)
              Text("/").foregroundStyle(.tertiary)
              Button(m.overview["instrument"].text("name", m.id)) { m.drill("summary") }.buttonStyle(.plain)
              Text("/").foregroundStyle(.tertiary)
              Text((titles[m.method] ?? "") + (m.method == "environment" ? " · " + m.benchmarkLabel : ""))
            } else if m.page == "learn" {
              Image(systemName: "graduationcap")
              Text("指标学习")
              Text("/").foregroundStyle(.tertiary)
              Text(lessons.first { $0.key == m.lesson }?.title ?? "")
            } else {
              Image(systemName: "rectangle.3.group")
              Text("我的资产")
            }
          }.font(.callout)
        }
        ToolbarItem(placement: .primaryAction) {
          HStack(spacing: 6) {
            if !m.progress.isEmpty || !m.busy.isEmpty {
              ProgressView().controlSize(.small)
              Text(m.progress.isEmpty ? "正在更新 " + m.busy.sorted().joined(separator: "、") : m.progress)
                .lineLimit(1)
            } else {
              Label("本地数据库", systemImage: "internaldrive")
            }
            Button { m.sheet = "guide" } label: { Image(systemName: "questionmark.circle") }
              .buttonStyle(.borderless).help("使用说明（⌘?）")
          }.font(.caption).foregroundStyle(.secondary)
        }
      }
    }
    .tint(m.accent)
    .preferredColorScheme(m.dark ? .dark : .light)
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
      } else if m.sheet == "guide" {
        GuideSheet()
      } else if m.sheet == "quick" {
        QuickOpen()
      } else {
        InstrumentForm(edit: m.sheet == "edit")
      }
    }
    .confirmationDialog(
      "删除" + m.pendingDelete.text("name", m.pendingDelete.selfID) + "？",
      isPresented: Binding(get: { !m.pendingDelete.empty }, set: { if !$0 { m.pendingDelete = J() } }),
      titleVisibility: .visible
    ) {
      let row = m.pendingDelete
      Button("删除", role: .destructive) { Task { await m.deleteAsset(row) } }
      if !row["archived"].flag {
        Button("改为归档") {
          Task {
            _ = await m.act("archive", ["id": row.selfID])
            if m.id == row.selfID { m.showHome() }
          }
        }
      }
      Button("取消", role: .cancel) {}
    } message: {
      Text("将永久删除 \(m.pendingDelete.selfID) 的行情、复权因子、财报日、锚点和分析记录，不能撤销。已有笔记会先导出到工作目录的“已删除资产”文件夹。只是暂时不看的话，可以改为归档。")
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

  func groupTitle(_ g: String) -> String {
    g.isEmpty ? "未分组" : g
  }

  /// The asset list pages, as opposed to an asset or a lesson.
  var isList: Bool {
    m.page == "home" || m.page == "archive"
  }

  /// Sidebar row. An empty icon leaves the image out; `disclosure` adds a chevron that points down when expanded.
  func nav(
    _ text: String, _ icon: String, _ active: Bool, count: Int? = nil, leading: CGFloat = 9,
    tint: Color? = nil, disclosure: Bool? = nil, help: String = "", _ action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      HStack {
        if !icon.isEmpty {
          Image(systemName: icon).frame(width: 19).foregroundStyle(active ? m.accent : (tint ?? .primary))
        }
        Text(text).lineLimit(1).truncationMode(.tail)
        Spacer(minLength: 4)
        if let count { Text("\(count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
        if let disclosure {
          Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.secondary).rotationEffect(.degrees(disclosure ? 90 : 0))
        }
      }.padding(.leading, leading).padding(.trailing, 9).padding(.vertical, 7).contentShape(Rectangle())
    }.buttonStyle(.plain).background(
      active ? m.accent.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 6)
    ).hoverHighlight(radius: 6, strength: active ? 0.03 : 0.05)
    .foregroundStyle(active ? m.accent : .primary)
    .help(help)
  }

  /// A group folder: with several assets it expands or collapses in place; with one asset it opens that asset.
  @ViewBuilder
  func groupRow(_ g: String, items: [J]) -> some View {
    if items.count > 1 {
      let expanded = isExpanded(g)
      nav(groupTitle(g), expanded ? "folder.fill" : "folder", isList && !m.archive && m.group == g,
          count: items.count, leading: 25, disclosure: expanded, help: expanded ? "收起" : "展开") {
        withAnimation(.easeInOut(duration: 0.15)) { toggleGroup(g) }
      }
    } else if let only = items.first {
      nav(groupTitle(g), "folder", m.page == "asset" && m.id == only.selfID, count: 1, leading: 25,
          help: "打开 " + only.text("name", only.selfID)) {
        Task { await m.open(only.selfID, inGroup: g) }
      }
    }
  }

  private var expandedSet: Set<String> {
    Set(expandedGroups.split(separator: "\u{1F}").map(String.init))
  }

  func isExpanded(_ g: String) -> Bool {
    expandedSet.contains("g:" + g)
  }

  func toggleGroup(_ g: String) {
    var set = expandedSet
    if set.remove("g:" + g) == nil { set.insert("g:" + g) }
    expandedGroups = set.sorted().joined(separator: "\u{1F}")
  }
}

/// App mark: the bundle's own icon, rendered at build time by scripts/icon.swift from
/// [ui] icon_style, so the sidebar and the Dock always show the same drawing.
/// The icon canvas keeps 32 of 512 units of margin around the tile; scale it so the tile fills the frame.
struct Brand: View {
  var body: some View {
    GeometryReader { geo in
      Image(nsImage: NSApp.applicationIconImage)
        .resizable()
        .interpolation(.high)
        .frame(width: geo.size.width * 512 / 448, height: geo.size.height * 512 / 448)
        .position(x: geo.size.width / 2, y: geo.size.height / 2)
    }
  }
}

/// Top-level sidebar section (资产, 指标学习). A binding adds a collapse chevron.
struct SidebarHeader: View {
  let title: String
  var collapsed: Binding<Bool>?
  init(_ t: String, collapsed: Binding<Bool>? = nil) {
    title = t
    self.collapsed = collapsed
  }

  var body: some View {
    HStack {
      Text(title).font(.system(size: 15, weight: .semibold))
      Spacer()
      if let collapsed {
        Image(systemName: "chevron.down").font(.system(size: 11, weight: .semibold))
          .foregroundStyle(.secondary)
          .rotationEffect(.degrees(collapsed.wrappedValue ? -90 : 0))
      }
    }
    .padding(.leading, 9).padding(.trailing, 9).padding(.top, 16).padding(.bottom, 6)
    .contentShape(Rectangle())
    .onTapGesture {
      guard let collapsed else { return }
      withAnimation(.easeInOut(duration: 0.18)) { collapsed.wrappedValue.toggle() }
    }
    .help(collapsed == nil ? "" : (collapsed!.wrappedValue ? "展开" : "折叠"))
    .accessibilityAddTraits(collapsed == nil ? [.isHeader] : [.isHeader, .isButton])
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
  @EnvironmentObject var m: Model
  func body(content: Content) -> some View {
    content.padding(16).frame(maxWidth: .infinity, alignment: .leading).background(
      m.surface, in: RoundedRectangle(cornerRadius: 11)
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
        Button("增量更新") { Task { await m.synchronize(row.selfID, withBenchmark: true, live: true) } }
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
    if !m.home["readonly"].flag {
      Divider()
      Button("删除资产…", role: .destructive) { m.pendingDelete = row }
    }
  }
}
