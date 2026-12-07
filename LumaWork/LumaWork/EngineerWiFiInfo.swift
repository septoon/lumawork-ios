import CoreLocation
import NetworkExtension
import Observation

@Observable
final class EngineerWiFiInfo: NSObject, CLLocationManagerDelegate {
    struct Context: Equatable {
        let connection: UUID
    }

    struct Details: Equatable {
        let name: String
        let accessPoint: String
        let security: String?
    }

    enum PermissionAction: Equatable {
        case allowLocation
        case allowPreciseLocation

        var title: String {
            switch self {
            case .allowLocation: "Разрешить доступ к названию Wi‑Fi"
            case .allowPreciseLocation: "Разрешить точную геопозицию для Wi‑Fi"
            }
        }
    }

    static var isEnabled: Bool {
        #if targetEnvironment(simulator)
        false
        #else
        Bundle.main.object(forInfoDictionaryKey: "LUMAWORK_WIFI_DETAILS_ENABLED") as? Bool == true
        #endif
    }

    private(set) var permissionAction: PermissionAction?
    private(set) var revision = UUID()
    private var context: Context?
    private var details: Details?
    @ObservationIgnored private var manager: CLLocationManager?
    @ObservationIgnored private var observationID: UUID?

    func snapshot(for context: Context?) -> Details? {
        guard let context, self.context == context else { return nil }
        return details
    }

    func observe(_ context: Context?) async {
        let id = UUID()
        observationID = id
        self.context = context
        replaceDetails(nil)
        permissionAction = nil
        guard context != nil, Self.isEnabled else { return }
        if manager == nil {
            let manager = CLLocationManager()
            self.manager = manager
            manager.delegate = self
        }
        updatePermissionAction()
        defer {
            if observationID == id {
                self.context = nil
                replaceDetails(nil)
                permissionAction = nil
            }
        }
        while !Task.isCancelled {
            let network = await NEHotspotNetwork.fetchCurrent()
            guard !Task.isCancelled, observationID == id else { return }
            if manager?.authorizationStatus != .denied, manager?.authorizationStatus != .restricted,
               let network, !network.ssid.isEmpty, !network.bssid.isEmpty {
                let security: String?
                switch network.securityType {
                case .open: security = "Открытая сеть"
                case .WEP: security = "WEP"
                case .personal: security = "Персональная (WPA)"
                case .enterprise: security = "Корпоративная (WPA)"
                default: security = nil
                }
                replaceDetails(Details(name: network.ssid, accessPoint: network.bssid, security: security))
            } else {
                replaceDetails(nil)
            }
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
        }
    }

    func requestPermission() {
        guard context != nil else { return }
        switch permissionAction {
        case .allowLocation: manager?.requestWhenInUseAuthorization()
        case .allowPreciseLocation:
            manager?.requestTemporaryFullAccuracyAuthorization(withPurposeKey: "WiFiNetworkDetails")
        case nil: break
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor [weak self] in self?.updatePermissionAction() }
    }

    private func updatePermissionAction() {
        guard context != nil, let manager else { return }
        switch manager.authorizationStatus {
        case .notDetermined:
            permissionAction = .allowLocation
        case .authorizedWhenInUse, .authorizedAlways:
            permissionAction = manager.accuracyAuthorization == .reducedAccuracy ? .allowPreciseLocation : nil
        default:
            permissionAction = nil
            replaceDetails(nil)
        }
    }

    private func replaceDetails(_ updated: Details?) {
        guard details != updated else { return }
        if details?.accessPoint != updated?.accessPoint || details?.name != updated?.name {
            revision = UUID()
        }
        details = updated
    }
}
