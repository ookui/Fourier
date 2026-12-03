import SwiftUI

struct AssetView: View {
  @EnvironmentObject var m: Model
  @ViewState var chart = J()
  @ViewState var quote = J()
  @ViewState var quoteLoading = false
  @ViewState var quoteError = ""
  @ViewState var tf = "D"
  @ViewState var adjust = "qfq"
  var body: some View {
    let r = m.overview
    let inst = r["instrument"]
    GeometryReader { window in
    ScrollView {
      VStack(alignment: .leading, spacing: 17) {
        HStack(alignment: .center) {
          VStack(alignment: .leading, spacing: 4) {
            Text(inst.text("name", m.id)).font(.largeTitle.weight(.semibold))
            Text(m.id + "   ·   " + inst.text("currency") + "   ·   " + inst.text("group_name"))
              .font(.callout.monospaced()).foregroundStyle(.secondary)
          }
          Spacer()
          VStack(alignment: .trailing) {
            Text(r.numberText("close")).font(.system(size: 30, weight: .medium, design: .rounded))
            Text(r.numberText("change") + "%").foregroundStyle(
              m.color((r["change"].number ?? 0) >= 0 ? "up_color" : "down_color"))
          }.monospacedDigit()
          if !m.home["readonly"].flag {
            Button {
              Task { await m.synchronize(m.id, withBenchmark: true) }
            } label: {
              Label("更新", systemImage: "arrow.clockwise")
            }.disabled(m.busy.contains(m.id))
          }
          Menu {
            RowMenu(row: inst)
          } label: {
            Image(systemName: "ellipsis.circle")
          }.menuStyle(.borderlessButton).fixedSize()
        }
        HStack {
          Text("日线截至 " + r.text("last", "尚无行情"))
          Text(inst.text("primary_source", "待取数"))
          Text(m.rows.first(where: { $0.selfID == m.id })?.text("status", "待更新") ?? "待更新")
          Spacer()
          if !m.home["readonly"].flag {
            Button(quoteLoading ? "读取报价…" : "Wind 即时报价") {
              let target = m.id
              quoteLoading = true
              quoteError = ""
              Task {
                defer { quoteLoading = false }
                do { quote = try await m.call("wind_quote", ["id": target]) }
                catch { quoteError = error.localizedDescription }
              }
            }.disabled(quoteLoading)
          }
          if r["partial"].flag {
            Text("本周未完成")
          }
        }.foregroundStyle(.secondary).font(.caption)
        if quote["price"].number != nil {
          HStack {
            Text("Wind WSQ").bold()
            Text("最新价 " + quote.numberText("price"))
            Text("昨收 " + quote.numberText("previous"))
            Text(quote["time"].string)
          }.font(.callout.monospacedDigit()).textSelection(.enabled)
        }
        if !quoteError.isEmpty { Text(quoteError).font(.caption).textSelection(.enabled) }
        if !r["state"]["message"].string.isEmpty {
          Text(r["state"]["message"].string).font(.caption).textSelection(.enabled)
        }
        Button {
          m.drill("environment")
        } label: {
          HStack {
            Image(systemName: "globe")
            Text("基准环境").bold()
            Text(inst.text("bench_id"))
            Badge(state: r["environment"].card("stage")["status"])
            Text(r["environment"].card("trend_template")["status"].stringLabel)
            Spacer()
            Image(systemName: "chevron.right")
          }.font(.callout).padding(11).background(
            m.accent.opacity(0.07), in: RoundedRectangle(cornerRadius: 7))
        }.buttonStyle(.plain)
        VStack(alignment: .leading, spacing: 11) {
          MethodStrip()
          HStack {
            Text("价格与成交量").font(.headline)
            Spacer()
            Picker("周期", selection: $tf) {
              Text("日线").tag("D")
              Text("周线").tag("W")
            }.labelsHidden().pickerStyle(.segmented).frame(width: 100)
            Picker("价格", selection: $adjust) {
              Text("前复权").tag("qfq")
              Text("不复权").tag("raw")
            }.labelsHidden().frame(width: 100)
          }
          PriceChart(
            all: chart["bars"].array.map(Candle.init), layers: chart["layers"].array, count: 126,
            focus: "", highlights: [], seriesKey: tf + adjust
          ).frame(height: max(230, window.size.height * 0.42))
        }.panel()
        LazyVGrid(
          columns: [GridItem(.adaptive(minimum: 245), spacing: 12)], alignment: .leading,
          spacing: 12
        ) {
          ForEach(methods, id: \.self) { k in
            let card = r.card(k)
            Button {
              m.drill(k)
            } label: {
              VStack(alignment: .leading, spacing: 9) {
                HStack {
                  Image(systemName: icons[k] ?? "").foregroundStyle(m.accent)
                  Text(titles[k] ?? k).font(.headline)
                  Spacer()
                  Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                }
                Badge(state: card["status"])
                Text(card.text("headline", "等待已收盘行情")).font(.callout).lineLimit(3).frame(
                  maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 9) {
                  ForEach(card["metrics"].array.prefix(3), id: \.metricKey) { v in
                    VStack(alignment: .leading) {
                      Text(v["label"].string).font(.caption2).foregroundStyle(.secondary).lineLimit(
                        1)
                      Text(v.numberText("value") + v["unit"].string).font(
                        .caption.monospacedDigit())
                    }
                  }
                }
                if let e = card["events"].array.first {
                  Text(e["label"].string).font(.caption).foregroundStyle(m.color(e["tone"].string))
                }
                if card["status"]["tone"].string == "positive",
                  r["environment"].card("stage")["status"]["code"].string == "stage4"
                {
                  Text("基准处于下跌阶段").font(.caption).foregroundStyle(m.color("caution"))
                }
                Spacer(minLength: 0)
              }.frame(minHeight: 132, alignment: .topLeading).panel()
            }.buttonStyle(.plain)
          }
        }
      }.padding(24)
    }
    }
    .task(id: m.id + tf + adjust + r.text("last", "") + String(inst["revision"].number ?? 0)) {
      do {
        let result = try await m.call("chart", ["id": m.id, "tf": tf, "adj": adjust])
        if !Task.isCancelled {
          chart = result
        }
      } catch {
        if !Task.isCancelled {
          m.alert = error.localizedDescription
        }
      }
    }
  }
}

extension J {
  var metricKey: String {
    self["key"].string
  }
  var stringLabel: String {
    self["label"].string
  }
  var layerID: String {
    self["id"].string
  }
  var uniqueInt: Int {
    Int(self["id"].number ?? 0)
  }
}
struct MetricList: View {
  let metrics: [J]
  var body: some View {
    VStack(spacing: 0) {
      ForEach(metrics, id: \.metricKey) { v in
        HStack {
          Text(v["label"].string).foregroundStyle(.secondary)
          Spacer()
          Text(v.numberText("value") + v["unit"].string).monospacedDigit()
        }.padding(.vertical, 7)
        Divider()
      }
    }
  }
}

struct MethodView: View {
  @EnvironmentObject var m: Model
  @ViewState var result = J()
  @ViewState var baseline = J()
  @ViewState var tf = "D"
  @ViewState var period = 252
  @ViewState var tab = "结论"
  @ViewState var focusRevision = 0
  @ViewState var asof = ""
  @ViewState var focus = ""
  @ViewState var hidden = Set<String>()
  @ViewState var shown = Set<String>()
  @ViewState var highlight = Set<String>()
  @ViewState var dates = [String]()
  @ViewState var anchorMode = false
  @ViewState var showReplay = false
  @ViewState var pickDate = Date()
  @ViewState var form = ""
  @ViewState var record = J()
  @ViewState var chosen = ""
  @ViewState var revision = 0
  @ViewState var sandbox = [String: Any]()
  @ViewState var sandKey = 0
  @ViewState var working = false
  @ViewState var calendarShown = false
  @ViewState var previousDate = ""
  @ViewState var previousPoints: [Any] = []
  let tabs = ["结论", "规则核对", "事件", "方法说明", "笔记"]
  var loadKey: String {
    [
      m.id, m.selectedMethods.joined(separator: ","), tf, asof, String(revision), String(sandKey),
      String(m.overview["instrument"]["revision"].number ?? 0),
    ].joined(separator: "|")
  }

  @ViewState var dailyDates = [String]()
  @ViewState var weeklyDates = [String]()
  var currentMethod: String {
    m.method
  }

  var allLayers: [J] {
    result["method"].string == currentMethod ? result["layers"].array : []
  }

  func enabled(_ l: J) -> Bool {
    let id = l.layerID
    return l["style"]["hidden"].flag ? shown.contains(id) : (!hidden.contains(id))
  }

  func toggle(_ l: J) {
    let id = l.layerID
    if l["style"]["hidden"].flag {
      if shown.contains(id) {
        shown.remove(id)
      } else {
        shown.insert(id)
      }
    } else if hidden.contains(id) {
      hidden.remove(id)
    } else {
      hidden.insert(id)
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      MethodStrip()
      HStack {
        VStack(alignment: .leading, spacing: 5) {
          Text(titles[currentMethod] ?? "").font(.system(size: 27, weight: .semibold))
          Text(
            m.id + "   ·   " + result.text("as_of", "等待行情")
              + (result["partial"].flag && tf == "W" ? "   ·   本周未完成" : "")
          ).font(.caption.monospaced()).foregroundStyle(.secondary)
        }
        Spacer()
        if working {
          ProgressView().controlSize(.small)
        }
        Button {
          showReplay.toggle()
          if !showReplay {
            asof = ""
            focus = ""
            previousDate = ""
          }
        } label: {
          Label("历史回放", systemImage: "backward.end")
        }.disabled(dates.isEmpty)
        if ["stage", "trend_template", "avwap", "volume_profile"].contains(m.method) {
          Button {
            form = "sandbox"
          } label: {
            Label("参数沙盒", systemImage: "slider.horizontal.3")
          }
        }
      }
      if showReplay {
        HStack {
          Image(systemName: "clock.arrow.circlepath")
          Text("回放日期")
          Button(asof.isEmpty ? result.text("as_of") : asof) { calendarShown.toggle() }.popover(
            isPresented: $calendarShown
          ) {
            VStack {
              DatePicker("日期", selection: $pickDate, displayedComponents: .date).datePickerStyle(
                .graphical)
              Button("定位到此日") {
                let day = dayString(pickDate)
                if let date = dates.last(where: { $0 <= day }) {
                  asof = date
                } else {
                  asof = dates.first ?? ""
                }
                focus = ""
                calendarShown = false
              }
            }.padding()
          }
          Button {
            step(-1)
          } label: {
            Image(systemName: "backward.frame")
          }.help("上一根 K 线")
          Button {
            step(1)
          } label: {
            Image(systemName: "forward.frame")
          }.help("下一根 K 线")
          Spacer()
          Button("回到最新") {
            asof = ""
            focus = ""
            previousDate = ""
          }
        }.padding(8).background(m.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
      }
      HSplitView {
        VStack(alignment: .leading, spacing: 12) {
          HStack {
            Picker("周期", selection: $tf) {
              Text("日").tag("D")
              Text("周").tag("W")
            }.labelsHidden().pickerStyle(.segmented).frame(width: 70)
            Picker("范围", selection: $period) {
              ForEach(
                Array(
                  zip(
                    ["6M", "1Y", "3Y", "5Y", "全部"],
                    m.home["ui"]["ranges"].array.compactMap { $0.number.map(Int.init) })), id: \.0
              ) { s, n in Text(s).tag(n) }
            }.labelsHidden().frame(width: 78)
            Menu("图层") {
              if currentMethod == "levels" {
                Menu("按来源切换") {
                  ForEach(
                    methods.filter { method in
                      allLayers.contains { $0["sources"].array.map(\.string).contains(method) }
                    }, id: \.self
                  ) { source in
                    let related = allLayers.filter {
                      $0["sources"].array.map(\.string).contains(source)
                    }
                    Toggle(
                      titles[source] ?? source,
                      isOn: Binding(
                        get: { related.allSatisfy(enabled) },
                        set: { on in
                          for item in related where enabled(item) != on { toggle(item) }
                        }))
                  }
                }
                Divider()
              }
              ForEach(allLayers, id: \.layerID) { l in
                Toggle(l.text("label"), isOn: Binding(get: { enabled(l) }, set: { _ in toggle(l) }))
              }
            }.fixedSize()
            Spacer()
          }
          if m.method == "avwap" {
            HStack {
              Toggle("点选锚点", isOn: $anchorMode).toggleStyle(.button)
              Button("锚点与财报日…") { form = "anchors" }
            }.font(.caption)
          }
          PriceChart(
            all: result["bars"].array.map(Candle.init), layers: allLayers.filter(enabled),
            count: tf == "W" && period > 0 ? max(1, period / 5) : period, focus: focus,
            highlights: highlight, focusRevision: focusRevision, seriesKey: tf,
            onPick: {
              date in
              if anchorMode, m.method == "avwap" {
                chosen = date
                record = J()
                form = "anchor"
              }
            })
          if !allLayers.isEmpty {
            ScrollView(.horizontal) {
              HStack(spacing: 10) {
                ForEach(Array(allLayers.filter(enabled).enumerated()), id: \.element.layerID) {
                  n, l in
                  let colors = m.home["ui"]["palette"].array
                  HStack(spacing: 4) {
                    Circle().fill(
                      colors.isEmpty
                        ? m.accent
                        : Color(
                          hex: colors[
                            Int(l["style"]["colorIndex"].number ?? Double(n)) % colors.count
                          ].string)
                    ).frame(width: 6, height: 6)
                    Text(l["label"].string)
                  }.font(.caption).foregroundStyle(.secondary)
                }
              }
            }
          }
        }.frame(minWidth: 345, maxWidth: .infinity, maxHeight: .infinity).panel()
        VStack(alignment: .leading, spacing: 12) {
          Picker("面板", selection: $tab) {
            ForEach(tabs, id: \.self) { k in Text(["规则核对": "规则", "方法说明": "说明"][k] ?? k).tag(k) }
          }.labelsHidden().pickerStyle(.segmented)
          ScrollView {
            VStack(alignment: .leading, spacing: 13) {
              if result["method"].string == currentMethod { side }
              else { ProgressView().controlSize(.small) }
            }.frame(
              maxWidth: .infinity, alignment: .leading)
          }.textSelection(.enabled)
        }.padding(.leading, 10).frame(
          minWidth: 230, idealWidth: 295, maxWidth: 390, maxHeight: .infinity,
          alignment: .topLeading)
      }
    }.padding(20)
      .onChange(of: m.method) { _, new in
        anchorMode = false
        highlight = []
        hidden = []
        shown = []
        sandbox = [:]
        previousDate = ""
        previousPoints = []
        if new == "chan_w" { tf = "W" }
        if new == "chan_d" { tf = "D" }
      }
      .onAppear { tf = ["stage", "chan_w", "environment"].contains(m.method) ? "W" : "D" }
      .task(id: loadKey) { await reload() }
      .sheet(
        isPresented: Binding(
          get: { !form.isEmpty },
          set: {
            if !$0 {
              form = ""
            }
          })
      ) {
        if form == "sandbox" {
          SandboxForm(
            method: m.method, parameters: baseline["params"].object, custom: sandbox,
            anchors: result["anchors"].array
          ) { params in
            sandbox = params
            sandKey += 1
            form = ""
          }
        } else if form == "anchors" {
          anchorList
        } else {
          EntryForm(kind: form, method: currentMethod, asset: m.id, day: chosen, row: record) {
            revision += 1
            form = ""
          }
        }
      }
  }

  @ViewBuilder var side: some View {
    switch tab {
    case "规则核对":
      if result["checks"].array.isEmpty {
        Text("此方法的依据列于结论与方法说明。").foregroundStyle(.secondary)
      }
      ForEach(result["checks"].array, id: \.metricKey) { c in
        Button {
          highlight = Set(c["targets"].array.map(\.string))
          hidden.subtract(highlight)
          shown.formUnion(highlight)
        } label: {
          VStack(alignment: .leading, spacing: 5) {
            Label(
              c["label"].string,
              systemImage: c["passed"].empty
                ? "questionmark.circle" : c["passed"].flag ? "checkmark.circle.fill" : "circle"
            ).font(.headline)
            Text(
              (c["passed"].empty ? "资料不足" : c["passed"].flag ? "通过" : "未通过") + "   "
                + c.text("actual") + "   " + c.text("threshold")
            ).font(.caption.monospacedDigit())
            Text(c["explain"].string).foregroundStyle(.secondary).font(.caption)
          }.frame(maxWidth: .infinity, alignment: .leading).padding(8).background(
            .primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6))
        }.buttonStyle(.plain)
      }
    case "事件":
      if result["events"].array.isEmpty {
        Text("当前窗口没有符合规则的事件。").foregroundStyle(.secondary)
      }
      ForEach(Array(result["events"].array.enumerated()), id: \.offset) { _, e in
        Button {
          focus = e["date"].string
          focusRevision += 1
        } label: {
          VStack(alignment: .leading) {
            Text(e["date"].string).font(.caption.monospaced())
            Text(e["label"].string).bold()
            Text(e["detail"].string).font(.caption)
          }.foregroundStyle(m.color(e["tone"].string))
        }.buttonStyle(.plain)
        Divider()
      }
    case "方法说明":
      ForEach(
        Array(
          result["doc"].string.components(separatedBy: "\n").filter { !$0.isEmpty }.enumerated()),
        id: \.offset
      ) { _, s in
        if s.hasPrefix("## ") {
          Text(String(s.dropFirst(3))).font(.headline).padding(.top, 5)
        } else if s.hasPrefix("# ") {
          Text(String(s.dropFirst(2))).font(.title3.bold())
        } else {
          Text(s).font(.callout).lineSpacing(3)
        }
      }
    case "笔记":
      HStack {
        Button("新建笔记") {
          record = J()
          form = "note"
        }
        Button("导出 Markdown") { Task { await exportNotes() } }.disabled(
          result["entries"].array.isEmpty)
      }
      ForEach(result["entries"].array, id: \.uniqueInt) { n in
        VStack(alignment: .leading, spacing: 5) {
          Text(n["updated_at"].string).font(.caption.monospaced()).foregroundStyle(.secondary)
          Text(
            (try? AttributedString(
              markdown: n["body_md"].string,
              options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
              ?? AttributedString(n["body_md"].string))
          Button("编辑") {
            record = n
            form = "note"
          }.buttonStyle(.link)
        }
        Divider()
      }
    default:
      Badge(state: result["status"])
      Text(result["headline"].string).font(.headline)
      if !sandbox.isEmpty {
        VStack(alignment: .leading, spacing: 5) {
          Text("参数对照").font(.headline)
          Text("默认　" + baseline["status"].text("label"))
          Text("沙盒　" + result["status"].text("label"))
          ForEach(result["metrics"].array.prefix(3), id: \.metricKey) { v in
            let base = baseline["metrics"].array.first { $0.metricKey == v.metricKey }
            Text(
              v["label"].string + "　" + (base?.numberText("value") ?? "—") + " → "
                + v.numberText("value")
            ).font(.caption.monospacedDigit())
          }
          Button("恢复默认") {
            sandbox = [:]
            sandKey += 1
          }
        }.panel()
      }
      MetricList(metrics: result["metrics"].array)
      if currentMethod == "levels" {
        ForEach(Array(result["levels"].array.reversed().enumerated()), id: \.offset) { _, v in
          VStack(alignment: .leading) {
            Text(v["label"].string)
            Text(v.numberText("price") + "   " + v.numberText("distance") + "%").font(
              .caption.monospacedDigit())
            Text(v["source"].string).font(.caption2).foregroundStyle(.secondary)
          }
          Divider()
        }
      }
      ForEach(result["notes"].array.map(\.string), id: \.self) {
        Text($0).font(.callout).foregroundStyle(.secondary)
      }
    }
  }

  var anchorList: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("锚点与财报日").font(.title2.bold())
      HStack {
        Button("添加财报日") {
          record = J()
          chosen = result["as_of"].string
          form = "earning"
        }
        Spacer()
        Button("完成") { form = "" }
      }
      List {
        Section("自定义锚点") {
          ForEach(result["anchors"].array, id: \.uniqueInt) { a in
            Button(a["date"].string + "  " + a["label"].string) {
              record = a
              chosen = a["date"].string
              form = "anchor"
            }
          }
        }
        Section("财报公告") {
          ForEach(result["earnings"].array, id: \.periodKey) { e in
            Button(
              e["announce_date"].string + "   " + e["period"].string + "   " + e["timing"].string
            ) {
              record = e
              chosen = e["announce_date"].string
              form = "earning"
            }
          }
        }
      }
    }.padding(20).frame(width: 440, height: 400)
  }

  func step(_ shift: Int) {
    let i = dates.firstIndex(of: asof) ?? (dates.count - 1)
    guard !dates.isEmpty else { return }
    asof = dates[min(dates.count - 1, max(0, i + shift))]
    focus = ""
  }

  func reload() async {
    let key = loadKey
    working = true
    do {
      var args: [String: Any] = [
        "id": m.id, "method": currentMethod, "tf": tf, "as_of": asof, "overlays": Array(m.selectedMethods.dropLast()),
      ]
      if !asof.isEmpty, !previousDate.isEmpty, let i = dates.firstIndex(of: previousDate),
        i + 1 < dates.count, dates[i + 1] == asof
      {
        args["previous_points"] = previousPoints
      }
      if !asof.isEmpty, (tf == "W" ? weeklyDates : dailyDates).isEmpty {
        let target = m.method == "environment" ? m.overview["instrument"]["bench_id"].string : m.id
        let full = try await m.call("chart", ["id": target, "tf": tf])
        guard !Task.isCancelled, key == loadKey else { return }
        let days = full["bars"].array.map { $0["date"].string }
        if tf == "W" { weeklyDates = days } else { dailyDates = days }
      }
      let normal = try await m.call("detail", args)
      if !sandbox.isEmpty {
        args["params"] = sandbox
      }
      let value = sandbox.isEmpty ? normal : try await m.call("detail", args)
      guard !Task.isCancelled, key == loadKey else { return }
      baseline = normal
      result = value
      if asof.isEmpty {
        dates = value["bars"].array.map { $0["date"].string }
        if tf == "W" {
          weeklyDates = dates
        } else {
          dailyDates = dates
        }
        pickDate = parseDay(dates.last ?? "") ?? Date()
      } else if tf == "W", !weeklyDates.isEmpty {
        dates = weeklyDates
      } else if tf == "D", !dailyDates.isEmpty {
        dates = dailyDates
      }
      previousDate = asof.isEmpty ? value["as_of"].string : asof
      previousPoints = value["points"].raw as? [Any] ?? []
      working = false
    } catch {
      if !Task.isCancelled, key == loadKey {
        working = false
        m.alert = error.localizedDescription
      }
    }
  }

  func exportNotes() async {
    do {
      let settings = try await m.call("settings")
      var dest = settings["export"].string
      if dest.isEmpty {
        guard let url = chooseDirectory("导出 Markdown 笔记") else { return }
        dest = url.path
      }
      let r = try await m.call("export", ["id": m.id, "method": currentMethod, "directory": dest])
      m.notice = "已导出 " + r["path"].string
    } catch { m.alert = error.localizedDescription }
  }
}

extension J {
  var periodKey: String {
    self["period"].string
  }
}
