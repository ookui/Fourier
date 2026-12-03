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

struct EngineFailure: LocalizedError {
  let message: String
  var errorDescription: String? {
    message
  }
}

/// A single private pipe to the bundled calculation process. Responses can arrive out of order.
final class Engine {
  let process = Process()
  private let input = Pipe(), output = Pipe()
  private let lock = NSLock()
  private var pending = [String: CheckedContinuation<J, Error>]()
  private var stopped = false
  init(root: String) throws {
    let base = Bundle.main.resourceURL!
    process.executableURL = base.appendingPathComponent("python/bin/python3.12")
    process.arguments = [
      "-B", base.appendingPathComponent("engine/server.py").path, root, "live",
    ]
    process.environment = ProcessInfo.processInfo.environment.merging([
      "PYTHONDONTWRITEBYTECODE": "1", "PYTHONNOUSERSITE": "1", "PYTHONUNBUFFERED": "1",
    ]) { _, b in b }
    process.standardInput = input
    process.standardOutput = output
    try process.run()
    let reader = output.fileHandleForReading
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      var buffer = Data()
      while true {
        let data = reader.availableData
        if data.isEmpty {
          self?.failAll()
          return
        }
        buffer.append(data)
        while let nl = buffer.firstIndex(of: 10) {
          let line = buffer[..<nl]
          buffer.removeSubrange(...nl)
          if let item = try? JSONSerialization.jsonObject(with: line) as? [String: Any] {
            self?.receive(item)
          }
        }
      }
    }
  }

  private func receive(_ row: [String: Any]) {
    lock.lock()
    let c = pending.removeValue(forKey: row["token"] as? String ?? "")
    lock.unlock()
    if let error = row["error"] as? String {
      c?.resume(throwing: EngineFailure(message: error))
    } else {
      c?.resume(returning: J(row["data"] ?? NSNull()))
    }
  }

  private func failAll() {
    lock.lock()
    stopped = true
    let calls = Array(pending.values)
    pending.removeAll()
    lock.unlock()
    for c in calls {
      c.resume(throwing: EngineFailure(message: "本地计算进程已退出。"))
    }
  }

  var alive: Bool {
    lock.lock()
    defer { lock.unlock() }
    return !stopped && process.isRunning
  }

  func stop() {
    try? input.fileHandleForWriting.close()
    if process.isRunning {
      process.terminate()
    }
    failAll()
  }

  func call(_ op: String, _ args: [String: Any] = [:]) async throws -> J {
    let token = UUID().uuidString
    var line = try JSONSerialization.data(withJSONObject: ["op": op, "args": args, "token": token])
    line.append(10)
    return try await withCheckedThrowingContinuation { cont in
      lock.lock()
      if stopped {
        lock.unlock()
        cont.resume(throwing: EngineFailure(message: "工作区已关闭"))
        return
      }
      pending[token] = cont
      do {
        try input.fileHandleForWriting.write(contentsOf: line)
        lock.unlock()
      } catch {
        pending.removeValue(forKey: token)
        lock.unlock()
        cont.resume(throwing: error)
      }
    }
  }
}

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
  @Published var home = J()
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
  var engine: Engine?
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

  func color(_ key: String) -> Color {
    var resolved = key
    if home["ui"]["red_up"].flag {
      if key == "up_color" { resolved = "down_color" }
      if key == "down_color" { resolved = "up_color" }
    }
    let value = home["ui"][resolved].string
    return value.isEmpty ? .accentColor : Color(hex: value)
  }

  func stopAll() {
    engine?.stop()
    engine = nil
  }

  /// Tana-style colour of one analysis method, from [ui.method_colors].
  func methodColor(_ key: String) -> Color {
    let hex = home["ui"]["method_colors"][key].string
    return hex.isEmpty ? accent : Color(hex: hex)
  }

  /// Scenario and state colours from [ui.scenario_colors].
  func tag(_ key: String) -> Color {
    let hex = home["ui"]["scenario_colors"][key].string
    return hex.isEmpty ? accent : Color(hex: hex)
  }

  /// Opens the workspace. `chosen` switches to another folder; `restart` reloads changed settings.
  func start(root chosen: String? = nil, restart: Bool = false) async {
    if chosen != nil {
      backHistory.removeAll()
      forwardHistory.removeAll()
    }
    let keep = location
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
      let e = try Engine(root: root)
      engine = e
      let h = try await e.call("home")
      guard engine === e else { return }
      home = h
      notice = h["warning"].string
      fetching = false
      if !h["readonly"].flag { await updateAll(staleOnly: true) }
      return
    } catch { alert = error.localizedDescription }
    fetching = false
  }

  func call(_ op: String, _ args: [String: Any] = [:]) async throws -> J {
    guard let engine else { throw EngineFailure(message: "工作区尚未打开") }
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

  func open(_ target: String) async {
    let e = engine
    visit(ResearchLocation(page: "asset", group: group, id: target))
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
