import Testing
import Foundation
@testable import FourierEngine

struct ChanTests {
    @Test func confirmationChangeKeepsMarkerIdentity() {
        let prior = [["time": "2024-02-01", "text": "1买?"]]
        #expect(ChanStudy.pointChanges(prior, [["time": "2024-02-01", "text": "1买"]], asOf: "2024-02-02").isEmpty)
    }

    @Test func pre1980BarsDoNotSeedMACD() throws {
        let inputs = ["1979-12-31", "1980-01-01", "1980-01-02"].enumerated().map { i, day in
            Candle(day: day, open: Double(i+1), high: Double(i+1), low: Double(i+1), close: Double(i+1), volume: 100, factor: 1)
        }
        let params: [String:Any] = ["bi_strict": true, "bs_type": "1,1p,2,2s,3a,3b", "trigger_step": false,
                                    "print_warning": false, "daily_window": 1000, "recent_daily": 10, "recent_weekly": 3]
        let out = try ChanStudy.run(inputs, timeframe: "D", params: params)
        let layers = try #require(out["layers"] as? [[String:Any]])
        let macd = try #require(layers.first { $0["id"] as? String == "macd" }?["data"] as? [[String:Any]])
        #expect(macd.count == 1)
        #expect(macd.first?["time"] as? String == "1980-01-02")
        #expect(macd.first?["value"] as? Double == 0)
    }
}

extension ChanTests {
    @Test func invalidStepModeMatchesBatchEntryPoint() {
        let bar = Candle(day:"2000-01-03", open:1, high:1, low:1, close:1, volume:0, factor:1)
        do {
            _ = try ChanStudy.run([bar], timeframe:"W", params:["trigger_step":true, "bs_type":"1"])
            Issue.record("The batch entry point should reject an unconsumed step iterator.")
        } catch {
            #expect(error.localizedDescription == "Length of values (0) does not match length of index (1)")
        }
    }

    @Test func virtualTailAndDuplicatePeakDates() {
        // Daily turning points are separated by four merged candles. An equal high
        // inside an up candle moves its endpoint to the latest raw date attaining it.
        let prices = [4,3,4,5,6,7,7,6,5,4,3,4,5,6,7,8]
        let raw = prices.enumerated().map { i, value in
            Candle(day:String(format:"2024-01-%02d",i+1), open:Double(value), high:Double(value),
                   low:Double(value), close:Double(value), volume:1, factor:1)
        }
        let pens = ChanPens(raw, strict:true).result
        #expect(pens.map(\.from) == [1,6,10])
        #expect(pens.map(\.to) == [6,10,15])
        #expect(pens.map(\.sure) == [true,true,false])
    }
}

extension ChanTests {
    @Test func divergenceMetricsFollowChanPy() {
        // A down pen from bar 2 to bar 3 whose merged candles span bars 0...4.
        let macd = [1.0, -2, -3, -1, 2]
        let pen = ChanPen(firstGroup: 0, lastGroup: 1, firstBar: 0, lastBar: 4, from: 2, to: 3,
                          start: 10, end: 8, up: false, sure: true, wasSure: true)
        // Half area runs from the start forwards, or from the end backwards, until the bar changes sign.
        #expect(ChanDivergence.metric(pen, macd, algo: "area", reverse: false) == 1e-7 + 3 + 1)
        #expect(ChanDivergence.metric(pen, macd, algo: "area", reverse: true) == 1e-7 + 1 + 3 + 2)
        #expect(ChanDivergence.metric(pen, macd, algo: "full_area", reverse: true) == 1e-7 + 3 + 1)
        #expect(ChanDivergence.metric(pen, macd, algo: "peak", reverse: true) == 3)
    }
}
