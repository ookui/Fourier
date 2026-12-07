import CoreFoundation
import Darwin
import Foundation
import TOMLKit

/// A workspace owns its configuration instance, including the lock around read-modify-write edits.
final class NativeConfig {
    typealias Table = [String: Any]
    let symbols: NativeSymbols
    let defaults: Table
    let formSchema: [Table]
    let defaultText: String
    let editLock = NSLock()
    private let defaultKeyOrder: [String: [String]]

    init(resources: URL) throws {
        symbols = try NativeSymbols(resources: resources)
        defaultText = try Self.readText(resources.appendingPathComponent("tamon.toml"))
        defaults = try Self.parse(defaultText)
        // The first error shown in the form follows the order of the defaults file.
        var section = "", keys: [String: [String]] = [:]
        for line in defaultText.split(separator: "\n") {
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("["), let end = text.firstIndex(of: "]") {
                section = String(text[text.index(after: text.startIndex)..<end])
            } else if !text.hasPrefix("#"), let equal = text.firstIndex(of: "=") {
                keys[section, default: []].append(text[..<equal].trimmingCharacters(in: .whitespaces))
            }
        }
        defaultKeyOrder = keys
        let schemaURL = resources.appendingPathComponent("engine/data/config-form.json")
        guard let form = try JSONSerialization.jsonObject(with: Data(contentsOf: schemaURL)) as? [Table] else {
            throw EngineFailure("无法读取配置表单")
        }
        formSchema = form
    }

    private static func readText(_ url: URL) throws -> String {
        try String(contentsOf: url, encoding: .utf8)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    static func merge(_ base: Table, _ changes: Table) -> Table {
        var result = base
        for (key, value) in changes {
            if let lower = result[key] as? Table, let upper = value as? Table {
                result[key] = merge(lower, upper)
            } else {
                result[key] = value
            }
        }
        return result
    }

    static func parse(_ text: String) throws -> Table {
        let root: TOMLTable
        do { root = try TOMLTable(string: text) }
        catch let error as TOMLParseError {
            let position = error.source.begin
            throw EngineFailure("TOML 第 \(position.line) 行，第 \(position.column) 列：\(error.description)")
        }
        func value(_ item: TOMLValue) -> Any {
            switch item.type {
            case .table: return Dictionary(uniqueKeysWithValues: item.table!.map { ($0, value($1.tomlValue)) })
            case .array: return item.array!.map { value($0.tomlValue) }
            case .string: return item.string!
            case .bool: return item.bool!
            case .double: return item.double!
            case .int: return item.int!
            case .date, .time, .dateTime: return item.debugDescription
            }
        }
        return Dictionary(uniqueKeysWithValues: root.map { ($0, value($1.tomlValue)) })
    }

    func load(root: URL) throws -> Table {
        try editLock.withLock {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let path = root.appendingPathComponent("tamon.toml")
            if !FileManager.default.fileExists(atPath: path.path) {
                try Self.install(defaultText, at: path, createOnly: true)
            }
            let input = try Self.readText(path)
            let parsed = try Self.parse(input)
            let upgraded = try migrated(input, parsed)
            return try validate(upgraded == input ? parsed : Self.parse(upgraded))
        }
    }

    func text(root: URL) throws -> String {
        let input = try Self.readText(root.appendingPathComponent("tamon.toml"))
        return try migrated(input, Self.parse(input))
    }

    func validate(_ settings: Table) throws -> Table {
        var cfg = Self.merge(defaults, settings)
        for group in ["sync", "stage", "trend", "avwap", "chan", "profile", "levels", "playbook"] {
            let base = defaults[group] as? Table ?? [:]
            guard let values = cfg[group] as? Table else { throw EngineFailure(group + " 配置须为表") }
            for key in defaultKeyOrder[group] ?? [] {
                let reference = base[key]
                if Self.isInt(reference), !(Self.isInt(values[key]) && (values[key] as? NSNumber)?.intValue ?? 0 > 0) {
                    throw EngineFailure("\(group).\(key) 须为正整数")
                }
                if Self.isFloat(reference) {
                    let v = (values[key] as? NSNumber)?.doubleValue ?? .nan
                    guard v > 0 && v.isFinite else { throw EngineFailure("\(group).\(key) 须为有限正数") }
                }
            }
        }
        if (Self.get(cfg, "profile", "value_area") as? NSNumber)?.doubleValue ?? 0 > 1 {
            throw EngineFailure("价值区占比上限为 1")
        }
        guard ChanDivergence.algorithms.contains(Self.get(cfg, "chan", "macd_algo") as? String ?? "") else {
            throw EngineFailure("未知背驰力度口径")
        }
        if (Self.get(cfg, "stage", "rs_ma_weeks") as? Int ?? 0) < 2 { throw EngineFailure("Mansfield 窗口至少两周") }

        guard var sources = cfg["sources"] as? Table, var wind = sources["wind"] as? Table else { throw EngineFailure("数据源配置错误") }
        if wind["mode"] as? String == "bridge" { wind["mode"] = "windpy" }
        wind.removeValue(forKey: "bridge_url")
        guard ["auto", "windpy", "off"].contains(wind["mode"] as? String ?? "") else { throw EngineFailure("未知 Wind 模式") }
        guard let http = sources["http"] as? Table,
              ["urlsession", "impersonate"].contains(http["yahoo_client"] as? String ?? "") else {
            throw EngineFailure("未知 Yahoo 网络客户端")
        }
        sources["wind"] = wind
        cfg["sources"] = sources
        for market in ["US", "HK", "CN", "IDX", "FUT"] {
            guard let items = sources[market] as? [String], items.allSatisfy(["wind","akshare","yfinance"].contains) else {
                throw EngineFailure("数据源配置错误")
            }
        }
        guard let benchmarks = Self.get(cfg, "benchmarks", "default") as? [String:String] else {
            throw EngineFailure("默认基准须为指数")
        }
        for benchmark in benchmarks.values {
            guard try symbols.parse(benchmark).hasPrefix("IDX:") else { throw EngineFailure("默认基准须为指数") }
        }
        if let start = Self.get(cfg, "sync", "history_start") as? String {
            if !start.isEmpty { try Self.validateStartDate(start) }
        } else if let number = Self.get(cfg, "sync", "history_start") as? NSNumber, number.doubleValue == 0 {
            // Matches the empty history floor in legacy workspaces.
        } else { throw EngineFailure("fromisoformat: argument must be str") }
        guard let ui = cfg["ui"] as? Table,
              Self.isBool(ui["red_up"]), Self.isInt(ui["min_bars"]), ui["min_bars"] as? Int ?? 0 > 0 else {
            throw EngineFailure("涨跌方向须为布尔值，最小图表窗口须为正整数")
        }
        try Self.validateColors(ui)
        return cfg
    }

    static func get(_ values: Table, _ section: String, _ key: String) -> Any? {
        var node = values
        for part in section.split(separator: ".") {
            guard let child = node[String(part)] as? Table else { return nil }
            node = child
        }
        return node[key]
    }

    static func isBool(_ value: Any?) -> Bool {
        guard let n = value as? NSNumber else { return false }
        return CFGetTypeID(n) == CFBooleanGetTypeID()
    }

    static func isFloat(_ value: Any?) -> Bool {
        guard let n = value as? NSNumber else { return false }
        return ["d", "f"].contains(String(cString: n.objCType))
    }

    static func isInt(_ value: Any?) -> Bool {
        value is NSNumber && !isFloat(value) && !isBool(value)
    }

    private static func validateStartDate(_ value: String) throws {
        let formatError = EngineFailure("Invalid isoformat string: '\(value)'")
        let digits = value.replacingOccurrences(of: "-", with: "")
        if value.contains("W") {
            guard value.range(of: #"^(?:[0-9]{4}-W[0-9]{2}(?:-[1-7])?|[0-9]{4}W[0-9]{2}[1-7]?)\z"#,
                              options: .regularExpression) != nil,
                  let year = Int(digits.prefix(4)), year > 0,
                  let week = Int(digits.dropFirst(5).prefix(2)) else { throw formatError }
            // ISO week 53 exists when Jan 1 is Thursday or is Wednesday in a leap year.
            let prior = year - 1
            let weekday = (prior + prior/4 - prior/100 + prior/400) % 7 + 1
            let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
            let maxWeek = weekday == 4 || (leap && weekday == 3) ? 53 : 52
            guard (1...maxWeek).contains(week) else { throw formatError }
            return
        }
        guard value.range(of: #"^(?:[0-9]{8}|[0-9]{4}-[0-9]{2}-[0-9]{2})\z"#,
                          options: .regularExpression) != nil,
              let year = Int(digits.prefix(4)), let month = Int(digits.dropFirst(4).prefix(2)),
              let day = Int(digits.suffix(2)) else { throw formatError }
        guard year != 0 else { throw EngineFailure("year 0 is out of range") }
        guard (1...12).contains(month) else { throw EngineFailure("month must be in 1..12") }
        let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
        let limit = [31, leap ? 29 : 28, 31,30,31,30,31,31,30,31,30,31][month - 1]
        guard (1...limit).contains(day) else { throw EngineFailure("day is out of range for month") }
    }

    private static func validateColors(_ ui: Table) throws {
        var values: [Any] = ["up_color","down_color","positive","neutral","caution","negative","accent","control",
                             "action","replay","background","sidebar","ink"].map { ui[$0] ?? NSNull() }
        let invalid = EngineFailure("颜色使用 #RRGGBB 格式")
        for key in ["palette", "icon_colors"] {
            guard let colors = ui[key] as? [Any] else { throw invalid }
            values += colors
        }
        for key in ["method_colors", "scenario_colors"] {
            guard let colors = ui[key] as? Table else { throw invalid }
            values += colors.values
        }
        guard let dark = ui["dark"] as? Table else { throw invalid }
        values += dark.compactMap { $0.value is Table ? nil : $0.value }
        for key in ["method_colors", "scenario_colors"] {
            guard let colors = dark[key] as? Table else { throw invalid }
            values += colors.values
        }
        guard ["light", "dark"].contains(ui["theme"] as? String ?? "") else { throw EngineFailure("外观须为 light 或 dark") }
        guard let chart = ui["chart"] as? Table else { throw invalid }
        values += ["background", "grid", "axis", "text", "candle_up", "candle_down", "volume", "volume_high", "pill", "ruler",
                   "last", "positive", "negative"].map { chart[$0] ?? NSNull() }
        for key in ["palette", "stage_zones"] {
            guard let colors = chart[key] as? [Any] else { throw invalid }
            values += colors
        }
        for key in ["roles", "tones"] {
            guard let colors = chart[key] as? Table else { throw invalid }
            values += colors.values
        }
        guard ["bloomberg", "quote"].contains(chart["candles"] as? String ?? "") else {
            throw EngineFailure("未知 K 线样式")
        }
        // [ui.chart.light] overrides the same keys for the white chart; check every colour in it.
        func strings(_ table: Table) -> [Any] {
            table.flatMap { key, value -> [Any] in
                if let nested = value as? Table { return strings(nested) }
                if let list = value as? [Any] { return list }
                return ["volume_alpha", "zone_alpha"].contains(key) ? [] : [value]
            }
        }
        if let light = chart["light"] as? Table { values += strings(light) }
        for (n, table) in [chart, chart["light"] as? Table ?? [:]].enumerated() {
            for key in ["volume_alpha", "zone_alpha"] where n == 0 || table[key] != nil {
                let v = (table[key] as? NSNumber)?.doubleValue ?? .nan
                guard v > 0 && v <= 1 else { throw EngineFailure("图表不透明度须在 0 到 1 之间") }
            }
        }
        guard let styles = ui["icon_styles"] as? [String:Table] else { throw invalid }
        for style in styles.values {
            for key in ["tile", "line"] {
                if let array = style[key] {
                    guard let colors = array as? [Any] else { throw invalid }
                    values += colors
                }
            }
            if let array = style["harmonics"] {
                guard let pairs = array as? [[Any]] else { throw invalid }
                values += pairs.flatMap { $0 }
            }
            for key in ["glow", "backglow"] { if let v = style[key] { values.append(v) } }
        }
        guard values.allSatisfy({ ($0 as? String)?.range(of: #"^#[0-9a-fA-F]{6}\z"#, options: .regularExpression) != nil })
        else { throw invalid }
    }

    func write(root: URL, text: String) throws {
        try editLock.withLock { try save(root, text) }
    }

    func save(_ root: URL, _ text: String) throws {
        _ = try validate(Self.parse(text))
        try Self.install(text, at: root.appendingPathComponent("tamon.toml"), createOnly: false)
    }

    private static func install(_ text: String, at target: URL, createOnly: Bool) throws {
        let temp = target.deletingLastPathComponent().appendingPathComponent(".fourier-config-" + UUID().uuidString)
        let fd = Darwin.open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        try file.write(contentsOf: Data(text.utf8))
        try file.synchronize()
        try file.close()
        let status = createOnly ? renamex_np(temp.path, target.path, UInt32(RENAME_EXCL)) : rename(temp.path, target.path)
        if status != 0, !(createOnly && errno == EEXIST) {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}
