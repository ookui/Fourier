import Darwin
import Foundation

/// One process owns the vendor session. A blocked vendor call can be killed independently.
public enum WindWorker {
    typealias Call = @convention(c) (UnsafePointer<CChar>) -> UnsafeMutablePointer<CChar>?

    public static func run(frameworks: URL) {
        let parent = getppid()
        let monitor = DispatchSource.makeProcessSource(identifier: parent, eventMask: .exit, queue: .global())
        monitor.setEventHandler { _exit(0) }
        monitor.resume()
        let handle = dlopen(frameworks.appendingPathComponent("FourierWindBridge.dylib").path, RTLD_NOW | RTLD_LOCAL)
        let call = handle.flatMap { dlsym($0, "FourierWindRequest") }.map { unsafeBitCast($0, to: Call.self) }
        var presenter: UnsafeMutableRawPointer?
        while let line = readLine() {
            autoreleasepool {
                var reply: [String: Any] = [:]
                do {
                    let req = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] ?? [:]
                    reply["token"] = req["token"]
                    guard let call else { throw EngineFailure("无法加载本机 Wind C++ SDK，请检查 Wind API 安装位置。") }
                    if req["op"] as? String == "start", req["present"] as? Bool == true {
                        if presenter == nil { presenter = dlopen(frameworks.appendingPathComponent("FourierWindLogin.dylib").path, RTLD_NOW) }
                        if let presenter, let symbol = dlsym(presenter, "FourierPresentWindLogin") {
                            unsafeBitCast(symbol, to: (@convention(c) () -> Void).self)()
                        }
                    }
                    guard let result = line.withCString(call) else { throw EngineFailure("Wind SDK 无响应") }
                    defer { free(result) }
                    reply["data"] = try JSONSerialization.jsonObject(with: Data(bytes: result, count: strlen(result)))
                } catch { reply["error"] = error.localizedDescription }
                if let encoded = try? JSONSerialization.data(withJSONObject: reply) {
                    FileHandle.standardOutput.write(Data("FOURIER_REPLY=".utf8) + encoded + Data([10]))
                }
            }
        }
        withExtendedLifetime(monitor) {}
    }
}
