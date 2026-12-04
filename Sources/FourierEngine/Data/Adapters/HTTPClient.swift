import Foundation

protocol HTTPClient: Sendable {
  func send(_ request: URLRequest) async throws -> (Data, Int)
}

final class URLSessionClient: HTTPClient {
  private let session: URLSession
  init() {
    let cfg = URLSessionConfiguration.ephemeral
    cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
    cfg.urlCache = nil
    session = URLSession(configuration: cfg)
  }
  func send(_ request: URLRequest) async throws -> (Data, Int) {
    let (data, response) = try await session.data(for: request)
    guard let status = (response as? HTTPURLResponse)?.statusCode else {
      throw EngineFailure("无效的 HTTP 响应")
    }
    return (data, status)
  }
}

struct HTTPStatusError: LocalizedError {
  let status: Int
  var errorDescription: String? { "HTTP " + String(status) }
}

struct MarketRequest {
  let client: any HTTPClient
  let timeout: TimeInterval
  var defaultHeaders: [String: String] = [:]
  let audit:
    (_ endpoint: String, _ rows: Int, _ ok: Bool, _ message: String, _ fields: Int) throws -> Void

  func read<T>(
    _ endpoint: String, _ url: String, params: [String: String] = [:], fields: Int,
    method: String = "GET", body: Data? = nil, headers: [String: String] = [:],
    accepted: Set<Int> = [], decode: (Data) throws -> (T, Int)
  ) async throws -> T {
    do {
      guard var parts = URLComponents(string: url) else { throw EngineFailure("无效的数据源地址") }
      parts.queryItems =
        params.isEmpty ? nil : params.sorted(by: { $0.key < $1.key }).map(URLQueryItem.init)
      guard let target = parts.url else { throw EngineFailure("无效的数据源地址") }
      var req = URLRequest(
        url: target, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
      req.httpMethod = method
      req.httpBody = body
      for (key, value) in defaultHeaders.merging(headers, uniquingKeysWith: { _, custom in custom })
      { req.setValue(value, forHTTPHeaderField: key) }
      let (bytes, status) = try await client.send(req)
      guard (200..<300).contains(status) || accepted.contains(status) else {
        throw HTTPStatusError(status: status)
      }
      let (value, count) = try decode(bytes)
      try audit(endpoint, count, true, "", fields)
      return value
    } catch {
      let message = (error as? URLError)?.code == .timedOut ? "取数超时" : error.localizedDescription
      try audit(endpoint, 0, false, message, fields)
      throw error
    }
  }
}
