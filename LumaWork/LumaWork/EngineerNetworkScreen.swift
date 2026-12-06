import Network
import SwiftUI

struct EngineerNetworkScreen: View {
    let authToken: String?

    @Environment(\.scenePhase) private var scenePhase
    @State private var diagnostics = EngineerNetworkDiagnostics()
    @State private var isConfirmationPresented = false
    @State private var testID: UUID?
    @State private var phase: EngineerNetworkSpeedTest.Phase = .latency
    @State private var liveReading: LiveSpeedReading?
    @State private var completedMeasurements: [EngineerNetworkSpeedTest.Phase: Double] = [:]
    @State private var result: EngineerNetworkSpeedTest.Result?
    @State private var resultRoute = ""
    @State private var testMessage: String?

    private var server: EngineerSpeedTestServer? {
        EngineerSpeedTestServer(
            address: Bundle.main.object(forInfoDictionaryKey: "LUMAWORK_SPEED_TEST_URL") as? String,
            token: authToken
        )
    }

    var body: some View {
        AppScreen {
            routeCard
            speedCard
            ForEach(EngineerNetworkKind.allCases) { kind in
                interfaceCard(kind)
            }
            Text("iOS не раскрывает адреса DNS по интерфейсам. Шлюзы отображаются, когда iOS однозначно сообщает интерфейс. Имя Wi-Fi требует отдельного разрешения.")
                .font(.footnote)
                .foregroundStyle(AppTheme.mutedTint)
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
            stopTest("Замер временно недоступен.")
        }
        .alert("Запустить замер скорости?", isPresented: $isConfirmationPresented) {
            Button("Начать замер") {
                guard server != nil, diagnostics.defaultPath?.status == .satisfied else { return }
                phase = .latency
                liveReading = nil
                completedMeasurements = [:]
                result = nil
                testMessage = nil
                testID = UUID()
            }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Замер использует примерно 12 МБ трафика. При мобильном подключении этот объём расходуется по тарифу.")
        }
    }

    private var routeCard: some View {
        AppCard {
            AppSectionHeader(title: "Текущий маршрут", caption: routeStatus)
            if diagnostics.defaultPath != nil {
                AppStatRow(title: "IPv4", value: routeText(diagnostics.route.ipv4))
                AppStatRow(title: "IPv6", value: routeText(diagnostics.route.ipv6))
                if diagnostics.defaultPath?.isExpensive == true {
                    Label("Лимитируемое подключение", systemImage: "gauge.with.dots.needle.50percent")
                        .font(.footnote)
                        .foregroundStyle(AppTheme.mutedTint)
                }
                if diagnostics.defaultPath?.isConstrained == true {
                    Label("Режим экономии данных", systemImage: "leaf")
                        .font(.footnote)
                        .foregroundStyle(AppTheme.mutedTint)
                }
            }
            Text("Маршрут определяется локально для контрольных IPv4- и IPv6-адресов.")
                .font(.footnote)
                .foregroundStyle(AppTheme.mutedTint)
        }
    }

    private var routeStatus: String {
        switch diagnostics.defaultPath?.status {
        case .satisfied: "Маршрут доступен"
        case .requiresConnection: "Требуется подключение"
        case .unsatisfied: "Маршрут недоступен"
        default: "Определяем маршрут"
        }
    }

    private var speedCard: some View {
        AppCard {
            AppSectionHeader(
                title: "Скорость интернета",
                caption: server == nil ? "Замер временно недоступен" : nil
            )
            if let testMessage {
                Text(testMessage)
                    .font(.footnote)
                    .foregroundStyle(AppTheme.mutedTint)
            }
            if testID != nil {
                HStack {
                    Text(phase.title)
                        .font(.subheadline.weight(.medium))
                    Spacer(minLength: 8)
                    Button("Отменить", role: .cancel) { stopTest("Замер отменён.") }
                        .accessibilityLabel("Отменить замер")
                }
                EngineerSpeedDial(value: liveReading?.value)
                measurementRow(.latency, value: completedMeasurements[.latency])
                measurementRow(.download, value: completedMeasurements[.download])
                measurementRow(.upload, value: completedMeasurements[.upload])
            } else if let result {
                measurementRow(.latency, value: result.latency)
                measurementRow(.download, value: result.download)
                measurementRow(.upload, value: result.upload)
                AppStatRow(title: "Маршрут замера", value: resultRoute)
            }
            if testID == nil, server != nil {
                Button {
                    isConfirmationPresented = true
                } label: {
                    Label("Измерить скорость", systemImage: "speedometer")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(diagnostics.defaultPath?.status != .satisfied)
            }
        }
    }

    private func interfaceCard(_ kind: EngineerNetworkKind) -> some View {
        let names = diagnostics.interfaceNames(for: kind)
        let links = names.compactMap { diagnostics.links[$0] }
        let active = [diagnostics.route.ipv4, diagnostics.route.ipv6].compactMap { $0 }.contains {
            names.contains($0)
        }
        let path = diagnostics.paths[kind]
        let connected = path?.status == .satisfied && path?.usesInterfaceType(kind.type) == true
            || links.contains { $0.isRunning && !$0.addresses.isEmpty }
        let gateways = diagnostics.gateways(for: kind)
        return AppCard {
            Label(kind.title, systemImage: kind.icon)
                .font(.headline)
                .foregroundStyle(AppTheme.ink)
                .accessibilityAddTraits(.isHeader)
            Text(interfaceStatus(path: path, connected: connected, active: active))
                .font(.subheadline)
                .foregroundStyle(active ? AppTheme.primaryTint : AppTheme.mutedTint)
            ForEach(names, id: \.self) { name in
                let addresses = diagnostics.links[name]?.addresses ?? []
                AppStatRow(title: "Интерфейс", value: name)
                if addresses.isEmpty {
                    Text("IP-адреса недоступны")
                        .font(.footnote)
                        .foregroundStyle(AppTheme.mutedTint)
                }
                ForEach(addresses, id: \.self) { address in
                    networkValue(address.title, address.cidr)
                    if let mask = address.mask {
                        AppStatRow(title: "Маска", value: mask)
                    }
                }
            }
            if connected || active {
                if gateways.isEmpty {
                    AppStatRow(title: "Шлюз", value: "Данные недоступны")
                } else {
                    networkValue("Шлюз", gateways.joined(separator: "\n"))
                }
                if let scoped = diagnostics.scopedPath(for: kind) {
                    AppStatRow(title: "DNS на маршруте", value: scoped.supportsDNS ? "Доступен" : "Недоступен")
                }
            }
        }
    }

    private func interfaceStatus(path: NWPath?, connected: Bool, active: Bool) -> String {
        if active { return "Активный маршрут" }
        if connected { return "Подключено" }
        guard let path else { return "Проверяем подключение" }
        if path.status == .requiresConnection { return "Требуется подключение" }
        if path.status == .unsatisfied {
            switch path.unsatisfiedReason {
            case .wifiDenied, .cellularDenied: return "Доступ для приложения ограничен"
            default: break
            }
        }
        return "Недоступно"
    }

    private func networkValue(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption)
                .foregroundStyle(AppTheme.mutedTint)
            Text(value)
                .font(.subheadline.monospaced())
                .foregroundStyle(AppTheme.ink)
                .textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
    }

    private func routeText(_ name: String?) -> String {
        name.map { diagnostics.displayName(for: $0) } ?? "Не определён"
    }

    private func formatted(_ value: Double, unit: String) -> String {
        "\(value.formatted(.number.precision(.fractionLength(1)))) \(unit)"
    }

    private func measurementRow(_ phase: EngineerNetworkSpeedTest.Phase, value: Double?) -> some View {
        AppStatRow(title: phase.metric, value: value.map { formatted($0, unit: phase.unit) } ?? "—")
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
            let names = Set(measurement.transports.compactMap(\.interface))
            resultRoute = names.map { diagnostics.displayName(for: $0) }.sorted().joined(separator: ", ")
            if resultRoute.isEmpty {
                resultRoute = measurement.transports.contains { $0.isCellular } ? "Мобильная сеть" : "Не определён"
            }
            result = measurement
        } catch {
            guard testID == id, !Task.isCancelled else { return }
            if (error as? URLError)?.code == .timedOut {
                testMessage = EngineerNetworkSpeedTest.Failure.timeout.localizedDescription
            } else if (error as? EngineerNetworkSpeedTest.Failure) == .timeout {
                testMessage = "Время измерения истекло."
            } else if (error as? EngineerNetworkSpeedTest.Failure) == .routeChanged {
                testMessage = "Подключение изменилось. Повторите замер."
            } else {
                testMessage = "Замер временно недоступен. Попробуйте позже."
            }
        }
        if testID == id {
            liveReading = nil
            testID = nil
        }
    }

    private func stopTest(_ message: String) {
        guard testID != nil else { return }
        liveReading = nil
        testID = nil
        testMessage = message
    }
}

private struct LiveSpeedReading: Identifiable {
    let id = UUID()
    let value: Double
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
