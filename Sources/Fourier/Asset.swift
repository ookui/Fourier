import SwiftUI

/// One page per asset: chart on the left, scenario summary, methods and details on the right.
struct Workbench: View {
  @EnvironmentObject var m: Model
  @ViewState var result = J()
  @ViewState var baseline = J()
  @AppStorage("FourierTimeframe") var tf = "D"
  @AppStorage("FourierRange") var period = 252
  @AppStorage("FourierLogScale") var logScale = false
  @ViewState var window: DateWindow?
  @ViewState var tab = "结论"
  @ViewState var focusRevision = 0
  @ViewState var asof = ""
  @ViewState var focus = ""
  @ViewState var hidden = Set<String>()
  @ViewState var shown = Set<String>()
  @ViewState var highlight = Set<String>()
  @ViewState var dates = [String]()
  @ViewState var dailyDates = [String]()
  @ViewState var weeklyDates = [String]()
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
  @ViewState var quote = J()
  @ViewState var quoteLoading = false
  @ViewState var quoteError = ""
  @AppStorage("FourierScenario") var scenario = "entry"
  @AppStorage("FourierShowLevels") var showLevels = true
  @AppStorage("FourierTipWorkbench") var tipDismissed = false
  @AppStorage("FourierSideWidth") var sideWidth = 330.0
  let tabs = ["结论", "规则核对", "事件", "方法说明", "笔记"]

  var currentMethod: String { m.method }

  var loadKey: String {
    [
      m.id, m.selectedMethods.joined(separator: ","), tf, asof, String(revision), String(sandKey),
      String(m.overview["instrument"]["revision"].number ?? 0), m.overview.text("last", ""),
    ].joined(separator: "|")
  }

  var allLayers: [J] {
    result["method"].string == currentMethod ? result["layers"].array : []
  }

  /// Replay results carry their own scenario summary; otherwise use the latest close.
  var playbook: J {
    let own = result["playbook"]
    return own.empty ? m.overview["playbook"] : own
  }

  var activeScenario: J? {
    playbook["scenarios"].array.first { $0["key"].string == scenario }
  }

  func enabled(_ l: J) -> Bool {
    let id = l.layerID
    return l["style"]["hidden"].flag ? shown.contains(id) : (!hidden.contains(id))
  }

  func toggle(_ l: J) {
    let id = l.layerID
    if l["style"]["hidden"].flag {
      if shown.contains(id) { shown.remove(id) } else { shown.insert(id) }
    } else if hidden.contains(id) {
      hidden.remove(id)
    } else {
      hidden.insert(id)
    }
  }

  /// Earnings dates and custom anchors for the time axis.
  var chartMarks: [ChartMark] {
    let timing = ["bmo": " 盘前", "amc": " 盘后"]
    return result["earnings"].array.map {
      ChartMark(
        date: $0["announce_date"].string, kind: "earning",
        text: "财报 " + $0["period"].string + (timing[$0["timing"].string] ?? ""))
    } + result["anchors"].array.map {
      ChartMark(date: $0["date"].string, kind: "anchor", text: "锚点 " + $0["label"].string)
    }
  }

  /// The active scenario's invalidation price, for the ruler's risk and R multiple.
  var stopPrice: Double? {
    activeScenario?["levels"].array.first { ["support", "defend", "line1"].contains($0["role"].string) }?["price"]
      .number
  }

  /// The next earnings date after the latest bar, and whether it falls within two weeks.
  var nextEarnings: (text: String, near: Bool)? {
    let latest = result["bars"].array.last?["date"].string ?? ""
    guard !latest.isEmpty,
      let next = result["earnings"].array.map({ $0["announce_date"].string }).filter({ $0 > latest }).min(),
      let a = parseDay(latest), let b = parseDay(next)
    else { return nil }
    let days = Calendar(identifier: .gregorian).dateComponents([.day], from: a, to: b).day ?? 0
    return ("下次财报 " + next + "，距最新收盘 \(days) 天", days <= 14)
  }

  /// Scenario reference prices drawn as labelled horizontal lines.
  var scenarioLayers: [J] {
    guard showLevels, let sc = activeScenario, currentMethod != "environment" else { return [] }
    return sc["levels"].array.compactMap { l in
      guard let price = l["price"].number else { return nil }
      let tag = l["label"].string + " " + price.formatted(.number.precision(.fractionLength(2)))
      return J([
        "id": "pb_" + l["role"].string, "type": "hline", "label": l["label"].string, "pane": "main",
        "data": [["value": price]],
        "style": ["hex": m.chartTone(roleTone(l["role"].string)), "tag": tag, "noscale": true, "width": 1.1],
      ] as [String: Any])
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      header
      HStack(spacing: 0) {
        chartPanel.frame(minWidth: 460, maxWidth: .infinity, maxHeight: .infinity)
        SplitHandle(width: $sideWidth, range: 290...480)
        sidePanel.frame(width: sideWidth).frame(maxHeight: .infinity)
      }
    }
    .padding(.horizontal, 20).padding(.vertical, 14)
    .onChange(of: m.method) {
      anchorMode = false
      highlight = []
      hidden = []
      shown = []
      sandbox = [:]
      previousDate = ""
      previousPoints = []
      tab = "结论"
    }
    .onChange(of: m.replayTick) { replayCommand(m.replayDelta) }
    .task(id: loadKey) { await reload() }
    .sheet(
      isPresented: Binding(get: { !form.isEmpty }, set: { if !$0 { form = "" } })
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
          // Picking is one-shot: after the form closes, clicks toggle the crosshair again.
          if form == "anchor" { anchorMode = false }
          form = ""
        }
      }
    }
  }

  // MARK: Header

  var header: some View {
    let r = m.overview
    let inst = r["instrument"]
    return VStack(alignment: .leading, spacing: 4) {
      HStack(alignment: .firstTextBaseline, spacing: 12) {
        Text(inst.text("name", m.id)).font(.title.weight(.semibold))
        Text(m.id + "  ·  " + inst.text("currency") + "  ·  " + inst.text("group_name"))
          .font(.callout.monospaced()).foregroundStyle(.secondary)
        Spacer()
        Text(r.numberText("close")).font(.system(size: 24, weight: .medium, design: .rounded))
          .monospacedDigit()
        Text(r.numberText("change") + "%").monospacedDigit().foregroundStyle(
          m.color((r["change"].number ?? 0) >= 0 ? "up_color" : "down_color"))
        if !m.home["readonly"].flag {
          Button {
            Task { await m.synchronize(m.id, withBenchmark: true, live: true) }
          } label: {
            Label("更新", systemImage: "arrow.clockwise")
          }.disabled(m.busy.contains(m.id)).help("增量更新本资产与基准；交易时段内同时读取盘中价")
        }
        Menu {
          if !m.home["readonly"].flag {
            Button(quoteLoading ? "正在读取 Wind 报价…" : "Wind 即时报价") { loadQuote() }.disabled(quoteLoading)
            Divider()
          }
          RowMenu(row: inst)
        } label: {
          Image(systemName: "ellipsis.circle")
        }.menuStyle(.borderlessButton).fixedSize().help("数据维护与资产资料")
      }
      HStack(spacing: 10) {
        if r["provisional"].empty {
          Text("日线截至 " + r.text("last", "尚无行情"))
        } else {
          Text("收盘日线截至 " + r["state"].text("last_bar_date", "—"))
        }
        Text(inst.text("primary_source", "待取数"))
        Text(m.rows.first(where: { $0.selfID == m.id })?.text("status", "待更新") ?? "待更新")
        if r["partial"].flag { Text("本周未完成") }
        if !r["provisional"].empty {
          let p = r["provisional"]
          Text("盘中 " + p.text("time", p.text("date")) + " · " + p.text("source"))
            .foregroundStyle(m.color("caution"))
            .help("现价按假设收盘计入分析，未写入日线库。缠论买卖点、周线阶段与放量突破以收盘为准，收盘前可能变化。")
        }
        if !r["state"]["message"].string.isEmpty {
          Text(r["state"]["message"].string).lineLimit(1).help(r["state"]["message"].string)
        }
        if quote["price"].number != nil {
          Text("Wind 最新价 " + quote.numberText("price") + " · 昨收 " + quote.numberText("previous") + " · "
            + quote["time"].string).monospacedDigit()
          Button { quote = J() } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain)
        }
        if !quoteError.isEmpty { Text(quoteError).lineLimit(1).help(quoteError) }
      }.font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
    }
  }

  func loadQuote() {
    let target = m.id
    quoteLoading = true
    quoteError = ""
    Task {
      defer { quoteLoading = false }
      do { quote = try await m.call("wind_quote", ["id": target]) } catch {
        quoteError = error.localizedDescription
      }
    }
  }

  // MARK: Chart

  var chartPanel: some View {
    VStack(alignment: .leading, spacing: 10) {
      MethodStrip(card: card)
      Divider()
      HStack(spacing: 10) {
        TagPicker(options: [("日", "D"), ("周", "W")], selection: $tf, tint: tint)
        TagPicker(
          options: Array(
            zip(["6M", "1Y", "3Y", "5Y", "全部"], m.home["ui"]["ranges"].array.compactMap { $0.number.map(Int.init) })),
          selection: $period, tint: tint)
        Button("对数") { logScale.toggle() }
          .buttonStyle(TagButtonStyle(tint: tint, filled: logScale, raised: true))
          .help("价格轴改用对数刻度：同样的涨跌幅在图上高度相同，适合观察多年走势。只改变显示，不影响任何计算。")
        layerMenu
        if m.method == "avwap" {
          Button("点选锚点") { anchorMode.toggle() }
            .buttonStyle(TagButtonStyle(tint: tint, filled: anchorMode, raised: true)).help("开启后点击一根 K 线设为自定义锚点")
          Button("锚点与财报日…") { form = "anchors" }.buttonStyle(TagButtonStyle(tint: tint))
        }
        Spacer()
        if working { ProgressView().controlSize(.small) }
        Button {
          setReplay(!showReplay)
        } label: {
          Label("回放", systemImage: "clock.arrow.circlepath")
        }.buttonStyle(TagButtonStyle(tint: m.color("replay"), filled: showReplay))
          .disabled(dates.isEmpty).help("逐根回放历史 K 线（⌥R；⌥← / ⌥→ 逐根）")
        if ["stage", "trend_template", "avwap", "volume_profile"].contains(m.method) {
          Button {
            form = "sandbox"
          } label: {
            Label("参数", systemImage: "slider.horizontal.3")
          }.buttonStyle(TagButtonStyle(tint: tint)).help("用临时参数重算并与默认结果对照")
        }
      }
      if showReplay { replayBar }
      PriceChart(
        all: result["bars"].array.map(Candle.init),
        layers: allLayers.filter(enabled) + scenarioLayers,
        count: tf == "W" && period > 0 ? max(1, period / 5) : period, focus: focus,
        highlights: highlight, focusRevision: focusRevision, seriesKey: tf, rangeID: period, logScale: logScale,
        window: $window, picking: anchorMode && m.method == "avwap",
        onPick: { date in
          if anchorMode, m.method == "avwap" {
            chosen = date
            record = J()
            form = "anchor"
          }
        }, marks: chartMarks, stop: stopPrice,
        subject: currentMethod == "environment" ? "基准 · " + m.benchmarkLabel : "")
      legend
    }.panel()
  }

  /// Tint for chart tools and detail tabs; their selected state is drawn as a raised white tab.
  var tint: Color { m.control }

  var layerMenu: some View {
    Menu {
      Toggle("场景参照价位", isOn: $showLevels)
      Divider()
      if currentMethod == "levels" {
        // Levels beyond the nearest few on each side start hidden; one switch shows them all.
        let extra = allLayers.filter { $0["style"]["hidden"].flag }
        if !extra.isEmpty {
          Toggle(
            "显示全部价位（另有 \(extra.count) 条）",
            isOn: Binding(
              get: { extra.allSatisfy(enabled) },
              set: { on in for item in extra where enabled(item) != on { toggle(item) } }))
        }
        Menu("按来源切换") {
          ForEach(
            methods.filter { method in
              allLayers.contains { $0["sources"].array.map(\.string).contains(method) }
            }, id: \.self
          ) { source in
            let related = allLayers.filter { $0["sources"].array.map(\.string).contains(source) }
            Toggle(
              titles[source] ?? source,
              isOn: Binding(
                get: { related.allSatisfy(enabled) },
                set: { on in for item in related where enabled(item) != on { toggle(item) } }))
          }
        }
        Divider()
      }
      ForEach(allLayers, id: \.layerID) { l in
        Toggle(l.text("label"), isOn: Binding(get: { enabled(l) }, set: { _ in toggle(l) }))
      }
    } label: {
      Label("图层", systemImage: "square.3.layers.3d")
    }
    .menuStyle(.button).buttonStyle(TagButtonStyle(tint: tint)).menuIndicator(.hidden).fixedSize()
  }

  var legend: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 10) {
        ForEach(Array(allLayers.filter(enabled).enumerated()), id: \.element.layerID) { n, l in
          HStack(spacing: 4) {
            // Same colour as the chart draws it ([ui.chart.roles], then the chart palette).
            // A thin ring keeps white and yellow chart colours visible on the light panel.
            Circle().fill(m.layerColor(l, index: n))
              .overlay(Circle().stroke(Color.primary.opacity(0.35), lineWidth: 0.5))
              .frame(width: 7, height: 7)
            Text(l["label"].string)
          }
        }
        if allLayers.filter(enabled).isEmpty, scenarioLayers.isEmpty {
          Text("此方法没有图层。可从右侧选择其他方法，或用“叠加”把它们的图层画在一起。")
        }
      }.font(.caption).foregroundStyle(.secondary)
    }
  }

  var replayBar: some View {
    HStack {
      Image(systemName: "clock.arrow.circlepath").foregroundStyle(m.color("replay"))
      Text("回放至")
      Button(asof.isEmpty ? result.text("as_of") : asof) { calendarShown.toggle() }
        .buttonStyle(TagButtonStyle(tint: m.control)).popover(
        isPresented: $calendarShown
      ) {
        VStack {
          DatePicker("日期", selection: $pickDate, displayedComponents: .date).datePickerStyle(.graphical)
          Button("定位到此日") {
            let day = dayString(pickDate)
            asof = dates.last(where: { $0 <= day }) ?? dates.first ?? ""
            focus = ""
            calendarShown = false
          }
        }.padding()
      }
      Button { step(-1) } label: { Image(systemName: "backward.frame") }
        .buttonStyle(TagButtonStyle(tint: m.control)).help("上一根 K 线（⌥←）")
      Button { step(1) } label: { Image(systemName: "forward.frame") }
        .buttonStyle(TagButtonStyle(tint: m.control)).help("下一根 K 线（⌥→）")
      Text("场景要点按回放日重算").font(.caption).foregroundStyle(.secondary).lineLimit(1)
        .help("右栏场景要点与当前方法按回放日期重算；方法列表中的状态仍为最新收盘。")
      Spacer()
      Button("回到最新") { setReplay(false) }.buttonStyle(TagButtonStyle(tint: m.color("replay"), filled: true))
    }.padding(8).background(m.color("replay").opacity(0.07), in: RoundedRectangle(cornerRadius: 6))
  }

  func setReplay(_ on: Bool) {
    showReplay = on
    if !on {
      asof = ""
      focus = ""
      previousDate = ""
    }
  }

  func replayCommand(_ delta: Int) {
    guard !dates.isEmpty else { return }
    if delta == 0 {
      setReplay(!showReplay)
    } else {
      if !showReplay { showReplay = true }
      step(delta)
    }
  }

  func step(_ shift: Int) {
    guard !dates.isEmpty else { return }
    let i = dates.firstIndex(of: asof) ?? (dates.count - 1)
    asof = dates[min(dates.count - 1, max(0, i + shift))]
    focus = ""
  }

  // MARK: Side panel

  var sidePanel: some View {
    ScrollViewReader { proxy in
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          if !tipDismissed { tip }
          ScenarioPanel(
            playbook: playbook, selection: $scenario, showLevels: $showLevels,
            replay: !asof.isEmpty, earnings: nextEarnings,
            onLevel: { role in
              highlight = role.map { ["pb_" + $0] } ?? []
            },
            onCheck: { method in
              m.drill(method)
              withAnimation { proxy.scrollTo("detail", anchor: .top) }
            })
          VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
              Image(systemName: icons[currentMethod] ?? "circle").foregroundStyle(m.methodColor(currentMethod))
              Text(
                (titles[currentMethod] ?? "")
                  + (currentMethod == "environment" ? " · " + m.benchmarkLabel : "")
              ).font(.headline)
              if !m.overlays.isEmpty {
                Text("叠加 " + m.overlays.compactMap { titles[$0] }.joined(separator: "、"))
                  .font(.caption).foregroundStyle(.secondary).lineLimit(1)
              }
            }
            detail
          }.id("detail")
        }.padding(.leading, 2).padding(.trailing, 6).padding(.vertical, 2)
      }
    }
  }

  func card(_ key: String) -> J {
    key == "environment" ? m.overview["environment"].card("stage") : m.overview.card(key)
  }

  var tip: some View {
    HStack(alignment: .top, spacing: 10) {
      Image(systemName: "lightbulb").foregroundStyle(m.accent)
      VStack(alignment: .leading, spacing: 4) {
        Text("怎么用这一页").font(.callout.weight(.semibold))
        Text("① 先看场景要点：按建仓、加仓、减仓三种情形列出条件和参照价位。\n② 点任一条件，会跳到对应方法并在图上画出依据；鼠标移到价位上，图中对应线会突出显示。\n③ 图表上方的按钮切换方法，悬停可看说明；按钮旁的“叠加”把该方法的图层画到同一张图上。")
          .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
      Spacer(minLength: 0)
      Button { tipDismissed = true } label: { Image(systemName: "xmark") }.buttonStyle(.plain)
        .foregroundStyle(.secondary).help("不再显示（可在“帮助 → 使用说明”查看）")
    }.padding(10).background(m.accent.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
  }

  var detail: some View {
    VStack(alignment: .leading, spacing: 10) {
      TagPicker(options: tabs.map { (["规则核对": "规则", "方法说明": "说明"][$0] ?? $0, $0) }, selection: $tab, tint: tint)
      VStack(alignment: .leading, spacing: 11) {
        if result["method"].string == currentMethod { side } else { ProgressView().controlSize(.small) }
      }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
    }.padding(10).background(.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 8))
  }

  @ViewBuilder var side: some View {
    switch tab {
    case "规则核对":
      if result["checks"].array.isEmpty {
        Text("此方法的依据列于结论与方法说明。").foregroundStyle(.secondary)
      } else {
        Text("点击条目，在图上突出相关的线。").font(.caption).foregroundStyle(.secondary)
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
                ? "questionmark.circle" : c["passed"].flag ? "checkmark.circle.fill" : "xmark.circle"
            ).font(.callout.weight(.semibold))
            .foregroundStyle(c["passed"].empty ? Color.secondary : c["passed"].flag ? m.tag("pass") : m.tag("fail"))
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
      } else {
        Text("点击事件，图表移到该日。").font(.caption).foregroundStyle(.secondary)
      }
      ForEach(Array(result["events"].array.enumerated()), id: \.offset) { _, e in
        Button {
          focus = e["date"].string
          focusRevision += 1
        } label: {
          VStack(alignment: .leading) {
            Text(e["date"].string).font(.caption.monospaced())
            Text(e["label"].string).bold()
            if !e["detail"].string.isEmpty { Text(e["detail"].string).font(.caption) }
          }.foregroundStyle(m.color(e["tone"].string)).frame(maxWidth: .infinity, alignment: .leading)
        }.buttonStyle(.plain)
        Divider()
      }
    case "方法说明":
      Button {
        m.showLesson(lessonKey(currentMethod))
      } label: {
        Label("打开图解：" + (lessons.first { $0.key == lessonKey(currentMethod) }?.title ?? ""), systemImage: "graduationcap")
      }.buttonStyle(.plain).foregroundStyle(m.control).hoverHighlight(radius: 4, strength: 0.07)
      ForEach(
        Array(result["doc"].string.components(separatedBy: "\n").filter { !$0.isEmpty }.enumerated()),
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
        }.buttonStyle(TagButtonStyle(tint: tint, filled: true, raised: true))
        Button("导出 Markdown") { Task { await exportNotes() } }.buttonStyle(TagButtonStyle(tint: tint))
          .disabled(result["entries"].array.isEmpty)
      }
      if result["entries"].array.isEmpty {
        Text("笔记按资产和方法分别保存，支持 Markdown。").font(.caption).foregroundStyle(.secondary)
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
          }.buttonStyle(.plain).foregroundStyle(.secondary)
        }
        Divider()
      }
    default:
      HStack {
        Badge(state: result["status"])
        Text(result.text("as_of", "")).font(.caption.monospaced()).foregroundStyle(.secondary)
        if result["partial"].flag && tf == "W" {
          Text("本周未完成").font(.caption).foregroundStyle(.secondary)
        }
      }
      Text(result["headline"].string).font(.callout.weight(.semibold))
      if !sandbox.isEmpty {
        VStack(alignment: .leading, spacing: 5) {
          Text("参数对照").font(.headline)
          Text("默认　" + baseline["status"].text("label"))
          Text("临时　" + result["status"].text("label"))
          ForEach(result["metrics"].array.prefix(3), id: \.metricKey) { v in
            let base = baseline["metrics"].array.first { $0.metricKey == v.metricKey }
            Text(
              v["label"].string + "　" + (base?.numberText("value") ?? "—") + " → " + v.numberText("value")
            ).font(.caption.monospacedDigit())
          }
          Button("恢复默认") {
            sandbox = [:]
            sandKey += 1
          }.buttonStyle(TagButtonStyle(tint: tint))
        }.panel()
      }
      MetricList(metrics: result["metrics"].array)
      if currentMethod == "levels" {
        ForEach(Array(result["levels"].array.reversed().enumerated()), id: \.offset) { _, v in
          VStack(alignment: .leading) {
            Text(v["label"].string)
            Text(v.numberText("price") + "   " + v.numberText("distance") + "%").font(.caption.monospacedDigit())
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
            Button(e["announce_date"].string + "   " + e["period"].string + "   " + e["timing"].string) {
              record = e
              chosen = e["announce_date"].string
              form = "earning"
            }
          }
        }
      }
    }.padding(20).frame(width: 440, height: 400)
  }

  // MARK: Loading

  func reload() async {
    let key = loadKey
    guard !m.id.isEmpty else { return }
    working = true
    do {
      var args: [String: Any] = [
        "id": m.id, "method": currentMethod, "tf": tf, "as_of": asof, "overlays": m.overlays,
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
      if !sandbox.isEmpty { args["params"] = sandbox }
      let value = sandbox.isEmpty ? normal : try await m.call("detail", args)
      guard !Task.isCancelled, key == loadKey else { return }
      baseline = normal
      result = value
      if asof.isEmpty {
        dates = value["bars"].array.map { $0["date"].string }
        if tf == "W" { weeklyDates = dates } else { dailyDates = dates }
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

/// Colour key in [ui] for a scenario price role.
func roleTone(_ role: String) -> String {
  switch role {
  case "breakout", "overhead", "range_top": return "positive"
  case "pullback", "support2", "range_low": return "caution"
  default: return "negative"
  }
}

extension J {
  var metricKey: String { self["key"].string }
  var stringLabel: String { self["label"].string }
  var layerID: String { self["id"].string }
  var uniqueInt: Int { Int(self["id"].number ?? 0) }
  var periodKey: String { self["period"].string }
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
        }.font(.callout).padding(.vertical, 6)
        Divider()
      }
    }
  }
}
