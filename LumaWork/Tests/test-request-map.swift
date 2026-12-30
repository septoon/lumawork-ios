import Foundation

@main
struct RequestMapTests {
    static func main() throws {
        let suite = "map-test-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let geo = RequestGeocoder(owner: "alice")
        let first = MapRequest(id: "1", type: "Установка", address: "Город, улица, 12", priority: "Высокий")
        let same = MapRequest(id: "2", type: "Демонтаж", address: "город,улица, 12")
        let other = MapRequest(id: "3", type: "", address: "Город, улица, 12А")
        let point = RequestPoint(latitude: 51.5, longitude: -0.12)
        precondition(first.urgent && !other.urgent)
        precondition(!RequestPoint(latitude: .nan, longitude: 23).valid)
        precondition(!RequestPoint(latitude: 0, longitude: 0).valid)
        precondition(!RequestPoint(latitude: 60, longitude: 181).valid)
        precondition(geo.addressKey("", id: "1") != geo.addressKey("", id: "2"))
        geo.save(point, for: first, defaults: defaults)
        let points = try geo.resolve([first, same, other], defaults: defaults)
        precondition(points == ["1":point, "2":point])
        let stranger = try RequestGeocoder(owner: "bob").resolve([first], defaults: defaults)
        precondition(stranger.isEmpty)
        precondition(MapRequest.ownWarehouse("Склад", user: "1", assignees: ["1", "1"]) == "Склад")
        for ids: [String?] in [[], [nil], ["2"], ["1", "2"]] {
            precondition(MapRequest.ownWarehouse("Склад", user: "1", assignees: ids) == nil)
        }
        let rows = (0..<1000).map { MapRequest(id: String($0), type: "Монтаж", address: $0 % 2 == 0 ? first.address : "Город, дом \($0)") }
        let time = try ContinuousClock().measure {
            let found = try geo.resolve(rows, defaults: defaults)
            precondition(found.count == 500)
        }
        geo.save(nil, for: same, defaults: defaults)
        let cleared = try geo.resolve([first], defaults: defaults)
        precondition(cleared.isEmpty)
        print("Map tests passed. 1000 rows, 501 distinct addresses, 500 cache hits: \(time)")
    }
}
