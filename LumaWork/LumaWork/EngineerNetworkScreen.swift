import Charts
import Network
import SwiftUI

struct EngineerNetworkScreen: View {
    let authToken: String?

    @Environment(\.scenePhase) private var scenePhase
    @State private var diagnostics = EngineerNetworkDiagnostics()
    @State private var selectedKind: EngineerNetworkKind?
    @State private var testID: UUID?
    @State private var phase: EngineerNetworkSpeedTest.Phase = .latency
    @State private var liveReading: LiveSpeedReading?
    @State private var completedMeasurements: [EngineerNetworkSpeedTest.Phase: Double] = [:]
    @State private var result: EngineerNetworkSpeedTest.Result?
    @State private var resultRoute: String?
    @State private var testMessage: String?
    @State private var wifi = EngineerWiFiInfo()
    @State private var history = EngineerNetworkHistory()

    private struct ProbeRun: Equatable {
        let context: EngineerNetworkProbeContext
        let token: String?
    }

    private var wifiContext: EngineerWiFiInfo.Context? {
        guard EngineerWiFiInfo.isEnabled, scenePhase == .active, displayedKind == .wifi,
              diagnostics.paths[.wifi]?.status == .satisfied,
              diagnostics.paths[.wifi]?.usesInterfaceType(.wifi) == true,
              let connection = diagnostics.connections[.wifi] else { return nil }
        return EngineerWiFiInfo.Context(connection: connection.id)
    }

    private var probeContext: EngineerNetworkProbeContext? {
        let kind = displayedKind
        guard scenePhase == .active, server != nil, let connection = diagnostics.connections[kind],
              let route = diagnostics.confirmedRoute(for: kind) else { return nil }
        return EngineerNetworkProbeContext(kind: kind, connection: connection.id, interface: route,
                                           wifiRevision: kind == .wifi ? wifi.revision : nil)
    }

    private var probeEnabled: Bool { probeContext != nil && testID == nil }

    private var server: EngineerSpeedTestServer? {
        EngineerSpeedTestServer(
            address: Bundle.main.object(forInfoDictionaryKey: "LUMAWORK_SPEED_TEST_URL") as? String,
            token: authToken
        )
    }

    private var displayedKind: EngineerNetworkKind {
        let route = diagnostics.route
        let activeKind = [route.ipv4, route.ipv6].compactMap { $0 }
            .compactMap { diagnostics.kind(forInterface: $0) }.first
        return selectedKind ?? activeKind ?? .wifi
    }

    private var canStartMeasurement: Bool {
        testID == nil && server != nil && diagnostics.defaultPath?.status == .satisfied
    }

    var body: some View {
        AppScreen {
            interfacePicker
            connectionStatus(displayedKind)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 15)
            speedSection
            VStack(spacing: 12) {
                connectivity
                interfaceCard(displayedKind)
                    .id(displayedKind)
            }
        }
        .navigationTitle("Сеть")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            await diagnostics.monitor()
        }
        .task(id: testID) {
            guard let testID else { return }
            await runTest(testID)
        }
        .task(id: wifiContext) {
            await wifi.observe(wifiContext)
        }
        .onChange(of: probeContext, initial: true) { _, context in
            history.updateContext(context)
        }
        .task(id: probeEnabled ? probeContext.map { ProbeRun(context: $0, token: authToken) } : nil) {
            guard probeEnabled, let context = probeContext else { return }
            await collectLatency(for: context)
        }
        .task(id: liveReading?.id) {
            guard liveReading != nil else { return }
            do { try await Task.sleep(for: .seconds(1.2)) } catch { return }
            guard !Task.isCancelled else { return }
            liveReading = nil
        }
        .onChange(of: scenePhase) { _, value in
            if value == .background { stopTest("Замер остановлен при сворачивании приложения.") }
        }
        .onChange(of: diagnostics.route) { _, _ in
            stopTest(EngineerNetworkSpeedTest.Failure.routeChanged.localizedDescription)
        }
        .onChange(of: diagnostics.defaultPath?.status) { _, status in
            if status != .satisfied { stopTest("Маршрут стал недоступен. Замер остановлен.") }
        }
        .onChange(of: authToken) { _, _ in
            stopTest("Сессия изменилась. Замер остановлен.")
            history.updateContext(nil)
        }
    }

    private var measurementStatus: String? {
        guard server != nil else { return "Замер временно недоступен" }
        return switch diagnostics.defaultPath?.status {
        case .satisfied: nil
        case .requiresConnection: "Требуется подключение"
        case .unsatisfied: "Подключение недоступно"
        default: "Проверяем подключение"
        }
    }

    private var speedSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            AppSectionHeader(title: "Скорость интернета")
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 7) {
                measurementRow(.latency, value: result?.latency ?? partialMeasurement(.latency))
                measurementRow(.download, value: result?.download ?? partialMeasurement(.download))
                measurementRow(.upload, value: result?.upload ?? partialMeasurement(.upload))
                AppStatRow(title: "Маршрут замера", value: resultRoute ?? "—")
            }
            if testID != nil {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(phase.title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(AppTheme.ink)
                    Spacer(minLength: 4)
                    Button("Отменить", role: .cancel) { stopTest("Замер отменён.") }
                        .accessibilityLabel("Отменить замер")
                }
                EngineerSpeedDial(value: liveReading?.value)
                    .padding(.vertical, 8)
            } else {
                let status = [testMessage, measurementStatus].compactMap { $0 }.joined(separator: "\n")
                if !status.isEmpty {
                    Text(status)
                        .font(.footnote)
                        .foregroundStyle(AppTheme.mutedTint)
                }
                if canStartMeasurement, diagnostics.defaultPath?.isExpensive == true {
                    Text("Замер использует около 12 МБ трафика.")
                        .font(.footnote)
                        .foregroundStyle(AppTheme.mutedTint)
                }
                EngineerSpeedButton(action: startMeasurement)
                    .disabled(!canStartMeasurement)
                    .frame(maxWidth: .infinity)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 4)
    }

    private var interfacePicker: some View {
        HStack(spacing: 8) {
            ForEach(EngineerNetworkKind.allCases) { kind in
                let selected = kind == displayedKind
                Button {
                    AppHaptics.trigger()
                    selectedKind = kind
                } label: {
                    VStack(spacing: 8) {
                        EngineerNetworkPickerIcon(kind: kind)
                            .accessibilityHidden(true)
                        Text(kind.tileTitle)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.65)
                            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    }
                    .foregroundStyle(selected ? AppTheme.primaryTint : AppTheme.mutedTint)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, minHeight: 72)
                    .background(
                        selected ? AppTheme.primaryTint.opacity(0.13) : AppTheme.softFill,
                        in: RoundedRectangle(cornerRadius: 16)
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 16)
                            .strokeBorder(selected ? AppTheme.primaryTint : AppTheme.border, lineWidth: 1)
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 16))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(kind.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Тип подключения")
    }

    private func interfaceCard(_ kind: EngineerNetworkKind) -> some View {
        let names = diagnostics.interfaceNames(for: kind)
        let links = names.compactMap { diagnostics.links[$0] }
        let connected = isConnected(kind)
        let scoped = diagnostics.scopedPath(for: kind)
        let gateways = diagnostics.gateways(for: kind)
        let addresses = links.filter(\.isRunning).flatMap(\.addresses).sorted {
            if $0.family != $1.family { return $0.family == AF_INET }
            return $0.cidr < $1.cidr
        }
        let shownAddresses = addresses.reduce(into: [EngineerNetworkAddress]()) { unique, address in
            if !unique.contains(where: { $0.cidr == address.cidr && $0.mask == address.mask }) {
                unique.append(address)
            }
        }
        let masks = shownAddresses.compactMap(\.mask).reduce(into: [String]()) { unique, mask in
            if !unique.contains(mask) { unique.append(mask) }
        }
        let hasDNS = scoped?.supportsDNS == true
        let wifiDetails = kind == .wifi ? wifi.snapshot(for: wifiContext) : nil
        let wifiPermission = kind == .wifi && wifiContext != nil ? wifi.permissionAction : nil
        let technology = connected && kind == .cellular ? diagnostics.cellularTechnology : nil
        let ethernet = kind == .ethernet ? diagnostics.connections[.ethernet] : nil

        return VStack(alignment: .leading, spacing: 16) {
            Text("Информация о подключении")
                .font(.title3.weight(.semibold))
                .foregroundStyle(AppTheme.ink)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 12) {
                if let wifiDetails {
                    EngineerConnectionRow(title: "Название сети", value: wifiDetails.name)
                    if let security = wifiDetails.security {
                        EngineerConnectionRow(title: "Шифрование", value: security)
                    }
                }
                if let technology {
                    EngineerConnectionRow(title: "Тип сети", value: technology)
                }
                if ethernet != nil {
                    EngineerConnectionRow(title: "Тип подключения", value: "Проводное")
                }
                ForEach(shownAddresses, id: \.self) { address in
                    EngineerConnectionRow(
                        title: address.title == "IPv4" ? "Локальный IP" : "Локальный IPv6",
                        value: EngineerNetworkAddress.withoutScope(address.address)
                    )
                }
                if !gateways.isEmpty {
                    EngineerConnectionRow(title: "Адрес роутера", value: gateways.joined(separator: "\n"))
                }
                if let ethernet {
                    if !masks.isEmpty {
                        EngineerConnectionRow(title: "Маска подсети", value: masks.joined(separator: "\n"))
                    }
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        let elapsed = EngineerNetworkHistory.elapsed(
                            since: ethernet.detectedAt, at: ProcessInfo.processInfo.systemUptime
                        )
                        EngineerConnectionRow(title: "С момента обнаружения", value: Duration.seconds(elapsed).formatted(
                            .units(allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2)
                        ))
                    }
                }
            }

            let extraMasks = kind == .ethernet ? [] : masks
            if !extraMasks.isEmpty || hasDNS || wifiDetails != nil {
                EngineerConnectionDetails(masks: extraMasks, hasDNS: hasDNS, accessPoint: wifiDetails?.accessPoint)
            }
            if wifiDetails == nil, let wifiPermission {
                Button(wifiPermission.title) { wifi.requestPermission() }
                    .font(.subheadline.weight(.semibold))
                    .tint(AppTheme.primaryTint)
                Text("iOS использует это разрешение для доступа к данным подключённой сети Wi‑Fi.")
                    .font(.caption)
                    .foregroundStyle(AppTheme.mutedTint)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 15)
        .padding(.vertical, 12)
    }

    private func isConnected(_ kind: EngineerNetworkKind) -> Bool {
        let path = diagnostics.paths[kind]
        let links = diagnostics.interfaceNames(for: kind).compactMap { diagnostics.links[$0] }
        return path?.status == .satisfied && path?.usesInterfaceType(kind.type) == true
            || links.contains { $0.isRunning && !$0.addresses.isEmpty }
    }

    private func connectionStatus(_ kind: EngineerNetworkKind) -> EngineerConnectionStatus {
        let names = diagnostics.interfaceNames(for: kind)
        let active = [diagnostics.route.ipv4, diagnostics.route.ipv6].compactMap { $0 }.contains {
            names.contains($0)
        }
        let scoped = diagnostics.scopedPath(for: kind)
        let quality = kind == .ethernet ? nil : linkQuality(scoped?.linkQuality)
        return quality ?? interfaceStatus(path: diagnostics.paths[kind], connected: isConnected(kind), active: active)
    }

    private var connectivity: some View {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            let now = ProcessInfo.processInfo.systemUptime
            let samples = history.visible(for: probeContext, at: now)
            EngineerConnectivitySummary(now: now, samples: samples, canCheck: probeEnabled)
        }
    }

    private func collectLatency(for context: EngineerNetworkProbeContext) async {
        while !Task.isCancelled, probeContext == context, testID == nil, let server {
            let now = ProcessInfo.processInfo.systemUptime
            let delay = history.waitBeforeAttempt(at: now)
            if delay > 0 {
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                continue
            }
            history.updateContext(context)
            history.beginAttempt(at: now)
            let result = await EngineerConnectivityProbe.sample(
                server: server, interface: context.interface, kind: context.kind
            )
            let finished = ProcessInfo.processInfo.systemUptime
            if result.rateLimited { history.deferAttempts(at: finished) }
            guard !Task.isCancelled, probeContext == context, testID == nil else { return }
            history.record(result.outcome, for: context, at: finished)
        }
    }

    private func interfaceStatus(path: NWPath?, connected: Bool, active: Bool) -> EngineerConnectionStatus {
        if connected || active {
            return EngineerConnectionStatus(
                title: "Подключено",
                explanation: active
                    ? "iOS использует это подключение для текущего маршрута."
                    : "Это подключение доступно системе.",
                symbol: "checkmark.circle",
                tint: AppTheme.primaryTint
            )
        }
        guard let path else {
            return EngineerConnectionStatus(
                title: "Проверяем подключение",
                explanation: "Ожидаем данные от iOS.",
                symbol: "ellipsis.circle",
                tint: AppTheme.mutedTint
            )
        }
        if path.status == .requiresConnection {
            return EngineerConnectionStatus(
                title: "Требуется подключение",
                explanation: "iOS ожидает подключения к этой сети.",
                symbol: "exclamationmark.circle",
                tint: AppTheme.secondaryTint
            )
        }
        if path.status == .unsatisfied, [.wifiDenied, .cellularDenied].contains(path.unsatisfiedReason) {
            return EngineerConnectionStatus(
                title: "Доступ ограничен",
                explanation: "iOS ограничивает доступ приложения к этой сети.",
                symbol: "exclamationmark.circle",
                tint: AppTheme.secondaryTint
            )
        }
        return EngineerConnectionStatus(
            title: "Подключение недоступно",
            explanation: "iOS сейчас не видит подключения этого типа.",
            symbol: "minus.circle",
            tint: AppTheme.mutedTint
        )
    }

    private func linkQuality(_ value: NWPath.LinkQuality?) -> EngineerConnectionStatus? {
        let appearance: (title: String, symbol: String, tint: Color)
        switch value {
        case .good: appearance = ("Хорошее качество подключения", "checkmark.circle", AppTheme.primaryTint)
        case .moderate: appearance = ("Среднее качество подключения", "circle.lefthalf.filled", AppTheme.secondaryTint)
        case .minimal: appearance = ("Низкое качество подключения", "exclamationmark.circle", AppTheme.dangerTint)
        default: return nil
        }
        return EngineerConnectionStatus(
            title: appearance.title,
            explanation: "Оценка качества канала по данным iOS.",
            symbol: appearance.symbol,
            tint: appearance.tint
        )
    }

    private func formatted(_ value: Double, unit: String) -> String {
        "\(value.formatted(.number.precision(.fractionLength(1)))) \(unit)"
    }

    private func measurementRow(_ phase: EngineerNetworkSpeedTest.Phase, value: Double?) -> some View {
        AppStatRow(title: phase.metric, value: value.map { formatted($0, unit: phase.unit) } ?? "—")
    }

    private func partialMeasurement(_ phase: EngineerNetworkSpeedTest.Phase) -> Double? {
        testID == nil ? nil : completedMeasurements[phase]
    }

    private func startMeasurement() {
        guard canStartMeasurement else { return }
        phase = .latency
        liveReading = nil
        completedMeasurements = [:]
        result = nil
        resultRoute = nil
        testMessage = nil
        testID = UUID()
        AppHaptics.trigger(.tap)
    }

    private func runTest(_ id: UUID) async {
        guard let server else {
            stopTest("Замер временно недоступен.")
            return
        }
        do {
            let measurement = try await EngineerNetworkSpeedTest.measure(server: server) { update in
                guard testID == id else { return }
                switch update {
                case .phase(let step):
                    phase = step
                    liveReading = nil
                case .liveSpeed(let step, let value):
                    guard phase == step else { return }
                    liveReading = LiveSpeedReading(value: value)
                case .completed(let step, let value):
                    completedMeasurements[step] = value
                }
            }
            guard testID == id, !Task.isCancelled else { return }
            let kinds = Set(measurement.transports.compactMap { transport in
                transport.interface.flatMap { diagnostics.kind(forInterface: $0) }
                    ?? (transport.isCellular ? .cellular : nil)
            })
            if kinds.count == 1, let kind = kinds.first {
                resultRoute = kind.title
            } else {
                resultRoute = "Не определён"
            }
            result = measurement
        } catch {
            guard testID == id, !Task.isCancelled else { return }
            testMessage = measurementErrorMessage(error)
        }
        if testID == id {
            liveReading = nil
            testID = nil
        }
    }

    private func measurementErrorMessage(_ error: Error) -> String {
        switch error as? EngineerNetworkSpeedTest.Failure {
        case .timeout: return "Время измерения истекло."
        case .routeChanged: return "Подключение изменилось. Повторите замер."
        case .unauthorized: return "Сессия не подтверждена. Замер недоступен."
        case .rateLimited: return "Сервис замера сейчас недоступен. Попробуйте позже."
        case .invalidResponse: return "Не удалось получить результат замера."
        case nil: break
        }
        return switch (error as? URLError)?.code {
        case .timedOut: "Время измерения истекло."
        case .notConnectedToInternet: "Подключение недоступно."
        case .networkConnectionLost: "Подключение прервалось. Повторите замер."
        default: "Замер временно недоступен. Попробуйте позже."
        }
    }

    private func stopTest(_ message: String) {
        guard testID != nil else { return }
        liveReading = nil
        testID = nil
        testMessage = message
    }
}

private struct EngineerConnectionRow: View {
    let title: String
    let value: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title)
                .foregroundStyle(AppTheme.mutedTint)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Text(value)
                .fontWeight(.medium)
                .foregroundStyle(AppTheme.ink)
                .multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .layoutPriority(1)
        }
        .font(.body)
        .accessibilityElement(children: .combine)
    }
}

private struct EngineerConnectionStatus: View {
    let title: String
    let explanation: String
    let symbol: String
    let tint: Color

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .font(.headline)
                .foregroundStyle(tint)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(AppTheme.ink)
                Text(explanation)
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.mutedTint)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct EngineerNetworkPickerIcon: View {
    let kind: EngineerNetworkKind
    @ScaledMetric(relativeTo: .title3) private var size = 22.0

    var body: some View {
        Group {
            if kind == .wifi {
                Image(systemName: "wifi").font(.title3.weight(.semibold))
            } else {
                Canvas { context, canvas in
                    var path = Path()
                    if kind == .cellular {
                        path.move(to: CGPoint(x: 4, y: 8))
                        path.addLine(to: CGPoint(x: 18, y: 8))
                        for offset in [0.0, 5, 10, 15] {
                            path.move(to: CGPoint(x: 1 + offset, y: 13))
                            path.addLine(to: CGPoint(x: 7 + offset, y: 3))
                        }
                        path.move(to: CGPoint(x: 11, y: 16))
                        path.addLine(to: CGPoint(x: 11, y: 21))
                    } else {
                        path.move(to: CGPoint(x: 11, y: 6.5))
                        path.addLine(to: CGPoint(x: 11, y: 11))
                        path.move(to: CGPoint(x: 4, y: 15.5))
                        path.addLines([CGPoint(x: 4, y: 11), CGPoint(x: 18, y: 11), CGPoint(x: 18, y: 15.5)])
                        for center in [CGPoint(x: 11, y: 4), CGPoint(x: 4, y: 18), CGPoint(x: 18, y: 18)] {
                            path.addEllipse(in: CGRect(x: center.x - 2.5, y: center.y - 2.5, width: 5, height: 5))
                        }
                    }
                    let scale = canvas.width / 22
                    context.stroke(path.applying(CGAffineTransform(scaleX: scale, y: scale)), with: .foreground,
                                   style: StrokeStyle(lineWidth: 1.8 * scale, lineCap: .round, lineJoin: .round))
                }
            }
        }
        .frame(width: size, height: size)
    }
}

private struct EngineerConnectivitySummary: View {
    let now: TimeInterval
    let samples: [EngineerNetworkHistory.Sample]
    let canCheck: Bool

    private var status: EngineerConnectionStatus {
        switch samples.last?.outcome {
        case .success:
            EngineerConnectionStatus(title: "Интернет доступен", explanation: "HTTPS-проверка прошла.",
                                     symbol: "checkmark.circle", tint: AppTheme.primaryTint)
        case .failed:
            EngineerConnectionStatus(title: "Проверка не удалась", explanation: "Сервис не подтвердил доступность интернета.",
                                     symbol: "exclamationmark.circle", tint: AppTheme.secondaryTint)
        case .unverified:
            EngineerConnectionStatus(title: "Доступность не подтверждена", explanation: "Нет подтверждённого ответа через эту сеть.",
                                     symbol: "minus.circle", tint: AppTheme.mutedTint)
        case nil:
            EngineerConnectionStatus(title: canCheck ? "Собираем данные" : "Нет данных",
                                     explanation: canCheck ? "Ждём результат HTTPS-проверки." : "Проверка для этой сети сейчас недоступна.",
                                     symbol: "ellipsis.circle", tint: AppTheme.mutedTint)
        }
    }

    var body: some View {
        let points = samples.filter { $0.milliseconds != nil }
        let failures = samples.filter { $0.outcome == .failed }.count

        VStack(alignment: .leading, spacing: 16) {
            status
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("История задержки")
                        .font(.headline)
                        .foregroundStyle(AppTheme.ink)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 4)
                    Text("60 секунд")
                        .font(.caption)
                        .foregroundStyle(AppTheme.mutedTint)
                }
                if points.isEmpty {
                    Text(canCheck && samples.isEmpty ? "Собираем данные" : "Нет данных")
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.mutedTint)
                } else {
                    Chart(points) { point in
                        if let value = point.milliseconds {
                            let time = PlottableValue.value("Секунды", point.id - now)
                            let latency = PlottableValue.value("Задержка, мс", value)
                            LineMark(x: time, y: latency, series: .value("Серия", point.segment))
                                .foregroundStyle(AppTheme.primaryTint)
                            PointMark(x: time, y: latency)
                                .foregroundStyle(AppTheme.primaryTint)
                        }
                    }
                    .chartXScale(domain: -EngineerNetworkHistory.window...0)
                    .chartXAxis {
                        AxisMarks(values: [-60.0, -30, 0]) { axis in
                            AxisValueLabel {
                                switch axis.as(Double.self) {
                                case -60: Text("60 сек. назад")
                                case -30: Text("30 сек.")
                                default: Text("Сейчас")
                                }
                            }
                        }
                    }
                    .frame(height: 120)
                    .accessibilityLabel("Задержка HTTPS, мс")
                }
                if failures > 0 {
                    EngineerConnectionRow(title: "Неудачные проверки", value: failures.formatted())
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 15)
        .padding(.vertical, 12)
    }

}

private struct EngineerConnectionDetails: View {
    let masks: [String]
    let hasDNS: Bool
    let accessPoint: String?
    @State private var isExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                isExpanded.toggle()
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "slider.horizontal.3")
                        .accessibilityHidden(true)
                    Text("Дополнительная информация")
                    Spacer(minLength: 4)
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.footnote.weight(.semibold))
                        .accessibilityHidden(true)
                }
                .font(.body)
                .foregroundStyle(AppTheme.mutedTint)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(isExpanded ? "Развёрнуто" : "Свёрнуто")

            if isExpanded {
                if let accessPoint {
                    EngineerConnectionRow(title: "Адрес точки доступа", value: accessPoint)
                }
                if !masks.isEmpty {
                    EngineerConnectionRow(title: "Маска подсети", value: masks.joined(separator: "\n"))
                }
                if hasDNS {
                    EngineerConnectionRow(title: "DNS на маршруте", value: "Настроен")
                }
            }
        }
    }
}

private struct LiveSpeedReading: Identifiable {
    let id = UUID()
    let value: Double
}

private struct EngineerSpeedButton: View {
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.scenePhase) private var scenePhase
    @ScaledMetric(relativeTo: .headline) private var buttonDiameter = 124.0
    @State private var isPulsing = false

    private let green = Color(red: 0.11, green: 0.47, blue: 0.29)

    private var animates: Bool {
        isEnabled && scenePhase == .active && !reduceMotion
    }

    var body: some View {
        let diameter = min(buttonDiameter, 200)
        Button(action: action) {
            Text("Измерить\nскорость")
                .font(.headline)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.65)
                .foregroundStyle(.white)
                .padding(10)
                .frame(width: diameter, height: diameter)
                .background(green.opacity(isEnabled ? 1 : 0.55), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Измерить скорость")
        .background {
            if animates {
                ZStack {
                    pulseRing(expansion: 1.27, delay: 0)
                    pulseRing(expansion: 1.36, delay: 0.16)
                }
                .accessibilityHidden(true)
                .allowsHitTesting(false)
            }
        }
        .padding(.vertical, 26)
        .task(id: animates) {
            resetPulse()
            guard animates else { return }
            do {
                while !Task.isCancelled {
                    try await Task.sleep(for: .seconds(4.5))
                    isPulsing = true
                    try await Task.sleep(for: .seconds(1.5))
                    resetPulse()
                }
            } catch {
                // Leaving the view or disabling motion stops the pulse.
            }
        }
    }

    private func pulseRing(expansion: CGFloat, delay: TimeInterval) -> some View {
        Circle()
            .strokeBorder(green, lineWidth: 1)
            .scaleEffect(isPulsing ? expansion : 1)
            .opacity(isPulsing ? 0 : 0.42)
            .animation(.easeOut(duration: 1.25).delay(delay), value: isPulsing)
    }

    private func resetPulse() {
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { isPulsing = false }
    }
}

private struct EngineerSpeedDial: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let value: Double?

    private let maxSpeed = 1_000.0

    private var fraction: Double {
        guard let value else { return 0 }
        return min(1, log1p(value) / log1p(maxSpeed))
    }

    var body: some View {
        ZStack {
            GeometryReader { geometry in
                let diameter = geometry.size.width - 22
                ZStack {
                    Circle()
                        .trim(from: 0, to: 0.75)
                        .stroke(AppTheme.primaryTint.opacity(0.14), style: StrokeStyle(lineWidth: 9, lineCap: .round))
                        .rotationEffect(.degrees(135))
                    ZStack {
                        Circle()
                            .trim(from: 0, to: 0.75 * fraction)
                            .stroke(AppTheme.primaryTint, style: StrokeStyle(lineWidth: 9, lineCap: .round))
                            .rotationEffect(.degrees(135))
                        Circle()
                            .fill(AppTheme.primaryTint)
                            .frame(width: 13, height: 13)
                            .offset(x: diameter / 2)
                            .rotationEffect(.degrees(135 + 270 * fraction))
                    }
                    .opacity(value == nil ? 0 : 1)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.28), value: fraction)
                }
                .frame(width: diameter, height: diameter)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .accessibilityHidden(true)

            if let value {
                VStack(spacing: 4) {
                    Text(value.formatted(.number.precision(.fractionLength(1))))
                        .font(.system(.largeTitle, design: .rounded).weight(.semibold).monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.55)
                        .foregroundStyle(AppTheme.ink)
                    Text("Мбит/с")
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.mutedTint)
                }
                .padding(.horizontal, 32)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Текущая скорость")
                .accessibilityValue("\(value.formatted(.number.precision(.fractionLength(1)))) Мбит в секунду")
            } else {
                ProgressView()
                    .accessibilityLabel("Получаем данные замера")
            }
        }
        .overlay(alignment: .bottom) {
            HStack {
                Text("0")
                Spacer(minLength: 12)
                Text("\(Int(maxSpeed).formatted())+")
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(AppTheme.mutedTint)
            .padding(.horizontal, 42)
            .padding(.bottom, 12)
            .accessibilityHidden(true)
        }
        .aspectRatio(1, contentMode: .fit)
        .frame(maxWidth: 224)
        .frame(maxWidth: .infinity)
    }
}
