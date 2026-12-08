import Foundation
import Testing
@testable import FourierEngine

struct ConfigurationTests {
    let project = TestResources.url

    @Test func symbolsAcrossMarketsAndAliases() throws {
        let symbols = try NativeSymbols(resources: project)
        for (query, id) in [(" 700.hk ", "HK:0700"), ("HK:00700", "HK:0700"), ("SH600519","CN:600519.SH"),
                            ("920001", "CN:920001.BJ"), ("BTC=F","FUT:BTC.CME"), ("brk.b","US:BRK.B"), ("SPX","IDX:SPX")] {
            #expect(try symbols.parse(query) == id)
        }
        #expect(try symbols.resolve("HK:0700")["akshare"] as? String == "00700")
        #expect(try symbols.resolve("FUT:BTC.CME")["akshare"] is NSNull)
        #expect(try symbols.resolve("IDX:SPX")["wind"] as? String == "SPX.GI")
        #expect(try symbols.parse(" pdd.us ") == "US:PDD")
        #expect(try symbols.parse("US:BRK.B.US") == "US:BRK.B")
        #expect(try symbols.resolve("US:PDD.US")["wind"] as? String == "PDD.O")
        #expect(try symbols.resolve("US:PDD.US")["yfinance"] as? String == "PDD")
        for query in ["中信半导体指数", "半导体（中信）", "ci005834.wi", "CI005834"] {
            #expect(try symbols.parse(query) == "IDX:CI005834")
        }
        #expect(try symbols.resolve("IDX:CI005834")["wind"] as? String == "CI005834.WI")
        #expect(throws: EngineFailure.self) { try symbols.parse("HK:PDD.US") }
        #expect(throws: EngineFailure.self) { try symbols.parse("123456") }
        #expect(throws: EngineFailure.self) { try symbols.parse("CN:NVDA") }
    }

    @Test func formMigrationAndTransactionalUpdates() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appendingPathComponent("tamon.toml")
        let input = """
        [ui]
        palette_version = 2
        background = "#E0EDF4" # 保留
        sidebar = "#BCA58D"
        [paths]
        notes_export_dir = "原 # 目录"#目录备注
        [custom]
        keep = "a # b"
        [sources.wind]
        mode = "bridge"
        bridge_url = "old"

        """
        try input.write(to: path, atomically: true, encoding: .utf8)
        let config = try NativeConfig(resources: project)
        let cfg = try config.load(root: root)
        let ui = try #require(cfg["ui"] as? [String: Any])
        #expect(ui["background"] as? String == "#F4F4F5")
        #expect(ui["sidebar"] as? String == "#BCA58D")
        let sources = try #require(cfg["sources"] as? [String:Any])
        #expect((sources["wind"] as? [String:String]) == ["mode":"windpy"])
        let form = config.form(cfg)
        #expect(form.compactMap { $0["group"] as? String } == ["公共","分析方法","界面"])
        try config.update(root: root, changes: [["section":"chan","key":"bs_type","value":["1","3a"]],
                                               ["section":"stage","key":"ma_weeks","value":26]])
        try config.update(root: root, changes: [["section":"paths","key":"notes_export_dir","value":"新 # 路径"]])
        try config.quoteColors(root: root, redUp: true)
        let result = try String(contentsOf: path, encoding: .utf8)
        #expect(result.contains(##"notes_export_dir = "新 # 路径"#目录备注"##))
        #expect(result.contains("# 保留"))
        #expect(result.contains(#"keep = "a # b""#))
        #expect(result.contains("bs_type = \"1,3a\""))
        #expect(result.contains("red_up = true"))
        #expect(throws: EngineFailure.self) { try config.update(root: root, changes: [["section":"profile","key":"value_area","value":1.5]]) }
        #expect(throws: EngineFailure.self) { try config.update(root: root, changes: [["section":"stage","key":"ma_weeks","value":false]]) }
        #expect(try String(contentsOf: path, encoding: .utf8) == result)
    }
}

extension ConfigurationTests {
    @Test func simultaneousIndependentEditsSurvive() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let config = try NativeConfig(resources: project)
        _ = try config.load(root: root)
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try config.update(root: root, changes: [["section":"stage","key":"ma_weeks","value":27]]) }
            group.addTask { try config.update(root: root, changes: [["section":"trend","key":"fast","value":38]]) }
            group.addTask { try config.quoteColors(root: root, redUp: true) }
            try await group.waitForAll()
        }
        let after = try config.load(root: root)
        #expect(NativeConfig.get(after, "stage", "ma_weeks") as? Int == 27)
        #expect(NativeConfig.get(after, "trend", "fast") as? Int == 38)
        #expect(NativeConfig.get(after, "ui", "red_up") as? Bool == true)
    }
}
