import Foundation
import Testing

@testable import FourierEngine

struct PlaybookTests {
  typealias Row = [String: Any]
  let params: Row = [
    "template_min": 7, "risk_max_pct": 8.0, "extended_pct": 20.0,
    "template_weak": 6, "warn_many": 3,
  ]

  private func setup(_ close: Double = 100) -> [String: Row] {
    func level(_ name: String, _ p: Double, _ src: String) -> Row {
      ["label": name, "price": p, "distance": (p / close - 1) * 100, "source": src]
    }
    return [
      "stage": [
        "stage_now": ["active": 2, "candidate": 2], "status": ["label": "第 2 阶段 · 上涨"],
        "metrics": [["key": "mrs", "value": 3.0]], "levels": [["label": "MA30 周", "price": 88.0]],
        "events": [["type": "breakout", "tone": "positive", "label": "放量突破"]],
      ],
      "trend_template": [
        "metrics": [["key": "score", "value": 8], ["key": "ma_fast", "value": 95.0]],
        "checks": [["key": "5", "passed": true]],
      ],
      "avwap": ["metrics": [["key": "earn", "value": 94.0], ["key": "earn_pct", "value": 6.38]]],
      "chan_d": [
        "latest_point": ["buy": true, "dashed": false, "time": "2026-11-28", "text": "2买"]
      ],
      "chan_w": ["latest_point": NSNull()],
      "levels": [
        "levels": [
          level("SMA50", 95, "trend_template"), level("中枢下沿", 90, "chan_d"),
          level("52 周高点", 108, "trend_template / avwap"),
        ]
      ],
    ]
  }

  private func scenarios(_ by: [String: Row], close: Double? = 100, env: Int? = 2) throws -> [Row] {
    let environment = env.map { ["stage_now": ["active": $0, "candidate": $0]] }
    let result = StudyPlaybook.run(by, close: close, environment: environment, params: params)
    return try #require(result["scenarios"] as? [Row])
  }

  @Test func strongSetupAndReferences() throws {
    let sc = try scenarios(setup())
    #expect(sc.compactMap { $0["key"] as? String } == ["entry", "add", "reduce"])
    #expect(
      sc.compactMap { ($0["verdict"] as? Row)?["label"] as? String } == ["条件齐备", "条件齐备", "无警示"])
    let entry = try #require(sc[0]["levels"] as? [Row])
    #expect(entry.compactMap { $0["price"] as? Double } == [108, 95, 90])
    let add = try #require(sc[1]["levels"] as? [Row])
    #expect(add[1]["name"] as? String == "SMA50")
    let reduce = try #require(sc[2]["levels"] as? [Row])
    #expect(abs((reduce[1]["distance"] as? Double ?? 0) + 12) < 1e-9)
    for scenario in sc {
      for key in ["levels", "checks"] {
        for row in try #require(scenario[key] as? [Row]) {
          #expect(!(row["method"] as? String ?? "").isEmpty)
        }
      }
    }
  }

  @Test func undeterminedItemsAreNotCounted() throws {
    var by = setup()
    by["stage"]?["metrics"] = []
    let sc = try scenarios(by)
    #expect((sc[0]["verdict"] as? Row)?["label"] as? String == "条件齐备 · 1 项无法判断")
    #expect((sc[2]["verdict"] as? Row)?["label"] as? String == "无警示 · 1 项无法判断")
  }

  @Test func priceAndScoreBoundaries() throws {
    var by = setup(130)
    by["trend_template"]?["metrics"] = [
      ["key": "score", "value": 6], ["key": "ma_fast", "value": 100.0],
    ]
    let sc = try scenarios(by, close: 130)
    let entry = try #require(sc[0]["checks"] as? [Row])
    #expect(entry[1]["passed"] as? Bool == false)
    #expect(entry[4]["passed"] as? Bool == false)
    let add = try #require(sc[1]["checks"] as? [Row])
    #expect(add[3]["passed"] as? Bool == false)
    let reduce = try #require(sc[2]["checks"] as? [Row])
    #expect(reduce[1]["hit"] as? Bool == false)
    #expect(reduce[4]["hit"] as? Bool == false)
    let low = try scenarios(setup(80), close: 80)
    let lines = try #require(low[2]["levels"] as? [Row])
    #expect(lines.first { $0["role"] as? String == "line2" }?["note"] as? String == "周收盘已在此线下方")
  }

  @Test func warningsAndUnknowns() throws {
    var by = setup()
    by["stage"]?["stage_now"] = ["active": 2, "candidate": 3]
    by["stage"]?["metrics"] = [["key": "mrs", "value": -1.0]]
    by["stage"]?["levels"] = [
      ["label": "MA30 周", "price": 104.0], ["label": "顶部区间下沿", "price": 96.0],
    ]
    by["trend_template"]?["metrics"] = [
      ["key": "score", "value": 5], ["key": "ma_fast", "value": 102.0],
    ]
    by["trend_template"]?["checks"] = [["key": "5", "passed": false]]
    by["avwap"]?["metrics"] = [
      ["key": "earn", "value": 103.0], ["key": "earn_pct", "value": -2.9],
    ]
    by["chan_d"]?["latest_point"] = [
      "buy": false, "dashed": false, "text": "1卖", "time": "2026-11-28",
    ]
    let sc = try scenarios(by, env: 4)
    let reduce = try #require(sc[2]["checks"] as? [Row])
    #expect(reduce.allSatisfy { $0["hit"] as? Bool == true })
    #expect((sc[2]["verdict"] as? Row)?["tone"] as? String == "negative")
    let lines = try #require(sc[2]["levels"] as? [Row])
    #expect(lines.first { $0["role"] as? String == "range_low" }?["price"] as? Double == 96)
    for scenario in try scenarios([:], close: nil, env: nil) {
      #expect((scenario["verdict"] as? Row)?["label"] as? String == "资料不足")
      let checks = try #require(scenario["checks"] as? [Row])
      #expect(checks.allSatisfy { ($0["passed"] ?? $0["hit"]) is NSNull })
    }
  }
}
