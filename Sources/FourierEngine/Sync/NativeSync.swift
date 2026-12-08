import Foundation

actor NativeSync {
  typealias Fetch = (String, String, String, String, String) async throws -> Any
  let store: NativeStore
  let calendar: TradingCalendar
  let adapters: MarketAdapters
  let fetch: Fetch
  let now: () -> Date
  private var active = Set<String>()
  private var waiting = [String: [CheckedContinuation<Void, Never>]]()
  var checkingHealth = false

  init(
    store: NativeStore, calendar: TradingCalendar, resources: URL, wind: NativeWindSession,
    now: @escaping () -> Date = Date.init, fetch: Fetch? = nil
  ) {
    self.store = store
    self.calendar = calendar
    self.now = now
    let adapters = MarketAdapters(
      store: store, calendar: calendar, resources: resources, wind: wind)
    self.adapters = adapters
    self.fetch = fetch ?? adapters.fetch
  }

  private func acquire(_ id: String) async {
    if active.insert(id).inserted { return }
    await withCheckedContinuation { waiting[id, default: []].append($0) }
  }
  private func release(_ id: String) {
    if var queue = waiting[id], !queue.isEmpty {
      let next = queue.removeFirst()
      waiting[id] = queue.isEmpty ? nil : queue
      next.resume()
    } else {
      active.remove(id)
    }
  }

  var options: QuoteRow { store.config["sync"] as? QuoteRow ?? [:] }
  var sources: QuoteRow { store.config["sources"] as? QuoteRow ?? [:] }
  var windEnabled: Bool { (sources["wind"] as? QuoteRow)?["mode"] as? String != "off" }
  private func supported(_ sources: [String], for id: String) -> [String] {
    guard id.hasPrefix("IDX:"), let fields = store.catalog.indices[String(id.dropFirst(4))] else {
      return sources
    }
    return sources.filter { ($0 != "akshare" || !fields[2].isEmpty) && ($0 != "yfinance" || !fields[3].isEmpty) }
  }

  private func liveSources(_ id: String) -> [String] {
    supported(windEnabled ? ["windpy", "yfinance"] : ["yfinance"], for: id)
  }

  func sync(
    _ id: String, mode: String = "incremental", source: String? = nil, live: Bool = false,
    cutoff: String? = nil
  ) async throws -> String {
    try store.writeable()
    await acquire(id)
    defer { release(id) }
    try Task.checkCancellation()
    let end = try cutoff ?? calendar.latest(id, now: now())
    let message = try await history(id, mode: mode, requested: source, end: end)
    if live {
      let extra = try await currentBar(id)
      if !extra.isEmpty { return message + " · " + extra }
    }
    return message
  }

  private func fill(
    _ id: String, primary: String, end: String, note: String = "", lagging: String = "滞后"
  ) async throws -> String {
    let settled = try store.settled(id)
    let have = Set(try store.patched(id))
    let want = try calendar.sessions(id, after: settled, through: end).filter { !have.contains($0) }
    var errors = [String]()
    var rows = [QuoteRow]()
    var used = ""
    if let first = want.first {
      for src in liveSources(id) {
        do {
          let returned = try await fetch(src, id, "live", first, end) as? [QuoteRow] ?? []
          var byDay = [String: QuoteRow]()
          for row in returned.compactMap(QuoteRows.usable) {
            if let day = row["date"] as? String { byDay[day] = row }
          }
          for day in want {
            guard let row = byDay[day] else { break }
            rows.append(row)
          }
          if !rows.isEmpty {
            used = src
            break
          }
          errors.append(src + " · 无 " + first + " 行情")
        } catch {
          try Task.checkCancellation()
          errors.append(src + " · " + error.localizedDescription)
        }
      }
    }
    let filled = (Array(have) + rows.compactMap { $0["date"] as? String }).sorted()
    var message = (note.isEmpty ? "" : note + "；") + primary + " 截至 " + (settled ?? "—")
    if !filled.isEmpty {
      message +=
        "，" + filled.joined(separator: "、") + " 为补齐数据" + (used.isEmpty ? "" : "（" + used + "）")
    }
    if !errors.isEmpty && (rows.last?["date"] as? String ?? "") < end {
      message += "；补齐失败：" + errors.joined(separator: "；")
    }
    let done = max(filled.last ?? "", settled ?? "") >= end
    try store.patchBars(
      id, rows: rows, source: used, status: done ? "最新" : lagging, message: message)
    return message
  }

  private func currentBar(_ id: String) async throws -> String {
    guard let day = try calendar.trading(id, now: now()),
      day > (try store.state(id)["last_bar_date"] as? String ?? "")
    else { return "" }
    var errors = [String]()
    for src in liveSources(id) {
      do {
        let rows = try await fetch(src, id, "live", day, day) as? [QuoteRow] ?? []
        guard
          let r = rows.compactMap(QuoteRows.usable).first(where: { $0["date"] as? String == day })
        else { throw EngineFailure("无 " + day + " 盘中行情") }
        let stamp = r["time"] as? String ?? ""
        try store.transaction {
          _ = try store.inst(id)
          try store.execute(
            """
            INSERT INTO live_bars(instrument_id,date,open,high,low,close,volume,amount,source,quote_time)
            VALUES(?,?,?,?,?,?,?,?,?,?) ON CONFLICT(instrument_id) DO UPDATE SET
            date=excluded.date,open=excluded.open,high=excluded.high,low=excluded.low,close=excluded.close,
            volume=excluded.volume,amount=excluded.amount,source=excluded.source,quote_time=excluded.quote_time,fetched_at=CURRENT_TIMESTAMP
            """,
            [
              id, day, r["open"]!, r["high"]!, r["low"]!, r["close"]!, r["volume"]!,
              r["amount"] ?? NSNull(), src, stamp,
            ])
        }
        let time = String(stamp.dropFirst(11).prefix(5))
        let nf = NumberFormatter()
        nf.locale = Locale(identifier: "en_US_POSIX")
        nf.numberStyle = .decimal
        nf.minimumFractionDigits = 2
        nf.maximumFractionDigits = 2
        nf.usesGroupingSeparator = true
        let price = nf.string(from: NSNumber(value: r["close"] as! Double)) ?? ""
        return "盘中" + (time.isEmpty ? "" : " " + time) + " 现价 " + price + "（" + src + "）"
      } catch {
        try Task.checkCancellation()
        errors.append(src + " · " + error.localizedDescription)
      }
    }
    return errors.isEmpty ? "未启用此资产的盘中行情源" : "盘中报价失败：" + errors.joined(separator: "；")
  }

  private func history(_ id: String, mode: String, requested: String?, end: String) async throws
    -> String
  {
    let inst = try store.inst(id)
    let old = try store.state(id)
    let last = old["last_bar_date"] as? String
    let market = inst["market"] as? String ?? ""
    let primary = inst["primary_source"] as? String
    let patched = try store.patched(id)
    let settled = try store.settled(id)
    let (start, backfill) = try store.wanted(id)
    if mode == "incremental", requested == nil, let last, last >= end, patched.isEmpty, !backfill {
      return "已是最新"
    }
    let before = try store.frame(id)
    let fromSnapshot = primary == MarketAdapters.windSnapshot
    let legacy = primary == "bridge" || primary == "历史样本" || fromSnapshot
    let fullRequest = last == nil || mode == "full" || requested != nil || legacy || backfill
    let overlap = options["overlap_days"] as? Int ?? 5
    let begin =
      fullRequest ? start : min(before.suffix(overlap).first?.day ?? start, patched.first ?? end)
    let initialReason =
      requested != nil
      ? "数据源切换" : backfill && mode != "full" ? "补齐早期历史" : last != nil ? "强制全量" : "首次下载"
    let source = requested ?? (legacy ? nil : primary)
    let list = source.map { [$0] } ?? (sources[market] as? [String] ?? [])
    var candidates = (requested == nil ? supported(list, for: id) : list).compactMap {
      ($0 == "wind" || $0 == "windpy") ? (windEnabled ? "windpy" : nil) : $0
    }
    if requested == nil, id == "IDX:CI005834", last == nil || (fromSnapshot && backfill) {
      candidates.append(MarketAdapters.windSnapshot)
    }
    let byDay = Dictionary(uniqueKeysWithValues: before.map { ($0.day, $0) })
    let patchedDays = Set(patched)
    var failures = [String]()
    var selected: (String, String)?
    for src in candidates {
      do {
        var full = fullRequest
        var reason = initialReason
        let result = try await fetch(src, id, "history", begin, end) as? QuoteRow ?? [:]
        var rows = result["rows"] as? [QuoteRow] ?? []
        var profile = result["profile"] as? QuoteRow ?? [:]
        var factors: [QuoteRow]?
        guard let latest = rows.last?["date"] as? String, latest <= end else {
          throw EngineFailure("无可写入的已收盘行情")
        }
        if let settled, latest < settled { throw EngineFailure("来源返回的历史末日早于库内数据") }
        if fromSnapshot, full {
          let priorDays = Set(byDay.keys.filter { $0 >= start })
          let fetchedDays = Set(rows.compactMap { $0["date"] as? String })
          guard priorDays.isSubset(of: fetchedDays) else {
            throw EngineFailure("来源返回的日线未覆盖已有历史")
          }
        }
        if !full {
          let matched = rows.compactMap { r -> (QuoteRow, Candle)? in
            guard let day = r["date"] as? String, !patchedDays.contains(day),
              let candle = byDay[day]
            else { return nil }
            return (r, candle)
          }
          let priceThreshold = QuoteRows.number(options["price_revision"]) ?? 0
          let volumeThreshold = QuoteRows.number(options["volume_revision"]) ?? 0
          let factorThreshold = QuoteRows.number(options["factor_tolerance"]) ?? 0
          let revision =
            matched.isEmpty
            || matched.contains { row, bar in
              abs((QuoteRows.number(row["close"]) ?? 0) / bar.close - 1) > priceThreshold
                || abs((QuoteRows.number(row["volume"]) ?? 0) - bar.volume) > volumeThreshold
                  * bar.volume
            }
          if revision {
            let replaced = try await fetch(src, id, "history", start, end) as? QuoteRow ?? [:]
            rows = replaced["rows"] as? [QuoteRow] ?? []
            full = true
            reason = "重叠区修订"
          } else if matched.contains(where: {
            abs((QuoteRows.number($0.0["factor"]) ?? 0) / $0.1.factor - 1) > factorThreshold
          }) {
            factors = try await fetch(src, id, "factors", start, end) as? [QuoteRow]
            guard let factors,
              Set(byDay.keys).isSubset(of: Set(factors.compactMap { $0["date"] as? String }))
            else { throw EngineFailure("重取因子未覆盖已有行情") }
          }
        }
        guard let day = rows.last?["date"] as? String, day <= end, settled == nil || day >= settled!
        else { throw EngineFailure("全量数据未覆盖已有末日") }
        if last == nil, market != "IDX", market != "FUT",
          profile["name"] as? String == nil || profile["list_date"] as? String == nil
        {
          if let p = try? await fetch(src, id, "profile", start, end) as? QuoteRow {
            profile.merge(p.filter { !($0.value is NSNull) && ($0.value as? String) != "" }) {
              _, v in v
            }
          }
        }
        try Task.checkCancellation()
        try store.transaction {
          try store.commitBars(
            id, rows: rows, source: src, full: full, reason: reason, profile: profile,
            factors: factors)
          if full {
            try store.execute(
              "INSERT OR REPLACE INTO meta VALUES(?,?)", ["history_from:" + id, start])
          }
        }
        selected = (src, day)
        break
      } catch {
        try Task.checkCancellation()
        failures.append(src + " · " + error.localizedDescription)
      }
    }
    guard let (src, day) = selected else {
      let why = failures.isEmpty ? "未启用数据源" : failures.joined(separator: "；")
      if last != nil {
        return try await "离线数据 · "
          + fill(id, primary: primary ?? "主源", end: end, note: "主源失败：" + why, lagging: "离线")
      }
      try store.transaction {
        _ = try store.inst(id)
        try store.execute(
          "INSERT INTO sync_state(instrument_id,status,message) VALUES(?,?,?) ON CONFLICT(instrument_id) DO UPDATE SET status=excluded.status,message=excluded.message",
          [id, "失败", why])
      }
      return "更新失败 · " + why
    }
    if market != "IDX" && market != "FUT" {
      try await earnings(
        id, source: src, start: start, end: end, checked: old["last_earnings_at"] as? String)
    }
    if src == MarketAdapters.windSnapshot {
      let note = (failures.isEmpty ? "" : failures.joined(separator: "；") + "；") + "已载入 Wind 历史快照"
      return try await fill(id, primary: src, end: end, note: note)
    }
    return day < end ? try await fill(id, primary: src, end: end) : "已更新至 " + day
  }

  private func earnings(_ id: String, source: String, start: String, end: String, checked: String?)
    async throws
  {
    let today = MarketDay.formatter("yyyy-MM-dd", zone: .current).string(from: now())
    let event =
      try store.one(
        "SELECT max(announce_date) AS d FROM earnings_events WHERE instrument_id=? AND hidden=0 AND announce_date<=?",
        [id, end])["d"] as? String
    let age = options["earnings_age_days"] as? Int ?? 100
    let next = try event.map { try MarketDay.offset($0, by: age) }
    let missed = next.map { $0 <= today && (checked ?? "") < $0 } ?? false
    let refresh =
      try checked.map {
        try MarketDay.offset($0, by: options["earnings_days"] as? Int ?? 30) <= today
      } ?? true
    guard refresh || missed else { return }
    do {
      guard let events = try await fetch(source, id, "earnings", start, end) as? [QuoteRow] else {
        return
      }
      try store.transaction {
        _ = try store.inst(id)
        for r in events {
          guard let period = r["period"] as? String, let day = r["announce_date"] as? String,
            let timing = r["timing"] as? String
          else { throw EngineFailure("财报日期字段缺失") }
          try store.execute(
            """
            INSERT INTO earnings_events(instrument_id,period,announce_date,timing,source,is_manual,hidden)
            VALUES(?,?,?,?,?,0,0) ON CONFLICT(instrument_id,period) DO UPDATE SET
            announce_date=excluded.announce_date,timing=excluded.timing WHERE is_manual=0
            """, [id, period, day, timing, source])
        }
        try store.execute(
          "UPDATE sync_state SET last_earnings_at=? WHERE instrument_id=?", [today, id])
      }
    } catch { try Task.checkCancellation() }
  }
}
