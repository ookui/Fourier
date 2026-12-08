import Foundation

/// Ordered resource codes retain the existing index picker and error-message order.
struct NativeSymbols {
    let indices, futures: [String: [String]]
    let indexOrder, futureOrder: [String]
    private let yahooFutures: [String: String]

    init(resources: URL) throws {
        let directory = resources.appendingPathComponent("engine/data")
        func load(_ name: String) throws -> ([String: [String]], [String]) {
            let data = try Data(contentsOf: directory.appendingPathComponent(name + ".json"))
            let fields = try JSONDecoder().decode([String: [String]].self, from: data)
            let source = String(decoding: data, as: UTF8.self)
            let keyPattern = try NSRegularExpression(pattern: #""([A-Z0-9.]+)"\s*:"#)
            let order = keyPattern.matches(in: source, range: NSRange(source.startIndex..., in: source)).compactMap {
                Range($0.range(at: 1), in: source).map { String(source[$0]) }
            }
            guard order.count == fields.count,
                  fields.values.allSatisfy({ $0.count == (name == "symbols" ? 5 : 3) }) else {
                throw EngineFailure("证券代码资料不完整：" + name)
            }
            return (fields, order)
        }
        (indices, indexOrder) = try load("symbols")
        (futures, futureOrder) = try load("futures")
        yahooFutures = Dictionary(uniqueKeysWithValues: futures.map { ($0.value[0], $0.key) })
    }

    func parse(_ query: String) throws -> String {
        let parts = query.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            .split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        var code = parts.last.map(String.init) ?? ""
        code = yahooFutures[code] ?? code
        if let key = indices.first(where: { $0.value[4].uppercased() == code })?.key {
            code = key
        } else if ["半导体(中信)", "半导体（中信）", "中信半导体"].contains(code) {
            code = "CI005834"
        } else if code.hasSuffix(".WI"), let key = indices.first(where: { $0.value[1] == code })?.key {
            code = key
        }
        func matches(_ pattern: String) -> Bool { code.range(of: pattern, options: .regularExpression) != nil }
        let market: String
        if indices[code] != nil { market = "IDX" }
        else if futures[code] != nil { market = "FUT" }
        else if matches(#"^(SH|SZ|BJ)[0-9]{6}\z"#) {
            market = "CN"
            code = code.dropFirst(2) + "." + code.prefix(2)
        } else if matches(#"^[0-9]{6}(\.(SH|SZ|BJ))?\z"#) {
            market = "CN"
            if !code.contains(".") {
                if code.hasPrefix("4") || code.hasPrefix("8") || code.hasPrefix("92") { code += ".BJ" }
                else if code.hasPrefix("6") || code.hasPrefix("9") { code += ".SH" }
                else if code.hasPrefix("0") || code.hasPrefix("3") { code += ".SZ" }
                else { throw EngineFailure("无法识别 A 股交易所，请加 .SH、.SZ 或 .BJ") }
            }
        } else if matches(#"^[0-9]{1,5}(\.HK)?\z"#) {
            market = "HK"
            let digits = code.prefix(while: { $0 != "." })
            code = String(format: "%04d", Int(digits)!)
        } else if matches(#"^[A-Z]+([.-][A-Z]+)?(\.US)?\z"#) {
            market = "US"
            code = Self.usTicker(code)
        } else {
            throw EngineFailure("请输入有效证券代码。期货支持 " + futureOrder.joined(separator: "、"))
        }
        if parts.count == 2, parts[0] != market { throw EngineFailure("市场与代码不匹配") }
        return market + ":" + code
    }

    private static func usTicker(_ code: String) -> String {
        code.hasSuffix(".US") ? String(code.dropLast(3)) : code
    }

    func resolve(_ id: String) throws -> [String: Any] {
        let parts = id.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2 else { throw EngineFailure("请输入有效证券代码") }
        let market = String(parts[0])
        let code = market == "US" ? Self.usTicker(String(parts[1])) : String(parts[1])
        var region = market, wind = code, yahoo = code, name = code
        var ak: Any = String(code.prefix(while: { $0 != "." })), currency: String?
        switch market {
        case "IDX":
            guard let fields = indices[code] else { throw EngineFailure("未配置指数 " + code) }
            region = fields[0]; wind = fields[1]; ak = fields[2]; yahoo = fields[3]; name = fields[4]
        case "FUT":
            guard let fields = futures[code] else { throw EngineFailure("未配置期货 " + code) }
            ak = NSNull(); yahoo = fields[0]; name = fields[1]; currency = fields[2]
        case "US":
            wind += ".O"
            yahoo = code.replacingOccurrences(of: ".", with: "-")
        case "HK":
            wind += ".HK"; yahoo = wind
            ak = String(repeating: "0", count: max(0, 5 - code.count)) + code
        case "CN":
            yahoo = code.replacingOccurrences(of: ".SH", with: ".SS")
        default:
            throw EngineFailure("市场与代码不匹配")
        }
        let currencies = ["US": "USD", "HK": "HKD", "CN": "CNY"]
        guard let denomination = currency ?? currencies[region] else { throw EngineFailure("未配置币种 " + region) }
        return ["market": market, "code": code, "region": region, "wind": wind, "akshare": ak,
                "yfinance": yahoo, "name": name, "currency": denomination]
    }
}
