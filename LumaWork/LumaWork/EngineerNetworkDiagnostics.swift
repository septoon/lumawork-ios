import CoreTelephony
import Darwin
import Foundation
import Network

nonisolated enum EngineerNetworkKind: String, CaseIterable, Identifiable, Sendable {
    case cellular, wifi, ethernet

    var id: Self { self }

    var type: NWInterface.InterfaceType {
        switch self {
        case .wifi: .wifi
        case .cellular: .cellular
        case .ethernet: .wiredEthernet
        }
    }

    var title: String {
        switch self {
        case .wifi: "Wi‑Fi"
        case .cellular: "Мобильная сеть"
        case .ethernet: "Ethernet"
        }
    }

    var tileTitle: String { self == .cellular ? "Мобильная" : title }

}

nonisolated struct EngineerNetworkAddress: Hashable, Sendable {
    let family: Int32
    let address: String
    let prefix: Int?
    let mask: String?

    var title: String { family == AF_INET ? "IPv4" : "IPv6" }
    var cidr: String {
        let host = Self.withoutScope(address)
        return prefix.map { "\(host)/\($0)" } ?? host
    }

    static func withoutScope(_ address: String) -> String {
        String(address.prefix(while: { $0 != "%" }))
    }
}

nonisolated struct EngineerNetworkLink: Equatable, Sendable {
    let name: String
    var isRunning = false
    var addresses: [EngineerNetworkAddress] = []

    static func readAll() -> [String: Self] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let head else { return [:] }
        defer { freeifaddrs(head) }

        var links: [String: Self] = [:]
        for pointer in sequence(first: head, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            guard let name = entry.ifa_name, entry.ifa_flags & UInt32(IFF_LOOPBACK) == 0 else { continue }
            let interfaceName = String(cString: name)
            var link = links[interfaceName] ?? Self(name: interfaceName)
            let ready = UInt32(IFF_UP | IFF_RUNNING)
            link.isRunning = entry.ifa_flags & ready == ready
            if let address = entry.ifa_addr, let ip = readAddress(address, mask: entry.ifa_netmask),
               !link.addresses.contains(ip) {
                link.addresses.append(ip)
            }
            links[interfaceName] = link
        }
        return links
    }

    static func name(for address: String?, in links: [String: Self]) -> String? {
        guard let address else { return nil }
        let components = address.split(separator: "%", maxSplits: 1)
        guard let host = components.first else { return nil }
        let scope = components.dropFirst().first
        let names = links.values.filter { link in
            (scope == nil || scope == link.name[...]) && link.addresses.contains {
                let local = EngineerNetworkAddress.withoutScope($0.address)
                if local == host { return true }
                guard $0.family == AF_INET6, let candidate = IPv6Address(String(host)) else { return false }
                return IPv6Address(local) == candidate
            }
        }.map(\.name)
        return names.count == 1 ? names.first : nil
    }

    static func route(to host: String, in links: [String: Self]) -> String? {
        var hints = addrinfo()
        hints.ai_flags = AI_NUMERICHOST | AI_NUMERICSERV
        hints.ai_socktype = SOCK_DGRAM
        var result: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, "443", &hints, &result) == 0, let result else { return nil }
        defer { freeaddrinfo(result) }

        let remote = result.pointee
        let fd = socket(remote.ai_family, remote.ai_socktype, remote.ai_protocol)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        // Read the route selected for a datagram socket without sending a datagram.
        guard connect(fd, remote.ai_addr, remote.ai_addrlen) == 0 else { return nil }
        var local = sockaddr_storage()
        var length = socklen_t(MemoryLayout<sockaddr_storage>.size)
        return withUnsafeMutablePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                guard getsockname(fd, address, &length) == 0 else { return nil }
                return name(for: numericAddress(address), in: links)
            }
        }
    }

    private static func readAddress(
        _ pointer: UnsafePointer<sockaddr>, mask: UnsafePointer<sockaddr>?
    ) -> EngineerNetworkAddress? {
        let family = Int32(pointer.pointee.sa_family)
        guard family == AF_INET || family == AF_INET6, let address = numericAddress(pointer) else { return nil }
        return EngineerNetworkAddress(
            family: family,
            address: address,
            prefix: mask.flatMap { prefixLength($0, family: family) },
            mask: family == AF_INET ? mask.flatMap(numericAddress) : nil
        )
    }

    private static func numericAddress(_ pointer: UnsafePointer<sockaddr>) -> String? {
        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(pointer, socklen_t(pointer.pointee.sa_len), &host, socklen_t(host.count),
                          nil, 0, NI_NUMERICHOST) == 0 else { return nil }
        return String(cString: host)
    }

    private static func prefixLength(_ mask: UnsafePointer<sockaddr>, family: Int32) -> Int? {
        let offset = family == AF_INET ? 4 : 8 // sin_addr or sin6_addr
        let byteCount = family == AF_INET ? 4 : 16
        let length = Int(mask.pointee.sa_len)
        let bytes = UnsafeRawPointer(mask).assumingMemoryBound(to: UInt8.self)
        var ones = 0
        var sawZero = false
        for index in 0..<byteCount {
            let byte = offset + index < length ? bytes[offset + index] : 0
            for bit in (0..<8).reversed() {
                if byte & (1 << bit) == 0 {
                    sawZero = true
                } else if sawZero {
                    return nil
                } else {
                    ones += 1
                }
            }
        }
        return ones
    }
}

@Observable
final class EngineerNetworkDiagnostics {
    struct Route: Equatable {
        var ipv4: String?
        var ipv6: String?
    }

    struct Connection: Equatable {
        let id: UUID
        let detectedAt: TimeInterval
        let links: [EngineerNetworkLink]
        let gateways: [String]

        static func update(
            _ previous: Self?, links: [EngineerNetworkLink], gateways: [String],
            connected: Bool, replaced: Bool, at now: TimeInterval
        ) -> Self? {
            guard connected else { return nil }
            if let previous, !replaced, previous.links == links, previous.gateways == gateways {
                return previous
            }
            return Self(id: UUID(), detectedAt: now, links: links, gateways: gateways)
        }
    }

    private(set) var route = Route()
    private(set) var defaultPath: NWPath?
    private(set) var paths: [EngineerNetworkKind: NWPath] = [:]
    private(set) var links: [String: EngineerNetworkLink] = [:]
    private(set) var connections: [EngineerNetworkKind: Connection] = [:]
    private(set) var cellularTechnology: String?
    #if os(iOS) && !targetEnvironment(simulator)
    @ObservationIgnored private lazy var telephony = CTTelephonyNetworkInfo()
    @ObservationIgnored private var dataService: String?
    #endif

    private var interfaces: [NWInterface] {
        (defaultPath?.availableInterfaces ?? []) + paths.values.flatMap(\.availableInterfaces)
    }

    func interfaceNames(for kind: EngineerNetworkKind) -> [String] {
        Set(interfaces.filter { $0.type == kind.type }.map(\.name)).sorted()
    }

    func kind(forInterface name: String) -> EngineerNetworkKind? {
        guard let type = interfaces.first(where: { $0.name == name })?.type else { return nil }
        return EngineerNetworkKind.allCases.first { $0.type == type }
    }

    func scopedPath(for kind: EngineerNetworkKind) -> NWPath? {
        guard let path = paths[kind], path.status == .satisfied, path.usesInterfaceType(kind.type),
              path.availableInterfaces.count == 1, path.availableInterfaces.first?.type == kind.type else { return nil }
        return path
    }

    func gateways(for kind: EngineerNetworkKind) -> [String] {
        let names = Set(interfaceNames(for: kind))
        var addresses = Set<String>()
        for path in [paths[kind], defaultPath].compactMap({ $0 }) where path.status == .satisfied {
            for endpoint in path.gateways {
                let interface = endpoint.interface ?? (path.availableInterfaces.count == 1
                    ? path.availableInterfaces.first : nil)
                guard let interface, interface.type == kind.type, names.contains(interface.name),
                      case .hostPort(let host, _) = endpoint else { continue }
                switch host {
                case .ipv4, .ipv6:
                    addresses.insert(EngineerNetworkAddress.withoutScope(String(describing: host)))
                default: break
                }
            }
        }
        return addresses.sorted()
    }

    func confirmedRoute(for kind: EngineerNetworkKind) -> String? {
        let names = Set([route.ipv4, route.ipv6].compactMap { $0 })
        guard defaultPath?.status == .satisfied, defaultPath?.usesInterfaceType(kind.type) == true,
              names.count == 1, let name = names.first,
              kind == self.kind(forInterface: name), links[name]?.isRunning == true else { return nil }
        return name
    }

    func monitor() async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.observe(nil) }
            for kind in EngineerNetworkKind.allCases {
                group.addTask { await self.observe(kind) }
            }
            group.addTask {
                while !Task.isCancelled {
                    await self.refreshLinks()
                    do { try await Task.sleep(for: .seconds(4)) } catch { break }
                }
            }
        }
    }

    private func observe(_ kind: EngineerNetworkKind?) async {
        let monitor = kind.map { NWPathMonitor(requiredInterfaceType: $0.type) } ?? NWPathMonitor()
        defer { monitor.cancel() }
        for await path in monitor {
            guard !Task.isCancelled else { return }
            if let kind {
                paths[kind] = path
            } else {
                defaultPath = path
            }
            refreshLinks()
        }
    }

    private func refreshLinks() {
        let current = EngineerNetworkLink.readAll()
        if current != links { links = current }
        let updated = Route(
            ipv4: EngineerNetworkLink.route(to: "192.0.2.1", in: current),
            ipv6: EngineerNetworkLink.route(to: "2001:db8::1", in: current)
        )
        if updated != route { route = updated }
        refreshConnections()
    }

    private func refreshConnections() {
        var cellularChanged = false
        #if os(iOS) && !targetEnvironment(simulator)
        let activeService = telephony.dataServiceIdentifier
        cellularChanged = dataService != activeService
        dataService = activeService
        let radio = activeService.flatMap { telephony.serviceCurrentRadioAccessTechnology?[$0] }
        let label = Self.radioLabel(radio)
        if label != cellularTechnology { cellularTechnology = label }
        #endif

        var observed = connections
        for kind in EngineerNetworkKind.allCases {
            let activeLinks = interfaceNames(for: kind).compactMap { name -> EngineerNetworkLink? in
                guard var link = links[name], link.isRunning else { return nil }
                link.addresses.sort { $0.cidr < $1.cidr }
                return link
            }
            let hasPath = paths[kind]?.status == .satisfied && paths[kind]?.usesInterfaceType(kind.type) == true
            let connected = !activeLinks.isEmpty && (hasPath || activeLinks.contains { !$0.addresses.isEmpty })
            observed[kind] = Connection.update(
                observed[kind], links: activeLinks, gateways: gateways(for: kind), connected: connected,
                replaced: kind == .cellular && cellularChanged, at: ProcessInfo.processInfo.systemUptime
            )
        }
        if observed != connections { connections = observed }
    }

    #if os(iOS) && !targetEnvironment(simulator)
    private static func radioLabel(_ technology: String?) -> String? {
        switch technology {
        case CTRadioAccessTechnologyNR, CTRadioAccessTechnologyNRNSA: "5G"
        case CTRadioAccessTechnologyLTE: "LTE"
        case CTRadioAccessTechnologyWCDMA, CTRadioAccessTechnologyHSDPA, CTRadioAccessTechnologyHSUPA,
             CTRadioAccessTechnologyCDMAEVDORev0, CTRadioAccessTechnologyCDMAEVDORevA,
             CTRadioAccessTechnologyCDMAEVDORevB, CTRadioAccessTechnologyeHRPD: "3G"
        case CTRadioAccessTechnologyGPRS, CTRadioAccessTechnologyEdge, CTRadioAccessTechnologyCDMA1x: "2G"
        default: nil
        }
    }
    #endif
}
