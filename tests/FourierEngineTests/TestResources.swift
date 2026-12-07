import Foundation

/// The source tree, and a folder laid out like the app bundle's Resources: tamon.toml at the top,
/// engine/, calendars/ and market-data/ linked to their copies under Resources/.
enum TestResources {
  static let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()

  static let url: URL = {
    let fm = FileManager.default
    let folder = fm.temporaryDirectory.appendingPathComponent("fourier-resources-" + UUID().uuidString)
    try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
    for (name, source) in [
      ("tamon.toml", "tamon.toml"), ("engine", "Resources/engine"), ("calendars", "Resources/calendars"),
      ("market-data", "Resources/market-data"),
    ] {
      try? fm.createSymbolicLink(
        at: folder.appendingPathComponent(name), withDestinationURL: project.appendingPathComponent(source))
    }
    return folder
  }()
}
