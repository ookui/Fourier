import Foundation

/// Dates are exchange session labels. Open, close and breaks are UTC seconds.
final class TradingCalendar: @unchecked Sendable {
    struct Session: Decodable {
        let day: String
        let open, close: Int64
        let breakStart, breakEnd: Int64?
        init(from decoder: Decoder) throws {
            var fields = try decoder.unkeyedContainer()
            day = try fields.decode(String.self)
            open = try fields.decode(Int64.self)
            breakStart = try fields.decodeIfPresent(Int64.self)
            breakEnd = try fields.decodeIfPresent(Int64.self)
            close = try fields.decode(Int64.self)
        }
    }
    private struct Schedule: Decodable {
        let exchange: String
        let timezone: String
        let sessions: [Session]
    }
    private let resources: URL, markets: [String: String], warningDays: Int
    private let lock = NSLock()
    private var schedules: [String: Schedule] = [:]
    private let indices: [String: [String]]

    init(resources: URL, config: [String: Any]) throws {
        self.resources = resources
        guard let markets = config["markets"] as? [String: String],
              let sync = config["sync"] as? [String: Any], let days = sync["calendar_warning_days"] as? Int else {
            throw EngineFailure("缺少交易日历配置")
        }
        self.markets = markets
        warningDays = days
        indices = try JSONDecoder().decode([String:[String]].self, from: Data(contentsOf: resources.appendingPathComponent("engine/data/symbols.json")))
    }

    private func schedule(_ name: String) throws -> Schedule {
        lock.lock()
        defer { lock.unlock() }
        if let known = schedules[name] { return known }
        guard !name.contains("/"), !name.contains("..") else { throw EngineFailure("未知交易日历") }
        let packaged = resources.appendingPathComponent("calendars", isDirectory: true)
        let directory = FileManager.default.fileExists(atPath: packaged.path) ? packaged : resources.appendingPathComponent("Resources/calendars")
        let data = try Data(contentsOf: directory.appendingPathComponent(name + ".json"))
        let table = try JSONDecoder().decode(Schedule.self, from: data)
        guard !table.sessions.isEmpty, TimeZone(identifier: table.timezone) != nil else { throw EngineFailure("交易日历文件无效") }
        schedules[name] = table
        return table
    }

    private func exchange(_ id: String) throws -> Schedule {
        let pair = id.split(separator: ":", maxSplits: 1)
        guard pair.count == 2 else { throw EngineFailure("请输入有效证券代码") }
        let region = pair[0] == "IDX" ? indices[String(pair[1])]?.first : String(pair[0])
        guard let region, let name = markets[region] else { throw EngineFailure("未知交易日历") }
        return try schedule(name)
    }

    private func upperBound(_ rows: [Session], _ beforeOrEqual: (Session) -> Bool) -> Int {
        var a = 0, b = rows.count
        while a < b {
            let m = a + (b - a) / 2
            if beforeOrEqual(rows[m]) { a = m + 1 } else { b = m }
        }
        return a
    }

    static func localDay(_ instant: Date, zone: TimeZone) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        let parts = cal.dateComponents([.year, .month, .day], from: instant)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }

    func latest(_ id: String, now: Date = Date()) throws -> String {
        let cal = try exchange(id)
        let today = Self.localDay(now, zone: TimeZone(identifier: cal.timezone)!)
        if PriceSeries.dayNumber(today) > PriceSeries.dayNumber(cal.sessions.last!.day) + 3 {
            throw EngineFailure("交易日历超出覆盖范围，请更新交易日历")
        }
        let i = upperBound(cal.sessions) { Double($0.close) <= now.timeIntervalSince1970 }
        guard i > 0 else { throw EngineFailure("交易日历不覆盖该日期") }
        return cal.sessions[i-1].day
    }

    func trading(_ id: String, now: Date = Date()) throws -> String? {
        let cal = try exchange(id)
        let day = Self.localDay(now, zone: TimeZone(identifier: cal.timezone)!)
        let first = cal.sessions[0].day, last = cal.sessions[cal.sessions.count - 1].day
        if day < first || day > last {
            let bound = day < first ? "earlier than the first" : "later than the last"
            let boundary = day < first ? first : last
            throw EngineFailure("Parameter `date` received as '\(day) 00:00:00' although cannot be \(bound) session of calendar '\(cal.exchange)' ('\(boundary) 00:00:00').")
        }
        let i = upperBound(cal.sessions) { $0.day <= day }
        let row = cal.sessions[i-1], t = now.timeIntervalSince1970
        return row.day == day && Double(row.open) <= t && t < Double(row.close) ? day : nil
    }

    func sessions(_ id: String, after: String?, through: String) throws -> [String] {
        let rows = try exchange(id).sessions
        let a = upperBound(rows) { $0.day <= (after ?? "1900-01-01") }
        let b = upperBound(rows) { $0.day <= through }
        return a < b ? rows[a..<b].map(\.day) : []
    }

    func incompleteWeek(_ id: String, day: String) throws -> Bool {
        guard !day.isEmpty else { return false }
        let rows = try exchange(id).sessions
        let i = upperBound(rows) { $0.day <= day }
        if i == rows.count { return (PriceSeries.dayNumber(day) + 2) % 7 < 4 }
        return PriceSeries.week(day) == PriceSeries.week(rows[i].day)
    }

    func warnings(now: Date = Date()) throws -> [String] {
        // Keep market order as in the configuration template.
        var seen = Set<String>()
        return try ["US", "HK", "CN", "FUT"].compactMap { region in
            guard let name = markets[region], seen.insert(name).inserted else { return nil }
            let cal = try schedule(name)
            let today = Self.localDay(now, zone: .current)
            let last = cal.sessions.last!.day
            return PriceSeries.dayNumber(last) - PriceSeries.dayNumber(today) < warningDays
                ? "\(name) 交易日历覆盖至 \(last)，请更新日历。" : nil
        }
    }
}
