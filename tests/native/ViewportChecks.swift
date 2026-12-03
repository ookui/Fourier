import Foundation
@main enum ViewportChecks {
  static func main() {
    var view = ChartViewport()
    view.reset(total: 1000, preset: 200)
    precondition(view.range == 800..<1000)
    view.zoom(by: 0.5, at: 0.3, minimum: 8)
    precondition(view.range == 830..<930)
    view.pan(byFraction: 0.5)
    precondition(view.range == 780..<880)
    view.pan(byFraction: 100)
    precondition(view.range == 0..<100)
    view.pan(byFraction: -100)
    precondition(view.range == 900..<1000)
    view.resize(total: 1001)
    precondition(view.range == 901..<1001)
    view.zoom(by: 100, at: 0.5, minimum: 8)
    precondition(view.range == 0..<1001)
    view.resize(total: 7)
    view.zoom(by: 0.01, at: 0.9, minimum: 8)
    precondition(view.range == 0..<7)
    view.reset(total: 0, preset: 0)
    precondition(view.range.isEmpty)
    print("Viewport checks passed")
  }
}
