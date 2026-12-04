import Foundation

struct Candle: Equatable, Sendable {
    var day: String
    var open, high, low, close, volume, factor: Double
}

enum PriceSeries {
    static func adjust(_ raw: [Candle]) -> [Candle] {
        guard let denominator = raw.last?.factor else { return [] }
        return raw.map { row in
            var q = row
            let ratio = row.factor / denominator
            q.open *= ratio
            q.high = max(row.high, row.open, row.close) * ratio
            q.low = min(row.low, row.open, row.close) * ratio
            q.close *= ratio
            q.volume /= ratio
            return q
        }
    }

    // Gregorian ordinal with a March epoch (0000-03-01 is Wednesday).
    static func dayNumber(_ date: String) -> Int {
        let parts = date.split(separator: "-")
        guard parts.count == 3, var y = Int(parts[0]), let m = Int(parts[1]),
              let d = Int(parts[2]) else { return 0 }
        if m <= 2 { y -= 1 }
        return 365*y + y/4 - y/100 + y/400 + (153*(m + (m > 2 ? -3 : 9)) + 2)/5 + d - 1
    }

    static func week(_ day: String) -> Int { (dayNumber(day) + 4) / 7 }

    static func weekly(_ daily: [Candle]) -> [Candle] {
        var result: [Candle] = []
        var prior: Int?
        var volumeCorrection = 0.0
        for row in daily {
            let group = week(row.day)
            if group != prior {
                result.append(row)
                prior = group
                volumeCorrection = 0
            } else {
                let i = result.count - 1
                result[i].day = row.day
                result[i].high = max(result[i].high, row.high)
                result[i].low = min(result[i].low, row.low)
                result[i].close = row.close
                let y = row.volume - volumeCorrection
                let next = result[i].volume + y
                volumeCorrection = (next - result[i].volume) - y
                result[i].volume = next
            }
        }
        return result
    }

    static func mean(_ values: [Double], window: Int) -> [Double] {
        rolling(values, window: window, average: true)
    }

    static func sum(_ values: [Double], window: Int) -> [Double] {
        rolling(values, window: window, average: false)
    }

    private static func rolling(_ values: [Double], window: Int, average: Bool) -> [Double] {
        var output = Array(repeating: Double.nan, count: values.count)
        guard window > 0, window <= values.count else { return output }
        var sum = 0.0, addCorrection = 0.0, removeCorrection = 0.0
        var count = 0, equalRun = 0, negative = 0
        var previous = Double.nan
        func accumulate(_ x: Double, _ correction: inout Double) {
            let y = x - correction, t = sum + y
            correction = (t - sum) - y
            sum = t
        }
        for (i, x) in values.enumerated() {
            if i >= window, values[i - window].isFinite {
                accumulate(-values[i - window], &removeCorrection)
                if values[i - window].sign == .minus { negative -= 1 }
                count -= 1
            }
            if x.isFinite {
                accumulate(x, &addCorrection)
                count += 1
                if x.sign == .minus { negative += 1 }
                equalRun = x == previous ? equalRun + 1 : 1
                previous = x
            }
            guard count == window else { continue }
            if equalRun >= window {
                // pandas preserves the exact input when a rolling mean sees a constant window.
                output[i] = average ? previous : previous * Double(window)
            } else if average {
                let mean = sum / Double(window)
                output[i] = negative == 0 && mean < 0 || negative == count && mean > 0 ? 0 : mean
            } else {
                output[i] = sum
            }
        }
        return output
    }
}
