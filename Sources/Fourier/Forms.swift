import AppKit
import SwiftUI

func dayString(_ d: Date) -> String {
  let c = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: d)
  return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
}

func parseDay(_ s: String) -> Date? {
  let parts = s.split(separator: "-").compactMap { Int($0) }
  guard parts.count == 3 else { return nil }
  return Calendar(identifier: .gregorian).date(
    from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))
}

@MainActor func chooseDirectory(_ title: String) -> URL? {
  let p = NSOpenPanel()
  p.message = title
  p.canChooseDirectories = true
  p.canChooseFiles = false
  p.canCreateDirectories = true
  p.allowsMultipleSelection = false
  return p.runModal() == .OK ? p.url : nil
}

struct InstrumentForm: View {
  @EnvironmentObject var m: Model
  let edit: Bool
  @ViewState var query = ""
  @ViewState var name = ""
  @ViewState var group = "观察"
  @ViewState var bench = ""
  @ViewState var currency = ""
  @ViewState var listed = ""
  @ViewState var saving = false
  @ViewState var error = ""
  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      Text(edit ? "编辑资产资料" : "添加资产").font(.title2.bold())
      Grid(alignment: .leading, horizontalSpacing: 15, verticalSpacing: 12) {
        GridRow {
          Text("代码")
          TextField("NVDA、700、600519、SPX 或 BTC.CME", text: $query).disabled(edit)
        }
        GridRow {
          Text("名称")
          TextField("自动解析，可手工填写", text: $name)
        }
        GridRow {
          Text("分组")
          TextField("持仓、观察或自定义分组", text: $group)
        }
        GridRow {
          Text("基准")
          Picker("", selection: $bench) {
            Text("使用市场默认值").tag("")
            ForEach(["SPX", "NDX", "HSI", "HSTECH", "CSI300", "CYB", "STAR50"], id: \.self) {
              Text($0).tag("IDX:" + $0)
            }
          }.labelsHidden()
        }
        GridRow {
          Text("币种")
          TextField("自动解析", text: $currency)
        }
        GridRow {
          Text("上市日")
          TextField("可选，YYYY-MM-DD", text: $listed)
        }
      }.textFieldStyle(.roundedBorder)
      if !edit {
        Text("股票填代码即可；期货用 Wind 风格代码：BTC.CME、ETH.CME、ES.CME、NQ.CME、GC.CMX、SI.CMX、HG.CMX、CL.NYM（连续合约）。")
          .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
      if !error.isEmpty {
        Text(error).foregroundStyle(.red)
      }
      HStack {
        Spacer()
        Button("取消") { m.sheet = "" }.keyboardShortcut(.cancelAction)
        Button(edit ? "保存" : "添加并打开") { Task { await save() } }.keyboardShortcut(.defaultAction)
          .disabled(saving || query.trimmingCharacters(in: .whitespaces).isEmpty)
      }
    }.padding(24).frame(width: 440).onAppear {
      if edit {
        let r = m.editRow
        query = r.selfID
        name = r["name"].string
        group = r["group_name"].string
        bench = r["bench_id"].string
        currency = r["currency"].string
        listed = r["list_date"].string
      }
    }
  }

  func save() async {
    if !listed.isEmpty, parseDay(listed).map(dayString) != listed {
      error = "上市日请使用 YYYY-MM-DD。"
      return
    }
    saving = true
    defer { saving = false }
    do {
      let a: [String: Any] = [
        "query": query, "name": name, "group": group, "bench": bench, "currency": currency,
        "list_date": listed, "id": m.editRow.selfID,
      ]
      let r = try await m.call(edit ? "edit" : "add", a)
      m.sheet = ""
      await m.refresh()
      if edit {
        if !m.id.isEmpty {
          await m.loadOverview(m.id)
        }
      } else {
        await m.open(r["id"].string)
      }
    } catch { self.error = error.localizedDescription }
  }
}

struct EntryForm: View {
  @EnvironmentObject var m: Model
  let kind: String, method: String, asset: String, day: String, row: J, onSaved: () -> Void
  @ViewState var date = Date()
  @ViewState var label = ""
  @ViewState var note = ""
  @ViewState var timing = "unknown"
  @ViewState var error = ""
  @ViewState var saving = false
  var body: some View {
    VStack(alignment: .leading, spacing: 15) {
      Text(kind == "note" ? "研究笔记" : kind == "anchor" ? "自定义锚点" : "财报公告日").font(.title2.bold())
      Text(asset + "   ·   " + (titles[method] ?? method)).font(.caption.monospaced())
        .foregroundStyle(.secondary)
      if kind != "note" {
        DatePicker(
          kind == "anchor" ? "锚定交易日" : "公告日期", selection: $date, displayedComponents: .date)
        TextField(kind == "anchor" ? "锚点名称" : "报告期，如 2025Q3", text: $label).textFieldStyle(
          .roundedBorder
        ).disabled(kind == "earning" && !row.empty)
      }
      if kind == "earning" {
        Picker("公告时段", selection: $timing) {
          Text("未知").tag("unknown")
          Text("盘前").tag("bmo")
          Text("盘后").tag("amc")
        }.pickerStyle(.segmented)
      } else {
        Text(kind == "note" ? "正文 · Markdown" : "备注").font(.headline)
        TextEditor(text: $note).font(.body).padding(6).border(.secondary.opacity(0.25)).frame(
          height: kind == "note" ? 190 : 75)
      }
      if !error.isEmpty {
        Text(error).foregroundStyle(.red)
      }
      HStack {
        if !row.empty {
          Button("归档此条") { Task { await save(true) } }
        }
        Spacer()
        Button("取消") { onSaved() }
        Button("保存") { Task { await save(false) } }.keyboardShortcut(.defaultAction).disabled(
          saving
            || (kind == "note" ? note : label).trimmingCharacters(in: .whitespacesAndNewlines)
              .isEmpty
        )
      }
    }.padding(22).frame(width: 430).onAppear {
      date = parseDay(day) ?? Date()
      label = kind == "earning" ? row["period"].string : row["label"].string
      // A new anchor gets a default name so 保存 is available at once; the name stays editable.
      if kind == "anchor", row.empty, label.isEmpty { label = "锚点 " + day }
      note = row[kind == "note" ? "body_md" : "note"].string
      timing = row.text("timing", "unknown")
    }
  }

  func save(_ hide: Bool) async {
    saving = true
    defer { saving = false }
    do {
      _ = try await m.call(
        kind == "note" ? "save_note" : kind,
        [
          "id": asset, "method": method, "key": row.uniqueInt, "date": dayString(date),
          "body": note, "label": label, "note": note, "timing": timing, "period": label,
          "hide": hide,
        ])
      onSaved()
    } catch { self.error = error.localizedDescription }
  }
}

struct SandboxForm: View {
  let method: String, parameters: [String: Any], custom: [String: Any], anchors: [J],
    apply: ([String: Any]) -> Void
  @ViewState var values = [String: String]()
  @ViewState var anchor = ""
  @ViewState var error = ""
  @Environment(\.dismiss) var dismiss
  var section: String {
    ["trend_template": "trend", "volume_profile": "profile"][method] ?? method
  }

  let labels = [
    "ma_weeks": "长期均线（周）", "slope_lookback": "斜率回看周数", "slope_flat_pct": "走平阈值（%/周）",
    "confirm_weeks": "确认周数", "rs_ma_weeks": "相对强度窗口", "breakout_vol_ratio": "放量倍数", "fast": "短期均线",
    "mid": "中期均线", "slow": "长期均线", "rising_days": "上行回看日数", "year": "年度交易日", "low_multiple": "低点倍数",
    "high_multiple": "高点倍数", "test_pct": "测试带宽（%）", "window": "窗口交易日", "bins": "价格档数",
    "value_area": "价值区占比",
  ]
  var keys: [String] {
    switch section {
    case "stage":
      return [
        "ma_weeks", "slope_lookback", "slope_flat_pct", "confirm_weeks", "rs_ma_weeks",
        "breakout_vol_ratio",
      ]
    case "trend":
      return ["fast", "mid", "slow", "rising_days", "year", "low_multiple", "high_multiple"]
    case "profile": return ["window", "bins", "value_area"]
    default: return ["year", "test_pct"]
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 13) {
      Text("参数沙盒").font(.title2.bold())
      Text("在同一日期比较默认值和临时参数。").foregroundStyle(.secondary)
      Grid(alignment: .leading, verticalSpacing: 9) {
        ForEach(keys, id: \.self) { k in
          GridRow {
            Text(labels[k] ?? k)
            TextField("", text: Binding(get: { values[k] ?? "" }, set: { values[k] = $0 }))
              .textFieldStyle(.roundedBorder).frame(width: 95)
            Text("默认 " + String(describing: parameters[k] ?? "—")).foregroundStyle(.secondary).font(
              .caption)
          }
        }
      }
      if section == "profile" {
        HStack {
          Text("窗口预设")
          ForEach([63, 126, 252], id: \.self) { n in
            Button("\(n) 日") {
              values["window"] = String(n)
              anchor = ""
            }
          }
        }
        Picker("起点", selection: $anchor) {
          Text("按交易日窗口").tag("")
          ForEach(anchors, id: \.uniqueInt) { a in
            Text(a["label"].string + " " + a["date"].string).tag(a["date"].string)
          }
        }
      }
      if !error.isEmpty {
        Text(error).foregroundStyle(.red)
      }
      HStack {
        Button("默认参数") { apply([:]) }
        Spacer()
        Button("取消") { dismiss() }
        Button("比较结果") { submit() }.keyboardShortcut(.defaultAction)
      }
    }.padding(24).frame(width: 400).onAppear {
      let current = custom[section] as? [String: Any] ?? [:]
      for k in keys {
        values[k] = String(describing: current[k] ?? parameters[k] ?? "")
      }
      anchor = current["anchor"] as? String ?? ""
    }
  }

  func submit() {
    var input = [String: Any]()
    for k in keys {
      guard let s = values[k], let d = Double(s), d.isFinite, d > 0 else {
        error = "参数须为正数"
        return
      }
      if [
        "slope_flat_pct", "breakout_vol_ratio", "low_multiple", "high_multiple", "test_pct",
        "value_area",
      ].contains(k) {
        if k == "value_area", d > 1 {
          error = "价值区占比须在 0 到 1 之间"
          return
        }
        input[k] = d
      } else {
        guard let n = Int(s), n <= 10000 else {
          error = "窗口与档数须为 1 至 10000 的整数"
          return
        }
        input[k] = n
      }
    }
    if !anchor.isEmpty {
      input["anchor"] = anchor
    }
    apply([section: input])
  }
}

struct SettingsPane: View {
  @EnvironmentObject var m: Model
  @ViewState var s = J()
  @ViewState var windBusy = false
  @ViewState var windResult = ""
  @ViewState var tab = "工作区"
  @ViewState var config = ""
  @ViewState var error = ""
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Text("设置与数据").font(.title2.bold())
        Spacer()
        Button("完成") { m.sheet = "" }
      }
      Picker("设置", selection: $tab) {
        ForEach(["工作区", "配置", "数据调用", "数据比对"], id: \.self) { Text($0).tag($0) }
      }.pickerStyle(.segmented).labelsHidden()
      switch tab {
      case "工作区":
        Text("当前工作目录").font(.headline)
        Text(s["root"].string).textSelection(.enabled)
        HStack {
          Button("在 Finder 中显示") {
            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: s["root"].string)
          }
          Button("选择工作目录…") {
            if let url = chooseDirectory("选择 Fourier 工作目录") {
              m.sheet = ""
              Task { await m.start(root: url.path) }
            }
          }.disabled(!m.busy.isEmpty)
        }
        Divider()
        Picker("股价涨跌配色", selection: Binding(
          get: { m.home["ui"]["red_up"].flag },
          set: { red in Task {
            if await m.act("quote_colors", ["red_up": red]) {
              do { s = try await m.call("settings"); config = s["config"].string }
              catch { self.error = error.localizedDescription }
            }
          } }
        )) {
          Text("绿涨红跌").tag(false)
          Text("红涨绿跌").tag(true)
        }.pickerStyle(.segmented).disabled(m.home["readonly"].flag)
        Divider()
        Text("行情数据库").font(.headline)
        Text(s["database"].string).textSelection(.enabled)
        Text("数据库和笔记目录可在配置中分别指定。").foregroundStyle(.secondary)
      case "配置":
        ConfigPane()
      case "数据调用":
        HStack {
          Button("连接本机 Wind 并验证行情") {
            windBusy = true
            windResult = "正在连接本机 Wind。若 Wind 显示登录窗口，请在窗口中完成认证。"
            Task {
              do {
                windResult = try await m.call("wind_probe")["message"].string
                s = try await m.call("settings")
              } catch { windResult = error.localizedDescription }
              windBusy = false
            }
          }.disabled(windBusy || m.home["readonly"].flag)
          if windBusy { ProgressView().controlSize(.small) }
        }
        if !windResult.isEmpty { Text(windResult).textSelection(.enabled) }
        ForEach(s["calendars"].array.map(\.string), id: \.self) { Text($0).foregroundStyle(.orange) }
        if !s["source_health"].array.isEmpty {
          DisclosureGroup("数据源最近检查") {
            ForEach(s["source_health"].array, id: \.healthEndpoint) { item in
              HStack {
                Image(systemName: item["ok"].flag ? "checkmark.circle" : "exclamationmark.triangle")
                Text(item.healthEndpoint)
                Spacer()
                Text(item["message"].string).foregroundStyle(.secondary)
              }.font(.caption)
            }
          }
        }
        Text("近期数据源调用").font(.headline)
        if s["usage"].array.isEmpty {
          Text("暂无调用记录。").foregroundStyle(.secondary)
        }
        ScrollView {
          ForEach(Array(s["usage"].array.enumerated()), id: \.offset) { _, v in
            HStack {
              Text(v["source"].string).bold()
              Text(v["endpoint"].string)
              Spacer()
              Text(
                v.numberText("calls", 0) + " 次 · " + v.numberText("total", 0) + " 行 · "
                  + v.numberText("failures", 0) + " 次失败")
            }.padding(.vertical, 5)
            Divider()
          }
        }
      default:
        ScrollView {
          if s["reports"].array.isEmpty {
            Text("暂无数据源切换或历史修订。")
          }
          ForEach(Array(s["reports"].array.enumerated()), id: \.offset) { _, r in
            VStack(alignment: .leading) {
              Text(r["instrument_id"].string + " · " + r["reason"].string).bold()
              Text(r["report"].string)
              Text(r["ts"].string).font(.caption)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Divider()
          }
        }
      }
      if !error.isEmpty {
        Text(error).foregroundStyle(.red)
      }
      Spacer(minLength: 0)
    // One size for every tab, so switching tabs does not resize the sheet; content sits at the top.
    }.padding(23).frame(width: 900, height: 660, alignment: .topLeading).task {
      do {
        s = try await m.call("settings")
        config = s["config"].string
      } catch { self.error = error.localizedDescription }
    }
  }
}

private extension J { var healthEndpoint: String { self["endpoint"].string } }
