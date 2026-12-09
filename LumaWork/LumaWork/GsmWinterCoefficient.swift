import Foundation

nonisolated struct GsmWinterCoefficient: Decodable, Sendable {
    let month: String
    let percent: Double
    let months: [Int]
    let override: Bool?
    let enabled: Bool
    let baseRate: Double
    let effectiveRate: Double

    static func decode(_ json: [String: Any], expectedMonth: String) throws -> Self {
        let data = try JSONSerialization.data(withJSONObject: json)
        let result = try JSONDecoder().decode(Self.self, from: data)
        guard json.keys.contains("override"), result.month == expectedMonth,
              result.percent.isFinite, result.percent >= 0,
              result.baseRate.isFinite, result.baseRate >= 0,
              result.effectiveRate.isFinite, result.effectiveRate >= 0,
              result.months.allSatisfy({ (1 ... 12).contains($0) }) else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Invalid winter coefficient response"))
        }
        return result
    }

    static func monthKey(year: Int, month: Int) -> String {
        String(format: "%04d-%02d", locale: Locale(identifier: "en_US_POSIX"), year, month)
    }

    static func requestBody(month: String, override: Bool?) -> [String: Any] {
        ["month": month, "override": override.map { $0 as Any } ?? NSNull()]
    }
}
