import Testing
@testable import FourierEngine

struct SeriesTests {
    @Test func testSplitAndWeekEndingOnFriday() {
        let raw = [Candle(day: "2024-03-28", open: 100, high: 99, low: 101, close: 100, volume: 100, factor: 1),
                   Candle(day: "2024-04-01", open: 51, high: 52, low: 49, close: 50, volume: 100, factor: 2)]
        let adjusted = PriceSeries.adjust(raw)
        #expect(adjusted.map(\.close) == [50, 50])
        #expect(adjusted.map(\.volume) == [200, 100])
        #expect(adjusted.first?.high == 50)
        #expect(adjusted.first?.low == 50)
        #expect(PriceSeries.weekly(adjusted).map(\.day) == raw.map(\.day))
        #expect(PriceSeries.adjust(Array(raw.prefix(1)))[0].close == 100)
    }

    @Test func flatWindowHasExactlyZeroRelativeStrength() {
        let flat = Array(repeating: 0.1, count: 8)
        #expect(PriceSeries.mean(flat, window: 3).suffix(6).allSatisfy { $0 == 0.1 })
        #expect(PriceSeries.sum(flat, window: 3).suffix(6).allSatisfy { $0 == 0.1 * 3 })
    }

    @Test func testFullWindowAfterMissingObservation() {
        let means = PriceSeries.mean([1, 2, .nan, 3, 5], window: 2)
        #expect(means.map(\.isNaN) == [true, false, true, true, false])
        #expect(means[1] == 1.5)
        #expect(means[4] == 4)
    }
}
