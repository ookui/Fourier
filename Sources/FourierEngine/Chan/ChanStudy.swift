// Adapted from chan.py, 7d123abd085e00a2949667d5fe6abfe4f6c934d7.
// Copyright (c) 2022 Memos. MIT License (Resources/licenses/chan.py-LICENSE).
import Foundation

enum ChanStudy {
    static func run(_ candles: [Candle], timeframe: String, params: StudyRow) throws -> StudyRow {
        let daily = timeframe == "D"
        var r = StudyResult("chan_" + timeframe.lowercased(), timeframe, params: params)
        let window = daily ? params.studyInt("daily_window") : candles.count
        let bars = candles.suffix(max(0,window)).filter { $0.day > "1980-01-01" }
        guard let closing = bars.last?.close else { return r.json }
        if params["trigger_step"] as? Bool == true {
            // The existing batch entry point never steps CChan in this mode.
            throw EngineFailure("Length of values (0) does not match length of index (\(bars.count))")
        }
        let kinds = params.studyString("bs_type").components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard !kinds.isEmpty, kinds.allSatisfy(["1","1p","2","2s","3a","3b"].contains) else {
            throw EngineFailure("AssertionError")
        }
        // Absent keys keep chan.py's upstream defaults (no divergence filter, peak metric).
        let rate = (params["divergence_rate"] as? NSNumber)?.doubleValue ?? .infinity
        let algo = params["macd_algo"] as? String ?? "peak"
        guard ChanDivergence.algorithms.contains(algo) else {
            throw EngineFailure("unsupport macd_algo=\(algo), should be one of area/full_area/peak/diff/slope/amp")
        }
        let pens = ChanPens(bars, strict: params["bi_strict"] as? Bool == true).result
        let segments = ChanSegments(pens).result
        let zones = ChanZones(pens, segments).result
        let signals = ChanSignals(pens, segments, zones, types: kinds.joined(separator: ","),
                                  macd: histogram(bars), divergenceRate: rate, algo: algo).signals

        func stroke(_ first: ChanPen, _ last: ChanPen, up: Bool, sure: Bool) -> StudyRow {
            ["t1":bars[first.from].day, "t2":bars[last.to].day, "low":first.start, "high":last.end,
             "direction":up ? "up" : "down", "dashed":!sure]
        }
        r.layer("bi", "笔", "polyline", pens.map { stroke($0,$0,up:$0.up,sure:$0.sure) }, style:["width":1.2])
        r.layer("seg", "线段", "polyline", segments.map {
            stroke(pens[$0.first],pens[$0.last],up:$0.up,sure:$0.sure)
        }, style:["width":2.7])
        let boxes: [StudyRow] = zones.map { z in
            ["t1":bars[pens[z.first].from].day, "t2":bars[pens[z.last].to].day,
             "low":z.low, "high":z.high, "peak_low":z.peakLow, "peak_high":z.peakHigh,
             "direction":pens[z.first].up ? "up" : "down", "dashed":!z.sure]
        }
        let points: [StudyRow] = signals.keys.sorted().map { i in
            let p = pens[i], c = bars[p.to]
            let label = signals[i]!.map { $0 + (p.up ? "卖" : "买") }.joined(separator: "/")
            return ["time":c.day, "value":p.up ? c.high : c.low, "text":label + (p.sure ? "" : "?"),
                    "buy":!p.up, "dashed":!p.sure]
        }
        r.layer("zs", "中枢", "box", boxes)
        r.layer("bsp", "结构标记", "marker", points)
        r.extra["points"] = points
        appendMACD(bars, result: &r)
        var position = "尚无中枢", form = zones.isEmpty ? "结构形成中" : "盘整"
        if let z = zones.last {
            position = closing > z.high ? "中枢上方" : closing < z.low ? "中枢下方" : "中枢内部"
            if zones.count > 1 {
                let old = zones[zones.count-2]
                if pens[old.first].up == pens[z.first].up {
                    if z.low > old.high { form = "上行趋势" }
                    if z.high < old.low { form = "下行趋势" }
                }
            }
            let label = daily ? "日线中枢" : "周线中枢"
            r.level(label + "下沿", z.low)
            r.level(label + "上沿", z.high)
            r.check("zs", "收盘处于中枢上方", closing > z.high, Studies.fmt(closing), Studies.fmt(z.high),
                    "最近中枢区间 " + Studies.fmt(z.low) + "–" + Studies.fmt(z.high) + (z.sure ? "（已确认）" : "（未确认）"), ["zs"])
        }
        let recent = max(1,params.studyInt(daily ? "recent_daily" : "recent_weekly"))
        let boundary = bars[max(0,bars.count-recent)].day
        let latest = points.last { $0.studyString("time") >= boundary }
        r.extra["latest_point"] = latest.map { $0 as Any } ?? NSNull()
        var tone = "neutral"
        if let latest, let buy = latest["buy"] as? Bool, let dashed = latest["dashed"] as? Bool {
            if buy && position == "中枢上方" && !dashed { tone = "positive" }
            if !buy && position == "中枢下方" { tone = dashed ? "caution" : "negative" }
        }
        let pen = pens.last.map { ($0.up ? "向上" : "向下") + ($0.sure ? "（已确认）" : "（未确认）") } ?? "待形成"
        r.state("chan", position, tone, form + " · 当前笔" + pen + " · " + (latest?.studyString("text") ?? "无近期标记"))
        r.metric("bi", "笔", Double(pens.count))
        r.metric("seg", "线段", Double(segments.count))
        r.metric("zs", "中枢", Double(zones.count))
        r.notes = ["虚线与问号表示未确认结构。"]
        return r.json
    }

    /// chan.py CMACD: 12/26/9 EMAs seeded with the first close; the bar is twice DIF minus DEA.
    static func histogram(_ bars: [Candle]) -> [Double] {
        var fast = bars[0].close, slow = fast, signal = 0.0
        return bars.enumerated().map { i, c in
            if i > 0 {
                fast = (2*c.close + 11*fast)/13
                slow = (2*c.close + 25*slow)/27
            }
            let dif = fast - slow
            signal = (2*dif + 8*signal)/10
            return 2*(dif-signal)
        }
    }

    private static func appendMACD(_ bars: [Candle], result: inout StudyResult) {
        var fast = bars[0].close, slow = fast, signal = 0.0
        var macd: [StudyRow] = [], difs: [StudyRow] = [], deas: [StudyRow] = []
        for (i, c) in bars.enumerated() {
            if i > 0 {
                fast = (2*c.close + 11*fast)/13
                slow = (2*c.close + 25*slow)/27
            }
            let dif = fast - slow
            signal = (2*dif + 8*signal)/10
            macd.append(["time":c.day, "value":2*(dif-signal)])
            difs.append(["time":c.day, "value":dif])
            deas.append(["time":c.day, "value":signal])
        }
        result.layer("macd", "MACD", "histogram", macd, "sub1")
        result.layer("DIF", "DIF", "line", difs, "sub1")
        result.layer("DEA", "DEA", "line", deas, "sub1")
    }

    private struct Marker: Hashable, Comparable {
        let day: String, type: String
        static func < (lhs: Self, rhs: Self) -> Bool { (lhs.day,lhs.type) < (rhs.day,rhs.type) }
    }

    static func pointChanges(_ old: [StudyRow], _ new: [StudyRow], asOf: String) -> [StudyRow] {
        func markers(_ points: [StudyRow]) -> Set<Marker> {
            Set(points.map {
                var name = $0.studyString("text")
                while name.last == "?" { name.removeLast() }
                return Marker(day:$0.studyString("time"), type:name)
            })
        }
        let a = markers(old), b = markers(new)
        let added = b.subtracting(a).sorted().map {
            Studies.event(asOf, "bsp_new", "新出现 " + $0.type, "neutral", "结构日期 " + $0.day)
        }
        return added + a.subtracting(b).sorted().map {
            Studies.event(asOf, "bsp_lost", "已消失 " + $0.type, "caution", "结构日期 " + $0.day)
        }
    }
}
