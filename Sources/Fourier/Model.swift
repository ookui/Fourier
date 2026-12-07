import FourierEngine
import AppKit
import SwiftUI

/// Select the SwiftUI property wrapper explicitly for Command Line Tools builds.
typealias ViewState<Value> = SwiftUI.State<Value>

struct J {
  var raw: Any
  init(_ value: Any = NSNull()) {
    raw = value
  }

  subscript(_ key: String) -> J {
    J((raw as? [String: Any])?[key] ?? NSNull())
  }

  var string: String {
    raw as? String ?? ""
  }

  var number: Double? {
    (raw as? NSNumber)?.doubleValue
  }

  var flag: Bool {
    (raw as? NSNumber)?.boolValue ?? false
  }

  var array: [J] {
    (raw as? [Any] ?? []).map(J.init)
  }

  var object: [String: Any] {
    raw as? [String: Any] ?? [:]
  }

  var empty: Bool {
    raw is NSNull
  }

  func text(_ key: String, _ fallback: String = "—") -> String {
    let s = self[key].string
    return s.isEmpty ? fallback : s
  }

  func numberText(_ key: String, _ digits: Int = 2) -> String {
    guard let n = self[key].number else { return "—" }
    return n.formatted(.number.precision(.fractionLength(digits)))
  }

  func card(_ method: String) -> J {
    self["cards"].array.first { $0["method"].string == method } ?? J()
  }
}

extension Color {
  init(hex: String) {
    let n = UInt64(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) ?? 0
    self.init(
      red: Double(n >> 16 & 255) / 255, green: Double(n >> 8 & 255) / 255,
      blue: Double(n & 255) / 255)
  }
}

let methods = [
  "summary", "stage", "trend_template", "avwap", "volume_profile", "chan_d", "chan_w", "levels",
]
/// Order of the workbench method list and of the ⌥1–⌥9 shortcuts.
let methodOrder = methods + ["environment"]
let titles = [
  "summary": "综合摘要", "stage": "阶段与相对强度", "trend_template": "趋势模板", "avwap": "锚定 VWAP",
  "volume_profile": "成交量分布", "chan_d": "缠论 · 日线", "chan_w": "缠论 · 周线", "levels": "关键价位梯",
  "environment": "基准环境",
]
let icons = [
  "summary": "text.alignleft", "stage": "waveform.path.ecg", "trend_template": "checklist",
  "avwap": "scope", "volume_profile": "chart.bar.xaxis",
  "chan_d": "point.topleft.down.to.point.bottomright.curvepath",
  "chan_w": "point.topleft.down.to.point.bottomright.curvepath", "levels": "square.3.layers.3d",
  "environment": "globe.asia.australia",
]

struct ResearchLocation: Equatable {
  var page = "home"
  var group = ""
  var id = ""
  var selected: [String] = []
  /// Lesson key while page == "learn".
  var lesson = ""
}

/// 指标学习: one illustrated page per method, bundled under Resources/learn.
let lessons: [(key: String, title: String, icon: String, color: String)] = [
  ("stage", "阶段与相对强度", "waveform.path.ecg", "stage"),
  ("trend_template", "趋势模板", "checklist", "trend_template"),
  ("avwap", "锚定 VWAP", "scope", "avwap"),
  ("volume_profile", "成交量分布", "chart.bar.xaxis", "volume_profile"),
  ("chan", "缠论", "point.topleft.down.to.point.bottomright.curvepath", "chan_d"),
  ("levels", "关键价位梯", "square.3.layers.3d", "levels"),
  ("playbook", "组合使用：场景要点", "rectangle.split.3x1", "summary"),
]

/// Lesson that explains a workbench method.
func lessonKey(_ method: String) -> String {
  ["chan_d": "chan", "chan_w": "chan", "summary": "playbook", "environment": "stage"][method] ?? method
}

@MainActor final class Model: ObservableObject {
  @Published var home = J() {
    didSet {
      // Remember the appearance so the next launch, and a workspace reopen, paint it before the
      // configuration arrives instead of flashing the other theme.
      let theme = home["ui"]["theme"].string
      if !theme.isEmpty { UserDefaults.standard.set(theme, forKey: "FourierTheme") }
    }
  }
  @Published var overview = J()
  @Published var page = "home"
  @Published var id = ""
  @Published private(set) var selectedMethods: [String] = []
  @Published private(set) var backHistory: [ResearchLocation] = []
  @Published private(set) var forwardHistory: [ResearchLocation] = []
  var method: String { selectedMethods.last ?? "summary" }
  /// Methods whose layers are drawn on top of the focused method.
  var overlays: [String] { Array(selectedMethods.dropLast()) }
  /// Replay requests from the menu: delta 0 toggles replay, ±1 steps one bar.
  @Published private(set) var replayTick = 0
  private(set) var replayDelta = 0
  func requestReplay(_ delta: Int) {
    replayDelta = delta
    replayTick += 1
  }
  @Published private(set) var lesson = ""
  var location: ResearchLocation {
    ResearchLocation(page: page, group: group, id: id, selected: selectedMethods, lesson: lesson)
  }

  func visit(_ destination: ResearchLocation) {
    guard destination != location else { return }
    backHistory.append(location)
    forwardHistory.removeAll()
    display(destination)
  }

  private func display(_ destination: ResearchLocation) {
    if id != destination.id { overview = J() }
    page = destination.page
    id = destination.id
    group = destination.group
    selectedMethods = destination.selected
    lesson = destination.lesson
  }

  func navigate(back: Bool) async {
    guard sheet.isEmpty, !fetching else { return }
    let destination: ResearchLocation
    if back {
      guard let prior = backHistory.popLast() else { return }
      forwardHistory.append(location)
      destination = prior
    } else {
      guard let next = forwardHistory.popLast() else { return }
      backHistory.append(location)
      destination = next
    }
    let oldID = id
    display(destination)
    if !id.isEmpty, oldID != id { await loadOverview(id) }
  }
  @Published var group = ""
  @Published var search = ""
  @Published var alert = ""
  @Published var notice = ""
  @Published var sheet = ""
  @Published var editRow = J()
  @Published var busy = Set<String>()
  @Published var progress = ""
  @Published var fetching = false
  var engine: (any Engine)?
  private var batchID: UUID?
  var root: String {
    UserDefaults.standard.string(forKey: "FourierWorkspace") ?? ""
  }

  var archive: Bool {
    page == "archive"
  }

  var rows: [J] {
    home["rows"].array
  }

  var accent: Color {
    color("accent")
  }

  /// One steady colour for controls: chart tools, add buttons.
  var control: Color {
    color("control")
  }

  /// Name and code of the current asset's benchmark, shown wherever the 基准 view is on screen.
  var benchmarkLabel: String {
    let id = overview["instrument"]["bench_id"].string
    guard !id.isEmpty else { return "" }
    let name = rows.first { $0["id"].string == id }?["name"].string ?? ""
    let code = id.split(separator: ":").last.map(String.init) ?? id
    return name.isEmpty ? id : name + " " + code
  }

  /// The light interface is the default; [ui.dark] overrides the [ui] colours while it is on.
  /// Before the configuration is read, the theme of the last opened workspace is used.
  var dark: Bool {
    let theme = home["ui"]["theme"].string
    return (theme.isEmpty ? UserDefaults.standard.string(forKey: "FourierTheme") : theme) == "dark"
  }

  /// One [ui] value, taken from [ui.dark] first while the dark interface is on.
  func uiValue(_ key: String, in table: String? = nil) -> J {
    let base = table.map { home["ui"][$0] } ?? home["ui"]
    if dark {
      let override = table.map { home["ui"]["dark"][$0] } ?? home["ui"]["dark"]
      if !override[key].string.isEmpty { return override[key] }
    }
    return base[key]
  }

  func color(_ key: String) -> Color {
    var resolved = key
    if home["ui"]["red_up"].flag {
      if key == "up_color" { resolved = "down_color" }
      if key == "down_color" { resolved = "up_color" }
    }
    let value = uiValue(resolved).string
    return value.isEmpty ? .accentColor : Color(hex: value)
  }

  /// Ground of panels and cards: [ui.dark] panel when dark, the system control colour when light.
  var surface: Color {
    let hex = uiValue("panel").string
    return dark && !hex.isEmpty ? Color(hex: hex) : Color(nsColor: .controlBackgroundColor)
  }

  /// [ui] with the [ui.dark] colours merged in while dark, for the lesson pages.
  var themedUI: [String: Any] {
    var ui = home["ui"].object
    guard dark else { return ui }
    for (key, value) in home["ui"]["dark"].object {
      if let table = value as? [String: Any] {
        var merged = ui[key] as? [String: Any] ?? [:]
        merged.merge(table) { _, new in new }
        ui[key] = merged
      } else {
        ui[key] = value
      }
    }
    return ui
  }

  private var opening = UUID()
  private var pendingOpen: Task<any Engine, Error>?
  private var healthTask: Task<Void, Never>?

  func stopAll() {
    opening = UUID()
    healthTask?.cancel()
    pendingOpen?.cancel()
    engine?.stop()
    engine = nil
  }

  /// Chart appearance from [ui.chart]: a Bloomberg-style dark canvas.
  var chart: J {
    home["ui"]["chart"]
  }

  /// One [ui.chart] value; with the light interface, [ui.chart.light] is read first.
  /// `table` names a nested table such as roles or tones.
  func chartValue(_ key: String, in table: String? = nil) -> J {
    if !dark {
      let light = table.map { chart["light"][$0] } ?? chart["light"]
      if !light[key].empty { return light[key] }
    }
    return (table.map { chart[$0] } ?? chart)[key]
  }

  func chartColor(_ key: String, _ fallback: String) -> Color {
    let hex = chartValue(key).string
    return Color(hex: hex.isEmpty ? fallback : hex)
  }

  func chartNumber(_ key: String, _ fallback: Double) -> Double {
    chartValue(key).number ?? fallback
  }

  /// Colour of a chart role, or "" when [ui.chart.roles] does not list it.
  func chartRole(_ key: String) -> String {
    chartValue(key, in: "roles").string
  }

  /// Bullish and bearish meaning on the chart (MACD bars, buy / sell marks), in the candles' colour family.
  /// With candles = "quote" it follows the quote colours of [ui], including 红涨绿跌.
  func chartTrend(up: Bool) -> Color {
    if chart["candles"].string == "quote" { return color(up ? "up_color" : "down_color") }
    return up ? chartColor("positive", "#3D4450") : chartColor("negative", "#1F6FE5")
  }

  /// Scenario reference price colours on the dark chart, from [ui.chart.tones].
  func chartTone(_ key: String) -> String {
    let hex = chartValue(key, in: "tones").string
    return hex.isEmpty ? uiValue(key).string : hex
  }

  /// One fallback colour from the chart palette.
  func chartPalette(_ n: Int) -> Color {
    var colors = chartValue("palette").array.map(\.string)
    if colors.isEmpty { colors = home["ui"]["palette"].array.map(\.string) }
    guard !colors.isEmpty else { return accent }
    return Color(hex: colors[((n % colors.count) + colors.count) % colors.count])
  }

  /// Colour of one chart layer: its own style colour, its role in [ui.chart.roles], or the chart palette.
  func layerColor(_ layer: J, index n: Int) -> Color {
    let hex = layer["style"]["hex"].string
    if !hex.isEmpty { return Color(hex: hex) }
    // Ladder levels share one accent colour; position and the S / R label tell support from resistance.
    if !layer["style"]["tone"].string.isEmpty {
      let hex = chartRole("ladder")
      return Color(hex: hex.isEmpty ? "#D9650A" : hex)
    }
    for key in layerRoleKeys(layer["id"].string) {
      let role = chartRole(key)
      if !role.isEmpty { return Color(hex: role) }
    }
    return chartPalette(Int(layer["style"]["colorIndex"].number ?? Double(n)))
  }

  /// Role keys for a layer id: overlay prefixes removed; AVWAP anchors and bands share their curve's key.
  func layerRoleKeys(_ id: String) -> [String] {
    var base = id
    if base.hasPrefix("overlay_") {
      let rest = String(base.dropFirst("overlay_".count))
      for method in (methods + ["environment"]).sorted(by: { $0.count > $1.count })
      where rest.hasPrefix(method + "_") {
        base = String(rest.dropFirst(method.count + 1))
        break
      }
    }
    var keys = [base]
    for suffix in ["_anchor", "_sigma1", "_sigma2"] where base.hasSuffix(suffix) {
      keys.append(String(base.dropLast(suffix.count)))
    }
    return keys
  }

  /// Tana-style colour of one analysis method, from [ui.method_colors].
  func methodColor(_ key: String) -> Color {
    let hex = uiValue(key, in: "method_colors").string
    return hex.isEmpty ? accent : Color(hex: hex)
  }

  /// Scenario and state colours from [ui.scenario_colors].
  func tag(_ key: String) -> Color {
    let hex = uiValue(key, in: "scenario_colors").string
    return hex.isEmpty ? accent : Color(hex: hex)
  }

  /// Opens the workspace. `chosen` switches to another folder; `restart` reloads changed settings.
  func start(root chosen: String? = nil, restart: Bool = false) async {
    if chosen != nil {
      backHistory.removeAll()
      forwardHistory.removeAll()
    }
    let keep = location
    let ticket = UUID()
    opening = ticket
    healthTask?.cancel()
    engine?.stop()
    engine = nil
    batchID = nil
    busy = []
    progress = ""
    overview = J()
    // A restart keeps the page; a new folder starts at the asset list.
    display(chosen == nil && keep.page == "learn" ? keep : ResearchLocation())
    notice = ""
    if let chosen {
      UserDefaults.standard.set(chosen, forKey: "FourierWorkspace")
    }
    home = J()
    fetching = true
    do {
      let path = root
      let prior = pendingOpen
      prior?.cancel()
      let next = Task.detached(priority: .userInitiated) {
        // A prior open may already own this directory's advisory lock.
        if let prior, let retired = try? await prior.value { retired.stop() }
        try Task.checkCancellation()
        return try openEngine(root: path, resources: Bundle.main.resourceURL!, executable: Bundle.main.executableURL)
      }
      pendingOpen = next
      let e = try await next.value
      guard opening == ticket else { e.stop(); return }
      pendingOpen = nil
      engine = e
      let h = try await e.call("home")
      guard engine === e else { return }
      home = h
      notice = h["warning"].string
      fetching = false
      if !h["readonly"].flag {
        healthTask = Task {
          await e.checkSources()
          if !Task.isCancelled, engine === e { await refresh() }
        }
        await updateAll(staleOnly: true)
      }
      return
    } catch {
      guard opening == ticket else { return }
      pendingOpen = nil
      alert = error.localizedDescription
    }
    fetching = false
  }

  func call(_ op: String, _ args: [String: Any] = [:]) async throws -> J {
    guard let engine else { throw EngineFailure("工作区尚未打开") }
    return try await engine.call(op, args)
  }

  func refresh() async {
    guard let e = engine else { return }
    do {
      let h = try await e.call("home")
      if engine === e {
        home = h
      }
    } catch {
      if engine === e {
        alert = error.localizedDescription
      }
    }
  }

  func showHome(_ group: String = "", archived: Bool = false) {
    visit(ResearchLocation(page: archived ? "archive" : "home", group: group))
  }

  func showAsset() {
    visit(ResearchLocation(page: "asset", group: group, id: id))
  }

  func showLesson(_ key: String) {
    visit(ResearchLocation(page: "learn", group: group, lesson: key))
  }

  /// Opens an asset. `inGroup` sets the breadcrumb group, e.g. when picked from a sidebar folder.
  func open(_ target: String, inGroup: String? = nil) async {
    let e = engine
    visit(ResearchLocation(page: "asset", group: inGroup ?? group, id: target))
    await loadOverview(target)
    guard id == target, engine === e, !home["readonly"].flag else { return }
    await synchronize(target, withBenchmark: true, live: true)
  }

  func loadOverview(_ target: String) async {
    let e = engine
    do {
      let value = try await call("overview", ["id": target])
      if id == target, engine === e {
        overview = value
      }
    } catch {
      if engine === e {
        alert = error.localizedDescription
      }
    }
  }

  func synchronize(
    _ target: String, mode: String = "incremental", source: String? = nil,
    withBenchmark: Bool = false, live: Bool = false
  ) async {
    guard !busy.contains(target), let e = engine else { return }
    busy.insert(target)
    defer {
      if engine === e {
        busy.remove(target)
      }
    }
    do {
      var args: [String: Any] = ["id": target, "mode": mode]
      if let source {
        args["source"] = source
      }
      // A manual update also reads the unclosed bar while the market trades.
      if live {
        args["live"] = true
      }
      let bench = rows.first { $0["id"].string == target }?["bench_id"].string ?? ""
      if withBenchmark, !bench.isEmpty, bench != target, !busy.contains(bench) {
        await synchronize(bench)
      }
      guard engine === e else { return }
      let result = try await e.call("sync", args)
      guard engine === e else { return }
      notice = target + " · " + result["message"].string
      if id == target {
        await loadOverview(target)
      }
      await refresh()
    } catch {
      if engine === e {
        alert = error.localizedDescription
      }
    }
  }

  func updateAll(staleOnly: Bool = false) async {
    guard batchID == nil, !home["readonly"].flag else { return }
    let token = UUID()
    batchID = token
    let items = rows.filter {
      !$0["archived"].flag && (!staleOnly || $0["status"].string != "最新")
    }.sorted {
      $0["market"].string == "IDX" && $1["market"].string != "IDX"
    }
    for (n, row) in items.enumerated() {
      guard batchID == token else { return }
      progress = "更新 \(n + 1)/\(items.count) · " + row["code"].string
      await synchronize(row["id"].string, live: !staleOnly)
    }
    if batchID == token {
      progress = ""
      batchID = nil
    }
  }

  /// Shows one method in the workbench. Overlays chosen earlier stay on the chart.
  func drill(_ key: String) {
    let kept = key == "environment" ? [] : overlays.filter { $0 != key }
    visit(ResearchLocation(page: "asset", group: group, id: id, selected: kept + [key]))
  }

  func canOverlay(_ key: String) -> Bool {
    !["summary", "environment"].contains(key) && key != method && method != "environment"
  }

  /// Adds or removes another method's layers without changing the focused method.
  func toggleOverlay(_ key: String) {
    guard canOverlay(key) else { return }
    var next = overlays
    if let index = next.firstIndex(of: key) { next.remove(at: index) } else { next.append(key) }
    visit(ResearchLocation(page: "asset", group: group, id: id, selected: next + [method]))
  }

  /// Asset waiting for the user to confirm deletion.
  @Published var pendingDelete = J()

  func deleteAsset(_ row: J) async {
    let target = row.selfID
    do {
      let r = try await call("delete", ["id": target])
      backHistory.removeAll { $0.id == target }
      forwardHistory.removeAll { $0.id == target }
      if id == target { showHome(group) }
      let export = r["export"].string
      notice = "已删除 " + row.text("name", target) + (export.isEmpty ? "" : "。笔记已导出至 " + export)
      await refresh()
    } catch { alert = error.localizedDescription }
  }

  func act(_ op: String, _ args: [String: Any]) async -> Bool {
    do {
      _ = try await call(op, args)
      await refresh()
      return true
    } catch {
      alert = error.localizedDescription
      return false
    }
  }
}

private extension Engine {
  func call(_ op: String, _ args: [String: Any] = [:]) async throws -> J {
    J(try await handle(op: op, args: JSONValue(arguments: args)).raw)
  }
}
