import Foundation

extension NativeStore {
    private static let barSQL = """
        INSERT INTO bars_daily(instrument_id,gen,date,open,high,low,close,volume,amount,source)
        VALUES(?,?,?,?,?,?,?,?,?,?) ON CONFLICT(instrument_id,gen,date) DO UPDATE SET
        open=excluded.open,high=excluded.high,low=excluded.low,close=excluded.close,volume=excluded.volume,
        amount=excluded.amount,source=excluded.source,fetched_at=CURRENT_TIMESTAMP
        """
    private static let factorSQL = """
        INSERT INTO adj_factors VALUES(?,?,?,?,?) ON CONFLICT(instrument_id,gen,date)
        DO UPDATE SET factor=excluded.factor,source=excluded.source
        """

    func patched(_ id: String) throws -> [String] {
        try rows("""
            SELECT b.date FROM bars_daily b JOIN instruments i ON b.instrument_id=i.id AND b.gen=i.gen
            WHERE i.id=? AND b.source LIKE '%·补齐' ORDER BY b.date
            """, [id]).compactMap { $0["date"] as? String }
    }

    func settled(_ id: String) throws -> String? {
        try one("""
            SELECT max(b.date) AS d FROM bars_daily b JOIN instruments i ON b.instrument_id=i.id AND b.gen=i.gen
            WHERE i.id=? AND b.source NOT LIKE '%·补齐'
            """, [id])["d"] as? String
    }

    private func barValues(_ id: String, _ generation: Int, _ row: StoreRow, _ source: String) throws -> [Any] {
        guard let date = row["date"] as? String, !date.isEmpty else { throw EngineFailure("缺少行情日期") }
        var args: [Any] = [id, generation, date]
        for key in ["open", "high", "low", "close", "volume"] {
            guard let number = row[key] as? NSNumber, number.doubleValue.isFinite else { throw EngineFailure("行情字段无效：" + key) }
            args.append(number)
        }
        return args + [row["amount"] ?? NSNull(), source]
    }

    func patchBars(_ id: String, rows: [StoreRow], source: String, status: String, message: String) throws {
        try transaction {
            let generation = try inst(id)["gen"] as? Int ?? 0
            if !rows.isEmpty {
                guard let factor = try one("SELECT factor FROM adj_factors WHERE instrument_id=? AND gen=? ORDER BY date DESC LIMIT 1", [id, generation])["factor"] as? NSNumber else {
                    throw EngineFailure("缺少补齐所需的复权因子")
                }
                let tag = source + "·补齐"
                let bars = try rows.map { try barValues(id, generation, $0, tag) }
                try executeMany(Self.barSQL, bars)
                try executeMany(Self.factorSQL, bars.map { [id, generation, $0[2], factor, tag] as [Any] })
                try execute("UPDATE instruments SET revision=revision+1 WHERE id=?", [id])
            }
            let last = try one("SELECT max(date) AS d FROM bars_daily WHERE instrument_id=? AND gen=?", [id, generation])["d"] ?? NSNull()
            try execute("UPDATE sync_state SET last_bar_date=?,last_factor_date=?,status=?,message=? WHERE instrument_id=?",
                        [last, last, status, message, id])
        }
    }

    func commitBars(_ id: String, rows: [StoreRow], source: String, full: Bool = false, reason: String = "",
                    profile: StoreRow = [:], factors: [StoreRow]? = nil) throws {
        guard let first = rows.first?["date"] as? String, let latest = rows.last, let last = latest["date"] as? String else {
            throw EngineFailure("无有效交易日")
        }
        try transaction {
            let instrument = try inst(id)
            let old = instrument["gen"] as? Int ?? 0
            let generation = full ? old + 1 : old
            if full, let prior = instrument["primary_source"] as? String, !prior.isEmpty {
                let before = try frame(id)
                for (src, dst) in [("bars_daily", "bars_daily_archive"), ("adj_factors", "factors_archive")] {
                    try execute("INSERT INTO \(dst) SELECT *,CURRENT_TIMESTAMP,? FROM \(src) WHERE instrument_id=? AND gen=?", [reason, id, old])
                }
                var closes = [String: Double]()
                for row in rows {
                    if let day = row["date"] as? String { closes[day] = (row["close"] as? NSNumber)?.doubleValue }
                }
                let deltas = before.compactMap { candle in closes[candle.day].map { abs($0 / candle.close - 1) } }
                let report: String
                if let maximum = deltas.max() {
                    report = "\(prior) → \(source)，旧 \(before.count) 日，新 \(rows.count) 日，重合 \(deltas.count) 日，最大收盘差 " + String(format: "%.3f%%", maximum * 100)
                } else { report = "新旧区间无重合，旧 \(before.count) 日，新 \(rows.count) 日" }
                try execute("INSERT INTO source_changes(instrument_id,reason,report) VALUES(?,?,?)", [id, reason, report])
            }
            if !full {
                try execute("INSERT INTO bars_daily_archive SELECT *,CURRENT_TIMESTAMP,'增量重叠' FROM bars_daily WHERE instrument_id=? AND gen=? AND date>=?", [id, generation, first])
                let factorStart = factors?.isEmpty == false ? "" : first
                try execute("INSERT INTO factors_archive SELECT *,CURRENT_TIMESTAMP,'因子更新' FROM adj_factors WHERE instrument_id=? AND gen=? AND date>=?", [id, generation, factorStart])
            }
            try executeMany(Self.barSQL, rows.map { try barValues(id, generation, $0, source) })
            let newFactors = factors?.isEmpty == false ? factors! : rows
            try executeMany(Self.factorSQL, try newFactors.map { row -> [Any] in
                guard let day = row["date"] as? String, let v = row["factor"] as? NSNumber,
                      v.doubleValue.isFinite, v.doubleValue > 0 else { throw EngineFailure("行情或复权因子缺失") }
                return [id, generation, day, v, source]
            })
            try execute("""
                UPDATE instruments SET gen=?,revision=revision+1,primary_source=?,
                name=CASE WHEN name=code THEN coalesce(?,name) ELSE name END,currency=coalesce(?,currency),
                list_date=coalesce(list_date,?),wind_code=coalesce(?,wind_code),updated_at=CURRENT_TIMESTAMP WHERE id=?
                """, [generation, source, profile["name"] ?? NSNull(), profile["currency"] ?? NSNull(),
                      profile["list_date"] ?? NSNull(), profile["wind_code"] ?? NSNull(), id])
            try execute("""
                INSERT INTO sync_state(instrument_id,first_bar_date,last_bar_date,last_factor_date,last_factor_value,
                last_sync_at,last_full_at,status,message) VALUES(?,?,?,?,?,CURRENT_TIMESTAMP,CURRENT_TIMESTAMP,'最新','')
                ON CONFLICT(instrument_id) DO UPDATE SET
                first_bar_date=CASE WHEN ? THEN excluded.first_bar_date ELSE min(first_bar_date,excluded.first_bar_date) END,
                last_bar_date=excluded.last_bar_date,last_factor_date=excluded.last_factor_date,last_factor_value=excluded.last_factor_value,
                last_sync_at=CURRENT_TIMESTAMP,last_full_at=CASE WHEN ? THEN CURRENT_TIMESTAMP ELSE last_full_at END,status='最新',message=''
                """, [id, first, last, last, latest["factor"] ?? NSNull(), full, full])
        }
    }

    func wanted(_ id: String) throws -> (start: String, backfill: Bool) {
        let sync = config["sync"] as? StoreRow ?? [:]
        let configured = sync["history_start"] as? String ?? ""
        let floor = configured.isEmpty ? "1900-01-01" : configured
        let start = max(floor, try inst(id)["list_date"] as? String ?? floor)
        let state = try state(id)
        guard let last = state["last_bar_date"] as? String, !last.isEmpty else { return (start, false) }
        let prior = try one("SELECT value FROM meta WHERE key=?", ["history_from:" + id])["value"] as? String
        return (start, (prior ?? state["first_bar_date"] as? String ?? start) > start)
    }

    private static let caseNames = ["US:NVDA": "英伟达", "HK:0700": "腾讯控股", "CN:600519.SH": "贵州茅台"]

    func adoptCases() throws {
        guard try one("SELECT value FROM meta WHERE key='cases_adopted'").isEmpty else { return }
        var added = Set<String>()
        for (id, name) in Self.caseNames where try one("SELECT id FROM instruments WHERE id=?", [id]).isEmpty {
            _ = try add(id, name: name)
            added.insert(id)
        }
        try addCaseEarnings(only: added)
        try execute("INSERT OR REPLACE INTO meta VALUES('cases_adopted',CURRENT_TIMESTAMP)")
    }

    private func addCaseEarnings(only ids: Set<String>? = nil) throws {
        let data = try Data(contentsOf: resources.appendingPathComponent("engine/data/cases/earnings.json"))
        guard let records = try JSONSerialization.jsonObject(with: data) as? [String: [StoreRow]] else {
            throw EngineFailure("案例财报日期格式错误")
        }
        for (id, events) in records where ids?.contains(id) != false {
            for event in events {
                let fields = ["period", "announce_date", "timing", "source"].map { event[$0] ?? NSNull() }
                if try execute("INSERT OR IGNORE INTO earnings_events VALUES(?,?,?,?,?,0,0)", [id] + fields) > 0 {
                    try execute("UPDATE instruments SET revision=revision+1 WHERE id=?", [id])
                }
            }
        }
    }

    /// The fixed teaching cases may be upgraded once; a newer personal history is retained.
    func seedCases() throws {
        let folder = resources.appendingPathComponent("engine/data/cases")
        let manifest = try Data(contentsOf: folder.appendingPathComponent("manifest.json"))
        guard let cases = try JSONSerialization.jsonObject(with: manifest) as? [String: StoreRow] else { throw EngineFailure("案例清单格式错误") }
        for (id, entry) in cases {
            if try one("SELECT id FROM instruments WHERE id=?", [id]).isEmpty {
                _ = try add(id, name: Self.caseNames[id] ?? "", group: Self.caseNames[id] == nil ? "指数" : "历史案例")
            }
            if let last = try state(id)["last_bar_date"] as? String,
               try inst(id)["primary_source"] as? String != "历史样本" || last > (entry["end"] as? String ?? "") { continue }
            let contents = try String(contentsOf: folder.appendingPathComponent(id.replacingOccurrences(of: ":", with: "_") + ".csv"), encoding: .utf8)
            var lines = contents.split(whereSeparator: \.isNewline)[...]
            guard let header = lines.popFirst() else { throw EngineFailure("案例行情为空") }
            let keys = header.split(separator: ",").map(String.init)
            let values = try lines.map { line -> StoreRow in
                let cells = line.split(separator: ",", omittingEmptySubsequences: false)
                guard cells.count == keys.count else { throw EngineFailure("案例行情格式错误") }
                var row = StoreRow()
                for (key, field) in zip(keys, cells) {
                    if key == "date" { row[key] = String(field) }
                    else { row[key] = Double(field).map { $0 as Any } ?? NSNull() }
                }
                return row
            }
            try commitBars(id, rows: values, source: entry["source"] as? String ?? "", full: true, reason: "教学案例升级", profile: entry["profile"] as? StoreRow ?? [:])
        }
        try addCaseEarnings()
    }
}
