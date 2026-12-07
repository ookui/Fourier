import Foundation
import JavaScriptCore

struct SinaMarketData {
  let http: MarketRequest
  let resources: URL
  let symbol: [String: Any]
  var market: String { symbol["market"] as? String ?? "" }
  var region: String { symbol["region"] as? String ?? "" }
  var code: String { symbol["akshare"] as? String ?? "" }
  var mainland: String { String((symbol["code"] as? String ?? "").suffix(2)).lowercased() + code }

  func prices() async throws -> [QuoteRow] {
    guard !code.isEmpty else { throw EngineFailure("新浪未提供此指数的日线") }
    let endpoint: String
    let url: String
    var params = [String: String]()
    switch (market, region) {
    case ("IDX", "US"):
      endpoint = "index_us_daily_sina"
      url = "https://finance.sina.com.cn/staticdata/us/" + code
    case ("IDX", "HK"):
      endpoint = "index_hk_daily_sina"
      url = "https://finance.sina.com.cn/stock/hkstock/" + code + "/klc2_kl.js"
      params = ["d": "2023_5_01"]
    case ("IDX", "CN"):
      endpoint = "index_zh_daily_sina"
      url = "https://finance.sina.com.cn/realstock/company/" + code + "/hisdata/klc_kl.js"
      params = ["d": "2020_2_4"]
    case ("HK", _):
      endpoint = "stock_hk_hist_sina"
      url = "https://finance.sina.com.cn/stock/hkstock/" + code + "/klc2_kl.js"
    case ("CN", _):
      endpoint = "stock_zh_a_hist_sina"
      url = "https://finance.sina.com.cn/realstock/company/" + mainland + "/hisdata_klc2/klc_kl.js"
    default: throw EngineFailure("AkShare 未配置此市场")
    }
    let script = resources.appendingPathComponent("market-data").appendingPathComponent(
      region == "US" ? "zh_js_decode.js" : "hk_js_decode.js")
    var rows: [QuoteRow] = try await http.read(endpoint, url, params: params, fields: 7) { data in
      let text = String(decoding: data, as: UTF8.self)
      guard let first = text.firstIndex(of: "\""),
        let end = text[text.index(after: first)...].firstIndex(of: "\""),
        let ctx = JSContext()
      else { throw EngineFailure("新浪日线编码格式变更") }
      let source = try String(contentsOf: script, encoding: .utf8)
      ctx.evaluateScript(source)
      // The only executed text is the shipped decoder. Treat the provider's payload as a string argument.
      let decoded = ctx.objectForKeyedSubscript("d")?.call(withArguments: [
        String(text[text.index(after: first)..<end])
      ])
      guard let decoded, ctx.exception == nil,
        let json = ctx.objectForKeyedSubscript("JSON")?.invokeMethod(
          "stringify", withArguments: [decoded])?.toString(),
        var rows = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [QuoteRow],
        !rows.isEmpty
      else { throw EngineFailure("新浪日线解码失败") }
      for j in rows.indices { rows[j]["date"] = MarketDay.date(rows[j]["date"]) }
      if market == "CN" || market == "HK" {
        var seen = Set<String>()
        rows = rows.filter { ($0["date"] as? String).map { seen.insert($0).inserted } ?? false }
      }
      return (rows, rows.count)
    }
    if market == "CN" {
      let shares: [String] = try await http.read(
        "StockService.getAmountBySymbol",
        "https://stock.finance.sina.com.cn/stock/api/jsonp.php/var%20KKE_ShareAmount_" + mainland
          + "=/StockService.getAmountBySymbol",
        params: ["_": "20", "symbol": mainland], fields: 2
      ) { data in
        let response = String(decoding: data, as: UTF8.self)
        guard let lo = response.firstIndex(of: "["), let hi = response.lastIndex(of: "]") else {
          return ([], 0)
        }
        let json = try Self.literalJSON(String(response[lo...hi]))
        guard let records = json as? [QuoteRow] else { throw EngineFailure("新浪股本字段变更") }
        let days = records.compactMap {
          QuoteRows.number($0["amount"]) == nil ? nil : MarketDay.date($0["date"])
        }
        return (days, records.count)
      }
      // AKShare drops dates preceding the first known share count, except for a null delisted response.
      if let first = shares.min() { rows = rows.filter { ($0["date"] as? String ?? "") >= first } }
      rows = rows.filter { r in
        ["open", "high", "low", "close", "volume", "amount"].allSatisfy {
          QuoteRows.number(r[$0]) != nil
        }
      }
      for j in rows.indices {
        for k in ["open", "high", "low", "close"] {
          if let n = QuoteRows.number(rows[j][k]) {
            rows[j][k] = (n * 100).rounded(.toNearestOrEven) / 100
          }
        }
      }
    }
    return rows
  }

  static func literalJSON(_ literal: String) throws -> Any {
    // Some Sina JSONP records have single-quoted keys or unquoted identifiers.
    // Parse only these two non-JSON forms and never evaluate the response as JavaScript.
    let fixed = literal.replacingOccurrences(of: "'", with: "\"")
      .replacingOccurrences(
        of: #"([{,]\s*)([A-Za-z_][A-Za-z_0-9]*)(\s*:)"#, with: "$1\"$2\"$3",
        options: .regularExpression)
    return try JSONSerialization.jsonObject(with: Data(fixed.utf8))
  }

  func factorChanges() async throws -> [(String, Double)] {
    let hk = region == "HK"
    let url =
      "https://finance.sina.com.cn/"
      + (hk ? "stock/hkstock/" + code + "/qfq.js" : "realstock/company/" + mainland + "/hfq.js")
    return try await http.read(
      hk ? "stock_hk_hist_sina:qfq-factor" : "stock_zh_a_hist_sina:hfq-factor", url, fields: 2
    ) { data in
      let text = String(decoding: data, as: UTF8.self)
      guard let lo = text.firstIndex(of: "{"), let hi = text.lastIndex(of: "}"),
        let object = try Self.literalJSON(String(text[lo...hi])) as? QuoteRow,
        let rows = object["data"] as? [QuoteRow]
      else { throw EngineFailure("新浪因子字段变更") }
      var changes = [String: Double]()
      for row in rows {
        guard let day = MarketDay.date(row["d"] ?? row["date"]),
          let n = QuoteRows.number(row["f"] ?? row["factor"]),
          n.isFinite, n > 0
        else { throw EngineFailure("行情或复权因子缺失") }
        changes[day] = n
      }
      guard !changes.isEmpty else { throw EngineFailure("新浪复权因子缺失") }
      return (changes.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }, changes.count)
    }
  }
  func factors(days: [String]) async throws -> [QuoteRow] {
    let changes = try await factorChanges()
    var j = 0
    var value: Double?
    return days.sorted().compactMap { day in
      while j < changes.count && changes[j].0 <= day {
        value = changes[j].1
        j += 1
      }
      return value.map { ["date": day, "factor": $0] }
    }
  }

  func earnings(start: String, end: String) async throws -> [QuoteRow] {
    guard market == "CN" else { throw EngineFailure("该来源缺少可用的财报公告日接口") }
    return try await http.read(
      "stock_financial_report_sina",
      "https://quotes.sina.cn/cn/api/openapi.php/CompanyFinanceService.getFinanceReport2022",
      params: ["paperCode": mainland, "source": "lrb", "type": "0", "page": "1", "num": "1000"],
      fields: 3
    ) { data in
      let object = try JSONSerialization.jsonObject(with: data) as? QuoteRow
      guard let result = (object?["result"] as? QuoteRow)?["data"] as? QuoteRow,
        let dates = result["report_date"] as? [QuoteRow],
        let reports = result["report_list"] as? [String: QuoteRow]
      else { throw EngineFailure("新浪财报字段变更") }
      let events: [QuoteRow] = dates.compactMap {
        guard let key = $0["date_value"].map({ String(describing: $0) }),
          let p = MarketDay.date(key),
          let day = MarketDay.date(reports[key]?["publish_date"]), day >= start, day <= end
        else { return nil }
        return ["period": p, "announce_date": day, "timing": "unknown"]
      }
      return (events, dates.count)
    }
  }

  func profile() async throws -> QuoteRow {
    if market == "HK" {
      let params = [
        "reportName": "RPT_HKF10_INFO_SECURITYINFO",
        "columns":
          "SECUCODE,SECURITY_CODE,SECURITY_NAME_ABBR,SECURITY_TYPE,LISTING_DATE,ISIN_CODE,BOARD,TRADE_UNIT,TRADE_MARKET,GANGGUTONGBIAODISHEN,GANGGUTONGBIAODIHU,PAR_VALUE,ISSUE_PRICE,ISSUE_NUM,YEAR_SETTLE_DAY",
        "quoteColumns": "", "filter": "(SECUCODE=\"" + code + ".HK\")", "pageNumber": "1",
        "pageSize": "200", "sortTypes": "", "sortColumns": "", "source": "F10", "client": "PC",
        "v": "04748497219912483",
      ]
      return try await http.read(
        "stock_hk_security_profile_em",
        "https://datacenter.eastmoney.com/securities/api/data/v1/get", params: params, fields: 2
      ) { bytes in
        let obj = try JSONSerialization.jsonObject(with: bytes) as? QuoteRow
        guard let result = obj?["result"] as? QuoteRow,
          let row = (result["data"] as? [QuoteRow])?.first,
          let name = row["SECURITY_NAME_ABBR"] as? String,
          let date = MarketDay.date(row["LISTING_DATE"])
        else { throw EngineFailure("东方财富证券资料字段缺失") }
        return (["name": name, "list_date": date], 1)
      }
    }
    if market == "CN" {
      return try await http.read(
        "stock_individual_info_em", "https://push2.eastmoney.com/api/qt/stock/get",
        params: [
          "fltt": "2", "invt": "2",
          "fields":
            "f120,f121,f122,f174,f175,f59,f163,f43,f57,f58,f169,f170,f46,f44,f51,f168,f47,f164,f116,f60,f45,f52,f50,f48,f167,f117,f71,f161,f49,f530,f135,f136,f137,f138,f139,f141,f142,f144,f145,f147,f148,f140,f143,f146,f149,f55,f62,f162,f92,f173,f104,f105,f84,f85,f183,f184,f185,f186,f187,f188,f189,f190,f191,f192,f107,f111,f86,f177,f78,f110,f262,f263,f264,f267,f268,f255,f256,f257,f258,f127,f199,f128,f198,f259,f260,f261,f171,f277,f278,f279,f288,f152,f250,f251,f252,f253,f254,f269,f270,f271,f272,f273,f274,f275,f276,f265,f266,f289,f290,f286,f285,f292,f293,f294,f295,f43",
          "secid": (code.hasPrefix("6") ? "1." : "0.") + code,
        ], fields: 2
      ) { bytes in
        let obj = try JSONSerialization.jsonObject(with: bytes) as? QuoteRow
        guard let row = obj?["data"] as? QuoteRow, let name = row["f58"] as? String else {
          throw EngineFailure("东方财富证券资料字段缺失")
        }
        return (["name": name, "list_date": MarketDay.date(row["f189"]) as Any? ?? NSNull()], 1)
      }
    }
    return [:]
  }
}
