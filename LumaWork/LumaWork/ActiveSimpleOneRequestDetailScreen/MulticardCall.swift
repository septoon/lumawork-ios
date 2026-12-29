import Foundation

nonisolated struct CallSettings: Decodable {
    let version: Int
    let config: Config

    struct Config: Decodable {
        let schema: Int
        let routes: [Route]
    }

    struct Route: Decodable {
        let type, recipient: String
        let blocks: [Block]
    }

    struct Block: Decodable {
        let source, value, match, mode, prefix, suffix, symbol: String
        let enabled: Bool
        let index, start, count, pad, pauses: Int

        var valid: Bool {
            guard ["fixed","pause","tid","suts","number","model","pos","pin","recipient"].contains(source),
                  ["all","first","last","range"].contains(mode),
                  (1...32).contains(index), (1...64).contains(start), (1...64).contains(count),
                  (0...32).contains(pad), (1...5).contains(pauses), [",",";"].contains(symbol),
                  match.wholeMatch(of: #/[A-Za-z0-9]{0,16}/#) != nil,
                  [value, prefix, suffix].allSatisfy({ $0.wholeMatch(of: #/[0-9]{0,16}/#) != nil }) else { return false }
            return !enabled || source == "pause" || size > 0
        }

        var size: Int {
            if source == "pause" { return pauses }
            let available = source == "fixed" ? value.count : source == "recipient" ? 1 : 64
            let length = mode == "all" ? available : count
            guard length > 0, length + (mode == "range" ? start - 1 : 0) <= available else { return 0 }
            return max(length, pad) + prefix.count + suffix.count
        }

        func render(_ fields: [String: String]) -> String? {
            if source == "pause" { return String(repeating: symbol, count: pauses) }
            var raw = source == "fixed" ? value : fields[source] ?? ""
            if source == "tid" {
                let ids = raw.split(separator: ",", omittingEmptySubsequences: false)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { $0.uppercased().hasPrefix(match.uppercased()) }
                guard ids.count >= index else { return nil }
                raw = ids[index - 1]
            }
            var digits = raw.utf8.filter { (48...57).contains($0) }
            guard (1...64).contains(digits.count) else { return nil }
            if mode != "all" {
                let offset = mode == "last" ? digits.count - count : mode == "range" ? start - 1 : 0
                guard offset >= 0, offset + count <= digits.count else { return nil }
                digits = Array(digits[offset..<(offset + count)])
            }
            return prefix + String(repeating: "0", count: max(0, pad - digits.count)) + String(decoding: digits, as: UTF8.self) + suffix
        }
    }

    static func decode(_ data: Data) -> Self? {
        guard data.count <= 512000, let result = try? JSONDecoder().decode(Self.self, from: data),
              result.version >= 0, result.config.schema == 1, (1...24).contains(result.config.routes.count) else { return nil }
        var keys = Set<String>()
        for route in result.config.routes {
            let active = route.blocks.filter(\.enabled)
            guard route.type.wholeMatch(of: #/\*|[A-Za-z0-9_-]{1,40}/#) != nil,
                  ["*","1","2"].contains(route.recipient), keys.insert(route.type + ":" + route.recipient).inserted,
                  (3...32).contains(route.blocks.count), route.blocks.allSatisfy(\.valid), active.count >= 3,
                  active[0].source == "fixed", active[0].value == "88007007321", active[0].mode == "all",
                  active[0].prefix.isEmpty, active[0].suffix.isEmpty, active[0].pad == 0,
                  active[1].source == "pause", active.last?.source != "pause",
                  active.reduce(0, { $0 + $1.size }) <= 160 else { return nil }
        }
        return keys.contains("*:*") ? result : nil
    }

    func number(type: String, recipient: String, fields: [String:String]) -> String? {
        for (kind, target) in [(type, recipient), (type, "*"), ("*", recipient), ("*", "*")] {
            guard let route = config.routes.first(where: { $0.type == kind && $0.recipient == target }) else { continue }
            var output = ""
            for block in route.blocks where block.enabled {
                guard let part = block.render(fields.merging(["recipient":recipient]) { _, new in new }) else { return nil }
                output += part
            }
            return output
        }
        return nil
    }
}

nonisolated struct MulticardCall {
    enum Recipient: String, CaseIterable {
        case merchant = "1"
        case coordinator = "2"
    }

    private var numbers: [Recipient:String] = [:]

    init?(terminal: String, requests: [String], type: String = "", fields: [String:String] = [:], settings: CallSettings? = nil) {
        guard let request = requests.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) })
            .first(where: { $0.wholeMatch(of: #/SUTSPROD-[0-9]{4,}/#) != nil }) else { return nil }
        if let settings {
            var input = fields
            input["tid"] = terminal
            input["suts"] = request
            for recipient in Recipient.allCases {
                numbers[recipient] = settings.number(type: type, recipient: recipient.rawValue, fields: input)
            }
        } else {
            let first = terminal.prefix { $0 != "," }.trimmingCharacters(in: .whitespacesAndNewlines)
            guard first.wholeMatch(of: #/[A-Za-z]*[0-9]{6,}/#) != nil else { return nil }
            for recipient in Recipient.allCases {
                numbers[recipient] = "88007007321,9,\(first.suffix(6)),\(request.suffix(4)),\(recipient.rawValue)"
            }
        }
        if numbers.isEmpty { return nil }
    }

    func number(_ recipient: Recipient) -> String? { numbers[recipient] }
}
