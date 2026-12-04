import Foundation

struct YahooMarketData {
  let http: MarketRequest
  let auth: YahooCredentials
  let symbol: String
  let region: String

  struct Snapshot {
    let rows: [QuoteRow]
    let profile: QuoteRow
  }

  func chart(start: String, end: String, historyFallback: Bool, forceTicker: Bool = false)
    async throws -> Snapshot
  {
    let f = MarketDay.formatter("yyyy-MM-dd")
    guard let lo = f.date(from: start), let hi = f.date(from: end) else {
      throw EngineFailure("无效的行情起止日期")
    }
    let params = [
      "period1": String(Int(lo.timeIntervalSince1970 - MarketDay.daySeconds)),
      "period2": String(Int(hi.timeIntervalSince1970 + 2 * MarketDay.daySeconds)),
      "interval": "1d", "events": "history",
    ]
    func fetch(_ host: String, _ endpoint: String, _ arguments: [String: String]) async throws
      -> Snapshot
    {
      let path = symbol.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? symbol
      return try await http.read(
        endpoint, "https://" + host + ".finance.yahoo.com/v8/finance/chart/" + path,
        params: arguments, fields: 7, headers: ["User-Agent": "Mozilla/5.0"]
      ) { data in
        let snapshot = try Self.decodeChart(data, start: start, end: end)
        return (snapshot, snapshot.rows.count)
      }
    }
    if !forceTicker {
      do {
        return try await fetch("query1", "yahoo_chart", params)
      } catch {
        guard historyFallback else { throw error }
      }
    }
    // Ticker.history(auto_adjust=False) requests prices and corporate actions; bounds
    // are trimmed to exchange-local days after decoding the exchange time zone.
    var fallback = params
    fallback["events"] = "div,splits,capitalGains"
    fallback["includePrePost"] = "false"
    for csrf in [false, true] {
      do {
        fallback["crumb"] = try await auth.crumb(http, csrf: csrf)
        return try await fetch("query2", "Ticker.history", fallback)
      } catch {
        await auth.clear()
        if csrf && forceTicker { throw error }
      }
    }
    return try await fetch("query1", "yahoo_chart", params)
  }

  static func decodeChart(_ data: Data, start: String, end: String) throws -> Snapshot {
    guard let root = try JSONSerialization.jsonObject(with: data) as? QuoteRow,
      let chart = root["chart"] as? QuoteRow, let result = (chart["result"] as? [QuoteRow])?.first,
      let meta = result["meta"] as? QuoteRow, let tz = meta["exchangeTimezoneName"] as? String,
      let zone = TimeZone(identifier: tz), let stamps = result["timestamp"] as? [Int],
      let indicators = result["indicators"] as? QuoteRow,
      let quote = (indicators["quote"] as? [QuoteRow])?.first,
      let adj = (indicators["adjclose"] as? [QuoteRow])?.first?["adjclose"] as? [Any]
    else { throw EngineFailure("Yahoo 缺少行情字段") }
    let keys = ["open", "high", "low", "close", "volume"]
    let columns = keys.compactMap { quote[$0] as? [Any] }
    guard columns.count == keys.count, columns.allSatisfy({ $0.count == stamps.count }),
      adj.count == stamps.count
    else { throw EngineFailure("Yahoo 行情字段长度不一致") }
    let day = MarketDay.formatter("yyyy-MM-dd", zone: zone)
    let rows = stamps.enumerated().compactMap { i, t -> QuoteRow? in
      let d = day.string(from: Date(timeIntervalSince1970: Double(t)))
      guard d >= start && d <= end else { return nil }
      var row: QuoteRow = ["date": d]
      for j in keys.indices { row[keys[j]] = columns[j][i] }
      if let c = QuoteRows.number(row["close"]), c > 0, let a = QuoteRows.number(adj[i]) {
        row["factor"] = a / c
      }
      return row
    }
    var profile: QuoteRow = [:]
    profile["name"] = meta["longName"] as? String ?? meta["shortName"] as? String
    profile["currency"] = meta["currency"] as? String
    if let first = QuoteRows.number(meta["firstTradeDate"]), first != 0 {
      profile["list_date"] = day.string(from: Date(timeIntervalSince1970: first))
    }
    if let last = QuoteRows.number(meta["regularMarketTime"]), last != 0 {
      profile["quote_time"] = MarketDay.formatter("yyyy-MM-dd HH:mm:ss", zone: zone).string(
        from: Date(timeIntervalSince1970: last))
    }
    return Snapshot(rows: rows, profile: profile)
  }

  func live(start: String, end: String) async throws -> [QuoteRow] {
    let snap = try await chart(start: start, end: end, historyFallback: false)
    var rows = snap.rows.compactMap { r -> QuoteRow? in
      guard QuoteRows.number(r["close"]) != nil else { return nil }
      var row: QuoteRow = ["date": r["date"]!, "time": "", "amount": NSNull()]
      for k in ["open", "high", "low", "close", "volume"] {
        if let v = QuoteRows.number(r[k]), v.isFinite {
          row[k] = k == "volume" ? v : Double(String(format: "%.7g", v)) ?? v
        } else {
          row[k] = NSNull()
        }
      }
      return row
    }
    if let stamp = snap.profile["quote_time"] as? String, !rows.isEmpty,
      rows.last?["date"] as? String == String(stamp.prefix(10))
    {
      rows[rows.count - 1]["time"] = String(stamp.prefix(16))
    }
    return rows
  }

  func earnings() async throws -> [QuoteRow] {
    var params = ["symbol": symbol, "offset": "0", "size": "25"]
    for csrf in [false, true] {
      do {
        if let crumb = try await auth.crumb(http, csrf: csrf) {
          params["crumb"] = crumb
        } else {
          params.removeValue(forKey: "crumb")
        }
        return try await http.read(
          "get_earnings_dates", "https://finance.yahoo.com/calendar/earnings",
          params: params, fields: 3
        ) { data in
          let rows = try Self.earningsTable(data, region: region)
          return (rows, rows.count)
        }
      } catch {
        await auth.clear()
        if csrf { throw error }
      }
    }
    return []
  }

  static func earningsTable(_ bytes: Data, region: String) throws -> [QuoteRow] {
    let doc = try XMLDocument(
      data: bytes, options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever])
    guard let table = try doc.nodes(forXPath: "(//table)[1]").first else {
      // yfinance returns None when there is no earnings table for the instrument.
      return []
    }
    let headings = try table.nodes(forXPath: ".//tr[1]/th").map {
      $0.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    guard let index = headings.firstIndex(of: "Earnings Date") else {
      throw EngineFailure("Yahoo 财报表字段变更")
    }
    let formatter = MarketDay.formatter("MMMM d, yyyy 'at' h a")
    let ny = TimeZone(identifier: "America/New_York")!
    let marketClock = MarketDay.formatter("HHmm", zone: ny)
    var rows = [QuoteRow]()
    for tr in try table.nodes(forXPath: ".//tr[td]") {
      let cols = try tr.nodes(forXPath: "./td")
      guard cols.indices.contains(index), let text = cols[index].stringValue else { continue }
      let parts = text.split(whereSeparator: { $0.isWhitespace })
      guard let suffix = parts.last, parts.count > 1 else { continue }
      let zone =
        ["EDT", "EST"].contains(suffix)
        ? ny : TimeZone(identifier: String(suffix)) ?? TimeZone(abbreviation: String(suffix))
      guard let zone else { throw EngineFailure("Yahoo 财报时区无法识别") }
      formatter.timeZone = zone
      guard let instant = formatter.date(from: parts.dropLast().joined(separator: " ")) else {
        throw EngineFailure("Yahoo 财报时间格式变更")
      }
      let day = MarketDay.formatter("yyyy-MM-dd", zone: zone).string(from: instant)
      let hhmm = Int(marketClock.string(from: instant)) ?? 0
      let localHour = MarketDay.formatter("HH", zone: zone).string(from: instant)
      let timing =
        region != "US" || localHour == "00"
        ? "unknown" : hhmm < 930 ? "bmo" : hhmm >= 1600 ? "amc" : "unknown"
      rows.append(["period": "公告 " + day, "announce_date": day, "timing": timing])
    }
    return rows
  }
}

actor YahooCredentials {
  private var saved: String?
  func clear() { saved = nil }

  func crumb(_ http: MarketRequest, csrf: Bool) async throws -> String? {
    if let saved { return saved }
    if csrf {
      let pair: (String, String)? = try await http.read(
        "cookie_csrf", "https://guce.yahoo.com/consent", fields: 0
      ) { data in
        let doc = try XMLDocument(
          data: data, options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever])
        func value(_ key: String) throws -> String? {
          try doc.nodes(forXPath: "//input[@name='\(key)']/@value").first?.stringValue
        }
        if let session = try value("sessionId"), let token = try value("csrfToken") {
          return ((session, token), 0)
        }
        return (nil, 0)
      }
      guard let (session, token) = pair else { return nil }
      var form = URLComponents()
      form.queryItems = [
        ("agree", "agree"), ("agree", "agree"), ("consentUUID", "default"), ("sessionId", session),
        ("csrfToken", token), ("originalDoneUrl", "https://finance.yahoo.com/"),
        ("namespace", "yahoo"),
      ].map(URLQueryItem.init)
      let _: Void = try await http.read(
        "collectConsent", "https://consent.yahoo.com/v2/collectConsent",
        params: ["sessionId": session], fields: 0, method: "POST",
        body: Data((form.percentEncodedQuery ?? "").utf8),
        headers: ["Content-Type": "application/x-www-form-urlencoded"]
      ) { _ in ((), 0) }
      let _: Void = try await http.read(
        "copyConsent", "https://guce.yahoo.com/copyConsent", params: ["sessionId": session],
        fields: 0
      ) { _ in ((), 0) }
    } else {
      // fc.yahoo.com sets its session cookie even on HTTP 404.
      let _: Void? = try? await http.read(
        "cookie_basic", "https://fc.yahoo.com", fields: 0, accepted: [404]
      ) { _ in ((), 0) }
    }
    let host = csrf ? "query2" : "query1"
    let value: String? = try await http.read(
      "getcrumb", "https://" + host + ".finance.yahoo.com/v1/test/getcrumb", fields: 0
    ) { data in
      let s = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
      if s.contains("Too Many Requests") { throw HTTPStatusError(status: 429) }
      return (s.isEmpty || s.contains("<") ? nil : s, 0)
    }
    saved = value
    return value
  }
}
