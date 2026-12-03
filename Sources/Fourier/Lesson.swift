import SwiftUI
import WebKit

/// 指标学习: an illustrated page bundled under Resources/learn. The page receives the
/// workspace's colours and method parameters, so its drawings follow tamon.toml.
struct LessonView: View {
  @EnvironmentObject var m: Model
  let key: String
  var body: some View {
    LessonWeb(key: key, config: config) { m.showLesson($0) }
      .id(key + "|" + config)
  }

  var config: String {
    let obj: [String: Any] = ["ui": m.home["ui"].object, "params": m.home["params"].object]
    guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]) else {
      return "{}"
    }
    return String(decoding: data, as: UTF8.self)
  }
}

struct LessonWeb: NSViewRepresentable {
  let key: String
  let config: String
  let open: (String) -> Void

  func makeCoordinator() -> Coordinator { Coordinator(open: open) }

  func makeNSView(context: Context) -> WKWebView {
    let scripts = WKUserContentController()
    scripts.addUserScript(
      WKUserScript(
        source: "window.FOURIER=" + config + ";", injectionTime: .atDocumentStart,
        forMainFrameOnly: true))
    let setup = WKWebViewConfiguration()
    setup.userContentController = scripts
    let web = WKWebView(frame: .zero, configuration: setup)
    web.navigationDelegate = context.coordinator
    web.allowsMagnification = true
    if let folder = Bundle.main.resourceURL?.appendingPathComponent("learn") {
      web.loadFileURL(folder.appendingPathComponent(key + ".html"), allowingReadAccessTo: folder)
    }
    return web
  }

  func updateNSView(_ web: WKWebView, context: Context) {
    context.coordinator.open = open
  }

  /// fourier://<lesson> links switch lessons; web links open in the default browser.
  @MainActor final class Coordinator: NSObject, WKNavigationDelegate {
    var open: (String) -> Void
    init(open: @escaping (String) -> Void) {
      self.open = open
    }

    func webView(
      _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
      decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
      guard let url = action.request.url else { return decisionHandler(.allow) }
      if url.scheme == "fourier" {
        open(url.host ?? "")
        return decisionHandler(.cancel)
      }
      if url.isFileURL { return decisionHandler(.allow) }
      if action.navigationType == .linkActivated { NSWorkspace.shared.open(url) }
      decisionHandler(.cancel)
    }
  }
}
