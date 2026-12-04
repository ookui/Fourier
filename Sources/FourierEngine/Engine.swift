import Foundation

public struct EngineFailure: LocalizedError {
    let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// Constructed from immutable Foundation JSON containers or value-typed Swift results.
public struct JSONValue: @unchecked Sendable {
    public let raw: Any
    init(parsed: Any) { raw = parsed }
    public init(arguments: [String: Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: arguments)
        raw = try JSONSerialization.jsonObject(with: data)
    }
}

public protocol Engine: AnyObject, Sendable {
    func handle(op: String, args: JSONValue) async throws -> JSONValue
    func checkSources() async
    func stop()
}

public extension Engine {
    func checkSources() async {}
}

public func openEngine(root: String, resources: URL, executable: URL?) throws -> any Engine {
    let environment = ProcessInfo.processInfo.environment
    switch environment["FOURIER_ENGINE"] ?? "swift" {
    case "swift":
        guard let executable else { throw EngineFailure("找不到 Fourier 可执行文件") }
        return try SwiftEngine(root: root, resources: resources, executable: executable)
    case "python":
        let legacy = environment["FOURIER_PYTHON_APP"].map {
            URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath).appendingPathComponent("Contents/Resources")
        } ?? resources
        guard FileManager.default.isExecutableFile(atPath: legacy.appendingPathComponent("python/bin/python3.12").path) else {
            throw EngineFailure("回退需要上一版 Fourier.app，请将 FOURIER_PYTHON_APP 指向旧版应用。")
        }
        return try PythonEngine(root: root, resources: legacy)
    default:
        throw EngineFailure("未知计算引擎 " + (environment["FOURIER_ENGINE"] ?? ""))
    }
}

/// Enforces the JSON server's existing four concurrent request limit without blocking executor threads.
private actor RequestSlots {
    var available = 4
    var waiting: [CheckedContinuation<Void, Never>] = []
    func acquire() async {
        if available > 0 { available -= 1; return }
        await withCheckedContinuation { waiting.append($0) }
    }
    func release() {
        if waiting.isEmpty { available += 1 }
        else { waiting.removeFirst().resume() }
    }
}

final class SwiftEngine: Engine, @unchecked Sendable {
    private let configuration: NativeConfig
    private let store: NativeStore
    private let calendar: TradingCalendar
    private let analysis: NativeAnalysis
    private let sync: NativeSync
    private let wind: NativeWindSession
    private let slots = RequestSlots()
    private let lifecycle = NSLock()
    private var stopped = false

    init(root path: String, resources: URL, executable: URL) throws {
        configuration = try NativeConfig(resources: resources)
        let workdir = path.isEmpty ? (configuration.defaults["paths"] as? StoreRow)?["workdir"] as? String : path
        guard let workdir, !workdir.isEmpty else { throw EngineFailure("缺少工作目录") }
        let root = URL(fileURLWithPath: (workdir as NSString).expandingTildeInPath, isDirectory: true)
        let cfg = try configuration.load(root: root)
        store = try NativeStore(root: root, resources: resources, config: cfg)
        calendar = try TradingCalendar(resources: resources, config: cfg)
        analysis = NativeAnalysis(store: store, calendar: calendar, resources: resources)
        wind = try NativeWindSession(executable: executable, resources: resources, config: cfg)
        sync = NativeSync(store: store, calendar: calendar, resources: resources, wind: wind)
    }

    func stop() {
        lifecycle.withLock { stopped = true }
        wind.close()
        store.close()
    }

    func checkSources() async {
        guard !store.readonly, !lifecycle.withLock({ stopped }) else { return }
        await sync.healthCheck()
    }

    func handle(op: String, args: JSONValue) async throws -> JSONValue {
        await slots.acquire()
        do {
            try Task.checkCancellation()
            guard !lifecycle.withLock({ stopped }) else { throw EngineFailure("工作区已关闭") }
            let result = try await dispatch(op, args.raw as? StoreRow ?? [:])
            await slots.release()
            return JSONValue(parsed: result)
        } catch {
            await slots.release()
            throw error
        }
    }

    private func dispatch(_ op: String, _ args: StoreRow) async throws -> Any {
        let id = args["id"] as? String ?? ""
        switch op {
        case "home":
            return try store.home(latest: { try self.calendar.latest($0) }, recompute: { try self.analysis.compute($0) })
        case "overview": return try analysis.overview(id)
        case "chart": return try analysis.chart(args)
        case "detail": return try analysis.detail(args)
        case "sync":
            let message = try await sync.sync(id, mode: args["mode"] as? String ?? "incremental",
                                              source: args["source"] as? String, live: args["live"] as? Bool ?? false)
            _ = try analysis.compute(id)
            return ["message": message]
        case "settings":
            return try store.settings(configText: configuration.text(root: store.root),
                                      calendarWarnings: calendar.warnings())
        case "config_form": return ["blocks": configuration.form(store.config), "readonly": store.readonly]
        case "config", "config_update", "quote_colors":
            try store.mutex.withLock {
                try store.writeable()
                switch op {
                case "config":
                    guard let text = args["text"] as? String else { throw EngineFailure("缺少配置文本") }
                    try configuration.write(root: store.root, text: text)
                case "config_update":
                    guard let changes = args["changes"] as? [StoreRow] else { throw EngineFailure("缺少配置项") }
                    try configuration.update(root: store.root, changes: changes)
                default:
                    let value = args["red_up"] ?? NSNull()
                    try configuration.quoteColors(root: store.root, redUp: value)
                    var cfg = store.config
                    var ui = cfg["ui"] as? StoreRow ?? [:]
                    ui["red_up"] = value
                    cfg["ui"] = ui
                    store.config = cfg
                }
            }
            return StoreRow()
        case "wind_quote", "wind_probe":
            try store.writeable()
            let target = op == "wind_probe" ? "IDX:CSI300" : id
            let day = try calendar.latest(target)
            let action = op == "wind_probe" ? "probe" : "quote"
            do {
                return try await wind.fetch(store: store, id: target, action: action, start: day, end: day)
            } catch {
                try store.usage("windpy", target, action, 0, false, error.localizedDescription)
                throw error
            }
        default:
            guard let value = try store.handleNonAnalysis(op, args) else { throw EngineFailure("未知操作") }
            return value
        }
    }
}
