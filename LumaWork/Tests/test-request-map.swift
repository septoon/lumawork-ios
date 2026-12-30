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
        precondition(points.points == ["1":point, "2":point])
        let stranger = try RequestGeocoder(owner: "bob").resolve([first], defaults: defaults)
        precondition(stranger.points.isEmpty)
        precondition(MapRequest.ownWarehouse("Склад", user: "1", assignees: ["1", "1"]) == "Склад")
        for ids: [String?] in [[], [nil], ["2"], ["1", "2"]] {
            precondition(MapRequest.ownWarehouse("Склад", user: "1", assignees: ids) == nil)
        }
        // Public OSM index samples, unrelated to any customer request.
        let actual = [
            "Республика Крым, г. Алушта, ул. 15-го Апреля, д. 10",
            "Алушта, 15-го Апреля улица, 10",
            "Алушта, ул. 15-го Апреля, д. 29/31",
            "Алушта, ул. 15-го Апреля, д. 35Г",
            "Алушта, ул. 15-го Апреля, д. 10Я",
            "Алушта, ул. 15-го Апреля, д. 10, корп. 999",
            "",
            "Алушта, ул. 15-го Апреля, д. 29/31Я",
            "Алушта, ул. 15-го Апреля, д. 10, стр. 999",
            "ул. 15-го Апреля, д. 10",
            "Алушта, ул. 15-го Апреля",
            "Алушта, ул. 15-го Апреля, д. 10"
        ].enumerated().map { MapRequest(id: String($0.offset), type: "", address: $0.element) }
        let osm = try geo.resolve(actual, defaults: defaults)
        precondition(Set(osm.points.keys) == ["0","1","2","3","11"], "Unexpected matches: \(osm.points.keys)")
        precondition(osm.manual.isEmpty && osm.points["0"] == osm.points["1"])
        precondition(osm.points["4"] == nil && osm.points["7"] == nil)
        geo.save(point, for: actual[4], defaults: defaults)
        let letter = try geo.resolve([actual[4], actual[11]], defaults: defaults)
        precondition(letter.points["4"] == point && letter.points["11"] == osm.points["11"])
        var override = actual[0]
        override.apiPoint = RequestPoint.api([("latitude", "46.2"), ("longitude", "35.2")])
        let api = try geo.resolve([override], defaults: defaults)
        precondition(api.points["0"] == override.apiPoint && api.manual.isEmpty)
        geo.save(point, for: override, defaults: defaults)
        let manual = try geo.resolve([override, actual[1]], defaults: defaults)
        precondition(manual.points["0"] == point && manual.points["1"] == point && manual.manual == ["0", "1"])
        geo.save(nil, for: override, defaults: defaults)
        let restored = try geo.resolve([actual[0]], defaults: defaults)
        precondition(restored.points["0"] == osm.points["0"] && restored.manual.isEmpty)
        let rows = (0..<1000).map { MapRequest(id: String($0), type: "Монтаж", address: $0 % 2 == 0 ? first.address : "Город, дом \($0)") }
        let time = try ContinuousClock().measure {
            let found = try geo.resolve(rows, defaults: defaults)
            precondition(found.points.count == 500)
        }
        geo.save(nil, for: same, defaults: defaults)
        let cleared = try geo.resolve([first], defaults: defaults)
        precondition(cleared.points.isEmpty)
        print("Map tests passed. 1000 rows, 501 distinct addresses, 500 cache hits: \(time)")
    }
}
