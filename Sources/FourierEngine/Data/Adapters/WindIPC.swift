import Darwin
import Foundation

/// Owns one SDK worker. A caller can interrupt a vendor call from another thread.
final class WindProcessChannel: @unchecked Sendable {
  private final class Request {
    let token: UInt64
    let ready = DispatchSemaphore(value: 0)
    var result: Result<[String: Any], Error>?

    init(_ token: UInt64) { self.token = token }
  }

  private final class Worker {
    let process: Process
    let input: FileHandle
    let reader: DispatchSourceRead
    let writer = DispatchQueue(label: "fourier.wind.write")
    let generation: UInt64

    init(_ process: Process, input: FileHandle, reader: DispatchSourceRead, generation: UInt64) {
      self.process = process
      self.input = input
      self.reader = reader
      self.generation = generation
    }
  }

  private let executable: URL
  private let lock = NSLock()
  private let slot = DispatchSemaphore(value: 1)
  private var worker: Worker?
  private var pending: Request?
  private var closed = false
  private var generation: UInt64 = 0
  private var sequence: UInt64 = 0

  init(executable: URL) { self.executable = executable }

  deinit { close() }

  var isRunning: Bool {
    lock.withLock { worker?.process.isRunning == true }
  }

  func call(_ op: String, _ args: [String: Any], until deadline: DispatchTime) throws -> [String:
    Any]
  {
    let timedOut = EngineFailure("Wind \(op) 请求超时")
    guard slot.wait(timeout: deadline) == .success else { throw timedOut }
    defer { slot.signal() }

    let request = try lock.withLock { () throws -> Request in
      guard !closed else { throw EngineFailure("Wind 会话已关闭") }
      guard DispatchTime.now() < deadline else { throw timedOut }
      if worker?.process.isRunning == false { discardLocked(EngineFailure("Wind SDK 进程已退出")) }
      sequence &+= 1
      let request = Request(sequence)
      var packet = args
      packet["token"] = request.token
      packet["op"] = op
      var bytes = try JSONSerialization.data(withJSONObject: packet)
      bytes.append(10)
      let line = bytes
      let current = try worker ?? launchLocked()
      pending = request
      current.writer.async { [weak self] in
        do { try current.input.write(contentsOf: line) } catch {
          self?.failed(current.generation, EngineFailure("Wind SDK 请求管道已关闭"))
        }
      }
      return request
    }

    _ = request.ready.wait(timeout: deadline)
    return try lock.withLock {
      if let result = request.result { return try result.get() }
      discardLocked(timedOut)
      throw timedOut
    }
  }

  func close() {
    lock.withLock {
      closed = true
      discardLocked(EngineFailure("Wind 会话已关闭"))
    }
  }

  func reset() {
    lock.withLock { discardLocked(EngineFailure("Wind 会话已重置")) }
  }

  private func discardLocked(_ error: Error) {
    if let current = worker {
      worker = nil
      current.reader.cancel()
      if current.process.isRunning { _ = kill(current.process.processIdentifier, SIGKILL) }
      current.writer.async { try? current.input.close() }
    }
    completeLocked(.failure(error))
  }

  private func completeLocked(_ result: Result<[String: Any], Error>) {
    guard let request = pending else { return }
    pending = nil
    request.result = result
    request.ready.signal()
  }

  private func failed(_ generation: UInt64, _ error: Error) {
    lock.withLock {
      guard worker?.generation == generation else { return }
      discardLocked(error)
    }
  }

  private func received(_ generation: UInt64, _ row: [String: Any]) {
    lock.withLock {
      guard worker?.generation == generation, let request = pending,
        let token = row["token"] as? NSNumber, token.uint64Value == request.token
      else { return }
      if let message = row["error"] as? String {
        completeLocked(.failure(EngineFailure(message)))
      } else if let data = row["data"] as? [String: Any] {
        if let message = data["error"] as? String {
          completeLocked(.failure(EngineFailure(message)))
        } else {
          completeLocked(.success(data))
        }
      } else {
        completeLocked(.failure(EngineFailure("Wind SDK 返回格式错误")))
      }
    }
  }

  private func launchLocked() throws -> Worker {
    let process = Process()
    process.executableURL = executable
    process.arguments = ["--wind-worker"]
    let stdin = Pipe()
    let stdout = Pipe()
    process.standardInput = stdin
    process.standardOutput = stdout
    process.standardError = FileHandle.nullDevice
    let input = stdin.fileHandleForWriting
    let output = stdout.fileHandleForReading
    let fd = output.fileDescriptor
    guard fcntl(input.fileDescriptor, F_SETNOSIGPIPE, 1) != -1,
      fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK) != -1
    else {
      throw EngineFailure("无法配置 Wind SDK 子进程管道")
    }
    generation &+= 1
    let instance = generation
    let queue = DispatchQueue(label: "fourier.wind.read.\(instance)")
    let reader = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
    let stream = WindReplyStream(file: fd)
    let drain: @Sendable () -> Void = { [weak self] in
      let open = stream.readAvailable { self?.received(instance, $0) }
      if !open { self?.failed(instance, EngineFailure("Wind SDK 进程已退出")) }
    }
    reader.setEventHandler(handler: drain)
    reader.setCancelHandler { try? output.close() }
    process.terminationHandler = { [weak self] _ in
      // Process exit can be reported before DispatchSource delivers the final reply.
      queue.async { [weak self] in
        guard !reader.isCancelled else { return }
        drain()
        self?.failed(instance, EngineFailure("Wind SDK 进程已退出"))
      }
    }
    do { try process.run() } catch {
      reader.cancel()
      reader.resume()
      throw EngineFailure("无法启动 Wind SDK 子进程：\(error.localizedDescription)")
    }
    let current = Worker(process, input: input, reader: reader, generation: instance)
    worker = current
    reader.resume()
    return current
  }
}

/// Handles split UTF-8/JSON writes. Vendor diagnostics can share stdout and may have very long lines.
private final class WindReplyStream: @unchecked Sendable {
  private let fd: Int32
  private let prefix = Data("FOURIER_REPLY=".utf8)
  private var line = Data()
  private var skipping = false
  private var buffer = [UInt8](repeating: 0, count: 65_536)

  init(file: Int32) { fd = file }

  func readAvailable(_ deliver: ([String: Any]) -> Void) -> Bool {
    while true {
      let count = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
      if count < 0 && errno == EINTR { continue }
      if count < 0 { return errno == EAGAIN || errno == EWOULDBLOCK }
      if count == 0 { return false }
      var chunk = buffer.prefix(count)
      while !chunk.isEmpty {
        let newline = chunk.firstIndex(of: 10)
        let end = newline ?? chunk.endIndex
        if !skipping {
          line.append(contentsOf: chunk[..<end])
          if !line.prefix(prefix.count).elementsEqual(prefix.prefix(line.count)) {
            skipping = true
            line = Data()
          }
        }
        guard let newline else { break }
        if !skipping, line.starts(with: prefix),
          let row = (try? JSONSerialization.jsonObject(with: line.dropFirst(prefix.count)))
            as? [String: Any]
        {
          deliver(row)
        }
        line = Data()
        skipping = false
        chunk = chunk.suffix(from: newline + 1)
      }
    }
  }
}
