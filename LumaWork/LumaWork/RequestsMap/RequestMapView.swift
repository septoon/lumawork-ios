import Combine
import SwiftUI
import MapLibre
import CoreLocation
import Network

private extension RequestPoint {
    var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }
}

struct RequestMapView: UIViewRepresentable {
    let controller: RequestMapController
    let pins: [RequestPin]
    let warehouse: RequestPoint?
    let selected: ([String]) -> Void
    @Environment(\.colorScheme) private var scheme
    @AppStorage(AppAppearanceMode.storageKey) private var appearance = AppAppearanceMode.system.rawValue
    private var dark: Bool { (AppAppearanceMode(rawValue: appearance)?.colorScheme ?? scheme) == .dark }

    func makeUIView(context: Context) -> MLNMapView { controller.view(dark: dark) }

    func updateUIView(_ view: MLNMapView, context: Context) {
        controller.update(dark: dark, pins: pins, warehouse: warehouse,
                          selected: selected)
    }
}

@MainActor final class RequestMapController: NSObject, ObservableObject, @preconcurrency MLNMapViewDelegate, @preconcurrency CLLocationManagerDelegate {
    @Published var failed = false
    @Published var offline = false
    @Published var locationError: String?
    private static let configureNetwork: Void = {
        let config = URLSessionConfiguration.ephemeral
        config.httpMaximumConnectionsPerHost = 4
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        MLNNetworkConfiguration.sharedManager.sessionConfiguration = config
    }()
    private var map: MLNMapView?
    private var loadTimeout: Task<Void, Never>?
    private var dark = false
    private var didFit = false
    private var pins: [RequestPin] = []
    private var warehouse: RequestPoint?
    private(set) var highlighted: String?
    private var selected: (([String]) -> Void)?
    private var location: CLLocationManager?
    private let network = NWPathMonitor()
    private var icons: [String: String] = [:]
    private var source: MLNShapeSource?
    private var depot: MLNShapeSource?
    private var focus: MLNShapeSource?
    private var position: MLNShapeSource?
    private var currentPoint: RequestPoint?

    private func styleURL(_ dark: Bool) -> URL {
        let name = dark ? "dark" : "liberty"
        return Bundle.main.url(forResource: "ofm-" + name, withExtension: "json")
            ?? URL(string: "https://tiles.openfreemap.org/styles/" + name)!
    }

    func view(dark: Bool) -> MLNMapView {
        if let map { return map }
        self.dark = dark
        _ = Self.configureNetwork
        let view = MLNMapView(frame: .zero, styleURL: styleURL(dark))
        map = view
        view.delegate = self
        watchLoading()
        view.prefetchesTiles = false
        view.maximumZoomLevel = 19.9
        view.logoView.isHidden = true
        view.attributionButton.isHidden = true // Permanent linked credits live above the cards.
        view.automaticallyAdjustsContentInset = false
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        for case let other as UITapGestureRecognizer in view.gestureRecognizers ?? [] where other.numberOfTapsRequired > 1 {
            tap.require(toFail: other)
        }
        view.addGestureRecognizer(tap)
        view.compassView.isHidden = true
        network.pathUpdateHandler = { [weak self] path in
            Task { @MainActor [weak self] in self?.offline = path.status == .unsatisfied }
        }
        network.start(queue: DispatchQueue(label: "requests.map.network"))
        return view
    }

    func cancelLocation() {
        location?.delegate = nil
        location?.stopUpdatingLocation()
        location = nil
    }

    func stop() {
        cancelLocation()
        selected = nil
    }

    deinit { network.cancel(); loadTimeout?.cancel() }

    func update(dark: Bool, pins: [RequestPin], warehouse: RequestPoint?,
                selected: @escaping ([String]) -> Void) {
        self.selected = selected
        let changed = self.pins != pins
        let warehouseChanged = self.warehouse != warehouse
        self.pins = pins
        self.warehouse = warehouse
        if self.dark != dark {
            self.dark = dark
            clearSources()
            map?.styleURL = styleURL(dark)
            watchLoading()
        } else if let map, let style = map.style, source != nil {
            if changed { render(style) }
            if warehouseChanged { depot?.shape = feature(warehouse) }
            if changed { updateFocus() }
            if !didFit { fit() }
        }
    }

    private func clearSources() {
        source = nil
        depot = nil
        focus = nil
        position = nil
    }

    func reload() {
        clearSources()
        failed = false
        watchLoading()
        map?.reloadStyle(self)
    }

    private func watchLoading() {
        loadTimeout?.cancel()
        loadTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            if !Task.isCancelled { self?.failed = true }
        }
    }

    func mapViewDidFinishLoadingMap(_ mapView: MLNMapView) {
        loadTimeout?.cancel()
        failed = false
    }

    func mapViewDidFailLoadingMap(_ mapView: MLNMapView, withError error: Error) { failed = true }

    func mapView(_ mapView: MLNMapView, didFinishLoading style: MLNStyle) {
        guard mapView.styleURL == styleURL(dark) else { return }
        failed = false
        icons.removeAll()
        let requests = MLNShapeSource(identifier: "jobs", features: [], options: [
            .clustered: true, .clusterRadius: 48, .maximumZoomLevel: 20, .maximumZoomLevelForClustering: 19
        ])
        source = requests
        style.addSource(requests)
        let clusters = MLNCircleStyleLayer(identifier: "groups", source: requests)
        clusters.predicate = NSPredicate(format: "point_count > 1")
        clusters.circleRadius = NSExpression(forConstantValue: 19)
        clusters.circleColor = NSExpression(forConstantValue: UIColor.systemBlue)
        clusters.circleStrokeColor = NSExpression(forConstantValue: UIColor.white)
        clusters.circleStrokeWidth = NSExpression(forConstantValue: 2)
        style.addLayer(clusters)
        let labels = MLNSymbolStyleLayer(identifier: "totals", source: requests)
        labels.predicate = clusters.predicate
        labels.iconImageName = NSExpression(mglJSONObject: ["concat", "total-", ["to-string", ["get", "point_count"]]] as [Any])
        labels.iconAllowsOverlap = NSExpression(forConstantValue: true)
        style.addLayer(labels)

        let singles = MLNSymbolStyleLayer(identifier: "singles", source: requests)
        singles.predicate = NSPredicate(format: "pin != nil")
        singles.iconImageName = NSExpression(forKeyPath: "pin")
        singles.iconAllowsOverlap = NSExpression(forConstantValue: true)
        style.addLayer(singles)

        let depot = MLNShapeSource(identifier: "warehouse", shape: feature(warehouse), options: nil)
        self.depot = depot
        style.addSource(depot)
        let box = MLNSymbolStyleLayer(identifier: "box", source: depot)
        let icon = Image(systemName: "shippingbox.fill").font(.system(size: 20)).foregroundStyle(.white)
            .frame(width: 36, height: 36).background(.indigo, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(.white, lineWidth: 2))

        style.setImage(image(icon), forName: "warehouse-pin")
        box.iconImageName = NSExpression(forConstantValue: "warehouse-pin")
        box.iconOffset = NSExpression(forConstantValue: NSValue(cgVector: CGVector(dx: 0, dy: -41)))
        box.iconAllowsOverlap = NSExpression(forConstantValue: true)
        style.addLayer(box)
        focus = circle("focus", style: style, radius: 22, color: .clear, border: .systemOrange)
        position = circle("here", style: style, radius: 7, color: .systemBlue, border: .white)
        position?.shape = feature(currentPoint)
        render(style)
        updateFocus()
        if !didFit { fit() }
    }

    // Cluster numbers are local sprites. A slow glyph server cannot block the request layer.
    func mapView(_ mapView: MLNMapView, didFailToLoadImage imageName: String) -> UIImage? {
        guard imageName.hasPrefix("total-"), let count = Int(imageName.dropFirst(6)) else { return nil }
        return image(Text(String(count)).font(.system(size: 14, weight: .bold)).minimumScaleFactor(0.6)
            .lineLimit(1).foregroundStyle(.white).frame(width: 34, height: 34))
    }

    private func circle(_ id: String, style: MLNStyle, radius: Int, color: UIColor, border: UIColor) -> MLNShapeSource {
        let source = MLNShapeSource(identifier: id, features: [], options: nil)
        style.addSource(source)
        let layer = MLNCircleStyleLayer(identifier: id + "-circle", source: source)
        layer.circleRadius = NSExpression(forConstantValue: radius)
        layer.circleColor = NSExpression(forConstantValue: color)
        layer.circleStrokeColor = NSExpression(forConstantValue: border)
        layer.circleStrokeWidth = NSExpression(forConstantValue: 3)
        style.addLayer(layer)
        return source
    }

    private func image(_ view: some View) -> UIImage {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 3
        return renderer.uiImage ?? UIImage()
    }

    private func feature(_ point: RequestPoint?) -> MLNPointFeature? {
        guard let point else { return nil }
        let result = MLNPointFeature()
        result.coordinate = point.coordinate
        return result
    }

    private func render(_ style: MLNStyle) {
        let features = pins.compactMap { pin -> MLNPointFeature? in
            guard let f = feature(pin.point) else { return nil }
            let key = "\(pin.type)|\(pin.overdue)|\(pin.urgent)"
            if icons[key] == nil {
                let name = "job-\(icons.count)"
                let symbol = SimpleOneRequestTypeIcon(requestType: pin.type)
                    .frame(width: 21, height: 21).foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(ClosedRequestsScreen.RequestChipStyle.requestType(pin.type).background, in: Circle())
                    .overlay(Circle().stroke(.white, lineWidth: 2))
                    .overlay(alignment: .topTrailing) {
                        if pin.overdue || pin.urgent {
                            Image(systemName: pin.overdue ? "clock.fill" : "exclamationmark.circle.fill")
                                .font(.system(size: 15)).foregroundStyle(pin.overdue ? .red : .orange)
                                .background(.white, in: Circle()).offset(x: 3, y: -3)
                        }
                    }.padding(4)
                style.setImage(image(symbol), forName: name)
                icons[key] = name
            }
            f.attributes = ["pin": icons[key]!, "job": pin.id]
            return f
        }
        source?.shape = MLNShapeCollectionFeature(shapes: features)
    }

    func highlight(_ id: String?) {
        guard highlighted != id else { return }
        highlighted = id
        updateFocus()
        // Move a covered pin into the free area, keeping the selected zoom.
        guard let map, let id, let point = id == RequestsMapID.warehouse ? warehouse :
                pins.first(where: { $0.id == id })?.point else { return }
        let p = map.convert(point.coordinate, toPointTo: map)
        let bounds = map.bounds
        guard p.y > bounds.height * 0.35 || !bounds.contains(p) else { return }
        let center = CGPoint(x: p.x, y: p.y + bounds.height * 0.24)
        map.setCenter(map.convert(center, toCoordinateFrom: map), animated: true)
    }

    private func updateFocus() {
        focus?.shape = feature(pins.first { $0.id == highlighted }?.point)
    }

    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        guard let map, let source else { return }
        let p = gesture.location(in: map)
        handleTap(p, map: map, source: source)
    }

    private func handleTap(_ p: CGPoint, map: MLNMapView, source: MLNShapeSource) {
        if let warehouse {
            let w = map.convert(warehouse.coordinate, toPointTo: map)
            if abs(p.x - w.x) <= 21, abs(p.y - w.y + 41) <= 19 {
                selected?([RequestsMapID.warehouse])
                return
            }
        }
        let hits = map.visibleFeatures(at: p, styleLayerIdentifiers: ["groups", "singles"])
        if let cluster = hits.first as? MLNPointFeatureCluster {
            let members = source.leaves(of: cluster, offset: 0, limit: cluster.clusterPointCount)
            selected?(members.compactMap { $0.attribute(forKey: "job") as? String })
        } else {
            selected?(hits.compactMap { $0.attribute(forKey: "job") as? String })
        }
    }

    func fit() {
        guard let map, !map.bounds.isEmpty else { return }
        let coordinates = Array(Set(pins.map(\.point) + [warehouse].compactMap { $0 })).map(\.coordinate)
        guard let first = coordinates.first else { return }
        if coordinates.count == 1 {
            map.setCenter(first, zoomLevel: 16, animated: didFit)
        } else {
            map.setVisibleCoordinates(coordinates, count: UInt(coordinates.count),
                                      edgePadding: .init(top: min(184, map.bounds.height * 0.32), left: 44, bottom: 84, right: 76), animated: didFit)
        }
        didFit = true
    }

    func edit(_ point: RequestPoint?) {
        if let point { map?.setCenter(point.coordinate, zoomLevel: 17, animated: true) }
    }

    var confirmedCenter: RequestPoint? {
        guard let map, map.zoomLevel >= 16 else { return nil }
        let center = map.centerCoordinate
        let point = RequestPoint(latitude: center.latitude, longitude: center.longitude)
        return point.valid ? point : nil
    }

    func locate() {
        cancelLocation()
        let manager = CLLocationManager()
        location = manager
        manager.delegate = self
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard manager === location else { return }
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse: manager.requestLocation()
        case .notDetermined: break
        default: locationError = "Разрешите доступ к геопозиции в настройках."; location = nil
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard manager === location, let last = locations.last else { return }
        location = nil
        currentPoint = RequestPoint(latitude: last.coordinate.latitude, longitude: last.coordinate.longitude)
        position?.shape = feature(currentPoint)
        map?.setCenter(last.coordinate, zoomLevel: 16, animated: true)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard manager === location else { return }
        location = nil
        locationError = "Не удалось определить местоположение."
    }
}
