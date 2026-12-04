import Foundation

/// A single private pipe to the previous release’s calculation process. Responses can arrive out of order.
public final class PythonEngine: Engine, @unchecked Sendable {
  let process = Process()
  private let input = Pipe(), output = Pipe()
  private let lock = NSLock()
  private var pending = [String: CheckedContinuation<JSONValue, Error>]()
  private var stopped = false
  public init(root: String, resources base: URL) throws {
    process.executableURL = base.appendingPathComponent("python/bin/python3.12")
    process.arguments = [
      "-B", base.appendingPathComponent("engine/server.py").path, root, "live",
    ]
    process.environment = ProcessInfo.processInfo.environment.merging([
      "PYTHONDONTWRITEBYTECODE": "1", "PYTHONNOUSERSITE": "1", "PYTHONUNBUFFERED": "1",
    ]) { _, b in b }
    process.standardInput = input
    process.standardOutput = output
    try process.run()
    let reader = output.fileHandleForReading
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      var buffer = Data()
      while true {
        let data = reader.availableData
        if data.isEmpty {
          self?.failAll()
          return
        }
        buffer.append(data)
        while let nl = buffer.firstIndex(of: 10) {
          let line = buffer[..<nl]
          buffer.removeSubrange(...nl)
          if let item = try? JSONSerialization.jsonObject(with: line) as? [String: Any] {
            self?.receive(item)
          }
        }
      }
    }
  }

  private func receive(_ row: [String: Any]) {
    lock.lock()
    let c = pending.removeValue(forKey: row["token"] as? String ?? "")
    lock.unlock()
    if let error = row["error"] as? String {
      c?.resume(throwing: EngineFailure(error))
    } else {
      c?.resume(returning: JSONValue(parsed: row["data"] ?? NSNull()))
    }
  }

  private func failAll() {
    lock.lock()
    stopped = true
    let calls = Array(pending.values)
    pending.removeAll()
    lock.unlock()
    for c in calls {
      c.resume(throwing: EngineFailure("本地计算进程已退出。"))
    }
  }

  var alive: Bool {
    lock.lock()
    defer { lock.unlock() }
    return !stopped && process.isRunning
  }

  public func stop() {
    try? input.fileHandleForWriting.close()
    if process.isRunning {
      process.terminate()
    }
    failAll()
  }

  public func handle(op: String, args: JSONValue) async throws -> JSONValue {
    let token = UUID().uuidString
    var line = try JSONSerialization.data(withJSONObject: ["op": op, "args": args.raw, "token": token])
    line.append(10)
    return try await withCheckedThrowingContinuation { cont in
      lock.lock()
      if stopped {
        lock.unlock()
        cont.resume(throwing: EngineFailure("工作区已关闭"))
        return
      }
      pending[token] = cont
      do {
        try input.fileHandleForWriting.write(contentsOf: line)
        lock.unlock()
      } catch {
        pending.removeValue(forKey: token)
        lock.unlock()
        cont.resume(throwing: error)
      }
    }
  }
}

