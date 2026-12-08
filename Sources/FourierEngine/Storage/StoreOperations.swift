import Foundation

extension NativeStore {
    var defaultBenchmarks: [String: String] {
        (config["benchmarks"] as? StoreRow)?["default"] as? [String: String] ?? [:]
    }

    var benchmarks: [String] {
        let defaults = defaultBenchmarks
        let markets = ["US", "HK", "CN", "FUT", "IDX"]
        let order = markets + defaults.keys.filter { !markets.contains($0) }.sorted()
        var seen = Set<String>()
        return order.compactMap { defaults[$0] }.filter { seen.insert($0).inserted }
    }

    @discardableResult
    func add(_ query: String, name: String = "", group: String = "观察", bench: String = "",
             listDate: String? = nil, currency: String? = nil) throws -> String {
        let canonical = try catalog.parse(query)
        let symbol = try catalog.resolve(canonical)
        let region = symbol["region"] as? String ?? ""
        var benchmark = try bench.isEmpty ? defaultBenchmarks[region] ?? "" : catalog.parse(bench)
        // An index would otherwise be its own market's default and measure itself: it takes the
        // broader index benchmark, which alone stays its own benchmark.
        if bench.isEmpty, let broad = defaultBenchmarks["IDX"], !broad.isEmpty {
            if canonical == broad { benchmark = canonical } else if benchmark == canonical { benchmark = broad }
        }
        guard benchmark.hasPrefix("IDX:") else { throw EngineFailure("基准须为预置指数") }
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let groupName = group.trimmingCharacters(in: .whitespacesAndNewlines)
        return try transaction {
            // Retain the original primary key and all annotations in older workspaces.
            var id = canonical
            if canonical.hasPrefix("US:") {
                id = try one("SELECT id FROM instruments WHERE id IN (?, ?) ORDER BY id LIMIT 1",
                             [canonical, canonical + ".US"])["id"] as? String ?? canonical
            }
            try execute("""
                INSERT INTO instruments(id,market,code,name,currency,list_date,exchange,bench_id,group_name)
                VALUES(?,?,?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET archived=0
                """, [id, symbol["market"] ?? "", symbol["code"] ?? "", label.isEmpty ? symbol["name"] ?? "" : label,
                      currency as Any? ?? symbol["currency"] ?? NSNull(), listDate as Any? ?? NSNull(), region, benchmark,
                      groupName.isEmpty ? "观察" : groupName])
            if benchmark != id, try one("SELECT id FROM instruments WHERE id=?", [benchmark]).isEmpty {
                try add(benchmark, group: "指数")
            }
            return id
        }
    }

    func home(latest: (String) throws -> String, recompute: ((String) throws -> StoreRow)? = nil) throws -> StoreRow {
        var list: [StoreRow]
        do {
            list = try rows("""
                SELECT i.*,z.status,z.message,z.last_bar_date,c.body AS cache FROM instruments i
                LEFT JOIN sync_state z ON z.instrument_id=i.id LEFT JOIN overview_cache c ON c.instrument_id=i.id
                ORDER BY i.created_at,i.id
                """)
        } catch { if readonly { list = [] } else { throw error } }
        for index in list.indices {
            guard let id = list[index]["id"] as? String else { continue }
            if let text = list[index].removeValue(forKey: "cache") as? String,
               var snapshot = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? StoreRow {
                if !snapshot.isEmpty, snapshot["playbook"] == nil, !readonly, let recompute, let fresh = try? recompute(id) { snapshot = fresh }
                list[index].merge(snapshot) { _, new in new }
            }
            let status = list[index]["status"] as? String
            if status == nil || status == "最新" {
                do {
                    let last = list[index]["last_bar_date"] as? String ?? ""
                    list[index]["status"] = try last >= latest(id) && !wanted(id).backfill ? "最新" : "待更新"
                } catch { list[index]["status"] = "日历待更新" }
            }
        }
        let cfg = config
        let params = cfg.filter { ["stage", "trend", "avwap", "profile", "chan", "levels", "playbook"].contains($0.key) }
        let indexOptions = catalog.indexOrder.map { ["id": "IDX:" + $0, "name": catalog.indices[$0]![4]] }
        var result: StoreRow = ["rows": list, "benchmarks": benchmarks, "index_options": indexOptions, "root": root.path, "database": path.path,
                "warning": warning, "readonly": readonly, "training": training,
                "refresh_minutes": (cfg["sync"] as? StoreRow)?["refresh_minutes"] ?? NSNull(),
                "ui": cfg["ui"] ?? NSNull(), "params": params]
        if let health = try? NativeSync.healthResults(self), health.contains(where: { ($0["ok"] as? NSNumber)?.intValue == 0 }) {
            result["source_alert"] = "数据源异常"
        }
        return result
    }

    func settings(configText: String, calendarWarnings: [String]) throws -> StoreRow {
        var result: StoreRow = ["root": root.path, "database": path.path, "config": configText,
                                "usage": [], "reports": [], "warning": warning, "export": ""]
        if readonly && warning.contains("完整性") { return result }
        let days = (config["sync"] as? StoreRow)?["usage_days"] as? Int ?? 30
        result["calendars"] = calendarWarnings
        if let health = try? NativeSync.healthResults(self), !health.isEmpty { result["source_health"] = health }
        result["usage"] = try rows("""
            SELECT source,endpoint,count(*) calls,sum(rows) total,sum(fields) fields,sum(1-ok) failures
            FROM source_usage WHERE ts>=datetime('now',?) GROUP BY source,endpoint ORDER BY calls DESC
            """, ["-\(days) days"])
        result["reports"] = try rows("SELECT * FROM source_changes ORDER BY rowid DESC LIMIT 30")
        result["export"] = (config["paths"] as? StoreRow)?["notes_export_dir"] ?? ""
        return result
    }

    func handleNonAnalysis(_ op: String, _ args: StoreRow) throws -> Any? {
        let id = args["id"] as? String ?? ""
        let method = args["method"] as? String ?? ""
        let hidden = args["hide"] as? Bool == true ? 1 : 0
        let key = (args["key"] as? NSNumber)?.intValue ?? 0
        func required(_ field: String) throws -> String {
            guard let value = args[field] as? String else { throw EngineFailure("缺少字段 " + field) }
            return value
        }
        switch op {
        case "add":
            if training { throw EngineFailure("请返回个人工作区添加资产") }
            return ["id": try add(required("query"), name: args["name"] as? String ?? "", group: args["group"] as? String ?? "",
                                  bench: args["bench"] as? String ?? "", listDate: args["list_date"].flatMap(nonemptyText),
                                  currency: args["currency"].flatMap(nonemptyText))]
        case "archive", "restore":
            try execute("UPDATE instruments SET archived=? WHERE id=?", [op == "archive" ? 1 : 0, id])
        case "edit":
            try transaction {
                var bench: Any = NSNull()
                if let text = args["bench"] as? String, !text.isEmpty {
                    let id = try catalog.parse(text)
                    guard id.hasPrefix("IDX:") else { throw EngineFailure("基准须为指数") }
                    if try one("SELECT id FROM instruments WHERE id=?", [id]).isEmpty { try add(id, group: "指数") }
                    bench = id
                }
                try execute("""
                    UPDATE instruments SET name=?,group_name=?,bench_id=coalesce(?,bench_id),
                    currency=coalesce(nullif(?,''),currency),list_date=coalesce(nullif(?,''),list_date),revision=revision+1 WHERE id=?
                    """, [try required("name"), try required("group"), bench, args["currency"] ?? "", args["list_date"] ?? "", id])
            }
        case "save_note":
            let body = try required("body")
            if key != 0 {
                try execute("UPDATE notes SET body_md=?,updated_at=CURRENT_TIMESTAMP,hidden=? WHERE id=? AND instrument_id=? AND method=?",
                            [body, hidden, key, id, method])
            } else { try execute("INSERT INTO notes(instrument_id,method,body_md) VALUES(?,?,?)", [id, method, body]) }
        case "export":
            let target = (args["directory"] as? String).flatMap(nonemptyText) ?? (config["paths"] as? StoreRow)?["notes_export_dir"] as? String ?? ""
            guard !target.isEmpty else { throw EngineFailure("请选择导出目录") }
            guard let title = Self.methodTitles[method] else { throw EngineFailure("未知分析方法") }
            _ = try catalog.parse(id)
            let entries = try notes(id, method: method)
            let dest = Self.resolve(target, relativeTo: root)
            let filename = id.replacingOccurrences(of: ":", with: "-") + "-" + method + "-" + UUID().uuidString + ".md"
            let file = dest.appendingPathComponent(filename)
            let body = entries.map { "## " + ($0["updated_at"] as? String ?? "") + "\n\n" + ($0["body_md"] as? String ?? "") }.joined(separator: "\n\n")
            try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
            try ("# " + id + " · " + title + "\n\n" + body).write(to: file, atomically: true, encoding: .utf8)
            return ["path": file.path]
        case "delete":
            return ["export": try delete(id)]
        case "anchor", "earning":
            let day = try canonicalDate(required("date"))
            try transaction {
                if op == "anchor" {
                    guard !(try one("""
                        SELECT b.date FROM bars_daily b JOIN instruments i ON b.gen=i.gen AND i.id=b.instrument_id
                        WHERE i.id=? AND b.date=?
                        """, [id, day])).isEmpty else { throw EngineFailure("所选日期没有已收盘 K 线") }
                    if key != 0 {
                        try execute("UPDATE custom_anchors SET date=?,label=?,note=?,hidden=? WHERE id=? AND instrument_id=?",
                                    [day, try required("label"), args["note"] ?? "", hidden, key, id])
                    } else {
                        try execute("INSERT INTO custom_anchors(instrument_id,date,label,note) VALUES(?,?,?,?)",
                                    [id, day, try required("label"), args["note"] ?? ""])
                    }
                } else {
                    let timing = try required("timing")
                    guard ["bmo", "amc", "unknown"].contains(timing) else { throw EngineFailure("公告时段无效") }
                    try execute("""
                        INSERT INTO earnings_events VALUES(?,?,?,?,?,1,?) ON CONFLICT(instrument_id,period) DO UPDATE SET
                        announce_date=excluded.announce_date,timing=excluded.timing,source='手工',is_manual=1,hidden=excluded.hidden
                        """, [id, try required("period"), day, timing, "手工", hidden])
                }
                try execute("UPDATE instruments SET revision=revision+1 WHERE id=?", [id])
            }
        default: return nil
        }
        return StoreRow()
    }

    func notes(_ id: String, method: String) throws -> [StoreRow] {
        try rows("SELECT * FROM notes WHERE hidden=0 AND instrument_id=? AND method=? ORDER BY updated_at DESC,id DESC", [id, method])
    }

    private func nonemptyText(_ value: Any) -> String? {
        guard let s = value as? String, !s.isEmpty else { return nil }
        return s
    }

    private func canonicalDate(_ text: String) throws -> String {
        let day = String(text.prefix(10))
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.isLenient = false
        guard let date = formatter.date(from: day) else { throw EngineFailure("日期无效") }
        return formatter.string(from: date)
    }

    private static let methodTitles = [
        "summary": "综合摘要", "stage": "阶段与相对强度", "trend_template": "趋势模板", "avwap": "锚定 VWAP",
        "volume_profile": "成交量分布", "chan_d": "缠论 · 日线", "chan_w": "缠论 · 周线", "levels": "关键价位梯", "environment": "市场环境"
    ]

    private func delete(_ id: String) throws -> String {
        if training { throw EngineFailure("历史案例中的资产不可删除") }
        return try transaction {
            guard !(try one("SELECT id FROM instruments WHERE id=?", [id])).isEmpty else { throw EngineFailure("资产不存在") }
            guard !benchmarks.contains(id) else { throw EngineFailure("默认基准指数不可删除；可在配置中更换默认基准后再删除") }
            let users = try rows("SELECT id FROM instruments WHERE bench_id=? AND id<>? ORDER BY id", [id, id]).compactMap { $0["id"] as? String }
            guard users.isEmpty else { throw EngineFailure("以下资产以它为基准：" + users.joined(separator: "、") + "。请先更改它们的基准") }
            let notes = try rows("SELECT * FROM notes WHERE instrument_id=? ORDER BY method,updated_at", [id])
            var exported = ""
            if !notes.isEmpty {
                let folder = root.appendingPathComponent("已删除资产")
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let stamp = DateFormatter()
                stamp.locale = Locale(identifier: "en_US_POSIX")
                stamp.dateFormat = "yyyyMMdd-HHmmss"
                let prefix = id.replacingOccurrences(of: ":", with: "-") + "-" + stamp.string(from: Date())
                var file = folder.appendingPathComponent(prefix + ".md")
                if FileManager.default.fileExists(atPath: file.path) { file = folder.appendingPathComponent(prefix + "-" + UUID().uuidString + ".md") }
                let body = notes.map { entry -> String in
                    let method = entry["method"] as? String ?? ""
                    return "## " + (Self.methodTitles[method] ?? method) + " · " + (entry["updated_at"] as? String ?? "") +
                        "\n\n" + (entry["body_md"] as? String ?? "")
                }.joined(separator: "\n\n")
                try ("# " + id + " · 删除前导出的笔记\n\n" + body).write(to: file, atomically: true, encoding: .utf8)
                exported = file.path
            }
            for table in ["bars_daily", "bars_daily_archive", "adj_factors", "factors_archive", "earnings_events", "custom_anchors",
                          "notes", "sync_state", "analysis_cache", "overview_cache", "chan_bsp_history", "source_changes", "live_bars", "source_usage"] {
                try execute("DELETE FROM \(table) WHERE instrument_id=?", [id])
            }
            try execute("DELETE FROM meta WHERE key=?", ["history_from:" + id])
            try execute("DELETE FROM instruments WHERE id=?", [id])
            return exported
        }
    }
}
