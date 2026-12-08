import Foundation

/// The only entry point for public market data. Each actual request is audited by MarketRequest.
final class MarketAdapters: @unchecked Sendable {
  let store: NativeStore
  let calendar: TradingCalendar
  let resources: URL
  let wind: NativeWindSession
  let urlClient = URLSessionClient()
  let impersonate: ImpersonateClient
  let auth = YahooCredentials()

  init(store: NativeStore, calendar: TradingCalendar, resources: URL, wind: NativeWindSession) {
    self.store = store
    self.calendar = calendar
    self.resources = resources
    self.wind = wind
    impersonate = ImpersonateClient(
      library: resources.deletingLastPathComponent()
        .appendingPathComponent("Frameworks/libcurl-impersonate.dylib"))
  }

  func request(_ source: String, id: String) -> MarketRequest {
    let timeout = QuoteRows.number((store.config["sync"] as? QuoteRow)?["timeout"]) ?? 12
    let http = (store.config["sources"] as? QuoteRow)?["http"] as? QuoteRow
    let client: any HTTPClient =
      source == "yfinance" && http?["yahoo_client"] as? String == "impersonate"
      ? impersonate : urlClient
    let headers =
      source == "akshare" ? ["User-Agent": "python-requests/2.34.2", "Accept": "*/*"] : [:]
    return MarketRequest(client: client, timeout: timeout, defaultHeaders: headers) {
      [store] endpoint, count, ok, message, fields in
      try store.usage(source, id, endpoint, count, ok, message, fields)
    }
  }

  func yahoo(_ id: String) throws -> YahooMarketData {
    let s = try store.catalog.resolve(id)
    guard let symbol = s["yfinance"] as? String, !symbol.isEmpty, let region = s["region"] as? String else {
      throw EngineFailure("Yahoo 未配置此资产的行情代码")
    }
    return YahooMarketData(
      http: request("yfinance", id: id), auth: auth, symbol: symbol, region: region)
  }
  func sina(_ id: String) throws -> SinaMarketData {
    SinaMarketData(
      http: request("akshare", id: id), resources: resources, symbol: try store.catalog.resolve(id))
  }

  func fetch(_ source: String, _ id: String, _ action: String, _ start: String, _ end: String)
    async throws -> Any
  {
    do {
      if source == "windpy" {
        return try await wind.fetch(store: store, id: id, action: action, start: start, end: end)
      }
      let tolerance =
        QuoteRows.number((store.config["sync"] as? QuoteRow)?["quote_rounding_relative"]) ?? 0
      let sessions = try calendar.sessions(id, after: MarketDay.offset(start, by: -1), through: end)
      if source == Self.windSnapshot, id == "IDX:CI005834", action == "history" {
        let file = resources.appendingPathComponent("engine/data/CI005834.json")
        let bytes = try Data(contentsOf: file)
        guard var rows = try JSONSerialization.jsonObject(with: bytes) as? [QuoteRow] else {
          throw EngineFailure("中信半导体指数历史文件格式错误")
        }
        for i in rows.indices { rows[i]["factor"] = 1.0 }
        let valid = try QuoteRows.normalized(rows, sessions: Set(sessions), tolerance: tolerance, settlement: false)
        try store.usage(source, id, "CI005834.WI 日线快照", valid.count, true, "", 7)
        return ["rows": valid, "profile": QuoteRow()] as QuoteRow
      }
      if source == "yfinance"
        || (source == "akshare" && action == "factors" && id.hasPrefix("IDX:"))
      {
        let client = try yahoo(id)
        switch action {
        case "history":
          let data = try await client.chart(start: start, end: end, historyFallback: true)
          return [
            "rows": try QuoteRows.normalized(
              data.rows, sessions: Set(sessions), tolerance: tolerance,
              settlement: id.hasPrefix("FUT:")),
            "profile": data.profile,
          ] as QuoteRow
        case "factors":
          let rows = try await client.chart(start: start, end: end, historyFallback: true).rows
          return rows.compactMap { r -> QuoteRow? in
            guard let f = QuoteRows.number(r["factor"]), f > 0, f.isFinite else { return nil }
            return ["date": r["date"]!, "factor": f]
          }
        case "earnings": return try await client.earnings()
        case "live": return try await client.live(start: start, end: end)
        default: return QuoteRow()
        }
      }
      guard source == "akshare" else { throw EngineFailure("未知行情来源 " + source) }
      let client = try sina(id)
      switch action {
      case "history":
        var rows = try await client.prices()
        if client.market == "IDX" {
          for i in rows.indices { rows[i]["factor"] = 1.0 }
        } else {
          let changes = try await client.factors(days: sessions)
          let map = Dictionary(
            uniqueKeysWithValues: changes.map { ($0["date"] as! String, $0["factor"]!) })
          for i in rows.indices { rows[i]["factor"] = map[rows[i]["date"] as? String ?? ""] }
        }
        return [
          "rows": try QuoteRows.normalized(
            rows, sessions: Set(sessions), tolerance: tolerance, settlement: false),
          "profile": QuoteRow(),
        ] as QuoteRow
      case "factors":
        // The legacy factors endpoint returns forward-filled calendar dates, including weekends.
        let f = MarketDay.formatter("yyyy-MM-dd")
        guard let lo = f.date(from: start), let hi = f.date(from: end) else {
          throw EngineFailure("无效日期")
        }
        let count = max(0, Int(hi.timeIntervalSince(lo) / MarketDay.daySeconds) + 1)
        return try await client.factors(
          days: (0..<count).map {
            f.string(from: lo.addingTimeInterval(Double($0) * MarketDay.daySeconds))
          })
      case "profile": return try await client.profile()
      case "earnings": return try await client.earnings(start: start, end: end)
      default: throw EngineFailure("该来源不提供当日行情")
      }
    } catch {
      try store.usage(source, id, action, 0, false, error.localizedDescription)
      throw error
    }
  }
}

extension MarketAdapters {
  static let windSnapshot = "Wind 历史快照"
}
