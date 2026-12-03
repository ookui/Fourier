import Foundation

/// Floating-point coordinates retain small trackpad movements between rendered bars.
struct ChartViewport {
  private(set) var first = 0.0
  private(set) var span = 0.0
  private(set) var total = 0

  var range: Range<Int> {
    let size = min(total, max(0, Int(span.rounded())))
    let left = min(total - size, max(0, Int(first.rounded())))
    return left..<(left + size)
  }

  mutating func reset(total: Int, preset: Int, focus: Int? = nil) {
    self.total = total
    span = Double(preset > 0 ? min(preset, total) : total)
    first = focus.map { Double($0) + 0.5 - span / 2 } ?? (Double(total) - span)
    clamp()
  }

  /// Shows bars `from..<to`, used to restore a date window on another series.
  mutating func show(total: Int, from: Int, to: Int) {
    self.total = total
    span = Double(max(0, min(total, to) - max(0, from)))
    first = Double(max(0, from))
    clamp()
  }

  mutating func resize(total newTotal: Int) {
    let atEnd = range.upperBound == total
    let showedAll = span == Double(total)
    total = newTotal
    span = showedAll ? Double(total) : min(span, Double(total))
    if atEnd { first = Double(total) - span }
    clamp()
  }

  mutating func zoom(by scale: Double, at fraction: Double, minimum: Int) {
    guard total > 0, scale.isFinite, scale > 0 else { return }
    let anchor = min(1, max(0, fraction))
    let newSpan = min(Double(total), max(Double(minimum), span * scale))
    first += (span - newSpan) * anchor
    span = newSpan
    clamp()
  }

  mutating func pan(byFraction fraction: Double) {
    first -= fraction * span
    clamp()
  }

  mutating func center(on index: Int) {
    first = Double(index) + 0.5 - span / 2
    clamp()
  }

  private mutating func clamp() { first = max(0, min(first, Double(total) - span)) }
}
