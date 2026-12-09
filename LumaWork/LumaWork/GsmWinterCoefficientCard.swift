import SwiftUI

private struct GsmWinterCoefficientAPI {
    let authToken: String?
    let origin: String?

    func fetch(month: String) async throws -> GsmWinterCoefficient {
        try await request(month: month, method: "GET")
    }

    func save(month: String, override: Bool?) async throws -> GsmWinterCoefficient {
        let body = GsmWinterCoefficient.requestBody(month: month, override: override)
        let result = try await request(month: month, method: "PUT", body: body)
        guard result.override == override else {
            throw AppServiceError.message("Сервер не подтвердил выбранный режим.")
        }
        return result
    }

    private func request(month: String, method: String, body: [String: Any]? = nil) async throws -> GsmWinterCoefficient {
        guard let authToken, !authToken.isEmpty, let base = origin.flatMap(URL.init(string:)),
              var components = URLComponents(url: base.appendingPathComponent("api/v2/gsm/winter-coefficient"),
                                             resolvingAgainstBaseURL: false) else {
            throw AppServiceError.message("Требуется авторизация.")
        }
        if method == "GET" { components.queryItems = [URLQueryItem(name: "month", value: month)] }
        guard let url = components.url else { throw AppServiceError.message("Не удалось открыть настройки коэффициента.") }
        let response = try await HTTPClient().request(url, method: method, body: body, authToken: authToken)
        guard let json = response.json as? [String: Any], json.keys.contains("override"),
              let result = try? GsmWinterCoefficient.decode(json, expectedMonth: month) else {
            throw AppServiceError.message("Сервер не подтвердил настройки коэффициента.")
        }
        return result
    }
}

struct GsmWinterCoefficientCard: View {
    let sessionStore: AppSessionStore

    @State private var month = Calendar(identifier: .gregorian).component(.month, from: Date())
    @State private var year = Calendar(identifier: .gregorian).component(.year, from: Date())
    @State private var state: GsmWinterCoefficient?
    @State private var isLoading = true
    @State private var isSaving = false
    @State private var errorMessage: String?

    private var monthKey: String { GsmWinterCoefficient.monthKey(year: year, month: month) }
    private var availableState: GsmWinterCoefficient? { state?.month == monthKey ? state : nil }
    private var api: GsmWinterCoefficientAPI {
        GsmWinterCoefficientAPI(authToken: sessionStore.authToken, origin: AppConfig().lumaWorkAPIOrigin)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle("Зимний коэффициент", isOn: Binding(
                get: { availableState?.enabled ?? false },
                set: { value in Task { await save(override: value) } }
            ))
            .font(.headline)
            .disabled(availableState == nil || isLoading || isSaving)

            HStack {
                Picker("Месяц", selection: $month) {
                    ForEach(1 ... 12, id: \.self) { number in
                        Text(monthName(number)).tag(number)
                    }
                }
                .pickerStyle(.menu)
                Spacer()
                Stepper(String(year), value: $year, in: 1 ... 9999)
                    .fixedSize()
                    .accessibilityLabel("Год")
                    .accessibilityValue(String(year))
            }
            .disabled(isSaving)

            if let settings = availableState {
                Text(settings.override == nil ? "По сезонному правилу" : "Переопределено для этого месяца")
                    .font(.subheadline)
                Text("Норма: \(format(settings.baseRate)) → \(format(settings.effectiveRate)) л/100 км")
                    .font(.subheadline)
                let names = settings.months.filter { (1 ... 12).contains($0) }.map(monthName)
                if !names.isEmpty {
                    Text("+\(format(settings.percent))% по умолчанию: \(names.joined(separator: ", "))")
                        .font(.caption)
                        .foregroundStyle(AppTheme.mutedTint)
                }
                if settings.override != nil {
                    Button("Вернуть сезонное правило") { Task { await save(override: nil) } }
                        .disabled(isLoading || isSaving)
                }
            }
            if isLoading || isSaving {
                ProgressView().frame(maxWidth: .infinity)
                    .accessibilityLabel(isSaving ? "Сохраняем коэффициент" : "Загружаем коэффициент")
            }
            if let errorMessage {
                Text(errorMessage).font(.caption).foregroundStyle(AppTheme.dangerTint)
                Button("Обновить") { Task { await load(month: monthKey) } }
                    .disabled(isLoading || isSaving)
            }
        }
        .padding(14)
        .background(AppTheme.cardSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(AppTheme.border, lineWidth: 1))
        .task(id: monthKey) { await load(month: monthKey) }
    }

    private func monthName(_ number: Int) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = AppLocale.russian
        return calendar.standaloneMonthSymbols[number - 1].capitalized(with: AppLocale.russian)
    }

    private func format(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0 ... 2)).locale(AppLocale.russian))
    }

    private func load(month: String) async {
        guard month == monthKey, !isSaving, !Task.isCancelled else { return }
        state = nil
        isLoading = true
        errorMessage = nil
        defer { if !Task.isCancelled && month == monthKey { isLoading = false } }
        do {
            let result = try await api.fetch(month: month)
            try Task.checkCancellation()
            if month == monthKey { state = result }
        } catch {
            if !Task.isCancelled && month == monthKey {
                errorMessage = "Не удалось загрузить зимний коэффициент."
            }
        }
    }

    private func save(override: Bool?) async {
        guard let availableState, !isSaving, !isLoading else { return }
        isSaving = true
        errorMessage = nil
        defer { isSaving = false }
        do {
            state = try await api.save(month: availableState.month, override: override)
        } catch {
            state = nil
            errorMessage = "Не удалось подтвердить изменение. Обнови данные перед повтором."
        }
    }
}
