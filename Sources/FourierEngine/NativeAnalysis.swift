import Foundation

/// Owns the serialized compute path. Each request shares a single evaluation across the
/// main method, its overlays, and the scenario cards, including when replaying an earlier date.
final class NativeAnalysis: @unchecked Sendable {
  private let store: NativeStore
  private let calendar: TradingCalendar
  private let resources: URL
  private let lock = NSLock()
  private var documents = [String: String]()

  private struct Evaluation {
    var methods: [String: StudyRow]
    var snapshot: StudyRow
  }

  private final class Request {
    let id: String
    let asOf: String?
    let instrument: StudyRow
    let version: String
    let store: NativeStore
    let config: StudyRow
    private var candles: [Candle]?
    var result: Evaluation?
    init(_ id: String, asOf: String?, store: NativeStore) throws {
      self.id = id
      self.asOf = asOf
      self.store = store
      (instrument, version, config) = try store.mutex.withLock {
        try (store.inst(id), store.version(id), store.config)
      }
    }
    func frame() throws -> [Candle] {
      if let candles { return candles }
      let series = try store.frame(id, asOf: asOf, includeLive: asOf == nil)
      candles = series
      return series
    }
  }

  init(store: NativeStore, calendar: TradingCalendar, resources: URL) {
    self.store = store
    self.calendar = calendar
    self.resources = resources
  }

  private func anchors(_ id: String) throws -> [StudyRow] {
    try store.rows(
      "SELECT * FROM custom_anchors WHERE instrument_id=? AND hidden=0 ORDER BY date", [id])
  }

  private func earnings(_ id: String, sorted: Bool = false) throws -> [StudyRow] {
    let sort = sorted ? " ORDER BY announce_date DESC" : ""
    return try store.rows(
      "SELECT * FROM earnings_events WHERE instrument_id=? AND hidden=0" + sort, [id])
  }

  private func compact(_ row: StudyRow) -> StudyRow {
    var card = row.filter {
      ["method", "title", "timeframe", "status", "headline", "as_of", "events"].contains($0.key)
    }
    card["metrics"] = Array(row.studyRows("metrics").prefix(3))
    return card
  }

  private func recentEvents(_ methods: [String: StudyRow], since: String) -> [StudyRow] {
    let rank = ["negative": 0, "caution": 1, "positive": 2, "neutral": 3]
    let events = Studies.order.filter { $0 != "summary" }.flatMap {
      methods[$0]?.studyRows("events") ?? []
    }
    return events.filter { $0.studyString("date") >= since }.sorted { a, b in
      let ra = rank[a.studyString("tone")] ?? 3
      let rb = rank[b.studyString("tone")] ?? 3
      return ra == rb ? a.studyString("date") > b.studyString("date") : ra < rb
    }
  }

  private func evaluate(_ req: Request, params: StudyRow = [:]) throws -> Evaluation {
    if params.isEmpty, let previous = req.result { return previous }
    let cfg = NativeConfig.merge(req.config, params)
    let benchmark = req.instrument.studyString("bench_id")
    let id = req.id
    let (raw, bench, events, custom, live) = try store.mutex.withLock {
      let raw = try req.frame()
      let bench =
        try id == benchmark
        ? raw : store.frame(benchmark, asOf: req.asOf, includeLive: req.asOf == nil)
      return try (
        raw, bench, earnings(id), anchors(id), req.asOf == nil ? store.provisional(id) : nil
      )
    }
    let day = raw.last?.day ?? ""
    let partial = try calendar.incompleteWeek(id, day: day)
    var by = try Studies.run(
      raw: raw, bench: bench, cfg: cfg, earnings: events, anchors: custom,
      listDate: req.instrument["list_date"] as? String, asOf: req.asOf, partial: partial)
    if ["IDX", "FUT"].contains(req.instrument.studyString("market")),
      (by["avwap"]?["status"] as? StudyRow)?.studyString("code") == "noearn"
    {
      let headline = "指数与期货没有财报，参照 52 周高低点、年初和自定义锚点。"
      by["avwap"]?["status"] = ["code": "noearn", "label": "无财报锚", "tone": "neutral"]
      by["avwap"]?["headline"] = headline
      let notes = by["summary"]?["notes"] as? [String] ?? []
      by["summary"]?["notes"] = notes.map { $0.hasPrefix("缺财报日期") ? "无财报锚 · " + headline : $0 }
    }
    let cacheable = req.asOf == nil && params.isEmpty
    for k in Studies.order { by[k]?["data_version"] = cacheable ? req.version : day }
    if cacheable, !store.readonly, live == nil, !day.isEmpty {
      for k in ["chan_d", "chan_w"] {
        var r = by[k]!
        r["events"] =
          try r.studyRows("events")
          + store.signalEvents(
            id, method: k, version: req.version, points: r.studyRows("points"), date: day)
        by[k] = r
      }
    }
    let window = (cfg["sync"] as? StudyRow)?.studyInt("event_days") ?? 1
    let recent = recentEvents(by, since: raw.isEmpty ? "" : raw[max(0, raw.count - window)].day)
    by["summary"]?["events"] = Array(recent.prefix(3))
    let denominator = raw.last?.factor ?? 1
    let spark = raw.suffix(32).map { $0.close * ($0.factor / denominator) }
    var snapshot: StudyRow = [
      "spark": spark, "cards": Studies.order.compactMap { by[$0].map(compact) },
      "playbook": by["summary"]?["playbook"] ?? NSNull(), "last": day, "events": recent,
      "partial": partial, "provisional": live as Any? ?? NSNull(),
      "close": raw.last.map { $0.close as Any } ?? NSNull(), "change": NSNull(),
    ]
    if spark.count > 1 {
      snapshot["change"] = (spark[spark.count - 1] / spark[spark.count - 2] - 1) * 100
    }
    if cacheable && !store.readonly {
      try store.saveCache(id, version: req.version, methods: by, snapshot: snapshot)
    }
    let evaluation = Evaluation(methods: by, snapshot: snapshot)
    if params.isEmpty { req.result = evaluation }
    return evaluation
  }

  private func value(_ request: Request, method: String? = nil, params: StudyRow = [:]) throws
    -> StudyRow
  {
    if let method, !Studies.order.contains(method) { throw EngineFailure("未知分析方法 " + method) }
    if params.isEmpty, request.asOf == nil, request.result == nil,
      let cached = try store.cached(request.id, version: request.version, method: method)
    {
      return cached
    }
    let evaluation = try evaluate(request, params: params)
    return method.flatMap { evaluation.methods[$0] } ?? evaluation.snapshot
  }

  func compute(_ id: String) throws -> StudyRow {
    try lock.withLock { try value(Request(id, asOf: nil, store: store)) }
  }

  func overview(_ id: String) throws -> StudyRow {
    try lock.withLock {
      let req = try Request(id, asOf: nil, store: store)
      var result = try value(req)
      let bench = req.instrument.studyString("bench_id")
      let env = try bench == id ? result : value(Request(bench, asOf: nil, store: store))
      result["instrument"] = req.instrument
      result["environment"] = env
      result["state"] = try store.state(id)
      return result
    }
  }

  private func averageLayers(_ series: [Candle], weekly: Bool, cfg: StudyRow) throws -> [StudyRow] {
    let settings = cfg[weekly ? "stage" : "trend"] as? StudyRow ?? [:]
    let windows = (weekly ? ["short_weeks", "ma_weeks"] : ["fast", "slow"]).map { k in
      let n = settings.studyInt(k)
      return (id: weekly ? "ma\(n)" : k, label: weekly ? "MA\(n) 周" : "SMA\(n)", n: n)
    }
    return try ChartOutput.movingAverages(series, windows: windows)
  }

  func chart(_ args: StudyRow) throws -> StudyRow {
    let raw = try store.frame(args.studyString("id"), includeLive: true)
    let tf = args["tf"] as? String ?? "D"
    let source = args["adj"] as? String ?? "qfq" == "qfq" ? PriceSeries.adjust(raw) : raw
    let bars = tf == "W" ? PriceSeries.weekly(source) : source
    let layers = try tf == "D" ? averageLayers(bars, weekly: false, cfg: store.config) : []
    return ["bars": ChartOutput.bars(bars), "layers": layers]
  }

  func detail(_ args: StudyRow) throws -> StudyRow {
    try lock.withLock { try detailLocked(args) }
  }

  private func detailLocked(_ a: StudyRow) throws -> StudyRow {
    let id = a.studyString("id")
    let method = a.studyString("method")
    guard Studies.order.contains(method) || method == "environment" else {
      throw EngineFailure("未知分析方法 " + method)
    }
    let asOf = a.studyString("as_of").isEmpty ? nil : a.studyString("as_of")
    let req = try Request(id, asOf: asOf, store: store)
    let bench = req.instrument.studyString("bench_id")
    let source =
      try method == "environment" && bench != id ? Request(bench, asOf: asOf, store: store) : req
    var r: StudyRow
    if method == "environment" {
      r = try value(source, method: "stage")
      r["method"] = method
      r["title"] = "市场环境"
      r["notes"] = try [
        "基准 " + source.instrument.studyString("name") + "（" + bench + "）",
        value(source, method: "trend_template").studyString("headline"),
        value(source, method: "chan_w").studyString("headline"), "市场环境仅使用指数价格与结构，不含市场宽度。",
      ]
    } else {
      r = try value(req, method: method, params: a["params"] as? StudyRow ?? [:])
    }
    let tf = a.studyString("tf")
    let weekly = tf.isEmpty ? ["stage", "chan_w"].contains(method) : tf == "W"
    let adj = a["adj"] as? String ?? "qfq"
    let raw = try source.frame()
    let series = adj == "qfq" || method == "environment" ? PriceSeries.adjust(raw) : raw
    let displayed = weekly ? PriceSeries.weekly(series) : series
    var layers = r.studyRows("layers")
    if method == "summary", !series.isEmpty {
      layers = try averageLayers(displayed, weekly: weekly, cfg: req.config) + layers
    }
    if method == "levels" {
      for (i, level) in r.studyRows("levels").enumerated() where i < layers.count {
        var seen = Set<String>()
        let sources = level.studyRows("members").map { $0.studyString("source") }.filter {
          seen.insert($0).inserted
        }
        layers[i]["sources"] = sources
        var style = layers[i]["style"] as? StudyRow ?? [:]
        style["colorIndex"] = sources.first.flatMap { Studies.order.firstIndex(of: $0) }
        layers[i]["style"] = style
      }
    }
    let requested = a["overlays"] as? [String] ?? (a["overlay"] as? String).map { [$0] } ?? []
    var seen = Set<String>()
    for other in requested
    where other != method && other != "summary" && Studies.order.contains(other)
      && seen.insert(other).inserted
    {
      for var layer in try value(source, method: other).studyRows("layers") {
        layer["id"] = "overlay_" + other + "_" + layer.studyString("id")
        layer["label"] = (Studies.titles[other] ?? other) + " · " + layer.studyString("label")
        if layer.studyString("pane") != "main" {
          layer["pane"] = other + "_" + layer.studyString("pane")
        }
        layers.append(layer)
      }
    }
    for i in layers.indices {
      var style = layers[i]["style"] as? StudyRow ?? [:]
      if style["colorIndex"] == nil { style["colorIndex"] = i }
      layers[i]["style"] = style
    }
    r["layers"] = adj == "raw" ? [] : layers
    r["bars"] = ChartOutput.bars(displayed)
    r["partial"] = try calendar.incompleteWeek(source.id, day: raw.last?.day ?? "")
    r["provisional"] = try (asOf == nil ? store.provisional(id) : nil) as Any? ?? NSNull()
    let doc =
      ["chan_d": "chan", "chan_w": "chan", "summary": "levels", "environment": "stage"][method]
      ?? method
    if documents[doc] == nil {
      documents[doc] = try String(
        contentsOf: resources.appendingPathComponent("docs/methods/\(doc).md"), encoding: .utf8)
    }
    r["doc"] = documents[doc]
    r["entries"] = try store.notes(id, method: method)
    r["anchors"] = try anchors(id).filter { row in
      asOf.map { row.studyString("date") <= $0 } ?? true
    }
    r["earnings"] = try earnings(id, sorted: true).filter { row in
      asOf.map { row.studyString("announce_date") <= $0 } ?? true
    }
    // The compact snapshot and the full summary carry the same playbook.
    r["playbook"] = try value(req)["playbook"] ?? NSNull()
    if let previous = a["previous_points"] as? [StudyRow], asOf != nil,
      ["chan_d", "chan_w"].contains(method)
    {
      r["events"] =
        r.studyRows("events")
        + ChanStudy.pointChanges(previous, r.studyRows("points"), asOf: r.studyString("as_of"))
    }
    return r
  }
}
