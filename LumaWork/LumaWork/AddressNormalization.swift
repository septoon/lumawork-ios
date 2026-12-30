import Foundation

nonisolated private struct Locality: Decodable {
    let oktmo, region, name, nameKey, municipality, adminCenter: String

    static let byName: [String: [Locality]] = {
        struct Directory: Decodable { let localities: [Locality] }
        guard let url = Bundle.main.url(forResource: "crimea-localities", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let directory = try? JSONDecoder().decode(Directory.self, from: data) else { return [:] }
        var index = [String: [String: Locality]]()
        for entry in directory.localities {
            for alias in [entry.name, entry.nameKey] {
                index[key(alias), default: [:]][entry.oktmo] = entry
            }
        }
        return index.mapValues { Array($0.values) }
    }()

    static func key(_ text: String) -> String {
        text.lowercased().replacingOccurrences(of: "ё", with: "е")
    }

    static func district(_ text: String) -> String {
        guard text.range(of: #"(?:^|\s)(округ|район|р-н|г\.о\.)(?:\s|$)"#, options: [.regularExpression, .caseInsensitive]) != nil else {
            return key(text)
        }
        return key(text).replacingOccurrences(of: #"(?:^|\s)(?:муниципальный|городской|округ|район|р-н|г\.о\.|город-курорт|город)(?=\s|$)"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }
}

extension String {
    nonisolated private static let routeCities = ["Алушта", "Ялта", "Севастополь", "Симферополь", "Джанкой"]

    nonisolated func normalizedAddressStartingFromAlushta(forMap: Bool = false) -> String {
        let parts = split(separator: ",").map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            .filter { !$0.isEmpty }
        var region: String?
        var district: String?
        var center: String?
        var result: String?
        var mapRegion: String?
        var tail = 0
        for (i, part) in parts.enumerated() {
            let raw = Locality.key(part)
            if raw.range(of: #"^\d{6}$"#, options: .regularExpression) != nil || ["россия", "рф"].contains(raw) { continue }
            let regionKey = raw.replacingOccurrences(of: ".", with: "")
                .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if ["республика крым", "крым", "респ крым", "крым респ"].contains(regionKey) {
                region = "крым"
                continue
            }
            let key = raw.replacingOccurrences(of: #"^(?:(?:г|с|п|пгт|пос)\.\s*|(?:город|г|село|с|п|пгт|поселок|пос)\s+)"#, with: "", options: .regularExpression)
            if key == "севастополь" {
                region = key
                result = "Севастополь"
                tail = i + 1
                continue
            }
            if raw.hasPrefix("ул.") || raw.hasPrefix("ул ") || raw.hasPrefix("улица ") { break }
            let area = Locality.district(raw)
            if area != raw {
                district = area
                continue
            }
            // A district may also follow the settlement, before the street.
            let next = i + 1 < parts.count ? Locality.key(parts[i + 1]) : ""
            let nextArea = Locality.district(next)
            let follows = nextArea != next && !next.hasPrefix("ул")
            let areaKey = follows ? nextArea : district
            // Only whole components in the locality prefix can match. Keep the remaining suffix intact.
            let candidates = (Locality.byName[key] ?? []).filter { entry in
                (region == nil || Locality.key(entry.region) == region) &&
                (areaKey == nil || Locality.district(entry.municipality) == areaKey) &&
                (center == nil || Locality.key(entry.adminCenter) == center)
            }
            if candidates.count == 1, let entry = candidates.first {
                center = Locality.key(entry.adminCenter)
                result = center == key ? entry.name : "\(entry.adminCenter), \(entry.name)"
                tail = i + (follows ? 2 : 1)
                if center != key {
                    mapRegion = entry.region
                    break
                }
                if entry.region == "Севастополь" { mapRegion = entry.region }
            } else if Locality.byName[next]?.contains(where: { Locality.key($0.adminCenter) == key }) == true {
                // The following settlement identifies an otherwise ambiguous administrative center.
                center = key
            } else if let city = Self.routeCities.first(where: { Locality.key($0) == key }) {
                center = key
                result = city
                tail = i + 1
            } else {
                break
            }
        }
        guard let result else { return parts.joined(separator: ", ") }
        let prefix = forMap ? [mapRegion, result].compactMap { $0 } : [result]
        return (prefix + parts.dropFirst(tail)).joined(separator: ", ")
    }

    nonisolated func normalizedAddressCommaSpacing() -> String {
        trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(
                of: "\\s*,\\s*",
                with: ", ",
                options: .regularExpression
            )
    }

    nonisolated func qualifiedRouteAddress() -> String {
        let address = normalizedAddressCommaSpacing()
        guard !address.isEmpty else { return address }
        let first = String(address.split(separator: ",").first ?? "")
        let cityPrefix = address.contains(",") && first.range(of: "^[\\p{L} .'-]+$", options: .regularExpression) != nil
            && first.range(of: "(?i)(?:^|\\s)(?:ул\\.?|улица|проспект|пр-кт|пр-т|переулок|пер\\.?|шоссе|набережная|наб\\.?|площадь|пл\\.?)(?:\\s|$)", options: .regularExpression) == nil
        let hasExplicitCity = cityPrefix || Self.routeCities.contains { address.localizedCaseInsensitiveContains($0) }
        return hasExplicitCity ? address : "Алушта, \(address)"
    }

    nonisolated func qualifiedAppleRouteAddress() -> String {
        // Apple can resolve "ул Набережная, д 9" to the street and discard the house.
        let address = qualifiedRouteAddress()
            .replacingOccurrences(
                of: "(^|[,\\s])ул(?:\\.\\s*|\\s+)",
                with: "$1улица ",
                options: [.regularExpression, .caseInsensitive]
            )
            .replacingOccurrences(
                of: "(^|[,\\s])(?:дом|д\\.?)\\s*(?=\\d)",
                with: "$1",
                options: [.regularExpression, .caseInsensitive]
            )
            .normalizedAddressCommaSpacing()

        var parts = address.components(separatedBy: ", ")
        guard parts.count == 3, parts[2].first?.isNumber == true else { return address }
        let streetWords = parts[1].lowercased(with: Locale(identifier: "ru_RU"))
            .split { $0.isWhitespace || $0 == "." }
        let streetTypes = ["улица", "проспект", "пр-т", "пр-кт", "переулок", "пер",
                           "шоссе", "ш", "площадь", "пл", "проезд", "пр-д", "бульвар", "б-р",
                           "тупик", "аллея", "наб"]
        let hasStreetType = streetWords.contains { streetTypes.contains(String($0)) }
            || (streetWords.count > 1 && streetWords.contains("набережная"))
        guard !hasStreetType else { return address }
        parts[1] = "улица \(parts[1])"
        return parts.joined(separator: ", ")
    }

    nonisolated func appleRouteStreetFallbackAddress() -> String? {
        let parts = qualifiedAppleRouteAddress().components(separatedBy: ", ")
        guard parts.count >= 3 else { return nil }
        let building = parts.dropFirst(2).joined(separator: ", ")
        guard !building.contains(where: \.isNumber),
              building.range(of: "\\b(?:б\\s*/\\s*н|без\\s+номера)\\b", options: [.regularExpression, .caseInsensitive]) != nil else { return nil }
        return parts.prefix(2).joined(separator: ", ")
    }
}

// Conservative identity: never merge different towns, house suffixes or building numbers.
extension String {
    nonisolated var routeCoordinateKey: String {
        qualifiedAppleRouteAddress().lowercased(with: Locale(identifier: "ru_RU"))
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
    }
}

extension String {
    nonisolated var yandexMapsURL: URL? {
        let trimmedAddress = normalizedAddressStartingFromAlushta(forMap: true)
        guard !trimmedAddress.isEmpty else { return nil }

        var components = URLComponents()
        components.scheme = "https"
        components.host = "yandex.ru"
        components.path = "/maps/"
        components.queryItems = [
            URLQueryItem(name: "text", value: trimmedAddress),
            URLQueryItem(name: "z", value: "16")
        ]

        return components.url
    }
}

// The OSM index has settlement names but no reliable municipality identifier.
nonisolated func ambiguousMapLocality(_ name: String) -> Bool {
    (Locality.byName[Locality.key(name)]?.count ?? 0) > 1
}
