import Foundation

/// Development-only JSON-lines endpoint for running the production calculations on exact
/// IEEE-754 inputs. Binary transport avoids differences between pandas CSV and JSON parsers.
public enum StudyValidation {
  private static func frame(_ value: Any?) throws -> [Candle] {
    guard let row = value as? [String: Any], let days = row["days"] as? [String],
      let encoded = row["values"] as? String, let bytes = Data(base64Encoded: encoded),
      bytes.count == days.count * 6 * 8
    else { throw EngineFailure("Invalid binary candle frame") }
    return bytes.withUnsafeBytes { buffer in
      days.enumerated().map { i, day in
        func number(_ offset: Int) -> Double {
          let bits = buffer.loadUnaligned(fromByteOffset: (i * 6 + offset) * 8, as: UInt64.self)
          return Double(bitPattern: UInt64(littleEndian: bits))
        }
        return Candle(
          day: day, open: number(0), high: number(1), low: number(2), close: number(3),
          volume: number(4), factor: number(5))
      }
    }
  }

  private static func rows(_ bars: [Candle], daily: Bool, amounts: [Any]) -> [[String: Any]] {
    bars.enumerated().map { i, bar in
      var row: [String: Any] = [
        "date": bar.day, "open": bar.open, "high": bar.high,
        "low": bar.low, "close": bar.close, "volume": bar.volume,
      ]
      if daily {
        row["factor"] = bar.factor
        row["amount"] = i < amounts.count ? amounts[i] : NSNull()
      }
      return row
    }
  }

  static func evaluate(_ request: [String: Any]) throws -> [String: Any] {
    guard let cfg = request["cfg"] as? [String: Any], let p = cfg["stage"] as? [String: Any],
      let n = p["rs_ma_weeks"] as? Int
    else { throw EngineFailure("Missing study configuration") }
    let raw = try frame(request["raw"])
    let reference = try frame(request["benchmark"])
    let asOf = request["as_of"] as? String
    let earnings = request["earnings"] as? [[String: Any]] ?? []
    let anchors = request["anchors"] as? [[String: Any]] ?? []
    let partial = request["partial"] as? Bool ?? false

    let start = DispatchTime.now().uptimeNanoseconds
    let by = try Studies.run(
      raw: raw, bench: reference, cfg: cfg, earnings: earnings, anchors: anchors,
      listDate: request["list_date"] as? String, asOf: asOf, partial: partial)
    let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000
    if request["timing_only"] as? Bool == true {
      return ["seconds": elapsed, "methods": by.count, "bars": raw.count]
    }

    let cut = asOf.map { end in raw.prefix { $0.day <= end } } ?? raw[...]
    let adjusted = PriceSeries.adjust(Array(cut))
    let weekly = PriceSeries.weekly(adjusted)
    let bench = PriceSeries.adjust(Array(reference.prefix { $0.day <= (cut.last?.day ?? "") }))
    let aligned = Studies.align(adjusted, reference: bench)
    let byDate = Dictionary(uniqueKeysWithValues: zip(adjusted.map(\.day), aligned))
    let (rs, mrs) = Studies.mansfield(
      weekly, benchmark: weekly.map { byDate[$0.day] ?? .nan }, window: n)
    let relative: [[String: Any]] = weekly.indices.map { i in
      [
        "date": weekly[i].day, "rs": rs[i].isFinite ? rs[i] as Any : NSNull(),
        "mrs": mrs[i].isFinite ? mrs[i] as Any : NSNull(),
      ]
    }
    let amounts = (request["raw"] as? [String: Any])?["amount"] as? [Any] ?? []
    return [
      "studies": by, "adjust": rows(adjusted, daily: true, amounts: amounts),
      "weekly": rows(weekly, daily: false, amounts: []), "mansfield": relative,
    ]
  }

  public static func serve() {
    while let line = readLine() {
      autoreleasepool {
        do {
          guard
            let request = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
          else { throw EngineFailure("Invalid study request") }
          let data = try JSONSerialization.data(withJSONObject: evaluate(request))
          FileHandle.standardOutput.write(data + Data([10]))
        } catch {
          let data = try? JSONSerialization.data(withJSONObject: [
            "error": error.localizedDescription
          ])
          FileHandle.standardOutput.write((data ?? Data("{}".utf8)) + Data([10]))
        }
      }
    }
  }
}
