// Adapted from chan.py, 7d123abd085e00a2949667d5fe6abfe4f6c934d7.
// Copyright (c) 2022 Memos. MIT License (Resources/licenses/chan.py-LICENSE).
import Foundation

/// A segment is identified by an opposite-direction sequence of pen ranges.
private final class ChanEigen {
    let pens: [ChanPen], up: Bool
    var elements: [ChanRange] = []
    var indices: [Int] = []
    var evidenceSure = false, actualBreak = true, gap = false

    init(_ pens: [ChanPen], up: Bool) { self.pens = pens; self.up = up }

    func clear() { elements.removeAll(keepingCapacity: true); indices.removeAll(keepingCapacity: true) }

    func add(_ i: Int) -> Bool {
        let pen = pens[i]
        indices.append(i)
        if elements.isEmpty {
            elements.append(ChanRange(pen.high, pen.low, i, up: up))
            return false
        }
        if elements.count == 1 {
            if elements[0].add(high: pen.high, low: pen.low, at: i, excludeIncluded: true) != .combine {
                elements.append(ChanRange(pen.high, pen.low, i, up: up))
                if up ? pen.high < elements[0].high : pen.low > elements[0].low { return reset() }
            }
            return false
        }
        evidenceSure = pen.wasSure
        let move = elements[1].add(high: pen.high, low: pen.low, at: i, equal: pen.up ? -1 : 1)
        if move == .combine { return false }
        elements.append(ChanRange(pen.high, pen.low, i, up: move == .up))
        guard brokeLastPen(i) else { return reset() }
        let a = elements[0], b = elements[1], c = elements[2]
        let fractal = up
            ? a.high < b.high && c.high <= b.high && c.low < b.low
            : c.high > b.high && a.low > b.low && c.low >= b.low
        if fractal { gap = up ? a.high < b.low : a.low > b.high; return true }
        return reset()
    }

    func reset() -> Bool {
        let remaining = indices.dropFirst()
        clear()
        for i in remaining where add(i) { return true }
        return false
    }

    private func brokeLastPen(_ i: Int) -> Bool {
        let third = pens[i], last = pens[elements[1].last]
        if up ? third.low < last.low : third.high > last.high { return true }
        if i + 2 < pens.count {
            let next = pens[i+2]
            if third.up ? next.high > third.high : next.low < third.low {
                evidenceSure = next.wasSure
                return true
            }
            if !next.wasSure || i+3 == pens.count { actualBreak = false; return true }
        } else {
            if i+1 < pens.count {
                let next = pens[i+1]
                if up ? next.high > elements[1].high : next.low < elements[1].low { return false }
            }
            actualBreak = false
            return true
        }
        return false
    }

    var peak: Int { (up ? elements[1].highIndex : elements[1].lowIndex) - 1 }
    var sure: Bool { evidenceSure && indices.allSatisfy { pens[$0].wasSure } }

    func canEnd() -> Bool? {
        if !gap { return actualBreak ? true : nil }
        let begin = peak + 2
        guard begin < pens.count else { return nil }
        let opposite = ChanEigen(pens, up: !pens[begin].up)
        for i in stride(from: begin, to: pens.count, by: 2) where opposite.add(i) {
            while true {
                let result = opposite.canEnd()
                let checked = opposite.actualBreak ? result : nil
                if checked != false {
                    if checked == true { evidenceSure = pens[opposite.elements[2].last].wasSure && opposite.evidenceSure }
                    return checked
                }
                if !opposite.reset() { break }
            }
        }
        return nil
    }
}

struct ChanSegment {
    let first, last: Int
    let up, sure: Bool
}

struct ChanSegments {
    let pens: [ChanPen]
    private(set) var result: [ChanSegment] = []

    init(_ pens: [ChanPen]) {
        self.pens = pens
        var begin = 0
        while begin < pens.count {
            let rising = ChanEigen(pens, up: true), falling = ChanEigen(pens, up: false)
            var direction = result.last?.up
            var found: ChanEigen?
            for i in begin..<pens.count {
                let up = pens[i].up
                if !up && direction != true && rising.add(i) { found = rising }
                else if up && direction != false && falling.add(i) { found = falling }
                if result.isEmpty {
                    if rising.elements.count >= 2 && !up { direction = false; falling.clear() }
                    else if falling.elements.count >= 2 && up { direction = true; rising.clear() }
                    if rising.elements.count < 2 && direction == false && !up { direction = nil }
                    else if falling.elements.count < 2 && direction == true && up { direction = nil }
                }
                if found != nil { break }
            }
            guard let eigen = found else { break }
            let end = eigen.canEnd()
            if end == false { begin = eigen.indices[1]; continue }
            let added = add(eigen.peak, sure: end == true && eigen.sure)
            begin = eigen.peak + 1
            if added && end == nil { break }
        }
        collectTail()
    }

    private func peak<S: Sequence>(_ indices: S, high: Bool) -> Int? where S.Element == Int {
        var best: Int?
        var value = high ? -Double.infinity : Double.infinity
        for i in indices {
            let pen = pens[i]
            guard high == pen.up, high ? pen.end >= value : pen.end <= value else { continue }
            if i >= 2 && (high ? pens[i-2].end > pen.end : pens[i-2].end < pen.end) { continue }
            best = i; value = pen.end
        }
        return best
    }

    @discardableResult private mutating func add(_ end: Int, sure: Bool, up: Bool? = nil, split: Bool = true) -> Bool {
        if result.isEmpty && split && end >= 3,
           let i = peak(stride(from: end-3, through: 0, by: -1), high: !pens[end].up),
           i == 0 || (pens[i].up ? pens[i].high > pens[0].high : pens[i].low < pens[0].low) {
            add(i, sure: false, up: pens[i].up)
            add(end, sure: false)
            return true
        }
        let first = (result.last?.last ?? -1) + 1
        let direction = up ?? pens[end].up
        let confirmed = sure && end - first >= 2
        if confirmed && (direction ? pens[first].start > pens[end].end : pens[first].start < pens[end].end) { return false }
        result.append(ChanSegment(first: first, last: end, up: direction, sure: confirmed))
        return true
    }

    private mutating func leftAsSegment() {
        guard let last = result.last?.last, last+1 < pens.count else { return }
        let i = pens.count - 1
        add(pens[i].up == pens[last].up ? i-1 : i, sure: false)
    }

    private mutating func collectTail() {
        guard pens.count >= 3 else { return }
        if result.isEmpty {
            let high = pens.map(\.high).max()!, low = pens.map(\.low).min()!, start = pens[0].start
            let up = abs(high - start) >= abs(low - start)
            guard let end = peak(pens.indices, high: up) else { return }
            add(end, sure: false, up: up, split: false)
            leftAsSegment()
            return
        }
        collectAfterLast()
        if let last = result.last, !last.sure, pens.count - 1 - last.last > 2 {
            result.removeLast()
            collectTail()
        }
    }

    private mutating func collectAfterLast() {
        guard let last = result.last?.last, pens.count - 1 - last >= 3 else { return }
        let end = pens[pens.count-1].end
        if pens[last].up ? end >= pens[last].end : end <= pens[last].end {
            if let i = peak((last+3)..<pens.count, high: !pens[last].up) {
                add(i, sure: false, up: !pens[last].up)
                collectTail()
            }
        } else {
            while let i = result.last?.last, i+3 < pens.count,
                  let next = peak((i+3)..<pens.count, high: !pens[i].up) {
                add(next, sure: false, up: !pens[i].up)
            }
            leftAsSegment()
        }
    }
}
