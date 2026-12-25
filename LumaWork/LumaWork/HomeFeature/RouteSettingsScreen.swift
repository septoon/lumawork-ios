import SwiftUI

struct RouteSettingsScreen: View {
    let routeStore: HomeRouteStore
    let sessionStore: AppSessionStore

    @Environment(\.dismiss) private var dismiss
    @State private var mapsProviderDraft: RouteMapsProvider?
    @State private var startChoice = ""
    @State private var finishChoice = ""
    @State private var warehouseDraft: String?
    @State private var homeDraft: String?
    @State private var distanceDrafts: [RouteMileageField: String] = [:]
    @State private var estimateNonWorkingMileageDraft: Bool?
    @State private var isSaving = false
    @State private var saveError: String?

    private var mapsProvider: RouteMapsProvider {
        mapsProviderDraft ?? routeStore.routeSettings.mapsProvider
    }

    private var validMileage: Bool {
        distanceDrafts.values.allSatisfy { value in
            value.utf8.count <= 8 && value.utf8.allSatisfy { (48...57).contains($0) }
        }
    }

    private var estimateNonWorkingMileage: Bool {
        estimateNonWorkingMileageDraft ?? sessionStore.userProfile.routeEstimateNonWorkingMileage ?? false
    }

    var body: some View {
        AppScreen {
            AppSectionHeader(title: "Карты")

            AppCard {
                ForEach(RouteMapsProvider.allCases) { provider in
                    Button {
                        AppHaptics.trigger()
                        mapsProviderDraft = provider
                    } label: {
                        HStack(spacing: 12) {
                            Image(provider == .apple ? "AppleMapsIcon" : "YandexMapsIcon")
                                .renderingMode(.original)
                                .resizable()
                                .scaledToFit()
                                .frame(width: 32, height: 32)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .accessibilityHidden(true)
                            Text(provider.title)
                                .foregroundStyle(AppTheme.ink)
                            Spacer(minLength: 8)
                            Image(systemName: "checkmark")
                                .foregroundStyle(AppTheme.primaryTint)
                                .opacity(mapsProvider == provider ? 1 : 0)
                        }
                        .font(.subheadline.weight(.semibold))
                        .frame(minHeight: 36)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(mapsProvider == provider ? .isSelected : [])

                    if provider != RouteMapsProvider.allCases.last {
                        Divider()
                    }
                }

                Text(mapsProvider == .apple
                    ? "Пробег рассчитывается автоматически и отправляется в отчёте за день."
                    : "Введите пробег дня вручную перед отправкой отчёта.")
                    .font(.caption)
                    .foregroundStyle(AppTheme.mutedTint)
            }

            AppSectionHeader(title: "Новые маршруты")
            AppCard {
                VStack {
                    Picker("Старт", selection: $startChoice) {
                        Text("По предыдущему финишу").tag("")
                        Text("Склад").tag("warehouse")
                        Text("Дом").tag("home")
                    }
                    Divider()
                    Picker("Финиш", selection: $finishChoice) {
                        Text("Склад").tag("warehouse")
                        Text("Дом").tag("home")
                    }
                }
            }
            .onAppear {
                startChoice = UserDefaults.standard.string(forKey: routeStore.preferenceKey + "start") ?? ""
                finishChoice = UserDefaults.standard.string(forKey: routeStore.preferenceKey + "finish") ?? "warehouse"
            }

            AppSectionHeader(title: "Адреса")

            AppCard {
                RouteSettingsField(
                    title: "Склад",
                    systemName: RouteEndpointKind.warehouse.systemImage,
                    text: Binding(
                        get: { warehouseDraft ?? mergedSettings().warehouseAddress },
                        set: { warehouseDraft = $0 }
                    )
                )

                Divider()

                RouteSettingsField(
                    title: "Дом",
                    systemName: RouteEndpointKind.home.systemImage,
                    text: Binding(
                        get: { homeDraft ?? mergedSettings().homeAddress },
                        set: { homeDraft = $0 }
                    )
                )
            }

            AppSectionHeader(title: "Пробег для ГСМ")

            AppCard {
                ForEach(RouteMileageField.allCases) { field in
                    RouteSettingsField(
                        title: field.title,
                        systemName: field.systemImage,
                        text: Binding(
                            get: { distanceDrafts[field] ?? field.value(in: sessionStore.userProfile) ?? "" },
                            set: { distanceDrafts[field] = $0 }
                        ),
                        keyboardType: .numberPad
                    )
                    Divider()
                }

                Toggle(
                    "Оценивать пробег в выходные и отпуске",
                    isOn: Binding(get: { estimateNonWorkingMileage }, set: { estimateNonWorkingMileageDraft = $0 })
                )
                .tint(AppTheme.primaryTint)

                Text("В ГСМ-отчёте учитываются дни без маршрутов между выездами.")
                    .font(.caption)
                    .foregroundStyle(AppTheme.mutedTint)

                if !validMileage {
                    Text("Введите целое число от 0 до 99 999 999.")
                        .font(.caption)
                        .foregroundStyle(AppTheme.dangerTint)
                }
            }

            if let saveError {
                Text(saveError)
                    .font(.footnote)
                    .foregroundStyle(AppTheme.dangerTint)
            }
        }
        .disabled(isSaving)
        .navigationTitle("Маршрут")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ModalConfirmButton(
                    action: {
                        AppHaptics.trigger()
                        save()
                    },
                    isDisabled: !validMileage,
                    isLoading: isSaving,
                    accessibilityLabel: "Сохранить маршрут"
                )
            }
        }
    }

    private func save() {
        guard validMileage, !isSaving else { return }
        isSaving = true
        saveError = nil
        Task {
            defer { isSaving = false }
            let original = mergedSettings()
            let profile = sessionStore.userProfile
            var changes: [String: String] = [:]
            for (field, value) in distanceDrafts where value != (field.value(in: profile) ?? "") {
                changes[field.rawValue] = value
            }
            if let choice = estimateNonWorkingMileageDraft, choice != (profile.routeEstimateNonWorkingMileage ?? false) {
                changes["routeEstimateNonWorkingMileage"] = String(choice)
            }
            if let warehouseDraft, warehouseDraft != original.warehouseAddress {
                changes["routeWarehouseAddress"] = warehouseDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let homeDraft, homeDraft != original.homeAddress {
                changes["routeHomeAddress"] = homeDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if (startChoice == "home" || finishChoice == "home"),
               (homeDraft ?? original.homeAddress).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                saveError = "Укажите адрес дома."
                return
            }
            let selectedMapsProvider = mapsProvider
            if !changes.isEmpty {
                await sessionStore.saveProfile(profile, routeSettingsChanges: changes)
                if let error = sessionStore.errorMessage {
                    saveError = error
                    return
                }
            }
            var settings = mergedSettings()
            settings.warehouseAddress = changes["routeWarehouseAddress"] ?? settings.warehouseAddress
            settings.homeAddress = changes["routeHomeAddress"] ?? settings.homeAddress
            settings.mapsProvider = selectedMapsProvider
            UserDefaults.standard.set(startChoice, forKey: routeStore.preferenceKey + "start")
            UserDefaults.standard.set(finishChoice, forKey: routeStore.preferenceKey + "finish")
            routeStore.updateRouteSettings(settings)
            dismiss()
        }
    }

    private func mergedSettings() -> RouteSettings {
        var settings = routeStore.routeSettings
        let profile = sessionStore.userProfile

        if let warehouse = UserProfileData.clean(profile.routeWarehouseAddress) {
            settings.warehouseAddress = warehouse
        }
        if let home = UserProfileData.clean(profile.routeHomeAddress) {
            settings.homeAddress = home
        }

        return settings
    }
}

private enum RouteMileageField: String, CaseIterable, Identifiable {
    case homeToWarehouse = "routeHomeToWarehouseKm"
    case warehouseToHome = "routeWarehouseToHomeKm"
    case roundTrip = "routeWarehouseHomeRoundTripKm"

    var id: Self { self }

    var title: String {
        switch self {
        case .homeToWarehouse: "Дом → склад, км"
        case .warehouseToHome: "Склад → дом, км"
        case .roundTrip: "Склад → дом → склад, км"
        }
    }

    var systemImage: String {
        switch self {
        case .homeToWarehouse: RouteEndpointKind.warehouse.systemImage
        case .warehouseToHome: RouteEndpointKind.home.systemImage
        case .roundTrip: "road.lanes"
        }
    }

    func value(in profile: UserProfileData) -> String? {
        switch self {
        case .homeToWarehouse: profile.routeHomeToWarehouseKm
        case .warehouseToHome: profile.routeWarehouseToHomeKm
        case .roundTrip: profile.routeWarehouseHomeRoundTripKm
        }
    }
}

private struct RouteSettingsField: View {
    let title: String
    let systemName: String
    @Binding var text: String
    var keyboardType: UIKeyboardType = .default

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: systemName)
                .font(.caption.weight(.semibold))
                .foregroundStyle(AppTheme.mutedTint)

            TextField(title, text: $text)
                .keyboardType(keyboardType)
                .textInputAutocapitalization(.sentences)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(AppTheme.secondaryTint.opacity(0.3), lineWidth: 1)
                )
        }
    }
}
