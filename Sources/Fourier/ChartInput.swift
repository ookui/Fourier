import AppKit
import SwiftUI

struct ChartInput: NSViewRepresentable {
  var zoom: (Double, Double) -> Void
  var pan: (Double) -> Void
  var hover: (CGPoint?) -> Void
  var pick: (CGFloat) -> Void
  /// ↑ / ↓ while the chart has keyboard focus: +1 zooms in, -1 zooms out. Returns false to pass the key on.
  var step: (Int) -> Bool = { _ in false }
  /// The crosshair is on: the pointer becomes a crosshair; otherwise an open hand for dragging.
  var crosshair = false
  /// Picking a date (anchor mode) always uses the crosshair pointer.
  var picking = false
  /// ⇧-drag measures instead of panning: start and current point.
  var measure: (CGPoint, CGPoint) -> Void = { _, _ in }

  func makeNSView(context: Context) -> Surface { Surface(input: self) }
  func updateNSView(_ view: Surface, context: Context) { view.input = self }

  final class Surface: NSView {
    var input: ChartInput {
      didSet {
        guard oldValue.crosshair != input.crosshair || oldValue.picking != input.picking else { return }
        window?.invalidateCursorRects(for: self)
        if !dragged, let window, bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil)) {
          restingCursor.set()
        }
      }
    }
    private var tracking: NSTrackingArea?
    private var start: CGPoint?
    private var lastX: CGFloat = 0
    private var dragged = false
    private var measuring = false
    override var isFlipped: Bool { true }

    init(input: ChartInput) {
      self.input = input
      super.init(frame: .zero)
    }
    required init?(coder: NSCoder) { nil }
    override func updateTrackingAreas() {
      super.updateTrackingAreas()
      if let tracking { removeTrackingArea(tracking) }
      let area = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect,
        .mouseEnteredAndExited, .mouseMoved], owner: self)
      addTrackingArea(area)
      tracking = area
    }
    private func point(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }
    /// Pointer while the mouse is up: open hand by default, crosshair when the crosshair or date picking is on.
    private var restingCursor: NSCursor { input.crosshair || input.picking ? .crosshair : .openHand }
    override func resetCursorRects() {
      addCursorRect(bounds, cursor: restingCursor)
    }
    override func mouseEntered(with event: NSEvent) {
      restingCursor.set()
      input.hover(point(event))
    }
    override func mouseMoved(with event: NSEvent) {
      restingCursor.set()
      input.hover(point(event))
    }
    override func mouseExited(with event: NSEvent) { input.hover(nil) }
    override var acceptsFirstResponder: Bool { true }
    override func keyDown(with event: NSEvent) {
      let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
      if flags.isEmpty, event.keyCode == 126, input.step(1) { return }
      if flags.isEmpty, event.keyCode == 125, input.step(-1) { return }
      super.keyDown(with: event)
    }
    override func mouseDown(with event: NSEvent) {
      window?.makeFirstResponder(self)
      let p = point(event)
      start = p
      lastX = p.x
      dragged = false
      measuring = event.modifierFlags.contains(.shift)
      if measuring {
        NSCursor.crosshair.set()
        input.measure(p, p)
      } else if !input.crosshair && !input.picking {
        NSCursor.closedHand.set()
      }
    }
    override func mouseDragged(with event: NSEvent) {
      guard let start else { return }
      let p = point(event)
      if measuring {
        input.measure(start, p)
        input.hover(p)
        return
      }
      guard dragged || hypot(p.x - start.x, p.y - start.y) >= 3 else { return }
      dragged = true
      NSCursor.closedHand.set()
      input.pan((p.x - lastX) / max(1, bounds.width))
      lastX = p.x
      input.hover(p)
    }
    override func mouseUp(with event: NSEvent) {
      if measuring {
        // The ruler stays on the chart; the next plain click clears it.
        measuring = false
        start = nil
        dragged = false
        restingCursor.set()
        return
      }
      let p = point(event)
      if start != nil, !dragged, bounds.contains(p) { input.pick(p.x) }
      start = nil
      dragged = false
      restingCursor.set()
    }
    override func scrollWheel(with event: NSEvent) {
      if event.hasPreciseScrollingDeltas, abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) {
        input.pan(event.scrollingDeltaX / max(1, bounds.width))
      } else {
        let sensitivity = event.hasPreciseScrollingDeltas ? 0.015 : 0.15
        let power = max(-2, min(2, -event.scrollingDeltaY * sensitivity))
        input.zoom(exp(power), point(event).x / max(1, bounds.width))
      }
    }
    override func magnify(with event: NSEvent) {
      input.zoom(1 / max(0.1, 1 + event.magnification), point(event).x / max(1, bounds.width))
    }
  }
}
