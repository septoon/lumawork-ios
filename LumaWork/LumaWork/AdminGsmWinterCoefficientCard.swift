import Foundation
import SwiftUI

private struct AdminGsmWinterCoefficient: Decodable, Equatable {
    let percent: Decimal
    let months: [Int]

    static func parsePercent(_ text: String) -> Decimal? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        guard value.range(of: #"^[0-9]{1,3}(\.[0-9]{1,2})?$"#, options: .regularExpression) != nil,
              let percent = Decimal(string: value, locale: Locale(identifier: "en_US_POSIX")),
              (0...100).contains(percent) else { return nil }
        return percent
    }
}

@MainActor
private struct AdminGsmWinterCoefficientAPI {
    private let url = AppConfig.configuredURL(AppConfig().lumaWorkAPIOrigin)
        .appendingPathComponent("api/v2/admin/gsm-winter-coefficient")
    private let http = HTTPClient()

    func request(token: String, configuration: AdminGsmWinterCoefficient? = nil) async throws -> AdminGsmWinterCoefficient {
        let body = configuration.map { ["percent": NSDecimalNumber(decimal: $0.percent), "months": $0.months] as [String: Any] }
        let response = try await http.request(url, method: body == nil ? "GET" : "PUT", body: body, authToken: token)
        guard let json = response.json else { throw AppServiceError.message("Сервер вернул пустой ответ.") }
        let value = try JSONDecoder().decode(AdminGsmWinterCoefficient.self, from: JSONSerialization.data(withJSONObject: json))
        guard AdminGsmWinterCoefficient.parsePercent(NSDecimalNumber(decimal: value.percent).stringValue) != nil,
              value.months.allSatisfy({ (1...12).contains($0) }),
              Set(value.months).count == value.months.count else {
            throw AppServiceError.message("Сервер вернул некорректные настройки.")
        }
        return AdminGsmWinterCoefficient(percent: value.percent, months: value.months.sorted())
    }
}

struct AdminGsmWinterCoefficientCard: View {
    let token: String?
    let canEdit: Bool

    @State private var saved: AdminGsmWinterCoefficient?
    @State private var percent = ""
    @State private var months: Set<Int> = []
    @State private var busy = false
    @State private var error: String?
    @State private var notice: String?

    private let monthTitles = ["Январь", "Февраль", "Март", "Апрель", "Май", "Июнь",
                               "Июль", "Август", "Сентябрь", "Октябрь", "Ноябрь", "Декабрь"]

    private var draft: AdminGsmWinterCoefficient? {
        guard let value = AdminGsmWinterCoefficient.parsePercent(percent) else { return nil }
        return AdminGsmWinterCoefficient(percent: value, months: months.sorted())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            AppSectionHeader(title: "Зимний коэффициент", caption: "Процент к норме и месяцы, в которые он действует по умолчанию")

            if let error {
                AppNoticeBanner(text: error, tint: AppTheme.dangerTint, isCritical: true)
            }
            if let notice {
                AppNoticeBanner(text: notice, tint: AppTheme.primaryTint)
            }
            if saved != nil {
                VStack(alignment: .leading, spacing: 10) {
                    TextField("Надбавка, %", text: Binding(get: { percent }, set: { percent = $0; notice = nil }))
                        .keyboardType(.decimalPad)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel("Надбавка, проценты")
                    if canEdit && draft == nil {
                        Text("От 0 до 100, не больше двух знаков после запятой.")
                            .font(.footnote)
                            .foregroundStyle(AppTheme.dangerTint)
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), alignment: .leading)], alignment: .leading, spacing: 8) {
                        ForEach(1...12, id: \.self) { month in
                            Button {
                                if months.contains(month) { months.remove(month) } else { months.insert(month) }
                                notice = nil
                            } label: {
                                Label(monthTitles[month - 1], systemImage: months.contains(month) ? "checkmark.circle.fill" : "circle")
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(.bordered)
                            .accessibilityAddTraits(months.contains(month) ? .isSelected : [])
                        }
                    }
                }
                .disabled(!canEdit || busy)
                if canEdit {
                    Button("Сохранить") {
                        if let draft { Task { await request(draft) } }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(busy || draft == nil || draft == saved)
                }
            } else if !busy && error != nil {
                Button("Повторить") { Task { await request() } }
                    .buttonStyle(.bordered)
            }

            if busy { ProgressView() }
        }
        .task { await request() }
    }

    @MainActor
    private func request(_ configuration: AdminGsmWinterCoefficient? = nil) async {
        guard !busy else { return }
        guard let token, !token.isEmpty else {
            error = "Требуется авторизация администратора."
            return
        }
        guard configuration == nil || (canEdit && saved != nil) else { return }
        busy = true
        error = nil
        notice = nil
        defer { busy = false }
        do {
            let result = try await AdminGsmWinterCoefficientAPI().request(token: token, configuration: configuration)
            try Task.checkCancellation()
            // Keep the entered values after a successful update unless the server normalized them.
            let returnedPercent = NSDecimalNumber(decimal: result.percent).stringValue.replacingOccurrences(of: ".", with: ",")
            if configuration == nil || result != configuration {
                percent = returnedPercent
                months = Set(result.months)
            }
            saved = result
            if configuration != nil { notice = "Настройки сохранены." }
        } catch is CancellationError {
            return
        } catch {
            self.error = appUserFacingErrorMessage(error)
        }
    }
}
