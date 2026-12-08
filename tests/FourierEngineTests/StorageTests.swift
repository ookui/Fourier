import Foundation
import Darwin
import Testing
@testable import FourierEngine

struct StorageTests {
    private let resources = TestResources.url

    private func workspace(_ run: (NativeStore) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let cfg = try NativeConfig(resources: resources).load(root: root)
        let store = try NativeStore(root: root, resources: resources, config: cfg)
        defer { store.close() }
        try run(store)
    }

    private func bar(_ date: String, _ price: Double, _ factor: Double = 1) -> StoreRow {
        ["date": date, "open": price, "high": price + 1, "low": price - 1, "close": price, "volume": 100, "factor": factor]
    }

    @Test func addingPDDReopensLegacyHoldingAndNotes() throws {
        try workspace { store in
            try store.execute("INSERT INTO instruments(id,market,code,name,archived) VALUES('US:PDD.US','US','PDD.US','拼多多',1)")
            try store.execute("INSERT INTO notes(instrument_id,method,body_md) VALUES('US:PDD.US','stage','旧笔记')")
            for input in ["PDD", "pdd.us"] {
                let id = try store.add(input)
                #expect(id == "US:PDD.US")
                #expect(try store.inst(id)["archived"] as? Int == 0)
                #expect(try store.notes(id, method: "stage").first?["body_md"] as? String == "旧笔记")
            }
            #expect(try store.one("SELECT id FROM instruments WHERE id='US:PDD'").isEmpty)
        }
    }

    @Test func snapshotAndRoundTripHistory() throws {
        try workspace { store in
            let id = "US:NVDA"
            let history = [bar("2025-01-02", 10), bar("2025-01-03", 11)]
            try store.commitBars(id, rows: history, source: "a", full: true)
            let prior = try store.version(id)
            try store.patchBars(id, rows: [bar("2025-01-06", 12)], source: "b", status: "最新", message: "已补齐")
            #expect(try store.patched(id) == ["2025-01-06"])
            #expect(try store.settled(id) == "2025-01-03")
            try store.commitBars(id, rows: [bar("2025-01-06", 13, 2)], source: "a", factors: [bar("2025-01-02", 10), bar("2025-01-03", 11, 2), bar("2025-01-06", 13, 2)])
            #expect(try store.frame(id).map(\.factor) == [1, 2, 2])
            #expect(try store.patched(id).isEmpty)
            #expect(try store.one("SELECT count(*) AS n FROM factors_archive")["n"] as? Int == 3)
            #expect(try store.version(id) != prior)
            // Malformed replacement must roll back its archives and its generation.
            #expect(throws: EngineFailure.self) { try store.commitBars(id, rows: [["date": "2025-01-07", "close": 12]], source: "broken", full: true) }
            #expect(try store.frame(id).map(\.close) == [10, 11, 13])
            #expect(try store.one("SELECT count(*) AS n FROM source_changes")["n"] as? Int == 0)
            try store.commitBars(id, rows: history, source: "c", full: true, reason: "测试")
            #expect(try store.one("SELECT count(*) AS n FROM bars_daily_archive")["n"] as? Int == 4)
            #expect(try store.one("SELECT report FROM source_changes")["report"] as? String == "a → c，旧 3 日，新 2 日，重合 2 日，最大收盘差 0.000%")
            try store.execute("INSERT INTO live_bars(instrument_id,date,open,high,low,close,volume,source) VALUES(?,?,?,?,?,?,?,?)",
                              [id, "2025-01-06", 14, 15, 13, 14, 50, "b"])
            #expect(try store.frame(id, includeLive: true).last?.close == 14)
            #expect(try store.frame(id, asOf: "2025-01-07", includeLive: true).count == 2)
            #expect(try store.provisional(id)?["source"] as? String == "b")
        }
    }

    @Test func locksCorruptionAndPersistentAdoption() throws {
        try workspace { store in
            let physical = try #require(realpath(store.root.path, nil))
            defer { free(physical) }
            #expect(store.root.path == String(cString: physical))
            #expect(store.path.path.hasPrefix(store.root.path + "/"))
            let second = try NativeStore(root: store.root, resources: resources, config: store.config)
            #expect(second.readonly)
            #expect(throws: EngineFailure.self) { try second.add("AMD") }
            second.close()
            #expect(try store.inst("HK:0700")["name"] as? String == "腾讯控股")
            _ = try store.handleNonAnalysis("delete", ["id": "HK:0700"])
            store.close()
            #expect(throws: EngineFailure.self) { try store.writeable() }
            let next = try NativeStore(root: store.root, resources: resources, config: store.config)
            #expect(throws: EngineFailure.self) { try next.inst("HK:0700") }
            next.close()
            let bytes = Data("damaged database".utf8)
            try bytes.write(to: store.path)
            let damaged = try NativeStore(root: store.root, resources: resources, config: store.config)
            defer { damaged.close() }
            #expect(damaged.readonly)
            #expect(damaged.warning.contains("完整性"))
            #expect(try Data(contentsOf: damaged.path) == bytes)
            #expect(try (damaged.home(latest: { _ in "" })["rows"] as? [StoreRow])?.isEmpty == true)
        }
    }

    @Test func indicesUseTheBroadBenchmark() throws {
        try workspace { store in
            let tencent = try store.add("700")
            let tech = try store.add("HSTECH")
            var bench: [String: String] = [:]
            for id in ["IDX:SPX", "IDX:HSI", "IDX:ACWI", tencent, tech] {
                bench[id] = try store.inst(id)["bench_id"] as? String
            }
            #expect(bench == ["IDX:SPX": "IDX:ACWI", "IDX:HSI": "IDX:ACWI", "IDX:ACWI": "IDX:ACWI",
                              tencent: "IDX:HSI", tech: "IDX:HSI"])
            #expect(throws: EngineFailure.self) { try store.handleNonAnalysis("delete", ["id":"IDX:ACWI"]) }
        }
    }

    @Test func editingDeletionAndProtectedBenchmarks() throws {
        try workspace { store in
            let id = try store.add("AAPL")
            _ = try store.handleNonAnalysis("edit", ["id":id, "name":"Apple", "group":"科技", "bench":"NDX"])
            #expect(throws: EngineFailure.self) { try store.handleNonAnalysis("delete", ["id":"IDX:NDX"]) }
            #expect(throws: EngineFailure.self) { try store.handleNonAnalysis("delete", ["id":"IDX:SPX"]) }
            _ = try store.handleNonAnalysis("save_note", ["id":id, "method":"stage", "body":"笔记"])
            let key = try #require(store.notes(id, method:"stage").first?["id"] as? Int)
            _ = try store.handleNonAnalysis("save_note", ["id":id, "method":"stage", "key":key, "body":"更新笔记"])
            _ = try store.handleNonAnalysis("archive", ["id":id])
            #expect(try store.inst(id)["archived"] as? Int == 1)
            _ = try store.handleNonAnalysis("restore", ["id":id])
            #expect(try store.inst(id)["archived"] as? Int == 0)
            let exported = try #require(store.handleNonAnalysis("export", ["id":id,"method":"stage","directory":"导出"]) as? StoreRow)
            #expect(try String(contentsOfFile: exported["path"] as! String, encoding:.utf8).contains("更新笔记"))
            try store.commitBars(id, rows:[bar("2025-01-03", 12)], source:"a")
            _ = try store.handleNonAnalysis("anchor", ["id":id, "date":"2025-01-03", "label":"研究"])
            _ = try store.handleNonAnalysis("earning", ["id":id, "date":"2025-01-03", "period":"2025Q1", "timing":"amc"])
            try store.usage("a", id, "test", 1, true)
            let result = try #require(store.handleNonAnalysis("delete", ["id":id]) as? StoreRow)
            let file = try #require(result["export"] as? String)
            #expect(try String(contentsOfFile: file, encoding:.utf8).contains("更新笔记"))
            for table in ["source_usage","notes","bars_daily","earnings_events","custom_anchors"] {
                #expect(try store.rows("SELECT * FROM \(table) WHERE instrument_id=?", [id]).isEmpty)
            }
        }
    }

    @Test func cacheMigrationPreservesSignalHistory() throws {
        try workspace { store in
            let id = "US:NVDA"
            let v = try store.version(id)
            let old: [StoreRow] = [["time":"2025-01-03", "text":"1买?"]]
            try store.execute("INSERT INTO chan_bsp_history(instrument_id,timeframe,version,bsp_json,events) VALUES(?,?,?,?,?)",
                              [id, "chan_d", "studies-v5", String(decoding: try JSONSerialization.data(withJSONObject: old), as: UTF8.self), "[]"])
            #expect(try store.signalEvents(id, method:"chan_d",version:v,points:old,date:"2025-01-06").isEmpty)
            #expect(try store.signalEvents(id, method:"chan_d",version:v,points:[],date:"2025-01-06").first?["type"] as? String == "bsp_lost")
            let method: StoreRow = ["method":"chan_d", "timeframe":"D", "points":old, "events":[]]
            let snapshot: StoreRow = ["last":"2025-01-06","provisional":NSNull(),"change":0.125]
            try store.saveCache(id, version:v, methods:["chan_d":method], snapshot:snapshot)
            #expect(try store.cached(id, version:v)?["change"] as? Double == 0.125)
            #expect(try store.cached(id, version:v, method:"chan_d")?["method"] as? String == "chan_d")
            #expect(try store.cached(id, version:"studies-v5", method:"chan_d") == nil)
        }
    }
}
