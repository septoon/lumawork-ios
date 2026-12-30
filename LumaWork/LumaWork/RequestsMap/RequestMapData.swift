import Foundation
import CryptoKit

nonisolated struct RequestPoint: Codable, Hashable, Sendable {
    let latitude: Double
    let longitude: Double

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

/// Only user-confirmed pins. Never import the Apple route cache or infer a city centre.
nonisolated struct RequestGeocoder: Sendable {
    let owner: String

    private func key(_ value: String) -> String {
        let bytes = SHA256.hash(data: Data("\(owner.utf8.count):\(owner)\(value)".utf8))
        return "request-pin.v1." + Data(bytes).base64EncodedString()
    }

    func addressKey(_ address: String, id: String) -> String {
        let normalized = address.normalizedAddressStartingFromAlushta(forMap: true)
            .lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return key(normalized.isEmpty ? "request:\(id)" : "address:\(normalized)")
    }

    func resolve(_ requests: [MapRequest], defaults: UserDefaults = .standard) throws -> [String: RequestPoint] {
        var byID: [String: RequestPoint] = [:]
        var keys: [String: String] = [:]
        let saved = defaults.dictionary(forKey: key("pins")) ?? [:]
        guard !saved.isEmpty else { return [:] }
        for request in requests {
            try Task.checkCancellation()
            let cacheKey = keys[request.address] ?? addressKey(request.address, id: request.id)
            if !request.address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                keys[request.address] = cacheKey
            }
            if let data = saved[cacheKey] as? Data, let point = try? JSONDecoder().decode(RequestPoint.self, from: data),
               point.valid { byID[request.id] = point }
        }
        return byID
    }

    func save(_ point: RequestPoint?, for request: MapRequest, defaults: UserDefaults = .standard) {
        guard !owner.isEmpty, point?.valid != false else { return }
        var saved = defaults.dictionary(forKey: key("pins")) ?? [:]
        saved[addressKey(request.address, id: request.id)] = point.flatMap { try? JSONEncoder().encode($0) }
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
