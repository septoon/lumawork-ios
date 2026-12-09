import Foundation

@main
struct GsmWinterCoefficientTests {
    static func main() throws {
        let january = GsmWinterCoefficient.monthKey(year: 2027, month: 1)
        precondition(january == "2027-01")
        precondition(GsmWinterCoefficient.monthKey(year: 2026, month: 12) == "2026-12")

        var payload: [String: Any] = [
            "month": january, "percent": 7, "months": [1, 2, 3, 12],
            "override": NSNull(), "enabled": true, "baseRate": 9.4, "effectiveRate": 10.1
        ]
        let automatic = try GsmWinterCoefficient.decode(payload, expectedMonth: january)
        precondition(automatic.override == nil && automatic.enabled && automatic.effectiveRate == 10.1)
        precondition((try? GsmWinterCoefficient.decode(payload, expectedMonth: "2026-12")) == nil)

        payload["override"] = false
        payload["enabled"] = false
        payload["effectiveRate"] = 9.4
        let disabled = try GsmWinterCoefficient.decode(payload, expectedMonth: january)
        precondition(disabled.override == false && !disabled.enabled && disabled.effectiveRate == 9.4)
        payload.removeValue(forKey: "override")
        precondition((try? GsmWinterCoefficient.decode(payload, expectedMonth: january)) == nil)

        for value: Bool? in [nil, false, true] {
            let body = GsmWinterCoefficient.requestBody(month: january, override: value)
            let json = try JSONSerialization.jsonObject(with: JSONSerialization.data(withJSONObject: body)) as? [String: Any]
            precondition(json?["month"] as? String == january)
            if let value { precondition(json?["override"] as? Bool == value) }
            else { precondition(json?["override"] is NSNull) }
        }
        print("GSM winter coefficient contract tests passed")
    }
}
