import CryptoKit
import Foundation
import zlib

/// Python and Swift store ordinary JSON in zlib streams in the existing result_json column.
enum StudyCacheCodec {
    static func pack(_ json: Any) throws -> Data {
        let raw = try JSONSerialization.data(withJSONObject: json)
        var length = compressBound(uLong(raw.count))
        var encoded = Data(count: Int(length))
        let code = encoded.withUnsafeMutableBytes { dst in
            raw.withUnsafeBytes { src in
                compress2(dst.bindMemory(to: UInt8.self).baseAddress, &length,
                          src.bindMemory(to: UInt8.self).baseAddress, uLong(raw.count), Z_BEST_SPEED)
            }
        }
        guard code == Z_OK else { throw EngineFailure("指标缓存压缩失败") }
        encoded.count = Int(length)
        return encoded
    }

    static func unpack(_ blob: Data) throws -> StoreRow {
        let data: Data = try blob.withUnsafeBytes { src in
            var stream = z_stream()
            guard inflateInit_(&stream, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
                throw EngineFailure("指标缓存解压失败")
            }
            defer { inflateEnd(&stream) }
            stream.next_in = UnsafeMutablePointer(mutating: src.bindMemory(to: UInt8.self).baseAddress)
            guard let inputLength = uInt(exactly: src.count) else { throw EngineFailure("指标缓存过大") }
            stream.avail_in = inputLength
            var output = Data()
            var chunk = [UInt8](repeating: 0, count: 65_536)
            while true {
                let code = chunk.withUnsafeMutableBufferPointer { dest in
                    stream.next_out = dest.baseAddress
                    stream.avail_out = uInt(dest.count)
                    return inflate(&stream, Z_NO_FLUSH)
                }
                output.append(contentsOf: chunk.prefix(chunk.count - Int(stream.avail_out)))
                if code == Z_STREAM_END { return output }
                guard code == Z_OK else { throw EngineFailure("指标缓存格式错误") }
            }
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? StoreRow else { throw EngineFailure("指标缓存缺少对象") }
        return json
    }
}

extension NativeStore {
    func version(_ id: String) throws -> String {
        try mutex.withLock {
            let instrument = try inst(id)
            guard let benchmark = instrument["bench_id"] as? String else { throw EngineFailure("缺少基准指数") }
            let b = try inst(benchmark)
            let state = try state(id)
            let current = try liveBar(id), bench = try liveBar(benchmark)
            let selected = config.filter { ["stage", "trend", "avwap", "profile", "chan", "levels", "playbook", "sync"].contains($0.key) }
            let data = try JSONSerialization.data(withJSONObject: selected, options: [.sortedKeys])
            let hash = SHA256.hash(data: data).prefix(10).map { String(format: "%02x", $0) }.joined()
            let live = [current, bench].flatMap { row in ["date", "close", "quote_time"].map { row?[$0] ?? "" } }
            let parts: [Any] = live + [state["last_bar_date"] ?? "", state["last_factor_value"] ?? "", "studies-swift-5",
                                       instrument["revision"] ?? 0, benchmark, b["revision"] ?? 0, hash]
            return parts.map { $0 is NSNull ? "None" : String(describing: $0) }.joined(separator: "|")
        }
    }

    func cached(_ id: String, version: String, method: String? = nil) throws -> StoreRow? {
        if let method {
            guard let blob = try one("SELECT result_json FROM analysis_cache WHERE instrument_id=? AND method=? AND data_version=? AND params_hash='default'",
                                     [id, method, version])["result_json"] as? Data else { return nil }
            return try StudyCacheCodec.unpack(blob)
        }
        guard let text = try one("SELECT body FROM overview_cache WHERE instrument_id=? AND version=?", [id, version])["body"] as? String else { return nil }
        return try JSONSerialization.jsonObject(with: Data(text.utf8)) as? StoreRow
    }

    /// Called before assembling a live snapshot. The previous history row can have a Python version.
    func signalEvents(_ id: String, method: String, version: String, points: [StoreRow], date: String) throws -> [StoreRow] {
        guard !readonly, !date.isEmpty, try liveBar(id) == nil else { return [] }
        let previous = try one("SELECT version,bsp_json,events FROM chan_bsp_history WHERE instrument_id=? AND timeframe=? ORDER BY rowid DESC LIMIT 1",
                               [id, method])
        guard !previous.isEmpty else { return [] }
        func decode(_ field: String) throws -> [StoreRow] {
            guard let text = previous[field] as? String else { return [] }
            return try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [StoreRow] ?? []
        }
        if previous["version"] as? String == version { return try decode("events") }
        return ChanStudy.pointChanges(try decode("bsp_json"), points, asOf: date)
    }

    func saveCache(_ id: String, version: String, methods: [String: StoreRow], snapshot: StoreRow) throws {
        guard !readonly else { return }
        let prepared = try methods.map { (key: $0.key, result: $0.value, blob: try StudyCacheCodec.pack($0.value)) }
        func text(_ value: Any) throws -> String {
            String(decoding: try JSONSerialization.data(withJSONObject: value), as: UTF8.self)
        }
        let body = try text(snapshot)
        try transaction {
            guard try self.version(id) == version else { return }
            let saveSignals = (snapshot["last"] as? String)?.isEmpty == false && snapshot["provisional"] as? StoreRow == nil
            for (method, result, blob) in prepared {
                try execute("""
                    INSERT INTO analysis_cache VALUES(?,?,?,?,?,?,CURRENT_TIMESTAMP)
                    ON CONFLICT(instrument_id,method,timeframe,params_hash) DO UPDATE SET
                    data_version=excluded.data_version,result_json=excluded.result_json,computed_at=CURRENT_TIMESTAMP
                    """, [id, method, result["timeframe"] ?? "", "default", version, blob])
                if saveSignals && (method == "chan_d" || method == "chan_w") {
                    try execute("INSERT OR IGNORE INTO chan_bsp_history(instrument_id,timeframe,version,bsp_json,events) VALUES(?,?,?,?,?)",
                                [id, method, version, try text(result["points"] ?? []), try text(result["events"] ?? [])])
                }
            }
            try execute("""
                INSERT INTO overview_cache VALUES(?,?,?) ON CONFLICT(instrument_id) DO UPDATE SET version=excluded.version,body=excluded.body
                """, [id, version, body])
        }
    }
}
