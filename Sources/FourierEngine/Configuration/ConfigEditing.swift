import Foundation

extension NativeConfig {
    private static func stringLiteral(_ value: String) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self)
    }

    /// Match a section, then only replace the selected scalar keys. Configuration files also contain
    /// comments and arbitrary user tables, which must survive a save through the form.
    private static func edit(_ text: String, section: String, changes: [(String, String)], ui: Bool = false) throws -> String {
        let source = ui || !text.hasSuffix("\n") ? text + "\n" : text
        let sectionName = NSRegularExpression.escapedPattern(for: section)
        let pattern = #"(?m)^\[\#(sectionName)\][^\n]*\n(?:[^\[\n][^\n]*\n|\n)*"#
        let re = try NSRegularExpression(pattern: pattern)
        let ns = source as NSString
        func trimEnd(_ s: String, _ set: CharacterSet) -> String {
            String(String.UnicodeScalarView(s.unicodeScalars.reversed().drop(while: set.contains).reversed()))
        }
        guard let found = re.firstMatch(in: source, range: NSRange(location: 0, length: ns.length)) else {
            return trimEnd(text, .whitespacesAndNewlines) + "\n\n[\(section)]\n" +
                changes.map { "\($0) = \($1)\n" }.joined()
        }
        var body = ns.substring(with: found.range)
        for (key, value) in changes {
            let keyName = NSRegularExpression.escapedPattern(for: key)
            // A hash inside a TOML string belongs to its value. A real inline comment
            // can start immediately after a value or have leading whitespace.
            let pattern = ##"(?m)^([ \t]*\##(keyName)[ \t]*=[ \t]*)((?:"(?:\\.|[^"\\])*"|'[^']*'|[^"'#\n])*?)([ \t]*#[^\n]*)?$"##
            let re = try NSRegularExpression(pattern: pattern)
            let current = body as NSString
            if let m = re.firstMatch(in: body, range: NSRange(location: 0, length: current.length)) {
                let prefix = current.substring(with: m.range(at: 1))
                let comment = m.range(at: 3).location == NSNotFound ? "" : current.substring(with: m.range(at: 3))
                body = current.replacingCharacters(in: m.range, with: prefix + value + comment)
            } else {
                let stripped = trimEnd(body, ui ? .whitespacesAndNewlines : CharacterSet(charactersIn: "\n"))
                let remaining = ui ? "" : String(body.dropFirst(stripped.count + 1))
                body = stripped + "\n\(key) = \(value)\n" + remaining
            }
        }
        let tail = NSMaxRange(found.range)
        let original = text as NSString
        return ns.substring(to: found.range.location) + body + (tail < original.length ? original.substring(from: tail) : "")
    }

    func migrated(_ text: String, _ parsed: Table) throws -> String {
        let ui = parsed["ui"] as? Table ?? [:]
        let version = (ui["palette_version"] ?? 1) as? Int
        guard let version, (1...3).contains(version), let template = defaults["ui"] as? Table else { return text }
        var old: [(String, String)] = []
        if version == 1 {
            old = [("accent","#176B73"),("background","#F5F6F3"),("ink","#21323C"),
                   ("positive","#147E88"),("negative","#974B42"),("caution","#B0751E")]
            if ui["up_color"] as? String == "#d23f31", ui["down_color"] as? String == "#1a9a5b" {
                old += [("up_color","#d23f31"), ("down_color","#1a9a5b")]
            }
        } else if version == 2 {
            old = [("background","#E0EDF4"), ("sidebar","#DAE4F3")]
        }
        var changes: [(String, String)] = []
        for (key, prior) in old where ui[key] as? String == prior {
            if let new = template[key] as? String { changes.append((key, try Self.stringLiteral(new))) }
        }
        if ui["icon_colors"] as? [String] == ["#FFFFFF","#E39A0B","#10A08E","#E2506B"],
           let colors = template["icon_colors"] as? [String] {
            changes.append(("icon_colors", "[" + (try colors.map(Self.stringLiteral)).joined(separator: ", ") + "]"))
        }
        if ui["icon_style"] as? String == "ribbon", let new = template["icon_style"] as? String {
            changes.append(("icon_style", try Self.stringLiteral(new)))
        }
        changes.append(("palette_version", String(template["palette_version"] as? Int ?? 4)))
        return try Self.edit(text, section: "ui", changes: changes, ui: true)
    }

    func quoteColors(root: URL, redUp: Any) throws {
        try editLock.withLock {
            guard Self.isBool(redUp), let red = redUp as? Bool else { throw EngineFailure("无效的涨跌配色") }
            try save(root, Self.edit(text(root: root), section: "ui", changes: [("red_up", red ? "true" : "false")], ui: true))
        }
    }

    private var sourceOptions: [Table] {
        let names = [("wind", "Wind"), ("akshare", "AkShare"), ("yfinance", "Yahoo")]
        var groups: [[(String,String)]] = [[]], results: [Table] = []
        for _ in names {
            groups = groups.flatMap { selected in
                names.filter { name in !selected.contains(where: { $0.0 == name.0 }) }.map { selected + [$0] }
            }
            results += groups.map { ["value": $0.map(\.0), "label": $0.map(\.1).joined(separator: " → ")] }
        }
        return results
    }

    func form(_ cfg: Table) -> [Table] {
        let orders = sourceOptions
        let indices = symbols.indexOrder.compactMap { key -> Table? in
            guard let name = symbols.indices[key]?[4] else { return nil }
            return ["value": "IDX:" + key, "label": "\(name)（\(key)）"]
        }
        return formSchema.map { group in
            var group = group
            group["blocks"] = (group["blocks"] as? [Table] ?? []).map { block in
                var block = block
                block["fields"] = (block["fields"] as? [Table] ?? []).map { field in
                    var field = field
                    let section = field["section"] as? String ?? block["section"] as? String ?? ""
                    let key = field["key"] as? String ?? ""
                    let kind = field["kind"] as? String ?? "int"
                    field["section"] = section
                    field["kind"] = kind
                    field["unit"] = field["unit"] ?? ""
                    field["help"] = field["help"] ?? ""
                    field["options"] = kind == "order" ? orders : (block["id"] as? String == "benchmarks" ? indices : field["options"] ?? NSNull())
                    for (name, source) in [("value", cfg), ("default", defaults)] {
                        let value = Self.get(source, section, key) ?? NSNull()
                        if kind == "multi" {
                            field[name] = (value as? String ?? "").split(separator: ",")
                                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                        } else { field[name] = value }
                    }
                    return field
                }
                return block
            }
            return group
        }
    }

    private static func literal(_ value: Any, kind: String) throws -> String {
        if kind == "bool" || isBool(value) {
            guard isBool(value), let v = value as? Bool else { throw EngineFailure("开关须为是或否") }
            return v ? "true" : "false"
        }
        switch kind {
        case "int":
            guard let number = value as? NSNumber else { throw EngineFailure("须为整数") }
            if isInt(value) { return number.stringValue }
            guard let exact = Int(exactly: number.doubleValue) else { throw EngineFailure("须为整数") }
            return String(exact)
        case "float":
            guard let n = value as? NSNumber else { throw EngineFailure("须为数字") }
            return String(n.doubleValue)
        case "order":
            guard let order = value as? [String], !order.isEmpty else { throw EngineFailure("至少选择一个数据源") }
            return "[" + (try order.map(stringLiteral)).joined(separator: ", ") + "]"
        case "multi":
            guard let values = value as? [String], !values.isEmpty else { throw EngineFailure("至少选择一类买卖点") }
            return try stringLiteral(values.joined(separator: ","))
        default:
            guard let text = value as? String else { throw EngineFailure("须为文本") }
            return try stringLiteral(text)
        }
    }

    func update(root: URL, changes: [Table]) throws {
        try editLock.withLock {
            var kinds: [String: String] = [:]
            for group in formSchema {
                for block in group["blocks"] as? [Table] ?? [] {
                    for f in block["fields"] as? [Table] ?? [] {
                        let section = f["section"] as? String ?? block["section"] as? String ?? ""
                        kinds[section + "." + (f["key"] as? String ?? "")] = f["kind"] as? String ?? "int"
                    }
                }
            }
            var sections: [String] = [], updates: [String: [(String, String)]] = [:]
            for change in changes {
                let section = change["section"] as? String ?? "", key = change["key"] as? String ?? ""
                guard let kind = kinds[section + "." + key] else { throw EngineFailure("未知配置项 " + section + "." + key) }
                if updates[section] == nil { sections.append(section) }
                updates[section, default: []].append((key, try Self.literal(change["value"] ?? NSNull(), kind: kind)))
            }
            var updated = try text(root: root)
            for section in sections { updated = try Self.edit(updated, section: section, changes: updates[section]!) }
            try save(root, updated)
        }
    }
}
