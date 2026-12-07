import Darwin
import Foundation
import SQLite3

typealias StoreRow = [String: Any]

/// One serialized connection per workspace. Swift and Python use the same advisory lock.
final class NativeStore: @unchecked Sendable {
    let root: URL
    let resources: URL
    let path: URL
    let catalog: NativeSymbols
    let training: Bool
    private var configuration: StoreRow
    var config: StoreRow {
        get { mutex.withLock { configuration } }
        set { mutex.withLock { configuration = newValue } }
    }
    private(set) var readonly = false
    private(set) var warning = ""
    let mutex = NSRecursiveLock()
    private var lockFD: Int32 = -1
    private var db: OpaquePointer?
    private var transactionDepth = 0

    init(root: URL, resources: URL, config: StoreRow, training: Bool = false) throws {
        // Foundation preserves /var as an alias. Python Path.resolve and the workspace
        // JSON contract expose the underlying physical path (including /private/var).
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        guard let resolved = realpath(root.path, nil) else { throw EngineFailure(String(cString: strerror(errno))) }
        self.root = URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
        free(resolved)
        self.resources = resources
        self.configuration = config
        self.training = training
        self.catalog = try NativeSymbols(resources: resources)
        guard let paths = config["paths"] as? StoreRow,
              let dataDir = paths["data_dir"] as? String, let filename = paths["database"] as? String else {
            throw EngineFailure("缺少工作区数据库路径")
        }
        let directory = Self.resolve(dataDir, relativeTo: self.root)
        path = Self.resolve(filename, relativeTo: directory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let lockPath = path.deletingPathExtension().appendingPathExtension("lock")
        lockFD = Darwin.open(lockPath.path, O_WRONLY | O_CREAT | O_CLOEXEC, 0o644)
        guard lockFD >= 0 else { throw EngineFailure(String(cString: strerror(errno))) }
        do {
            if flock(lockFD, LOCK_EX | LOCK_NB) != 0 {
                guard errno == EWOULDBLOCK else { throw EngineFailure(String(cString: strerror(errno))) }
                readonly = true
                warning = "另一个 Fourier 实例正在使用此库，当前以只读方式打开。"
            }
            try openDB()
            do {
                let result = try one("PRAGMA integrity_check")["integrity_check"] as? String
                guard result == "ok" else { throw EngineFailure(result ?? "无法读取校验结果") }
            } catch {
                sqlite3_close_v2(db)
                db = nil
                readonly = true
                warning = "数据库完整性检查失败，已切换只读：" + error.localizedDescription
                try openDB()
                return
            }
            if !readonly {
                _ = try rows("PRAGMA journal_mode=DELETE")
                let schema = try String(contentsOf: resources.appendingPathComponent("engine/schema.sql"), encoding: .utf8)
                try transaction {
                    try script(schema)
                    for id in benchmarks where try one("SELECT id FROM instruments WHERE id=?", [id]).isEmpty {
                        _ = try add(id, group: "指数")
                    }
                    if training { try seedCases() } else {
                        try adoptCases()
                        try rebaseIndices()
                    }
                }
                try recordStartup()
            }
        } catch {
            close()
            throw error
        }
    }

    /// Indices that measure themselves move to the configured broader benchmark. Revision is bumped
    /// so cached analyses recompute against it.
    private func rebaseIndices() throws {
        guard let broad = defaultBenchmarks["IDX"], !broad.isEmpty else { return }
        _ = try execute("""
            UPDATE instruments SET bench_id=?,revision=revision+1
            WHERE market='IDX' AND bench_id=id AND id<>?
            """, [broad, broad])
    }

    private func recordStartup() throws {
        let directory = root.appendingPathComponent("logs", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("fourier.log")
        if !FileManager.default.fileExists(atPath: file.path) {
            _ = FileManager.default.createFile(atPath: file.path, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        let json = try JSONSerialization.data(withJSONObject: config["chan"] ?? StoreRow(), options: [.sortedKeys])
        let message = Date().ISO8601Format() + " chan.py " + String(decoding: json, as: UTF8.self) + "\n"
        try handle.write(contentsOf: Data(message.utf8))
    }

    deinit { close() }

    static func resolve(_ value: String, relativeTo base: URL) -> URL {
        let expanded = (value as NSString).expandingTildeInPath
        return expanded.hasPrefix("/") ? URL(fileURLWithPath: expanded) : base.appendingPathComponent(expanded)
    }

    private func openDB() throws {
        let flags = readonly ? SQLITE_OPEN_READONLY : (SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)
        let result = sqlite3_open_v2(path.path, &db, flags | SQLITE_OPEN_FULLMUTEX, nil)
        guard result == SQLITE_OK else { throw sqlError() }
        sqlite3_busy_timeout(db, 20_000)
    }

    func close() {
        mutex.withLock {
            if let db { sqlite3_close_v2(db); self.db = nil }
            if lockFD >= 0 { Darwin.close(lockFD); lockFD = -1 }
        }
    }

    func writeable() throws {
        try mutex.withLock {
            guard db != nil else { throw EngineFailure("工作区已关闭") }
            guard !readonly else { throw EngineFailure(warning) }
        }
    }

    private func sqlError() -> EngineFailure {
        EngineFailure(db.map { String(cString: sqlite3_errmsg($0)) } ?? "工作区已关闭")
    }

    private func script(_ sql: String) throws {
        guard let db else { throw sqlError() }
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw sqlError() }
    }

    func transaction<T>(_ body: () throws -> T) throws -> T {
        try mutex.withLock {
            try writeable()
            let level = transactionDepth
            try script(level == 0 ? "BEGIN IMMEDIATE" : "SAVEPOINT nested_\(level)")
            transactionDepth += 1
            defer { transactionDepth -= 1 }
            do {
                let result = try body()
                try script(level == 0 ? "COMMIT" : "RELEASE nested_\(level)")
                return result
            } catch {
                try? script(level == 0 ? "ROLLBACK" : "ROLLBACK TO nested_\(level); RELEASE nested_\(level)")
                throw error
            }
        }
    }

    private func bind(_ args: [Any], to stmt: OpaquePointer) throws {
        guard sqlite3_bind_parameter_count(stmt) == args.count else { throw EngineFailure("SQLite 参数个数不符") }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (offset, value) in args.enumerated() {
            let i = Int32(offset + 1)
            let code: Int32
            switch value {
            case is NSNull: code = sqlite3_bind_null(stmt, i)
            case let s as String:
                code = s.utf8CString.withUnsafeBufferPointer { sqlite3_bind_text(stmt, i, $0.baseAddress, Int32($0.count - 1), transient) }
            case let data as Data:
                code = data.withUnsafeBytes { sqlite3_bind_blob64(stmt, i, $0.baseAddress, UInt64($0.count), transient) }
            case let n as NSNumber:
                switch String(cString: n.objCType) {
                case "f", "d": code = sqlite3_bind_double(stmt, i, n.doubleValue)
                default: code = sqlite3_bind_int64(stmt, i, n.int64Value)
                }
            default: throw EngineFailure("不支持的 SQLite 参数：" + String(describing: type(of: value)))
            }
            guard code == SQLITE_OK else { throw sqlError() }
        }
    }

    private func statement<T>(_ sql: String, _ body: (OpaquePointer) throws -> T) throws -> T {
        try mutex.withLock {
            guard let db else { throw sqlError() }
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { throw sqlError() }
            defer { sqlite3_finalize(stmt) }
            return try body(stmt)
        }
    }

    @discardableResult
    func execute(_ sql: String, _ args: [Any] = []) throws -> Int {
        try writeable()
        return try statement(sql) { stmt in
            try bind(args, to: stmt)
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw sqlError() }
            return Int(sqlite3_changes(db))
        }
    }

    func executeMany<S: Sequence>(_ sql: String, _ rows: S) throws where S.Element == [Any] {
        try writeable()
        try statement(sql) { stmt in
            for args in rows {
                try bind(args, to: stmt)
                guard sqlite3_step(stmt) == SQLITE_DONE else { throw sqlError() }
                sqlite3_reset(stmt)
            }
        }
    }

    private func iterate<T>(_ sql: String, _ args: [Any], transform: (OpaquePointer) throws -> T) throws -> [T] {
        try statement(sql) { stmt in
            try bind(args, to: stmt)
            var result: [T] = []
            while true {
                switch sqlite3_step(stmt) {
                case SQLITE_ROW: result.append(try transform(stmt))
                case SQLITE_DONE: return result
                default: throw sqlError()
                }
            }
        }
    }

    func rows(_ sql: String, _ args: [Any] = []) throws -> [StoreRow] {
        var names = [String]()
        return try iterate(sql, args) { stmt in
            if names.isEmpty { names = (0..<sqlite3_column_count(stmt)).map { String(cString: sqlite3_column_name(stmt, $0)) } }
            var row: StoreRow = [:]
            for (offset, name) in names.enumerated() {
                let i = Int32(offset)
                switch sqlite3_column_type(stmt, i) {
                case SQLITE_INTEGER: row[name] = Int(sqlite3_column_int64(stmt, i))
                case SQLITE_FLOAT: row[name] = sqlite3_column_double(stmt, i)
                case SQLITE_TEXT:
                    let bytes = UnsafeBufferPointer(start: sqlite3_column_text(stmt, i), count: Int(sqlite3_column_bytes(stmt, i)))
                    row[name] = String(decoding: bytes, as: UTF8.self)
                case SQLITE_BLOB:
                    if let bytes = sqlite3_column_blob(stmt, i) { row[name] = Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, i))) }
                    else { row[name] = Data() }
                default: row[name] = NSNull()
                }
            }
            return row
        }
    }

    func one(_ sql: String, _ args: [Any] = []) throws -> StoreRow { try rows(sql, args).first ?? [:] }

    func inst(_ id: String) throws -> StoreRow {
        let row = try one("SELECT * FROM instruments WHERE id=?", [id])
        guard !row.isEmpty else { throw EngineFailure("找不到该资产") }
        return row
    }

    func state(_ id: String) throws -> StoreRow { try one("SELECT * FROM sync_state WHERE instrument_id=?", [id]) }

    func liveBar(_ id: String) throws -> StoreRow? {
        if readonly, try one("SELECT 1 FROM sqlite_master WHERE type='table' AND name='live_bars'").isEmpty { return nil }
        let row = try one("""
            SELECT b.* FROM live_bars b LEFT JOIN sync_state s ON b.instrument_id=s.instrument_id
            WHERE b.instrument_id=? AND b.date>coalesce(s.last_bar_date,'')
            """, [id])
        return row.isEmpty ? nil : row
    }

    func provisional(_ id: String) throws -> StoreRow? {
        guard let row = try liveBar(id) else { return nil }
        let quote = row["quote_time"] as? String
        return ["date": row["date"] ?? NSNull(), "close": row["close"] ?? NSNull(), "source": row["source"] ?? NSNull(),
                "time": quote?.isEmpty == false ? quote! : row["fetched_at"] ?? NSNull()]
    }

    func frame(_ id: String, asOf: String? = nil, includeLive: Bool = false) throws -> [Candle] {
        try mutex.withLock {
            let sql = """
                SELECT b.date,b.open,b.high,b.low,b.close,b.volume,f.factor FROM bars_daily b
                JOIN instruments i ON b.instrument_id=i.id AND b.gen=i.gen
                JOIN adj_factors f ON f.instrument_id=i.id AND f.gen=i.gen AND f.date=b.date
                WHERE i.id=? AND b.date<=? ORDER BY b.date
                """
            var frame = try iterate(sql, [id, asOf ?? "9999-12-31"]) { stmt in
                Candle(day: String(cString: sqlite3_column_text(stmt, 0)), open: sqlite3_column_double(stmt, 1),
                       high: sqlite3_column_double(stmt, 2), low: sqlite3_column_double(stmt, 3),
                       close: sqlite3_column_double(stmt, 4), volume: sqlite3_column_double(stmt, 5), factor: sqlite3_column_double(stmt, 6))
            }
            if includeLive, asOf == nil, let last = frame.last, let row = try liveBar(id),
               let day = row["date"] as? String, let open = row["open"] as? Double, let high = row["high"] as? Double,
               let low = row["low"] as? Double, let close = row["close"] as? Double, let volume = row["volume"] as? Double {
                frame.append(Candle(day: day, open: open, high: high, low: low, close: close, volume: volume, factor: last.factor))
            }
            return frame
        }
    }

    func usage(_ source: String, _ id: String, _ endpoint: String, _ count: Int, _ ok: Bool,
               _ message: String = "", _ fields: Int = 0) throws {
        try execute("INSERT INTO source_usage(source,instrument_id,endpoint,fields,rows,ok,message) VALUES(?,?,?,?,?,?,?)",
                    [source, id, endpoint, fields, count, ok, message])
    }
}
