import SwiftUI

/// ⌘K: type a code or a name, ↑ / ↓ to choose, Return to open the asset.
struct QuickOpen: View {
  @EnvironmentObject var m: Model
  @ViewState private var query = ""
  @ViewState private var selected = 0
  @FocusState private var focused: Bool

  var matches: [J] {
    let q = query.trimmingCharacters(in: .whitespaces).lowercased()
    let rows = m.rows.filter { !$0["archived"].flag }
    guard !q.isEmpty else { return rows }
    return rows.filter { r in
      [r.selfID, r["name"].string, r["group_name"].string].contains { $0.lowercased().contains(q) }
    }
  }

  var body: some View {
    let list = Array(matches.prefix(30))
    VStack(alignment: .leading, spacing: 10) {
      TextField("输入代码或名称，回车打开", text: $query)
        .textFieldStyle(.roundedBorder).font(.title3).focused($focused)
        .onSubmit { open(list) }
        .onChange(of: query) { selected = 0 }
        .onKeyPress(.downArrow) {
          selected = min(selected + 1, max(0, list.count - 1))
          return .handled
        }
        .onKeyPress(.upArrow) {
          selected = max(0, selected - 1)
          return .handled
        }
        .onKeyPress(.escape) {
          m.sheet = ""
          return .handled
        }
      ScrollViewReader { proxy in
        ScrollView {
          VStack(spacing: 0) {
            ForEach(Array(list.enumerated()), id: \.element.selfID) { n, r in
              Button {
                selected = n
                open(list)
              } label: {
                HStack {
                  Text(r.text("name", r.selfID)).lineLimit(1)
                  Spacer()
                  Text(r["group_name"].string).font(.caption).foregroundStyle(.secondary)
                  Text(r.selfID).font(.caption.monospaced()).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(n == selected ? m.accent.opacity(0.15) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
              }
              .buttonStyle(.plain).id(n)
            }
            if list.isEmpty {
              Text("没有匹配的资产").foregroundStyle(.secondary).padding()
            }
          }
        }
        .frame(height: 300)
        .onChange(of: selected) { proxy.scrollTo(selected) }
      }
      Text("↑ ↓ 选择 · 回车打开 · esc 关闭").font(.caption).foregroundStyle(.secondary)
    }
    .padding(16).frame(width: 460)
    .onAppear { focused = true }
  }

  func open(_ list: [J]) {
    guard selected < list.count else { return }
    let row = list[selected]
    m.sheet = ""
    Task { await m.open(row.selfID, inGroup: row["group_name"].string) }
  }
}
