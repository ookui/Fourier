import FourierEngine
import AppKit
import SwiftUI

/// 设置与数据 → 配置: tamon.toml as labelled blocks. The engine supplies the blocks
/// (engine/config_form.py); saving rewrites only the edited keys and keeps comments.
struct ConfigPane: View {
  @EnvironmentObject var m: Model
  @ViewState var form = J()
  @ViewState var block = "sources"
  /// Unsaved values keyed by "section|key". Numbers are kept as the typed text.
  @ViewState var edits = [String: Any]()
  @ViewState var raw = ""
  @ViewState var error = ""
  @ViewState var saving = false

  var groups: [J] { form["blocks"].array }
  var current: J {
    groups.flatMap { $0["blocks"].array }.first { $0["id"].string == block } ?? J()
  }
  var readonly: Bool { m.home["readonly"].flag }

  var body: some View {
    HStack(alignment: .top, spacing: 0) {
      sidebar.frame(width: 190)
      Divider()
      VStack(alignment: .leading, spacing: 0) {
        if block == "raw" { rawEditor } else { ScrollView { detail.padding(.trailing, 6) } }
        Divider().padding(.top, 8)
        footer.padding(.top, 10)
      }.padding(.leading, 18)
    }
    .task {
      do {
        form = try await m.call("config_form")
        raw = try await m.call("settings")["config"].string
      } catch { self.error = error.localizedDescription }
    }
  }

  // MARK: block list

  var sidebar: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 2) {
        ForEach(groups.indices, id: \.self) { gi in
          Text(groups[gi]["group"].string).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            .padding(.leading, 8).padding(.top, gi == 0 ? 2 : 12).padding(.bottom, 3)
          ForEach(groups[gi]["blocks"].array, id: \.selfID) { b in
            row(b["id"].string, b["title"].string, b["icon"].string, pending(b))
          }
        }
        Text("高级").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
          .padding(.leading, 8).padding(.top, 12).padding(.bottom, 3)
        row("raw", "文本编辑", "doc.plaintext", 0)
      }.padding(.trailing, 8)
    }
  }

  func row(_ id: String, _ title: String, _ icon: String, _ count: Int) -> some View {
    Button {
      block = id
    } label: {
      HStack(spacing: 7) {
        Image(systemName: icon).frame(width: 18)
        Text(title).lineLimit(1)
        Spacer()
        if count > 0 {
          Text("\(count)").font(.caption2.weight(.bold)).foregroundStyle(.white)
            .padding(.horizontal, 5).background(m.accent, in: Capsule())
        }
      }.padding(.horizontal, 8).padding(.vertical, 6).contentShape(Rectangle())
    }.buttonStyle(.plain)
      .background(block == id ? m.accent.opacity(0.13) : .clear, in: RoundedRectangle(cornerRadius: 6))
      .foregroundStyle(block == id ? m.accent : .primary)
  }

  func pending(_ b: J) -> Int {
    b["fields"].array.filter { edits[fid($0)] != nil && !same($0) }.count
  }

  // MARK: one block

  var detail: some View {
    let b = current
    return VStack(alignment: .leading, spacing: 14) {
      HStack(alignment: .firstTextBaseline) {
        Text(b["title"].string).font(.title3.bold())
        Spacer()
        if !b["lesson"].string.isEmpty {
          Button {
            m.sheet = ""
            m.showLesson(b["lesson"].string)
          } label: {
            Label("打开图解", systemImage: "graduationcap")
          }.buttonStyle(.borderless)
        }
        Button("恢复本块默认") {
          for f in b["fields"].array { edits[fid(f)] = f["default"].raw }
        }.buttonStyle(.borderless).disabled(readonly)
      }
      if !b["note"].string.isEmpty {
        Text(b["note"].string).font(.callout).foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
      VStack(alignment: .leading, spacing: 0) {
        ForEach(b["fields"].array, id: \.fieldKey) { f in
          field(f).padding(.vertical, 9).frame(maxWidth: .infinity, alignment: .leading)
          Divider()
        }
      }
    }.disabled(readonly)
  }

  func field(_ f: J) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(alignment: .center, spacing: 10) {
        HStack(spacing: 5) {
          if edits[fid(f)] != nil, !same(f) {
            Circle().fill(m.accent).frame(width: 6, height: 6).help("未保存的修改")
          }
          Text(f["label"].string)
        }.frame(width: 150, alignment: .leading)
        control(f)
        if !f["unit"].string.isEmpty {
          Text(f["unit"].string).foregroundStyle(.secondary)
        }
        Spacer(minLength: 6)
        if !isDefault(f), f["kind"].string != "multi" {
          Button {
            edits[fid(f)] = f["default"].raw
          } label: {
            Text("默认 " + show(f, f["default"].raw)).font(.caption)
          }.buttonStyle(.borderless).help("恢复为默认值")
        }
      }
      if !f["help"].string.isEmpty {
        Text(f["help"].string).font(.caption).foregroundStyle(.secondary).padding(.leading, 160)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }

  @ViewBuilder func control(_ f: J) -> some View {
    let id = fid(f)
    switch f["kind"].string {
    case "int", "float":
      TextField("", text: Binding(
        get: { (edits[id] as? String) ?? show(f, f["value"].raw) },
        set: { edits[id] = $0 }
      )).textFieldStyle(.roundedBorder).frame(width: 110).multilineTextAlignment(.trailing)
    case "bool":
      Toggle("", isOn: Binding(
        get: { (value(f) as? NSNumber)?.boolValue ?? (value(f) as? Bool) ?? false },
        set: { edits[id] = $0 }
      )).toggleStyle(.switch).labelsHidden()
    case "choice", "order":
      let options = f["options"].array
      Picker("", selection: Binding(
        get: { options.firstIndex { key($0["value"].raw) == key(value(f)) } ?? -1 },
        set: { if $0 >= 0 { edits[id] = options[$0]["value"].raw } }
      )) {
        if !options.contains(where: { key($0["value"].raw) == key(value(f)) }) {
          Text(show(f, value(f))).tag(-1)
        }
        ForEach(options.indices, id: \.self) { i in Text(options[i]["label"].string).tag(i) }
      }.labelsHidden().pickerStyle(.menu).frame(width: 250)
    case "multi":
      let chosen = (value(f) as? [Any] ?? []).map { "\($0)" }
      LazyVGrid(columns: Array(repeating: GridItem(.fixed(150), alignment: .leading), count: 3), alignment: .leading, spacing: 6) {
        ForEach(f["options"].array, id: \.optionValue) { o in
          let v = o["value"].string
          Toggle(o["label"].string, isOn: Binding(
            get: { chosen.contains(v) },
            set: { on in
              let order = f["options"].array.map(\.optionValue)
              var next = Set(chosen)
              if on { next.insert(v) } else { next.remove(v) }
              edits[id] = order.filter { next.contains($0) }
            }
          )).toggleStyle(.checkbox)
        }
      }.frame(width: 462, alignment: .leading)
    case "start":
      let text = value(f) as? String ?? ""
      HStack(spacing: 10) {
        Picker("", selection: Binding(
          get: { text.isEmpty ? 0 : 1 },
          set: { edits[id] = $0 == 0 ? "" : (text.isEmpty ? "2008-01-01" : text) }
        )) {
          Text("最早可得").tag(0)
          Text("指定日期").tag(1)
        }.labelsHidden().pickerStyle(.segmented).frame(width: 170)
        if !text.isEmpty {
          DatePicker("", selection: Binding(
            get: { Self.day.date(from: text) ?? Date() },
            set: { edits[id] = Self.day.string(from: $0) }
          ), displayedComponents: .date).labelsHidden().datePickerStyle(.field).frame(width: 130)
        }
      }
    case "date":
      DatePicker("", selection: Binding(
        get: { Self.day.date(from: value(f) as? String ?? "") ?? Date() },
        set: { edits[id] = Self.day.string(from: $0) }
      ), displayedComponents: .date).labelsHidden().datePickerStyle(.field).frame(width: 130)
    case "color":
      let hex = value(f) as? String ?? "#000000"
      HStack(spacing: 8) {
        ColorPicker("", selection: Binding(
          get: { Color(hex: hex) },
          set: { edits[id] = Self.hex($0) }
        ), supportsOpacity: false).labelsHidden()
        TextField("", text: Binding(
          get: { hex },
          set: { edits[id] = $0 }
        )).textFieldStyle(.roundedBorder).font(.body.monospaced()).frame(width: 90)
      }
    case "path":
      HStack(spacing: 6) {
        TextField("", text: Binding(
          get: { value(f) as? String ?? "" },
          set: { edits[id] = $0 }
        )).textFieldStyle(.roundedBorder).frame(minWidth: 220)
        Button("选择…") {
          if let url = chooseDirectory(f["label"].string) { edits[id] = url.path }
        }
      }
    default:
      TextField("", text: Binding(
        get: { value(f) as? String ?? "" },
        set: { edits[id] = $0 }
      )).textFieldStyle(.roundedBorder).frame(width: 220)
    }
  }

  // MARK: raw text and saving

  var rawEditor: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("tamon.toml").font(.headline.monospaced())
      Text("表单未覆盖的项目（交易日历、图表区间、调色板等）在这里修改。保存时同样会校验。")
        .font(.caption).foregroundStyle(.secondary)
      TextEditor(text: $raw).font(.system(.caption, design: .monospaced))
        .border(.secondary.opacity(0.2))
    }
  }

  var footer: some View {
    HStack {
      if !error.isEmpty {
        Text(error).foregroundStyle(.red).font(.callout).lineLimit(2)
      } else if block != "raw" {
        Text(edits.isEmpty ? "修改后保存，工作区会按新配置重新打开。" : "\(changedCount) 项未保存")
          .font(.callout).foregroundStyle(.secondary)
      }
      Spacer()
      if block != "raw" {
        Button("放弃修改") {
          edits = [:]
          error = ""
        }.disabled(edits.isEmpty)
      }
      Button("保存并重新打开工作区") { Task { await save() } }
        .keyboardShortcut(.defaultAction)
        .disabled(readonly || saving || !m.busy.isEmpty || (block != "raw" && changedCount == 0))
    }
  }

  var changedCount: Int {
    groups.flatMap { $0["blocks"].array }.flatMap { $0["fields"].array }
      .filter { edits[fid($0)] != nil && !same($0) }.count
  }

  func save() async {
    error = ""
    saving = true
    defer { saving = false }
    do {
      if block == "raw" {
        _ = try await m.call("config", ["text": raw])
      } else {
        var changes = [[String: Any]]()
        for g in groups {
          for b in g["blocks"].array {
            for f in b["fields"].array where edits[fid(f)] != nil && !same(f) {
              changes.append(["section": f["section"].string, "key": f["key"].string, "value": try typed(f)])
            }
          }
        }
        _ = try await m.call("config_update", ["changes": changes])
      }
      m.sheet = ""
      await m.start(restart: true)
    } catch { self.error = error.localizedDescription }
  }

  /// Converts typed text to a number of the field's kind.
  func typed(_ f: J) throws -> Any {
    let v = value(f)
    guard let text = v as? String, ["int", "float"].contains(f["kind"].string) else { return v }
    let s = text.trimmingCharacters(in: .whitespaces)
    if f["kind"].string == "int" {
      guard let n = Int(s) else { throw EngineFailure(f["label"].string + " 须为整数") }
      return n
    }
    guard let d = Double(s), d.isFinite else { throw EngineFailure(f["label"].string + " 须为数字") }
    return d
  }

  // MARK: helpers

  func fid(_ f: J) -> String { f["section"].string + "|" + f["key"].string }
  func value(_ f: J) -> Any { edits[fid(f)] ?? f["value"].raw }

  /// The edit equals the saved value.
  func same(_ f: J) -> Bool {
    guard let e = edits[fid(f)] else { return true }
    if let s = e as? String, ["int", "float"].contains(f["kind"].string) {
      return Double(s.trimmingCharacters(in: .whitespaces)) == f["value"].number
    }
    return key(e) == key(f["value"].raw)
  }

  func isDefault(_ f: J) -> Bool {
    let v = value(f)
    if let s = v as? String, ["int", "float"].contains(f["kind"].string) {
      return Double(s.trimmingCharacters(in: .whitespaces)) == f["default"].number
    }
    return key(v) == key(f["default"].raw)
  }

  func key(_ any: Any) -> String {
    if let n = any as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue ? "true" : "false" }
    if let b = any as? Bool { return b ? "true" : "false" }
    if let n = any as? NSNumber { return n.stringValue }
    if let a = any as? [Any] { return a.map { key($0) }.joined(separator: ",") }
    if let s = any as? String { return s.lowercased() }
    return ""
  }

  func show(_ f: J, _ any: Any) -> String {
    switch f["kind"].string {
    case "int": return (any as? NSNumber).map { String($0.intValue) } ?? "\(any)"
    case "float": return (any as? NSNumber).map { String(format: "%g", $0.doubleValue) } ?? "\(any)"
    case "choice", "order":
      return f["options"].array.first { key($0["value"].raw) == key(any) }?["label"].string ?? key(any)
    case "multi": return (any as? [Any] ?? []).map { "\($0)" }.joined(separator: ",")
    case "bool": return key(any) == "true" ? "开" : "关"
    case "start": return (any as? String ?? "").isEmpty ? "最早可得" : any as? String ?? ""
    default: return any as? String ?? ""
    }
  }

  static let day: DateFormatter = {
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd"
    f.locale = Locale(identifier: "en_US_POSIX")
    f.timeZone = TimeZone(identifier: "UTC")
    return f
  }()

  static func hex(_ c: Color) -> String {
    guard let s = NSColor(c).usingColorSpace(.sRGB) else { return "#000000" }
    let r = Int((s.redComponent * 255).rounded()), g = Int((s.greenComponent * 255).rounded()),
      b = Int((s.blueComponent * 255).rounded())
    return String(format: "#%02X%02X%02X", r, g, b)
  }
}

extension J {
  var fieldKey: String { self["section"].string + "|" + self["key"].string }
  var optionValue: String { self["value"].string }
}
