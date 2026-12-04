import Foundation

extension NativeSync {
  private enum Sample {
    case prices, factors, profile, earnings, yahooHistory, tickerHistory, yahooEarnings
  }

  nonisolated static func healthResults(_ store: NativeStore) throws -> [QuoteRow] {
    try store.rows(
      """
      SELECT source, instrument_id, endpoint, fields, rows, ok, message, ts FROM source_usage
      WHERE rowid IN (SELECT MAX(rowid) FROM source_usage WHERE endpoint LIKE 'health:%'
                       GROUP BY source,instrument_id,endpoint) ORDER BY source,endpoint,instrument_id
      """)
  }

  func healthCheck() async {
    guard !store.readonly, !store.training, !checkingHealth else { return }
    checkingHealth = true
    defer { checkingHealth = false }
    let today = MarketDay.formatter("yyyy-MM-dd", zone: .current).string(from: now())
    let checks: [(String, String, String, Sample, Int)] = [
      ("akshare", "IDX:SPX", "index_us_daily_sina", .prices, 6),
      ("akshare", "IDX:HSI", "index_hk_daily_sina", .prices, 6),
      ("akshare", "IDX:CSI300", "index_zh_daily_sina", .prices, 6),
      ("akshare", "HK:0700", "stock_hk_hist_sina", .prices, 6),
      ("akshare", "HK:0700", "stock_hk_hist_sina:qfq-factor", .factors, 2),
      ("akshare", "CN:600519.SH", "stock_zh_a_hist_sina", .prices, 6),
      ("akshare", "CN:600519.SH", "stock_zh_a_hist_sina:hfq-factor", .factors, 2),
      ("akshare", "CN:600519.SH", "stock_financial_report_sina", .earnings, 3),
      ("akshare", "CN:600519.SH", "stock_individual_info_em", .profile, 2),
      ("akshare", "HK:0700", "stock_hk_security_profile_em", .profile, 2),
      ("yfinance", "US:NVDA", "yahoo_chart", .yahooHistory, 7),
      ("yfinance", "US:NVDA", "Ticker.history", .tickerHistory, 7),
      ("yfinance", "US:NVDA", "get_earnings_dates", .yahooEarnings, 3),
    ]
    for (src, id, name, kind, fields) in checks {
      if Task.isCancelled { return }
      let endpoint = "health:" + name
      do {
        let seen = try store.one(
          """
          SELECT 1 FROM source_usage WHERE endpoint=? AND instrument_id=?
          AND date(ts,'localtime')=? LIMIT 1
          """, [endpoint, id, today])
        if !seen.isEmpty { continue }
        let end = try calendar.latest(id, now: now())
        let window = try calendar.sessions(id, after: MarketDay.offset(end, by: -40), through: end)
          .suffix(10)
        guard let start = window.first else { throw EngineFailure("无可核验的交易日") }
        let rowCount: Int
        let message: String
        switch kind {
        case .prices, .yahooHistory, .tickerHistory:
          var rows: [QuoteRow]
          switch kind {
          case .prices:
            rows = try await adapters.sina(id).prices()
            for j in rows.indices { rows[j]["factor"] = 1.0 }
          case .tickerHistory:
            rows = try await adapters.yahoo(id).chart(
              start: start, end: end, historyFallback: true, forceTicker: true
            ).rows
          default:
            rows = try await adapters.yahoo(id).chart(
              start: start, end: end, historyFallback: false
            ).rows
          }
          rows = try QuoteRows.normalized(
            rows, sessions: Set(window),
            tolerance: QuoteRows.number(options["quote_rounding_relative"]) ?? 0, settlement: false)
          guard rows.count == window.count else {
            throw EngineFailure("最近 \(window.count) 个交易日仅返回 \(rows.count) 行行情")
          }
          let overlap = try comparePrices(rows, id: id)
          rowCount = rows.count
          message = "\(rowCount) 个交易日，库内重叠 \(overlap) 日"
        case .factors:
          let rows = try await adapters.sina(id).factors(days: Array(window))
          guard rows.count == window.count else { throw EngineFailure("最近交易日缺少复权因子") }
          let existing = try store.rows(
            """
            SELECT f.date,f.factor FROM adj_factors f JOIN instruments i ON i.id=f.instrument_id AND i.gen=f.gen
            WHERE i.id=? AND f.source=? AND f.date BETWEEN ? AND ?
            """, [id, src, start, end])
          let byDay = Dictionary(
            uniqueKeysWithValues: existing.map {
              ($0["date"] as! String, $0["factor"] as? Double ?? 0)
            })
          let tolerance = QuoteRows.number(options["factor_tolerance"]) ?? 0
          for r in rows {
            if let day = r["date"] as? String, let value = r["factor"] as? Double,
              let old = byDay[day],
              old <= 0 || abs(value / old - 1) > tolerance
            {
              throw EngineFailure(day + " 复权因子与库内同源数据有差异")
            }
          }
          rowCount = rows.count
          message = "最近交易日因子齐全，库内同源重叠 \(byDay.count) 日"
        case .profile:
          let p = try await adapters.sina(id).profile()
          guard let name = p["name"] as? String, !name.isEmpty, let day = p["list_date"] as? String
          else { throw EngineFailure("证券名称或上市日期缺失") }
          rowCount = 1
          message = name + "，上市日期 " + day
        case .earnings, .yahooEarnings:
          // Reports are quarterly. A successful response can contain no announcements in the ten-session window.
          let rows =
            kind == .earnings
            ? try await adapters.sina(id).earnings(start: MarketDay.offset(end, by: -365), end: end)
            : try await adapters.yahoo(id).earnings()
          guard !rows.isEmpty else { throw EngineFailure("样本公司财报日期为空") }
          guard
            rows.allSatisfy({ MarketDay.date($0["announce_date"]) != nil && $0["period"] is String }
            )
          else { throw EngineFailure("财报字段缺失") }
          rowCount = rows.count
          message = "已检验 \(rowCount) 条财报日期"
        }
        try store.usage(src, id, endpoint, rowCount, true, message, fields)
      } catch {
        if Task.isCancelled { return }
        try? store.usage(src, id, endpoint, 0, false, error.localizedDescription, fields)
      }
    }
  }

  private func comparePrices(_ incoming: [QuoteRow], id: String) throws -> Int {
    guard let start = incoming.first?["date"], let end = incoming.last?["date"] else { return 0 }
    let saved = try store.rows(
      """
      SELECT b.* FROM bars_daily b JOIN instruments i ON i.id=b.instrument_id AND i.gen=b.gen
      WHERE i.id=? AND b.date BETWEEN ? AND ?
      """, [id, start, end])
    let byDay = Dictionary(uniqueKeysWithValues: saved.map { ($0["date"] as! String, $0) })
    let price = QuoteRows.number(options["price_revision"]) ?? 0
    let volume = QuoteRows.number(options["volume_revision"]) ?? 0
    var count = 0
    for row in incoming {
      guard let day = row["date"] as? String, let old = byDay[day] else { continue }
      count += 1
      for key in ["open", "high", "low", "close", "volume"] {
        guard let n = QuoteRows.number(row[key]), let v = QuoteRows.number(old[key]) else {
          throw EngineFailure(day + " 缺少 " + key)
        }
        if abs(n - v) > (key == "volume" ? volume : price) * abs(v) {
          throw EngineFailure(day + " " + key + " 与库内数据有差异")
        }
      }
    }
    return count
  }
}
