import SwiftUI

struct RouteSettingsScreen: View {
    let routeStore: HomeRouteStore
    let sessionStore: AppSessionStore

    @Environment(\.dismiss) private var dismiss
    @State private var draft = RouteSettings.default
    @State private var roundTripDraft: String?
    @State private var isSaving = false

    private var roundTripKm: String {
        roundTripDraft ?? sessionStore.userProfile.routeWarehouseHomeRoundTripKm ?? ""
    }

    private var validRoundTrip: Bool {
        roundTripKm.utf8.count <= 8 && roundTripKm.utf8.allSatisfy { (48...57).contains($0) }
    }

    var body: some View {
        AppScreen {
            AppSectionHeader(title: "Карты")

            AppCard {
                ForEach(RouteMapsProvider.allCases) { provider in
                    Button {
                        AppHaptics.trigger()
                        draft.mapsProvider = provider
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
                                .opacity(draft.mapsProvider == provider ? 1 : 0)
                        }
                        .font(.subheadline.weight(.semibold))
                        .frame(minHeight: 36)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(draft.mapsProvider == provider ? .isSelected : [])

                    if provider != RouteMapsProvider.allCases.last {
                        Divider()
                    }
                }

                Text(draft.mapsProvider == .apple
                    ? "Пробег рассчитывается автоматически и отправляется в отчёте за день."
                    : "Введите пробег дня вручную перед отправкой отчёта.")
                    .font(.caption)
                    .foregroundStyle(AppTheme.mutedTint)
            }

            AppSectionHeader(title: "Адреса")

            AppCard {
                RouteSettingsField(
                    title: "Склад",
                    systemName: RouteEndpointKind.warehouse.systemImage,
                    text: $draft.warehouseAddress
                )

                Divider()

                RouteSettingsField(
                    title: "Дом",
                    systemName: RouteEndpointKind.home.systemImage,
                    text: $draft.homeAddress
                )

                Divider()

                RouteSettingsField(
                    title: "Склад → дом → склад, км",
                    systemName: "road.lanes",
                    text: Binding(get: { roundTripKm }, set: { roundTripDraft = $0 }),
                    keyboardType: .numberPad
                )

                Text(validRoundTrip
                    ? "Прибавляется один раз за день в ГСМ-отчёте."
                    : "Введите целое число от 0 до 99 999 999.")
                    .font(.caption)
                    .foregroundStyle(validRoundTrip ? AppTheme.mutedTint : Color.red)
            }
        }
        .navigationTitle("Маршрут")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                ModalConfirmButton(
                    action: {
                        AppHaptics.trigger()
                        save()
                    },
                    isDisabled: !validRoundTrip,
                    isLoading: isSaving,
                    accessibilityLabel: "Сохранить маршрут"
                )
            }
        }
        .task {
            draft = mergedSettings()
        }
    }

    private func save() {
        Task {
            isSaving = true
            defer { isSaving = false }
            let original = mergedSettings()
            var profile = sessionStore.userProfile
            let distanceUpdate = roundTripDraft == (profile.routeWarehouseHomeRoundTripKm ?? "") ? nil : roundTripDraft
            if original.warehouseAddress != draft.warehouseAddress || original.homeAddress != draft.homeAddress || distanceUpdate != nil {
                profile.routeWarehouseAddress = draft.warehouseAddress
                profile.routeHomeAddress = draft.homeAddress
                await sessionStore.saveProfile(profile, routeRoundTripKm: distanceUpdate)
                guard sessionStore.errorMessage == nil else { return }
            }
            routeStore.updateRouteSettings(draft)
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
