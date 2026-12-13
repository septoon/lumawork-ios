import Foundation

@main
struct FuelSummaryTests {
    static func main() {
        let winter = FuelRecord(recordType: .fuel, date: "2026-12-02",
                                mileage: 107, liters: 20, fuelConsumptionRate: 15)
        let autumn = FuelRecord(recordType: .fuel, date: "2026-11-30", mileage: 100, liters: 5)
        let zero = FuelRecord(recordType: .fuel, date: "2027-01-01", mileage: 0, liters: 0)
        let rates = ["2026-11": 9.4, "2026-12": 10.1, "2027-01": 10.1]
        let summary = FuelSummaryCalculator.build(records: [winter, autumn, zero], effectiveFuelRates: rates)
        let december = summary.monthly.first { $0.key == "2026-12" }!
        precondition(FuelSummaryCalculator.roundedLiters(december.fuelNorm) == 10.8)
        precondition(december.fuelDiff == -9.2 && december.approvedRate == 10.1)
        precondition(summary.monthly.first?.fuelDiff == 4.4 && summary.monthly.last?.fuelDiff == 0)
        precondition(summary.totals.fuelDiff == -4.8)
        let unavailable = FuelSummaryCalculator.build(records: [winter])
        precondition(!unavailable.totals.hasFuelNorm && unavailable.monthly.first?.diffLabel == "—")
        precondition(unavailable.totals.totalLiters == 20)
        print("Fuel summary: monthly rates, 107 km control case, missing rate and zero passed")
    }
}
