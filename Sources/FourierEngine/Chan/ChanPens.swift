// Adapted from chan.py, 7d123abd085e00a2949667d5fe6abfe4f6c934d7.
// Copyright (c) 2022 Memos. MIT License (Resources/licenses/chan.py-LICENSE).
import Foundation

enum ChanMove { case up, down, combine, included }

/// Common interval inclusion rules for a raw candle and a segment's eigen element.
struct ChanRange {
    var high: Double
    var low: Double
    var up: Bool
    var highIndex: Int
    var lowIndex: Int
    var first: Int
    var last: Int

    init(_ high: Double, _ low: Double, _ index: Int, up: Bool) {
        self.high = high
        self.low = low
        self.up = up
        highIndex = index
        lowIndex = index
        first = index
        last = index
    }

    mutating func add(high h: Double, low l: Double, at i: Int,
                      excludeIncluded: Bool = false, equal: Int = 0) -> ChanMove {
        if high >= h && low <= l {
            // The incoming interval is inside the existing interval.
        } else if high <= h && low >= l {
            if equal == 1 && high == h && low > l { return .down }
            if equal == -1 && low == l && high < h { return .up }
            if excludeIncluded { return .included }
        } else {
            return high > h ? .down : .up
        }
        if h != l || (up ? h != high : l != low) {
            high = up ? max(high, h) : min(high, h)
            low = up ? max(low, l) : min(low, l)
        }
        if high == h { highIndex = i }
        if low == l { lowIndex = i }
        last = i
        return .combine
    }
}

struct ChanPen {
    var firstGroup, lastGroup: Int
    /// Raw candle span of the pen's merged candles, which chan.py's MACD metrics iterate.
    var firstBar = 0, lastBar = 0
    var from, to: Int
    var start, end: Double
    var up, sure, wasSure: Bool
    var high: Double { up ? end : start }
    var low: Double { up ? start : end }
    var amplitude: Double { abs(end - start) }
}

struct ChanPens {
    private var groups: [ChanRange] = []
    private var fractals: [Int] = [] // top=1, bottom=-1
    private var free: [Int] = []
    private var pens: [ChanPen] = []
    private let strict: Bool

    init(_ bars: [Candle], strict: Bool) {
        self.strict = strict
        for (i, c) in bars.enumerated() {
            if groups.isEmpty {
                groups.append(ChanRange(c.high, c.low, i, up: true))
                fractals.append(0)
                continue
            }
            let last = groups.count - 1
            let move = groups[last].add(high: c.high, low: c.low, at: i)
            guard move != .combine else { continue }
            groups.append(ChanRange(c.high, c.low, i, up: move == .up))
            fractals.append(0)
            guard last > 0 else { continue }
            let left = groups[last-1], middle = groups[last], right = groups[last+1]
            if left.high < middle.high && right.high < middle.high &&
                left.low < middle.low && right.low < middle.low { fractals[last] = 1 }
            if left.high > middle.high && right.high > middle.high &&
                left.low > middle.low && right.low > middle.low { fractals[last] = -1 }
            if fractals[last] != 0 { addConfirmed(last) }
        }
        addVirtual()
    }

    var result: [ChanPen] { pens }

    private func make(_ start: Int, _ end: Int, sure: Bool, wasSure: Bool) -> ChanPen {
        let up = fractals[start] == -1, a = groups[start], b = groups[end]
        return ChanPen(firstGroup: start, lastGroup: end, firstBar: a.first, lastBar: b.last,
                       from: up ? a.lowIndex : a.highIndex,
                       to: up ? b.highIndex : b.lowIndex, start: up ? a.low : a.high,
                       end: up ? b.high : b.low, up: up, sure: sure, wasSure: wasSure)
    }

    private mutating func addConfirmed(_ i: Int) {
        guard let p = pens.last else {
            if let start = free.first(where: { fractals[$0] != fractals[i] && valid($0, i, virtual: false) }) {
                pens.append(make(start, i, sure: true, wasSure: true))
                free.removeAll()
            } else { free.append(i) }
            return
        }
        if fractals[p.lastGroup] == fractals[i] {
            if p.up ? groups[i].high >= p.end : groups[i].low <= p.end {
                pens[pens.count - 1] = make(p.firstGroup, i, sure: true, wasSure: true)
            }
        } else if valid(p.lastGroup, i, virtual: false) {
            pens.append(make(p.lastGroup, i, sure: true, wasSure: true))
        }
    }

    private func valid(_ start: Int, _ end: Int, virtual: Bool) -> Bool {
        if strict {
            guard end - start >= 4 else { return false }
        } else {
            guard end - start >= 3, groups[end].first - groups[start].last - 1 >= 3 else { return false }
        }
        let a = groups[start], b = groups[end]
        let left = groups[start-1], right = groups[start+1], previous = groups[end-1]
        if fractals[start] == 1 {
            if virtual && b.up { return false }
            let h = max(b.high, previous.high, virtual ? b.high : groups[end+1].high)
            guard a.high > h, b.low < min(a.low, left.low, right.low) else { return false }
            return !groups[(start+1)..<end].contains { $0.low < b.low }
        } else {
            if virtual && !b.up { return false }
            let l = min(b.low, previous.low, virtual ? b.low : groups[end+1].low)
            guard a.low < l, b.high > max(a.high, left.high, right.high) else { return false }
            return !groups[(start+1)..<end].contains { $0.high > b.high }
        }
    }

    private mutating func addVirtual() {
        guard let p = pens.last, p.lastGroup < groups.count - 1 else { return }
        let end = groups.count - 1
        if p.up ? groups[end].high >= p.end : groups[end].low <= p.end {
            pens[pens.count-1] = make(p.firstGroup, end, sure: false, wasSure: true)
        } else if let i = stride(from: end, to: p.lastGroup, by: -1).first(where: { valid(p.lastGroup, $0, virtual: true) }) {
            pens.append(make(p.lastGroup, i, sure: false, wasSure: false))
        }
    }
}
