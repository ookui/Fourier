import Foundation

/// Wind SDK exposes one authenticated session. Serialize calls on a dedicated queue so
/// a stalled login never occupies the main actor or a Swift cooperative executor thread.
final class NativeWindSession: @unchecked Sendable {
  private let queue = DispatchQueue(label: "Fourier.WindSDK")
  private let channel: WindProcessChannel
  private let calendar: TradingCalendar
  private var authenticated = false
  private var retryAfter = DispatchTime(uptimeNanoseconds: 0)

  init(executable: URL, resources: URL, config: StoreRow) throws {
    channel = WindProcessChannel(executable: executable)
    calendar = try TradingCalendar(resources: resources, config: config)
  }

  func close() { channel.close() }

  func fetch(store: NativeStore, id: String, action: String, start: String, end: String)
    async throws -> Any
  {
    try await withCheckedThrowingContinuation { continuation in
      queue.async {
        do {
          let value = try self.perform(store, id, action, start, end)
          continuation.resume(returning: value)
        } catch {
          continuation.resume(throwing: error)
        }
      }
    }
  }

  private func perform(
    _ store: NativeStore, _ id: String, _ action: String, _ start: String, _ end: String
  ) throws -> Any {
    let cfg = store.config
    guard let settings = cfg["sync"] as? StoreRow,
      let loginSeconds = settings["wind_login_seconds"] as? Int,
      let timeout = settings["wind_timeout"] as? Int,
      let refresh = settings["refresh_minutes"] as? Int
    else { throw EngineFailure("缺少 Wind 超时配置") }
    let probe = action == "probe"
    if !probe && DispatchTime.now() < retryAfter { throw EngineFailure("本机 Wind 尚未认证，可在设置中重新连接") }
    let deadline = DispatchTime.now() + .seconds(timeout + (probe ? loginSeconds : 0))
    if !channel.isRunning { authenticated = false }
    if authenticated {
      authenticated =
        try channel.call("isconnected", [:], until: deadline)["connected"] as? Bool == true
    }
    if !authenticated {
      do {
        let response = try channel.call(
          "start", ["timeout": (probe ? loginSeconds : 5) * 1000, "present": probe], until: deadline
        )
        guard let rc = response["errorCode"] as? Int, rc == 0 else {
          throw EngineFailure("Wind 登录失败（错误码 \(response["errorCode"] ?? "未知")）")
        }
        authenticated = true
      } catch {
        retryAfter = .now() + .seconds(refresh * 60)
        channel.reset()
        try store.usage("windpy", id, "start", 0, false, error.localizedDescription)
        throw error
      }
      try store.usage("windpy", id, "start", 0, true, "0")
      retryAfter = .now()
    }
    let symbol = try store.catalog.resolve(id)
    guard let windCode = symbol["wind"] as? String, let market = symbol["market"] as? String,
      let ticker = symbol["code"] as? String
    else { throw EngineFailure("无效的 Wind 代码") }
    let storedCode = try store.inst(id)["wind_code"] as? String
    let codes =
      storedCode.map { [$0] }
      ?? (market == "US" ? [".O", ".N", ".A"].map { ticker + $0 } : [windCode])

    func query(_ op: String, _ code: String, _ fields: String, _ options: String = "") throws
      -> WindReply
    {
      // Before the index launched, Wind's back-calculated levels have no trading volume.
      let historyStart = op == "wsd" && code == "CI005834.WI" ? max(start, "2019-12-02") : start
      if op == "wsd", historyStart > end { throw EngineFailure("此区间无完整日线") }
      let args: StoreRow = [
        "code": code, "fields": fields, "options": options, "start": historyStart, "end": end,
      ]
      let requested = fields.components(separatedBy: ",")
      let reply: WindReply
      do {
        let raw = try channel.call(op, args, until: deadline)
        let initial = try WindReply(raw: raw, requested: requested)
        // A rectangular result reveals its axes. In a square WSD result use one
        // individually fetched series to distinguish dates from fields.
        if op == "wsd", initial.code == 0, initial.fields.count > 1,
          initial.matrix.count == initial.fields.count,
          initial.matrix.allSatisfy({ $0.count == initial.fields.count }),
          let axis = initial.fields.indices.first(where: { j in
            initial.matrix.indices.contains { i in initial.matrix[i][j] != initial.matrix[j][i] }
          })
        {
          let field = initial.fields[axis]
          let single = try query(op, code, field, options)
          guard single.code == 0, single.days == initial.days,
            single.rows.count == initial.rows.count
          else { throw EngineFailure("Wind WSD 无法核对日期与字段的排列") }
          let actual = single.matrix.flatMap { $0 }
          if actual == initial.matrix.map({ $0[axis] }) { reply = initial }
          else if actual == initial.matrix[axis] {
            reply = try WindReply(raw: raw, requested: requested, columnsFirst: true)
          } else { throw EngineFailure("Wind WSD 单字段复核与历史矩阵不一致") }
        } else { reply = initial }
        if op == "wsd", reply.code == 0, !reply.rows.isEmpty, reply.days.count != reply.rows.count {
          throw EngineFailure("Wind WSD 交易日与数据行数不一致")
        }
      } catch {
        try store.usage("windpy", id, op, 0, false, error.localizedDescription, requested.count)
        throw error
      }
      let ok = reply.code == 0 && reply.validRows > 0
      let message = reply.code == 0 && !ok ? "错误码 0，字段全部为空" : String(reply.code)
      try store.usage("windpy", id, op, reply.validRows, ok, message, requested.count)
      return reply
    }
    func quote(_ code: String) throws -> StoreRow {
      let reply = try query("wsq", code, "rt_date,rt_time,rt_last,rt_pre_close")
      let first = reply.rows.first ?? [:]
      guard reply.code == 0, let price = first["rt_last"] as? Double, price > 0 else {
        throw EngineFailure("Wind WSQ 未返回 \(code) 的有效报价（错误码 \(reply.code)）")
      }
      return [
        "price": price, "previous": first["rt_pre_close"] ?? NSNull(),
        "time": WindReply.timestamp(first), "code": code,
      ]
    }
    if probe {
      let reply = try query("wsd", windCode, "close", "Days=Trading")
      if reply.code == 0, reply.days.last == end, let price = reply.rows.last?["close"] as? Double,
        price > 0
      {
        return [
          "close": price, "message": "Wind 已登录。WSD 返回 \(end) 沪深 300 收盘 \(Studies.fmt(price))。",
        ] as StoreRow
      }
      let reason = reply.code != 0 ? "WSD 错误码 \(reply.code)" : "WSD 未返回 \(end) 的有效收盘价（错误码 0）"
      do {
        let live = try quote(windCode)
        return [
          "close": NSNull(), "quote": live,
          "message":
            "Wind 已登录。WSQ 沪深 300 报价 \(Studies.fmt(live["price"] as? Double))（\(live["time"] ?? "")）。\(reason)。",
        ] as StoreRow
      } catch {
        return ["close": NSNull(), "message": "Wind 已登录。\(reason)。\(error.localizedDescription)。"]
          as StoreRow
      }
    }
    for code in codes {
      do {
        switch action {
        case "quote": return try quote(code)
        case "live":
          let reply = try query(
            "wsq", code, "rt_date,rt_time,rt_open,rt_high,rt_low,rt_last,rt_vol,rt_amt")
          guard reply.code == 0, let row = reply.rows.first, let price = row["rt_last"] as? Double,
            price > 0, let date = WindReply.date(row["rt_date"])
          else {
            throw EngineFailure("Wind WSQ 未返回 \(code) 的当日行情（错误码 \(reply.code)）")
          }
          let stamp = WindReply.timestamp(row, midnight: true)
          return [
            [
              "date": date, "open": row["rt_open"] ?? NSNull(), "high": row["rt_high"] ?? NSNull(),
              "low": row["rt_low"] ?? NSNull(), "close": price, "volume": row["rt_vol"] ?? NSNull(),
              "amount": row["rt_amt"] ?? NSNull(), "time": String(stamp.prefix(16)),
            ] as StoreRow
          ]
        case "history":
          let fixed = market == "IDX" || market == "FUT"
          let fields = "open,high,low,close,volume,amt" + (fixed ? "" : ",adjfactor")
          let reply = try query("wsd", code, fields, "PriceAdj=U;Days=Trading")
          guard reply.code == 0 else { throw EngineFailure("Wind WSD \(reply.code)") }
          guard reply.rows.contains(where: { $0["close"] is Double }) else {
            throw EngineFailure("Wind WSD 的历史收盘价全部为空（\(code)，错误码 0）")
          }
          let rows = zip(reply.days, reply.rows).map { day, values -> StoreRow in
            var row = values
            row["date"] = day
            row["amount"] = values["amt"]
            row["factor"] = fixed ? 1.0 : values["adjfactor"]
            return row
          }
          let days = try calendar.sessions(id, after: MarketDay.offset(start, by: -1), through: end)
          let valid = try QuoteRows.normalized(
            rows, sessions: Set(days),
            tolerance: settings["quote_rounding_relative"] as? Double ?? 0,
            settlement: market == "FUT")
          return ["rows": valid, "profile": ["wind_code": code]] as StoreRow
        case "factors":
          let reply = try query("wsd", code, "adjfactor", "Days=Trading")
          guard reply.code == 0 else { throw EngineFailure("Wind 因子错误 \(reply.code)") }
          return zip(reply.days, reply.rows).compactMap { day, row -> StoreRow? in
            guard let f = row["adjfactor"] as? Double, f > 0 else { return nil }
            return ["date": day, "factor": f]
          }
        case "profile":
          let reply = try query("wss", code, "sec_name,ipo_date,trade_currency")
          guard reply.code == 0 else { throw EngineFailure("Wind WSS \(reply.code)") }
          guard let row = reply.rows.first else { throw EngineFailure("Wind WSS 字段全部为空") }
          return [
            "name": row["sec_name"] ?? NSNull(),
            "list_date": WindReply.date(row["ipo_date"]) as Any? ?? NSNull(),
            "currency": row["trade_currency"] ?? NSNull(), "wind_code": code,
          ] as StoreRow
        case "earnings":
          var events: [StoreRow] = []
          for period in try WindReply.quarters(ending: end) {
            let reply = try query(
              "wss", code, "stm_issuingdate",
              "rptDate=" + period.replacingOccurrences(of: "-", with: ""))
            guard reply.code == 0 else { throw EngineFailure("Wind 财报日期 \(reply.code)") }
            if let day = WindReply.date(reply.rows.first?["stm_issuingdate"]), day > "1900-01-01" {
              events.append(["period": period, "announce_date": day, "timing": "unknown"])
            }
          }
          return events
        default: throw EngineFailure("未知 Wind 操作")
        }
      } catch {
        if code == codes.last || !channel.isRunning || DispatchTime.now() >= deadline {
          throw error
        }
      }
    }
    throw EngineFailure("无可用的 Wind 代码")
  }
}
