import Foundation
import CryptoKit

nonisolated struct RequestPoint: Codable, Hashable, Sendable {
    let latitude: Double
    let longitude: Double

    static func api(_ fields: [(String, String)]) -> Self? {
        func value(_ keys: Set<String>) -> Double? {
            let values = fields.filter { keys.contains($0.0.trimmingCharacters(in: .whitespaces).lowercased()) }
            guard values.count == 1 else { return nil }
            return Double(values[0].1.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: "."))
        }
        guard let lat = value(["latitude", "широта"]), let lon = value(["longitude", "долгота"]) else { return nil }
        let point = Self(latitude: lat, longitude: lon)
        return point.valid ? point : nil
    }

    var valid: Bool {
        (-85.05112878...85.05112878).contains(latitude) && (-180...180).contains(longitude)
            && (latitude != 0 || longitude != 0)
    }
}

nonisolated struct MapRequest: Identifiable, Equatable, Sendable {
    let id: String
    let type: String
    let address: String
    var priority = ""
    var deadline: Date?
    var apiPoint: RequestPoint?

    var urgent: Bool {
        priority.lowercased().split(whereSeparator: { !$0.isLetter }).contains {
            ["критический", "критичный", "высокий", "срочно", "срочный", "urgent", "critical", "high"].contains($0)
        }
    }

    static func ownWarehouse(_ address: String?, user: String?, assignees: [String?]) -> String? {
        guard let user, !user.isEmpty, !assignees.isEmpty,
              assignees.allSatisfy({ $0 == user }) else { return nil }
        return address
    }
}

nonisolated struct ResolvedRequestPoints {
    var points: [String: RequestPoint] = [:]
    var manual: Set<String> = []
}

/// Only manual overrides are persisted. OSM results follow the installed database version.
nonisolated struct RequestGeocoder: Sendable {
    let owner: String

    private func key(_ value: String) -> String {
        let bytes = SHA256.hash(data: Data("\(owner.utf8.count):\(owner)\(value)".utf8))
        return "request-pin.v1." + Data(bytes).base64EncodedString()
    }

    private func normalized(_ address: String) -> String {
        address.normalizedAddressStartingFromAlushta(forMap: true)
            .lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private func overrideKey(_ address: CrimeaAddress?, legacy: String) -> String {
        address.map { key("house:" + $0.identity) } ?? legacy
    }

    func addressKey(_ address: String, id: String) -> String {
        let value = normalized(address)
        return overrideKey(CrimeaAddress(value), legacy: key(value.isEmpty ? "request:\(id)" : "address:\(value)"))
    }

    func resolve(_ requests: [MapRequest], defaults: UserDefaults = .standard) throws -> ResolvedRequestPoints {
        var result = ResolvedRequestPoints()
        var parsed = [String: (String, CrimeaAddress?)]()
        var searched = Set<String>()
        var matches = [String: RequestPoint]()
        let saved = defaults.dictionary(forKey: key("pins")) ?? [:]
        lazy var index = CrimeaAddressIndex()
        for request in requests {
            try Task.checkCancellation()
            if parsed[request.address] == nil {
                let text = normalized(request.address)
                parsed[request.address] = (text, CrimeaAddress(text))
            }
            guard let (text, address) = parsed[request.address] else { continue }
            let id = request.id
            let legacy = key(text.isEmpty ? "request:\(id)" : "address:\(text)")
            let cacheKey = overrideKey(address, legacy: legacy)
            if let data = (saved[cacheKey] ?? saved[legacy]) as? Data, let point = try? JSONDecoder().decode(RequestPoint.self, from: data),
               point.valid {
                result.points[id] = point
                result.manual.insert(id)
            } else if let api = request.apiPoint, api.valid {
                result.points[id] = api
            } else if !text.isEmpty {
                if searched.insert(text).inserted, let address {
                    matches[text] = index?.lookup(address)
                }
                result.points[id] = matches[text]
            }
        }
        return result
    }

    func save(_ point: RequestPoint?, for request: MapRequest, defaults: UserDefaults = .standard) {
        guard !owner.isEmpty, point?.valid != false else { return }
        var saved = defaults.dictionary(forKey: key("pins")) ?? [:]
        let text = normalized(request.address)
        let legacy = key(text.isEmpty ? "request:\(request.id)" : "address:\(text)")
        let canonical = overrideKey(CrimeaAddress(text), legacy: legacy)
        saved.removeValue(forKey: legacy)
        saved[canonical] = point.flatMap { try? JSONEncoder().encode($0) }
        defaults.set(saved, forKey: key("pins"))
    }
}

nonisolated struct RequestPin: Equatable {
    let id: String
    let point: RequestPoint
    let type: String
    let urgent: Bool
    let overdue: Bool
}
