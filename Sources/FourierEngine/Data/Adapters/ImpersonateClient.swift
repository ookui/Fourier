import CurlTransport
import Foundation

actor ImpersonateClient: HTTPClient {
  let library: URL
  private var handle: OpaquePointer?
  init(library: URL) { self.library = library }
  deinit { fourier_curl_close(handle) }
  func send(_ request: URLRequest) async throws -> (Data, Int) {
    guard let url = request.url else { throw EngineFailure("无效的数据源地址") }
    var message = [CChar](repeating: 0, count: 512)
    if handle == nil { handle = fourier_curl_open(library.path, &message, message.count) }
    guard let handle else {
      throw EngineFailure("curl-impersonate 加载失败：" + String(cString: message))
    }
    // Preserve the matching browser headers provided by the impersonation profile.
    let headers = (request.allHTTPHeaderFields ?? [:]).filter {
      $0.key.lowercased() != "user-agent"
    }
    .map { $0.key + ": " + $0.value }.joined(separator: "\n")
    var bytes: UnsafeMutablePointer<UInt8>?
    var length = 0
    var status = 0
    let rc = (request.httpBody ?? Data()).withUnsafeBytes { body in
      fourier_curl_send(
        handle, url.absoluteString, request.httpMethod ?? "GET", headers,
        body.bindMemory(to: CChar.self).baseAddress, body.count,
        Int(request.timeoutInterval * 1000), &bytes, &length, &status, &message, message.count)
    }
    guard rc == 0 else { throw EngineFailure(String(cString: message)) }
    defer { free(bytes) }
    return (bytes.map { Data(bytes: $0, count: length) } ?? Data(), status)
  }
}
