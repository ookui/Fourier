// Adapted from chan.py, 7d123abd085e00a2949667d5fe6abfe4f6c934d7.
// Copyright (c) 2022 Memos. MIT License (Resources/licenses/chan.py-LICENSE).
import Foundation

struct ChanZone {
    let first: Int
    var last: Int
    var low, high, peakLow, peakHigh: Double
    let sure: Bool
    let segment: Int

    mutating func extend(to i: Int, _ pen: ChanPen) {
        last = i
        peakHigh = max(peakHigh, pen.high)
        peakLow = min(peakLow, pen.low)
    }
}

struct ChanZones {
    let pens: [ChanPen]
    private(set) var result: [ChanZone] = []

    init(_ pens: [ChanPen], _ segments: [ChanSegment]) {
        self.pens = pens
        for (i, seg) in segments.enumerated() {
            collect(seg.first..<(seg.last+1), up: seg.up, sure: seg.sure, segment: i)
        }
        if let seg = segments.last {
            collect((seg.last+1)..<pens.count, up: !seg.up, sure: false, segment: segments.count)
        }
    }

    private mutating func collect(_ range: Range<Int>, up: Bool, sure: Bool, segment: Int) {
        var previous: Int?
        var isFirst = true
        for i in range where pens[i].up != up {
            let pen = pens[i]
            if !isFirst, previous == nil, let z = result.last, z.high > pen.low, pen.high > z.low {
                result[result.count-1].extend(to: i, pen)
                combine()
            } else if let j = previous, j > 0,
                      min(pen.high, pens[j].high) > max(pen.low, pens[j].low) {
                result.append(ChanZone(first: j, last: i, low: max(pen.low, pens[j].low),
                                       high: min(pen.high, pens[j].high), peakLow: min(pen.low, pens[j].low),
                                       peakHigh: max(pen.high, pens[j].high), sure: sure, segment: segment))
                previous = nil
                combine()
            } else {
                previous = i
            }
            isFirst = false
        }
    }

    private mutating func combine() {
        while result.count > 1 {
            let i = result.count - 2, a = result[i], b = result[i+1]
            guard a.segment == b.segment, a.high >= b.low, b.high >= a.low else { return }
            result[i].last = b.last
            result[i].low = min(a.low, b.low)
            result[i].high = max(a.high, b.high)
            result[i].peakHigh = max(a.peakHigh, b.peakHigh)
            result[i].peakLow = min(a.peakLow, b.peakLow)
            result.removeLast()
        }
    }
}

/// Pen strength used for divergence, following chan.py CBi.cal_macd_metric.
enum ChanDivergence {
    static let algorithms = ["area", "peak", "full_area"]

    /// `reverse` measures from the pen's end backwards (the pen leaving a zone);
    /// otherwise from its start forwards (the pen entering a zone). Only `area` depends on it.
    static func metric(_ pen: ChanPen, _ macd: [Double], algo: String, reverse: Bool) -> Double {
        var total = 1e-7
        switch algo {
        case "peak":
            for i in pen.firstBar...pen.lastBar where abs(macd[i]) > total {
                if pen.up ? macd[i] > 0 : macd[i] < 0 { total = abs(macd[i]) }
            }
        case "full_area":
            for i in pen.from...pen.to where pen.up ? macd[i] > 0 : macd[i] < 0 { total += abs(macd[i]) }
        default:
            let start = reverse ? pen.to : pen.from, sign = macd[start]
            let range = reverse ? Array((pen.firstBar...start).reversed()) : Array(start...pen.lastBar)
            for i in range {
                guard macd[i] * sign > 0 else { break }
                total += abs(macd[i])
            }
        }
        return total
    }
}

struct ChanSignals {
    let pens: [ChanPen]
    let segments: [ChanSegment]
    let zones: [[ChanZone]]
    let segmentIndex: [Int]
    let targets: Set<String>
    let macd: [Double]
    let divergenceRate: Double
    let algo: String
    private(set) var signals: [Int: [String]] = [:]

    init(_ pens: [ChanPen], _ segments: [ChanSegment], _ allZones: [ChanZone], types: String,
         macd: [Double], divergenceRate: Double = .infinity, algo: String = "peak") {
        self.pens = pens
        self.macd = macd
        self.divergenceRate = divergenceRate
        self.algo = algo
        self.segments = segments
        targets = Set(types.split(separator: ",").map(String.init))
        var owners = Array(repeating: segments.count, count: pens.count)
        for (i, seg) in segments.enumerated() {
            for j in seg.first...seg.last { owners[j] = i }
        }
        segmentIndex = owners
        var grouped = Array(repeating: [ChanZone](), count: segments.count)
        for z in allZones where z.segment < segments.count { grouped[z.segment].append(z) }
        zones = grouped
        for i in segments.indices { firstClass(i) }
        guard segments.count > 1 else { return }
        if targets.contains("2") || targets.contains("2s") {
            for seg in segments where signals[seg.last] != nil { secondClass(seg.last) }
        }
        if targets.contains("3a") || targets.contains("3b") {
            for i in segments.indices where signals[segments[i].last] != nil { thirdClass(i) }
        }
    }

    private mutating func add(_ type: String, at index: Int, qualified: Bool = true) {
        if signals[index] != nil || (qualified && targets.contains(type)) {
            signals[index, default: []].append(type)
        }
    }

    private mutating func firstClass(_ index: Int) {
        let seg = segments[index], end = seg.last, p = pens[end]
        guard let z = zones[index].last else { return }
        if z.last+1 >= end && end - (z.first-1) > 2 {
            let out = z.last + 1
            guard out < pens.count else { return }
            let exit = pens[out]
            let peak = !(z.first...min(end,z.last)).contains { j in
                exit.up ? pens[j].high > exit.high : pens[j].low < exit.low
            }
            // chan.py CZS.is_divergence: the leaving pen must break the zone; a rate above 100 waives the comparison.
            let breaks = p.up ? p.high > z.high : p.low < z.low
            let diverges = divergenceRate > 100 || weaker(end, than: z.first - 1)
            add("1", at: end, qualified: peak && breaks && diverges)
        } else {
            let prev = (end - 2 + pens.count) % pens.count
            if segmentIndex[prev] == index && p.up == seg.up &&
                (p.up ? p.high >= pens[prev].high : p.low <= pens[prev].low) {
                add("1p", at: end, qualified: weaker(end, than: prev))
            }
        }
    }

    /// out_metric <= divergence_rate * in_metric, with chan.py's directional metrics.
    private func weaker(_ out: Int, than entry: Int) -> Bool {
        ChanDivergence.metric(pens[out], macd, algo: algo, reverse: true) <=
            divergenceRate * ChanDivergence.metric(pens[entry], macd, algo: algo, reverse: false)
    }

    private mutating func secondClass(_ first: Int) {
        let i = first + 2
        guard i < pens.count else { return }
        let jump = pens[i-1], p = pens[i]
        if p.amplitude / jump.amplitude <= 0.9999 { add("2", at: i) }
        guard targets.contains("2s") else { return }
        let parent = segmentIndex[i]
        var low = p.low, high = p.high
        for j in stride(from: i+2, to: pens.count, by: 2) {
            let q = pens[j], owner = segmentIndex[j]
            if owner != parent && (owner < segments.count-1 || owner - parent >= 2 || segments[parent].sure) { break }
            if q.high <= low || q.low >= high { break }
            if j == i+2 { low = max(low, q.low); high = min(high, q.high) }
            if q.up ? q.high > jump.high : q.low < jump.low { break }
            if abs(q.end - jump.end) / jump.amplitude > 0.9999 { break }
            add("2s", at: j)
        }
    }

    private func outside(_ i: Int, _ z: ChanZone) -> Bool {
        pens[i].up ? pens[i].high <= z.low : pens[i].low >= z.high
    }

    private mutating func thirdClass(_ index: Int) {
        let seg = segments[index], next = index+1
        if next < segments.count, let z = zones[next].first {
            let i = z.last+2
            if i < pens.count {
                let owner = segmentIndex[i]
                let allowedOwner = owner == next || (owner == segments.count ? next == segments.count-1 :
                    segments[owner].last - segments[owner].first < 2)
                if allowedOwner && pens[i].up != segments[next].up &&
                    (owner == next || next >= segments.count-2) && outside(i, z) { add("3a", at: i) }
            }
        }
        guard let z = zones[index].last else { return }
        var limit = pens.count - 1
        if next < segments.count && (!zones[next].isEmpty || next+1 < segments.count) {
            limit = segments[next].last-1
            if let first = zones[next].first, first.last+1 < pens.count { limit = first.last+1 }
        }
        for i in stride(from: seg.last+2, through: limit, by: 2) {
            if segmentIndex[i] != next && segmentIndex[i] < segments.count-1 { break }
            if outside(i, z) { add("3b", at: i); break }
        }
    }
}
