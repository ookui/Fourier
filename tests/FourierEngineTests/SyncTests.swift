import Foundation
import Testing

@testable import FourierEngine

struct SyncTests {
  final class Fixture {
    var rows: [QuoteRow] = []
    var live: [QuoteRow] = []
    var actions: [String] = []
    var calls: [String] = []
    var fail = false
    func get(_ src: String, _ id: String, _ action: String, _ start: String, _ end: String)
      async throws -> Any
    {
      actions.append(action)
      calls.append(src + ":" + action)
      if fail { throw EngineFailure("不可用") }
      switch action {
      case "history":
        return [
          "rows": rows.filter {
            ($0["date"] as! String) >= start && ($0["date"] as! String) <= end
          },
          "profile": ["name": "NVIDIA", "list_date": "1999-01-22"],
        ] as QuoteRow
      case "factors": return rows
      case "live": return live
      case "earnings": return [QuoteRow]()
      default: return QuoteRow()
      }
    }
  }
  private func bar(_ day: String, _ price: Double = 10, _ factor: Double = 1) -> QuoteRow {
    [
      "date": day, "open": price, "close": price, "high": price + 1, "low": price - 1,
      "volume": 100.0, "factor": factor, "time": day + " 11:00",
    ]
  }
  private func withSync(_ test: (NativeSync, NativeStore, Fixture) async throws -> Void)
    async throws
  {
    let fm = FileManager.default
    let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    let tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let resources = tmp.appendingPathComponent("resources")
    let workspace = tmp.appendingPathComponent("workspace")
    try fm.createDirectory(at: resources, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: tmp) }
    try fm.createSymbolicLink(
      at: resources.appendingPathComponent("engine"),
      withDestinationURL: repo.appendingPathComponent("Resources/engine"))
    try fm.createSymbolicLink(
      at: resources.appendingPathComponent("calendars"),
      withDestinationURL: repo.appendingPathComponent("Resources/calendars"))
    var cfg = try NativeConfig(resources: TestResources.url).defaults
    var sources = cfg["sources"] as! QuoteRow
    sources["US"] = ["yfinance"]
    sources["wind"] = ["mode": "off"]
    cfg["sources"] = sources
    let store = try NativeStore(root: workspace, resources: resources, config: cfg)
    defer { store.close() }
    let calendar = try TradingCalendar(resources: resources, config: cfg)
    let wind = try NativeWindSession(
      executable: URL(fileURLWithPath: "/usr/bin/false"), resources: resources, config: cfg)
    defer { wind.close() }
    let data = Fixture()
    data.rows = [bar("2024-01-02"), bar("2024-01-03")]
    let now = try #require(ISO8601DateFormatter().date(from: "2024-01-04T16:00:00Z"))
    let sync = NativeSync(
      store: store, calendar: calendar, resources: resources, wind: wind, now: { now },
      fetch: data.get)
    try await test(sync, store, data)
  }

  @Test func citicSnapshotThenWindRecovery() async throws {
    try await withSync { sync, store, fixture in
      let id = try store.add("中信半导体指数")
      let calendar = try TradingCalendar(resources: store.resources, config: store.config)
      let wind = try NativeWindSession(executable: URL(fileURLWithPath: "/usr/bin/false"),
                                       resources: store.resources, config: store.config)
      defer { wind.close() }
      let offline = NativeSync(store: store, calendar: calendar, resources: store.resources, wind: wind)
      _ = try await offline.sync(id, cutoff: "2026-12-07")
      let frame = try store.frame(id)
      #expect(frame.count == 1701)
      #expect(frame.first?.day == "2019-12-02")
      #expect(frame.last?.day == "2026-12-07")
      #expect(frame.last?.close == 2689.17)
      #expect(frame.last?.volume == 3377571700)
      _ = try await offline.sync(id, cutoff: "2026-12-08")
      #expect(try store.state(id)["status"] as? String == "离线")
      #expect(try store.frame(id).last?.day == "2026-12-07")
      var cfg = store.config
      var sources = cfg["sources"] as! QuoteRow
      sources["wind"] = ["mode": "auto"]
      cfg["sources"] = sources
      store.config = cfg
      fixture.rows = frame.map { bar($0.day, $0.close) } + [bar("2026-12-08", 2700)]
      _ = try await sync.sync(id, cutoff: "2026-12-08")
      #expect(fixture.calls == ["windpy:history"])
      #expect(try store.inst(id)["primary_source"] as? String == "windpy")
      #expect(try store.frame(id).last?.day == "2026-12-08")
      #expect(try store.one("SELECT count(*) n FROM bars_daily_archive WHERE instrument_id=?", [id])["n"] as? Int == 1701)
    }
  }

  @Test func unchangedFactorRevisionAndArchive() async throws {
    try await withSync { sync, store, data in
      let id = "US:NVDA"
      #expect(try await sync.sync(id, cutoff: "2024-01-03") == "已更新至 2024-01-03")
      data.actions = []
      #expect(try await sync.sync(id, cutoff: "2024-01-03") == "已是最新")
      #expect(data.actions.isEmpty)
      data.rows[1]["factor"] = 2.0
      data.rows.append(bar("2024-01-04", 10, 2))
      _ = try await sync.sync(id, cutoff: "2024-01-04")
      #expect(data.actions == ["history", "factors"])
      #expect(try store.frame(id).map(\.factor) == [1, 2, 2])
      data.rows[0] = bar("2024-01-02", 20)
      data.rows.append(bar("2024-01-05", 15))
      _ = try await sync.sync(id, cutoff: "2024-01-05")
      #expect(try store.one("SELECT reason FROM source_changes")["reason"] as? String == "重叠区修订")
      #expect(try store.frame(id).map(\.close) == [20, 10, 10, 15])
    }
  }

  @Test func liveLagPatchRecoveryAndOffline() async throws {
    try await withSync { sync, store, data in
      let id = "US:NVDA"
      _ = try await sync.sync(id, cutoff: "2024-01-03")
      data.live = [bar("2024-01-04", 13)]
      let live = try await sync.sync(id, live: true, cutoff: "2024-01-03")
      #expect(live.contains("盘中 11:00 现价 13.00"))
      #expect(try store.frame(id).count == 2)
      #expect(try store.frame(id, includeLive: true).count == 3)
      let lag = try await sync.sync(id, cutoff: "2024-01-04")
      #expect(lag.contains("补齐数据"))
      #expect(try store.patched(id) == ["2024-01-04"])
      data.rows.append(bar("2024-01-04", 12.5))
      _ = try await sync.sync(id, cutoff: "2024-01-04")
      #expect(try store.patched(id).isEmpty)
      #expect(try store.frame(id).last?.close == 12.5)
      data.fail = true
      let offline = try await sync.sync(id, cutoff: "2024-01-05")
      #expect(offline.contains("离线数据"))
      #expect(try store.frame(id).count == 3)
    }
  }

  @Test func disablingPinnedWindKeepsSourceUntilExplicitReplacement() async throws {
    try await withSync { sync, store, fixture in
      let id = "US:NVDA"
      var config = store.config
      var sources = config["sources"] as! QuoteRow
      sources["wind"] = ["mode": "auto"]
      config["sources"] = sources
      store.config = config
      _ = try await sync.sync(id, source: "wind", cutoff: "2024-01-03")
      let generation = try #require(store.inst(id)["gen"] as? Int)
      sources["wind"] = ["mode": "off"]
      config["sources"] = sources
      store.config = config
      fixture.live = [bar("2024-01-04", 12)]
      fixture.calls = []
      _ = try await sync.sync(id, cutoff: "2024-01-04")
      #expect(fixture.calls == ["yfinance:live"])
      #expect(try store.inst(id)["primary_source"] as? String == "windpy")
      #expect(try store.inst(id)["gen"] as? Int == generation)
      #expect(try store.patched(id) == ["2024-01-04"])
      fixture.rows.append(bar("2024-01-04", 12.3))
      _ = try await sync.sync(id, source: "yfinance", cutoff: "2024-01-04")
      #expect(try store.inst(id)["gen"] as? Int == generation + 1)
      #expect(try store.one("SELECT count(*) n FROM bars_daily_archive")["n"] as? Int == 3)
    }
  }
}
