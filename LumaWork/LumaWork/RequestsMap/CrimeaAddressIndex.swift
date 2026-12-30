import Foundation
import SQLite3

// Keys follow the bundled Geofabrik extract's lookup.py. Match only the complete house.
nonisolated struct CrimeaAddress {
    let locality: String
    let street: String
    let alternate: String
    let house: String
    let originalHouse: String

    // Manual keys always retain the full house, including its letter.
    var identity: String { [locality, min(street, alternate), house].joined(separator: "|") }

    private static let types = [
        "ул":"улица", "улица":"улица", "пер":"переулок", "переулок":"переулок",
        "просп":"проспект", "пр-т":"проспект", "пр-кт":"проспект", "проспект":"проспект",
        "ш":"шоссе", "шоссе":"шоссе", "наб":"набережная", "набережная":"набережная",
        "бул":"бульвар", "б-р":"бульвар", "бульвар":"бульвар", "пл":"площадь",
        "площадь":"площадь", "туп":"тупик", "тупик":"тупик", "проезд":"проезд", "пр-д":"проезд"
    ]
    private static let suffix = try! NSRegularExpression(pattern:
        #"(?:,\s*|\s+)(?:дом|д)?\.?\s*(\d+\s*[а-яa-z]?(?:\s*[/\-]\s*\d+[а-яa-z]?)*(?:[, ]*(?:корпус|корп|к|строение|стр|с)\.?\s*\d+[а-яa-z]?(?:[/\-]\d+[а-яa-z]?)*)*)$"#)
    private static let prefix = #"^(?:г|город|с|село|п|пгт|поселок|пос)(?:\.\s*|\s+)"#
    private static let streetStart = #"\s+(?=(?:ул|улица|пер|переулок|просп|проспект|пр-т|пр-кт|наб|ш|б-р|бул|пл|туп|пр-д|проезд)(?:\.|\s)\s*\S)"#

    init?(_ normalized: String) {
        let text = normalized.lowercased().replacingOccurrences(of: "ё", with: "е")
        guard let match = Self.suffix.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let part = Range(match.range(at: 1), in: text), let end = Range(match.range, in: text) else { return nil }
        let number = text[part].filter { !$0.isWhitespace }
        originalHouse = number
        house = number.replacingOccurrences(of: #",?(?:корпус|корп|к)\.?(?=\d)"#, with: "к", options: .regularExpression)
            .replacingOccurrences(of: #",?(?:строение|стр|с)\.?(?=\d)"#, with: "стр.", options: .regularExpression)
        var parts = text[..<end.lowerBound].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let tail = parts.last else { return nil }
        if let split = tail.range(of: Self.streetStart, options: .regularExpression) {
            parts.removeLast()
            parts += [String(tail[..<split.lowerBound]), String(tail[split.upperBound...])]
        }
        guard parts.count >= 2, let road = parts.popLast(), let city = parts.popLast() else { return nil }
        let name = city.replacingOccurrences(of: Self.prefix, with: "", options: .regularExpression)
        guard !name.isEmpty, !ambiguousMapLocality(name),
              name.range(of: #"\b(район|округ|р-н|ул|улица)\b"#, options: .regularExpression) == nil else { return nil }
        locality = name
        var words = road.split { !$0.isLetter && !$0.isNumber && $0 != "-" && $0 != "/" }.map(String.init)
        guard let first = words.first, let last = words.last else { return nil }
        if words.count == 2, let a = Self.types[first], let b = Self.types[last] {
            words = [b, a]
        } else if let kind = Self.types[first] {
            words.removeFirst()
            words.append(kind)
        } else if let kind = Self.types[last] {
            words[words.count - 1] = kind
        }
        street = words.joined(separator: " ")
        // A name such as Набережная is also a road type in the OSM key generator.
        alternate = words.count == 2 && Self.types[words[0]] != nil && Self.types[words[1]] != nil
            ? words.reversed().joined(separator: " ") : street
    }
}

// A connection and its prepared statement live only for one background lookup batch.
nonisolated final class CrimeaAddressIndex {
    private var db: OpaquePointer?
    private var statement: OpaquePointer?
    private static let query = """
        SELECT locality_key, latitude, longitude, geometry_source
        FROM address
        WHERE locality_key IN (SELECT ?1 UNION SELECT locality_key FROM locality_alias WHERE alias_key=?1)
          AND street_key IN (?2,?3) AND house_key IN (?4,?5)
        ORDER BY locality_source!='explicit', geometry_source!='polygon', osm_id
        """

    init?(url: URL? = Bundle.main.url(forResource: "crimea-addresses-20261229", withExtension: "sqlite")) {
        guard let url, sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              sqlite3_prepare_v2(db, Self.query, -1, &statement, nil) == SQLITE_OK else { return nil }
    }

    deinit {
        sqlite3_finalize(statement)
        sqlite3_close(db)
    }

    func lookup(_ address: CrimeaAddress) -> RequestPoint? {
        defer { sqlite3_reset(statement) }
        for (i, value) in [address.locality, address.street, address.alternate, address.house, address.originalHouse].enumerated() {
            guard sqlite3_bind_text(statement, Int32(i + 1), value, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK else { return nil }
        }
        var points = [RequestPoint]()
        var locality: String?
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { return points.first }
            guard result == SQLITE_ROW, !Task.isCancelled else { return nil }
            let key = String(cString: sqlite3_column_text(statement, 0))
            let geometry = String(cString: sqlite3_column_text(statement, 3))
            let point = RequestPoint(latitude: sqlite3_column_double(statement, 1), longitude: sqlite3_column_double(statement, 2))
            guard geometry == "polygon" || geometry == "point", point.valid,
                  locality == nil || locality == key, !ambiguousMapLocality(key),
                  points.allSatisfy({ $0.distance(to: point) <= 25 }) else { return nil }
            locality = key
            points.append(point)
        }
    }
}

extension RequestPoint {
    nonisolated func distance(to other: Self) -> Double {
        let rad = Double.pi / 180
        let x = sin((latitude - other.latitude) * rad / 2)
        let y = sin((longitude - other.longitude) * rad / 2)
        return 12_742_000 * asin(min(1, sqrt(x*x + cos(latitude * rad) * cos(other.latitude * rad) * y*y)))
    }
}
