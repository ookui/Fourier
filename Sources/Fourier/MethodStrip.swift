import SwiftUI

/// Wraps the methods into additional rows in a narrow window.
private struct MethodRows: Layout {
  private func arrange(_ width: CGFloat, _ views: Subviews) -> ([CGPoint], CGSize) {
    var points = [CGPoint]()
    var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
    for view in views {
      let size = view.sizeThatFits(.unspecified)
      if x > 0 && x + size.width > width {
        x = 0
        y += rowHeight + 5
        rowHeight = 0
      }
      points.append(CGPoint(x: x, y: y))
      widest = max(widest, x + size.width)
      x += size.width + 5
      rowHeight = max(rowHeight, size.height)
    }
    return (points, CGSize(width: widest, height: y + rowHeight))
  }
  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let size = arrange(proposal.width ?? .infinity, subviews).1
    return CGSize(width: proposal.width ?? size.width, height: size.height)
  }
  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    for (view, p) in zip(subviews, arrange(bounds.width, subviews).0) {
      view.place(at: CGPoint(x: bounds.minX + p.x, y: bounds.minY + p.y), anchor: .topLeading, proposal: .unspecified)
    }
  }
}

struct MethodStrip: View {
  @EnvironmentObject var model: Model
  @ViewState private var hovered: String?
  var body: some View {
    MethodRows {
      ForEach(methods, id: \.self) { key in
        let selected = model.selectedMethods.contains(key)
        let active = selected && model.method == key
        Button { model.toggleMethod(key) } label: {
          Text(titles[key] ?? key).font(.system(size: 12, weight: selected ? .semibold : .medium))
            .padding(.horizontal, 10).padding(.vertical, 6)
            .foregroundStyle(active ? .white : model.accent)
            .background(active ? model.accent.opacity(hovered == key ? 0.82 : 1) : model.accent.opacity(hovered == key ? 0.19 : selected ? 0.12 : 0.04),
                        in: RoundedRectangle(cornerRadius: 5))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(model.accent.opacity(selected ? 0.85 : 0.18), lineWidth: 1))
        }.buttonStyle(.plain).fixedSize().onHover { inside in
          if inside { hovered = key } else if hovered == key { hovered = nil }
        }.accessibilityAddTraits(selected ? .isSelected : [])
         .help(active ? "右栏正在显示此方法" : selected ? "点击取消此方法的叠加" : "显示此方法的图层与结论")
      }
    }
  }
}
